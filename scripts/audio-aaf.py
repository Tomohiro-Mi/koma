"""Exchange 48 kHz PCM sound edits. Called with -I -S, no shell or external media."""
import json
import os
import sys
import wave
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().with_name("pyaaf2.whl")))
import aaf2
from aaf2 import components, mobs, essence, mobslots

RATE = 48000
MAX_SAMPLES = RATE * 60 * 60 * 24


def exact(rate):
    """作品のレート（整数か 23.976 のような小数）を、分数と番号の刻みにする。"""
    value = float(rate)
    whole = round(value)
    if abs(value - whole) < 0.0005:
        return Fraction(whole), whole
    return Fraction(whole * 1000, 1001), whole


def stored(rate):
    whole = round(rate)
    return whole if rate == whole else round(float(rate), 3)


def samples(value, rate):
    return int(round(Fraction(value) * RATE / Fraction(rate)))


def write_aaf(manifest, destination):
    doc = json.loads(Path(manifest).read_text(encoding="utf-8"))
    with aaf2.open(destination, "w") as f:
        cut = f.create.CompositionMob(doc["name"])
        f.content.mobs.append(cut)
        cut.usage = "Usage_TopLevel"
        rate, base = exact(doc["fps"])
        clock = cut.create_timeline_slot(rate)
        clock.name = "TC"
        tc = f.create.Timecode(fps=base, drop=False, length=int(round(doc["length"] * rate / RATE)))
        tc.start = doc["origin"]
        clock.segment = tc
        for lane in doc["lanes"]:
            for side in ("L", "R"):
                name = lane["name"] + "." + side
                row = cut.create_empty_sequence_slot(RATE, media_kind="sound")
                row.name = name
                pos = 0
                for item in lane["cuts"]:
                    length = item["length"]
                    date = item["at"]
                    if date < pos or length < 1:
                        raise ValueError("音声編集点が重複しています")
                    if pos < date:
                        row.segment.components.append(f.create.Filler("sound", date - pos))
                    media = f.create.MasterMob(item["name"] + "." + side)
                    f.content.mobs.append(media)
                    source = media.import_audio_essence(item["file"] + "." + side + ".wav", RATE)
                    if item["start"] + length > source.segment.length:
                        raise ValueError("音声データが編集点より短くなっています")
                    clip = media.create_source_clip(source.slot_id, start=item["start"], length=length, media_kind="sound")
                    row.segment.components.append(clip)
                    pos = date + length
                if pos < doc["length"]:
                    row.segment.components.append(f.create.Filler("sound", doc["length"] - pos))
                row.segment.length = doc["length"]
        if doc["marks"]:
            events = f.create.EventMobSlot(len(cut.slots) + 1, "Markers")
            events.edit_rate = rate
            seq = f.create.Sequence(media_kind="DescriptiveMetadata")
            for m in sorted(doc["marks"], key=lambda e: e["frame"]):
                event = f.create.DescriptiveMarker()
                event["Position"].value = m["frame"]
                event["Comment"].value = m["text"]
                event.length = 1
                seq.components.append(event)
            events.segment = seq
            cut.slots.append(events)


def stereo(left, right, dest):
    with wave.open(left, "rb") as a, wave.open(right, "rb") as b:
        if a.getnchannels() != 1 or b.getnchannels() != 1 or a.getparams() != b.getparams():
            return False
        width = a.getsampwidth()
        with wave.open(dest, "wb") as out:
            out.setnchannels(2)
            out.setsampwidth(width)
            out.setframerate(a.getframerate())
            while True:
                l = a.readframes(RATE)
                r = b.readframes(RATE)
                if not l and not r:
                    break
                if len(l) != len(r):
                    raise ValueError("左右の音声の長さが合いません")
                data = bytearray(2 * len(l))
                for k in range(width):
                    data[k::width*2] = l[k::width]
                    data[width+k::width*2] = r[k::width]
                out.writeframesraw(data)
    return True


def joined(lanes):
    i = 0
    while i < len(lanes):
        lane = lanes[i]
        i += 1
        if i < len(lanes) and lane["name"].endswith(".L") and lanes[i]["name"] == lane["name"][:-2] + ".R":
            x, y = lane["cuts"], lanes[i]["cuts"]
            if len(x) == len(y) and all(all(l[k] == r[k] for k in ("start", "at", "length")) for l, r in zip(x, y)):
                merged = []
                for j, (l, r) in enumerate(zip(x, y)):
                    dest = "stereo-%d-%d.wav" % (i, j)
                    if not stereo(l["file"], r["file"], dest):
                        break
                    name = l["name"]
                    if name.endswith(".L"):
                        name = name[:-2]
                    merged.append(dict(l, name=name, file=dest))
                if len(merged) == len(x):
                    yield dict(lane, name=lane["name"][:-2], cuts=merged)
                    i += 1
                    continue
        yield lane


