#!/bin/bash
# Builds "Llama Control.app" with the Command Line Tools alone, for a Mac without Xcode.
# SwiftUI's @State is a macro whose compiler plugin ships only with Xcode; a copy of the
# sources uses the same property wrapper under another name, which needs no plugin.
# The icon is packed with iconutil, since asset catalogs need Xcode too. With Xcode, project.yml works as well.
# VERSION and BUILD set the version in Info.plist; the release workflow passes the tag.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.0.0}"; BUILD="${BUILD:-1}"
B=build/cli; APP="build/Llama Control.app"
rm -rf "$B" "$APP"; mkdir -p "$B" "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Sources "$B/Sources"
find "$B/Sources" -name '*.swift' -exec sed -i '' -e 's/@State /@LocalState /g' -e 's/= State(initialValue:/= LocalState(initialValue:/g' {} +
cat > "$B/Sources/LocalState.swift" <<'SWIFT'
import SwiftUI
typealias LocalState<Value> = SwiftUI.State<Value>
SWIFT
find "$B/Sources" -name '*.swift' -print0 | xargs -0 swiftc -O -wmo -swift-version 6 -parse-as-library \
    -target arm64-apple-macos26.0 -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
    -module-name LlamaControl -o "$APP/Contents/MacOS/Llama Control"
mkdir "$B/AppIcon.iconset"
cp Resources/Assets.xcassets/AppIcon.appiconset/icon_*.png "$B/AppIcon.iconset/"
# The workshop's worker and the probe it builds against the installed llama.cpp;
# the app runs the worker with the Python under ~/llm-local/tools/venv.
cp Tools/abliterate/abliterate.py Tools/abliterate/probe.cpp "$APP/Contents/Resources/"
# The command line tool rides along: the app copies it to ~/llm-local/bin when it sets up the watch service.
swift build -c release --product llamactl >/dev/null
cp "$(swift build -c release --show-bin-path)/llamactl" "$APP/Contents/Resources/llamactl"
codesign --force -s - "$APP/Contents/Resources/llamactl"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$B/AppIcon.iconset"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.github.nurkert.LlamaControl</string>
    <key>CFBundleName</key><string>Llama Control</string>
    <key>CFBundleExecutable</key><string>Llama Control</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHumanReadableCopyright</key><string>nurkert</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force -s - "$APP"
echo "$APP"
