#!/bin/bash
# Koma.app を組み立てる: scripts/build-app.sh [debug|release] [--install]
# できあがりは ~/Library/Caches/koma-app に置く（同期フォルダーに大きな生成物を入れないため）
set -euo pipefail
cd "$(dirname "$0")/.."
KIND="${1:-release}"; VERSION="$(cat VERSION)"
BASE="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"; [ "$KIND" = release ] && BASE="$BASE-release"
OUT="${KOMA_APP_DIR:-$HOME/Library/Caches/koma-app}"; APP="$OUT/Koma.app"
mkdir -p "$OUT"
if [ "$OUT" -ef "$HOME/Applications" ] || [ "$OUT" -ef /Applications ] || [ -L "$APP" ]; then
  echo "KOMA_APP_DIR にはアプリの組み立て専用の場所を指定してください。" >&2
  exit 1
fi
scripts/build.sh -c "$KIND" --scratch-path "$BASE" --product KomaApp
scripts/build.sh -c "$KIND" --scratch-path "$BASE" --product koma-cli
BIN="$(swift build -c "$KIND" --scratch-path "$BASE" --show-bin-path)"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/KomaApp" "$APP/Contents/MacOS/Koma"
# AI エージェントとスクリプトが使うコマンド。アプリと同じ版を同梱する
mkdir -p "$APP/Contents/Helpers"
cp "$BIN/koma-cli" "$APP/Contents/Helpers/koma-cli"
codesign --force --sign - "$APP/Contents/Helpers/koma-cli"
if [ ! -f "$OUT/Koma-$VERSION.icns" ]; then
  rm -rf "$OUT/Koma.iconset"; "$BIN/koma-cli" icon "$OUT/Koma.iconset"; iconutil -c icns "$OUT/Koma.iconset" -o "$OUT/Koma-$VERSION.icns"
fi
cp "$OUT/Koma-$VERSION.icns" "$APP/Contents/Resources/Koma.icns"
if [ "${KOMA_BUNDLE_TOOLS:-1}" = 1 ]; then
  scripts/bundle-color.sh "$APP"
  scripts/bundle-aaf.sh "$APP"
  scripts/bundle-credentials.sh "$APP"
  scripts/bundle-cinema.sh "$APP"
fi
GUIDE="$APP/Contents/Resources/Guide"
mkdir -p "$GUIDE/guide"
cp docs/USER_GUIDE.md "$GUIDE/"
cp docs/guide/*.png "$GUIDE/guide/"
if [ -f output/pdf/Koma-User-Guide-ja.pdf ]; then
  cp output/pdf/Koma-User-Guide-ja.pdf "$GUIDE/"
fi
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
<key>NSMicrophoneUsageDescription</key><string>ナレーションや収録時の声を、指定した場所に保存するために使います。</string>
<key>NSCameraUsageDescription</key><string>選んだカメラで動画を収録し、作品の素材として保存するために使います。</string>
<key>NSCameraUseContinuityCameraDeviceType</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>画面収録でシステム音声を含めるときに使います。</string>
<key>NSLocalNetworkUsageDescription</key><string>iPad のコントローラとつなぐために使います。</string>
<key>NSBonjourServices</key><array><string>_komacontrol._tcp</string></array>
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
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"
if [ "${2:-}" = --install ]; then
  DEST="$HOME/Applications"; mkdir -p "$DEST"
  if pgrep -x Koma >/dev/null; then
    echo "Koma を終了してからインストールしてください。" >&2; exit 1
  fi
  STAGE="$(mktemp -d "$DEST/.koma-install-XXXXXX")"
  ditto "$APP" "$STAGE/Koma.app"
  codesign --verify --strict --deep "$STAGE/Koma.app"
  if [ -d "$DEST/Koma.app" ]; then
    BACKUPS="$HOME/Library/Application Support/Koma/Previous Versions"
    mkdir -p "$BACKUPS"
    BACKUP="$BACKUPS/Koma-$(date +%Y%m%d-%H%M%S)-$$.zip"
    ditto -c -k --sequesterRsrc --keepParent "$DEST/Koma.app" "$BACKUP"
    unzip -tq "$BACKUP" >/dev/null
    echo "前の版を保存しました　$BACKUP"
    mv "$DEST/Koma.app" "$STAGE/previous.app"
  fi
  if ! mv "$STAGE/Koma.app" "$DEST/Koma.app"; then
    if [ -d "$STAGE/previous.app" ]; then mv "$STAGE/previous.app" "$DEST/Koma.app"; fi
    exit 1
  fi
  APP="$DEST/Koma.app"
  if ! codesign --verify --strict --deep "$APP"; then
    mv "$APP" "$STAGE/failed.app"
    if [ -d "$STAGE/previous.app" ]; then mv "$STAGE/previous.app" "$APP"; fi
    echo "検証できなかったアプリを $STAGE に残しました。" >&2
    exit 1
  fi
  rm -rf "$STAGE"
fi
echo "$APP"
