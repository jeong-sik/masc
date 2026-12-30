"""Independent high-resolution timing of known calibration tones.
No encoded video, slot numbers or picture clock enter locate().
"""
import cmath, hashlib, json, math, statistics, subprocess, sys, wave
from array import array
from pathlib import Path

RATE=48000
UNIT=48
T=96
# One forced cut left more than a whole 30 fps picture without PCM.
# Keep both joins away from the search boundary and fit on disjoint ends.
SPAN=150*UNIT
CENTRAL=95*UNIT
STEP=12
HZ=(500,1000,1500)
W={f:[cmath.exp(-2j*math.pi*f*n/RATE) for n in range(T)] for f in HZ}
def save(f,data):
    f.write_text(json.dumps(data,allow_nan=False,separators=(",",":"))+"\n")

def locate(y,before,after):
    # Fit independent phases and amplitudes to the two stationary tones.
    # Search for the best old | optional blank | new sample locations.
    assert len(y)==2*SPAN
    def fit(begin,f):
        length=30*UNIT
        coeff=2*sum(y[n]*W[f][n%T] for n in range(begin,begin+length))/length
        return [(coeff*w.conjugate()).real for w in W[f]]
    old=fit(5*UNIT,before)
    new=fit(2*SPAN-35*UNIT,after)
    p,c=SPAN-CENTRAL,SPAN+CENTRAL
    a=b=0.0
    best_prior=(0,p)
    chosen=None
    for n in range(p,c+1):
        # Difference in squared residual from the silence alternative.
        best_prior=min(best_prior,(a,n))
        choice=(best_prior[0]-b,best_prior[1],n)
        if chosen is None or choice<chosen:chosen=choice
        s=y[n]
        o=old[n%T]
        x=new[n%T]
        a+=o*o-2*s*o
        b+=x*x-2*s*x
    assert p<chosen[1]<=chosen[2]<c
    # Confirm on a separate spectral criterion at two fixed window sizes.
    # Require > -60 dBFS and at least 80% of energy in the new tone
    # for 24 successive starts (0.25 ms apart). Report the first centre.
    S=[0]
    Z=[0j]
    for i,x in enumerate(y):
        S.append(S[-1]+x*x)
        Z.append(Z[-1]+x*W[after][i%T])
    def cross(width):
        ran=0
        for i in range(p,c,STEP):
            energy=S[i+width]-S[i]
            fraction=2*abs(Z[i+width]-Z[i])**2/(width*max(1,energy))
            ran=ran+1 if energy>width*32768**2*1e-6 and fraction>=.80 else 0
            if ran==24:return i-23*STEP+width//2-SPAN
        raise ValueError("No sustained change of tone")
    return dict(old_end=chosen[1]-SPAN,fit=chosen[2]-SPAN,ms2=cross(2*UNIT),ms4=cross(4*UNIT))

def spread(values):
    return dict(min=min(values),median=round(statistics.median(values),6),max=max(values))
def calibrate(root,out):
    # Same codec, rate, channel count and bit rate as the long broadcast.
    # Vary the transition phase, encoder block alignment, level and gap.
    raw=array("h")
    trials=[]
    for i,hz in enumerate(HZ):
        after=HZ[(i+1)%3]
        for gap in [0,1,12,72,240,528,768,960,1440,1920,2304,2688,3072]:
            for k in range(8):
                first=len(raw)//2
                change=SPAN-UNIT*(k%6)+k*3
                phase=[(k+.32*c)*.73 for c in range(2)]
                for n in range(2*SPAN+17*k):
                    f=hz if n<change-gap else after if n>=change else None
                    for ch in range(2):
                        v=0 if not f else round((1980+75*k)*math.sin(n*2*math.pi*f/RATE+phase[ch]+.34*(f==after)))
                        raw.append(v)
                trials.append(dict(start=first,expected=change-SPAN,prior=hz,after=after,gap=gap,phase=k))
    ff=["ffmpeg","-hide_banner","-nostdin","-v","error","-xerror","-threads","1"]
    m4a=out/"calibration.m4a"
    subprocess.run([*ff,"-f","s16le","-ar","48000","-ac","2","-i","pipe:0","-c:a","aac","-b:a","192k",m4a],
                   input=raw.tobytes(),check=True)
    received=array("h",subprocess.check_output([*ff,"-i",m4a,"-ac","2","-ar","48000","-f","s16le","pipe:1"]))
    results=[]
    for test in trials:
        first=test["start"]*2
        for ch in (0,1):
            x=locate(received[first+ch:first+4*SPAN:2],test["prior"],test["after"])
            delta={k:round((x[k]-test["expected"])/UNIT,6) for k in x}
            delta["old_end"]=round(delta["old_end"]+test["gap"]/UNIT,6)
            results.append(dict(**test,ch=ch,detected=x,error_ms=delta))
    errors={k:spread([row["error_ms"][k] for row in results]) for k in results[0]["detected"]}
    assert all(abs(value)<=2.5 for row in results for value in row["error_ms"].values())
    report=dict(count=len(results),input_pcm_sha256=hashlib.sha256(raw.tobytes()).hexdigest(),
        decoded_pcm_sha256=hashlib.sha256(received.tobytes()).hexdigest(),rate=RATE,errors=errors,samples=results)
    save(out/"calibration.json",report)
    print("calibration",len(results),errors,flush=True)
    return errors

