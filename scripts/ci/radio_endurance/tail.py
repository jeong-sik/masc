"""Re-serve the captured 1080p programme as a growing fMP4 HLS window on loopback."""
import asyncio,concurrent.futures,hashlib,http.server,json,os,random,socket,subprocess,sys,threading,time
from trace_bridge import finish_rtmp
from pathlib import Path
from urllib.parse import urlsplit

source,dest=map(Path,sys.argv[1:3])
dest.mkdir(parents=True,exist_ok=True)
master=source/"chromium"/"recording"/"tv.mp4"
def packets(path):
    command=["ffprobe","-v","error","-threads","1","-show_packets","-show_data_hash","sha256",
        "-show_entries","packet=codec_type,pts_time,size,data_hash","-of","json",str(path)]
    result=json.loads(subprocess.check_output(command))["packets"]
    return {key:[p for p in result if p["codec_type"]==key] for key in ("video","audio")}
ref=packets(master)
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
    def log_message(self,fmt,*args):
        pass
    def do_GET(self):
        name=urlsplit(self.path).path.lstrip("/")
        data=playlist() if name=="tv.m3u8" else blobs.get(name)
        if not data:return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type","application/vnd.apple.mpegurl" if name.endswith("m3u8") else "video/mp4")
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.end_headers()
        try:self.wfile.write(data)
        except (BrokenPipeError,ConnectionResetError):pass
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
origin="http://127.0.0.1:"+str(server.server_port)+"/tv.m3u8"
thread=threading.Thread(target=server.serve_forever,daemon=True)
thread.start()
report=dict(source=os.environ["SOURCE"],aircheck=os.environ["AIR_RUN"],sha=hashlib.sha256(master.read_bytes()).hexdigest(),runs=[])
def test(spec):
    name,rate=spec
    with socket.socket() as s:
        s.bind(("127.0.0.1",0))
        url=f"rtmp://127.0.0.1:{s.getsockname()[1]}/live/main"
    out=folder/f"{name}-{rate}.mp4"
    rx=[*command,"-listen","1","-timeout","12"]
    if rate:rx.extend(["-readrate",str(rate)])
    rx.extend(["-i",url,"-map","0:v:0","-map","0:a:0","-c","copy","-movflags","+faststart",str(out)])
    listener=subprocess.Popen(rx,stderr=subprocess.PIPE)
    pool=None
    metrics={}
    if name:
        dest_port=int(url.split(":")[-1].split("/")[0])
        local=socket.socket()
        local.bind(("127.0.0.1",0))
        local.listen(1)
        local.setblocking(False)
        url=f"rtmp://127.0.0.1:{local.getsockname()[1]}/live/main"
        pool=concurrent.futures.ThreadPoolExecutor(max_workers=1)
        def finish():
            async def path():
                try:
                    return await asyncio.wait_for(finish_rtmp(local,dest_port,metrics,"busy" in name),38)
                finally:local.close()
            return asyncio.run(path())
        future=pool.submit(finish)
    try:
        time.sleep(.33)
        sent=time.monotonic()
        flags=["-flush_packets","1","-tcp_nodelay","1"] if name!="base" else []
        if "eager" in name:flags+=["-rtmp_flush_interval","1"]
        sender=subprocess.run([*command,"-progress","pipe:1","-nostats","-xerror","-protocol_whitelist","http,tcp",
                "-readrate","1","-f","hls","-live_start_index","-1","-i",origin,"-t","16",
                "-map","0:v:0","-map","0:a:0","-c","copy","-f","flv","-flvflags","no_duration_filesize",*flags,url],
                capture_output=True,text=True,timeout=36)
        delivered=time.monotonic()
        _,err=listener.communicate(timeout=14)
        row=dict(setting=name,rate=rate,transport=metrics,flags=flags,send_s=round(delivered-sent,3),read_s=round(time.monotonic()-sent,3),
            sender=sender.returncode,receiver=listener.returncode,errors=err.decode()[-400:],sender_log=sender.stderr[-400:],
            progress=sender.stdout.splitlines()[-10:])
        if pool:
            try:row["drain_seconds"]=round(future.result(timeout=8),4)
            except Exception as exc:row["drain_error"]=repr(exc)
        data=packets(out)
        for key,recv in data.items():
            exact=sum(a["data_hash"]==b["data_hash"] for a,b in zip(recv,ref[key]))
            row[key]=dict(total=len(recv),equal=exact,last_pts=recv[-1]["pts_time"],first_pts=recv[0]["pts_time"])
        print(name,rate,metrics,row["send_s"],row["video"],row["audio"],flush=True)
        out.unlink()
        return row
    finally:
        if listener.poll() is None:listener.kill();listener.wait()
        if pool: pool.shutdown(wait=True)
try:
    for j in range(8):
        specs=[(name,.87) for name in ("regular","eager","busy","busy-eager")]
        random.Random(j).shuffle(specs)
        epoch=time.monotonic()
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            report["runs"].extend(pool.map(test,specs))
        (dest/"tail.json").write_text(json.dumps(report,indent=2)+"\n")
finally:
    server.shutdown()
    server.server_close()
    for f in folder.iterdir():f.unlink()
    folder.rmdir()
