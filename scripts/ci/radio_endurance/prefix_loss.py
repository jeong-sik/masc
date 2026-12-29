"""Check a real interrupted receiver with exactly 1 or 47 audio packets removed at its head."""
import collections,hashlib,importlib.util,json,shutil,subprocess,sys,tempfile,time
from pathlib import Path

data,out=map(Path,sys.argv[1:])
def load(name,root):
    spec=importlib.util.spec_from_file_location(name,root/"addons/tests/radio_link_receivers.py")
    module=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
def sha(f):
    with f.open("rb") as fd:
        return hashlib.file_digest(fd,"sha256").hexdigest()
def save(file,obj):
    file.write_text(json.dumps(obj,indent=2,ensure_ascii=False,allow_nan=False)+"\n")

versions=[("before",load("previous",Path.cwd()/"before")),("after",load("updated",Path.cwd()))]
station=data/"webkit"
entries=json.loads((station/"links.json").read_text())
def fresh(name):
    row=next(t for t in entries if t["name"]==name)
    return {k:row[k] for k in ("name","receiver_exit","sender_exit","sender")}
baseline=next(t for t in entries if t["name"]=="interrupted")
file=station/"interrupted.mp4"
source=station/"recording/tv.mp4"
assert sha(source)==json.loads((station/"recording/measurement.json").read_text())["tv"]["sha256"]
assert file.stat().st_size==baseline["bytes"]
packet_list=versions[1][1].packets
def payload(segments):
    return [p["data_hash"] for p in segments]
original=packet_list(file)
summary=dict(origin=sha(file),master=sha(source),original=len(original["audio"]),cases=[])
run=["ffmpeg","-nostdin","-loglevel","error","-xerror","-n","-threads","1"]
for lost in (0,1,47):
    observed=file
    if lost:
        observed=out/("minus-"+str(lost)+".mp4")
        subprocess.run([*run,"-copyts","-i",file,"-map","0","-c","copy","-bsf:a",f"noise=amount=0:drop=lt(n\\,{lost})",
            "-avoid_negative_ts","disabled",observed],check=True)
    current=packet_list(observed)
    assert payload(current["video"])==payload(original["video"])
    assert payload(current["audio"])==payload(original["audio"])[lost:]
    at=float(current["audio"][0]["pts_time"])
    assert abs(at-float(original["audio"][lost]["pts_time"]))<0.0011
    # Keep both real 4-second recordings. A broken RTMP must not hide
    # the SRT diagnostic or change the expected video/AAC on the other link.
    for version,test in versions:
        label=version+"-"+str(lost)
        with tempfile.TemporaryDirectory() as folder:
            dest=Path(folder)
            (dest/"recording").mkdir()
            shutil.copyfile(source,dest/"recording"/"tv.mp4")
            for name in ("srt","rtmp"):
                shutil.copytree(station/("reference-"+name),dest/("reference-"+name))
                shutil.copyfile(station/(name+".mp4"),dest/(name+".mp4"))
            shutil.copyfile(station/"srt-interrupted.mp4",dest/"srt-interrupted.mp4")
            shutil.copyfile(observed,dest/"interrupted.mp4")
            rows=[fresh("interrupted"),fresh("srt-interrupted")]
            accepted=False;error=""
            try:
                test.compare(dest,24,rows)
                accepted=True
            except AssertionError as exc:
                error=str(exc)
            saved=dest/"links.json"
            diagnostic=json.loads(saved.read_text()) if saved.exists() else []
            if diagnostic:save(out/(label+".json"),diagnostic)
            result=dict(version=version,lost=lost,bytes=observed.stat().st_size,sha256=sha(observed),first_audio=at,
                pictures=len(current["video"]),packets=len(current["audio"]),accepted=accepted,
                recorded=len(diagnostic),error=error[:550])
            print("prefix",result,flush=True)
            summary["cases"].append(result)
            save(out/"summary.json",summary)
            if not lost:assert accepted
            if lost and version=="after":
                assert not accepted and len(diagnostic)==2
                broken,ok=diagnostic
                assert broken["name"]=="interrupted" and broken["failure"] and broken["audio"]["first_pts_s"]==at
                assert broken["audio"]["received"]==len(original["audio"])-lost and broken["video"]["contiguous_matches"]==96
                assert ok["name"]=="srt-interrupted" and "failure" not in ok and ok["audio"]["contiguous_matches"]==ok["audio"]["received"]
assert len(summary["cases"])==6
