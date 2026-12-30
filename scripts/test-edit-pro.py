"""Local native timeline operations, with a generated fixture and private event queue."""
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

BUILD = Path(os.getenv("KOMA_BUILD_DIR",Path.home()/"Library/Caches/koma-build"))/"debug"


def drive(root,app):
    def run(text,*expected):
        done = root/"done"
        done.unlink(missing_ok=True)
        request = root/"pending"
        request.write_text(text+"\n")
        request.rename(root/"cmd")
        until = time.monotonic()+90
        while not done.is_file():
            if app.poll() is not None or time.monotonic() > until:
                raise RuntimeError((app.poll(),text))
            time.sleep(0.04)
        response = done.read_text()
        for match in expected:
            assert match in response,(match,response,text)
        assert not any(x in response for x in ("作業中","画像なし","保存エラー","\n? ")),(response,text)
        return response
    target = root/"projects"/"Edit.koma"
    data = json.loads(target.read_text())
    end = max(c["start"]+c["duration"] for t in data["tracks"] for c in t["clips"])
    clip = next(c for c in data["tracks"][0]["clips"] if c["name"].startswith("MOV_"))
    cursor = clip["start"] + 18
    expected = clip["sourceStart"]+0.6
    out = run(f"wait 710\nsize 1320 867\nopen {target}\nwait 640\nidle\nkeymaps\nstate","play false")
    assert out.count("equal true")==5,out
    out = run(f"seek {cursor}\nwait 310\nkey 3 f\nwait 1160\nsource-time\nproof match","source MOV_","ready true")
    requested,observed = re.search(r"request (\S+) current (\S+)",out).groups()
    assert math.isclose(float(requested),expected,abs_tol=0.00002) and abs(float(observed)-expected)<1/30,out
    run("click 978 63\nwait 360\nsource-time","source -")
    print("PASS: Match Frame queued before file open, project frame",cursor,"source seconds",requested,observed)
    first = end//2
    out = run(f"seek {first}\nidle\nkey 38 j\nwait 530\ntransport\nkey 38 j\nwait 430\ntransport\nkey 40 k\nwait 190\ntransport\nkey 37 l\nwait 510\ntransport\nkey 37 l\nwait 410\ntransport\nkey 40 k\nwait 220\ntransport")
    values = [(float(a),int(b)) for a,b in re.findall(r"rate (\S+) player \S+ at (\d+)",out)]
    assert [a for a,b in values]==[-1,-2,0,1,2,0],out
    assert first>values[0][1]>values[1][1] and values[2][1]<values[3][1]<values[4][1],out
    print("PASS: JKL shuttle, rates and frames",values)
    keys = root/"custom.komakeys"
    run(f"ktool keyboard\nwait 680\nclick 286 275\nclick 331 436\nwait 270\nanswer {keys}\nclick 422 120\nwait 170\nproof keys")
    assert json.loads(keys.read_text())["assignments"]["a"]=="toggle"
    run(f"click 781 121\nwait 250\nanswer {keys}\nclick 365 120\nwait 220\nclick 877 121\nwait 340\nkeymaps","active toggle")
    run("close-tool\nwait 780\nkey 0 a\nwait 580\nstate\nkey 0 a\nwait 250\nstate","play true","play false")
    print("PASS: keyboard presets and custom shortcut round-trip")
    # AppKit keeps the search field active in a background sheet. Verify that
    # the strip has focus before sending either mark shortcut.
    run("seek 120\nidle\nktool reel\nwait 1210\nfront\nclick 502 377\nwait 120\ncameras","key true focus false")
    run("key 34 i\nwait 110\nclick 690 380\nwait 180\ncameras","key true focus false")
    run("key 31 o\nwait 290\nproof reel")
    run(f"click 912 424\nwait 300\nclick 814 488\nwait 1500\nstate\nproof preview",f"at 120/{end}","sel 0")
    run("click 631 303\nwait 1240\nclick 907 492\nwait 970\nidle\nsave\nstate tracks\nproof insert","素材テープから挿入","sel 3")
    updated = json.loads(target.read_text())
    inserted = [c for c in updated["tracks"][0]["clips"] if 120<=c["start"]<327]
    assert [(c["start"],c["duration"]) for c in inserted]==[(120,99),(219,90),(309,18)],[(c["start"],c["duration"],c["name"]) for c in inserted]
    run("close-tool\nwait 970\nidle\nkey 6 cmd\nwait 420\nidle\nstate",f"/{end} sel 0")
    run("key 6 cmd shift\nwait 490\nidle\nstate",f"/{end+207} sel 3")
    print("PASS: source tape over three sources, 207 frames, result preview, atomic apply, undo and redo")


def main():
    with tempfile.TemporaryDirectory(prefix="koma-edit-pro-") as tmp:
        root = Path(tmp)
        (root/"projects").mkdir()
        media = root/"angles"
        project = root/"projects"/"Edit.koma"
        subprocess.run([BUILD/"koma-cli","samples",media,"--movies","4","--photos","2"],check=True,timeout=90)
        subprocess.run([BUILD/"koma-cli","auto","profile",media,"--music","none","--fast","--seconds","60","--out",project],check=True,timeout=90)
        # Keep the order stable across APFS directory enumerations.
        data = json.loads(project.read_text())
        order = ["IMG_0100","MOV_0500","MOV_0501","IMG_0101","MOV_0502","MOV_0503"]
        assert {m["name"] for m in data["media"]} >= set(order)
        data["media"].sort(key=lambda m:order.index(m["name"]) if m["name"] in order else 9)
        project.write_text(json.dumps(data))
        log = root/"app.log"
        with log.open("wb") as handle:
            app = subprocess.Popen([BUILD/"KomaApp"],stdout=handle,stderr=handle,env={
                **os.environ,"KOMA_DRIVE":tmp,"KOMA_FOLDER":str(root/"projects")})
            try:
                drive(root,app)
                assert "例外:" not in log.read_text(),log.read_text()[-1200:]
            except Exception:
                print(log.read_text()[-1600:])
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
