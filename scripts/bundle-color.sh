#!/bin/bash
# Bundle the native, standalone OCIO tools. No Python runs in the color pipeline.
set -euo pipefail
APP="$1"
if [ "$(uname -m)" != arm64 ]; then
  echo "OpenColorIO の同梱は Apple Silicon 用です。別途 ociobakelut と ociocheck を利用できます。" >&2
  exit 0
fi
CACHE="${KOMA_VENDOR_DIR:-$HOME/Library/Caches/koma-tools}"
mkdir -p "$CACHE" "$APP/Contents/Helpers" "$APP/Contents/Frameworks" "$APP/Contents/Resources/Licenses"
HASH=37ec9535a4e8d800e1147323be756c0cc6e31f66fc7634ae4cbba74c0c82e246
WHL=opencolorio-2.5.2-cp39-cp39-macosx_11_0_arm64.whl
if [ ! -f "$CACHE/$WHL" ]; then
  temp="$(mktemp "$CACHE/ocio.XXXXXXXX")"
  trap 'rm -f "$temp"' EXIT
  curl -fsSL --retry 2 --connect-timeout 12 --max-time 120 -o "$temp" "https://files.pythonhosted.org/packages/66/b7/c3af47288a66a6dedb87d3a92b08b7a428380dfb50dcb1492317565937f9/$WHL"
  echo "$HASH  $temp" | shasum -a 256 -c -
  mv "$temp" "$CACHE/$WHL"
  trap - EXIT
fi
echo "$HASH  $CACHE/$WHL" | shasum -a 256 -c -
unzip -p "$CACHE/$WHL" opencolorio-2.5.2.dist-info/licenses/LICENSE >"$APP/Contents/Resources/Licenses/OpenColorIO.txt"
LIB="$APP/Contents/Frameworks/libOpenColorIO.dylib"
unzip -p "$CACHE/$WHL" PyOpenColorIO/libOpenColorIO.dylib >"$LIB"
chmod 755 "$LIB"
codesign -f -s - "$LIB"
for name in ociobakelut ociocheck; do
  target="$APP/Contents/Helpers/$name"
  unzip -p "$CACHE/$WHL" "PyOpenColorIO/bin/$name" >"$target"
  chmod 755 "$target"
  install_name_tool -change '@loader_path/../libOpenColorIO.dylib' '@rpath/libOpenColorIO.dylib' \
    -rpath '@loader_path/..' '@loader_path/../Frameworks' "$target"
  codesign -f -s - "$target"
done
"$APP/Contents/Helpers/ociocheck" --iconfig ocio://studio-config-latest >/dev/null

