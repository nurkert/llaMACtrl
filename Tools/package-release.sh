#!/bin/bash
# Builds what a release carries, into build/release: the app and the command line tool as zip
# archives, and their SHA-256 sums. Usage: Tools/package-release.sh <version> [build number]
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: Tools/package-release.sh <version> [build number]}"; BUILD="${2:-1}"
OUT=build/release
rm -rf "$OUT"; mkdir -p "$OUT"

VERSION="$VERSION" BUILD="$BUILD" Tools/build-app.sh
codesign --verify --deep --strict "build/Llama Control.app"
# ditto keeps the signature and the extended attributes intact; zip does not.
ditto -c -k --keepParent "build/Llama Control.app" "$OUT/LlamaControl-$VERSION.zip"

swift build -c release --product llamactl
ditto -c -k "$(swift build -c release --show-bin-path)/llamactl" "$OUT/llamactl-$VERSION.zip"

(cd "$OUT" && shasum -a 256 ./*.zip | sed 's|\./||' > SHA256SUMS.txt)

cat > build/release-notes.md <<NOTES
**Install:** unzip \`LlamaControl-$VERSION.zip\` and move *Llama Control* to Applications.
The app is signed ad hoc and not notarized, so macOS blocks the first start. Allow it once with

\`\`\`sh
xattr -dr com.apple.quarantine "/Applications/Llama Control.app"
\`\`\`

Needs an Apple Silicon Mac with macOS 26 or newer and \`brew install llama.cpp\`.
Check the download with \`shasum -a 256 -c SHA256SUMS.txt\`.
NOTES
ls -l "$OUT"
