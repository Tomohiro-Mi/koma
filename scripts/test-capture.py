"""Exercise Koma's debug recording lifecycle with a local synthetic movie. No privacy dialogs."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

BUILD = Path(os.getenv("KOMA_BUILD_DIR",Path.home()/"Library/Caches/koma-build"))/"debug"

def exercise(root,app):
    def run(command,*matches):
        done = root/"done"
        done.unlink(missing_ok=True)
        pending = root/"pending"
        pending.write_text(command+"\n")
        pending.rename(root/"cmd")
        end = time.monotonic()+90
        while not done.exists():
            if app.poll() is not None or time.monotonic() > end:
                raise RuntimeError((app.poll(),command))
            time.sleep(0.05)
        result = done.read_text()
        for m in matches:
            assert m in result,(m,result,command)
        assert not any(x in result for x in ("画像なし","保存エラー","作業中","\n? ")),(result,command)
        return result
    run("wait 840\nsize 1320 867\nempty\nwait 530\nidle\nktool capture\nwait 590\nproof 01-capture\ndetails","sheet tools")
    run("fake-recording start delay\nwait 260\nfake-recording\nfake-recording stop\nwait 320\nfake-recording",
        "countdown","capture idle takes 0")
    run("fake-recording start\nwait 480\nfake-recording slate\nproof 02-live","capture recording takes 0 marks 1")
    run("fake-recording stop")
    for _ in range(100):
        status = run("wait 190\nfake-recording\ndetails")
        if "capture idle" in status:
            break
    assert "capture idle takes 2 marks 1" in status and "media 2" in status,status
    memo, = (root/"projects"/"収録").glob("*/Session.komarec")
    rows = json.loads(memo.read_text())
    assert len(rows)==2 and all((memo.parent/x["file"]).exists() for x in rows),rows
    info = run("click 377 115\nwait 470\nproof 03-takes\nfake-recording merge\nwait 380\nclose-tool\nwait 520\nidle\nsave\nstate tracks","sync [0, 6]")
    project, = (root/"projects").glob("*.koma")
    doc = json.loads(project.read_text())
    tracks = doc["tracks"]
    assert len(tracks)==4 and len(doc["sequenceBank"])==1, info
    assert [t["clips"][0]["start"] for t in tracks]==[0,6,0,6],tracks
    assert [t["kind"] for t in tracks]==["video","video","audio","audio"]
    run(f"home\nwait 350\nopen {project}\nwait 620\nidle\nproof 04-edited\ndetails","media 2","sheet -")
    print("PASS: countdown cancellation, two fixture writers, slate, take sheet, synchronized tracks and reload")
    tools = run("ktool").split()
    selected = os.getenv("KOMA_SMOKE_TOOLS","mediaLog reconnect offload proxy ingest credentials broadcast").split()
    if selected==["all"]:
        selected = tools
    for name in selected:
        assert name in tools,name
        run(f"ktool {name}\nwait 550\nproof tool-{name}\ndetails","sheet tools")
        run("close-tool\nwait 380\ndetails","sheet -")
        assert (root/f"tool-{name}.png").stat().st_size > 1800
        print("PASS:",name)
    print("PASS: native tool views",len(selected),"of",len(tools))

def main():
    with tempfile.TemporaryDirectory(prefix="koma-recorder-") as tmp:
        root = Path(tmp)
        (root/"projects").mkdir()
        fixture = root/"fixtures"
        subprocess.run([BUILD/"koma-cli","samples",fixture,"--movies","1","--photos","1"],check=True,timeout=90)
        video = next(f for f in fixture.iterdir() if f.suffix.lower()==".mov")
        log = root/"app.log"
        with log.open("wb") as handle:
            app = subprocess.Popen([BUILD/"KomaApp"],stdout=handle,stderr=handle,env={
                **os.environ,"KOMA_DRIVE":tmp,"KOMA_FOLDER":str(root/"projects"),"KOMA_TEST_CAPTURE":str(video)})
            try:
                exercise(root,app)
                assert "例外:" not in log.read_text(),log.read_text()[-1100:]
            except Exception:
                print(log.read_text()[-1400:])
                raise
            finally:
                if app.poll() is None:
                    app.terminate()
                app.wait(timeout=15)
                if dest:=os.getenv("KOMA_SMOKE_DIR"):
                    path = Path(dest)
                    path.mkdir(parents=True,exist_ok=True)
                    for f in [log,*root.glob("*.png")]:
                        shutil.copyfile(f,path/f.name)
if __name__=="__main__":
    main()
