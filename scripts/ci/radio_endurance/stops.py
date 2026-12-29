"""Re-serve the captured 1080p programme as a growing fMP4 HLS window on loopback."""
import http.server,json,os,socket,subprocess,sys,threading,time
from pathlib import Path
from urllib.parse import urlsplit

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
    def log_message(self,*args): pass
    def do_GET(self):
        name=urlsplit(self.path).path.rsplit("/",1)[-1]
        now=time.monotonic()-epoch
        if name=="status":
            changed=mode!="lag" and now>3.75
            state="revoked" if changed and mode=="revoke" else "live"
            token=("b" if changed and mode=="switched" else "a")*32
            prefix="/studio/output/main/"+token+"/"
            msg=dict(programme=dict(channel="main"),simulcast="available",
                transmission=dict(output=dict(state=state,fps=30,
                    playlists={k:prefix+k+".m3u8" for k in ("radio","tv")} if state=="live" else None)))
            checks.append([round(now,3),state,token[0]])
            data=json.dumps(msg).encode()
            typ="application/json"
        elif name=="tv.m3u8":
            data=playlist()
            typ="application/vnd.apple.mpegurl"
        elif name in blobs:
            data=blobs[name]
            typ="video/mp4"
        else:return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type",typ)
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        try:self.wfile.write(data)
        except (BrokenPipeError,ConnectionResetError):pass
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
radio=str(server.server_port)
threading.Thread(target=server.serve_forever,daemon=True).start()
rows=[]
def challenge(name):
    global epoch,mode,checks
    mode=name
    checks=[]
    with socket.socket() as sock:
        sock.bind(("127.0.0.1",0))
        port=sock.getsockname()[1]
    file=dest/(name+".mp4")
    pace=["-readrate","0.25"] if mode=="lag" else []
    listener=subprocess.Popen([*command,"-listen","1","-timeout","12",*pace,"-i",f"rtmp://127.0.0.1:{port}/live/main",
        "-map","0:v","-map","0:a","-c","copy",str(file)],stderr=subprocess.PIPE)
    try:
        time.sleep(.32)
        epoch=time.monotonic()
        duration=["--seconds","6"] if name=="lag" else []
        process=subprocess.run([sys.executable,"-B","scripts/radio-aircheck.py","--port",radio,"--channel","main","--rtmp-port",str(port),*duration],
                capture_output=True,text=True,timeout=39)
        ended=time.monotonic()-epoch
        _,errors=listener.communicate(timeout=30)
        entries=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1","-count_frames","-show_entries",
          "stream=codec_type,duration,nb_read_frames","-of","json",str(file)]))
        row=dict(name=name,source=os.environ["SOURCE"],elapsed=round(ended,3),statuses=checks,exit=process.returncode,
            err=process.stderr,stdout=process.stdout,receiver=listener.returncode,receiver_log=errors.decode(),media=entries)
        rows.append(row)
        print(name,row["elapsed"],row["exit"],row["err"][-220:],entries,flush=True)
        (dest/"stops.json").write_text(json.dumps(rows,indent=2))
    finally:
        if listener.poll() is None:listener.kill();listener.wait()
try:
    for mode in ("revoke","switched","lag"):challenge(mode)
finally:
    server.shutdown()
    server.server_close()
    for f in folder.iterdir():f.unlink()
    folder.rmdir()
for row,why in zip(rows,("no active HLS output","studio changed publishers","RTMP receiver did not finish")):
    assert row["exit"]!=0 and not row["stdout"] and why in row["err"],row
    assert len(row["media"]["streams"])==2
    assert all(int(s["nb_read_frames"])>1 for s in row["media"]["streams"])
    if row["name"]!="lag":
        assert 3.75<=row["elapsed"]<8
        assert row["statuses"][-1][1]=="revoked" or row["statuses"][-1][2]=="b"
