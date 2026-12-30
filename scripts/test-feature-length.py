#!/usr/bin/env python3
"""長編の負荷試験。23.976 fps、5 秒前後のカットを並べて書き出し、長さ・コマ数・音ずれ・メモリを調べる。

既定は 2 時間・約 1,400 カット。CPU と GPU を長時間使うため --yes を付けたときだけ始める。
Release 版の koma-cli、ffmpeg、ffprobe が必要。--dcp で DCP も作る（数倍の時間がかかる）。
"""
import argparse
import copy
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

BUILD = os.environ.get("KOMA_BUILD_DIR", str(Path.home() / "Library/Caches/koma-build"))
CLI = Path(os.environ.get("KOMA_CLI", Path(BUILD + "-release") / "release/koma-cli"))
RATE = 24000 / 1001
MOVIES = 24


def measured(label, *command):
    """/usr/bin/time で実時間と最大メモリを測る。失敗したら全文を出して止める。"""
    job = subprocess.run(["/usr/bin/time", "-l", *map(str, command)], capture_output=True, text=True)
    if job.returncode:
        raise SystemExit(f"{label} が失敗しました\n{job.stdout[-2000:]}\n{job.stderr[-4000:]}")
    seconds = float(re.search(r"([\d.]+) real", job.stderr)[1])
    memory = int(re.search(r"(\d+)\s+maximum resident set size", job.stderr)[1]) / 2**20
    print(f"{label}　{seconds:.1f} 秒　最大メモリ {memory:.0f} MB", flush=True)
    return seconds, memory


def footage(folder):
    """音の高さがカットごとに違う 23.976 fps の素材を作る。"""
    paths = []
    for i in range(MOVIES):
        path = folder / f"SHOT_{i:02}.mov"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24000/1001:duration=12",
                        "-f", "lavfi", "-i", f"sine=frequency={300 + i*50}:sample_rate=48000:duration=12",
                        "-vf", f"hue=h={i*360/MOVIES:.0f}", "-c:v", "h264_videotoolbox", "-b:v", "12M", "-pix_fmt", "yuv420p",
                        "-c:a", "aac", "-b:a", "160k", "-shortest", path], check=True)
        paths.append(path)
    return paths


def timeline(folder, paths, frames):
    media = [{"id": str(uuid.uuid4()).upper(), "kind": "video", "path": str(p), "name": p.stem, "duration": 12.0,
              "width": 1920, "height": 1080, "fps": RATE, "hasAudio": True} for p in paths]
    clips, at, i = [], 0, 0
    while at < frames:
        length = min(96 + i*37 % 49, frames - at)
        m = media[i*7 % MOVIES]
        clips.append({"id": str(uuid.uuid4()).upper(), "name": m["name"], "content": {"media": {"_0": m["id"]}},
                      "start": at, "duration": length, "sourceStart": 0.5 + i % 5})
        at += length
        i += 1
    project = {"formatVersion": 1, "id": str(uuid.uuid4()).upper(), "name": "Feature",
               "settings": {"width": 1920, "height": 1080, "fps": 23.976}, "media": media, "markers": [],
               "tracks": [{"id": str(uuid.uuid4()).upper(), "kind": "video", "name": "メイン", "clips": clips}]}
    path = folder / "Feature.koma"
    path.write_text(json.dumps(project, ensure_ascii=False))
    changed = copy.deepcopy(project)
    first = changed["tracks"][0]["clips"]
    gone = first.pop(1)["duration"]
    for c in first[1:]:
        c["start"] -= gone
    other = folder / "Feature-cut.koma"
    other.write_text(json.dumps(changed, ensure_ascii=False))
    return path, other, clips


def pitch(movie, at, seconds=1.0):
    """指定した時刻の音の高さをゼロ交差で求める。"""
    from array import array
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-ss", f"{at:.4f}", "-i", movie, "-t", str(seconds), "-map", "0:a:0",
                                   "-ar", "12000", "-ac", "1", "-f", "s16le", "-"])
    s = array("h", raw)
    return sum(a < 0 <= b for a, b in zip(s, s[1:])) / (len(s) / 12000)


def check(movie, frames, clips):
    info = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-count_packets", "-show_streams", "-of", "json", movie]))
    video = next(s for s in info["streams"] if s["codec_type"] == "video")
    audio = next(s for s in info["streams"] if s["codec_type"] == "audio")
    assert video["avg_frame_rate"] == "24000/1001", video["avg_frame_rate"]
    assert int(video["nb_read_packets"]) == frames, (video["nb_read_packets"], frames)
    assert abs(float(audio["duration"]) - frames/RATE) < 0.05, audio["duration"]
    step = max(1, len(clips) // 40)
    worst = 0
    for i in list(range(0, len(clips), step)) + [len(clips)-1]:
        c = clips[i]
        if c["duration"] < 60:
            continue
        expected = 300 + (i*7 % MOVIES) * 50
        worst = max(worst, abs(pitch(movie, c["start"]/RATE + 0.7) - expected))
    assert worst < 6, worst
    print(f"{frames} コマ、音 {float(audio['duration']):.3f} 秒、抜き取ったカットの音の差は最大 {worst:.1f} Hz", flush=True)


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--minutes", type=float, default=120)
    a.add_argument("--dcp", action="store_true", help="DCP も作って時間を測る")
    a.add_argument("--yes", action="store_true", help="負荷をかけてよい Mac で実行する")
    o = a.parse_args()
    frames = round(o.minutes * 60 * RATE)
    if not o.yes:
        raise SystemExit(f"{o.minutes:g} 分、{frames} コマを書き出します。長時間の負荷がかかります。始めるには --yes を付けてください。")
    if not CLI.is_file() or not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        raise SystemExit("Release 版の koma-cli と ffmpeg、ffprobe が必要です。")
    need = o.minutes * (0.5 if o.dcp else 0.15) + 2
    free = shutil.disk_usage(tempfile.gettempdir()).free / 1e9
    if free < need * 1.5:
        raise SystemExit(f"空き容量が足りません。{need*1.5:.0f} GB 必要で、残りは {free:.0f} GB です。")
    with tempfile.TemporaryDirectory(prefix="koma-feature-") as work:
        folder = Path(work)
        path, other, clips = timeline(folder, footage(folder), frames)
        print(f"{len(clips)} カット、{frames} コマ", flush=True)
        measured("変更リスト", CLI, "changes", path, other, "--out", folder / "changes.csv")
        seconds, _ = measured("H.264 書き出し", CLI, "render", path, "--out", folder / "movie.mp4", "--short", "1080", "--format", "h264")
        print(f"実時間の {o.minutes*60/seconds:.2f} 倍速", flush=True)
        check(folder / "movie.mp4", frames, clips)
        if o.dcp:
            measured("DCP", CLI, "dcp", path, "--out", folder / "Feature DCP", "--title", "Feature")
    print(f"PASS: {o.minutes:g} 分、{len(clips)} カット")


if __name__ == "__main__":
    main()
