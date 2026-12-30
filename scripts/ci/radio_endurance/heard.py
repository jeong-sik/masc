"""Match each active stretch of each original voice to an independent captured receiver."""
import hashlib,json,sys,subprocess
from pathlib import Path
import numpy as np

source,desk,out=map(Path,sys.argv[1:])
rate=16000
win=1280
hop=640
def load(path):return json.loads(path.read_text())
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def pcm(path):
    data=subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1",
        "-i",str(path),"-map","0:a:0","-ar",str(rate),"-ac","1","-f","s16le","-"])
    return np.frombuffer(data,dtype="<i2").astype(float)/32768
def dump(name,v):
    (out/name).write_text(json.dumps(v,ensure_ascii=False,allow_nan=False,indent=2))
def best(block,signal,low,high):
    # Normalized cross-correlation, at every integer offset in the given interval.
    start,stop=max(0,int(round(low))),min(len(signal),int(round(high))+len(block))
    step=signal[start:stop]
    n=len(block)
    length=1<<(len(step)+n-1).bit_length()
    dots=np.fft.irfft(np.fft.rfft(step,n=length)*np.conj(np.fft.rfft(block,n=length)),n=length)
    sums=np.r_[0.,np.cumsum(step*step)]
    denom=np.sqrt(np.maximum(1e-9,sums[n:]-sums[:-n])*np.dot(block,block))
    scores=dots[:len(denom)]/denom
    i=int(np.argmax(scores))
    return i+start,round(float(scores[i]),6)
def compare(src,signal,near):
    ref=src
    points=[]
    for pos in range(0,len(ref)-win+1,hop):
        rms=float(np.sqrt(np.mean(ref[pos:pos+win]**2)))
        if rms>=10**(-42/20):points.append((pos,rms))
    assert len(points)>=4,points
    anchor_a,anchor_b=round(points[0][0]),round(points[-1][0]+win)
    p,score=best(ref[anchor_a:anchor_b],signal,near+anchor_a-2.5*rate,near+anchor_a+2.5*rate)
    origin=p-anchor_a
    rows=[]
    for pos,rms in points:
        a=pos+origin
        found,corr=best(ref[pos:pos+win],signal,a-.030*rate,a+.030*rate)
        rows.append(dict(at_ms=round(pos/rate*1000,3),rms=round(20*np.log10(rms),2),score=corr,lag_ms=round((found-pos)/rate*1000,3)))
    ok=[r for r in rows if r["score"]>=.70]
    return dict(origin_s=round(origin/rate,5),correlation=score,windows=len(rows),aligned=len(ok),
        matched_first=rows[0]["score"],matched_last=rows[-1]["score"],
        active=[rows[0]["at_ms"],rows[-1]["at_ms"]+win/rate*1000],
        missed_ms=[r["at_ms"] for r in rows if r["score"]<.70],points=rows)

lines=load(source/"script.json")
meta=load(desk/"candidate.json")
assert len(lines)==5 and meta==load(source/"desk.json")
listen=load(source/"listening.json")
outer=load(source/"output-comparison.json")["summary"]
timeline=load(source/"received.json")["voice_waveforms"]
mobile=load(source/"mobile.json")
paths={"hls":source/"recording"/"radio.m4a","web":source/"listener.wav","device":source/"device.wav"}
assert outer["reference"]==listen["sha256"]==sha(paths["web"])
assert outer["sha256"]==sha(paths["device"])
assert sha(paths["hls"])==load(source/"streams.json")["media"]["radio"]["sha256"]
voices=[]
for i,(line,record) in enumerate(zip(lines,meta["recordings"],strict=True)):
    path=desk/f"candidate-spoken_{i:02d}.mp3"
    assert line["sha256"]==record["sha256"]==sha(path)
    voices.append(pcm(path))
results={"article":int((out/"recording.txt").read_text()),"rate":rate,"frame_ms":80,"stride_ms":40,
    "threshold_dbfs":-42,"minimum_correlation":.70,"narrow_lag_ms":30,
    "player_start_log":len(mobile["output"]["started"]),"routes":{},"hashes":{}}
responses={}
for tag,file in paths.items():
    sound=pcm(file)
    results["hashes"][tag]=sha(file)
    near={"hls":0,"web":float(mobile["output"]["started"][0][1]),"device":float(mobile["output"]["started"][0][1])+outer["initial_offset"]/48000}[tag]
    values=[]
    for i,line in enumerate(lines):
        matched=compare(voices[i],sound,(near+line["start"])*rate)
        values.append(dict(index=i+1,title=line["title"],**matched))
        print(tag,i,matched["origin_s"],matched["correlation"],matched["aligned"],matched["windows"],matched["missed_ms"][:18],flush=True)
        if i==2 and matched["correlation"]>.60:
            start=round(matched["origin_s"]*rate)
            audio=sound[start:start+rate]
            assert len(audio)==rate
            subprocess.run(["ffmpeg","-v","error","-threads","1","-ar",str(rate),"-ac","1","-f","s16le","-i","pipe:0",
                "-c:a","pcm_s16le",str(out/(tag+"-reaction.wav"))],input=np.rint(audio*32768).astype("<i2").tobytes(),check=True)
    for data in values:
        responses[tag+str(data["index"])]=data.pop("points")
    results["routes"][tag]=values
    if tag=="hls":
        missing=sound.copy()
        offset=round(timeline[2]["at"]*rate)
        missing[offset:offset+len(voices[2])]=0
        negative=compare(voices[2],missing,offset)
        responses["negative"]=negative.pop("points")
        results["deleted_reaction"]=negative
dump("heard.json",results)
dump("windows.json",responses)
assert results["deleted_reaction"]["aligned"]==0 and results["deleted_reaction"]["correlation"]<.5
assert all(item["correlation"]>.92 for item in results["routes"]["hls"])
assert all(item["aligned"]>0 for item in results["routes"]["hls"])
