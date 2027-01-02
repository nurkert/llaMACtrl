#!/bin/bash
# Draws every pane of the app into a PNG, without a window on screen and without Xcode.
#
#   Tools/render-panes.sh <folder> [pane ...]
#
# Panes go by their names in Sources/App/Pane.swift: overview dashboard log models workshop keys
# tunnel operation chat; "model" is the page of the first model and "download" the download sheet.
# Without any, all are drawn.
#
# The app runs for real while it is drawn. Point LLAMA_CONTROL_HOME at a scratch folder unless the
# pictures are meant to show this Mac's own setup; a scratch home keeps its preferences apart too:
#
#   defaults write com.github.nurkert.LlamaControl.scratch port -int 8097
#   defaults write com.github.nurkert.LlamaControl.scratch startsWithApp -bool false
#   LLAMA_CONTROL_HOME=/tmp/demo Tools/render-panes.sh build/panes
#
# RENDER_WIDTH and RENDER_HEIGHT set the window's size in points, RENDER_SETTLE the seconds the
# charts get to fill before the first picture, RENDER_LIGHT=1 the light appearance.
set -euo pipefail
OUT="${1:?usage: Tools/render-panes.sh <folder> [pane ...]}"; shift || true
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
cd "$(dirname "$0")/.."
B=build/render
rm -rf "$B"; mkdir -p "$B"
cp -R Sources "$B/Sources"
rm "$B/Sources/App/LlamaControlApp.swift"
cp Tools/render/Harness.swift "$B/Sources/"
# The same trick as in build-app.sh: @State needs a compiler plugin that ships only with Xcode.
find "$B/Sources" -name '*.swift' -exec sed -i '' -e 's/@State /@LocalState /g' -e 's/= State(initialValue:/= LocalState(initialValue:/g' {} +
cat > "$B/Sources/LocalState.swift" <<'SWIFT'
import SwiftUI
typealias LocalState<Value> = SwiftUI.State<Value>
SWIFT
find "$B/Sources" -name '*.swift' -print0 | xargs -0 swiftc -O -wmo -swift-version 6 -parse-as-library \
    -target arm64-apple-macos26.0 -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
    -module-name LlamaControl -o "$B/harness"
"$B/harness" "$OUT" "$@"
