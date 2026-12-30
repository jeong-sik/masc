"""Only replay this project's own captured test broadcasts."""
import sys
import json,hashlib,os,subprocess,shutil,math,runpy,wave,struct
from pathlib import Path
from array import array
mode,temp=sys.argv[1],Path(sys.argv[2])
repo=os.environ["GITHUB_REPOSITORY"]
sha=os.environ["SOURCE"]
folder=temp/"proof"
def read(path):return json.loads(path.read_text())
def save(path,value):path.write_text(json.dumps(value,ensure_ascii=False,indent=2,allow_nan=False)+"\n")
def digest(path):
    with path.open("rb") as fp:
        h=hashlib.sha256()
        for block in iter(lambda:fp.read(1048576),b""):h.update(block)
        return h.hexdigest()
def load(k,i,tag,title,prefix):
    assert i.isdigit()
    meta=json.loads(subprocess.check_output(["gh","api","repos/"+repo+"/actions/runs/"+i]))
    assert meta["conclusion"]=="success" and meta["head_branch"]=="verify/radio-aircheck-av"
    assert meta["display_title"]==title+" · "+tag
    subprocess.run(["gh","run","download",i,"--repo",repo,"--name",prefix+"-"+tag,"--dir",str(temp/k)],check=True)
    assert (temp/k/"source.txt").read_text().split()==[tag,meta["head_sha"]]
    print("source",k,i,tag,meta["head_sha"],flush=True)
    return dict(run=int(i),sha=tag,driver=meta["head_sha"],url=meta["html_url"])
if mode=="fetch":
    origins={
      "short":load("short","52532570385","f6bc7c5bbccd6c5842dfaf1ec303cc2a3e55a0ed","radio-programme","paths"),
      "dialogue":load("dialogue","52590366493","3bc9495cec6243ef38c778a45be65dfc82e44057","radio-feature","paths"),
      "pause":load("pause","52678205996","185ccc90f13c7a23b507de3dac6bfd0edb8f4c0f","radio-feature","paths"),
      "stereo":load("stereo",os.environ["PHASE"],sha,"radio-stereo","stereo")}
    save(folder/"origins.json",origins)
    raise SystemExit
assert mode=="analyse"
sys.path.insert(0,str(Path.cwd()/"scripts"))
from lib.radio_programme_limits import Limits,check
desk=runpy.run_path("scripts/radio-aircheck.py")
recorder=[sys.executable,"-B","scripts/radio-aircheck.py"]
titles={"short":"새벽 산책","dialogue":"방송실의 두 사람","pause":"사라진 3초"}
results={}
def check_diagnostics():
    cases=[["--max-channel-silence-seconds",n] for n in ["nan","0.49","-2","inf"]]
    cases.extend([["--max-mono-loss-db",n] for n in ["NaN","-0.2","inf"]])
    bad=[]
    for flags in cases:
        p=subprocess.run([*recorder,"--analyze",temp/"missing",*flags],capture_output=True,timeout=10)
        assert p.returncode==2 and flags[0] in p.stderr.decode()
        bad.append(flags)
    for target in ("--rtmp-port","--srt-port","--capture-only"):
        p=subprocess.run([*recorder,"--port","1","--channel","main",target,"4567","--max-mono-loss-db","1"],capture_output=True,timeout=10)
        assert p.returncode==2 and b"limits require" in p.stderr
        bad.append([target])
    save(folder/"invalid.json",bad)
