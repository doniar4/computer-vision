#!/bin/bash
# Собирает установочный образ для раздачи: build/release/HandControl.dmg
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/build/release"
mkdir -p "$out/disk"
OUT="$out/disk" ARCHS="arm64 x86_64" ./build.sh
"$out/disk/HandControl.app/Contents/MacOS/HandControl" --selftest | tail -1
[ -e "$out/disk/Applications" ] || ln -s /Applications "$out/disk/Applications"
hdiutil create -quiet -ov -volname HandControl -srcfolder "$out/disk" -format UDZO "$out/HandControl.dmg"
(cd "$out" && shasum -a 256 HandControl.dmg | tee HandControl.dmg.sha256)
