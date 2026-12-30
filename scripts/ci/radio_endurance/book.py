"""Build a portable inspection desk from the actual, independently received streams."""
import hashlib,json,re,math,shutil,statistics,subprocess,sys,wave
from array import array
from pathlib import Path
root,out=map(Path,sys.argv[1:])
studio=root/"studio"
archive=root/"programme"/"masc-aircheck"
out.mkdir()
raw=out/"data";raw.mkdir()
images=out/"frames";images.mkdir()
clips=out/"media";clips.mkdir()
def read(path):
    return json.loads(path.read_text())
def save(path,obj):
    path.write_text(json.dumps(obj,indent=2,allow_nan=False,ensure_ascii=False)+"\n")
def digest(path):
    with path.open("rb") as fp:return hashlib.file_digest(fp,"sha256").hexdigest()
def record(path):
    file=studio/path
    shutil.copyfile(file,raw/path)
    return read(file)
def stream_hashes(file):
    entries=bytearray()
    with file.open() as rows:
        for line in rows:
            if line.startswith("#") or not line.strip():continue
            value=bytes.fromhex(line.split(",")[5].strip())
            assert len(value)==32
            entries.extend(value)
    return bytes(entries)
def fingerprint(clip):
    target=clips/clip
    details=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_entries",
        "stream=codec_type,codec_name,width,height,sample_rate,channels,nb_read_frames,start_time,duration,avg_frame_rate",
        "-threads","2","-count_frames","-of","json",str(target)]))["streams"]
    video=next(r for r in details if r["codec_type"]=="video")
    audio=next(r for r in details if r["codec_type"]=="audio")
    assert video["width"]==1920 and video["height"]==1080 and video["codec_name"]=="h264"
    assert audio["sample_rate"]=="48000" and audio["codec_name"]=="aac" and audio["channels"]==2
    return dict(file="media/"+clip,sha256=digest(target),bytes=target.stat().st_size,video=video,audio=audio)
