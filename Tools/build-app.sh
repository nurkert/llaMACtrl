#!/bin/bash
# Builds "Llama Control.app" with the Command Line Tools alone, for a Mac without Xcode.
# SwiftUI's @State is a macro whose compiler plugin ships only with Xcode; a copy of the
# sources uses the same property wrapper under another name, which needs no plugin.
# The app icon is left out (asset catalogs need Xcode). With Xcode, use project.yml instead.
set -euo pipefail
cd "$(dirname "$0")/.."
B=build/cli; APP="build/Llama Control.app"
rm -rf "$B" "$APP"; mkdir -p "$B" "$APP/Contents/MacOS"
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
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.github.nurkert.LlamaControl</string>
    <key>CFBundleName</key><string>Llama Control</string>
    <key>CFBundleExecutable</key><string>Llama Control</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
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
