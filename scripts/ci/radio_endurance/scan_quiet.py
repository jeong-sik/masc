"""Phase sweep of real scheduled cuts. Capture TV and radio, then compare in decoded time."""
import asyncio,hashlib,json,os,re,shutil,statistics,subprocess,sys,time
from array import array
from fractions import Fraction
from itertools import pairwise
from pathlib import Path
import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus

out=Path(sys.argv[1])
from tone_edges import locate,UNIT,RATE,SPAN
from title_frames import W,H,BYTES,mask,anchor
from tempfile import TemporaryDirectory
import math
total=200
count=64
tone=[500,1000,1500]
rows=[]
levels=[]
changes=[]
def save(name,item):
    (out/name).write_text(json.dumps(item,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def percentile(series):
    return {"min":round(min(series),3),"median":round(statistics.median(series),3),
        "p95":round(statistics.quantiles(series,n=100,method="inclusive")[94],3),"max":round(max(series),3)}
import wave,cmath
root=Path(sys.argv[2])
def analyse(events,details,last):
    tv=out/"tv.mp4"
    radio=out/"radio.mp4"
    def digest(path):
        with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
    def stream(p):
        q=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_entries",
          "stream=codec_name,codec_type,width,height,start_pts,time_base,sample_rate,channels:packet=codec_type,pts",
          "-show_packets","-of","json",p]))
        meta={s["codec_type"]:s for s in q["streams"]}
        for kind,s in meta.items():
            v=[p["pts"] for p in q["packets"] if p["codec_type"]==kind]
            base=Fraction(s["time_base"])
            assert all((b-a)*base==(Fraction(1,30) if kind=="video" else Fraction(1024,48000)) for a,b in pairwise(v))
            s.update(packets=len(v),first=v[0],last=v[-1])
        return meta
    data=stream(tv)
    a,v=data["audio"],data["video"]
    assert v["width"]==1920 and v["height"]==1080 and v["packets"]==total*30
    assert a["channels"]==2 and int(a["sample_rate"])==RATE
    alt=stream(radio)
    assert list(alt)==["audio"] and a["packets"]==alt["audio"]["packets"]
    diff=Fraction(v["first"])*Fraction(v["time_base"])-Fraction(a["first"])*Fraction(a["time_base"])
    base=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1","-i"]
    def pcm(path):
        return subprocess.check_output([*base,path,"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","-ar","48000","-ac","2","pipe:1"])
    raw=pcm(tv)
    assert len(raw)>=total*RATE*4 and raw==pcm(radio)
    rec=array("h",raw)
    pixels=json.loads((out/"titles.json").read_text())
    assert len(events)==65 and len(pixels)==64
    blocks=[]
    for i in range(0,len(rec),960):
        samples=rec[i:i+960]
        if len(samples)!=960:break
        peak=max(map(abs,samples))
        rms=math.sqrt(sum(v*v for v in samples)/len(samples))/32768
        blocks.append([i//96,peak,rms])
    runs=[]
    for ms,peak,rms in blocks:
        if rms>.001:continue
        if not runs or runs[-1][1]!=ms:runs.append([ms,ms])
        runs[-1][1]=ms+10
    gaps=[dict(start=a,end=b,duration=b-a) for a,b in runs if b-a>=20]
    reports=[]
    for i,cur in enumerate(pixels):
        assert events[i+1]["frame"]==cur["frame"] and cur["pixels"]>=600
        pos=round((diff+Fraction(cur["frame"],30))*RATE)
        hz=changes[i+1]["hz"]
        old=changes[i]["hz"]
        next_frame=pixels[i+1]["frame"] if i+1<len(pixels) else v["packets"]
        count=(next_frame-cur["frame"])*1600
        at=pos+RATE//2
        sig=rec[2*at:2*(at+4800):2]
        pow=sum(x*x for x in sig)
        scale=sum(x*cmath.exp(2j*math.pi*n*hz/RATE) for n,x in enumerate(sig))
        score=2*abs(scale)**2/len(sig)/max(1,pow)
        middle=rec[2*(pos+2400):2*(pos+count-2400)]
        item=dict(index=i+1,frame=cur["frame"],samples=count,offset_ms=pos/48,target=hz,
             middle_samples=len(middle),middle_nonzero=sum(v!=0 for v in middle),
             middle_peak=max(map(abs,middle)),tone_fraction=score,
             sustained=score>.8 and math.sqrt(pow/len(sig))>32.768)
        try:
            item["edges"]=[{k:round(n/48,6) for k,n in locate(rec[2*(pos-SPAN)+ch:2*(pos+SPAN):2],old,hz).items()} for ch in range(2)]
        except (ValueError,AssertionError) as exc:
            item["edge_error"]=str(exc) or "boundary"
        if not item["sustained"]:
            f=root/f'cue-{i+1:02}.wav'
            with wave.open(str(f),"wb") as w:
                w.setparams((2,2,RATE,0,"NONE","not compressed"))
                w.writeframes(rec[2*(pos-24000):2*(pos+count+24000)].tobytes())
        reports.append(item)
    report=dict(source=os.environ["SOURCE"],tv=digest(tv),radio=digest(radio),
        frames=v["packets"],samples=len(rec),pcm=sha_raw(raw),gaps_ms=gaps,rows=reports,
        detected=sum(r["sustained"] for r in reports),fitted=sum("edges" in r for r in reports))
    (root/"quiet.json").write_text(json.dumps(report,indent=2)+"\n")
    print(report["detected"],report["fitted"],gaps,flush=True)
    for name in ["source.txt","origin.txt","ffmpeg.txt","recording.txt","events.json","titles.json"]:
        shutil.copyfile(out/name,root/name)
def sha_raw(data):return hashlib.sha256(data).hexdigest()
def read(name):return json.loads((out/(name+".json")).read_text())
changes=read("cuts")
analyse(read("events"),read("schedule"),read("final"))
