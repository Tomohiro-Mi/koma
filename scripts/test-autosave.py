"""Debug ビルドの TestDriver で、通常のプロジェクトに触れず保存先の切替を検証する。"""
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

build = Path(os.getenv("KOMA_BUILD_DIR", Path.home() / "Library/Caches/koma-build"))
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    chosen = root / "選んだ 場所"
    chosen.mkdir()
    target = root / "変更後.koma"
    copy = root / "コピー.koma"
    app = subprocess.Popen([build / "debug/KomaApp"], env={
        **os.environ, "KOMA_FOLDER": str(root / "default"), "KOMA_DRIVE": tmp,
    })

    def run(commands):
        done = root / "done"
        done.unlink(missing_ok=True)
        pending = root / "pending"
        pending.write_text(commands)
        pending.rename(root / "cmd")
        for _ in range(300):
            if done.exists():
                assert not done.read_text(), done.read_text()
                return
            assert app.poll() is None
            time.sleep(0.1)
        raise TimeoutError(commands)

    def read(path):
        return json.loads(path.read_text())

    try:
        run(f"front\nwait 1200\nanswer {chosen}\nmenu 自動保存先を変更…\nempty\nwait 2000\nfront\nrename 最初\nwait 2200")
        original, = chosen.glob("*.koma")
        before = read(original)
        assert before["name"] == "最初", before["name"]
        run(f"front\nwait 500\nrename 切替中\nanswer {target}\nmenu 自動保存先を変更…\nwait 200\nrename 編集後\nwait 2000")
        assert read(original) == before
        saved = read(target)
        assert saved["name"] == "編集後" and saved["id"] != before["id"]
        run(f"answer {copy}\nsavecopy\nrename 次の編集\nanswer {root}/missing/x.koma\nmenu 自動保存先を変更…\nwait 2000")
        assert read(copy)["name"] == "編集後"
        assert read(target)["name"] == "次の編集"
        run(f"open {original}\nopen {target}\nrename 再開後\nwait 2000")
        assert read(target)["name"] == "再開後" and read(original) == before
        # 保存中のフォルダーを移動し、失敗した編集を別の場所に救出する。
        recovered = root / "救出.koma"
        run(f"open {original}\nwait 300")
        chosen.rename(root / "移動済み")
        run("rename 未保存の編集\nwait 2200")
        assert not original.exists()
        run(f"answer {recovered}\nmenu 自動保存先を変更…\nwait 300")
        assert read(recovered)["name"] == "未保存の編集"
        run("rename 救出後\nwait 2200")
        assert read(recovered)["name"] == "救出後"
        print("PASS: custom folder, autosave, switch, copy, failed switch, reopen, recovery")
    finally:
        app.terminate()
        app.wait(timeout=10)
