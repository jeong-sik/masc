"""Open the independently received MP4s using the identical product revision on a second OS."""
import hashlib,json,subprocess,sys,time,os
from pathlib import Path
linux,old,out=map(Path,sys.argv[1:4])
direct=json.loads((linux/"direct.json").read_text())
batch=json.loads((linux/"recheck.json").read_text())
result=json.loads((linux/"result.json").read_text())
assert result["source"]==os.environ["SOURCE"] and str(result["parent"])==os.environ["DAMAGED_RUN"]
assert direct["verified"] and not batch["verified"]
files=sorted(old.glob("0-*.mp4"))
assert len(files)==6
tool=[sys.executable,"-B","scripts/radio-check-receiver.py","--reference",linux/"sender","--received"]
receipts=[]
for title,inputs,code,evidence in [
    ("direct",[linux/"received.mp4"],0,direct),
    ("recheck",[*files,linux/"offset.mp4",linux/"wrong.mp4",linux/"sender"/"reference.mp4"],1,batch)]:
    started=time.monotonic()
    check=subprocess.run([*tool,*inputs],capture_output=True,timeout=175)
    elapsed=round(time.monotonic()-started,3)
    (out/(title+".json")).write_bytes(check.stdout)
    print(title,check.returncode,elapsed,check.stderr[-250:],flush=True)
    assert check.returncode==code and not check.stderr
    data=json.loads(check.stdout)
    assert data["verified"]==evidence["verified"] and data["reference"]==evidence["reference"]
    assert len(data["receivers"])==len(evidence["receivers"])==len(inputs)
    for r,want in zip(data["receivers"],evidence["receivers"],strict=True):
        assert r["file"]==want["file"] and r["sha256"]==want["sha256"] and r["verified"]==want["verified"]
        if r["verified"]:
            assert [r[k]["matched_in_order"] for k in ("video","audio")]==[480,750]
        print(r["file"],r["verified"],r.get("error"),flush=True)
    receipts.append(dict(inputs=[i.name for i in inputs],exit=check.returncode,elapsed=elapsed))
(out/"observed.json").write_text(json.dumps(dict(air_run=int(os.environ["AIR_RUN"]),prior=result["parent"],receipts=receipts),indent=2)+"\n")
