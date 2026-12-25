#!/bin/bash
# 生成物は同期フォルダーの外（~/Library/Caches）に置く
set -o pipefail
cd "$(dirname "$0")/.."
swift build --scratch-path "${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}" "$@" 2>&1 \
  | grep -vE '^(    |/Applications/Xcode|builtin-)' | grep -E 'error:|warning:|Compiling|Build|Linking' | sort -u | cut -c1-400
exit ${PIPESTATUS[0]}
