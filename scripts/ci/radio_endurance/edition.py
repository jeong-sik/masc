"""Keep the public listening tap separate from the transmitted recordings."""
import hashlib,json,math,subprocess,wave
from pathlib import Path
import numpy as np

def fetch(file):
    return json.loads(file.read_text())
def store(file,values):
    file.write_text(json.dumps(values,ensure_ascii=False,allow_nan=False,indent=2)+"\n")
def digest(file):
    with file.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def listener(out):
    data=fetch(out/"mobile.json")
    stream=data["output"]
    rate=stream["rate"]
    raw=(out/"listener.s16le").read_bytes()
    assert len(raw)==data["frames"]*2 and not data["errors"]
    with wave.open(str(out/"listener.wav"),"wb") as wav:
        wav.setparams((1,2,rate,0,"NONE","not compressed"))
        wav.writeframes(raw)
    counts=fetch(out/"onair.json")
    intervals=[]
    for turn in counts:
        label=turn["title"]
        when=turn["at"]
        event=next((at for at,line,*_ in data["visits"] if line==label and at>=when),None)
        painted=next((at for at,line in stream["titles"] if label in (line or "") and at>=when),None)
        intervals.append(dict(title=label,onair_ms=event-when if event is not None else None,
            label_ms=painted-when if painted is not None else None))
    pcm=np.frombuffer(raw,dtype="<i2").astype(float)/32768
    duration=len(pcm)/rate
    assert duration>20 and np.max(np.abs(pcm))>0
    chapter=dict(rate=rate,samples=len(pcm),seconds=duration,sha256=digest(out/"listener.wav"),
        pcm=hashlib.sha256(raw).hexdigest(),loudest_dbfs=20*math.log10(float(np.max(np.abs(pcm)))),
        missing=data.get("missing"),gaps=data.get("gaps"),programme_gaps=data.get("programmeGaps"),intervals=intervals,streams=len(stream["started"]),snapshots=data["selected"])
    store(out/"listening.json",chapter)
    print("public",chapter,flush=True)
    (out/"listener.s16le").unlink()

def stamp(sec):
    ms=round(sec*1000)
    return f"{ms//3600000:02}:{ms//60000%60:02}:{ms//1000%60:02}.{ms%1000:03}"

def packet_set(file,stream):
    raw=subprocess.check_output(["ffprobe","-v","error","-select_streams",stream,"-show_entries",
        "packet=data_hash","-show_data_hash","sha256","-of","csv=p=0",str(file)])
    names=[s for s in raw.decode().replace(",","\n").splitlines() if s.startswith("SHA256:")]
    assert len(names)>1
    return dict(count=len(names),sha256=hashlib.sha256("".join(names).encode()).hexdigest())

def verify_captions(movie, target, subtitles, directory):
    data=subprocess.check_output(["ffmpeg","-nostdin","-loglevel","error","-xerror","-i",str(movie),
        "-map","0:s","-f","webvtt","pipe:1"]).decode()
    (directory/"readback.vtt").write_text(data)
    def times(c):
        def ms(token):
            parts=token.split(":")
            assert len(parts) in (2,3),parts
            return round(sum(float(z)*k for z,k in zip(reversed(parts),(1,60,3600)))*1000)
        return [ms(s) for line in c.splitlines() if " --> " in line for s in line.split(" --> ")]
    got=[a for a in data.splitlines() if " · " in a]
    assert got==[s["speaker"]+" · "+s["text"] for s in subtitles]
    a,b=times(data),times(target.read_text())
    assert len(a)==len(b)==len(subtitles)*2
    differences=[x-y for x,y in zip(a,b)]
    summary=dict(movie=digest(movie),source=digest(target),vtt=digest(directory/"readback.vtt"),
                 subtitles=len(subtitles),matched_text=len(got),source_ms=b,readback_ms=a,
                 shifts_ms=differences,max_abs_ms=max(map(abs,differences)))
    store(directory/"subtitle-audit.json",summary)
    print("subtitle audit",summary,flush=True)
    assert max(map(abs,differences))<=2
    return data

