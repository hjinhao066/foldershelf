#!/bin/zsh
# Builds build/FolderTop.app (macOS 15+, no dependencies).
set -euo pipefail
cd "${0:A:h}" || exit 1
APP=build/FolderTop.app
mkdir -p "$APP/Contents/MacOS"
swiftc -parse-as-library -O App.swift Features.swift -o "$APP/Contents/MacOS/FolderTop"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
