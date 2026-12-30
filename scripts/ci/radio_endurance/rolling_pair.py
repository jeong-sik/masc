"""Compare the same fMP4 windows with different starting media sequences in two recorder revisions."""
import contextlib,hashlib,http.server,json,os,shutil,subprocess,sys,threading,time,traceback
from pathlib import Path
out=Path(sys.argv[1])
def digest(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def write(name,doc):(out/name).write_text(json.dumps(doc,ensure_ascii=False,indent=2)+"\n")
def read(file):return json.loads(file.read_text())
def make(fps,channels):
    root=out.parent/("raw"+str(fps));root.mkdir()
    wave=lambda n:"aevalsrc=0.1*sin(2*PI*("+str(n)+"+t*13)*t):s=48000:d=49"
    subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-threads","1","-filter_threads","1",
        "-f","lavfi","-i","testsrc2=s=192x108:r="+str(fps)+":d=48","-f","lavfi","-i",wave(500),"-f","lavfi","-i",wave(1200),
        "-map","0:v","-map","1:a","-map","1:a","-map","2:a","-c:v","libx264","-threads:v","1","-g",str(fps*2),
        "-flags:v","+cgop","-sc_threshold","0","-preset","ultrafast","-tune","zerolatency",
        "-c:a","aac","-ac",str(channels),"-b:a",str(96*channels)+"k","-f","hls","-hls_time","2","-hls_list_size","0",
        "-hls_flags","independent_segments","-hls_segment_type","fmp4","-hls_fmp4_init_filename","init_%v.mp4",
        "-var_stream_map","v:0,a:0,name:tv a:1,name:radio a:2,name:wrong","-hls_segment_filename","%v-%09d.m4s","%v.m3u8"],cwd=root,check=True)
    return root

