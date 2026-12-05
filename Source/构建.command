#!/bin/zsh
set -eu
cd "${0:A:h}"
app="${1:-../大冰的小屋 · 拾播.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -O -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macos15.0 -module-cache-path "${TMPDIR:-/tmp}/shibo-module-cache" -parse-as-library Session.swift Recorder.swift Interface.swift Workbench.swift StudioApp.swift -o "$app/Contents/MacOS/Studio"
cp Info.plist "$app/Contents/"
if [[ -f AppIcon.icns ]]; then cp AppIcon.icns "$app/Contents/Resources/"; fi
codesign --force --sign - "$app"
