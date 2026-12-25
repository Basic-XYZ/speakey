#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh
stage=$(mktemp -d "$PWD/build/dmg.XXXXXXXX")
volume="$stage/mounted"
image="$PWD/build/Speakey-macOS-arm64.dmg"
mounted=0
cleanup() {
  if [[ "$mounted" == 1 ]]; then
    hdiutil detach "$volume" -quiet || return 1
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
mkdir "$stage/content" "$volume"
ditto build/Speakey.app "$stage/content/Speakey.app"
ln -s /Applications "$stage/content/Applications"
hdiutil create -volname Speakey -srcfolder "$stage/content" -fs HFS+ -format UDZO "$stage/Speakey.dmg"
hdiutil verify "$stage/Speakey.dmg"
hdiutil attach "$stage/Speakey.dmg" -nobrowse -noverify -readonly -mountpoint "$volume"
mounted=1
test "$(readlink "$volume/Applications")" = /Applications
codesign --verify --strict --deep --verbose "$volume/Speakey.app"
cmp "$volume/Speakey.app/Contents/MacOS/Speakey" build/Speakey.app/Contents/MacOS/Speakey
cmp "$volume/Speakey.app/Contents/Resources/AppIcon.icns" Resources/AppIcon.icns
cmp "$volume/Speakey.app/Contents/Resources/MenuTemplate.png" Resources/MenuTemplate.png
test "$(lipo -archs "$volume/Speakey.app/Contents/MacOS/Speakey")" = arm64
diff -qr Resources/ThemeIcons "$volume/Speakey.app/Contents/Resources/ThemeIcons"
hdiutil detach "$volume" -quiet
mounted=0
mv -f "$stage/Speakey.dmg" "$image"
shasum -a 256 "$image" | tee "$image.sha256"
