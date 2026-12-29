#!/bin/bash
# 独立した2つのテスト群を別々のビルド先で同時に走らせる。
# Core は音の合成と解析が重いので最適化あり、Render は GPU が主役なので増分の効くデバッグビルドで動かす。
# Render は先に1度だけ組み立て、互いに関係のないテスト群を2組に分けて同時に走らせる。
cd "$(dirname "$0")/.."
BASE="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"
LOGS=$(mktemp -d); STATUS=0
# 止まってしまったテストで待ち続けないよう、全体にも上限を設ける
run() { perl -e 'alarm shift; exec @ARGV' "${KOMA_TEST_LIMIT:-240}" swift test --scratch-path "$2" --filter "$1" "${@:3}" >"$LOGS/${1//\//_}.log" 2>&1; }
SUITES="${*:-KomaCoreTests KomaRenderTests}"
halves() {
  swift build --build-tests --scratch-path "$BASE" >"$LOGS/build.log" 2>&1 || return 1
  run "KomaRenderTests.(RefineTests|FilmRenderTests)" "$BASE" --skip-build & local a=$!
  run "KomaRenderTests" "$BASE" --skip-build --skip "RefineTests|FilmRenderTests"; local r=$?
  wait $a && return $r
}
PIDS=()
for s in $SUITES; do
  case $s in
    KomaCore*) run "$s" "$BASE-release" -c release -Xswiftc -enable-testing & ;;
    KomaRenderTests) halves & ;;
    *) run "$s" "$BASE" & ;;
  esac
  PIDS+=($!)
done
for p in "${PIDS[@]}"; do wait "$p" || STATUS=1; done
grep -hE '✘|↳|error:|Koma:|with [1-9][0-9]* tests? in' "$LOGS"/*.log | cut -c1-300 | head -${KOMA_TEST_LINES:-60}
exit $STATUS
