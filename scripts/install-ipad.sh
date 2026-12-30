#!/bin/bash
# つないだ iPad に Koma Control を入れる。
#   scripts/install-ipad.sh            … 1 台だけつながっているとき
#   scripts/install-ipad.sh "名前かID"  … 入れる iPad を選ぶとき
# 署名に使うチームは、キーチェーンの Apple Development 証明書から選ぶ。別のチームなら KOMA_TEAM で指定する。
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD="${KOMA_IPAD_BUILD_DIR:-$HOME/Library/Caches/koma-ipad}"
TEAM="${KOMA_TEAM:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F' = ' '/organizationalUnitName/ {print $2; exit}' || true)}"
if [ -z "$TEAM" ]; then echo "署名用の証明書がありません。Xcode の設定の「Accounts」で Apple Account を追加してください。" >&2; exit 1; fi

DEVICE="${1:-}"
if [ -z "$DEVICE" ]; then
  LIST="$(mktemp)"; trap 'rm -f "$LIST"' EXIT
  xcrun devicectl list devices --json-output "$LIST" >/dev/null
  DEVICE="$(python3 -I - "$LIST" <<'PY'
import json, sys
found = []
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    h, c = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if h.get("deviceType") == "iPad" and h.get("reality") == "physical" and c.get("pairingState") == "paired" and c.get("tunnelState") != "unavailable":
        found.append((d["identifier"], d.get("deviceProperties", {}).get("name", "")))
if len(found) > 1:
    print("iPad が複数あります。名前を指定してください　" + "、".join(n for _, n in found), file=sys.stderr)
print(found[0][0] if len(found) == 1 else "")
PY
)"
fi
if [ -z "$DEVICE" ]; then echo "使える iPad が見つかりません。ケーブルでつなぎ、ロックを解除して「信頼」を選んでください。" >&2; exit 1; fi

xcodebuild -quiet -project iPad/KomaControl.xcodeproj -scheme KomaControl -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD" KOMA_TEAM="$TEAM" -allowProvisioningUpdates build
xcrun devicectl device install app --device "$DEVICE" "$BUILD/Build/Products/Release-iphoneos/KomaControl.app"
echo "Koma Control を入れました。"
