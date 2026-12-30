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
    assert all(s["text"] in captions for s in script) and "두 사람이 잠시" in captions
    (out/"readback.vtt").write_text(captions)
    store(out/"episode.json",dict(cues=cues,pause=pause,movie=digest(movie),source=digest(tv),
        vtt=digest(target),packets=media,subtitles=len(cues)+1))
    print("captions",media,pause,flush=True)
