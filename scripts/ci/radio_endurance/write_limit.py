"""Feed only this test station's SRT packets over a scheduled loopback UDP path."""
import http.server,json,os,socket,subprocess,sys,threading,time
from pathlib import Path
import concurrent.futures,hashlib,random,shutil,heapq,selectors,statistics
resets=[]
from urllib.parse import urlsplit,parse_qs

source,dest=map(Path,sys.argv[1:3])
dest.mkdir(parents=True,exist_ok=True)
master=source/"chromium"/"recording"/"tv.mp4"
manifest=json.loads((master.parent/"measurement.json").read_text())
assert hashlib.sha256(master.read_bytes()).hexdigest()==manifest["tv"]["sha256"] and manifest["audio_match"]
command=["ffmpeg","-nostdin","-v","error","-y","-threads","1"]
folder=dest/"out"
folder.mkdir()
subprocess.run([*command,"-i",str(master),"-map","0:v","-map","0:a","-c","copy","-f","hls","-hls_time","2",
        "-hls_segment_type","fmp4","-hls_list_size","0","-hls_flags","independent_segments",
        "-hls_segment_filename",str(folder/"v%02d.m4s"),str(folder/"tv.m3u8")],check=True)
content=(folder/"tv.m3u8").read_text()
init,parts=content.split("#EXTINF:",1)
pairs=("#EXTINF:"+parts).replace("#EXT-X-ENDLIST","").strip().splitlines()
assert len(pairs)==24,pairs
chunks=["\n".join(pairs[j:j+2])+"\n" for j in range(0,len(pairs),2)]
blobs={p.name:p.read_bytes() for p in folder.iterdir() if p.suffix in (".mp4",".m4s")}
def playlist():
    n=min(len(chunks),1+int((time.monotonic()-epoch)/2))
    start=max(0,n-6)
    return (init.replace("#EXT-X-MEDIA-SEQUENCE:0","#EXT-X-MEDIA-SEQUENCE:"+str(start))+"".join(chunks[start:n])
        +("#EXT-X-ENDLIST\n" if n==len(chunks) else "")).encode()
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def log_message(self,*args):pass
    def handle(self):
        try:super().handle()
        except ConnectionResetError:resets.append(time.monotonic())
    def do_GET(self):
        parts=urlsplit(self.path)
        name=parts.path.split("/")[-1]
        if name=="status":
            channel=parse_qs(parts.query)["ch"][0]
            prefix="/studio/output/"+channel+"/"+"a"*32+"/"
            data=json.dumps(dict(programme=dict(channel=channel),simulcast="available",
                 transmission=dict(output=dict(state="live",fps=30,playlists={key:prefix+key+".m3u8" for key in ("tv","radio")})))).encode()
            kind="application/json"
        elif name=="tv.m3u8":
            data=playlist()
            kind="application/vnd.apple.mpegurl"
        elif name in blobs:
            data=blobs[name]
            kind="video/mp4"
        else:return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type",kind)
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.end_headers()
        try:self.wfile.write(data)
        except (BrokenPipeError,ConnectionResetError):pass
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
server.request_queue_size=40
threading.Thread(target=server.serve_forever,daemon=True).start()



# Bound only writes in the specific FFmpeg process that creates a reference.
# The listener, station and every other runner process use normal limits.
bin_dir=dest/"bin"
bin_dir.mkdir()
wrapper=bin_dir/"ffmpeg"
real=shutil.which("ffmpeg")
assert real
wrapper.write_text("""#!/usr/bin/python3
import os,resource,signal,sys
limit=int(os.environ["LIMIT_BYTES"])
if sys.argv[-1].endswith("/reference.mp4"):
    with open(os.environ["CHILD_ID"],"w") as f:f.write(str(os.getpid()))
    if limit:
        signal.signal(signal.SIGXFSZ,signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE,(limit,limit))
os.execv(os.environ["FFMPEG"],[os.environ["FFMPEG"],*sys.argv[1:]])
""")
wrapper.chmod(0o700)
summary=[]
def run(case):
    kind,limit=case
    name=kind+"-"+str(limit)
    path=dest/name
    path.mkdir()
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM if kind=="srt" else socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1",0));port=s.getsockname()[1]
    inp=["-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=10000000"] if kind=="srt" else [
            "-listen","1","-timeout","12","-i",f"rtmp://127.0.0.1:{port}/live/main"]
    target=path/"received.mp4"
    recv=subprocess.Popen([*command,*inp,"-map","0:v:0","-map","0:a:0","-c","copy",str(target)],stderr=subprocess.PIPE)
    try:
        time.sleep(.3)
        start=time.monotonic()
        failed=path/"source"
        env={**os.environ,"PATH":str(bin_dir)+":"+os.environ["PATH"],"FFMPEG":real,
             "LIMIT_BYTES":str(limit),"CHILD_ID":str(path/"process.txt"),"LC_ALL":"C"}
        tx=subprocess.run([sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.server_port),"--channel","main",
            "--"+kind+"-port",str(port),"--save-reference",str(failed),"--seconds","16"],env=env,
            capture_output=True,text=True,timeout=36)
        took=round(time.monotonic()-start,3)
        _,logs=recv.communicate(timeout=18)
        (path/"sender.log").write_text(tx.stdout+tx.stderr)
        (path/"listener.log").write_bytes(logs)
    finally:
        if recv.poll() is None:recv.kill();recv.wait()
    writer=int((path/"process.txt").read_text())
    sent=failed/"reference.mp4"
    measure=subprocess.run([sys.executable,"-B","scripts/radio-check-receiver.py","--reference",failed,"--received",target],
        capture_output=True,text=True,timeout=90)
    data=json.loads(measure.stdout)
    (path/"inspection.json").write_text(measure.stdout)
    row=dict(condition=name,limit=limit,saved=sent.stat().st_size,received=target.stat().st_size if target.is_file() else 0,
        writer_left=Path("/proc/"+str(writer)).exists(),tx=tx.returncode,rx=recv.returncode,elapsed=took,
        receipt=(failed/"sent.json").exists(),details=tx.stderr[-400:],exit=measure.returncode,verified=data["verified"])
    print("checked",row,flush=True)
    return row
try:
    for limit in (2097152,3932160,0):
        epoch=time.monotonic()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as workers:
            results=list(workers.map(run,[("srt",limit),("rtmp",limit)]))
        summary.extend(results)
        (dest/"sizes.json").write_text(json.dumps(summary,indent=2)+"\n")
        for r in results:
            assert not r["writer_left"] and r["received"]>0
            if limit:
                assert r["saved"]==limit and r["tx"]==r["exit"]==1 and not r["receipt"] and not r["verified"]
            else:
                assert r["saved"]>3932160 and r["tx"]==r["exit"]==r["rx"]==0 and r["receipt"] and r["verified"]
finally:
    server.shutdown();server.server_close()
    shutil.rmtree(folder)
    shutil.rmtree(bin_dir)
