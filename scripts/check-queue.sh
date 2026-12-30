#!/bin/bash
# Test only synthetic media in an isolated parent. Launch two independent queue clients.
set -euo pipefail
bin="$1"
fixture="$2"
dir="$3"
q="$dir/Queue"
test ! -e "$q"
for fmt in h264 hevc; do
  "$bin" queue add "$fixture" --queue "$q" --shared --short 270 --format "$fmt" --captions embed --include-hidden --qc
done
"$bin" queue run --once --queue "$q" --worker A --shared > "$dir/first.log" & first=$!
"$bin" queue run --once --queue "$q" --worker B --shared > "$dir/second.log" & second=$!
wait "$first"
wait "$second"
"$bin" queue list --queue "$q" --shared
python3 - "$q" <<'PY'
import json,pathlib,sys
root=pathlib.Path(sys.argv[1])
folders=list(root.glob('*.komarender'))
assert len(folders)==2
state=[json.loads((f/'ticket.json').read_text()) for f in folders]
assert {s['machine'] for s in state}=={'A','B'},state
for folder,ticket in zip(folders,state):
    assert ticket['state']=='完了' and ticket['attempts']==1
    report=json.loads((folder/'Output'/'QC-output.json').read_text())
    assert report['frames']==60 and report['subtitleTracks']==2
print('Koma: both queue processes completed once and verified 60 frames and 2 subtitle tracks per output.')
PY
