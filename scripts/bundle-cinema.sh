#!/bin/bash
# DCP・IMF 用の圧縮と格納の部品を、版とハッシュを固定したソースから作って同梱する。
# OpenJPEG（BSD 2-Clause）と asdcplib（BSD 3-Clause）。暗号化の機能は含めない。
set -euo pipefail
APP="$1"
CACHE="${KOMA_VENDOR_DIR:-$HOME/Library/Caches/koma-tools}"
ARCH="$(uname -m)"
OPJ=2.5.4; ASD=2_13_2
DONE="$CACHE/cinema-opj$OPJ-asdcp$ASD-$ARCH"
NAMES="opj_compress asdcp-wrap as-02-wrap"
mkdir -p "$CACHE" "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
TMP="$(mktemp -d "$CACHE/koma-cinema.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fetch() {
  local file="$1" hash="$2" url="$3"
  if [ ! -f "$CACHE/$file" ]; then
    curl -fsSL --retry 2 --connect-timeout 12 --max-time 120 -o "$TMP/$file" "$url"
    echo "$hash  $TMP/$file" | shasum -a 256 -c -
    mv "$TMP/$file" "$CACHE/$file"
  fi
  echo "$hash  $CACHE/$file" | shasum -a 256 -c -
}
if [ ! -x "$DONE/as-02-wrap" ]; then
  fetch "openjpeg-$OPJ.tar.gz" a695fbe19c0165f295a8531b1e4e855cd94d0875d2f88ec4b61080677e27188a "https://github.com/uclouvain/openjpeg/archive/refs/tags/v$OPJ.tar.gz"
  fetch "asdcplib-$ASD.tar.gz" ee40998f737d5751cf9157c4c416f2ef4f63fc5bdae579afefbb91a3265e6039 "https://github.com/cinecert/asdcplib/archive/refs/tags/rel_$ASD.tar.gz"
  CMAKE="$(command -v cmake || true)"
  if [ -z "$CMAKE" ]; then
    python3 -m venv "$TMP/venv"
    "$TMP/venv/bin/pip" -q install --only-binary=:all: cmake==4.5.2
    CMAKE="$TMP/venv/bin/cmake"
  fi
  tar xzf "$CACHE/openjpeg-$OPJ.tar.gz" -C "$TMP"
  tar xzf "$CACHE/asdcplib-$ASD.tar.gz" -C "$TMP"
  export MACOSX_DEPLOYMENT_TARGET=26.0
  COMMON="-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5"
  "$CMAKE" -S "$TMP/openjpeg-$OPJ" -B "$TMP/opj" $COMMON -DBUILD_CODEC=ON -DBUILD_THIRDPARTY=ON >"$TMP/opj.log" 2>&1 || { tail -30 "$TMP/opj.log" >&2; exit 1; }
  "$CMAKE" --build "$TMP/opj" -j 4 >>"$TMP/opj.log" 2>&1 || { tail -30 "$TMP/opj.log" >&2; exit 1; }
  "$CMAKE" -S "$TMP/asdcplib-rel_$ASD" -B "$TMP/asd" $COMMON -DWITHOUT_SSL=ON -DWITHOUT_XML=ON >"$TMP/asd.log" 2>&1 || { tail -30 "$TMP/asd.log" >&2; exit 1; }
  "$CMAKE" --build "$TMP/asd" -j 4 --target asdcp-wrap as-02-wrap >>"$TMP/asd.log" 2>&1 || { tail -30 "$TMP/asd.log" >&2; exit 1; }
  mkdir "$TMP/done"
  cp "$TMP/opj/bin/opj_compress" "$TMP/asd/src/asdcp-wrap" "$TMP/asd/src/as-02-wrap" "$TMP/done/"
  cp "$TMP/openjpeg-$OPJ/LICENSE" "$TMP/done/OpenJPEG.txt"
  cp "$TMP/asdcplib-rel_$ASD/COPYING" "$TMP/done/asdcplib.txt"
  if [ -e "$DONE" ]; then echo "作りかけの部品があります。中身を確かめてください　$DONE" >&2; exit 1; fi
  mv "$TMP/done" "$DONE"
fi
for name in $NAMES; do
  # 開発環境のライブラリに頼る実行ファイルは配らない
  if otool -L "$DONE/$name" | tail -n +2 | grep -vE '^\s+/(usr/lib|System)/'; then echo "$name が外部のライブラリを使っています。" >&2; exit 1; fi
  cp "$DONE/$name" "$APP/Contents/Helpers/$name"
  chmod 755 "$APP/Contents/Helpers/$name"
  strip -S -x "$APP/Contents/Helpers/$name" 2>/dev/null || true
  codesign --force --sign - "$APP/Contents/Helpers/$name"
done
cp "$DONE/OpenJPEG.txt" "$DONE/asdcplib.txt" "$APP/Contents/Resources/Licenses/"
"$APP/Contents/Helpers/asdcp-wrap" -V 2>&1 | grep -i asdcp | head -1
