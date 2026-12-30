"""デバッグ版の Koma を起動し、koma-cli agent から開いている作品を操作できるかを確かめる。普段の作品と設定には触れない。"""
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

build = Path(os.getenv("KOMA_BUILD_DIR", Path.home() / "Library/Caches/koma-build")) / "debug"
with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
    root = Path(tmp)
    env = {**os.environ, "KOMA_FOLDER": str(root / "default"), "KOMA_DRIVE": tmp,
           "KOMA_AGENT_SOCKET": str(root / "agent.sock"), "KOMA_VERSIONS": str(root / "versions")}

    def cli(*args, ops=None, code=None):
        r = subprocess.run([build / "koma-cli", "agent", *args], env=env, cwd=root, capture_output=True, text=True,
                           timeout=60, input=json.dumps(ops) if ops is not None else "")
        out = json.loads(r.stdout)
        assert (r.returncode == 0) == out["ok"], r
        if code:
            assert not out["ok"] and out["error"]["code"] == code, out
        else:
            assert out["ok"], out
        return out

    assert cli("status")["listening"] is False
    cli("inspect", "--live", code="not_running")
    subprocess.run([build / "koma-cli", "samples", root / "media", "--photos", "2", "--movies", "1"], check=True, capture_output=True)
    cli("new", "a.koma", "--name", "試験")
    cli("new", "b.koma")
    app = subprocess.Popen([build / "KomaApp"], env=env, stderr=subprocess.DEVNULL)

    def run(commands):
        done = root / "done"
        done.unlink(missing_ok=True)
        (root / "pending").write_text(commands)
        (root / "pending").rename(root / "cmd")
        for _ in range(300):
            if done.exists():
                return done.read_text()
            assert app.poll() is None
            time.sleep(0.1)
        raise TimeoutError(commands)

    try:
        run("front\nwait 800")
        cli("status")  # 入れるまでは待ち受けない
        assert not (root / "agent.sock").exists()
        assert "agent true" in run("agent start")
        assert cli("status")["open"] is False
        cli("inspect", "--live", code="nothing_open")
        opened = cli("open", "a.koma")
        assert opened["name"] == "試験" and opened["file"].endswith("a.koma")
        cli("open", "none.koma", code="file_not_found")
        first = cli("inspect", "--live")["project"]["revision"]
        ops = [{"op": "add", "path": "media", "as": "x"}]
        cli("apply", "--live", "--ops", "-", ops=ops, code="invalid_argument")
        photos = sorted((root / "media").glob("*.jpg"))
        ops = [{"op": "add", "path": f"media/{photos[0].name}", "duration": 2, "as": "p"},
               {"op": "add", "path": f"media/{photos[1].name}", "duration": 2, "as": "q"},
               {"op": "transition", "clip": "$q", "id": "dissolve"},
               {"op": "title", "preset": "caption", "text": "外からの編集", "at": 0.5, "duration": 2}]
        trial = cli("apply", "--live", "--ops", "-", "--dry-run", ops=ops)
        assert trial["dry_run"] and cli("inspect", "--live")["project"]["revision"] == first
        done = cli("apply", "--live", "--ops", "-", "--expect", first, "--label", "写真を並べる", ops=ops)
        assert done["undo"] == "AI：写真を並べる" and done["duration"] == 4
        cli("apply", "--live", "--ops", "-", "--expect", first, ops=ops, code="revision_conflict")
        cli("apply", "a.koma", "--ops", "-", ops=ops, code="open_in_app")
        clip = done["steps"][0]["clips"][0]
        cli("select", "--clips", clip)
        state = cli("seek", "--at", "1.5")
        assert state["selection"] == [clip] and abs(state["playhead"] - 1.5) < 0.04
        cli("frame", "--live", "--at", "1.5", "--out", "f.png")
        assert (root / "f.png").stat().st_size > 5000
        # 1 回の編集が、取り消し 1 回分になる
        run("idle")
        cli("undo")
        assert cli("inspect", "--live")["project"]["duration"] == 0
        cli("redo")
        cli("save")
        assert cli("inspect", "--live")["project"]["duration"] == 4
        # 本人の編集は巻き戻さない
        run("rename 本人が変えた名前")
        cli("undo", code="not_agent_edit")
        # 本人が画面を開いている間は、読めるが書けない
        run("ktool agent\nwait 500")
        cli("apply", "--live", "--ops", "-", ops=ops, code="blocked")
        assert cli("inspect", "--live")["project"]["name"] == "本人が変えた名前"
        run("shot agent-tool\nclose-tool\nwait 300")
        if out := os.getenv("KOMA_SHOT"):
            Path(out).write_bytes((root / "agent-tool.png").read_bytes())
        # 開いていない作品はファイルのまま編集できる
        cli("apply", "b.koma", "--ops", "-", ops=ops)
        assert cli("save")["saved"] and json.loads((root / "a.koma").read_text())["name"] == "本人が変えた名前"
        run("agent stop")
        assert cli("status")["listening"] is False and not (root / "agent.sock").exists()
        print("PASS: off by default, open, inspect, trial, apply, conflict, blocked, undo guard, frame, save, stop")
    finally:
        app.terminate()
        app.wait(timeout=10)
