"""Run two readers on one immutable recording. Re-read the intact and incomplete relay files."""
import json,os,resource,runpy,sys,time
from pathlib import Path

station=Path(sys.argv[1])
relay=Path(sys.argv[2])/"chromium"
out=Path(sys.argv[3])
inputs=dict(width=1920,height=1080,fps=30,channels=2)
prev=runpy.run_path("earlier/scripts/radio-aircheck.py")["measure"]
new=runpy.run_path("scripts/radio-aircheck.py")["measure"]
results=dict(source=os.environ["SOURCE"],previous=os.environ["OLD"],input_runs=[os.environ["SOAK"],os.environ["RELAY"]],trials=[],negative={})
def save():
    (out/"meter.json").write_text(json.dumps(results,indent=2)+"\n")
original=json.loads((station/"recording"/"measurement.json").read_text())
def timing():
    t=resource.getrusage(resource.RUSAGE_CHILDREN)
    return time.monotonic(),t.ru_utime+t.ru_stime
def one(kind):
    wall,cpu=timing()
    received={}
    for name,item in (("tv","tv.mp4"),("radio","radio.m4a")):
        file=station/"recording"/item
        report=prev(file,300,video=name=="tv") if kind=="before" else new(file,300,inputs,video=name=="tv")
        received[name]=report
    end,c=timing()
    row=dict(version=kind,wall_s=round(end-wall,3),cpu_s=round(c-cpu,3),
             equal={name:original[name]==got for name,got in received.items()},results=received)
    print(kind,row["wall_s"],row["cpu_s"],row["equal"],flush=True)
    results["trials"].append(row)
    save()
    assert all(row["equal"].values()),row
def reject(k,path,t,video=True,params=inputs):
    try:
        new(path,t,params,video=video)
    except ValueError as e:
        results["negative"][k]=str(e)
        save()
        print(k,e,flush=True)
        assert "incomplete" in str(e)
    else: raise AssertionError("accepted "+k)
# A four second interruption, a 479-frame capture of a 480-frame
# programme, a mismatched channel layout and a short audio-only file.
reject("interrupted",relay/"interrupted.mp4",16)
reject("last_picture",relay/"rtmp.mp4",16)
reject("wrong_layout",relay/"recording"/"radio.m4a",24,False,{**inputs,"channels":1})
reject("short_audio",relay/"recording"/"radio.m4a",25,False)
# Run in both orders to reduce the effect of warming caches.
for version in ("before","after","after","before"):one(version)
