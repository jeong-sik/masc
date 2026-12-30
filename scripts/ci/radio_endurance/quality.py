"""Reopen the recorded delivery from the first five-path rehearsal without its browser."""
import hashlib,http.server,json,os,shutil,subprocess,sys,threading,time
from pathlib import Path
source,out=map(Path,sys.argv[1:])
recorder=[sys.executable,"-B","scripts/radio-aircheck.py"]
def digest(file):
    with file.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def save(file,data):
    (out/file).write_text(json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False)+"\n")
def load(file):
    return json.loads(file.read_text())
def meters(file):
    data=subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-filter_threads","1",
        "-threads","1","-i",str(file),"-map","0:a","-c:a","pcm_s16le","-f","s16le","pipe:1"])
    return dict(samples=len(data)//2,pcm=hashlib.sha256(data).hexdigest(),sha256=digest(file))
def rehearsal():
    original=source/"recording"
    seconds=load(original/"measurement.json")["seconds_requested"]
    result=dict(source=os.environ["SOURCE"],origin=int(os.environ["ORIGINAL"]),
        producer=load(source/"mobile.json")["source"],seconds=seconds,tracks={},verified={})
    for key,file in [("tv",original/"tv.mp4"),("radio",original/"radio.m4a"),
                     ("srt",source/"srt"/"received.mp4"),("rtmp",source/"rtmp"/"received.mp4")]:
        result["tracks"][key]=meters(file)
        print(key,result["tracks"][key],flush=True)
    for mode in ["srt","rtmp"]:
        root=source/mode
        tx=load(root/"transfer.json")
        files=[root/"received.mp4"]
        if mode=="srt":files.append(original/"tv.mp4")
        process=subprocess.run([sys.executable,"-B","scripts/radio-check-receiver.py","--reference",root/"sender",
            "--received",*files],capture_output=True,timeout=330)
        details=json.loads(process.stdout)
        save(mode+".json",details)
        assert details["verified"] and process.returncode==0 and tx["sender_exit"]==tx["receiver_exit"]==0
        assert tx["report"]["reference_sha256"]==details["reference"]["sha256"]
        assert all(r["verified"] and r["video"]["matched_in_order"]==seconds*30 and
            r["audio"]["matched_in_order"]*2048==result["tracks"]["tv"]["samples"] for r in details["receivers"])
        assert [r["sha256"] for r in details["receivers"]]==[digest(f) for f in files]
        result["verified"][mode]=True
    assert len({entry["pcm"] for entry in result["tracks"].values()})==1
    save("routes.json",result)
    print("verified",result,flush=True)
    return result

def run(name,where,argv,expected):
    began=time.monotonic()
    proc=subprocess.run([*recorder,*argv],timeout=130,capture_output=True)
    record=dict(name=name,expected=expected,exit=proc.returncode,elapsed=round(time.monotonic()-began,3),
        error=proc.stderr.decode()[:290],args=[Path(t).name if str(t).startswith("/") else str(t) for t in argv])
    if proc.stdout:
        measurements=json.loads(proc.stdout)
        assert measurements==load(where/"measurement.json") and (where/"index.html").is_file()
        record.update(comparison=measurements["audio_match"],source=measurements["publisher_check"],
            matched=measurements["capture_verified"],policy=measurements.get("programme_check"),
            loudness=measurements["tv"]["integrated_lufs"],peak=measurements["tv"]["true_peak_dbtp"],
            windows=measurements["tv"]["intervals_s"],hashes=[measurements[k]["sha256"] for k in ("tv","radio")])
    results.append(record)
    print("check",name,record["exit"],record.get("matched"),record.get("loudness"),record.get("peak"),flush=True)
    save("checks.json",results)
    assert b"Traceback" not in proc.stderr and proc.returncode==expected,record
    return record

def analyse(name,limits,expected):
    folder=out/name
    folder.mkdir()
    for file in ["capture.json","tv.mp4","radio.m4a"]:shutil.copyfile(source/"recording"/file,folder/file)
    row=run(name,folder,["--analyze",folder,*limits],expected)
    assert row["matched"] and row["hashes"]==[routes["tracks"][key]["sha256"] for key in ("tv","radio")]
    return row
results=[]
routes=rehearsal()
limits=["--integrated-lufs","-24","-22","--max-true-peak-dbtp","-2","--max-silence-seconds","3",
        "--max-black-seconds","1","--max-freeze-seconds","2"]
if not Path("scripts/lib/radio_programme_limits.py").is_file():
    assert analyse("reopened",[],0)["policy"] is None
    sys.exit(0)
def exercise(name,pattern,first,second,issues,matched=True):
    folder=out/name
    path=out.parent/("input-"+name)
    path.mkdir()
    signal=lambda a:("anullsrc=channel_layout=mono:sample_rate=48000:d=6" if a==0 else
        "aevalsrc="+str(abs(a))+"*sin(2*PI*"+("500" if a<0 else "1000")+"*t):s=48000:d=6")
    subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1","-filter_threads","1",
        "-f","lavfi","-i",pattern+"=size=960x540:rate=12:duration=6" if pattern=="testsrc2" else "color=c="+pattern+":size=960x540:rate=12:duration=6",
        "-f","lavfi","-i",signal(first),"-f","lavfi","-i",signal(second),"-map","0:v","-map","1:a","-map","2:a",
        "-c:v","libx264","-g","24","-threads:v","1","-preset","ultrafast","-c:a","aac","-f","hls",
        "-hls_segment_type","fmp4","-hls_fmp4_init_filename","init_%v.mp4",
        "-hls_time","2","-var_stream_map","v:0,a:0,name:tv a:1,name:radio","%v.m3u8"],cwd=path,check=True)
    base="/studio/output/main/"+"b"*32+"/"
    station=dict(simulcast="available",programme={"channel":"main"},transmission={"output":dict(
        state="live",fps=12,width=960,height=540,channels=1,frames=72,held_frames=0,slate_frames=0,
        silent_blocks=72 if not first else 0,playlists={k:base+k+".m3u8" for k in ("tv","radio")})})
    files={item.name:item.read_bytes() for item in path.iterdir()}
    class Serve(http.server.BaseHTTPRequestHandler):
        def log_message(self,*a):pass
        def do_GET(self):
            if self.path=="/studio/status?ch=main":
                item=json.dumps(station).encode()
                mime="application/json"
            elif self.path.startswith(base) and self.path[len(base):] in files:
                item=files[self.path[len(base):]]
                mime="application/vnd.apple.mpegurl" if self.path.endswith("m3u8") else "video/mp4"
            else:return self.send_error(404)
            self.send_response(200)
            self.send_header("Content-Type",mime)
            self.send_header("Content-Length",str(len(item)))
            self.end_headers()
            self.wfile.write(item)
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),Serve) as server:
        worker=threading.Thread(target=server.serve_forever,daemon=True)
        worker.start()
        try:
            command=["--port",str(server.server_port),"--channel","main","--seconds","4","--out",folder]
            row=run(name,folder,command+limits,int(bool(issues) or not matched))
            assert row["policy"]["within_limits"]==(not bool(issues)) and row["matched"]==matched,row
            seen={r["metric"] for r in row["policy"]["measurements"] if r["outcome"]!="within"}
            assert seen==issues,(name,seen,issues)
            assert len(row["policy"]["measurements"])==8
            if name=="no-signal":
                again=out/"no-signal-not-requested"
                plain=run(again.name,again,[*command[:-1],again],0)
                assert plain["policy"] is None and plain["matched"] and row["hashes"]==plain["hashes"]
        finally:
            server.shutdown();worker.join()

