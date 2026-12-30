#!/usr/bin/env python3
"""5 分・30 素材・300 カットの実ファイルを書き出して検証する。Python 3、ffprobe、ffmpeg が必要。"""
from array import array
import copy
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid

BUILD = os.environ.get("KOMA_BUILD_DIR", str(Path.home() / "Library/Caches/koma-build"))
CLI = Path(BUILD + "-release") / "release/koma-cli"
COUNT = 300


def create_timeline(folder):
    source = json.loads((folder / "source.koma").read_text())
    reference = json.loads((folder / "fullyear.koma").read_text())
    movies = sorted((m for m in reference["media"] if m["kind"] == "video"), key=lambda m: m["name"])
    assert len(movies) == 30 and all(m["name"] == f"MOV_{500 + i:04}" for i, m in enumerate(movies))
    assert all(m["hasAudio"] and m["duration"] >= 4.8 for m in movies)
    assert {m["fps"] for m in movies} == {30, 60}
    assert sum(m["height"] > m["width"] for m in movies) == 10
    source.update(name="長尺の検証", media=movies, markers=[])
    source["settings"].update(width=1920, height=1080, fps=30)
    tracks = source["tracks"]
    model = next(c for c in tracks[0]["clips"] if "media" in c["content"])
    for track in tracks:
        track["clips"] = []
    for i in range(COUNT):
        # 同じ絵の連続を避け、全 30 素材を 10 回ずつ使う。
        movie = movies[i * 7 % 30]
        clip = copy.deepcopy(model)
        for key in ("animIn", "animOut", "filterID", "transition", "groupID", "lut"):
            clip.pop(key, None)
        clip.update(id=str(uuid.uuid4()), start=i*30, duration=30, sourceStart=0.5 + (i // 30 % 7) / 2,
                    name=movie["name"], content={"media": {"_0": movie["id"]}}, effects=[],
                    motion="none", keyframes={}, speed=1, fit="fill")
        clip["color"]["exposure"] = 0
        clip["audio"].update(volume=1, isMuted=False, fadeIn=0, fadeOut=0)
        if i:
            clip["transition"] = {"type": "dissolve", "duration": 6}
        tracks[0]["clips"].append(clip)
    path = folder / "300.koma"
    path.write_text(json.dumps(source, ensure_ascii=False))
    return path


def export(folder):
    path = create_timeline(folder)
    output = folder / "movie.mp4"
    t = time.monotonic()
    subprocess.run([CLI, "render", path, "--out", output, "--short", "1080", "--format", "h264"],
                   check=True, timeout=1200)
    print(f"Elapsed {time.monotonic()-t:.3f} seconds, size {output.stat().st_size} bytes", flush=True)
    return output



def verify_sound(output):
    # 各カットの中央 0.4 秒を取り出し、テスト音の正側へのゼロ交差を数える。
    rate = 12000
    pcm = subprocess.check_output(["ffmpeg", "-v", "error", "-i", output, "-map", "0:a:0",
                                   "-ar", str(rate), "-ac", "1", "-f", "s16le", "-"], timeout=120)
    samples = array("h", pcm)
    assert abs(len(samples) / rate - COUNT) < 0.05, len(samples) / rate
    errors = []
    for i in range(COUNT):
        part = samples[i*rate + 3600:i*rate + 8400]
        assert max(part) > 1000 and min(part) < -1000, f"Missing sound in cut {i+1}"
        measured = sum(a < 0 <= b for a, b in zip(part, part[1:])) / 0.4
        expected = 260 + (i*7 % 30) * 60
        errors.append(abs(measured - expected))
    print(f"Audio {len(samples) / rate:.4f} s, {len(errors)} cuts, max error {max(errors):.1f} Hz", flush=True)
    assert max(errors) < 6, [(i+1, e) for i, e in enumerate(errors) if e >= 6][:12]


def check_quiet_section(movie, start, duration):
    # 動きの判定は平坦な絵やゆっくりしたパンにも反応するため、原画と 1 コマずつ照合する。
    index = int(start)
    local = round((start - index) * 30)
    count = round(duration * 30)
    assert 3 <= local and local + count <= 27, (start, duration)
    project = json.loads((movie.parent / "300.koma").read_text())
    clip = project["tracks"][0]["clips"][index]
    src = next(m for m in project["media"] if m["id"] == clip["content"]["media"]["_0"])
    def section(path, at, select):
        vf = select + "scale=480:270:force_original_aspect_ratio=increase,crop=480:270"
        buf = subprocess.check_output(["ffmpeg", "-v", "error", "-ss", str(at), "-i", path,
                                      "-an", "-vf", vf, "-frames:v", str(count), "-fps_mode", "passthrough",
                                      "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], timeout=40)
        stride = 480*270*3
        assert len(buf) == count*stride
        return [buf[i:i+stride] for i in range(0, len(buf), stride)]
    ref = section(src["path"], clip["sourceStart"] + local/30, "select='eq(mod(n,2),0)'," if src["fps"] == 60 else "")
    actual = section(movie, index + local/30, "")
    errors = [sum(abs(a-b) for a,b in zip(x,y)) / len(x) for x,y in zip(ref,actual)]
    print(f"Low motion {start:.3f}s, {len(set(actual))}/{count} distinct frames, max RGB error {max(errors):.2f}/255")
    assert len(set(actual)) == count and max(errors) < 4, (start, errors)


def sample_frames(movie, select, inspect=False):
    checks = "blackdetect=d=0.1:pic_th=0.99:pix_th=0.045,freezedetect=n=-62dB:d=0.25," if inspect else ""
    vf = checks + "select='" + select + "',scale=96:54:force_original_aspect_ratio=increase,crop=96:54"
    job = subprocess.run(["ffmpeg", "-nostats", "-loglevel", "info", "-i", movie, "-an", "-vf", vf,
                          "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
                         capture_output=True, check=True, timeout=600)
    if inspect:
        log = job.stderr.decode()
        assert "black_start:" not in log, [s for s in log.splitlines() if "black_start:" in s][:8]
        starts = re.findall(r"freeze_start: ([\d.]+)", log)
        lengths = re.findall(r"freeze_duration: ([\d.]+)", log)
        assert len(starts) == len(lengths), "Unfinished freeze at end of output"
        for start, duration in zip(starts, lengths):
            check_quiet_section(movie, float(start), float(duration))
    stride = 96*54*3
    assert len(job.stdout) % stride == 0
    return [job.stdout[i:i+stride] for i in range(0, len(job.stdout), stride)]


def references(folder):
    data = json.loads((folder / "300.koma").read_text())
    frames = []
    for media in data["media"]:
        fps = int(media["fps"])
        values = sample_frames(media["path"], f"between(n,{fps},{fps*4})*eq(mod(n,{fps//2}),0)")
        assert len(values) == 7, (media["name"], len(values))
        frames.append(values)
    return frames


def verify_picture(output, refs):
    raw = subprocess.check_output(["ffprobe", "-v", "error", "-count_frames", "-show_streams",
                                   "-of", "json", output], timeout=600)
    streams = json.loads(raw)["streams"]
    video, = (s for s in streams if s["codec_name"] == "h264")
    audio, = (s for s in streams if s["codec_name"] == "aac")
    assert abs(float(audio["duration"]) - COUNT) < 0.05, audio["duration"]
    assert (video["width"], video["height"], int(video["nb_read_frames"])) == (1920, 1080, COUNT*30)
    assert video["avg_frame_rate"] == "30/1" and abs(float(video["duration"]) - COUNT) < 0.001
    print(f"Video {video['duration']} s, {video['nb_read_frames']} frames", flush=True)
    frames = sample_frames(output, "eq(mod(n,30),15)", inspect=True)
    assert len(frames) == COUNT
    diffs = []
    for i, frame in enumerate(frames):
        ref = refs[i*7 % 30][i // 30 % 7]
        diffs.append(sum(abs(a-b) for a,b in zip(frame,ref)) / len(frame))
    print(f"Center frames {len(diffs)}, RGB mean error {sum(diffs)/COUNT:.2f}, max {max(diffs):.2f}/255", flush=True)
    assert max(diffs) < 18, [(i+1, round(d,2)) for i,d in enumerate(diffs) if d >= 18][:12]


def main():
    if not CLI.is_file() or not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        raise SystemExit("Release 版の koma-cli と ffmpeg、ffprobe が必要です。")
    with tempfile.TemporaryDirectory(prefix="koma-export-test-") as work:
        folder = Path(work)
        footage = folder / "footage"
        subprocess.run([CLI, "samples", footage, "--photos", "0", "--movies", "30"], check=True, timeout=600)
        for template, seconds, file in [("profile", "60", "source.koma"), ("yearStandard", "300", "fullyear.koma")]:
            subprocess.run([CLI, "auto", template, footage, "--out", folder / file, "--music", "none",
                            "--fast", "--seconds", seconds], check=True, timeout=120)
        output = export(folder)
        verify_sound(output)
        verify_picture(output, references(folder))
        print("PASS: 5 minutes, 300 cuts, mixed frame rates and orientations, 299 dissolves")


if __name__ == "__main__":
    main()