def run(root,fps,channels,side,candidate=True,error="",seconds=8):
    case=f"{fps}-{side}-{error or seconds}-"+("current" if candidate else "before")
    files=out/case
    first={key:13+int(key==side) for key in ("tv","radio")}
    base="/studio/output/main/"+"c"*32+"/"
    output=dict(state="live",fps=fps,width=192,height=108,channels=channels,frames=fps*40,held_frames=0,
        slate_frames=0,silent_blocks=0,playlists={k:base+k+".m3u8" for k in ("tv","radio")})
    source=dict(simulcast="available",programme={"channel":"main"},transmission={"output":output})
    order={k:[] for k in first}
    lists={k:[] for k in first}
    both_waiting=threading.Event(); stopped=[]
    class Service(http.server.BaseHTTPRequestHandler):
        def log_message(self,*a):pass
        def respond(self,data,mime="video/mp4"):
            self.send_response(200)
            self.send_header("Content-Type",mime);self.send_header("Content-Length",str(len(data)));self.end_headers()
            self.wfile.write(data)
        def do_GET(self):
            if self.path=="/studio/status?ch=main":return self.respond(json.dumps(source).encode(),"application/json")
            if not self.path.startswith(base):return self.send_error(404)
            item=self.path[len(base):]
            key="tv" if "tv" in item else "radio"
            if item.endswith(".m3u8"):
                offset=first[key]
                if lists[key] and seconds>8 and error!='stalled':offset=min(17,offset+len(lists[key]))
                if error=="disjoint" and key=="tv":offset=5
                if error=="expired" and lists[key] and key=="tv":offset=18
                count=2 if error=="expired" else 6
                tags=(root/item).read_text().split("#EXTINF:")
                chunk=tags[0].replace("#EXT-X-MEDIA-SEQUENCE:0",f"#EXT-X-MEDIA-SEQUENCE:{offset}")+"".join(
                    "#EXTINF:"+p for p in tags[1+offset:1+offset+count])
                if error=="gap" and key=="radio":chunk=chunk.replace("radio-000000015.m4s","radio-000000017.m4s")
                lists[key].append([offset,count,hashlib.sha256(chunk.encode()).hexdigest()])
                if error=="stalled" and all(len(a)>=2 for a in lists.values()):both_waiting.set()
                return self.respond(chunk.encode(),"application/vnd.apple.mpegurl")
            if not (root/item).is_file():return self.send_error(404)
            if item.endswith(".m4s"):
                i=int(item.partition("-")[2].split(".")[0])
                order[key].append(i)
                if i==15 and error=="withdrawn" and key=="radio":return self.send_error(404)
                if key=="tv" and error=="slow":time.sleep(.035)
            joints=item.replace("radio","wrong") if error=="wrong" else item
            self.respond((root/joints).read_bytes())
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),Service) as server:
        t=threading.Thread(target=server.serve_forever,args=(.04,),daemon=True)
        t.start()
        try:
            script=Path("scripts/radio-aircheck.py")
            if not candidate:script=Path("previous")/script
            args=[sys.executable,"-B",str(script),"--port",str(server.server_port),"--channel","main","--seconds",str(seconds),"--out",str(files)]
            start=time.monotonic()
            if error=="stalled":
                # Only the two real FFmpeg instances spawned by this probe
                # can be addressed. The CLI is waiting on a frozen playlist.
                import signal
                with subprocess.Popen(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True) as parent:
                    try:
                        assert both_waiting.wait(15),"neither fragment feeder may advance"
                        children=Path(f"/proc/{parent.pid}/task/{parent.pid}/children").read_text().split()
                        owned={}
                        for child in children:
                            argv=Path(f"/proc/{child}/cmdline").read_bytes().decode().split("\0")
                            if Path(argv[0]).name!="ffmpeg":continue
                            for dest in ("radio.m4a","tv.mp4"):
                                if str(files/dest) in argv:owned[dest]=int(child)
                        assert len(owned)==2 and len(set(owned.values()))==2
                        stamp=time.monotonic()
                        os.kill(owned["tv.mp4"],signal.SIGKILL)
                        stdout,stderr=parent.communicate(timeout=7)
                        job=subprocess.CompletedProcess(args,parent.returncode,stdout,stderr)
                        stopped.append(dict(terminated_after_ms=round(1000*(time.monotonic()-stamp),2),
                            living=sum(Path(f"/proc/{pid}").exists() for pid in owned.values()),source="frozen"))
                        assert not stopped[0]["living"]
                    finally:
                        if parent.poll() is None:
                            parent.kill()
                            parent.communicate(timeout=10)
            else:
                job=subprocess.run(args,capture_output=True,text=True,timeout=seconds+45)
            wall=round(time.monotonic()-start,3)
        finally:server.shutdown();t.join()
    bad=error not in ("","slow")
    should=candidate and not bad or side=="neither" and not bad
    row=dict(case=case,fps=fps,channels=channels,side=side,error=error,seconds=seconds,candidate=candidate,stopped=stopped,exit=job.returncode,
        should=should,order=order,lists=lists,elapsed=wall,message=job.stderr[:512],receipt=(files/"capture.json").exists())
    report=read(files/"measurement.json") if (files/"measurement.json").exists() else None
    if report:
        fields=report["audio_comparison"]
        row.update(confirmed=report["capture_verified"],source=report.get("first_segment"),inputs=fields.get("start_samples"),
            offset=fields.get("tv_minus_radio_samples"),method=fields["method"],packets=fields.get("common_packets"),
            match=fields["match"],video=report["tv"]["streams"][0]["nb_read_frames"])
    results.append(row)
    print(case,job.returncode,row.get("inputs"),order,job.stderr[:124],flush=True)
    write("points.json",results)
    assert "Traceback" not in job.stderr and job.returncode==int(not should)
    if candidate and not bad:
        expect=max(first.values())
        assert row["source"]==expect and order["tv"][0]==order["radio"][0]==expect
        assert row["match"] and row["confirmed"] and row["method"]=="aac_overlap" and row["offset"]==1024
        assert row["inputs"]["tv"]==round((expect*96000+1023)//1024)*1024+1024
        assert int(row["video"])==fps*seconds and row["packets"]>=seconds*48000//1024-2
        assert all(n==list(range(expect,expect+len(n))) for n in order.values())
        for name in ("tv.mp4","radio.m4a"):
            a=files/name
            assert digest(a)==report["tv" if name=="tv.mp4" else "radio"]["sha256"]
    elif error=="wrong":
        assert row["method"]=="aac_overlap" and row["offset"]==1024 and not row["confirmed"] and not row["match"]
    elif not candidate and side!="neither":
        assert row["method"]=="unverified" and not row["confirmed"]
    elif bad:
        assert not row["receipt"]
    return row
results=[];errors=[]
for fps,channels in [(30,2),(24,1),(12,1)]:
    folder=make(fps,channels)
    for side in ("radio","tv","neither"):
        for candidate in (False,True):
            try:run(folder,fps,channels,side,candidate)
            except Exception:errors.append(traceback.format_exc())
    for fault in ("withdrawn","wrong","expired","disjoint","gap","slow"):
        try:run(folder,fps,channels,"radio",error=fault,seconds=15 if fault=="slow" else 8)
        except Exception:errors.append(traceback.format_exc())
    try:run(folder,fps,channels,"radio",error="stalled",seconds=120)
    except Exception:errors.append(traceback.format_exc())
    for seconds in (1,3,12,15):
        try:run(folder,fps,channels,"tv",seconds=seconds)
        except Exception:errors.append(traceback.format_exc())
    write("errors.json",errors)
print("comparisons",len(results),"incorrect",len(errors),flush=True)
if errors:print(errors[:5],flush=True)
assert len(results)==51 and not errors
