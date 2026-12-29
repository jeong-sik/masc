"""Read every archived minute independently, and reconstruct the audio as one decode."""
from array import array
from title_frames import Titles,FILTER
from fractions import Fraction
from pathlib import Path
from statistics import median
import cmath,hashlib,json,math,os,re,subprocess,sys,time

root,out=map(Path,sys.argv[1:])
media=root/"media"
ref=root/"ref"
def read(path):
    return json.loads(path.read_text())
def save(path,v):
    (out/path).write_text(json.dumps(v,ensure_ascii=False,indent=2,allow_nan=False)+"\n")
def digest(p):
    with p.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def hashes(p):
    with p.open() as f:
        return [r.split(",")[5].strip() for r in f if r.strip() and not r.startswith("#")]
def digest_list(v):
    return hashlib.sha256(b"".join(bytes.fromhex(k) for k in v)).hexdigest()
src=os.environ["SOURCE"]
assert re.fullmatch("[a-f0-9]{40}",src)
run=os.environ["AIR_RUN"]
repo=os.environ["GITHUB_REPOSITORY"]
assert run.isdecimal()
meta=json.loads(subprocess.check_output(["gh","api","repos/"+repo+"/actions/runs/"+run]))
assert meta["conclusion"]=="success" and meta["head_branch"]=="verify/radio-aircheck-av"
assert meta["display_title"] in ["radio-trial · "+src,"radio-shift · "+src]
for name,path in [("shift",ref),("shift-files",media)]:
    subprocess.run(["gh","run","download",run,"--repo",repo,"--name",name+"-"+src,"--dir",str(path)],check=True)
    print("download",name,flush=True)
assert (ref/"source.txt").read_text().split()==[src,meta["head_sha"]]
report=read(ref/"report.json")
rows=read(ref/"files.json")
cuts=read(ref/"cuts.json")
seconds=[json.loads(line) for line in (ref/"decoded.jsonl").read_text().splitlines()]
assert report["minutes"] in (3,121) and len(rows)==report["minutes"]==len(cuts) and report["source"]==src
assert len(seconds)==report["matching_seconds"]==len(rows)*60
tv=hashes(ref/"video.sha256")
aac=hashes(ref/"aac.sha256")
assert len(tv)==report["frames"]==len(rows)*1800
assert len(aac)==math.ceil(len(seconds)*48000/1024)
assert set(f.name for f in media.iterdir())=={r["name"] for r in rows}
ff=["ffmpeg","-nostdin","-hide_banner","-loglevel","error","-xerror","-filter_threads","1","-threads","2"]
print("reference",len(rows),len(tv),len(aac),flush=True)
started=time.monotonic()
pictures=0
sound=0
tick=Fraction(1,48000)
result=[]
titles=Titles(root)
for i,row in enumerate(rows):
    assert row["name"]=="minute-%02d.mp4"%i and row["minute"]==i+1
    path=media/row["name"]
    assert path.stat().st_size==row["bytes"] and digest(path)==row["sha256"]
    info=json.loads(subprocess.check_output(["ffprobe","-hide_banner","-v","error","-show_packets","-show_streams","-show_data_hash","sha256",
        "-show_entries","packet=pts,dts,flags,codec_type,data_hash:stream=codec_type,codec_name,width,height,channels,sample_rate,avg_frame_rate,time_base,nb_frames",
        "-of","json",str(path)]))
    desc={d["codec_type"]:d for d in info["streams"]}
    assert len(info["streams"])==2 and desc["audio"]["codec_name"]=="aac" and desc["video"]["codec_name"]=="h264"
    v,a=desc["video"],desc["audio"]
    assert v["width"]==1920 and v["height"]==1080 and Fraction(v["avg_frame_rate"])==30
    assert a["channels"]==2 and int(a["sample_rate"])==48000
    packet={}
    for kind,step in (("video",Fraction(1,30)),("audio",1024*tick)):
        samples=[q for q in info["packets"] if q["codec_type"]==kind]
        t=Fraction(desc[kind]["time_base"])
        gaps=[i for i in range(1,len(samples)) if (samples[i]["pts"]-samples[i-1]["pts"])*t!=step]
        packet[kind]=dict(first=samples[0]["pts"],last=samples[-1]["pts"],time_base=str(t),count=len(samples),gaps=gaps)
        assert not gaps,(i,kind,gaps[:4])
        if kind=="video":
            assert "K" in samples[0]["flags"] and len(samples)==1800
        else:
            data=[p["data_hash"].split(":")[-1] for p in samples]
            assert aac[sound:sound+len(data)]==data,(i,sound,data[:2],aac[sound:sound+2])
            sound+=len(data)
            packet[kind]["sequence_sha256"]=digest_list(data)
    file=root/"one.sha256"
    subprocess.run([*ff,"-y","-i",str(path),"-map","0:v:0","-an","-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough",
        "-c:v","rawvideo","-threads:v","1","-f","framehash","-hash","sha256",str(file),
        "-map","0:v:0","-an","-vf",FILTER,"-c:v","rawvideo","-threads:v","1","-fps_mode:v","passthrough","-f","rawvideo",titles.raw],check=True)
    titles.minute(i)
    frames=hashes(file)
    assert frames==tv[pictures:pictures+1800] and len(frames)==1800,(i,pictures)
    pictures+=len(frames)
    packet["video"]["sequence_sha256"]=digest_list(frames)
    result.append(dict(**row,streams=packet,frames=pictures,aac=sound))
    if i==0 or (i+1)%10==0 or i+1==len(rows):
        save("minutes.json",result)
        print("reopened",i+1,pictures,sound,round(time.monotonic()-started,2),flush=True)
