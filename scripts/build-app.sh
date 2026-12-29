#!/bin/bash
# Koma.app を組み立てる: scripts/build-app.sh [debug|release] [--install]
# できあがりは ~/Library/Caches/koma-app に置く（同期フォルダーに大きな生成物を入れないため）
set -euo pipefail
cd "$(dirname "$0")/.."
KIND="${1:-release}"; VERSION="$(cat VERSION)"
BASE="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"; [ "$KIND" = release ] && BASE="$BASE-release"
OUT="${KOMA_APP_DIR:-$HOME/Library/Caches/koma-app}"; APP="$OUT/Koma.app"
scripts/build.sh -c "$KIND" --scratch-path "$BASE" --product KomaApp
scripts/build.sh -c "$KIND" --scratch-path "$BASE" --product koma-cli
BIN="$(swift build -c "$KIND" --scratch-path "$BASE" --show-bin-path)"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/KomaApp" "$APP/Contents/MacOS/Koma"
if [ ! -f "$OUT/Koma-$VERSION.icns" ]; then
  rm -rf "$OUT/Koma.iconset"; "$BIN/koma-cli" icon "$OUT/Koma.iconset"; iconutil -c icns "$OUT/Koma.iconset" -o "$OUT/Koma-$VERSION.icns"
fi
cp "$OUT/Koma-$VERSION.icns" "$APP/Contents/Resources/Koma.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.tomohiro-mi.koma</string>
<key>CFBundleName</key><string>Koma</string>
<key>CFBundleDisplayName</key><string>Koma</string>
<key>CFBundleExecutable</key><string>Koma</string>
<key>CFBundleIconFile</key><string>Koma</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>ja</string>
<key>CFBundleLocalizations</key><array><string>ja</string></array>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>映像を見ながらナレーションを録るために使います。録った声は Mac の中にだけ保存します。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>話し声を字幕にするために使います。音声は Mac の中だけで処理します。</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Koma の動画</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Owner</string>
<key>LSItemContentTypes</key><array><string>io.github.tomohiro-mi.koma.project</string></array><key>CFBundleTypeIconFile</key><string>Koma</string>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>io.github.tomohiro-mi.koma.project</string><key>UTTypeDescription</key><string>Koma の動画</string>
<key>UTTypeConformsTo</key><array><string>public.json</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>koma</string></array></dict>
</dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" 2>&1 | grep -v "replacing existing" || true
if [ "${2:-}" = --install ]; then
  # 前の版は消さずにゴミ箱へ移す
  DEST="$HOME/Applications"; mkdir -p "$DEST"
  [ -d "$DEST/Koma.app" ] && mv "$DEST/Koma.app" "$HOME/.Trash/Koma-$(date +%Y%m%d-%H%M%S).app"
  cp -R "$APP" "$DEST/"; APP="$DEST/Koma.app"
fi
echo "$APP"
