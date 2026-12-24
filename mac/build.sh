#!/bin/bash
# Собирает HandControl.app. Нужны только Command Line Tools: xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"
app=build/HandControl.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp PoseModel.json PoseSamples.json "$app/Contents/Resources/"
swiftc -O -target "$(uname -m)-apple-macos13.0" *.swift -o "$app/Contents/MacOS/HandControl"
codesign --force --sign - "$app"
echo "Готово: $PWD/$app"
