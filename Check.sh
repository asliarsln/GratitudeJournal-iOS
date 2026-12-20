#!/bin/bash
set -eu
cd "$(dirname "$0")"
xcodebuild -project GratitudeJournal.xcodeproj -target GratitudeJournal -configuration Debug -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
