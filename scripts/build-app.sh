#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-release}
case "$mode" in debug|release) ;; *) echo 'usage: build-app.sh [debug|release]' >&2; exit 2;; esac
version="${SPEAKEY_VERSION:-0.3.0}"
build_num="${SPEAKEY_BUILD:-1}"
update_repo="${SPEAKEY_UPDATE_REPO:-Basic-XYZ/speakey}"
swift build -c "$mode" --product Speakey
bin=$(swift build -c "$mode" --show-bin-path)
app=build/Speakey.app
mkdir -p "$app/Contents/"{MacOS,Resources}
install -m644 Resources/AppIcon.icns Resources/MenuTemplate.png "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/ThemeIcons"
install -m644 Resources/ThemeIcons/*.png "$app/Contents/Resources/ThemeIcons/"
test "$(find "$app/Contents/Resources/ThemeIcons" -name '*.png' | wc -l)" -eq 7
install -m755 "$bin/Speakey" "$app/Contents/MacOS/Speakey"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleExecutable</key><string>Speakey</string>
<key>CFBundleName</key><string>Speakey</string>
<key>CFBundleDisplayName</key><string>快语 Speakey</string>
<key>CFBundleIdentifier</key><string>app.speakey.mac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>${build_num}</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>SpeakeyUpdateRepository</key><string>${update_repo}</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSMicrophoneUsageDescription</key><string>试说或按住快捷键时录音，将语音发送到你选定的识别服务。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>离线接管时，仅在本机使用 Apple 语音识别听写中文。</string>
<key>NSAppleEventsUsageDescription</key><string>录音期间暂停已在播放的音乐，结束后恢复播放。</string>
<key>NSAccessibilityUsageDescription</key><string>响应全局快捷键，将识别结果写入当前光标。</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
identity="${SPEAKEY_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk '
    /"(Apple Development|Developer ID Application):/ && !found && length($2)==40 && $2 ~ /^[[:xdigit:]]+$/ {print $2; found=1}')
  if [[ -z "$identity" ]]; then
    echo "未找到可用开发或分发证书，使用临时签名，重新构建可能需要重新授权。" >&2
    identity=-
  fi
fi
codesign --force --sign "$identity" "$app"
codesign --verify --strict --verbose "$app"
echo "$PWD/$app"
