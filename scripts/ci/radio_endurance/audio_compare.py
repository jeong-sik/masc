"""Compare two recorder revisions against frozen pairs. No broadcaster or public service is contacted."""
import hashlib,http.server,json,subprocess,sys,threading,time
from pathlib import Path

before,after,out=map(Path,sys.argv[1:])
out.mkdir()
summary=[]
def digest(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def save():
    (out/"cases.json").write_text(json.dumps(summary,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def read(path):
    pcm=subprocess.check_output(["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1","-filter_threads","1",
        "-i",str(path),"-map","0:a","-c:a","pcm_s16le","-f","s16le","pipe:1"])
    return dict(sha256=hashlib.sha256(pcm).hexdigest(),bytes=len(pcm),zero=not any(pcm))
def observe(name,left,right,match):
    root=out/name
    source=root/"input"
    source.mkdir(parents=True)
    path="/studio/output/main/"+("b"*32)+"/"
    def synth(channels):
        return "aevalsrc="+"|".join(x if x=="0" else "0.1*sin(2*PI*t*("+x+"))" for x in channels)+":s=48000:d=5"
    assert len(left)==len(right)
    subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-xerror","-filter_threads","1",
        "-f","lavfi","-i","testsrc2=size=960x540:rate=12:duration=5",
        "-f","lavfi","-i",synth(left),"-f","lavfi","-i",synth(right),
        "-map","0:v","-map","1:a","-map","2:a","-c:v","libx264","-g","24","-threads:v","1","-preset","ultrafast",
        "-c:a","aac","-f","hls","-hls_segment_type","fmp4","-hls_fmp4_init_filename","init_%v.mp4",
        "-hls_time","2","-var_stream_map","v:0,a:0,name:tv a:1,name:radio","%v.m3u8"],cwd=source,check=True)
    profile=dict(width=960,height=540,fps=12,frames=60,held_frames=0,slate_frames=0,silent_blocks=60 if name=="quiet" else 0,
        state="live",channels=len(left),playlists={k:path+k+".m3u8" for k in ("tv","radio")})
    info=dict(playlist=path,files={f.name:digest(f) for f in source.iterdir()})
    class Serve(http.server.BaseHTTPRequestHandler):
        def log_message(self,*a):pass
        def do_GET(self):
            if self.path=="/studio/status?ch=main":
                mime="application/json"
                blob=json.dumps(dict(simulcast="available",programme={"channel":"main"},transmission={"output":profile})).encode()
            elif self.path.startswith(path) and self.path[len(path):] in info["files"]:
                key=self.path[len(path):]
                mime="application/vnd.apple.mpegurl" if key.endswith("m3u8") else "video/mp4" if "tv" in key else "audio/mp4"
                blob=(source/key).read_bytes()
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type",mime)
            self.send_header("Content-Length",str(len(blob)))
            self.end_headers()
            self.wfile.write(blob)
    item=dict(case=name,tv=left,radio=right,expected=match,source=info["files"],observations=[])
    summary.append(item)
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),Serve) as server:
        task=threading.Thread(target=server.serve_forever,daemon=True)
        task.start()
        try:
            for tag,program in (("before",before),("after",after)):
                target=root/tag
                call=[sys.executable,"-B",str(program),"--port",str(server.server_port),"--channel","main",
                    "--seconds","4","--out",str(target)]
                started=time.monotonic()
                result=subprocess.run(call,capture_output=True,timeout=45)
                seconds=round(time.monotonic()-started,3)
                (root/(tag+".log")).write_bytes(result.stderr)
                observation=dict(revision=tag,exit=result.returncode,seconds=seconds,error=result.stderr.decode()[:350])
                item["observations"].append(observation)
                save()
                print(name,tag,observation,flush=True)
                report=json.loads((target/"measurement.json").read_text())
                assert report==json.loads(result.stdout)
                assert (target/"index.html").is_file()
                pcm=[read(target/f) for f in ("tv.mp4","radio.m4a")]
                assert pcm[0]["bytes"]==pcm[1]["bytes"] and (pcm[0]==pcm[1])==match
                assert (name=="quiet")==all(c["zero"] for c in pcm)
                rs=[report[k] for k in ("tv","radio")]
                observation.update(audio_match=report.get("audio_match"),pcm=pcm,blocks=[next(
                    x["nb_read_frames"] for x in r["streams"] if x["codec_type"]=="audio") for r in rs],
                    lufs=[r["integrated_lufs"] for r in rs],peak=[r["true_peak_dbtp"] for r in rs],
                    silent=[r["intervals_s"]["silence"] for r in rs],metertime=report["measurement_seconds"])
                save()
                if tag=="after":
                    assert report["audio_match"] is match
                    assert [r["pcm_s16le_sha256"] for r in rs]==[q["sha256"] for q in pcm]
                    assert result.returncode==int(not match) and b"Traceback" not in result.stderr
                else:assert result.returncode==0 and "audio_match" not in report
        finally:
            server.shutdown();task.join()
    a,b=item["observations"]
    assert all(a[k]==b[k] for k in ("pcm","blocks","lufs","peak","silent"))
    print(name,"samples",a["pcm"][0]["bytes"]//2,"matches",match,"level",b["lufs"],"same meters",flush=True)
for job in [
    ("same-mono",["500"],["500"],True),
    ("wrong-tone",["500"],["1500"],False),
    ("quiet",["0","0"],["0","0"],True),
    ("same-stereo",["500","1000"],["500","1000"],True),
    ("reversed",["500","1000"],["1000","500"],False),
    ("polarity",["500"],["-500"],False),
]:
    observe(*job)
save()
print("received",len(summary),"newly refused",sum(r["observations"][-1]["exit"]==1 for r in summary))
