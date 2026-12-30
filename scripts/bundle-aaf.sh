#!/bin/bash
# pyaaf2 is a pure Python library. Keep its wheel intact and load it in isolation.
set -euo pipefail
APP="$1"
DIR="$APP/Contents/Resources/AAF"
CACHE="${KOMA_VENDOR_DIR:-$HOME/Library/Caches/koma-tools}"
mkdir -p "$CACHE" "$DIR" "$APP/Contents/Resources/Licenses"
HASH=67870dcce5239f463767f7acedcfab50f0a1e193525e3b6fa0889ebbeb0c55e6
WHEEL=pyaaf2-1.7.1-py2.py3-none-any.whl
if [ ! -f "$CACHE/$WHEEL" ]; then
  temp="$(mktemp "$CACHE/aaf.XXXXXXXX")"
  trap 'rm -f "$temp"' EXIT
  curl -fsSL --retry 2 --connect-timeout 12 --max-time 120 -o "$temp" "https://files.pythonhosted.org/packages/21/a6/4d89acdb0cfa4791166103e4c8d4392fb1026bdb339705189d472c107d3c/$WHEEL"
  echo "$HASH  $temp" | shasum -a 256 -c -
  mv "$temp" "$CACHE/$WHEEL"
fi
echo "$HASH  $CACHE/$WHEEL" | shasum -a 256 -c -
# The download cache can be private. The app may be installed for multiple users.
install -m 0644 "$CACHE/$WHEEL" "$DIR/pyaaf2.whl"
cp scripts/audio-aaf.py "$DIR/"
unzip -p "$CACHE/$WHEEL" 'pyaaf2-1.7.1.dist-info/LICENSE' > "$APP/Contents/Resources/Licenses/pyaaf2.txt"
