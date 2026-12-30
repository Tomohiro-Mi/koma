"""macOS でデバッグ版を実際に操作する。合成素材と一時フォルダーのみを使用する。

swift build --scratch-path "$KOMA_BUILD_DIR"
python3 scripts/test-studio.py
手前に 1320 × 867 ポイントのウインドウを表示する。キーボードはアプリ内でのみ送出。
ffprobe を使える場合は MP4 のトラックとデコード後のフレーム数も照合する。
"""
import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


BUILD = Path(os.getenv("KOMA_BUILD_DIR", Path.home() / "Library/Caches/koma-build")) / "debug"
SRT = """1
00:00:00,200 --> 00:00:02,750
立体に沿ってカメラが移動します。

2
00:00:03,000 --> 00:00:05,000
グラフが現れます。
"""


def verify_movie(movie):
    assert movie.stat().st_size > 8192
    if not shutil.which("ffprobe"):
        print("SKIP: MP4 track and decoded frame counts require ffprobe")
        return
    raw = subprocess.check_output([
        "ffprobe", "-v", "error", "-count_frames", "-show_entries",
        "stream=codec_name,duration,width,height,nb_read_frames", "-of", "json", movie,
    ], timeout=45)
    streams = json.loads(raw)["streams"]
    video, = [s for s in streams if s["codec_name"] == "h264"]
    sound, = [s for s in streams if s["codec_name"] == "aac"]
    assert (video["width"], video["height"], int(video["nb_read_frames"])) == (1920, 1080, 40), streams
    assert abs(float(sound["duration"]) - 40/30) < 0.03, streams
    print("PASS: 40 decoded H.264 frames and AAC audio from the selected range")


