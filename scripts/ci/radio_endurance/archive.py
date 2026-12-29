"""Reopen the original minute files and compare their decoded bytes to both live taps."""
import concurrent.futures,hashlib,json,math,os,re,shutil,subprocess,sys,time
from array import array
from pathlib import Path

root,out=map(Path,sys.argv[1:])
source=os.environ["SOURCE"]
drivers=json.loads(os.environ["SOURCE_RUNS"])
tour=root/"tour"
files=root/"files"
scratch=out.parent.parent
raw=out/"raw"
images=out/"images"
for folder in [raw,images]:folder.mkdir(parents=True)
def data(path):
    return json.loads(path.read_text())
def store(name,x):
    (out/name).write_text(json.dumps(x,ensure_ascii=False,allow_nan=False,indent=2)+"\n")
def digest(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def check(name,what):
    path=root/name/what
    dst=raw/(name+"-"+path.name)
    shutil.copyfile(path,dst)
    return data(dst)
folder=out/"programme"
shutil.copytree(root/"watch"/"masc-radio",folder)
show=data(folder/"cues.json")
assert show["sha"]==source
assert digest(folder/"recording"/"tv.mp4")==show["media"]["sha256"]
assert digest(folder/"recording"/"radio.m4a")==show["radio"]["sha256"]
assert len(show["chapters"])==5
# Inspect level variation between utterances and the whole programme with a second FFmpeg filter.
def loudness(start,end,kind):
    chain=f"atrim=start={start}:end={end},asetpts=PTS-STARTPTS,ebur128=peak=true"
    proc=subprocess.run(["ffmpeg","-nostdin","-nostats","-hide_banner","-loglevel","info",
        "-threads","1","-filter_threads","1","-i",str(folder/"recording"/"tv.mp4"),
        "-map","0:a:0","-af",chain,"-f","null","-"],stderr=subprocess.PIPE,text=True,timeout=35)
    (raw/("meter-"+kind+".txt")).write_text(proc.stderr)
    proc.check_returncode()
    summary=proc.stderr.rsplit("Summary:",1)[-1]
    def find(label,unit):
        match=re.search(r"\b"+label+r":\s*(-?\d+(?:\.\d+)?)\s+"+unit,summary)
        return float(match[1]) if match else None
    return dict(start=start,end=end,filter=chain,integrated_lufs=find("I","LUFS"),peak_dbtp=find("Peak","dBFS"),lra_lu=find("LRA","LU"))
full=loudness(0,show["radio"]["streams"][0]["duration"],"all")
voices=[dict(speaker=part["speaker"],title=part["title"],**loudness(part["from_s"],part["to_s"],str(i+1))) for i,part in enumerate(show["chapters"])]
store("voice-levels.json",dict(reference=show["media"]["integrated_lufs"],whole=full,chapters=voices))
print("speech meter",full,[s["integrated_lufs"] for s in voices],flush=True)
live=check("tour","report.json")
inputs=check("tour","files.json")
# Reopen the uploaded original files. At this point and only for inspection,
# use the verified payloads on exact one-minute boundaries.
from partition import split
os.environ["AIR_RUN"]=str(drivers["tour"])
clips=split(tour,files,root/"normalized",raw/"partition.json")
files=root/"normalized"
onair=check("tour","console.json")
assert live["source"]==source and live["air_still_live"] and live["stopped"]
assert len(inputs)==len(list(files.glob("*.mp4")))==len(clips)==len(onair["history"])==live["minutes"]==30
assert not onair["errors"]
master=[line.split(",")[-1].strip() for line in (tour/"video.sha256").read_text().splitlines() if line and not line.startswith("#")]
timings=[json.loads(line) for line in (tour/"decoded.jsonl").read_text().splitlines()]
assert len(master)==live["frames"]==54000 and len(timings)==live["matching_seconds"]==1800
assert all(t["identical"] for t in timings)
assert not live["gap_count"] and not live["stable_wrong"]
assert live["counter_time_base"]=="1/90000" and live["last_video_pts"]-live["first_video_pts"]==53999*3000
assert all(c["name"]==f"minute-{n:02d}.mp4" and c["minute"]==n+1 for n,c in enumerate(clips))
for name in ["decoded.jsonl","observed.json","cuts.json","origin.json"]:
    shutil.copyfile(tour/name,raw/name)
concat=files/"entries.ffconcat"
concat.write_text("ffconcat version 1.0\n"+"".join("file "+f["name"]+"\n" for f in clips))
ff=["ffmpeg","-nostdin","-hide_banner","-v","error","-xerror","-filter_threads","1","-threads","2"]
pcm=scratch/"whole.s16le"
t0=time.monotonic()
subprocess.run([*ff,"-f","concat","-safe","1","-i",str(concat),"-map","0:a:0","-ar","48000","-ac","2","-f","s16le",str(pcm)],check=True)
print("track",pcm.stat().st_size,"bytes",flush=True)
p=hashlib.sha256()
mismatch=[]
with pcm.open("rb") as f:
    for i,row in enumerate(timings):
        block=f.read(192000)
        p.update(block)
        if hashlib.sha256(block).hexdigest()!=row["sha256"]:mismatch.append(i)
    extra=len(f.read())
track=dict(bytes=pcm.stat().st_size,samples=pcm.stat().st_size//2,seconds_matching=1800-len(mismatch),
    different_seconds=mismatch,tail_bytes=extra,pcm_sha256=p.hexdigest(),original_sha256=live["sha256"])
store("audio.json",track)
print("pcm",str(track)[:400],flush=True)
# The synthetic sources are exactly 500/1000/1500 Hz. At 48 kHz each
# 10 ms window has 480 left-channel samples and an integer number of cycles.
tones=(500,1000,1500)
basis=[[complex(math.cos(2*math.pi*n*hz/48000),math.sin(2*math.pi*n*hz/48000)) for n in range(480)] for hz in tones]
def scan(seconds):
    with pcm.open("rb") as f:
        f.seek((seconds-2)*192000)
        samples=array("h",f.read(4*192000))[::2]
    assert sys.byteorder=="little" and len(samples)==192000
    prior=tones[(seconds//60-1)%3];next_tone=tones[(seconds//60)%3]
    levels=[]
    for i in range(0,len(samples),480):
        x=samples[i:i+480]
        energy=sum(y*y for y in x)
        rms=round(10*math.log10(max(1,energy)/480/32768**2),2)
        strength=[2*abs(sum(a*b for a,b in zip(x,weights)))**2/(480*max(1,energy)) for weights in basis]
        best=max(strength)
        freq=tones[strength.index(best)] if best>=.8 and rms> -60 else 0
        levels.append([i//48-2000,freq,rms,round(best,4)])
    assert all(q[1]==prior for q in levels[:20]) and all(q[1]==next_tone for q in levels[-20:])
    first=next(i for i in range(len(levels)-2) if all(q[1]==next_tone for q in levels[i:i+3]))
    end=max(i for i in range(first) if levels[i][1]==prior)
    low=sum(q[2]<=-60 for q in levels)
    span=max((len(m.group()) for m in re.finditer("1+","".join("1" if q[2]<=-60 else "0" for q in levels))),default=0)
    return dict(second=seconds,before=prior,after=next_tone,offset_ms=levels[first][0],
        end_ms=levels[end][0]+10,between_ms=(first-end-1)*10,quiet_ms=low*10,max_quiet_ms=span*10,
        min_rms=min(q[2] for q in levels),windows=levels)
edges=[scan(sec) for sec in range(60,1800,60)]
store("edges.json",edges)
print("edges",[(e["second"],e["offset_ms"],e["between_ms"],e["max_quiet_ms"]) for e in edges],flush=True)
def reopen(item):
    index,original=item
    path=files/original["name"]
    assert path.stat().st_size==original["bytes"] and digest(path)==original["sha256"]
    details=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1","-show_entries",
        "stream=codec_type,width,height,codec_name,avg_frame_rate,start_time,duration,channels,sample_rate",
        "-of","json",str(path)]))["streams"]
    video=next(s for s in details if s["codec_type"]=="video")
    audio=next(s for s in details if s["codec_type"]=="audio")
    assert video["codec_name"]=="h264" and [video["width"],video["height"]]==[1920,1080]
    assert audio["codec_name"]=="aac" and audio["channels"]==2 and audio["sample_rate"]=="48000"
    got=subprocess.check_output([*ff,"-i",str(path),"-map","0:v:0","-vf","scale=64:36:flags=area,format=yuv420p",
        "-fps_mode:v","passthrough","-c:v","rawvideo","-threads:v","1","-f","framehash","-hash","sha256","-"],text=True)
    hashes=[line.split(",")[-1].strip() for line in got.splitlines() if line and not line.startswith("#")]
    expected=master[index*1800:(index+1)*1800]
    same=sum(a==b for a,b in zip(hashes,expected))
    image=f"images/{index+1:02d}.jpg"
    subprocess.run([*ff,"-ss","5.0","-i",str(path),"-map","0:v:0","-frames:v","1","-an","-vf","scale=896:504:flags=area",
        "-threads:v","1","-q:v","2","-update","1",str(out/image)],check=True)
    edge=edges[index-1] if index else None
    stable=timings[index*60+1:index*60+59]
    record=dict(**original,streams=details,frames=len(hashes),pictures_matching=same,image=image,
        target=stable[0]["expected"],hz=[s["hz"] for s in stable],
        matches=sum(abs(s["hz"]-s["expected"])<=4 for s in stable),
        edge={k:v for k,v in edge.items() if k!="windows"} if edge else None,
        caption=onair["history"][index]["caption"],scene=onair["history"][index]["scene"])
    print(original["name"],"matches",same,"of",len(hashes),"picture",video,"AAC",audio,flush=True)
    return record
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
    rows=list(pool.map(reopen,enumerate(clips)))
elapsed=round(time.monotonic()-t0,3)
store("files.json",rows)
timed=data(raw/"partition.json")
output=dict(video_count=timed["matches"]["video"],audio_count=timed["matches"]["audio"],
    max_offset_error_us=max(abs(x) for x in timed["offset_error_us"]),pictures=sum(x["pictures_matching"] for x in rows),
    decoded_pictures=sum(x["frames"] for x in rows),audio=track,
    seconds=sum(x["matches"] for x in rows),offsets_ms=[e["offset_ms"] for e in edges],
    min_rms=min(e["min_rms"] for e in edges),max_quiet_ms=max(e["max_quiet_ms"] for e in edges),elapsed_s=elapsed)
store("summary.json",output)
print("reopened",str(output)[:670],flush=True)
assert track["pcm_sha256"]==live["sha256"][0]==live["sha256"][1] and not mismatch
assert all(r["frames"]==r["pictures_matching"]==1800 and r["matches"]==58 for r in rows)
calibration=check("r","chromium/links.json")
interrupted=next(r for r in calibration if r["name"]=="interrupted")
assert interrupted["sender_exit"]!=0
assert all(l["video"]["contiguous_matches"]==480 and l["audio"]["contiguous_matches"]==750
        for l in calibration if l["name"]!="interrupted")
soak=check("s","endurance.json")
measured=check("s","recording/measurement.json")
assert soak["source"]==source and len(set(soak["pcm_hashes"].values()))==1
sync=check("sync","sync/result.json")
markers=[x["audio_minus_video_ms"] for profile in sync.values() for x in profile["markers"]]
listeners=check("reserve","listeners.json")
stops=check("stop","stops.json")
assert len(stops)==3 and all(row["exit"]!=0 for row in stops)
attempts=check("repeat","repeat.json")
assert attempts["source"]==source and len(attempts["runs"])==40
engines=[]
for engine in ["chromium","firefox","webkit"]:
    m=data(root/"r"/engine/"recording"/"measurement.json")
    video=next(s for s in m["tv"]["streams"] if s["codec_type"]=="video")
    dev=data(root/"r"/engine/"delivery.json")
    shutil.copyfile(root/"r"/engine/"recording"/"measurement.json",raw/(engine+".json"))
    engines.append(dict(name=engine,height=video["height"],rate=video["avg_frame_rate"],frames=int(video["nb_read_frames"]),
        sample=m["while_recording"],first_ms=dev["firstPublicFrameMs"],recovery_ms=dev["recoveryMs"]))
data_set=dict(sha=source,driver=os.environ["GITHUB_SHA"],origin=drivers,recorded=show["recorded"],
    programme=dict(duration=show["video"]["duration"],frames=show["video"]["nb_read_frames"],
        lufs=show["media"]["integrated_lufs"],peak=show["media"]["true_peak_dbtp"],samples=show["pcm"]),
    live=live,archive=output,files=rows,engines=engines,
    relay=calibration,attempts=len(attempts["runs"]),matched=sum(r["ok"] for r in attempts["runs"]),
    marker_count=len(markers),largest_skew_ms=max(abs(n) for n in markers),
    soak=dict(pictures=next(s for s in measured["tv"]["streams"] if s["codec_type"]=="video")["nb_read_frames"],
        intervals=measured["tv"]["intervals_s"],sample=measured["while_recording"],
        restart_ms=soak["failures_injected"]["manual_restart_ms"],
        withdraw_ms=soak["failures_injected"]["both_secondary_links_withdrawn_ms"]),
    stops=[dict(name=s["name"],elapsed=s["elapsed"],exit=s["exit"]) for s in stops],
    gaps={key:[round(g["scheduledMs"],1) for g in obs["gaps"]] for key,obs in listeners["handover"].items()})
def merged_profiles():
    analyzed=[]
    for engine in ["chromium","firefox","webkit"]:
        d=root/"aligned"/engine
        meter=data(d/"recording"/"measurement.json")
        signals=data(d/"recording"/"decoded.json")
        stream=next(t for t in meter["tv"]["streams"] if t["codec_type"]=="video")
        assert [stream["height"],stream["avg_frame_rate"],meter["radio"]["streams"][0]["channels"]]==[720,"24/1",2]
        assert int(stream["nb_read_frames"])==signals["frames"]==576 and signals["identical_pcm_samples"]==2304000
        analyzed.append(dict(name=engine,height=720,rate="24/1",frames=576,sample=meter["while_recording"],
             pcm=signals["identical_pcm_samples"],receipts=signals))
        shutil.copyfile(d/"recording"/"measurement.json",raw/("merged-"+engine+".json"))
    return analyzed
public=check("visitors","listeners.json")
profile=check("load","profile.json")
integrated=os.environ["MERGED"]
assert integrated==public["source"]==profile["source"]
assert len(profile["windows"])==len(profile["checks"])==10 and not profile["errors"]
assert public["retired"]==404
conditions=[]
for stage in ("live","down","returned"):
    for count in (1,8,32,64):
        group=[q for q in public["groups"] if q["phase"]==stage and q["concurrent"]==count]
        assert len(group)==2
        times=[]
        for row in group:
            assert row["received"]==count and row["distinct_items"]==1
            for case in row["observations"]:
                assert case["programme_ok"] and case["media_ok"] and case["video_ok"]
                times.append(case["each_ms"])
        times.sort()
        conditions.append(dict(phase=stage,count=count,measured=len(times),p95=times[math.ceil(.95*len(times))-1],maximum=max(times)))
loads={}
for tag in ("solo","monitor","both","auto","proxy"):
    group=[entry for entry in profile["windows"] if entry["mode"]==tag]
    assert len(group)==2
    loads[tag]=dict(repeated=sum(v["held"] for v in group),total=sum(v["delta"] for v in group))
data_set.update(merged=integrated,profiles=merged_profiles(),batches=conditions,load=loads)
store("receipt.json",data_set)
template=Path(__file__).with_name("archive.html").read_text()
(out/"index.html").write_text(template.replace("/*RECEIPT*/",json.dumps(data_set,ensure_ascii=False,allow_nan=False).replace("<","\\u003c")))