def read_aaf(path, manifest, fallback):
    # Only embedded linear PCM is opened. Locator paths, network references and plug-ins are never followed.
    with aaf2.open(path, "r") as f:
        cut = next(f.content.toplevel(), None)
        if cut is None:
            cut = next(f.content.compositionmobs(), None)
        if cut is None:
            raise ValueError("コンポジションが見つかりません")
        origin, rate, length = 0, exact(fallback)[0], 0
        tracks, marks, warnings, cache = [], [], set(), {}
        spent = 0
        if len(cut.slots) > 2048:
            raise ValueError("トラック数が上限を超えています")
        for row in cut.slots:
            if isinstance(row.segment, components.Timecode):
                near, base = exact(row.edit_rate)
                if 1 <= base <= 240 and abs(near - Fraction(row.edit_rate)) < Fraction(1, 100):
                    rate = near
                    origin = row.segment.start
                else:
                    warnings.add("端数フレームレートを指定 fps に変換")
        for row in cut.slots:
            if isinstance(row, mobslots.EventMobSlot):
                parts = row.segment.components if isinstance(row.segment, components.Sequence) else [row.segment]
                for event in parts:
                    if isinstance(event, components.CommentMarker):
                        frame = int(round(int(event["Position"].value) * rate / Fraction(row.edit_rate)))
                        marks.append(dict(frame=frame, text=event["Comment"].value or ""))
                continue
            if not isinstance(row, mobslots.TimelineMobSlot):
                continue
            if row.media_kind.lower() != "sound":
                if row.media_kind.lower() != "timecode":
                    warnings.add("映像・制御トラックは対象外")
                continue
            lane = dict(name=row.name or "Audio %d" % (len(tracks)+1), cuts=[])
            pos = 0
            segments = row.segment.components if isinstance(row.segment, components.Sequence) else [row.segment]
            if len(segments) > 100000:
                raise ValueError("編集点が上限を超えています")
            for item in segments:
                duration = int(item.length or 0)
                if isinstance(item, components.Transition):
                    pos -= duration
                    warnings.add("クロスフェードの処理を省略")
                    continue
                at = samples(pos, row.edit_rate)
                pos += duration
                count = samples(pos, row.edit_rate) - at
                if isinstance(item, components.Filler):
                    continue
                if isinstance(item, components.OperationGroup):
                    warnings.add("入力の音量・エフェクトの処理を省略")
                    item = next(iter(item.segments), None)
                if not isinstance(item, components.SourceClip) or count < 1:
                    warnings.add("非対応の編集点を省略")
                    continue
                if min(at, count) < 0 or at + count > MAX_SAMPLES:
                    raise ValueError("24時間を超えるか、負の時刻を含む編集です")
                clip = item
                title = item.mob.name if item.mob else None
                start = 0
                source = None
                for depth in range(8):
                    if not isinstance(clip, components.SourceClip) or not clip.mob or not clip.slot:
                        break
                    start += samples(clip.start, clip.slot.edit_rate)
                    if isinstance(clip.mob, mobs.SourceMob):
                        source = clip.mob
                        break
                    clip = clip.slot.segment
                if source is None or not isinstance(source.descriptor, essence.PCMDescriptor) or source.essence is None:
                    warnings.add("外部リンクまたは非 PCM の音を省略")
                    continue
                key = str(source.mob_id)
                if key not in cache:
                    desc = source.descriptor
                    sr, channels, bits = int(float(desc["SampleRate"].value)), desc["Channels"].value, desc["QuantizationBits"].value
                    if not (8000 <= sr <= 192000 and channels in (1,2) and bits in (16,24,32)):
                        warnings.add("非対応のチャンネル数・標本形式を省略")
                        continue
                    spent += int(desc.length)*channels*(bits//8)
                    if spent > 64*1024**3 or desc.length < 1 or desc.length > 24*3600*sr:
                        raise ValueError("音声データが長すぎます")
                    cache[key] = "audio-%d.wav" % len(cache)
                    source.export_audio(cache[key])
                lane["cuts"].append(dict(name=title or "Audio", file=cache[key], at=at, length=count, start=start))
                length = max(length, at+count)
            if lane["cuts"]:
                tracks.append(lane)
                length = max(length,samples(pos,row.edit_rate))
        lanes = list(joined(tracks))
        if not lanes:
            raise ValueError("読み込める内蔵 PCM 音声がありません")
        doc = dict(name=cut.name or "Audio", fps=stored(rate), origin=origin, length=length, lanes=lanes, marks=marks, notes=sorted(warnings))
        Path(manifest).write_text(json.dumps(doc,ensure_ascii=False),encoding="utf-8")


if __name__ == "__main__":
    if sys.argv[1] == "write":
        write_aaf(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "read":
        read_aaf(sys.argv[2], sys.argv[3], float(sys.argv[4]))
    else:
        raise SystemExit("不明な処理です")