def compare(root,pcm,coarse,titles,out):
    assert sys.byteorder=="little"
    assert len(coarse)==len(titles)*2
    errors=calibrate(root,out)
    results=[]
    (out/"audio").mkdir()
    with pcm.open("rb") as src:
        for index,q in enumerate(coarse):
            ref=q["second"]*RATE+q["offset_ms"]*UNIT
            src.seek((ref-SPAN)*4)
            y=array("h",src.read(SPAN*8))[q["channel"]::2]
            chosen=locate(y,q["prior"],q["after"])
            offsets={k:round(q["offset_ms"]+v/UNIT,6) for k,v in chosen.items()}
            image=titles[index//2]
            assert image["minute"]==q["second"]//60+1 and image["before"]==q["prior"] and image["after"]==q["after"]
            m=dict(second=q["second"],channel=q["channel"],prior=q["prior"],after=q["after"],coarse=q["offset_ms"],
                   offset_ms=offsets,gap_ms=round((chosen["fit"]-chosen["old_end"])/UNIT,6),clear=image["clear"])
            if image["clear"]:
                title_ms=image["title_from_minute_ms"]
                m["title_ms"]=title_ms
                m["title_to_audio_ms"]={k:round(v-title_ms,6) for k,v in offsets.items()}
                m["coarse_after_title_ms"]=round(m["coarse"]-title_ms,6)
                m["frame"]=image["frame"]
                # Preserve actual min and max of each 12-sample group,
                # from -20 ms to +80 ms relative to the title change.
                start=SPAN+round((title_ms-m["coarse"]-20)*UNIT)
                assert start>=0 and start+100*UNIT<=len(y)
                m["envelope"]=[[min(y[i:i+STEP]),max(y[i:i+STEP])] for i in range(start,start+100*UNIT,STEP)]
                if not q["channel"]:
                    # No resampling or gain. Two seconds from the verified
                    # decoded stereo stream, centred on the actual first frame.
                    frame=round((q["second"]*1000+title_ms)*UNIT)
                    src.seek((frame-RATE)*4)
                    received=src.read(2*RATE*4)
                    assert len(received)==2*RATE*4
                    location="audio/%03d.wav"%(index//2+1)
                    with wave.open(str(out/location),"wb") as f:
                        f.setparams((2,2,RATE,0,"NONE","not compressed"))
                        f.writeframes(received)
                    with wave.open(str(out/location),"rb") as f:
                        assert f.readframes(2*RATE)==received
                    m["audio"]=dict(path=location,start=frame-RATE,frames=2*RATE,
                       pcm_sha256=hashlib.sha256(received).hexdigest())
            results.append(m)
    valid=[r for r in results if r["clear"]]
    def describe(mode):
        v=[r["title_to_audio_ms"][mode] for r in valid]
        return dict(**spread(v),minus5_to_plus15=sum(-5<=n<=15 for n in v),minus40_to_plus60=sum(-40<=n<=60 for n in v))
    def cautious(row):
        # The extremal observed errors are a sensitivity check on this
        # calibration bank. They do not guarantee a bound on real material.
        values=row["title_to_audio_ms"]
        return all(values[k]-errors[k]["max"]>=-5 and values[k]-errors[k]["min"]<=15 for k in ("fit","ms2","ms4"))
    brief=dict(channels=len(valid),cuts=len(valid)//2,unknown=len(results)-len(valid),calibration=errors,
        coarse=spread([r["coarse_after_title_ms"] for r in valid]),gap=spread([r["gap_ms"] for r in valid]),
        estimates={k:describe(k) for k in ("fit","ms2","ms4")},cautious=sum(cautious(r) for r in valid),
        stereo_max_ms=max(abs(a["offset_ms"]["fit"]-b["offset_ms"]["fit"]) for a,b in zip(results[::2],results[1::2])))
    save(out/"tone-fit.json",dict(summary=brief,positions=results))
    print("estimated",brief,flush=True)
    return brief
