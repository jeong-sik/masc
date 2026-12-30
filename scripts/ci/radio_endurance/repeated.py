"""Inspect audio in both failed captures without re-running either programme."""
import hashlib, json, os, subprocess, sys, wave
from pathlib import Path
from zipfile import ZipFile
import numpy as np

sources=[
  {
    "run": 52822763676,
    "driver": "ad1e301b8e34eaecef40695720974719d638820e",
    "src": "e619b81a42af53e47c3bbb8cd9d466280f95fc46",
    "aid": 18270292791,
    "digest": "sha256:b4ea0bdcd072e89725a07cf7539f364be309bc048558f0cd04ea5799f73bd86f",
    "conclusion": "success"
  },
  {
    "run": 52828609069,
    "driver": "7011be499d2ef09a44f61d62da79498054c64913",
    "src": "e619b81a42af53e47c3bbb8cd9d466280f95fc46",
    "aid": 18273621686,
    "digest": "sha256:1832ff3cff758a67cc8cce76d2a5e5253abe62a958dfe96d281c2074b3f08360",
    "conclusion": "failure"
  },
  {
    "run": 52829493758,
    "driver": "294f0481f7cb03c9c7ad62ee01baece73019fdcb",
    "src": "e619b81a42af53e47c3bbb8cd9d466280f95fc46",
    "aid": 18272609046,
    "digest": "sha256:ad4369f26798e6e86218f60354109f0f03cc522c38fde67e0379e8940ed53c8a",
    "conclusion": "failure"
  }
]
out=Path(sys.argv[1])
repo=os.environ["GITHUB_REPOSITORY"]
hz=44100
def archive(f):
    j=json.loads(subprocess.check_output(["gh","api",f"repos/{repo}/actions/runs/{f['run']}"]))
    assert j['conclusion']==f["conclusion"] and j["head_sha"]==f["driver"] and j["head_branch"]=="verify/radio-aircheck-av"
    p=out.parent/("data-"+str(f["run"])+".zip")
    with p.open("wb") as stream:
        subprocess.run(["gh","api",f"repos/{repo}/actions/artifacts/{f['aid']}/zip"],stdout=stream,check=True)
    with p.open("rb") as g:
        assert "sha256:"+hashlib.file_digest(g,"sha256").hexdigest()==f['digest']
    z=ZipFile(p)
    assert z.read("source.txt").decode().split()==[f['src'],f['driver']]
    return z

def wav(bytes_in):
    b=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1","-i","pipe:0","-ar",str(hz),"-ac","1","-f","s16le","pipe:1"],input=bytes_in)
    return np.frombuffer(b,dtype="<i2").astype(float)
def write(name,pcm):
    target=out/(name+".wav")
    with wave.open(str(target),"wb") as file:
        file.setparams((1,2,hz,0,"NONE","not compressed"))
        file.writeframes(pcm.astype("<i2").tobytes())
def score(a,b):
    return round(float(np.dot(a,b)/max(1.,np.linalg.norm(a)*np.linalg.norm(b))),6)
def energy(a):
    return round(float(20*np.log10(max(1e-6,np.linalg.norm(a)/np.sqrt(len(a))/32768))),3)
def align(monitor,pcm,at,guess,search=2048):
    # Fit the surrounding programme excluding the target block and its neighbours.
    n=5292
    c=at+round(guess)
    a=monitor[at-n:at+n].copy()
    a[n-256:n+256]=0
    lo=max(0,c-n-search)
    b=pcm[lo:min(len(pcm),c+n+search)]
    k=len(a)
    size=1<<(len(b)+k-1).bit_length()
    z=np.fft.irfft(np.fft.rfft(b,n=size)*np.conj(np.fft.rfft(a,n=size)),n=size)[:len(b)-k+1]
    u=np.r_[0.,(b*b).cumsum()]
    idx=np.arange(len(z))
    e=(u[k:]-u[:-k])-(u[idx+n+256]-u[idx+n-256])
    dots=z/np.sqrt(np.maximum(1,e)*max(1.,np.dot(a,a)))
    i=int(np.argmax(dots))
    return lo+i+n,round(float(dots[i]),6)
def detail(a,b,i,k):
    prev=a[i-128:i]
    here=a[i:i+128]
    alt=np.r_[prev,prev]
    left=a[i-2048:i-128]
    right=a[i+128:i+2048]
    # Compare the measured audio and a synthetic repeated block with the same offset.
    return dict(previous=score(prev,b[k-128:k]),current=score(here,b[k:k+128]),
                previous_instead=score(prev,b[k:k+128]),before=score(left,b[k-2048:k-128]),
                after=score(right,b[k+128:k+2048]),observed_pair=score(a[i-128:i+128],b[k-128:k+128]),
                duplicate_control=score(alt,b[k-128:k+128]),level_dbfs=energy(b[k:k+128]))
with archive(sources[0]) as z:
    encoded=[z.read(f"candidate-spoken_{i:02}.mp3") for i in range(5)]
masters=[wav(x) for x in encoded]
digests=[hashlib.sha256(x).hexdigest() for x in encoded]
result=dict(sources=sources,events=[],rate=hz,inputs=digests)
for run in sources[1:]:
    with archive(run) as z:
        m=json.loads(z.read("mobile.json"))
        a=json.loads(z.read("voice-starts.json"))
        o=json.loads(z.read("output-comparison.json"))["summary"]
        taps=wav(z.read("listener.wav"))
        device=wav(z.read("device.wav"))
    assert a["expected"]==digests and a["hz"]==hz and len(taps)==m["frames"]
    assert len(m["traced"])==5 and all(t["scriptIndex"]==i and t["observed"]["sha256"]==digests[i] and t["endedAt"]>t["audio"] for i,t in enumerate(m["traced"]))
    assert len(set(o["offsets_samples"]))==1 and m["missing"]==0
    gaps=m["programmeGaps"]
    assert len(gaps)%2==0
    for q in range(0,len(gaps),2):
        back,forward=gaps[q:q+2]
        assert back["skipped"]==-128 and forward["skipped"]==128 and forward["expected"]==back["expected"]
        stamp=back["expected"]
        at=stamp-m["first"]
        i,event=next((i,v) for i,v in enumerate(m["traced"]) if v["audio"]<stamp/hz<v["endedAt"])
        assert event["rate"]==1
        pos=(stamp/hz-event["args"][0]+event["args"][1])*hz
        mark,s=align(taps,masters[i],at,pos-at)
        k,g=align(taps,device,at,o["offsets_samples"][0]*hz/48000,96)
        lead=taps[at-128:at];second=taps[at:at+128]
        name=f"{run['run']}-{at}"
        x=dict(run=run["run"],frame=stamp,offset=at,clip=i+1,name=name,same_samples=int((lead==second).sum()),levels=[energy(lead),energy(second)],
               browser_lag_from_schedule=round(mark-pos,3),master_correlation=s,monitor_correlation=g,
               master=detail(taps,masters[i],at,mark),device=detail(taps,device,at,k))
        for desc,src,centre in (("web",taps,at),("device",device,k),("input",masters[i],mark)):
            write(name+"-"+desc,src[centre-4410:centre+17640])
        result["events"].append(x)
        print(json.dumps(x),flush=True)
        (out/"comparisons.json").write_text(json.dumps(result,indent=2)+"\n")
assert len(result["events"])==3
