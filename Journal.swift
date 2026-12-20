import SwiftUI
import Combine
import Foundation
import UserNotifications
import UniformTypeIdentifiers

import LocalAuthentication

struct Palette {
    let paper: Color
    let accent: Color
    init(_ n: Int, _ dark: Bool) {
        switch n {
        case 3: paper = Color(red:0.98, green:0.94, blue:0.95); accent = Color(red:0.45, green:0.21, blue:0.31)
        case 4: paper = Color(red:0.93, green:0.96, blue:0.93); accent = Color(red:0.20, green:0.36, blue:0.28)
        case 5: paper = Color(red:0.96, green:0.94, blue:0.98); accent = Color(red:0.38, green:0.27, blue:0.52)
        case 2: paper = Color(white:0.09); accent = Color(red:0.87, green:0.76, blue:0.64)
        default:
            paper = dark ? Color(white:0.09) : Color(red:0.98, green:0.97, blue:0.94)
            accent = dark ? Color.mint : Color(red:0.19, green:0.43, blue:0.34)
        }
    }
}

enum JournalLanguage {
    static func turkish(_ selection: String) -> Bool {
        selection == "tr" || (selection == "system" && Locale.preferredLanguages.first?.lowercased().hasPrefix("tr") == true)
    }
    static func locale(_ selection: String) -> Locale {
        Locale(identifier: turkish(selection) ? "tr_TR" : "en_US")
    }
}

struct Gate: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String {
        JournalLanguage.turkish(language) ? tr : en
    }
    @AppStorage("guardDiary") private var protect = false
    @AppStorage("theme") private var theme = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @State private var open = false
    @State private var waiting = false
    @State private var errorText = ""
    @State private var attempt = UUID()
    var body: some View {
        Group {
            if !protect || open {
                Diary()
            } else {
                VStack(spacing: 24) {
                    Image(systemName:"lock.fill").font(.largeTitle)
                    Text("Gratitude Journal").font(.system(.largeTitle, design: .serif))
                    Button(word("Unlock Journal", "Günlüğü aç")) { unlock() }.buttonStyle(.borderedProminent).disabled(waiting)
                    Text(errorText).font(.footnote)
                }.padding()
            }
        }
        .onChange(of: protect) { _, enabled in open = enabled }
        .onChange(of: phase) { _, p in
            if p == .background { attempt = UUID(); open = false; waiting = false }
        }
        .preferredColorScheme(theme == 0 ? nil : (theme == 2 ? .dark : .light))
        .tint(Palette(theme, scheme == .dark).accent)
    }
    func unlock() {
        waiting = true
        let token = attempt
        Task { @MainActor in
            let ok = (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason:word("Unlock your journal", "Günlüğünü aç"))) == true
            guard token == attempt else { return }
            open = ok
            waiting = false
            errorText = ok ? "" : word("Authentication was not completed.", "Doğrulama tamamlanamadı.")
        }
    }
}

@main
struct JournalApp: App {
    @AppStorage("journalLanguage") private var language = "en"
    var body: some Scene {
        WindowGroup { Gate().environment(\.locale, JournalLanguage.locale(language)) }
    }
}

struct Moment: Identifiable, Codable, Equatable {
    var id = UUID()
    var day: Date
    var text: String
    var favorite = false
    var created = Date()
}

struct Backup: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var items: [Moment]
    init(_ items: [Moment]) { self.items = items }
    init(configuration: ReadConfiguration) throws {
        items = try Self.decode(configuration.file.regularFileContents ?? Data())
    }
    static func decode(_ data: Data) throws -> [Moment] {
        let items = try JSONDecoder().decode([Moment].self, from: data)
        guard Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw CocoaError(.fileReadCorruptFile) }
        return items
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try JSONEncoder().encode(items))
    }
}

struct JournalDay: Identifiable {
    let id: Date
    let notes: [Moment]
}