def exercise(root, app):
    def run(commands, *expected):
        done = root / "done"
        done.unlink(missing_ok=True)
        pending = root / "pending"
        pending.write_text(commands + "\n")
        pending.rename(root / "cmd")
        end = time.monotonic() + 100
        while not done.exists():
            if app.poll() is not None or time.monotonic() > end:
                raise RuntimeError((app.poll(), commands))
            time.sleep(0.05)
        reply = done.read_text()
        for error in ("メニューなし", "無効:", "保存エラー", "作業中", "\n? "):
            assert error not in reply, (commands, reply)
        for part in expected:
            assert part in reply, (commands, part, reply)
        return reply

    def until(condition, label, query="details"):
        end = time.monotonic() + 90
        while True:
            result = run("wait 240\n" + query)
            if condition(result):
                return result
            if time.monotonic() > end:
                raise TimeoutError((label, result))

    projects = root / "projects"
    run("front\nsize 1320 867\nwait 600\nclick 120 107\nwait 480\ndetails", "sheet create")
    run(f"answer {root}/cancelled\nclick 211 313\nwait 250\nclick 411 373\nwait 560\nfront\ndetails",
        "open false sheet -")
    run("demo\nwait 1050\nidle\nsave\nstate\ndetails", "at 41/270", "open true sheet - tab 図形・3D")
    orbit, = projects.glob("Orbit*.koma")
    assert not list((root / "cancelled").glob("*.koma"))
    # 表を取り込み、直接編集を加えた版と手を加えない版を残す。
    variants = root / "variants"
    variants.mkdir()
    csv = Path(__file__).resolve().parents[1] / "examples/Orbit-versions.csv"
    run("menu 表から差し替え版を作る…\nwait 650\ndetails", "sheet variants")
    run(f"answer {csv}\nclick 878 353\nwait 600\nclick 310 494\nwait 250\nfront\nkey 0 a cmd\ntype Sea\nwait 380")
    run(f"answer {variants}\nclick 884 585")
    until(lambda _: len(list(variants.glob("*/*.koma"))) == 3, "table export")
    files = sorted(variants.glob("*/*.koma"))
    for target, title, name in zip(files, ["Dawn", "Dusk", "Sea"], ["朝焼け", "夕暮れ", "潮の満ち引き"]):
        data = json.loads(target.read_text())
        assert data["name"] == name and title in target.read_text()
    run("wait 480\nclick 887 575\nwait 490\nidle\nstate\ndetails", "sheet -", "at 41/270")
    assert "Dawn" not in orbit.read_text() and "Sea" not in orbit.read_text()
    print("PASS: imported CSV, edited cell, saved 3 variants, preserved original")
    run("seek 42\nmenu カラースコープを表示\nwait 480\ndetails", "scopes true")
    # The reference button is disabled until the video output has supplied its first frame.
    until(lambda s: "scopes true reference true" in s, "scope frame",
          "click 110 103\nwait 350\ndetails")
    run("click 110 103\nwait 220\ndetails", "reference false")
    run("menu Koma ユーザーガイド\nwait 550\nclick 65 95\ntype 複数カメラ\nwait 310\ndetails",
        "guide true")
    run("closeguide\nfront\ndetails", "guide false")
    print("PASS: cancelled folder, editable demo, scopes, before/after reference, guide")

    # キックに 1 打、ピアノロールに D♯2 を置き、9 秒の映像に合わせる。
    run("seek 0\nmenu ビートを作る…\nwait 630\ndetails", "sheet beat")
    midi = root / "trial.mid"
    run("click 251 185\nclick 887 77\nclick 316 114\nwait 285\nclick 271 375\nclick 335 114\nwait 270\n"
        f"answer {midi}\nclick 59 550\nwait 300\nclick 875 551\nwait 640\nidle\nsave\nstate tracks\ndetails",
        "0+270* ビート", "sheet -", "media 1")
    assert midi.read_bytes()[:4] == b"MThd"
    song, = json.loads(orbit.read_text())["media"]
    pattern = json.loads(base64.b64decode(song["path"].removeprefix("builtin:pattern/")))
    lanes = {l["sound"]: l for l in pattern["lanes"]}
    assert lanes["kick"]["steps"][0] > 0 and lanes["bass"]["notes"][0] == 39
    assert pattern["loops"] == 5
    run("menu 音量を測定\nwait 530\nidle\ndetails", "mixer true", "report true")
    print("PASS: beat editor, piano roll, 5-bar MIDI, 9-second clip, loudness measurement")

    run(f"answer {root}/demo.srt\nsrtin\nwait 470\nmenu 台本・一覧を検索\nwait 360\n"
        "click 148 129\nclick 163 187\nwait 310\nstate tracks\ndetails", "at 6/270", "グラフが現れ", "tab 台本・一覧")
    run("key 53 -\nseek 6\nkey 34 i\nseek 45\nkey 31 o\ndetails", "range 6..<46")
    run("menu まとめて書き出す…\nwait 1150\ndetails", "sheet delivery")
    run("click 617 417\nwait 480\ndetails", "sheet -")
    movie = root / "range.mp4"
    run("menu 書き出す…\nwait 650\ndetails", "sheet export")
    run(f"click 296 225\nwait 260\nanswer {movie}\nclick 540 319")
    until(lambda _: movie.exists(), "range export")
    run("wait 500\nclick 606 318\nwait 520\nsave\ndetails", "sheet -")
    verify_movie(movie)
    print("PASS: SRT import, transcript jump, In/Out, delivery and export panels")

    angles = root / "angles"
    run(f"home\nwait 430\nempty\nwait 540\nimport {angles}\nwait 770\nidle\nsave\ndetails", "media 4")
    run("menu 軽量ファイルを作る…\nwait 630\ndetails", "sheet proxies")
    run("key 36 -")
    until(lambda s: "proxies 4 using true converting false" in s, "four proxies")
    run("multicam\nwait 840\ndetails", "sheet multicam")
    until(lambda s: "video angles" in s, "live camera grid", "proof grid")
    print("Grid:", run("front\ncameras", "key true focus false"))
    for x, code, camera in [(150, 19, 2), (306, 20, 3), (450, 21, 4), (534, 18, 1)]:
        point = (x-20) * 150 // 624
        if "key false" in run("cameras"):
            run("front\ncameras", "key true focus false")
        before = run(f"click {x} 429\nwait 240\ncameras", f"at {point}/150", "key true focus false")
        after = run(f"key {code} {camera}\nwait 270\ncameras")
        print("Angle:", before, "=>", after)
        assert f"camera {camera} at " in after, after
    run("click 870 552\nwait 650\nidle\nsave\nstate tracks\ndetails",
        "at 0/150", "5 カット", "0+150 音声 1", "sheet -")
    original, = [p for p in projects.glob("*.koma") if p != orbit]
    first = json.loads(original.read_text())
    video = first["tracks"][0]["clips"]
    assert [c["name"][0] for c in video] == list("12341")
    assert sum(c["duration"] for c in video) == 150
    print("PASS: 4 generated movies, 4 proxies, live grid, camera keys 1-4, 5 cuts, continuous sound")

    run("menu 素材ごとコピー…\nwait 470\ndetails", "sheet collect")
    # The populated list adds 110 points. Font metrics can shift the
    # sheet by a point. Use the default action instead of a pixel offset.
    until(lambda s: "sheet collect" in s and int(s.split()[2]) >= 335, "media inventory")
    archive = root / "archive"
    run(f"answer {archive}\nkey 36 -")
    until(lambda _: any(archive.glob("*/*.koma")), "collected copy")
    bundle, = archive.glob("*/*.koma")
    copied = json.loads(bundle.read_text())
    assert copied["id"] != first["id"] and json.loads(original.read_text())["id"] == first["id"]
    assert len(copied["media"]) == 4
    for item in copied["media"]:
        assert item["path"].startswith("./Media/")
        assert (bundle.parent / item["path"]).read_bytes() == Path(next(
            m["path"] for m in first["media"] if m["id"] == item["id"])).read_bytes()
    run("wait 570\ndetails", "sheet collect")
    run("key 36 -\nwait 450")
    run("details", "sheet -")
    moved = root / "コピーを移動"
    bundle.parent.rename(moved)
    angles.rename(root / "元の素材を移動")
    run(f"open {moved / bundle.name}\nwait 600\nidle\nsave\nstate tracks\ndetails", "at 0/150", "sheet -", "media 4")
    print("PASS: copied original media byte for byte, moved and reopened the self-contained project")


def main():
    with tempfile.TemporaryDirectory(prefix="koma-studio-") as tmp:
        root = Path(tmp)
        for name in ("projects", "archive", "cancelled"):
            (root / name).mkdir()
        (root / "demo.srt").write_text(SRT)
        subprocess.run([BUILD / "koma-cli", "samples", root / "angles", "--photos", "0", "--movies", "4"],
                       check=True, timeout=180)
        log = root / "application.log"
        with log.open("w") as output:
            app = subprocess.Popen([BUILD / "KomaApp"],
                env={**os.environ, "KOMA_FOLDER": str(root / "projects"), "KOMA_DRIVE": tmp},
                stdout=output, stderr=output)
            try:
                exercise(root, app)
                assert "例外:" not in log.read_text(), log.read_text()[-1200:]
            except Exception:
                print(log.read_text()[-1600:])
                raise
            finally:
                if app.poll() is None:
                    app.terminate()
                app.wait(timeout=15)


if __name__ == "__main__":
    main()
