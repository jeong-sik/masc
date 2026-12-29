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
    n=min(len(chunks),1+offset+int((time.monotonic()-epoch)/2))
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
            if name.endswith(".m4s"):requests.append([round(time.monotonic()-epoch,4),name])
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



summary=[]
def run(kind):
    # Local test channels are identical. The source begins at different
    # media sequence positions so that the AAC phase varies at the join.
    srt=kind=="srt"
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM if srt else socket.SOCK_STREAM) as setup:
        setup.bind(("127.0.0.1",0))
        port=setup.getsockname()[1]
    name=f"{offset:02d}-{seconds:02d}-{kind}"
    folder=dest/name
    folder.mkdir()
    file=folder/"received.mp4"
    source=["-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=10000000"] if srt else [
            "-listen","1","-timeout","12","-i",f"rtmp://127.0.0.1:{port}/live/main"]
    rx=subprocess.Popen([*command,*source,"-map","0:v:0","-map","0:a:0","-c","copy",str(file)],stderr=subprocess.PIPE)
    try:
        time.sleep(.28)
        start=time.monotonic()
        tx=subprocess.run([sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.server_port),
                 "--channel","main","--seconds",str(seconds),"--"+kind+"-port",str(port),
                 "--save-reference",str(folder/"source")],capture_output=True,text=True,timeout=seconds+29)
        _,logs=rx.communicate(timeout=15)
        (folder/"sender.log").write_text(tx.stdout+tx.stderr)
        (folder/"listener.log").write_bytes(logs)
        return dict(mode=kind,s=seconds,offset=offset,name=name,rx=rx.returncode,tx=tx.returncode,
           sender=json.loads(tx.stdout) if tx.stdout else None,wall=round(time.monotonic()-start,4),
           error=tx.stderr[-400:],rx_error=logs.decode(errors="replace")[-300:])
    finally:
        if rx.poll() is None:rx.kill();rx.wait()
def inspect(entry):
    here=dest/entry["name"]
    started=time.monotonic()
    cp=subprocess.run([sys.executable,"-B","scripts/radio-check-receiver.py","--reference",here/"source",
        "--received",here/"received.mp4"],capture_output=True,text=True,timeout=80)
    (here/"check.json").write_text(cp.stdout)
    outcome=json.loads(cp.stdout)
    for what,filename in (("sent","source/reference.mp4"),("arrived","received.mp4")):
        file=here/filename
        if not file.exists():continue
        brief=subprocess.run(["ffprobe","-v","error","-count_packets","-show_entries",
           "stream=codec_type,start_time,duration,time_base,nb_read_packets","-of","json",str(file)],capture_output=True,text=True)
        entry[what]=json.loads(brief.stdout) if brief.returncode==0 else None
    entry.update(duration=round(time.monotonic()-started,3),checked=outcome,exit=cp.returncode)
    ref=outcome.get("reference",{})
    ok=entry["tx"]==entry["rx"]==cp.returncode==0 and outcome["verified"] and ref.get("video_frames")==30*entry["s"]
    print(entry["name"],entry["tx"],entry["rx"],cp.returncode,ref.get("aac_packets"),ref.get("video_minus_audio_us"),ok,entry["error"][-180:],flush=True)
    if ok and entry["offset"]!=7:
        for name in ("received.mp4","source/reference.mp4"):(here/name).unlink()
    entry["complete"]=ok
try:
    for offset,seconds in [(0,1),(1,1),(2,3),(3,5),(4,7),(5,8),(6,1),(6,5),(7,8),(8,4),(9,3),(10,1)]:
        requests=[]
        epoch=time.monotonic()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as workers:
            both=list(workers.map(run,["srt","rtmp"]))
        for entry in both:inspect(entry)
        summary.append(dict(offset=offset,seconds=seconds,requests=requests,paths=both))
        (dest/"late.json").write_text(json.dumps(dict(master=manifest["tv"]["sha256"],sets=summary),indent=2)+"\n")
finally:
    server.shutdown()
    server.server_close()
    shutil.rmtree(folder)
assert len(summary)==12 and all(r["complete"] for item in summary for r in item["paths"])
