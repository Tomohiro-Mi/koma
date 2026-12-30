#!/bin/bash
# Package only verified release files. Work in a private directory so no real
# project, cache, certificate, user settings or local dependency paths leak in.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
BASE="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}-release"
OUT="${KOMA_APP_DIR:-$HOME/Library/Caches/koma-app}"
APP="$OUT/Koma.app"
ARCH="$(uname -m)"
TARGET="${1:-out/Koma-$VERSION-macOS-$ARCH.zip}"
if [ -e "$TARGET" ]; then echo "別の保存先を指定してください　$TARGET" >&2; exit 1; fi
mkdir -p "$(dirname "$TARGET")"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/koma-dist.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ROOT="$STAGE/Koma $VERSION"
mkdir -p "$ROOT/Examples" "$ROOT/Tools" "$ROOT/docs"
codesign --verify --deep --strict "$APP"
test "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" = "$VERSION"
GUIDE="$APP/Contents/Resources/Guide"
cmp "$GUIDE/USER_GUIDE.md" docs/USER_GUIDE.md
cmp "$GUIDE/Koma-User-Guide-ja.pdf" output/pdf/Koma-User-Guide-ja.pdf
for f in docs/guide/*.png; do cmp "$f" "$GUIDE/guide/${f##*/}"; done
ditto "$APP" "$ROOT/Koma.app"
cp "$GUIDE/Koma-User-Guide-ja.pdf" "$ROOT/"
cp "$BASE/release/koma-cli" "$ROOT/Tools/"
ditto "$APP/Contents/Resources/AAF" "$ROOT/Tools/AAF"
cp "$APP/Contents/Resources/Licenses/pyaaf2.txt" "$ROOT/Tools/AAF/"
cp docs/{PERFORMANCE_3.md,PERFORMANCE_3_RUNS.csv,PERFORMANCE_3_BEFORE.csv} "$ROOT/docs/"
# Source links point outside the binary distribution. Keep the suite names.
sed -E 's@\[([^]]+)\]\(\.\./Tests/[^)]+\)@\1@g;s@\[初回調査\]\(PRODUCT_RESEARCH.md\)@初回調査@g;s@\[日本語ガイド\]\(USER_GUIDE.md\)@日本語ガイド@g' docs/FEATURE_MATRIX.md > "$ROOT/docs/FEATURE_MATRIX.md"
cp docs/START_HERE.txt "$ROOT/"
python3 scripts/build-matrix.py "$ROOT"
cp examples/Orbit-versions.csv "$ROOT/Examples/"
mkdir "$ROOT/Examples/Practice"
cp examples/Practice/{MotionLab.koma,Glow.komaflow,Wave.komamesh} "$ROOT/Examples/Practice/"
CLI="$ROOT/Tools/koma-cli"
"$CLI" render "$ROOT/Examples/Practice/MotionLab.koma" --out "$ROOT/Examples/Practice/MotionLab.mp4" --short 1080
"$CLI" studio --out "$ROOT/Examples/Orbit.koma"
"$CLI" render "$ROOT/Examples/Orbit.koma" --out "$ROOT/Examples/Orbit.mp4" --short 1080
"$CLI" variants "$ROOT/Examples/Orbit.koma" --table "$ROOT/Examples/Orbit-versions.csv" --out "$ROOT/Examples" --mp4
codesign --verify --strict --deep "$ROOT/Koma.app"
ditto -c -k --norsrc --keepParent "$ROOT" "$STAGE/package.zip"
unzip -tq "$STAGE/package.zip"
mv -n "$STAGE/package.zip" "$TARGET"
test ! -e "$STAGE/package.zip"
shasum -a 256 "$TARGET"
