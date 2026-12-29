"""Decode the exact saved MP4s from an earlier live JPEG comparison. Keep original acceptance results."""
import os,sys,hashlib,subprocess,json
from fractions import Fraction
from pathlib import Path
from array import array

root,out=map(Path,sys.argv[1:])
repo=os.environ["GITHUB_REPOSITORY"]
run=os.environ["AIR_RUN"]
src=os.environ["SOURCE"]
assert run.isdecimal()
meta=json.loads(subprocess.check_output(["gh","api","repos/"+repo+"/actions/runs/"+run]))
assert meta["conclusion"] in ("failure","success") and meta["display_title"]=="radio-jpeg · "+src
assert meta["head_branch"]=="verify/radio-aircheck-av"
subprocess.run(["gh","run","download",run,"--repo",repo,"--name","encoding-"+src,"--dir",root],check=True)
assert (root/"source.txt").read_text().split()==[src,meta["head_sha"]]
summary=json.loads((root/"summary.json").read_text())
summary.update(origin=int(run),driver=meta["head_sha"],original_conclusion=meta["conclusion"])
def channels(path):
    report=json.loads(subprocess.check_output(["ffprobe","-v","error","-of","json","-show_packets","-show_streams","-show_entries",
       "stream=codec_type,time_base,width,height,sample_rate,channels:packet=codec_type,pts,duration",path]))
    data={}
    for stream in report["streams"]:
        track=stream["codec_type"]
        packets=[p for p in report["packets"] if p["codec_type"]==track]
        unit=Fraction(stream["time_base"])
        scale=Fraction(1,30) if track=="video" else Fraction(1024,48000)
        gap=[i for i,p in enumerate(packets[1:],1) if (p["pts"]-packets[i-1]["pts"])*unit!=scale]
        data[track]=dict(count=len(packets),first_us=round(1e6*packets[0]["pts"]*unit),
           stop_us=round(1e6*(packets[-1]["pts"]+packets[-1]["duration"])*unit),gaps=gap,stream=stream)
    return data
def spectrum(samples):
    # Each 10 ms spans exactly five periods of the 500 Hz control.
    import cmath,math
    template=[cmath.exp(-2j*math.pi*j*500/48000) for j in range(480)]
    data=[]
    for i in range(0,len(samples)-479,480):
        y=samples[i:i+480]
        strength=sum(p*p for p in y)
        known=abs(sum(a*b for a,b in zip(y,template)))**2*2/(480*max(1,strength))
        z=sum(a<=0<b for a,b in zip(y,y[1:]))
        data.append(dict(ms=i//48,rms=round(10*math.log10(max(1,strength)/480/32768**2),3),energy=round(known,6),rises=z))
    usable=[q for q in data if q["energy"]>=.95 and q["rms"]>-60]
    return dict(blocks=len(data),first=data[:8],last=data[-4:],known=len(usable),weak_or_different=[q for q in data if q["energy"]<.95 or q["rms"]<=-60][:18])
def inspect(file,seconds):
    command=["ffmpeg","-v","error","-nostdin","-xerror","-filter_threads","1","-threads","1","-i",file]
    raw=subprocess.check_output([*command,"-map","0:v:0","-vf","scale=64:36:flags=area",
        "-c:v","rawvideo","-threads:v","1","-fps_mode:v","passthrough","-enc_time_base:v","1:90000",
        "-f","framehash","-hash","sha256","pipe:1"],text=True)
    entries=[line.split(",") for line in raw.splitlines() if line and not line.startswith("#")]
    v=[int(x[2]) for x in entries]
    assert len(v)==30*seconds and all(y-x==3000 for x,y in zip(v,v[1:]))
    samples=array("h",subprocess.check_output([*command,"-map","0:a:0","-ac","1","-ar","48000","-f","s16le","pipe:1"]))
    hz=sum(a<=0<b for a,b in zip(samples,samples[1:]))*48000/len(samples)
    window=48000
    cycle=lambda y:sum(a<=0<b for a,b in zip(y,y[1:]))
    rates=[cycle(samples[i:i+window]) for i in range(0,len(samples)-window+1,window)]
    info=channels(file)
    strict=abs(hz-500)<2 and abs(len(samples)-48000*seconds)<=1024
    print(file.name,round(hz,4),len(samples),rates,info,strict,flush=True)
    return dict(length=file.stat().st_size,sha256=hashlib.sha256(file.read_bytes()).hexdigest(),frames=len(v),
        sample_count=len(samples),energy=spectrum(samples),strict=strict,track=info,per_second=rates,hz=round(hz,3),equal_neighbors=sum(x[5]==y[5] for x,y in zip(entries,entries[1:])))
assert len(summary["rows"])==12
for i,t in enumerate(summary["rows"]):
    assert t["trial"]=="%02d"%(i+1)
    row=inspect(root/(t["trial"]+".mp4"),16)
    if "clip" in t:assert all(row[k]==v for k,v in t["clip"].items())
    t["clip"]=row
    (out/"summary.json").write_text(json.dumps(summary,indent=2)+"\n")
print("original predicate",sum(q["clip"]["strict"] for q in summary["rows"]),flush=True)
