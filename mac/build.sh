#!/bin/bash
# Собирает HandControl.app. Нужны только Command Line Tools: xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"
app=build/HandControl.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp PoseModel.json PoseSamples.json "$app/Contents/Resources/"
swiftc -O -target "$(uname -m)-apple-macos13.0" *.swift -o "$app/Contents/MacOS/HandControl"
# С постоянной подписью (make-signing-key.sh) разрешения сохраняются после пересборки.
signing="$HOME/Library/Application Support/HandControl/signing"
if [ -e "$signing/identity" ]; then
  security unlock-keychain -p "$(cat "$signing/password")" "$signing/handcontrol.keychain-db"
  codesign --force --sign "$(cat "$signing/identity")" --keychain "$signing/handcontrol.keychain-db" "$app"
else
  codesign --force --sign - "$app"
fi
echo "Готово: $PWD/$app"
