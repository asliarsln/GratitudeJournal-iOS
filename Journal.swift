import SwiftUI
import Combine
import Foundation
import UserNotifications
import UniformTypeIdentifiers

@main
struct JournalApp: App {
    var body: some Scene {
        WindowGroup {
            Diary()
                .environment(\.locale, Locale(identifier: "en_US"))
                .tint(Color(red: 0.19, green: 0.43, blue: 0.34))
        }
    }
}

struct Moment: Identifiable, Codable {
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
        scheme == .dark ? Color(white: 0.09) : Color(red: 0.98, green: 0.97, blue: 0.94)
    }
    private var file: URL {
        URL.documentsDirectory.appendingPathComponent("moments.json")
    }
    private var visible: [Moment] {
        items.filter { item in
            return (!favorites || item.favorite) && (query.isEmpty || item.text.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "tr_TR")) != nil)
        }.sorted {
            if Calendar.current.isDate($0.day, inSameDayAs: $1.day) {
                return $0.created > $1.created
            }
            return $0.day > $1.day
        }
    }
    func load() {
        do {
            items = FileManager.default.fileExists(atPath: file.path)
                ? try Backup.decode(Data(contentsOf: file)) : []
            locked = false
        } catch {
            locked = true
            message = "Couldn’t open your journal. Editing is disabled to protect your entries. " + error.localizedDescription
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
            message = "Entries added: \(added.count). Your existing entries are unchanged."
        } catch { message = "Couldn’t import the backup. " + error.localizedDescription }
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
                Text("Gratitude Journal").font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .minimumScaleFactor(0.7).lineLimit(1)
                Spacer()
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 44, height: 44)
                }.accessibilityLabel(searching ? "Close Search" : "Search")
                Menu {
                    Button("Settings", systemImage: "slider.horizontal.3") { settings = true }
                    Button(favorites ? "All Entries" : "Favorites", systemImage: "heart") { favorites.toggle() }
                    Button("Export Backup", systemImage: "square.and.arrow.up") { exporting = true }
                    Button("Import Backup", systemImage: "square.and.arrow.down") { importing = true }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }.disabled(locked).accessibilityLabel("Menu")
            }.padding(.horizontal, 20).padding(.vertical, 12)
            if searching {
                TextField("Search entries", text: $query).textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 22).padding(.bottom, 12)
            }
            if favorites {
                Button("Favorites ×") { favorites = false }.padding(.bottom, 12)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = groups
                    if locked {
                        Button("Reopen Journal", action: load).padding()
                    } else if rows.isEmpty {
                        Text("No matching entries.").foregroundStyle(.secondary).padding()
                    } else {
                        ForEach(rows) { group in timelineRow(group) }
                    }
                }.padding(.horizontal, 24).padding(.bottom, 104)
            }.scrollDismissesKeyboard(.interactively)
        }
        .background(paper.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) {
            Button { draft = Moment(day: Date(), text: "") } label: {
                Image(systemName: "square.and.pencil").font(.title2)
                    .frame(width: 56, height: 56).foregroundStyle(.white)
                    .background(Color(red: 0.17, green: 0.38, blue: 0.32), in: Circle())
            }.disabled(locked).accessibilityLabel("Add Entry").padding(22)
        }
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
                        Text(today ? "What made you feel good today?" : "What’s one good thing you remember from yesterday?")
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
                    Button(note.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: "heart") {
                        var copy = note
                        copy.favorite.toggle()
                        update(copy)
                    }
                    ShareLink(item: note.text) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Delete", role: .destructive) { pending = note }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, 28).padding(.top, 27).padding(.bottom, 22)
        .background(alignment: .leading) {
            Rectangle().fill(Color.secondary.opacity(0.38)).frame(width: 1.5).offset(x: 6)
        }
        .overlay(alignment: .topLeading) {
            Circle().fill(today ? Color.accentColor : paper)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                .frame(width: 12, height: 12).offset(x: 0.75, y: 34)
        }
    }

    var body: some View {
        NavigationStack { journal.toolbar(.hidden, for: .navigationBar) }
        .onChange(of: phase) { _, value in if value == .active { day = Date() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Date() }
        .onAppear(perform: load)
        .preferredColorScheme(theme == 0 ? nil : (theme == 1 ? .light : .dark))
        .sheet(isPresented: $settings) { Preferences() }
        .sheet(item: $draft) { item in
            Editor(item: item) { edited in
                try save(items.filter { $0.id != edited.id } + [edited])
                query = ""
                favorites = false
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { item in
            Button("Delete", role: .destructive) { update(item, delete: true) }
            Button("Cancel", role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: Backup(items), contentType: .json, defaultFilename: "GratitudeJournal-Backup") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: restore)
        .alert("Gratitude Journal", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) {
            Button("OK") { message = "" }
        } message: { Text(message) }
    }

}

struct Editor: View {
    @State private var item: Moment
    init(item: Moment, commit: @escaping (Moment) throws -> Void) {
        _item = State(initialValue: item)
        self.commit = commit
    }
    let commit: (Moment) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var failure = ""
    private var clean: String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Date", selection: $item.day, in: ...Date(), displayedComponents: .date)
                Section("A moment to remember") {
                    TextEditor(text: $item.text).frame(minHeight: 180).focused($focused)
                }
                Toggle("Add to Favorites", isOn: $item.favorite)
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("A Good Moment")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        item.text = clean
                        do { try commit(item); dismiss() }
                        catch { failure = error.localizedDescription }
                    }.disabled(clean.isEmpty)
                }
            }.onAppear { focused = true }
        }
    }
}

struct Preferences: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("size") private var size = 17.0
    @AppStorage("lines") private var lines = 5.0
    @AppStorage("theme") private var theme = 0
    @AppStorage("minute") private var minute = 1260
    @AppStorage("enabled") private var enabled = false
    @State private var status = ""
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
                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                    Text("Entry text size").font(.system(size: size))
                    Slider(value: $size, in: 14...28, step: 1)
                    Text("Preview lines: \(Int(lines))")
                    Slider(value: $lines, in: 1...12, step: 1)
                }
                Section("Daily Reminder") {
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                    Button(enabled ? "Update Reminder" : "Enable Reminder") {
                        busy = true
                        Task { await schedule() }
                    }.disabled(busy)
                    if enabled {
                        Button("Disable Reminder", role: .destructive) {
                            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily"])
                            enabled = false
                            status = "Reminder is off."
                        }.disabled(busy)
                    }
                    if !status.isEmpty { Text(status).font(.footnote) }
                }
            }.navigationTitle("Settings")
                .toolbar { Button("Done") { dismiss() } }
        }.preferredColorScheme(theme == 0 ? nil : (theme == 1 ? .light : .dark))
    }
    @MainActor func schedule() async {
        defer { busy = false }
        do {
            let center = UNUserNotificationCenter.current()
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                status = "Allow notifications in your iPhone settings to enable reminders."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Gratitude Journal"
            content.body = "What are you grateful for today?"
            content.sound = .default
            let parts = DateComponents(hour: minute / 60, minute: minute % 60)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: true)
            try await center.add(UNNotificationRequest(identifier: "daily", content: content, trigger: trigger))
            enabled = true
            status = "Daily reminder saved."
        } catch { status = error.localizedDescription }
    }
}