struct Diary: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String {
        JournalLanguage.turkish(language) ? tr : en
    }
    @State private var items: [Moment] = []
    @State private var day = Date()
    @State private var settings = false
    @AppStorage("size") private var size = 17.0
    @AppStorage("lines") private var lines = 5.0
    @AppStorage("theme") private var theme = 0
    @State private var favorites = false
    @State private var query = ""
    @State private var draft: Moment?
    @State private var pending: Moment?
    @State private var exporting = false
    @State private var importing = false
    @State private var message = ""
    @State private var locked = true
    @Environment(\.colorScheme) private var scheme
    private var paper: Color {
        Palette(theme,scheme == .dark).paper
    }
    @State private var calendarOpen = false
    @State private var selected = Date()
    @State private var nextDraft: Moment?
    @State private var lettersOpen = false
    private var file: URL {
        URL.documentsDirectory.appendingPathComponent("moments.json")
    }
    private var visible: [Moment] {
        items
            .filter { item in
                (!favorites || item.favorite) &&
                (query.isEmpty || item.text.range(of: query, options: [.caseInsensitive], locale: JournalLanguage.locale(language)) != nil)
            }
            .sorted { a, b in
                if Calendar.current.isDate(a.day, inSameDayAs: b.day) {
                    return a.created > b.created
                }
                return a.day > b.day
            }
    }
    @MainActor private func refreshReminder() async {
        let center = UNUserNotificationCenter.current()
        let list = await center.pendingNotificationRequests()
        guard !Task.isCancelled, let current = list.first(where: { $0.identifier == "daily" }),
              let trigger = current.trigger as? UNCalendarNotificationTrigger,
              let content = current.content.mutableCopy() as? UNMutableNotificationContent else { return }
        let original = content.body
        let defaults = ["What are you grateful for today?", "Bugün ne için minnettarsın?"]
        let custom = UserDefaults.standard.string(forKey:"reminderText") ?? ""
        if defaults.contains(original) && (custom.isEmpty || original != custom) {
            content.body = word(defaults[0], defaults[1])
        }
        guard content.body != original || content.title != "Gratitude Journal" else { return }
        content.title = "Gratitude Journal"
        do {
            try await center.add(UNNotificationRequest(identifier:"daily",content:content,trigger:trigger))
        } catch { message = error.localizedDescription }
    }

    func load() {
        do {
            items = FileManager.default.fileExists(atPath: file.path)
                ? try Backup.decode(Data(contentsOf: file)) : []
            locked = false
            if draft == nil, let unfinished = try Scratch.read() {
                if items.contains(unfinished) { try Scratch.put(nil) }
                else { draft = unfinished }
            }
        } catch {
            locked = true
            message = word("Couldn’t open your journal. Editing is disabled to protect your entries. ", "Günlük okunamadı. Kayıtları korumak için değişiklikler durduruldu. ") + error.localizedDescription
        }
    }
    func save(_ next: [Moment]) throws {
        guard !locked else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
        items = next
    }
    func update(_ item: Moment, delete: Bool = false) {
        do {
            var next = items.filter { $0.id != item.id }
            if !delete { next.append(item) }
            try save(next)
        } catch { message = error.localizedDescription }
    }
    func restore(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let incoming = try Backup.decode(Data(contentsOf: url))
            let ids = Set(items.map(\.id))
            let added = incoming.filter { !ids.contains($0.id) }
            try save(items + added)
            message = word("Entries added: \(added.count). Your existing entries are unchanged.", "\(added.count) anı eklendi. Mevcut kayıtların korundu.")
        } catch { message = word("Couldn’t import the backup. ", "Yedek alınamadı. ") + error.localizedDescription }
    }

    @State private var searching = false
    @Environment(\.scenePhase) private var phase

    private var groups: [JournalDay] {
        let cal = Calendar.current
        var entries = Dictionary(grouping: visible) { cal.startOfDay(for: $0.day) }
        let today = cal.startOfDay(for: day)
        if query.isEmpty && !favorites {
            if entries[today] == nil { entries[today] = [] }
            if let yesterday = cal.date(byAdding: .day, value: -1, to: today),
               entries[yesterday] == nil { entries[yesterday] = [] }
        }
        return entries.keys.sorted(by: >).map { JournalDay(id: $0, notes: entries[$0] ?? []) }
    }

    private var journal: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(word("Gratitude Journal", "minnettarım..")).font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .minimumScaleFactor(0.7).lineLimit(1)
                Spacer()
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 44, height: 44)
                }.accessibilityLabel(searching ? word("Close Search", "Aramayı kapat") : word("Search", "Ara"))
                Menu {
                    Button(word("Settings", "Ayarlar"), systemImage: "slider.horizontal.3") { settings = true }
                    Button(favorites ? word("All Entries", "Tüm anılar") : word("Favorites", "Favoriler"), systemImage: "heart") { favorites.toggle() }
                    Button(word("Letters to Myself", "Kendime Mektup"), systemImage: "envelope") { lettersOpen = true }
                    Button(word("Export Backup", "Yedeği dışa aktar"), systemImage: "square.and.arrow.up") { exporting = true }
                    Button(word("Import Backup", "Yedekten ekle"), systemImage: "square.and.arrow.down") { importing = true }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }.disabled(locked).accessibilityLabel(word("Menu", "Menü"))
            }.padding(.horizontal, 20).padding(.vertical, 12)
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(
                        word("Search entries", "Anılarda ara"),
                        text: $query,
                        prompt: Text(word("Search entries", "Anılarda ara")).foregroundStyle(.secondary)
                    )
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel(word("Clear search", "Aramayı temizle"))
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(.systemGray6).opacity(scheme == .dark ? 0.35 : 1.0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = groups
                    if locked {
                        Button(word("Reopen Journal", "Günlüğü tekrar aç"), action: load).padding()
                    } else if rows.isEmpty {
                        Text(word("No matching entries.", "Eşleşen anı yok.")).foregroundStyle(.secondary).padding()
                    } else {
                        ForEach(rows) { group in timelineRow(group) }
                    }
                }.padding(.horizontal, 24).padding(.bottom, 104)
            }.scrollDismissesKeyboard(.interactively)
        }
        .background(paper.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) {
            Button { selected = Date(); calendarOpen = true } label: {
                Image(systemName: "calendar").font(.title2)
                    .frame(width: 56, height: 56).foregroundStyle(theme == 2 ? Color.black : Color.white)
                    .background(Palette(theme, false).accent, in: Circle())
            }.disabled(locked).accessibilityLabel(word("Choose a date", "Takvimden gün seç")).padding(22)
        }
        .animation(.easeInOut(duration: 0.2), value: searching)
    }

    private func timelineRow(_ group: JournalDay) -> some View {
        let today = Calendar.current.isDateInToday(group.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                draft = group.notes.first ?? Moment(day: group.id, text: "")
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    Text(group.id, format: .dateTime.day().month(.wide).year())
                        .font(.system(.title3, design: .serif, weight: .semibold))
                    if group.notes.isEmpty {
                        Text(today ? word("What made you feel good today?", "Bugün sana ne iyi geldi?") : word("What’s one good thing you remember from yesterday?", "Dünden aklında kalan güzel bir şey var mı?") )
                            .font(.system(size: size)).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            ForEach(group.notes) { note in
                Button { draft = note } label: {
                    HStack(alignment: .top) {
                        Text(note.text).font(.system(size: size)).lineSpacing(4)
                            .lineLimit(Int(lines)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if note.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                .contextMenu {
                    Button(note.favorite ? word("Remove from Favorites", "Favorilerden çıkar") : word("Add to Favorites", "Favorilere ekle"), systemImage: "heart") {
                        var copy = note
                        copy.favorite.toggle()
                        update(copy)
                    }
                    ShareLink(item: note.text) { Label(word("Share", "Paylaş"), systemImage: "square.and.arrow.up") }
                    Button(word("Delete", "Sil"), role: .destructive) { pending = note }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, 28).padding(.top, 27).padding(.bottom, 22)
        .background(alignment: .leading) {
            Rectangle().fill(Color.secondary.opacity(0.52)).frame(width: 1.5).offset(x: 6)
        }
        .overlay(alignment: .topLeading) {
            Circle().fill(today ? Palette(theme,scheme == .dark).accent : paper)
                .overlay(Circle().stroke(Palette(theme,scheme == .dark).accent, lineWidth: 2))
                .frame(width: 12, height: 12).offset(x: 0.75, y: 34)
        }
    }

    var body: some View {
        NavigationStack { journal.toolbar(.hidden, for: .navigationBar) }
        .onChange(of: phase) { _, value in if value == .active { day = Date() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Date() }
        .onAppear(perform: load)
        .task(id: JournalLanguage.turkish(language)) { await refreshReminder() }
        .preferredColorScheme(theme == 0 ? nil : (theme == 2 ? .dark : .light))
        .sheet(isPresented: $settings) { Preferences() }
        .sheet(isPresented: $lettersOpen) { LettersView() }
        .sheet(isPresented:$calendarOpen, onDismiss:{
            if let next = nextDraft { draft = next; nextDraft = nil }
        }) {
            NavigationStack {
                List {
                    DatePicker(word("Date", "Tarih"), selection:$selected, in: ...Date(), displayedComponents:.date)
                        .datePickerStyle(.graphical)
                    Button(word("Add an Entry for This Day", "Bu güne anı ekle"),systemImage:"plus") {
                        nextDraft = Moment(day:selected,text:"")
                        calendarOpen = false
                    }
                    ForEach(items.filter { Calendar.current.isDate($0.day,inSameDayAs:selected) }) { entry in
                        Button { nextDraft = entry; calendarOpen = false } label: {
                            Text(entry.text).lineLimit(3)
                        }
                    }
                }.navigationTitle(word("Calendar", "Takvim")).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(word("Close", "Kapat")) { calendarOpen = false } }
            }
        }
        .fullScreenCover(item: $draft) { item in
            Editor(item: item) { edited in
                try save(items.filter { $0.id != edited.id } + [edited])
                query = ""
                favorites = false
            }
        }
        .confirmationDialog(word("Delete this entry?", "Bu anı silinsin mi?"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { item in
            Button(word("Delete", "Sil"), role: .destructive) { update(item, delete: true) }
            Button(word("Cancel", "Vazgeç"), role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: Backup(items), contentType: .json, defaultFilename: "GratitudeJournal-Backup") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: restore)
        .alert("Gratitude Journal", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) {
            Button(word("OK", "Tamam")) { message = "" }
        } message: { Text(message) }
    }

}

enum Scratch {
    static var url: URL { URL.documentsDirectory.appendingPathComponent("draft-v2.json") }
    static func read() throws -> Moment? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        return try JSONDecoder().decode(Moment.self, from: Data(contentsOf:url))
    }
    static func put(_ item: Moment?) throws {
        if let item {
            try JSONEncoder().encode(item).write(to:url, options:[.atomic,.completeFileProtection])
        } else if FileManager.default.fileExists(atPath:url.path) {
            try FileManager.default.removeItem(at:url)
        }
    }
}

struct Editor: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String {
        JournalLanguage.turkish(language) ? tr : en
    }
    @State private var item: Moment
    let commit: (Moment) throws -> Void
    private let initialItem: Moment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = 0
    @AppStorage("quotes") private var quotes = true
    @AppStorage("size") private var size = 17.0
    @State private var failure = ""
    @State private var question = 0
    @State private var discard = false
    @State private var done = false
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var focus: Bool
    init(item: Moment, commit: @escaping (Moment) throws -> Void) {
        _item = State(initialValue:item)
        self.commit = commit
        self.initialItem = item
    }
    private var clean: String { item.text.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var hasChanges: Bool {
        let initialText = initialItem.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean != initialText || item.day != initialItem.day || item.favorite != initialItem.favorite
    }
    private var questions: [String] {
        let isToday = Calendar.current.isDateInToday(item.day)
        let base: [String]
        if JournalLanguage.turkish(language) {
            base = isToday ? Inspiration.todayQuestions : Inspiration.questions
        } else {
            base = isToday ? Inspiration.todayEnglishQuestions : Inspiration.englishQuestions
        }
        // Fallbacks to ensure non-empty
        if !base.isEmpty { return base }
        if JournalLanguage.turkish(language) {
            if !Inspiration.lines.isEmpty { return Inspiration.lines }
        } else {
            if !Inspiration.englishLines.isEmpty { return Inspiration.englishLines }
        }
        return [word("Keep going — write one thing you’re grateful for.", "Devam et — bugün minnettar olduğun bir şeyi yaz.")]
    }
    private var reflections: [String] {
        let arr = JournalLanguage.turkish(language) ? Inspiration.lines : Inspiration.englishLines
        return arr.isEmpty ? [word("A small daily note becomes a big change over time.", "Küçük günlük notlar zamanla büyük değişim getirir.")] : arr
    }
    private var index: Int {
        (Calendar.current.ordinality(of: .day, in: .year, for: item.day) ?? 1) - 1
    }
    func autosave() {
        guard !done else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled || done { return }
            do { try Scratch.put(item); failure = "" }
            catch { failure = word("Couldn’t save your draft. ", "Taslak kaydedilemedi. ") + error.localizedDescription }
        }
    }
    func finish(_ keep: Bool) {
        do {
            saveTask?.cancel()
            if keep {
                var copy = item
                copy.text = clean
                try commit(copy)
            }
            try Scratch.put(nil)
            done = true
            dismiss()
        } catch { failure = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Button(word("Cancel", "Vazgeç")) { if !hasChanges || clean.isEmpty { finish(false) } else { discard = true } }
                Spacer()
                DatePicker(word("Day", "Gün"), selection:$item.day, in: ...Date(), displayedComponents:.date).labelsHidden()
                Spacer()
                Button { item.favorite.toggle() } label: {
                    Image(systemName:item.favorite ? "heart.fill" : "heart").frame(width:44,height:44)
                }.accessibilityLabel(word("Favorite", "Favori"))
            }
            if !focus {
                Text(Calendar.current.isDateInToday(item.day) ? word("Today I’m grateful for…", "Bugün minnettarım…") : word("That day I was grateful for…", "O gün minnettardım…"))
                    .font(.system(.largeTitle,design:.serif)).padding(.top,12)
            }
            HStack {
                let qCount = max(1, questions.count)
                Text(questions[(index + question).quotientAndRemainder(dividingBy: qCount).remainder])
                    .font(.system(.body, design:.serif)).italic().foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button { question += 1 } label: {
                    Image(systemName:"questionmark.circle").font(.title2).frame(width:44,height:44)
                }.accessibilityLabel(word("Another question", "Başka bir soru"))
            }
            Divider()
            TextEditor(text:$item.text).font(.system(size:size)).lineSpacing(6)
                .scrollContentBackground(.hidden).focused($focus)
            if !failure.isEmpty { Text(failure).font(.footnote).foregroundStyle(.red) }
            HStack {
                if focus {
                    Button { focus = false } label: { Image(systemName:"keyboard.chevron.compact.down").padding(8) }
                }
                Spacer()
                Button(word("Save", "Kaydet")) { finish(true) }.buttonStyle(.borderedProminent).disabled(clean.isEmpty)
            }
            if quotes && !focus {
                Divider()
                let rCount = max(1, reflections.count)
                Text(reflections[index.quotientAndRemainder(dividingBy: rCount).remainder]).font(.system(.footnote,design:.serif))
                    .italic().multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical,10)
            }
        }
        .padding(.horizontal,22).padding(.vertical,12)
        .background(Palette(theme,scheme == .dark).paper.ignoresSafeArea())
        .interactiveDismissDisabled()
        .onChange(of:item) { _,_ in autosave() }
        .onChange(of:phase) { _,p in if p != .active { autosave() } }
        .confirmationDialog(word("Discard changes?", "Değişiklikler silinsin mi?"),isPresented:$discard,titleVisibility:.visible) {
            Button(word("Discard Changes", "Değişiklikleri sil"),role:.destructive) { finish(false) }
            Button(word("Keep Writing", "Yazmaya devam et"),role:.cancel) {}
        }
    }
}

struct Preferences: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String {
        JournalLanguage.turkish(language) ? tr : en
    }
    @Environment(\.dismiss) private var dismiss
    @AppStorage("size") private var size = 17.0
    @AppStorage("lines") private var lines = 5.0
    @AppStorage("theme") private var theme = 0
    @AppStorage("minute") private var minute = 1260
    @AppStorage("enabled") private var enabled = false
    @State private var status = ""
    @AppStorage("quotes") private var quotes = true
    @AppStorage("guardDiary") private var protect = false
    @AppStorage("reminderText") private var reminder = ""
    @State private var lockError = ""
    @State private var authenticating = false
    @State private var busy = false
    private var time: Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: { newValue in
            minute = Calendar.current.component(.hour, from: newValue) * 60 + Calendar.current.component(.minute, from: newValue)
        })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section(word("Language", "Dil")) {
                    Picker(word("Language", "Dil"), selection: $language) {
                        Text(word("System Default", "Sistem Dili")).tag("system")
                        Text("English").tag("en")
                        Text("Türkçe").tag("tr")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section(word("Appearance", "Görünüm")) {
                    Picker(word("Theme", "Tema"), selection: $theme) {
                        Text(word("System", "Sistem")).tag(0)
                        Text(word("Cream", "Krem")).tag(1)
                        Text(word("Night", "Gece")).tag(2)
                        Text(word("Blush", "Pudra")).tag(3)
                        Text(word("Sage", "Adaçayı")).tag(4)
                        Text(word("Lavender", "Lavanta")).tag(5)
                    }
                    Toggle(word("Show daily reflection", "Günün sözünü göster"), isOn:$quotes)
                    Text(word("Entry text size", "Anı yazı boyutu")).font(.system(size: size))
                    Slider(value: $size, in: 14...28, step: 1)
                    Text(word("Preview lines: \(Int(lines))", "Önizleme uzunluğu · \(Int(lines)) satır"))
                    Slider(value: $lines, in: 1...12, step: 1)
                }
                Section(word("Privacy", "Gizlilik")) {
                    Button(protect ? word("Disable Face ID Lock", "Face ID kilidini kapat") : word("Enable Face ID Lock", "Face ID kilidini aç")) {
                        authenticating = true
                        Task { @MainActor in
                            defer { authenticating = false }
                            do {
                                if try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason:word("Change the journal lock", "Günlük kilidini değiştir")) {
                                    protect.toggle()
                                    lockError = ""
                                }
                            } catch { lockError = error.localizedDescription }
                        }
                    }.disabled(authenticating)
                    Text(word("Use Face ID or your iPhone passcode.", "Face ID veya iPhone parolası kullanılır.")).font(.footnote)
                    if !lockError.isEmpty { Text(lockError).font(.footnote) }
                }
                Section(word("Daily Reminder", "Günlük hatırlatma")) {
                    TextField(word("What are you grateful for today?", "Bugün ne için minnettarsın?"),text:$reminder,axis:.vertical)
                    Text(word("Leave blank to use the default message in your selected language.", "Seçtiğin dilde varsayılan mesajı kullanmak için boş bırak.")).font(.footnote)
                    DatePicker(word("Time", "Saat"), selection: time, displayedComponents: .hourAndMinute)
                    Button(enabled ? word("Update Reminder", "Hatırlatmayı güncelle") : word("Enable Reminder", "Hatırlatmayı aç")) {
                        busy = true
                        Task { await schedule() }
                    }.disabled(busy)
                    if enabled {
                        Button(word("Disable Reminder", "Hatırlatmayı kapat"), role: .destructive) {
                            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily"])
                            enabled = false
                            status = word("Reminder is off.", "Hatırlatma kapalı.")
                        }.disabled(busy)
                    }
                    if !status.isEmpty { Text(status).font(.footnote) }
                }
            }.navigationTitle(word("Settings", "Ayarlar"))
                .environment(\.locale, JournalLanguage.locale(language))
                .onChange(of: language) { _,_ in status = ""; lockError = "" }
                .toolbar { Button(word("Done", "Bitti")) { dismiss() } }
        }.preferredColorScheme(theme == 0 ? nil : (theme == 2 ? .dark : .light))
    }
    @MainActor func schedule() async {
        defer { busy = false }
        do {
            let center = UNUserNotificationCenter.current()
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                status = word("Allow notifications in your iPhone settings to enable reminders.", "iPhone ayarlarından bildirim izni vermen gerekiyor.")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Gratitude Journal"
            content.body = reminder.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? word("What are you grateful for today?", "Bugün ne için minnettarsın?") : reminder
            content.sound = .default
            let parts = DateComponents(hour: minute / 60, minute: minute % 60)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: true)
            try await center.add(UNNotificationRequest(identifier: "daily", content: content, trigger: trigger))
            enabled = true
            status = word("Daily reminder saved.", "Günlük hatırlatma kaydedildi.")
        } catch { status = error.localizedDescription }
    }
}

