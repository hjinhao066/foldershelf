#!/bin/zsh
# Builds build/FolderTop.app (macOS 15+, no dependencies).
set -euo pipefail
cd "${0:A:h}" || exit 1
APP=build/FolderTop.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -parse-as-library -O App.swift Features.swift Polish.swift -o "$APP/Contents/MacOS/FolderTop"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"
