#!/bin/bash
# Pinned Content Authenticity Initiative binary. Extract only the program, never the sample credentials.
set -euo pipefail
APP="$1"
CACHE="${KOMA_VENDOR_DIR:-$HOME/Library/Caches/koma-tools}"
VER=0.27.23
ZIP="c2patool-v$VER-universal-apple-darwin.zip"
HASH=380647e657ed16bb7e61982bd52f6c0b49a1cd92f09dbef49febd0f4c439a673
LIC=89375a50de90d2dcaa04406086da832ad452ebcaf6ab402ef3d51b8401a67c71
mkdir -p "$CACHE" "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
TMP="$(mktemp -d "$CACHE/koma-c2pa.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT
download_verified() {
  local file="$1" hash="$2" url="$3"
  if [ ! -f "$CACHE/$file" ]; then
    curl -fsSL --retry 2 --max-time 140 --connect-timeout 12 -o "$TMP/$file" "$url"
    echo "$hash  $TMP/$file" | shasum -a 256 -c -
    mv "$TMP/$file" "$CACHE/$file"
  fi
  echo "$hash  $CACHE/$file" | shasum -a 256 -c -
}
download_verified "$ZIP" "$HASH" "https://github.com/contentauth/c2pa-rs/releases/download/c2patool-v$VER/$ZIP"
download_verified "c2patool-$VER-LICENSE-MIT" "$LIC" "https://raw.githubusercontent.com/contentauth/c2pa-rs/c2patool-v$VER/LICENSE-MIT"
cp "$CACHE/c2patool-$VER-LICENSE-MIT" "$APP/Contents/Resources/Licenses/c2patool.txt"
unzip -p "$CACHE/$ZIP" c2patool/c2patool > "$TMP/cli"
OUT="$APP/Contents/Helpers/c2patool"
lipo "$TMP/cli" -thin "$(uname -m)" -output "$OUT"
chmod 755 "$OUT"
codesign --force --sign - "$OUT"
"$OUT" --version | grep -F "c2patool $VER"
