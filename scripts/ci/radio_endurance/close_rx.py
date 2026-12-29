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
change="active"
requests=[]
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
            requests.append((time.monotonic(),change))
            if change=="revoked":return self.send_error(403)
            channel=parse_qs(parts.query)["ch"][0]
            prefix="/studio/output/"+channel+"/"+("b" if change=="changed" else "a")*32+"/"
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



import signal
receipt=[]
def exists(pid):
    try:os.kill(pid,0)
    except ProcessLookupError:return False
    return True
def children(p):
    return [int(k) for k in Path(f"/proc/{p}/task/{p}/children").read_text().split()]
def test(action,seq):
    global change,requests,epoch
    change="active"
    requests=[]
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1",0));port=s.getsockname()[1]
    target=dest/(action+"-"+str(seq)+".mp4")
    ref=dest/(action+"-"+str(seq))
    rx=[*command,"-progress","pipe:1","-nostats","-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=10000000",
        "-map","0:v:0","-map","0:a:0","-c","copy",str(target)]
    if action=="early":rx[-1:-1]=["-t","3"]
    opts=[["--seconds","16","--save-reference",str(ref)],["--seconds","16"],[]][seq]
    with open(dest/(ref.name+".listener"),"wb") as errors:
        listener=subprocess.Popen(rx,stdout=subprocess.PIPE,stderr=errors,text=True)
        try:
            time.sleep(.35)
            epoch=time.monotonic()
            command_line=[sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.server_port),
                 "--channel","main","--srt-port",str(port),*opts]
            tx=subprocess.Popen(command_line,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True,text=True)
            try:
                with selectors.DefaultSelector() as watch:
                    watch.register(listener.stdout,selectors.EVENT_READ)
                    assert watch.select(13),action
                    line=listener.stdout.readline()
                assert line and tx.poll() is None
                pids=children(tx.pid)
                running=[Path(f"/proc/{p}/cmdline").read_bytes().split(b"\x00") for p in pids]
                assert len(pids)==2 and all(b"ffmpeg" in parts[0] for parts in running),(action,pids)
                ordered=next(pid for pid,parts in zip(pids,running) if b"pipe:1" in parts and b"hls" in parts)
                sending=next(pid for pid,parts in zip(pids,running) if b"pipe:0" in parts)
                at=time.monotonic()
                if action=="int":listener.send_signal(signal.SIGINT)
                elif action=="kill":listener.kill()
                elif action=="early":pass
                else:raise AssertionError(action)
                def wait_for(child):
                    details=child.communicate(timeout=33)
                    return details,round(time.monotonic()-at,4)
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    (receiver_data,closed),((stats,log),wait)=list(pool.map(wait_for,[listener,tx]))
                (dest/(ref.name+".sender")).write_text(log+stats)
                alive=[p for p in pids if exists(p)]
                assert not alive,(action,alive)
                if action=="interrupt":assert not ref.exists()
                if action in ("revoked","changed"):assert requests[-1][1]==action
            finally:
                if tx.poll() is None:os.killpg(tx.pid,signal.SIGKILL);tx.wait()
        finally:
            if listener.poll() is None:listener.kill();listener.wait()
    result=dict(receiver_close_s=closed,after_close_s=round(wait-closed,4),timed=seq!=2,save=seq==0,reason=action,seq=seq,pids=pids,outstanding=alive,status=tx.returncode,elapsed_s=wait,
        receiver_status=listener.returncode,first_receiver_record=line.strip(),sent_file=(ref/"sent.json").exists(),
        observations=[(round(t-epoch,3),state) for t,state in requests],error=log[-350:])
    print(action,seq,tx.returncode,listener.returncode,wait,closed,round(wait-closed,4),alive,flush=True)
    receipt.append(result)
    (dest/"stops.json").write_text(json.dumps(receipt,indent=2)+"\n")
    for f in (target,ref/"reference.mp4"):f.unlink(missing_ok=True)
try:
    for seq in range(3):
        for name in ("int","kill","early"):test(name,seq)
finally:
    server.shutdown()
    server.server_close()
    shutil.rmtree(folder)

assert all(r["status"]!=0 and not r["sent_file"] for r in receipt)
