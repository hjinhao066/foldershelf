#!/bin/zsh
# Builds build/FolderTop.app (macOS 15+, no dependencies).
set -euo pipefail
cd "${0:A:h}" || exit 1
APP=build/FolderTop.app
# SwiftUI's @State is a macro whose plugin ships with Xcode, not the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -parse-as-library -O App.swift Features.swift Polish.swift -o "$APP/Contents/MacOS/FolderTop"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"