def edges():
    """Verify the sent picture intervals by decoding all luma samples."""
    import runpy,itertools
    measure=runpy.run_path("scripts/radio-aircheck.py")["measure"]
    policy=runpy.run_path("scripts/lib/radio_programme_limits.py")
    batch=[]
    show=out/"frames"
    show.mkdir()
    for fps in (30,24,12):
        source=dict(width=96,height=54,fps=fps,channels=1)
        for kind,colour,threshold in [("black","black",1),("freeze","blue",2)]:
            for section in ("end","begin","middle"):
                for add in (1,0,-1):
                    n=fps*threshold+add
                    begin={"end":4*fps-n,"begin":0,"middle":fps//3}[section]
                    after=begin+n
                    base=show/f"{kind}-{fps}-{section}-{add}.mp4"
                    subprocess.run(["ffmpeg","-v","error","-xerror","-nostdin","-filter_threads","1",
                        "-f","lavfi","-i",f"testsrc2=s=96x54:r={fps}","-f","lavfi","-i","anullsrc=r=48000:cl=mono",
                        "-vf",f"drawbox=c={colour}:t=fill:enable='between(n,{begin},{after-1})'",
                        "-c:v","libx264","-threads:v","1","-preset","ultrafast","-qp","0",
                        "-c:a","aac","-t","4",str(base)],check=True,timeout=15)
                    for stagger in (0,21):
                        media=base
                        if stagger:
                            media=show/("late-"+base.name)
                            subprocess.run(["ffmpeg","-v","error","-xerror","-nostdin","-itsoffset",str(stagger/1000),"-i",str(base),
                                "-i",str(base),"-map","0:v","-map","1:a","-c","copy",str(media)],check=True,timeout=15)
                        signal=subprocess.check_output(["ffmpeg","-v","error","-xerror","-nostdin","-filter_threads","1","-threads","1",
                            "-i",str(media),"-map","0:v","-vf","extractplanes=y","-fps_mode","passthrough","-threads:v","1","-f","rawvideo","pipe:1"])
                        width=96*54
                        pics=[signal[i:i+width] for i in range(0,len(signal),width)]
                        groups=[]
                        index=0
                        for plane,frames in itertools.groupby(pics):
                            count=sum(1 for _ in frames)
                            if (kind=="black" and set(plane)=={16}) or (kind=="freeze" and count>2):
                                groups.append([index,index+count])
                            index+=count
                        assert len(pics)==fps*4 and groups==[[begin,after]],(media,groups,begin,after)
                        tv=measure(media,4,source,video=True)
                        start=float(next(r for r in tv["streams"] if r["codec_type"]=="video")["start_time"])
                        def result(limit):
                            policy_check=policy["Limits"](None,None,{kind:limit})
                            return policy["check"](policy_check,{"tv":tv,"radio":{}})["measurements"][0]
                        row=result(threshold)
                        equal=result(n/fps) if add>=0 else None
                        found=row["interval_s"] is not None
                        correct=(row["outcome"]==("outside" if add>0 else "within"))
                        duration_ok=abs(row["value"]-(0 if add<0 else n/fps))<.00002
                        batch.append(dict(media=media.name,kind=kind,fps=fps,begin=begin,after=after,step=add,
                            stagger=stagger,start=start,section=section,luma=groups,actual=row,equal=equal,
                            verdict=correct,window=(found==(add>=0)),duration_ok=duration_ok))
        save("frames.json",batch)
        print("decoded edges",fps,len(batch),sum(not r["verdict"] for r in batch),sum(not r["window"] for r in batch),flush=True)
    return batch

if not (source/"output-comparison.json").is_file():
    for key,options in [
        ("wrong-order",["--integrated-lufs","-22","-24"]),("nonfinite",["--max-true-peak-dbtp","nan"]),
        ("short-quiet",["--max-silence-seconds","0.4"]),("short-black",["--max-black-seconds","0.5"]),
        ("short-freeze",["--max-freeze-seconds","1.5"]),("huge",["--max-silence-seconds","inf"])]:
        run(key,out,["--analyze",out/"absent",*options],2)
    for mode in ["--capture-only","--srt-port","--rtmp-port"]:
        run("wrong-mode-"+mode[2:],out,["--channel","main","--port","1","--seconds","2",mode,"54321",*limits],2)
    exercise("tone","testsrc2",.1,.1,set())
    exercise("no-signal","testsrc2",0,0,{"integrated_lufs","true_peak_dbtp","silence"})
    exercise("black","black",.1,.1,{"black","freeze"})
    exercise("held","blue",.1,.1,{"freeze"})
    exercise("loud","testsrc2",.95,.95,{"integrated_lufs","true_peak_dbtp"})
    exercise("low","testsrc2",.01,.01,{"integrated_lufs"})
    exercise("wrong-track","testsrc2",.1,-.1,set(),False)
    series=edges()
baseline=load(source/"recording"/"measurement.json")
def blocked(key):
    media=baseline[key]
    return not (-24<=media["integrated_lufs"]<=-22 and media["true_peak_dbtp"]<=-2 and
        all(b-a<=threshold for kind,threshold in [("silence",3),("black",1),("freeze",2)]
            for a,b in media["intervals_s"].get(kind,[])))
verdict=analyse("reopened",limits,int(blocked("tv") or blocked("radio")))
assert len(verdict["policy"]["measurements"])==8
print("limits",verdict["policy"],flush=True)

if (source/"output-comparison.json").is_file():
    # Recorded silence straddles three seconds across two actual rehearsals.
    # Use the raw decimal endpoints on the longer version. Re-check the
    # requested 3-second cut, then both sides of the actual measured limit.
    from decimal import Decimal
    def length(span):
        a,b=span
        return Decimal(str(b))-Decimal(str(a))
    measured=max(length(span) for key in ("radio","tv") for span in baseline[key]["intervals_s"]["silence"])
    assert measured>3 and verdict["exit"]==1
    assert sorted(x["stream"] for x in verdict["policy"]["measurements"] if x["outcome"]=="outside" and x["metric"]=="silence")==["radio","tv"]
    for name,bar,code in [("lower",measured-Decimal("0.0001"),1),("equal",measured,0)]:
        hit=analyse(name,["--max-silence-seconds",str(bar)],code)
        assert hit["policy"]["within_limits"]==(code==0)
        assert hit["matched"] and max(row["value"] for row in hit["policy"]["measurements"])==float(measured)
        print(name,hit["policy"],flush=True)
    copy=load(source/"output-comparison.json")["summary"]
    assert copy["scores_above_094"]==copy["count"]>100 and not copy["render_faults"]
    save("virtual.json",copy)
else:
    assert len(series)==108 and all(r["verdict"] and r["window"] and r["duration_ok"] for r in series),[r for r in series if not r["verdict"] or not r["window"] or not r["duration_ok"]][:2]
