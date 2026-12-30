#!/bin/bash
# Interop smoke tests with real 10-bit media, QuickTime timecode, geometry and system voices.
# All inputs are created in an isolated folder. Nothing is recorded.
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="${KOMA_BUILD_DIR:-$HOME/Library/Caches/koma-build}"
d=$(mktemp -d "${TMPDIR:-/tmp}/koma-fixtures.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
export KOMA_TIMECODE="$d/clock" KOMA_3D_FIXTURES="$d/models" KOMA_COLOR_BARS="$d/signal"
export KOMA_DELIVERY_TESTS="$d/outputs" KOMA_TEST_READBACK=1
export KOMA_LOCAL_VOICES="${KOMA_LOCAL_VOICES:-1}"
mkdir -p "$KOMA_TIMECODE" "$KOMA_COLOR_BARS/tagged" "$KOMA_3D_FIXTURES"
cp Tests/Fixtures/Geometry/* "$KOMA_3D_FIXTURES/"
(cd "$KOMA_3D_FIXTURES"; usdzip panel.usdz panel.usda)
for sec in 12 13; do
  ffmpeg -loglevel error -f lavfi -i 'color=s=160x90:d=1:r=30' -c:v h264 -timecode "01:03:$sec:08" "$KOMA_TIMECODE/$sec.mov"
done
ffmpeg -v error -f lavfi -i 'color=s=160x90:d=2:r=30' -f lavfi -i 'sine=f=380:r=48000:d=2' -f lavfi -i 'sine=f=1430:r=48000:d=2' \
    -map 0:v -map 1:a -map 2:a -c:v h264 -c:a pcm_s24le "$KOMA_TIMECODE/streams.mov"
for t in bt709 arib-std-b67 smpte2084; do
  if [ "$t" = bt709 ]; then space=bt709; prim=bt709; else space=bt2020nc; prim=bt2020; fi
  ffmpeg -v error -f lavfi -i "nullsrc=s=1024x128:d=0.5:r=24,format=yuv422p10le,geq=lum='64+876*X/(W-1)':cb=512:cr=512" \
    -color_trc "$t" -colorspace "$space" -color_primaries "$prim" -c:v prores_ks -profile:v 3 -vendor apl0 \
    -bsf:v "prores_metadata=color_primaries=${prim}:color_trc=${t}:colorspace=$space" -movflags +write_colr "$KOMA_COLOR_BARS/$t.mov"
  ffmpeg -v error -i "$KOMA_COLOR_BARS/$t.mov" -c:v copy -color_trc "$t" -color_primaries "$prim" -colorspace "$space" \
    -movflags +write_colr "$KOMA_COLOR_BARS/tagged/$t.mov"
done
if [ -z "${KOMA_OCIO_DIR:-}" ] && [ "$(uname -m)" = arm64 ]; then
  bash scripts/bundle-color.sh "$d/Color.app"
  export KOMA_OCIO_DIR="$d/Color.app/Contents/Helpers"
fi
if [ -z "${KOMA_AAF_DIR:-}" ]; then
  bash scripts/bundle-aaf.sh "$d/Audio.app"
  export KOMA_AAF_DIR="$d/Audio.app/Contents/Resources/AAF"
fi
swift test -j 2 --scratch-path "$BASE" --filter 'AudioArchiveTests|SoundDesignTests|MasterTests|MulticamFlexTests|StageTests|SpeechRenderTests|ColorGraphTests|ShotGalleryTests|DeliveryFormatTests|RenderQueueTests|ImageSeriesTests|StampTests|SpectralTests|UnitHostTests'
KOMA_COLOR_BARS="$KOMA_COLOR_BARS/tagged" swift test --scratch-path "$BASE" --skip-build --filter 'MasterTests.gradientRoundTrip'

python3 scripts/check-deliveries.py "$KOMA_DELIVERY_TESTS"
bash scripts/check-queue.sh "$BASE/debug/koma-cli" "$KOMA_DELIVERY_TESTS/fixture.koma" "$d"