struct Letter: Identifiable, Codable, Equatable {
    var id = UUID()
    var created = Date()
    var openOn: Date
    var text: String
    var opened = false
}

enum LettersStore {
    static var url: URL { URL.documentsDirectory.appendingPathComponent("letters.json") }
    static func load() -> [Letter] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do { return try JSONDecoder().decode([Letter].self, from: Data(contentsOf: url)) } catch { return [] }
    }
    static func save(_ letters: [Letter]) throws {
        try JSONEncoder().encode(letters).write(to: url, options: [.atomic, .completeFileProtection])
    }
    @MainActor static func scheduleNotification(for letter: Letter, language: String) async {
        guard letter.openOn > Date() else { return }
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        let content = UNMutableNotificationContent()
        content.title = "💌 Gratitude Journal"
        let tr = "Geçmişteki sen, bugünkü sana bir mektup bırakmış. Okumaya hazır mısın?"
        let en = "Your past self left a letter for you today. Ready to read?"
        content.body = JournalLanguage.turkish(language) ? tr : en
        content.sound = .default
        let open = Calendar.current.date(bySetting: .second, value: 0, of: letter.openOn) ?? letter.openOn
        let comps = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second], from: open)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let id = "letter-\(letter.id.uuidString)"
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await center.add(req)
    }
}