check_diagnostics()
for key in ["short","dialogue","pause","mixed","mono","clean","silent"]:
    episode=key in titles
    original=temp/key/"recording" if episode else temp/"stereo"/key/"original"
    trial=temp/("copy-"+key)
    trial.mkdir()
    baseline=read(original/"measurement.json")
    inputs=original/"capture.json"
    for group,file in (("radio","radio.m4a"),("tv","tv.mp4")):
        assert digest(original/file)==baseline[group]["sha256"]
        shutil.copyfile(original/file,trial/file)
    duration=3.5 if episode else 1.
    selection=Limits((-24,-22) if episode else None,-2 if episode else None,{},duration,6)
    if inputs.is_file():
        shutil.copyfile(inputs,trial/"capture.json")
        args=["--max-channel-silence-seconds",str(duration),"--max-mono-loss-db","6"]
        if episode:args+=["--integrated-lufs","-24","-22","--max-true-peak-dbtp","-2"]
        p=subprocess.run([*recorder,"--analyze",trial,*args],capture_output=True,timeout=310)
        if p.returncode and not p.stdout:print("error",key,p.stderr.decode()[-1200:])
        m=read(trial/"measurement.json")
        assert m==json.loads(p.stdout) and p.returncode==int(not m["programme_check"]["within_limits"])
        assert m["capture_verified"] and m["audio_match"] and m["publisher_check"]=="confirmed"
        assert m["programme_check"]==check(selection,m)
        for part in ("tv","radio"):
            assert m[part]["sha256"]==baseline[part]["sha256"]
        if not episode:assert (key=="clean")==m["programme_check"]["within_limits"]
    else:
        # The earliest broadcast predates the capture receipt. Read only
        # the received media, never issue a publisher verdict for it.
        assert key=="short"
        m={"seconds_requested":47}
        profile=dict(fps=30,channels=2,width=1920,height=1080)
        for stream,file in (("tv","tv.mp4"),("radio","radio.m4a")):
            m[stream]=desk["measure"](trial/file,47,profile,video=stream=="tv",channel_meter=True)
        m["programme_check"]=check(selection,m)
    save(folder/(key+".json"),m)
    for stream,file in (("tv","tv.mp4"),("radio","radio.m4a")):
        a=m[stream]
        assert a["sha256"]==baseline[stream]["sha256"]
        raw=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-threads","1","-i",trial/file,"-map","0:a:0","-f","s16le","pipe:1"])
        assert hashlib.sha256(raw).hexdigest()==a["pcm_s16le_sha256"]
    assert m["tv"]["pcm_s16le_sha256"]==m["radio"]["pcm_s16le_sha256"]
    a=m["tv"]
    results[key]=dict(name=titles.get(key,key),seconds=m["seconds_requested"],sha256=a["sha256"],
      verified=m.get("capture_verified"),sample_hash=a["pcm_s16le_sha256"],level=a["integrated_lufs"],peak=a["true_peak_dbtp"],
      channels=a["channel_levels"],policy=m["programme_check"])
    print(key,m.get("capture_verified"),a["integrated_lufs"],a["true_peak_dbtp"],a["channel_levels"],flush=True)
    save(folder/"results.json",results)
if os.environ["PROFILE"].endswith("mac"):raise SystemExit

lab=folder/"listening";lab.mkdir()
shutil.copytree(temp/"copy-mixed",lab/"recording")
data=lab/"data";data.mkdir()
for name in [*results,"results","invalid","origins"]:
    shutil.copyfile(folder/(name+".json"),data/(name+".json"))
raw=subprocess.check_output(["ffmpeg","-nostdin","-v","error","-threads","1","-i",lab/"recording"/"radio.m4a",
                              "-map","0:a:0","-c:a","pcm_s16le","-f","s16le","pipe:1"])
assert len(raw)==4*24*48000 and hashlib.sha256(raw).hexdigest()==results["mixed"]["sample_hash"]
pairs=array("h",raw)
if sys.byteorder!="little":pairs.byteswap()
l=pairs[0::2];r=pairs[1::2];m=array("h",(round((a+b)/2) for a,b in zip(l,r)))
materials={}
for key,samples in [("stereo",pairs),("left",l),("right",r),("mono",m)]:
    path=lab/(key+".wav")
    channels=2 if key=="stereo" else 1
    blob=samples.tobytes()
    with wave.open(str(path),"wb") as writer:
        writer.setparams((channels,2,48000,0,"NONE",""))
        writer.writeframes(blob)
    with wave.open(str(path),"rb") as reader:
        assert reader.getnframes()==24*48000 and reader.getnchannels()==channels
        assert reader.readframes(24*48000)==blob
    # An envelope of actual 20 ms peaks, for inspecting the received signal.
    peaks=None
    if key!="stereo":peaks=[max(abs(k) for k in samples[j:j+960]) for j in range(0,len(samples),960)]
    materials[key]=dict(file=path.name,sha256=digest(path),pcm=hashlib.sha256(blob).hexdigest(),peak=peaks)
levels=results["mixed"]["channels"]
assert levels["mono"]["status"]=="cancelled" and levels["mono"]["cancelled"]>=4
tracks=[]
for key in ("left","right","mono"):
    index=("left","right","mono").index(key)
    span=levels["quiet_frames"][index] if index<2 else levels["mono"]["interval"]
    start,end=span
    source=(l,r,m)[index]
    assert all(abs(s)<=32 for s in source[start:end])
    if key=="mono":
        assert all(l[q]+r[q]==0 for q in range(start,end))
        assert max(l[start:end])>1000
    tracks.append(dict(key=key,fromFrame=start,toFrame=end,start=start/48000,end=end/48000))
save(data/"signals.json",materials)
payload=dict(tests=results,tracks=tracks,signals=materials)
view=Path(__file__).with_name("listen_check.html").read_text()
(lab/"index.html").write_text(view.replace("/*SAMPLE*/",json.dumps(payload,ensure_ascii=False,allow_nan=False).replace("<","\\u003c")))
save(lab/"inventory.json",{str(p.relative_to(lab)):dict(bytes=p.stat().st_size,sha256=digest(p)) for p in lab.rglob("*") if p.is_file()})
