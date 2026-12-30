"""Read the programme at the monitor of the dedicated PulseAudio output sink."""
import json,math,subprocess,wave
import numpy as np
from edition import digest,fetch,store

def aligned(a,b,first):
    # Each half second supplies a separate 200 ms window from its most
    # energetic fifth second. Recover the signed lag from the other file.
    results=[]
    window=9600
    offset=first
    for at in range(0,len(a)-24000,24000):
        block=a[at:at+24000]
        candidates=[(i,np.dot(block[i:i+window],block[i:i+window])) for i in range(0,14401,2400)]
        point,energy=max(candidates,key=lambda r:r[1])
        if energy/window<(.001*32768)**2:
            continue
        query=at+point
        pattern=a[query:query+window]
        start,end=max(0,query+offset-24000),min(len(b),query+offset+window+24000)
        if end-start<window:
            results.append(dict(query=query,ms=round(query/48,3),score=0.,found=False))
            continue
        segment=b[start:end]
        size=1<<(len(segment)+window-1).bit_length()
        dots=np.fft.irfft(np.fft.rfft(segment,n=size)*np.conj(np.fft.rfft(pattern,n=size)),n=size)
        energy_sum=np.concatenate([[0.],np.cumsum(segment*segment)])
        norm=np.sqrt(energy*np.maximum(1.,energy_sum[window:]-energy_sum[:-window]))
        scores=dots[:len(norm)]/norm
        index=int(np.argmax(scores))
        pos=start+index
        score=float(scores[index])
        results.append(dict(query=query,ms=round(query/48,3),score=round(score,6),found=True,
            position=pos,lag=pos-query,peak=int(np.max(np.abs(pattern))),reference_offset=offset))
        if score>.94:offset=pos-query
    return results

def compare(out):
    original=out/"listener.wav"
    sound=out/"device.wav"
    receiver=fetch(out/"mobile.json")
    raw=(out/"sink.pcm").read_bytes()
    assert len(raw)>960000 and len(raw)%2==0
    with wave.open(str(sound),"wb") as wav:
        wav.setparams((1,2,48000,0,"NONE","not compressed"))
        wav.writeframes(raw)
    pcm=np.frombuffer(raw,dtype="<i2").astype(np.float64)
    resampled=subprocess.check_output(["ffmpeg","-nostdin","-loglevel","error","-xerror","-filter_threads","1",
        "-threads","1","-i",str(original),"-ar","48000","-ac","1","-f","s16le","pipe:1"])
    reference=np.frombuffer(resampled,dtype="<i2").astype(np.float64)
    first=lambda x:int(np.flatnonzero(np.abs(x)>=100)[0])
    approach=first(pcm)-first(reference)
    rows=aligned(reference,pcm,approach)
    lags=[item["lag"] for item in rows if item.get("found")]
    steps=[after-before for before,after in zip(lags,lags[1:])]
    peak=float(np.max(np.abs(pcm)))
    minute={"seconds":round(len(pcm)/48000,5),"frames":len(pcm),"rate":48000,"channels":1,
        "maximum_dbfs":round(20*math.log10(peak/32768),3),"sha256":digest(sound),
        "reference":digest(original),"initial_offset":approach,"count":len(rows),
        "scores":[round(float(s),6) for s in np.percentile([r["score"] for r in rows],[0,5,50,95,100])],
        "scores_above_094":sum(r["score"]>.94 for r in rows),
        "offsets_samples":[round(float(x),2) for x in np.percentile(lags,[0,5,50,95,100])],
        "largest_offset_step_samples":max(map(abs,steps)),"nonzero_steps":sum(s!=0 for s in steps),
        "shifts_above_1ms":sum(abs(s)>48 for s in steps),"render_faults":receiver["programmeGaps"]}
    store(out/"output-comparison.json",dict(summary=minute,observations=rows))
    (out/"sink.pcm").unlink()
    print("monitor",minute,flush=True)