struct LettersView: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String { JournalLanguage.turkish(language) ? tr : en }
    @Environment(\.dismiss) private var dismiss
    @State private var letters: [Letter] = []
    @State private var composing = false
    @State private var selected: Letter?
    var body: some View {
        NavigationStack {
            List {
                if letters.isEmpty {
                    Text(word("You don't have any letters yet.", "Henüz bir mektubun yok.")).foregroundStyle(.secondary)
                } else {
                    ForEach(letters.sorted { $0.openOn > $1.openOn }) { letter in
                        Button { selected = letter } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(word("✉️ To my future self", "✉️ Gelecekteki kendime"))
                                    .font(.system(.headline, design: .serif))
                                Text(letter.openOn, format: .dateTime.day().month(.wide).year())
                                let remaining = Calendar.current.dateComponents([.day], from: Date(), to: letter.openOn).day ?? 0
                                if Date() < letter.openOn {
                                    Text(word("🔒 Opens in \(remaining) days.", "🔒 Açılmasına \(remaining) gün kaldı.")).foregroundStyle(.secondary)
                                } else {
                                    Text(word("🔓 Ready to open", "🔓 Açılabilir")).foregroundStyle(.green)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(word("💌 Letters to Myself", "💌 Kendime Mektup"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(word("Close", "Kapat")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button(action: { composing = true }) { Image(systemName: "plus") } }
            }
        }
        .onAppear { letters = LettersStore.load() }
        .sheet(item: $selected) { letter in
            if Date() >= letter.openOn {
                LetterReader(letter: letter) { updated in
                    letters = letters.map { $0.id == updated.id ? updated : $0 }
                    try? LettersStore.save(letters)
                }
            } else {
                LockedLetterView(letter: letter)
            }
        }
        .sheet(isPresented: $composing) {
            LetterComposer { newLetter in
                var copy = letters
                copy.append(newLetter)
                try LettersStore.save(copy)
                letters = copy
                await LettersStore.scheduleNotification(for: newLetter, language: language)
            }
        }
    }
}

struct LockedLetterView: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String { JournalLanguage.turkish(language) ? tr : en }
    let letter: Letter
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 16) {
            Text(word("🔒 This letter is sealed until:", "🔒 Bu mektup şu tarihe kadar mühürlü:"))
            Text(letter.openOn, format: .dateTime.day().month(.wide).year().hour().minute())
                .font(.system(.title3, design: .serif))
            let remaining = Calendar.current.dateComponents([.day], from: Date(), to: letter.openOn).day ?? 0
            if remaining > 0 {
                Text(word("Opens in \(remaining) days.", "Açılmasına \(remaining) gün kaldı.")).foregroundStyle(.secondary)
            }
            Button(word("OK", "Tamam")) { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

struct LetterReader: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String { JournalLanguage.turkish(language) ? tr : en }
    @Environment(\.dismiss) private var dismiss
    @State private var letter: Letter
    let update: (Letter) throws -> Void
    init(letter: Letter, update: @escaping (Letter) throws -> Void) {
        _letter = State(initialValue: letter)
        self.update = update
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                Text(letter.text).frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle(word("💌 My Letter", "💌 Mektubum"))
            .toolbar { Button(word("Done", "Bitti")) { dismiss() } }
        }
        .onAppear {
            if !letter.opened { var l = letter; l.opened = true; try? update(l); letter = l }
        }
    }
}

struct LetterComposer: View {
    @AppStorage("journalLanguage") private var language = "en"
    private func word(_ en: String, _ tr: String) -> String { JournalLanguage.turkish(language) ? tr : en }
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var openOn = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    let commit: (Letter) async throws -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section(word("Write to your future self", "Gelecekteki kendine yaz")) {
                    TextEditor(text: $text).frame(minHeight: 180)
                }
                Section(word("Open date", "Açılma tarihi")) {
                    DatePicker(word("Open date", "Açılma tarihi"), selection: $openOn, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                }
                Section {
                    Text(word("When you save, the letter will be sealed until the selected date.", "Kaydedince mektup seçilen tarihe kadar mühürlenecek.")).font(.footnote)
                }
            }
            .navigationTitle(word("💌 New Letter", "💌 Yeni Mektup"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(word("Cancel", "Vazgeç")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(word("Save", "Kaydet")) {
                        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        let normalized = Calendar.current.date(bySetting: .second, value: 0, of: openOn) ?? openOn
                        let letter = Letter(openOn: normalized, text: clean)
                        Task { try await commit(letter); dismiss() }
                    }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

enum Inspiration {
    static let todayQuestions: [String] = [
        "Bugün seni en çok gülümseten şey neydi?",
        "Bugün kime ya da neye minnettar hissettin?",
        "Bugün kendinle gurur duyduğun bir an var mı?",
        "Bugün öğrendiğin küçük bir şey neydi?",
        "Bugün duyduğun bir ses sana ne iyi hissettirdi?",
        "Bugün gördüğün bir renk sana ne hatırlattı?",
        "Bugün aldığın bir karar gününü nasıl etkiledi?",
        "Bugün yaptığın küçük bir iyilik neydi?",
        "Bugün biri sana nasıl iyi geldi?",
        "Bugün hangi anda kendini huzurlu hissettin?",
        "Bugün dinlenmek için ayırdığın bir an nasıldı?",
        "Bugün kiminle güzel bir sohbet ettin?",
        "Bugün yürürken aklından geçen güzel bir düşünce neydi?",
        "Bugün işinde ya da okulunda çözdüğün küçük bir sorun neydi?",
        "Bugün içinden ettiğin bir dua ya da dilek neydi?",
        "Bugün hangi kokuyu sevdin?",
        "Bugün yediğin ya da içtiğin ne seni mutlu etti?",
        "Bugün birine verdiğin destek neydi?",
        "Bugün kendine söylediğin nazik bir söz oldu mu?",
        "Bugün sabahın ilk dakikalarında ne güzeldi?",
        "Bugün akşamında ya da gün batımında ne hoşuna gitti?",
        "Bugün eve dönerken ne hissettin?",
        "Bugün hangi küçük ayrıntıyı fark ettin?",
        "Bugün hangi anı yazmak istersin?",
        "Bugün seni şaşırtan güzel bir şey oldu mu?",
        "Bugün bir şarkı sana ne hatırlattı?",
        "Bugün bir fotoğraf çeksen karede ne olurdu?",
        "Bugün kime teşekkür etmek isterdin?",
        "Bugün cesaret ettiğin bir şey var mıydı?",
        "Bugün kendine ayırdığın vakit sana ne kattı?",
        "Bugün hangi eşya ya da araç işini kolaylaştırdı?",
        "Bugün okuduğun ya da duyduğun hangi söz aklında kaldı?"
    ]

    static let todayEnglishQuestions: [String] = [
        "What made you smile the most today?",
        "Who or what did you feel grateful for today?",
        "Was there a moment you felt proud of yourself today?",
        "What is one small thing you learned today?",
        "What sound made you feel good today?",
        "What did a color you noticed today remind you of?",
        "What decision you made today affected your day?",
        "What small kindness did you do today?",
        "How did someone make your day better today?",
        "When did you feel at peace today?",
        "How was the moment you took to rest today?",
        "Who did you have a nice conversation with today?",
        "What pleasant thought crossed your mind while walking today?",
        "What small problem did you solve at work or school today?",
        "What silent prayer or wish did you make today?",
        "What scent did you enjoy today?",
        "What food or drink made you happy today?",
        "What support did you give to someone today?",
        "Did you say a kind word to yourself today?",
        "What was lovely about the first minutes of the morning today?",
        "What did you enjoy at sunset or this evening today?",
        "How did you feel when you came home today?",
        "What small detail did you notice today?",
        "What moment from today would you like to write about?",
        "Did something pleasantly surprise you today?",
        "What did a song remind you of today?",
        "If you took a photo today, what would be in the frame?",
        "Who would you like to thank today?",
        "What did you find the courage to do today?",
        "What did the time you took for yourself add to your day today?",
        "What object or tool made your day easier today?",
        "What sentence you read or heard today stayed with you?"
    ]

    static let questions: [String] = [
    /* ... (omitted for brevity, unchanged) ... */
]
    static let lines: [String] = [
    /* ... (omitted for brevity, unchanged) ... */
]
    static let englishQuestions: [String] = [
    /* ... (omitted for brevity, unchanged) ... */
]
    static let englishLines: [String] = [
    /* ... (omitted for brevity, unchanged) ... */
]
}