assert sound==len(aac) and pictures==len(tv)
# Decode a continuous stream, maintaining the decoder's filter history across cuts.
concat=media/"order.ffconcat"
concat.write_text("ffconcat version 1.0\n"+"".join("file "+f["name"]+"\nduration 60.000000\n" for f in rows))
pcm=root/"audio.s16le"
subprocess.run([*ff,"-f","concat","-safe","1","-auto_convert","0","-i",str(concat),
   "-map","0:a:0","-c:a","pcm_s16le","-ar","48000","-ac","2","-f","s16le",str(pcm)],check=True)
rate=48000*2*2
different=[]
h=hashlib.sha256()
with pcm.open("rb") as f:
    for i,row in enumerate(seconds):
        block=f.read(rate)
        assert len(block)==rate and row["sec"]==i
        if hashlib.sha256(block).hexdigest()!=row["sha256"]:different.append(i)
        h.update(block)
    tail=f.read()
continuous=dict(file_bytes=pcm.stat().st_size,requested_samples=len(seconds)*96000,seconds=len(seconds),matching=len(seconds)-len(different),
    different=different,padding_bytes=len(tail),padding_sha256=hashlib.sha256(tail).hexdigest(),sha256=h.hexdigest(),original=report["sha256"])
save("pcm.json",continuous)
print("decoded",str(continuous)[:580],flush=True)
assert not different and h.hexdigest()==report["sha256"][0]==report["sha256"][1]
assert len(tail)==(sound*1024-48000*len(seconds))*4
# Across a 4 s window, classify 10 ms blocks by the energy in each known bin.
tones=sorted(set(c["hz"] for c in cuts))
assert tones==[500,1000,1500] and sys.byteorder=="little"
basis=[[cmath.exp(-2j*math.pi*f*i/48000) for i in range(480)] for f in tones]
def edge(where,channel):
    second=60*where
    with pcm.open("rb") as f:
        f.seek((second-2)*rate)
        audio=array("h",f.read(4*rate))[channel::2]
    prior,after=cuts[where-1]["hz"],cuts[where]["hz"]
    windows=[]
    for j in range(0,len(audio),480):
        x=audio[j:j+480]
        energy=sum(y*y for y in x)
        rms=10*math.log10(max(1,energy)/480/32768**2)
        projection=[2*abs(sum(y*w for y,w in zip(x,weights)))**2/(480*max(1,energy)) for weights in basis]
        freq=tones[projection.index(max(projection))] if max(projection)>=.8 and rms> -60 else None
        windows.append((j//48-2000,freq,rms))
    first=next(k for k in range(len(windows)-2) if all(r[1]==after for r in windows[k:k+3]))
    end=max(k for k in range(first) if windows[k][1]==prior)
    assert all(r[1]==prior for r in windows[:20]) and all(r[1]==after for r in windows[-20:])
    quiet="".join("1" if r[2]<=-60 else "0" for r in windows)
    drop=max((len(m.group()) for m in re.finditer("1+",quiet)),default=0)
    return dict(second=second,channel=channel,prior=prior,after=after,offset_ms=windows[first][0],through_ms=windows[end][0]+10,
                between_ms=(first-end-1)*10,longest_quiet_ms=drop*10,total_quiet_ms=quiet.count("1")*10,min_rms=round(min(v[2] for v in windows),2),
                transition=[[t,h,round(r,3)] for t,h,r in windows[max(end-1,0):first+3]])
edges=[edge(i,c) for i in range(1,len(rows)) for c in range(2)]
save("edges.json",edges)
def stats(key):
    q=[e[key] for e in edges]
    return dict(min=min(q),median=median(q),max=max(q))
shift=dict(offset_ms=stats("offset_ms"),between_ms=stats("between_ms"),longest_quiet_ms=stats("longest_quiet_ms"),
    min_rms=stats("min_rms"),channels=len(edges),transitions=len(edges)//2,
    stereo_difference_ms=max(abs(a["offset_ms"]-b["offset_ms"]) for a,b in zip(edges[::2],edges[1::2])))
receipt=dict(air_run=int(run),sha=src,air_driver=meta["head_sha"],minutes=len(rows),bytes=sum(z["bytes"] for z in rows),
    picture_frames=pictures,aac_packets=sound,pcm=continuous,video_sha256=digest_list(tv),aac_sha256=digest_list(aac),
    transitions=shift,processing_seconds=round(time.monotonic()-started,3))
stamps=None
audio=read(ref/"transports.json")["srt"]["aac"]["reference"]
if (ref/"input-events.json").exists():
    stamps=read(ref/"input-events.json")
    origin=read(ref/"origin.json")
    assert len(stamps)==len(rows) and stamps[0]["frame"]==0
    assert all(abs(event["playout_s"]-cut["at"])<.001 for event,cut in zip(stamps,cuts,strict=True))
    assert all(abs(event["slot_s"]-stamps[0]["slot_s"]-event["frame"]/30)<.001 for event in stamps)
    audio_pts=audio["first"]*float(Fraction(audio["time_base"]))
    video_pts=report["first_video_pts"]/90000
    points=[]
    for i in range(1,len(stamps)):
        item=stamps[i]
        actual=edges[(i-1)*2]["offset_ms"]
        picture=(item["frame"]/30+video_pts-audio_pts-i*60)*1000
        points.append(dict(minute=i+1,frame=item["frame"],clock_from_cut_ms=round(1000*(item["slot_s"]-item["playout_s"]),3),
            observed_from_cut_ms=round(1000*(item["observed_s"]-item["playout_s"]),3),
            picture_from_minute_ms=round(picture,3),detected_from_minute_ms=actual,
            detected_after_picture_ms=round(actual-picture,3),pcm_not_zero=item["pcm_not_zero"]))
    def spread(key):
        x=[t[key] for t in points]
        return dict(first=x[0],last=x[-1],min=min(x),median=median(x),max=max(x))
    timeline=dict(encoder_start_from_timer_ms=round(1000*(stamps[0]["slot_s"]-origin["origin_offset"]),3),
        video_after_audio_ms=round(1000*(video_pts-audio_pts),3),transitions=len(points),nonzero=sum(p["pcm_not_zero"] for p in points),
        events={k:spread(k) for k in ("clock_from_cut_ms","observed_from_cut_ms","picture_from_minute_ms","detected_from_minute_ms","detected_after_picture_ms")})
    save("comparison-clock.json",dict(summary=timeline,points=points))
    receipt["timeline"]=timeline
comparison=titles.compare(out,report,audio,edges,stamps,cuts)
save("title-frames.json",comparison)
receipt["decoded_titles"]=comparison["summary"]
save("summary.json",receipt)
print("archive",receipt,flush=True)