def captions(out):
    folder=out/"recording"
    tv=folder/"tv.mp4"
    script=fetch(out/"script.json")
    lines=fetch(out/"received.json")["voice_waveforms"]
    recording=fetch(folder/"measurement.json")
    pcm=np.frombuffer(subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-threads","1",
        "-i",str(tv),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","pipe:1"]),dtype="<i2").astype(float)
    cues=[]
    for i,(turn,line) in enumerate(zip(script,lines,strict=True)):
        start=max(0,round(line["at"]*48000))
        end=min(len(pcm),round((line["at"]+turn["seconds"])*48000))
        # A timing aid for the complete line, not inferred word timings.
        hot=np.flatnonzero(np.abs(pcm[start:end])>100)
        assert len(hot)>500
        a,b=(start+int(hot[0]))/48000,(start+int(hot[-1])+1)/48000
        cues.append(dict(begin=a,end=b,speaker=turn["speaker"],text=turn["text"],title=turn["title"]))
    if (out/"desk.json").exists():
        import discussion
        assert len(cues)==len(discussion.parts)
        pause=None
        subtitles=[]
        # Coarse read-along boundaries only. Associate manually split clauses
        # with nearby low-energy regions. No timing claim for individual words.
        for group,(cue,labels) in enumerate(zip(cues,discussion.parts,strict=True)):
            assert cue["text"]==" ".join(labels)
            lo,hi=cue["begin"],cue["end"]
            # Give a very short reaction all of its audible slot, including
            # intentional breathing room. No part crosses into the next line.
            if len(labels)==1 and hi-lo<.90:
                start=lines[group]["at"]
                stop=start+script[group]["seconds"]
                assert start<=lo<hi<=stop and group+1<len(cues)
                lo=max(start,cues[group-1]["end"] if group else 0)
                hi=min(stop,cues[group+1]["begin"])
                assert lo<=cue["begin"] and hi>=cue["end"]
            weights=np.array([sum(c.isalnum() for c in label) for label in labels])
            targets=lo+np.cumsum(weights)[:-1]/sum(weights)*(hi-lo)
            bins=len(pcm)//960
            frames=pcm[:bins*960].reshape(-1,960)
            level=np.sqrt(np.mean(frames**2,axis=1))
            bs=[lo]
            for i,t in enumerate(targets):
                left=max(1,round(max(bs[-1]+.85,t-.47)*50))
                right=min(len(level)-2,round(min(hi-.85*(len(targets)-i),t+.47)*50))
                valid=np.arange(left,right+1)
                assert len(valid)>0
                cost=np.log1p(level[valid])+np.abs(valid/50-t)*1.85
                at=int(valid[np.argmin(cost)])
                bs.append((at+.5)/50)
            bs.append(hi)
            for i,label in enumerate(labels):
                assert bs[i]+.75<bs[i+1] and len(label)<=26
                subtitles.append(dict(begin=bs[i],end=bs[i+1],speaker=cue["speaker"],text=label,turn=group+1))
        assert len(subtitles)==sum(map(len,discussion.parts))
        assert all(a["end"]<=b["begin"] for a,b in zip(subtitles,subtitles[1:]))
        vtt=["WEBVTT",""]
        for cue in subtitles:
            vtt.extend([stamp(cue["begin"])+" --> "+stamp(cue["end"]),cue["speaker"]+" · "+cue["text"],""])
        store(out/"phrases.json",subtitles)
    else:
        stop=(cues[4]["end"],cues[5]["begin"])
        assert stop[1]-stop[0]>2.80,stop
        pause=next(span for span in recording["tv"]["intervals_s"]["silence"] if span[1]-span[0]>2
                   and span[0]>=stop[0]-.1 and span[1]<=stop[1]+.1)
        vtt=["WEBVTT",""]
        for i,cue in enumerate(cues):
            vtt.extend([stamp(cue["begin"])+" --> "+stamp(cue["end"]),cue["speaker"]+" · "+cue["text"],""])
            if i==4:vtt.extend([stamp(pause[0])+" --> "+stamp(pause[1]),"[두 사람이 잠시 쉬어 갑니다]",""])
    target=out/"episode.ko.vtt"
    target.write_text("\n".join(vtt)+"\n")
    movie=out/"episode.ko.mp4"
    subprocess.run(["ffmpeg","-loglevel","error","-xerror","-nostdin","-i",str(tv),"-i",str(target),
        "-map","0:v","-map","0:a","-map","1:s","-c","copy","-c:s","mov_text","-metadata:s:s:0","language=kor",
        "-disposition:s:0","default","-movflags","+faststart",str(movie)],check=True)
    media={t:packet_set(tv,t) for t in ("v:0","a:0")}
    assert media=={k:packet_set(movie,k) for k in media}
    captions=subprocess.check_output(["ffmpeg","-nostdin","-loglevel","error","-xerror","-i",str(movie),
        "-map","0:s","-f","webvtt","pipe:1"]).decode()
    if pause is None:
        verify_captions(movie,target,subtitles,out)
    else:
        assert all(s["text"] in captions for s in script) and "두 사람이 잠시" in captions
    (out/"readback.vtt").write_text(captions)
    store(out/"episode.json",dict(cues=cues,pause=pause,movie=digest(movie),source=digest(tv),
        vtt=digest(target),packets=media,subtitles=len(subtitles) if pause is None else len(cues)+1))
    print("captions",media,pause,flush=True)
