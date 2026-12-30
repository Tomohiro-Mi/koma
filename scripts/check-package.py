"""配布用 ZIP を展開した「Koma バージョン」フォルダーを検査。macOS と ffprobe が必要。"""
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys


def check(folder):
    app = folder / "Koma.app"
    resources = app / "Contents/Resources"
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    assert folder.name == f"Koma {version}"
    guide = "Koma-User-Guide-ja.pdf"
    assert (folder / guide).read_bytes() == (resources / "Guide" / guide).read_bytes()
    reference = (folder / "Koma-Comparison.html").read_text()
    chapters = re.findall(r'href="Koma-User-Guide-ja\.pdf#page=(\d+)"', reference)
    assert len(chapters) == 61 and all(3 <= int(page) <= 62 for page in chapters)
    assert len(re.findall(r'<article [^>]*data-status="一部"', reference)) == 17
    for name in ("audio-aaf.py", "pyaaf2.whl"):
        target = folder / "Tools/AAF" / name
        assert target.read_bytes() == (resources / "AAF" / name).read_bytes()
        assert target.stat().st_mode & 0o004
    for path in folder.rglob("*"):
        assert not path.is_symlink(), path
        assert not path.name.startswith((".env", ".git", ".DS_Store")), path
        assert path.suffix.lower() not in {".pem", ".p12", ".pfx", ".key", ".der", ".cer", ".pyc"}, path
        if path.suffix.lower() in {".md", ".csv", ".txt", ".koma", ".komaflow", ".komamesh", ".py"}:
            text = path.read_text()
            assert "/Users/" not in text and "/private/var/folders/" not in text, path
            if path.suffix == ".md":
                for url in re.findall(r"\]\(([^)]+)\)", text):
                    if not url.startswith(("https://", "http://", "#")):
                        assert (path.parent / url.split("#")[0]).is_file(), (path, url)
    examples = folder / "Examples"
    projects = sorted(examples.rglob("*.koma"))
    assert len(projects) == 5 and len(list(examples.rglob("*.mp4"))) == 5
    ids = set()
    for project in projects:
        data = json.loads(project.read_text())
        assert not data["media"] and data["formatVersion"] == 3
        assert data["id"] not in ids
        ids.add(data["id"])
        if project.name == "MotionLab.koma":
            clips = [c for t in data["tracks"] for c in t["clips"]]
            for field, filename in [("graph", "Glow.komaflow"), ("pins", "Wave.komamesh")]:
                preset = json.loads((project.parent / filename).read_text())
                assert any(c.get("composite", {}).get(field) == preset for c in clips)
        movie = project.with_suffix(".mp4")
        info = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-count_frames", "-show_streams", "-of", "json", movie
        ], timeout=120))
        video, = [s for s in info["streams"] if s["codec_type"] == "video"]
        assert video["codec_name"] == "h264"
        assert video["avg_frame_rate"] == "30/1" and int(video["nb_read_frames"]) == 270
        assert abs(float(video["duration"]) - 9) < 0.001
        print("OK", movie.name, video["width"], video["height"], video["nb_read_frames"])
    print(f"Koma {version} verified, {len(ids)} independent projects.")


if __name__ == "__main__":
    if len(sys.argv) != 2 or not __debug__:
        raise SystemExit('python3 scripts/check-package.py "/path/to/Koma 3.3.0"')
    check(Path(sys.argv[1]))
