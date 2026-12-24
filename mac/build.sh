#!/bin/bash
# Собирает HandControl.app. Нужны только Command Line Tools: xcode-select --install
# ARCHS="arm64 x86_64" собирает сразу для Apple Silicon и Intel; OUT — куда положить программу.
set -euo pipefail
cd "$(dirname "$0")"
app=${OUT:-build}/HandControl.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp PoseModel.json PoseSamples.json AppIcon.icns "$app/Contents/Resources/"
parts=()
trap 'rm -f "${parts[@]}"' EXIT
for arch in ${ARCHS:-$(uname -m)}; do
  parts+=("$app/../HandControl-$arch")
  swiftc -O -target "$arch-apple-macos13.0" ./*.swift -o "$app/../HandControl-$arch"
done
lipo -create "${parts[@]}" -output "$app/Contents/MacOS/HandControl"
# С постоянной подписью (make-signing-key.sh) разрешения сохраняются после пересборки.
signing="$HOME/Library/Application Support/HandControl/signing"
if [ -e "$signing/identity" ]; then
  security unlock-keychain -p "$(cat "$signing/password")" "$signing/handcontrol.keychain-db"
  codesign --force --sign "$(cat "$signing/identity")" --keychain "$signing/handcontrol.keychain-db" "$app"
else
  codesign --force --sign - "$app"
fi
echo "Готово: $app"
