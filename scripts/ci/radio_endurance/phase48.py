"""Check every existing 80 ms window at source rate and with alignment before resampling."""
import hashlib,json,sys,subprocess,math
from pathlib import Path
import numpy as np
source,desk,out=map(Path,sys.argv[1:])
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def save(name,data):(out/name).write_text(json.dumps(data,ensure_ascii=False,allow_nan=False,indent=2))
def load(path):return json.loads(path.read_text())
def mono(path):
    return np.frombuffer(subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1",
        "-i",str(path),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","pipe:1"]),dtype="<i2").astype(float)/32768
def low(samples):
    return np.frombuffer(subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1",
        "-ar","48000","-ac","1","-f","s16le","-i","pipe:0","-ar","16000","-ac","1","-f","s16le","pipe:1"],
        input=np.rint(samples*32768).astype("<i2").tobytes()),dtype="<i2").astype(float)/32768
def rho(a,b):
    assert a.shape==b.shape
    return round(float(np.dot(a,b)/math.sqrt(max(1e-18,np.dot(a,a)*np.dot(b,b)))),6)
def level(a):return round(10*math.log10(max(1e-18,np.mean(a*a))),3)
def spectrum(a,b):
    # Compare spectral shapes without treating sign or phase as loudness.
    window=np.hanning(len(a))
    return rho(np.abs(np.fft.rfft(a*window)),np.abs(np.fft.rfft(b*window)))

folder=source.parent/"ear"
old=load(folder/"heard.json")
windows=load(folder/"windows.json")
record=load(desk/"candidate.json")["recordings"]
assert old["rate"]==16000 and old["article"]==int((out/"recording.txt").read_text())
assert old["frame_ms"]==80 and old["stride_ms"]==40
device=source/"device.wav"
assert sha(device)==old["hashes"]["device"]
heard=mono(device)
results=[]
for index,track in enumerate(record):
    file=desk/f"candidate-spoken_{index:02d}.mp3"
    assert sha(file)==track["sha256"]
    ref=mono(file)
    prior=old["routes"]["device"][index]
    rows=windows["device"+str(index+1)]
    assert len(rows)==prior["windows"]
    offset=round(prior["origin_s"]*16000)*3
    assert 0<offset-4<offset+len(ref)+4<=len(heard)
    candidates=[(rho(ref,heard[o:o+len(ref)]),o) for o in range(offset-4,offset+5)]
    # One shift for the entire file, determined before examining any window.
    full,lag=max(candidates)
    aligned=heard[lag:lag+len(ref)]
    mono_ref,mono_out=low(ref),low(aligned)
    # Construct a negative control by erasing the full 1 second reaction in memory.
    points=[]
    for w in rows:
        ms=w["at_ms"]
        start=round(ms*48)
        ra,rb=ref[start:start+3840],aligned[start:start+3840]
        rc,rd=mono_ref[start//3:start//3+1280],mono_out[start//3:start//3+1280]
        row=dict(start_ms=ms,old16=w["score"],native48=rho(ra,rb),realigned16=rho(rc,rd),
            spectrum=spectrum(ra,rb),reference_dbfs=level(ra),output_dbfs=level(rb),
            muted=rho(ra,np.zeros_like(rb)) if index==2 else None)
        points.append(row)
    results.append(dict(index=index+1,original=prior["title"],sha256=track["sha256"],offset=offset,
        lag=lag,delta_samples=lag-offset,full=full,candidates=candidates,windows=points))
problems=[dict(index=i["index"],**r) for i in results for r in i["windows"] if r["old16"]<.70]
values=[r for i in results for r in i["windows"]]
summary=dict(device_sha256=sha(device),n=len(values),first_misses=problems,threshold=.70,
    counts={k:sum(r[k]>=.70 for r in values) for k in ["old16","native48","realigned16","spectrum"]},
    shifts=[i["delta_samples"] for i in results],origins=[i["lag"] for i in results],
    smallest={k:min(r[k] for r in values) for k in ["old16","native48","realigned16","spectrum"]},
    null_windows=sum(r["muted"] is not None for r in values),null_aligned=sum((r["muted"] or 0)>=.70 for r in values))
save("detail.json",results)
save("measure.json",summary)
print(json.dumps(summary,ensure_ascii=False))
assert len(values)==sum(item["windows"] for item in old["routes"]["device"])
assert summary["counts"]["old16"]==sum(item["aligned"] for item in old["routes"]["device"])
assert summary["null_aligned"]==0 and summary["null_windows"]==len(results[2]["windows"])
