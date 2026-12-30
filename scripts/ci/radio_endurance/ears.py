"""Compare the three decoded recordings and remove only complete zero samples for the paired ASR read."""
import hashlib,json,os,subprocess,sys,wave
from pathlib import Path
import numpy as np
root,prior,out=map(Path,sys.argv[1:])
rate=16000
def digest(f):
    with f.open("rb") as s:return hashlib.file_digest(s,"sha256").hexdigest()
def read(p):return json.loads(p.read_text())
def save(name,doc):(out/name).write_text(json.dumps(doc,ensure_ascii=False,allow_nan=False,indent=2)+"\n")
def decode(file,name):
    target=out/(name+".wav")
    subprocess.run(["ffmpeg","-n","-nostdin","-loglevel","error","-xerror","-threads","1","-filter_threads","1",
        "-i",str(file),"-map","0:a:0","-map_metadata","-1","-ac","1","-ar","16000","-c:a","pcm_s16le",str(target)],check=True)
    with wave.open(str(target)) as w:
        assert (w.getnchannels(),w.getsampwidth(),w.getframerate())==(1,2,rate)
        samples=w.readframes(w.getnframes())
    return np.frombuffer(samples,dtype="<i2").astype(np.float64)

def locate(pattern,signal,prior,spread):
    # Search once for each independent utterance. Then search locally for 100 ms windows.
    left=max(0,prior-spread);right=min(len(signal),prior+len(pattern)+spread)
    section=signal[left:right]
    size=1<<(len(section)+len(pattern)-1).bit_length()
    products=np.fft.irfft(np.fft.rfft(section,n=size)*np.conj(np.fft.rfft(pattern,n=size)),n=size)
    energy=np.r_[0,np.cumsum(section*section)]
    denom=np.sqrt(np.dot(pattern,pattern)*np.maximum(1.,energy[len(pattern):]-energy[:-len(pattern)]))
    scores=products[:len(denom)]/denom
    delta=int(np.argmax(scores))
    return left+delta,round(float(scores[delta]),6)

def summary(values):
    return [round(float(v),6) for v in np.percentile(values,[0,5,50,95,100])]

origin=read(root/"episode.json")
tracks={}
evidence=[read(root/"cues.json")["radio"],read(root/"listening.json"),read(root/"output-comparison.json")["summary"]]
rows={}
for n,(name,file) in enumerate([("hls",root/"recording"/"radio.m4a"),("listener",root/"listener.wav"),("device",root/"device.wav")]):
    samples=tracks[name]=decode(file,name)
    active=np.flatnonzero(samples)
    above=np.flatnonzero(np.abs(samples)>100)
    assert digest(file)==evidence[n]["sha256"] and len(above)
    rows[name]=dict(source=digest(file),wav=digest(out/(name+".wav")),frames=len(samples),last_nonzero=int(active[-1]),
            last_above_100=int(above[-1]),trailing_zeros=len(samples)-int(active[-1])-1,
            initial_zeros=int(active[0]),duration_s=len(samples)/rate)
    if n<2:
        doc=read(prior/("listener/" if n else "")/"recognition.json")
        assert doc["recording_sha256"]==rows[name]["source"] and doc["wav_sha256"]==rows[name]["wav"]
assert len(set(r["wav"] for r in rows.values()))==3
full=tracks["listener"]
cut=rows["listener"]["last_nonzero"]+1+rate//2
assert cut<len(full) and not np.any(full[cut:])
pcm=full[:cut].astype("<i2").tobytes()
with wave.open(str(out/"short.wav"),"wb") as w:
    w.setparams((1,2,rate,0,"NONE","not compressed"));w.writeframes(pcm)
with wave.open(str(out/"short.wav")) as w:
    assert np.array_equal(np.frombuffer(w.readframes(w.getnframes()),dtype="<i2"),full[:cut])
trim=dict(frames=cut,original=len(full),removed=len(full)-cut,removed_seconds=(len(full)-cut)/rate,nonzero_removed=int(np.count_nonzero(full[cut:])),
          sha256=digest(out/"short.wav"),pcm_sha256=hashlib.sha256(pcm).hexdigest())
save("tails.json",dict(rate=rate,recordings=rows,paired=trim))
print("recorded tail",rows,trim,flush=True)
details={}
ref=tracks["hls"]
for name in ("listener","device"):
    target=tracks[name]
    segments=[]
    for i,utterance in enumerate(origin["cues"]):
        a,b=round(utterance["begin"]*rate),round(utterance["end"]*rate)
        at,score=locate(ref[a:b],target,a,rate*5)
        lag=at-a
        probes=[]
        for point in range(a,b,1600):
            signal=ref[point:min(b,point+1600)]
            rms=float(np.sqrt(np.mean(signal**2)))
            if rms<.002*32768 or len(signal)<320:continue
            pos,s=locate(signal,target,point+lag,rate//10)
            probes.append(dict(hls=point,destination=pos,relative=pos-point-lag,score=s,rms_dbfs=round(20*np.log10(rms/32768),2)))
        assert len(probes)>3
        segments.append(dict(turn=i+1,start=a,end=b,lag=lag,score=score,local=probes))
    allwindows=[v for q in segments for v in q["local"]]
    start=segments[4]["end"]+segments[4]["lag"]
    end=segments[5]["start"]+segments[5]["lag"]
    before=int(np.flatnonzero(np.abs(target[:start+2000])>33)[-1])+1
    after=start+2000+int(np.flatnonzero(np.abs(target[start+2000:])>33)[0])
    compact=dict(turns=[s["score"] for s in segments],scores=summary([q["score"] for q in allwindows]),
        all=len(allwindows),over09=sum(q["score"]>.90 for q in allwindows),
        outside1ms=sum(abs(q["relative"])>16 for q in allwindows),
        edges=[(r["local"][0]["score"],r["local"][-1]["score"]) for r in segments],
        offset_samples=[q["lag"] for q in segments],pause_begin=before,pause_end=after,pause_duration=(after-before)/rate,
        tail_nonzero=int(np.count_nonzero(target[segments[-1]["end"]+segments[-1]["lag"]+rate//2:])))
    print("compare",name,compact,flush=True)
    details[name]=dict(summary=compact,segments=segments)
save("waveforms.json",details)
