#!/bin/bash
# 部品の見本シートをまとめて描く: scripts/sheets.sh 出力先
cd "$(dirname "$0")/.."
DIR="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"
scripts/build.sh || exit 1
BIN="$(swift build --scratch-path "$DIR" --show-bin-path)/koma-cli"
OUT="${1:-out/sheets}"; mkdir -p "$OUT"
for k in ${2:-scenes transitions effects filters films overlays titles backgrounds}; do "$BIN" sheet "$k" --out "$OUT/$k.png" & done
wait
