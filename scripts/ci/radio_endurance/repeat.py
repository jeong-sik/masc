"""Re-serve the captured 1080p programme as a growing fMP4 HLS window on loopback."""
import http.server,json,os,socket,subprocess,sys,threading,time
from pathlib import Path
import concurrent.futures,hashlib,random,shutil
from urllib.parse import urlsplit,parse_qs

source,dest=map(Path,sys.argv[1:3])
dest.mkdir(parents=True,exist_ok=True)
master=source/"chromium"/"recording"/"tv.mp4"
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
def packets(path):
    cmd=["ffprobe","-v","error","-threads","1","-show_packets","-show_data_hash","sha256",
        "-show_entries","packet=codec_type,pts_time,data_hash","-of","json",str(path)]
    records=json.loads(subprocess.check_output(cmd))["packets"]
    return {key:[row for row in records if row["codec_type"]==key] for key in ("video","audio")}
ref=packets(master)
info={"source":os.environ["SOURCE"],"aircheck":os.environ["AIR_RUN"],"input_sha256":hashlib.sha256(master.read_bytes()).hexdigest(),"runs":[]}
def attempt(spec):
    batch,channel,rate,length=spec
    with socket.socket() as s:
        s.bind(("127.0.0.1",0))
        local=s.getsockname()[1]
    file=folder/f"{batch}-{len(channel)}-{rate}.mp4"
    rx=[*command,"-listen","1","-timeout","12"]
    if rate:rx+=["-readrate",str(rate)]
    rx+=["-i",f"rtmp://127.0.0.1:{local}/live/{channel}","-map","0:v:0","-map","0:a:0","-c","copy",str(file)]
    process=subprocess.Popen(rx,stderr=subprocess.PIPE)
    try:
        time.sleep(.3)
        started=time.monotonic()
        ctl=subprocess.run([sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.server_port),
            "--channel",channel,"--seconds",str(length),"--rtmp-port",str(local)],capture_output=True,text=True,timeout=39)
        _,err=process.communicate(timeout=15)
        row=dict(batch=batch,channel=channel,rate=rate,seconds=length,elapsed=round(time.monotonic()-started,3),
            sender=ctl.returncode,receiver=process.returncode,report=json.loads(ctl.stdout) if ctl.stdout else None,
            sender_error=ctl.stderr[-512:],receiver_log=err.decode()[-512:])
        got=packets(file)
        ok=ctl.returncode==process.returncode==0
        for key,limit in (("video",length*30),("audio",length*48000//1024)):
            expect=ref[key][:limit]
            actual=got[key]
            correct=sum(a["data_hash"]==b["data_hash"] for a,b in zip(actual,expect))
            row[key]={"expected":limit,"total":len(actual),"equal":correct,"last_pts":actual[-1]["pts_time"] if actual else None}
            ok=ok and correct==len(actual)==limit
        row["ok"]=ok
        if not ok or batch in (0,9) and channel=="main" and rate:shutil.move(file,dest/file.name)
        print(batch,len(channel),rate,length,ctl.returncode,row["video"],row["audio"],row["sender_error"][:140],flush=True)
        return row
    finally:
        if process.poll() is None:process.kill();process.wait()
        file.unlink(missing_ok=True)
try:
    for i in range(10):
        trials=[(i,ch,rate,8 if i%2 else 16) for ch in ("main","s"+"a"*62+"z") for rate in (0,.87)]
        random.Random(81+i).shuffle(trials)
        epoch=time.monotonic()
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            info["runs"].extend(pool.map(attempt,trials))
        (dest/"repeat.json").write_text(json.dumps(info,indent=2)+"\n")
finally:
    server.shutdown()
    server.server_close()
    for f in folder.iterdir():f.unlink()
    folder.rmdir()
assert len(info["runs"])==40 and all(row["ok"] for row in info["runs"])