sources=read(root/"source-runs.json")
save(raw/"sources.json",sources)
report=record("report.json")
times=record("observed.json")
files=record("files.json")
intakes=record("aircheck.json")
transports=record("transports.json")
origin=record("origin.json")
broadcast=record("console.json")
cuts=record("cuts.json")
shutil.copyfile(studio/"decoded.jsonl",raw/"decoded.jsonl")
seconds=[json.loads(row) for row in (raw/"decoded.jsonl").read_text().splitlines()]
count=report["minutes"]
assert count in (3,121) and count==len(files)==len(cuts)==len(broadcast["history"])
assert report["source"]==sources["studio"]["sha"] and not report["gap_count"] and not report["stable_wrong"]
assert len(seconds)==count*60==report["matching_seconds"] and all(r["identical"] for r in seconds)
assert not broadcast["errors"] and not report["last"]["bars"]
assert len(intakes)==(7 if count==121 else 2)
# Re-open and compare the packet sequences in this runner. No data is generated for missing intervals.
hashes={}
for kind in ("video","aac"):
    stream=stream_hashes(studio/(kind+".sha256"))
    if kind=="video":assert len(stream)==32*1800*count
    hashes[kind]={"source":hashlib.sha256(stream).hexdigest(),"reference_count":len(stream)//32}
    for k in ("srt","rtmp"):
        ch=transports[k]
        row=ch[kind]
        check=stream_hashes(studio/(k+"-"+kind+".sha256"))
        n=row["first_match"]*32
        assert row["all_payloads_match"] and row["matches"]==row["expected"]==len(check)//32
        assert check==stream[n:n+len(check)] and hashlib.sha256(check).hexdigest()==row["sequence_sha256"]
        assert row["reference"]["sequence_sha256"]==hashes[kind]["source"]
        hashes[kind][k]=dict(count=len(check)//32,sha256=row["sequence_sha256"],offset=n//32)
save(raw/"reopened.json",hashes)
native={}
if "native" in sources:
    assert sources["studio"] == sources["native"]
    native_folder=root/"native"
    pairs=read(native_folder/"pair.json")
    assert set(pairs)=={"srt","rtmp"}
    for key in ("srt","rtmp"):
        base=native_folder if key=="srt" else native_folder/key
        matrix=read(base/"check.json")
        tx=read(base/"sent.json")["sent"]
        stream=transports[key]
        pair=pairs[key]
        rx,=matrix["receivers"]
        assert rx["verified"] and matrix["verified"] and tx["protocol"]==key
        assert tx["seconds"]==stream["seconds"] and matrix["reference"]["protocol"]==key
        assert tx["sha256"]==matrix["reference"]["sha256"]==pair["reference"]==stream["result"]["reference_sha256"]
        assert rx["sha256"]==pair["received"]==stream["mp4_sha256"] and pair["received"]!=tx["sha256"]
        assert (rx["width"],rx["height"],rx["channels"])==(1920,1080,2)
        assert pair["elapsed"]==float((base/"duration.txt").read_text())
        for kind,track in (("video","video"),("audio","aac")):
            assert rx[kind]==pair[kind] and pair[kind]["verified"]
            assert rx[kind]["matched_in_order"]==rx[kind]["expected"]==rx[kind]["received"]==hashes[track][key]["count"]
            assert rx[kind]["max_time_error_us"]<=matrix["tolerance_us"]
        native[key]=dict(run=matrix,seconds=pair["elapsed"])
        for what in ("sent","check"):
            shutil.copyfile(base/(what+".json"),raw/(key+"-"+what+".json"))
    shutil.copyfile(native_folder/"pair.json",raw/"native-pair.json")
storage=read(root/"storage"/"summary.json")
assert storage["air_run"]==sources["studio"]["run"] and storage["sha"]==sources["studio"]["sha"]
assert storage["air_driver"]==sources["studio"]["driver"] and storage["minutes"]==count
assert storage["video_sha256"]==hashes["video"]["source"] and storage["aac_sha256"]==hashes["aac"]["source"]
assert storage["pcm"]["sha256"]==report["sha256"][0] and storage["pcm"]["matching"]==count*60
edges=read(root/"storage"/"edges.json")
assert len(edges)==2*(count-1)
for name in ("summary","edges","minutes","pcm"):
    shutil.copyfile(root/"storage"/(name+".json"),raw/("storage-"+name+".json"))
baseframes=stream_hashes(studio/"video.sha256")
consecutive=[]
same_frames=[]
previous=None
run=0
for i in range(len(baseframes)//32):
    current=baseframes[32*i:32*i+32]
    if previous==current:
        run+=1
        same_frames.append(i)
    else:
        if run>1:consecutive.append(dict(first=i-run,frames=run))
        run=1
    previous=current
if run>1:consecutive.append(dict(first=len(baseframes)//32-run,frames=run))
longest=max([1]+[r["frames"] for r in consecutive])
assert len(same_frames)==sum(r["frames"]-1 for r in consecutive)
assert longest==report["longest_same_small_image"]
adjacent=dict(first_index=0,resolution=[64,36],fps=30,video_sha256=hashes["video"]["source"],
    frames=len(baseframes)//32,adjacent_equal=len(same_frames),longest=longest,groups=consecutive)
save(raw/"picture-repetitions.json",adjacent)
title_rows=[]
if "decoded_titles" in storage:
    title_result=read(root/"storage"/"title-frames.json")
    assert title_result["summary"]==storage["decoded_titles"] and len(title_result["transitions"])==count-1
    assert "scale=" not in title_result["filter"] and title_result["minimum_pixels"]==600
    assert title_result["threshold"]==175 and title_result["window"]==90
    shutil.copyfile(root/"storage"/"title-frames.json", raw/"title-frames.json")
    if (root/"storage"/"comparison-clock.json").exists():
        shutil.copyfile(root/"storage"/"comparison-clock.json",raw/"clock.json")
        shutil.copyfile(studio/"input-events.json",raw/"input-events.json")
    for i,edge in enumerate(title_result["transitions"],1):
        assert edge["minute"]==i+1 and (edge["before"],edge["after"])==(cuts[i-1]["hz"],cuts[i]["hz"])
        point=dict(clear=edge["clear"],minute=i+1,show=None)
        if edge["clear"]:
            assert edge["states"].count("-+") == 1 and not "?" in edge["states"]
            assert edge["frame"]==1800*i-45+edge["states"].index("+") and edge["discriminating"]>=600
            assert all(abs(edges[2*i-2+k]["offset_ms"]-edge["title_from_minute_ms"]-edge["audio_after_title_ms"][k])<.001 for k in (0,1))
            assert re.fullmatch(r"titles/[0-9]{3}\.png",edge["crop"])
            frame="caption-%03d.png"%i
            shutil.copyfile(root/"storage"/edge["crop"],images/frame)
            point.update(show="frames/"+frame,number=edge["frame"],fromMinute=edge["title_from_minute_ms"],
                intervals=edge["audio_after_title_ms"],before=edge["before"],after=edge["after"],
                same=edge.get("from_first_input_frames"),pixels=edge["discriminating"],agreement=edge["agreement"])
        title_rows.append(point)
    assert sum(t["clear"] for t in title_rows)==storage["decoded_titles"]["clear"]
    if "fine" in sources:
        context=read(root/"fine"/"timing.json")
        scan=read(root/"fine"/"tone-fit.json")
        standard=read(root/"fine"/"calibration.json")
        assert context["reader"]==sources["storage"]["run"] and context["origin"]==sources["studio"]["run"]
        assert context["matched"]==storage["pcm"] and scan["summary"]==context["measured"]
        assert len(scan["positions"])==len(title_rows)*2
        assert standard["count"]==len(standard["samples"])==624 and standard["errors"]==scan["summary"]["calibration"]
        for name in ("tone-fit","calibration","timing"):
            shutil.copyfile(root/"fine"/(name+".json"),raw/(name+".json"))
        storage["finer"]=scan["summary"]
        for i,t in enumerate(title_rows):
            pair=scan["positions"][2*i:2*i+2]
            assert all(r["clear"]==t["clear"] and r["second"]==(t["minute"]-1)*60 for r in pair)
            if not t["clear"]:continue
            assert all(r["frame"]==t["number"] and len(r["envelope"])==400 for r in pair)
            t["sound"]=[r["title_to_audio_ms"] for r in pair]
            t["waveform"]=pair[0]["envelope"]
            t["gap"]=pair[0]["gap_ms"]
            receipt=pair[0]["audio"]
            assert receipt["path"]=="audio/%03d.wav"%(i+1)
            audio=root/"fine"/receipt["path"]
            with wave.open(str(audio),"rb") as f:
                assert f.getnframes()==receipt["frames"]==96000
                assert (f.getnchannels(),f.getframerate(),f.getsampwidth())==(2,48000,2)
                pcm=f.readframes(96000)
            assert hashlib.sha256(pcm).hexdigest()==receipt["pcm_sha256"]
            samples=array("h",pcm)
            for ch,reading in enumerate(pair):
                selected=samples[2*(48000-20*48)+ch:2*(48000+80*48):2]
                assert reading["envelope"]==[[min(selected[j:j+12]),max(selected[j:j+12])] for j in range(0,len(selected),12)]
            t["audio"]="media/change-%03d.wav"%(i+1)
            shutil.copyfile(audio,out/t["audio"])
            t["stable"]=all(-5<=row[k]-standard["errors"][k]["max"] and row[k]-standard["errors"][k]["min"]<=15
                 for row in t["sound"] for k in ("fit","ms2","ms4"))
periods=[]
for i in range(count):
    take=seconds[60*i:60*(i+1)]
    stable=take[1:-1]
    assert len(stable)==58 and all(abs(x["hz"]-cuts[i]["hz"])<=4 for x in stable)
    obs=[j for j in range(1,len(times)) if i*60<=times[j]["at"]<(i+1)*60]
    assert obs
    dif=lambda k:sum(times[j][k]-times[j-1][k] for j in obs)
    shot="screen-%02d.png"%(i+1)
    shutil.copyfile(studio/shot,images/shot)
    png=images/shot
    assert png.stat().st_size==broadcast["history"][i]["received_png_bytes"]
    ack=[times[j]["ack_ms"] for j in obs if times[j]["ack_ms"] is not None]
    periods.append(dict(i=i,location=title_rows[i-1] if i and title_rows else None,adjacent=sum(1 for t in same_frames if 1800*i<=t<1800*(i+1)),prior=[dict(channel=t["channel"],offset_ms=t["offset_ms"],quiet_ms=t["longest_quiet_ms"]) for t in edges if t["second"]==i*60],screen="frames/"+shot,scene=broadcast["history"][i]["scene"],caption=broadcast["history"][i]["caption"],
        hz=cuts[i]["hz"],observed_hz=statistics.median(v["hz"] for v in stable),seconds=sum(int(x["identical"]) for x in take),
        start=round(times[obs[0]-1]["at"],3),end=times[obs[-1]]["at"],held=dif("hold"),sent=dif("frames"),
        repeated=round(100*dif("hold")/dif("frames"),3),ack=round(statistics.median(ack),2),quiet=dif("silence"),
        bars=dif("bars"),paints=dif("painted"),sample_count=len(obs),worst=max(times[j]["delay_ms"] if "delay_ms" in times[j] else times[j].get("max_late_ms",0) for j in obs)))
assert sum(z["sent"] for z in periods)==times[-1]["frames"]-times[0]["frames"]
assert sum(m["adjacent"] for m in periods)==adjacent["adjacent_equal"]
save(raw/"minutes.json",periods)
media=[]
for k in ("srt","rtmp"):
    for p in ("start","end"):
        file=k+"-"+p+".mp4"
        shutil.copyfile(studio/file,clips/file)
        info=fingerprint(file)
        assert int(info["video"]["nb_read_frames"])>0
        media.append(dict(group=k.upper(),title="첫 부분" if p=="start" else "마지막 부분",**info))
for x in intakes:
    assert x["exit"]==0 and x["comparison"]["match"] and x["against_main"]["complete"]
    directory=x["folder"]
    source=studio/directory
    (clips/directory).mkdir()
    info=read(source/"measurement.json")
    for file in ("index.html","measurement.json","tv.mp4","radio.m4a"):
        shutil.copyfile(source/file,clips/directory/file)
    for name,ext in (("tv","mp4"),("radio","m4a")):
        assert digest(clips/directory/(name+"."+ext))==info[name]["sha256"]
    tv=fingerprint(directory+"/tv.mp4")
    assert int(tv["video"]["nb_read_frames"])==240
    shot=stream_hashes(source/"video.sha256")
    pt=x["against_main"]["frame"]*32
    assert shot==baseframes[pt:pt+32*240]
    media.append(dict(group="HLS",minute=x["minute"],start=x["start_after"],index="media/"+directory+"/index.html",**tv))
save(raw/"clip-info.json",media)
# The 47-second spoken programme and thirty-minute archive belong to a separate earlier transmission.
shutil.copytree(archive,out/"first")
cues=read(out/"first"/"programme"/"cues.json")
assert len(cues["chapters"])==5
assert digest(out/"first"/"programme"/"recording"/"tv.mp4")==cues["media"]["sha256"]
assert digest(out/"first"/"programme"/"recording"/"radio.m4a")==cues["radio"]["sha256"]
examples={}
for k in ("input","updated"):
    screens=read(root/k/"browser.json")
    assert len(screens["samples"])==6 and not screens["errors"]
    assert screens["afterGrantChange"]["visible"]==(k=="input")
    for name in ("late","changed-grant","timeout","recovered","conflict"):
        shutil.copyfile(root/k/(name+".png"),images/(k+"-"+name+".png"))
    examples[k]=dict(focus=sum(v["view"]["focus"]=="sample" for v in screens["samples"]),first=screens["samples"][0]["elapsed"],
        timeout=screens["samples"][3]["elapsed"],recovered=screens["samples"][4]["elapsed"])
    for name in ("browser","server"):
        shutil.copyfile(root/k/(name+".json"),raw/(k+"-"+name+".json"))
negative={}
for key,os_name in (("negative","linux"),("positive","macos")):
    rows=read(root/key/"rolling.json")
    bad=read(root/key/"single-packet"/"controls.json")
    assert len(rows)==27 and all(p["exit"]==0 and p["match"] for p in rows)
    assert [p["exit"] for p in bad]==[0,1,1]
    changed=bad[1]
    assert changed["observed"]["best"]["packets"]+1==changed["observed"]["best"]["count"]
    negative[os_name]=dict(cases=len(rows),shifted=sum(int(e["comparison"]["method"]=="aac_overlap") for e in rows),
       replaced=changed["change"]["bytes"],same=changed["observed"]["best"]["packets"],total=changed["observed"]["best"]["count"])
    save(raw/(os_name+"-controls.json"),bad)
    save(raw/(os_name+"-rolling.json"),rows)
for mode in ("original","changed","different-windows"):
    source=root/"negative"/"single-packet"/mode
    (clips/mode).mkdir()
    for filename in ("measurement.json","tv.mp4","radio.m4a","index.html"):shutil.copyfile(source/filename,clips/mode/filename)

# Same 16 s source, link with no injection vs link with loss. The product
# runs and this extraction run are distinct. Never render a synthetic image.
network=root/"impairment"
paths=read(network/"paths.json")
assert sources["impairment"]["sha"]==paths["source"] and len(paths["runs"])==72
assert all(r["tx"]==r["rx"]==0 for r in paths["runs"])
assert len({(r["condition"],r["receiver_latency_ms"],r["batch"]) for r in paths["runs"]})==72
shutil.copyfile(network/"paths.json",raw/"srt-receptions.json")
def received(name,label):
    row=next(x for x in paths["runs"] if x["file"]==name)
    local=clips/(label+".mp4")
    assert digest(network/name)==row["sha256"]
    shutil.copyfile(network/name,local)
    assert row["pictures"]["total"]==480
    return row,local
good,reference=received("0-direct-200.mp4","direct")
bad,lossy=received("0-late-200.mp4","damaged")
short,missing=received("0-brief-1000.mp4","missing")
assert good["complete"] and not bad["complete"] and not short["complete"]
assert good["aac"]["sequential"]==bad["aac"]["sequential"]==750 and short["aac"]["total"]==749
assert good["pictures"]["start"]==bad["pictures"]["start"] and bad["pictures"]["discontinuities"]==0
def frame_times(file):
    return json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","v:0","-show_packets",
        "-show_entries","packet=pts_time","-of","json",str(file)]))["packets"]
times=frame_times(reference)
assert len(times)==480 and times==frame_times(lossy)
# FFmpeg reports n starting at 1. Save exactly those decoded 1080p frames
# from the two original MP4s at the same timestamp, with no rescaling.
base_cmd=["ffmpeg","-nostdin","-v","error","-threads","1","-filter_threads","1","-filter_complex_threads","1"]
cmd=[*base_cmd,"-i",str(reference),"-threads","1","-i",str(lossy),"-an",
    "-filter_complex","[0:v][1:v]ssim=stats_file=-","-f","null","-"]
res=subprocess.run(cmd,capture_output=True,text=True,check=True,timeout=140)
(raw/"srt-ssim.txt").write_text(res.stdout)
(raw/"srt-decode.txt").write_text(res.stderr)
scores=[]
for row in res.stdout.splitlines():
    if row.startswith("n:"):
        attrs=dict(x.split(":",1) for x in row.split() if ":" in x)
        assert int(attrs["n"])==len(scores)+1
        scores.append(float(attrs["All"]))
assert len(scores)==480 and min(scores)<1 and all(map(math.isfinite,scores)),len(scores)
lowest=scores.index(min(scores))
for file,key in ((reference,"direct"),(lossy,"damaged")):
    result=subprocess.run([*base_cmd,"-i",str(file),"-vf",f"select=eq(n\\,{lowest})","-frames:v","1","-fps_mode","passthrough",
        "-threads:v","1",str(images/(key+".png"))],capture_output=True,timeout=60,check=True)
assert digest(images/"direct.png")!=digest(images/"damaged.png")
series=[]
for r in paths["runs"]:
    series.append(dict(name=r["condition"],ms=r["receiver_latency_ms"],i=r["batch"],passed=r["complete"],
        dropped=r["sent"]["dropped"],back=r["back"]["dropped"],frames=r["pictures"]["total"],ordered=r["pictures"]["sequential"],
        packets=r["aac"]["total"],matched=r["aac"]["sequential"]))
quality=dict(samples=series,selected=lowest+1,pts=float(times[lowest]["pts_time"]),score=scores[lowest],
             failed=bad["pictures"]["total"]-bad["pictures"]["sequential"],passed=sum(r["passed"] for r in series),
             ordered=sum(r["frames"]==480 and r["packets"]==750 for r in series),sha=paths["input_sha256"])
second=root/"ordered"/"paths.json"
update=read(second)
assert update["source"]==sources["ordered"]["sha"] and update["input_sha256"]==quality["sha"]
assert update["aircheck"]==paths["aircheck"] and len(update["runs"])==len(paths["runs"])
quality["updated"]=[]
for prev,row in zip(paths["runs"],update["runs"],strict=True):
    for key in ("condition","receiver_latency_ms","batch","latency_ms","jitter_ms","drop_each","blackout_s"):
        assert prev[key]==row[key]
    quality["updated"].append(dict(name=row["condition"],ms=row["receiver_latency_ms"],i=row["batch"],
        passed=row["complete"],dropped=row["sent"]["dropped"],frames=row["pictures"]["total"],packets=row["aac"]["total"]))
quality["updated_passed"]=sum(x["passed"] for x in quality["updated"])
quality["updated_clean"]=sum(x["rx"]==x["tx"]==0 for x in update["runs"])
shutil.copyfile(second,raw/"ordered-receptions.json")
save(raw/"srt-quality.json",quality)
print("SSIM",lowest+1,quality["pts"],quality["score"],"sampled",len(scores),"passed",quality["passed"],flush=True)

totals=dict(adjacent=len(same_frames),longest=longest,held=sum(t["held"] for t in periods),sent=sum(t["sent"] for t in periods),silent=sum(t["quiet"] for t in periods),
            bars=sum(t["bars"] for t in periods),seconds=len(seconds),minutes=count,positions=len(intakes),programme=report["frames"],
            preview=cues["video"]["nb_read_frames"],sha=report["source"],joined=report["matching_seconds"],
            ack=report["ack_ms"],gap=report["gap_count"],changes=len(cuts)-1)
save(raw/"combined.json",totals)
story=None
if "story" in sources:
    viewer=root/"story"/"masc-radio"
    story_info=read(viewer/"cues.json")
    recordings=read(viewer/"streams.json")
    asr=read(root/"speech"/"recognition.json")
    visits=read(root/"story"/"viewed.json")
    assert len(visits)==9 and all(len(t["routes"])==6 and len(t["jumps"])==12 and not t["errors"] for t in visits)
    assert asr["source"]==story_info["sha"]==recordings["source"]==sources["story"]["sha"]==sources["speech"]["sha"]
    assert int(asr["viewer"])==sources["story"]["run"]
    assert asr["recording_sha256"]==story_info["radio"]["sha256"]==recordings["media"]["radio"]["sha256"]
    assert len(story_info["chapters"])==12 and int(asr["programme"])==int(story_info["run"])
    for key in ("tv","radio","srt","rtmp"):
        row=recordings["media"][key]
        file=viewer/"recording"/(key+(".m4a" if key=="radio" else ".mp4"))
        assert digest(file)==row["sha256"] and file.stat().st_size==row["bytes"]
        assert row["pcm"]==story_info["pcm_sha"] and row["samples"]==story_info["pcm"]
        if key in ("srt","rtmp"):
            check=recordings["protocols"][key]["checked"]
            assert check["verified"] and check["receivers"][0]["sha256"]==row["sha256"]
    shutil.copytree(viewer,out/"feature")
    save(raw/"listening.json",asr)
    save(raw/"story-browsers.json",visits)
    story=dict(src=story_info["sha"],seconds=recordings["seconds"],pcm=story_info["pcm"],video=int(story_info["video"]["nb_read_frames"]),
        true_peak=story_info["media"]["true_peak_dbtp"],level=story_info["media"]["integrated_lufs"],
        letters=asr["reference_characters"],edits={k:r["edits"] for k,r in asr["models"].items()})
    # Keep primary CER. Number spelling is a post-hoc diagnostic, reported separately.
    mapping={"십육":"16","사백팔십":"480","서른여섯":"36","일흔두":"72","마흔세":"43"}
    def with_digits(value):
        for spoken,numeral in mapping.items():
            value=value.replace(spoken,numeral)
        return value
    def edits(x,y):
        a=list(range(len(y)+1))
        for i,c in enumerate(x):
            b=[i+1]
            for j,v in enumerate(y):b.append(min(a[j+1]+1,b[-1]+1,a[j]+(c!=v)))
            a=b
        return a[-1]
    stats={}
    for k,reading in asr["models"].items():
        before="".join(t["expected"] for t in reading["turns"])
        got="".join(t["recognized"] for t in reading["turns"])
        assert edits(before,got)==reading["edits"] and len(before)==asr["reference_characters"]
        stats[k]=dict(after=edits(with_digits(before),with_digits(got)),numbers=re.findall("[0-9]+",got),
            characters=len(with_digits(before)),original=reading["edits"])
    story["normalized"]=stats
    save(raw/"numbers.json",dict(mapping=mapping,after=stats,posthoc=True))
    save(raw/"story.json",story)
edition=None
if "edition" in sources:
    viewer=root/"edition"/"masc-radio"
    package=root/"captions"/"episode"
    info=read(viewer/"cues.json")
    streams=read(viewer/"streams.json")
    caption=read(package/"captions.json")
    cues93=caption["cues"]
    visits=read(root/"edition"/"viewed.json")
    caption_visits=[v for v in read(root/"captions"/"viewed.json") if v["name"]=="episode"]
    assert len(visits)==len(caption_visits)==9
    assert all(len(t["routes"])==6 and len(t["jumps"])==12 and not t["errors"] for t in visits)
    assert all(len(t["jumps"])==13 and not t["errors"] and not t["network"] for t in caption_visits)
    assert info["name"]==caption["title"]=="사라진 3초"
    assert len(info["chapters"])==12 and len(cues93)==13 and cues93[5]["text"].startswith("[")
    assert sources["edition"]["sha"]==sources["heard"]["sha"]==sources["tail"]["sha"]==info["sha"]==streams["source"]
    for key in ("tv","radio","srt","rtmp"):
        row=streams["media"][key]
        file=viewer/"recording"/(key+(".m4a" if key=="radio" else ".mp4"))
        assert digest(file)==row["sha256"] and file.stat().st_size==row["bytes"]
        assert row["pcm"]==info["pcm_sha"] and row["samples"]==info["pcm"]==8929280
        if key in ("srt","rtmp"):
            check=streams["protocols"][key]["checked"]
            assert check["verified"] and check["receivers"][0]["sha256"]==row["sha256"]
        else:
            assert caption["sources_sha256"][key]==row["sha256"]
    assert caption["sources_sha256"]["measurement"]==digest(viewer/"recording"/"measurement.json")
    assert set(caption["files_sha256"])=={"tv.mp4","radio.m4a","tv.vtt","radio.vtt"}
    for k,v in caption["files_sha256"].items():assert digest(package/k)==v
    assert caption["files_sha256"]["radio.m4a"]==caption["sources_sha256"]["radio"]
    assert caption["matched_packets"]["v:0"]["count"]==int(info["video"]["nb_read_frames"])==2790
    assert caption["matched_packets"]["a:0"]["count"]==4360
    assert caption["radio_offset_ms"]==0
    shutil.copytree(viewer,out/"episode")
    shutil.copytree(package,out/"captions")
    save(raw/"episode-browsers.json",visits)
    save(raw/"caption-browsers.json",caption_visits)
    # Compare the recognizers against the three recordings and the exact
    # browser PCM shortened by trailing zeros only.
    recordings93={"hls":viewer/"recording"/"radio.m4a","listener":viewer/"listener.wav","device":viewer/"device.wav"}
    tails=read(root/"tail"/"tails.json")
    aligned=read(root/"tail"/"waveforms.json")
    assert set(aligned)=={"listener","device"}
    save(raw/"alignment.json",aligned)
    save(raw/"silence.json",tails)
    heard={}
    for name,file in recordings93.items():
        ref=root/"heard"
        if name!="hls":ref=ref/name
        receipt=read(ref/"recognition.json")
        assert receipt["source"]==sources["edition"]["sha"]
        assert int(receipt["viewer"])==sources["edition"]["run"] and int(receipt["programme"])==int(info["run"])
        assert digest(file)==receipt["recording_sha256"]==tails["recordings"][name]["source"]
        assert receipt["wav_sha256"]==tails["recordings"][name]["wav"]==digest(root/"tail"/(name+".wav"))
        heard[name]=receipt
    part=tails["paired"]
    assert part["nonzero_removed"]==0 and part["original"]-part["frames"]==part["removed"]>0
    heard["short"]=read(root/"tail"/"recognition.json")
    assert heard["short"]["recording_sha256"]==heard["listener"]["recording_sha256"]
    assert heard["short"]["wav_sha256"]==part["sha256"]==digest(root/"tail"/"short.wav")
    def samples16(name):
        with wave.open(str(root/"tail"/(name+".wav")),"rb") as fp:
            assert (fp.getnchannels(),fp.getsampwidth(),fp.getframerate())==(1,2,16000)
            return fp.readframes(fp.getnframes())
    take=samples16("listener")
    slim=samples16("short")
    assert len(take)==part["original"]*2 and take[:len(slim)]==slim and not any(take[len(slim):])
    heard_totals={}
    for name,receipt in heard.items():
        assert receipt["reference_characters"]==473 and set(receipt["models"])=={"small","large-v3-turbo-q5_0"}
        save(raw/("speech-"+name+".json"),receipt)
        heard_totals[name]={}
        for model,assessment in receipt["models"].items():
            turns=assessment["turns"]
            expected="".join(r["expected"] for r in turns)
            actual="".join(r["recognized"] for r in turns)
            assert len(turns)==12 and len(expected)==473
            assert edits(expected,actual)==assessment["edits"]
            heard_totals[name][model]=assessment["edits"]
    for tag,row in aligned.items():
        summary=row["summary"]
        assert len(row["segments"])==len(summary["turns"])==12
        assert [seg["score"] for seg in row["segments"]]==summary["turns"]
        assert sum(len(seg["local"]) for seg in row["segments"])==summary["all"]
    edition=dict(name=info["name"],seconds=streams["seconds"],level=info["media"]["integrated_lufs"],
        peak=info["media"]["true_peak_dbtp"],samples=info["pcm"],pause=max(b-a for a,b in info["media"]["intervals_s"]["silence"]),
        captions=len(cues93),removed=part["removed_seconds"],asr=heard_totals,words=473,
        scores={name:row["summary"] for name,row in aligned.items()})
    # Keep each comparison on its own source revision. No totals across tests.
    tests93={}
    def import_test(k,file):
        data=read(root/k/file)
        save(raw/(k+"-"+file),data)
        return data
    for k in ("audience","voice"):
        group=import_test(k,"burst.json")
        assert [t["side"] for t in group]==["before","after","after","before","before","after"]
        for i,t in enumerate(group):
            assert t["trial"]==i//2 and (t["source"]==sources[k]["sha"])==(t["side"]=="after")
            assert len(t["rows"])==19
            for row in t["rows"]:
                other=next(x for x in group[i^1]["rows"] if x["order"]==row["order"])
                assert row["hash"]==other["hash"] and row["bytes"]==other["bytes"]
                assert row["n"]==row["ok"] and not row["failures"]
                samples=read(root/k/("%d-%s-%s-%s-%s.json"%(t["trial"],t["side"],row["order"],row["mode"],row["n"])))
                assert len(samples)==row["n"] and all(s["ok"] for s in samples)
                assert sorted(s["ms"] for s in samples)[math.ceil(.95*row["n"])-1]==row["delays"][1]
        runs=[]
        for side in ("before","after"):
            rows=[r for t in group if t["side"]==side for r in t["rows"] if r["mode"]!="warmup"]
            def p95(mode,n):
                values=[r["delays"][1] for r in rows if r["mode"]==mode and r["n"]==n]
                assert len(values)==3
                return statistics.median(values)
            testsample=dict(delivered=sum(r["bytes"] for r in rows),requests=sum(r["ok"] for r in rows),
                reads=sum(sum(r["reads"].values()) for r in rows),
                disks=sum(r.get("io",{}).get("disk_reads",0) for r in rows),
                air=p95("air",256),excerpt=p95("range",256),file=p95("file",64))
            assert testsample["requests"]==4428 and testsample["delivered"]==279188919
            runs.append(testsample)
        tests93[k]=runs
    frames93=import_test("faults","frames.json")
    checks93=import_test("faults","checks.json")
    assert len(frames93)==108 and all((r["step"]>0)==(r["actual"]["outcome"]=="outside") for r in frames93)
    assert len(checks93)==18 and all(t["expected"]==t["exit"] for t in checks93)
    tests93["frames"]=len(frames93)
    tests93["seconds"]={}
    for item in ("black","freeze"):
        threshold,={r["actual"]["maximum"] for r in frames93 if r["kind"]==item}
        assert {r["step"] for r in frames93 if r["kind"]==item}=={-1,0,1}
        tests93["seconds"][item]=threshold
    clocks=import_test("cut","clocks.json")
    assert len(clocks)==27 and all(t["near_miss_rejected"] and t["packet_hashes_match"] and t["expected"]==t["received"] for t in clocks)
    tests93["clocks"]=[sum(t["old_expected"]==t["received"] for t in clocks),len(clocks),sum(t["received"] for t in clocks)]
    players=import_test("providers","providers.json")
    assert not players["errors"] and len(players["checks"])==60 and players["source"]==sources["providers"]["sha"]
    tests93["loads"]=[]
    for side in ("before","after"):
        attempts=[a for a in players["checks"] if a["side"]==side]
        expected=sum(len(a["provider"]) for a in attempts if a["mode"] in ("current","picked"))
        assert expected==6
        tests93["loads"].append(sum(len(a["provider"]) for a in attempts)-expected)
    pictures=import_test("start","screens.json")
    assert len(pictures["checks"])==96 and not pictures["failures"] and all(x["ok"] for x in pictures["checks"])
    tests93["first"]=[]
    for engine in ("chromium","firefox","webkit"):
        stats=[]
        for side in ("before","after"):
            shots=[a["screen"] for a in pictures["checks"] if a["engine"]==engine and a["mode"]=="auto" and a["delay"]==750 and a["side"]==side]
            assert len(shots)==3 and all(v["width"]==1920 and v["height"]==1080 for v in shots)
            stats.append(round(statistics.median(v["ms"] for v in shots),1))
        tests93["first"].append([engine,*stats])
    pairs=import_test("pairing","points.json")
    assert len(pairs)==51 and all((x["exit"]==0)==x["should"] for x in pairs)
    samples=[x for x in pairs if x["seconds"]==8 and x["side"]!="neither" and not x["error"]]
    negatives=[x for x in pairs if x["candidate"] and not x["should"]]
    assert len(negatives)==18
    tests93["paired"]=[sum(x["exit"]==0 for x in samples if x["candidate"]==candidate) for candidate in (False,True)]+[len(negatives)]
    assert tests93["paired"][:2]==[0,6]
    tests93["stalls"]={}
    for k in ("late","fixed"):
        rerun=import_test(k,"stalls.json")
        assert len(rerun)==3
        clip_results=[]
        for r in rerun:
            folder=root/k/r["profile"]
            proof=read(folder/"observations.json")
            meta=read(folder/"paired"/"measurement.json")
            assert meta["capture_verified"] and meta["audio_comparison"]["pcm_equal"]
            result=r["recorded"]["paired"]
            assert result["frames"]==24*r["fps"] and not result["denied_blocks"] and result["check"]==0
            assert result["pcm_sha"] and len(result["drifts"])==3
            assert r["cuts"]==proof["cuts"] and r["stalls"]==proof["stalls"]
            states=proof["reports"][:result["frames"]]
            marks=[[i,t["title"] or "fallback"] for i,t in enumerate(states) if i==0 or t["title"]!=states[i-1]["title"]]
            assert marks==result["labels"]
            missing=sum(t["title"] is None for t in states)
            early=sum(1 for i,t in enumerate(states) for j,title in enumerate(("refused","announcer"))
                if t["title"]==title and (i+1)/r["fps"]<=r["cuts"][j+1]["at"])
            assert (k=="fixed")==bool(missing) and (k=="late")==bool(early)
            assert not any(t["pcm"] for t in states if t["title"] is None or t["state"]=="unapproved")
            assert digest(folder/"paired"/"tv.mp4")==meta["tv"]["sha256"]
            brief=dict(profile=r["profile"],frames=result["frames"],drift=result["drifts"],marks=marks,early=early,
                       missing=missing,quiet=sum(not t["pcm"] for t in states),rate=r["fps"])
            if r["fps"]==30:
                brief["file"]="media/stall-"+k+".mp4"
                brief["pts"]=float(meta["tv"]["streams"][0]["start_time"])
                shutil.copyfile(folder/"paired"/"tv.mp4",out/brief["file"])
                ticks=[179,180,239,240,359,360,377,378]
                select="+".join("eq(n\\,%d)"%t for t in ticks)
                subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-threads","2","-filter_threads","1",
                    "-i",str(out/brief["file"]),"-map","0:v:0","-vf","select="+select,
                    "-fps_mode","passthrough","-threads","1","-start_number","0",str(images/("stall-"+k+"-%02d.png"))],check=True)
                brief["frames_at"]=[]
                for j,tick in enumerate(ticks):
                    frame=images/("stall-"+k+"-%02d.png"%j)
                    assert frame.stat().st_size>0
                    brief["frames_at"].append(dict(frame=tick,path=str(frame.relative_to(out)),
                      sha=digest(frame),label=next(label for at,label in reversed(marks) if at<=tick)))
                save(raw/("encoder-"+k+".json"),proof)
                save(raw/("playback-"+k+".json"),meta)
            clip_results.append(brief)
        tests93["stalls"][k]=clip_results
    for a,b in zip(tests93["stalls"]["late"],tests93["stalls"]["fixed"]):
        assert a["profile"]==b["profile"] and b["early"]==0 and b["missing"]>0
    if "hearDemo" in sources:
        # Preserve the received WAVs, hashes and all seven raw verdicts.
        labs=root/"hearDemo"/"listening"
        inventory=read(labs/"inventory.json")
        files=set(str(p.relative_to(labs)) for p in labs.rglob("*") if p.is_file())
        assert files==set(inventory)|{"inventory.json"}
        for item,stamp in inventory.items():
            file=labs/item
            assert file.stat().st_size==stamp["bytes"] and digest(file)==stamp["sha256"]
        a=read(labs/"data"/"results.json")
        b=import_test("mac","results.json")
        assert a==read(root/"hearDemo"/"results.json") and len(a)==len(b)==7
        assert sources["hearDemo"]["sha"]==sources["mac"]["sha"]
        for key,val in a.items():
            assert val["sha256"]==b[key]["sha256"] and val["channels"]["frames"]==b[key]["channels"]["frames"]
            assert val["policy"]["within_limits"]==b[key]["policy"]["within_limits"]
        test=a["mixed"]
        assert not test["policy"]["within_limits"] and test["verified"] and test["seconds"]==24
        assert test["channels"]["mono"]["status"]=="cancelled" and b["mixed"]["channels"]["mono"]["status"]=="measured"
        intro=read(labs/"data"/"signals.json")
        for side,x in intro.items():
            path=labs/x["file"]
            assert path.name==side+".wav" and digest(path)==x["sha256"]
            with wave.open(str(path),"rb") as signal:
                assert signal.getnchannels()==(2 if side=="stereo" else 1)
                assert signal.getsampwidth()==2 and signal.getframerate()==48000 and signal.getnframes()==1152000
                assert hashlib.sha256(signal.readframes(signal.getnframes())).hexdigest()==x["pcm"]
        assert intro["stereo"]["pcm"]==test["sample_hash"]
        shutil.copytree(labs,out/"listening")
        tests93["listening"]=dict(inputs=len(a),differ=sum(t["sample_hash"]!=b[k]["sample_hash"] for k,t in a.items()),
             cancelled=test["channels"]["mono"]["cancelled"],mac_loss=b["mixed"]["channels"]["mono"]["loss_db"],
             start=test["channels"]["mono"]["interval"][0]/48000,files=len(inventory))
        timing=[]
        raw_view=import_test("tune","screens.json")
        raw_sound=import_test("latency","screens.json")
        for key,data,count in [("tune",raw_view,132),("latency",raw_sound,144)]:
            assert data["source"]==sources[key]["sha"] and len(data["checks"])==count
            assert all(t["ok"] and not t["errors"] and not t["denied"] for t in data["checks"])
        assert raw_view["source"]==raw_sound["source"]
        for engine in ("chromium","firefox","webkit"):
            for delay in (750,0):
                readings=[]
                for side in ("before","after"):
                    def select_group(testcase,mode):
                        return [r for r in testcase["checks"] if r["engine"]==engine and r["side"]==side
                                and r["mode"]==mode and r["delay"]==delay]
                    picture_group=select_group(raw_view,"auto")
                    sound_group=select_group(raw_sound,"listen")
                    assert len(picture_group)==3 and len(sound_group)==12
                    assert all(t["screen"]["width"]==1920 and not t["started"] for t in picture_group)
                    assert all(t["tuned"] and t["started"] and abs(t["sound"]["hz"]/t["sound"]["speed"]-1000)<5
                               and t["events"][0]["phase"]=="tune" for t in sound_group)
                    readings.append(dict(side=side,image=round(statistics.median(r["screen"]["ms"] for r in picture_group),2),
                        first=round(statistics.median(r["sound"]["ms"] for r in sound_group),2),
                        click=round(statistics.median(r["sound"]["ms"]-r["events"][0]["ms"] for r in sound_group),2),
                        slowest=round(max(r["sound"]["ms"] for r in sound_group),2),
                        unmute=sum(r["unmuted"] for r in sound_group)))
                timing.append(dict(engine=engine,delay=delay,readings=readings))
        tests93["first_signal"]=timing
        # These samples were collected in their own transmission, with
        # decoder priming and a different encoder clock from the WAVs.
        sets={}
        for key in ("mixed","clean","mono","silent"):
            folder=root/"onsite"/key
            proof=read(folder/"live-meter.json")
            m=proof["summary"]
            assert m["case"]==key and m["samples"]==4000*m["frames"] and m["fps"]==12
            assert m["windows"]==len(proof["reference"])
            assert digest(folder/"delivered.s16le")==m["sha"]
            for source,label in (("ws","publisher"),("http","api")):
                assert len(proof["observations"][source])==m[label]["checked"]
                for n,state,reading in proof["observations"][source]:
                    assert reading==(proof["reference"].get(str(n//6*6)) if state=="live" else None)
            assert bool(m["low"])==(key=="mixed")
            save(raw/("stereo-"+key+".json"),proof)
            sets[key]=m
        mix=sets["mixed"]
        assert set(mix["low"])=={"left","right","mono"}
        tests93["live"]=dict(frames=sum(v["frames"] for v in sets.values()),windows=sum(v["windows"] for v in sets.values()),
             replies=sum(v[s]["checked"] for v in sets.values() for s in ("api","publisher")),
             signals=mix["intervals"],cost=mix["meter"]["us_per_block"])
        save(raw/"stereo.json",sets)
    edition["checks"]=tests93
    save(raw/"edition.json",edition)
data=dict(edition=edition,story=story,native=native,quality=quality,storage=storage,segments=periods,raw=report,bridges=transports,clips=media,totals=totals,cues=cues,samples=examples,tests=negative,sources=sources)
body=Path(__file__).with_name("book.html").read_text().replace("/*VERIFIED*/",json.dumps(data,ensure_ascii=False,allow_nan=False).replace("<","\\u003c"))
(out/"index.html").write_text(body)
print("evidence",totals,len(media),hashes,negative,flush=True)
checks={str(f.relative_to(out)):dict(bytes=f.stat().st_size,sha256=digest(f)) for f in sorted(out.rglob("*")) if f.is_file()}
save(out/"inventory.json",checks)
print("receipts",len(checks),sum(z["bytes"] for z in checks.values()),flush=True)
