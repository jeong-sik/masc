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


prior=Path(sys.argv[3])
past=json.loads((prior/"paths.json").read_text())
assert past["input_sha256"]==manifest["tv"]["sha256"] and past["aircheck"]==int(os.environ["AIR_RUN"])
old={}
for r in past["runs"]:
    if r["batch"]!=0:continue
    archive=prior/r["file"]
    assert r["tx"]==r["rx"]==0 and hashlib.sha256(archive.read_bytes()).hexdigest()==r["sha256"]
    old[r["file"]]=r
assert len(old)==6
relay=[sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.server_port),"--channel","main"]
check=[sys.executable,"-B","scripts/radio-check-receiver.py"]
reference=dest/"sender"
new=dest/"received.mp4"
with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as reserve:
    reserve.bind(("127.0.0.1",0))
    port=reserve.getsockname()[1]
rx=[*command,"-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=12000000",
      "-map","0:v:0","-map","0:a:0","-c","copy",str(new)]
listener=subprocess.Popen(rx,stderr=subprocess.PIPE)
try:
    time.sleep(.35)
    epoch=time.monotonic()
    tx=subprocess.run([*relay,"--seconds","16","--srt-port",str(port),"--save-reference",reference],
        capture_output=True,text=True,timeout=48)
    _,err=listener.communicate(timeout=19)
    (dest/"sender.log").write_text(tx.stdout+tx.stderr)
    (dest/"receiver.log").write_bytes(err)
    assert tx.returncode==listener.returncode==0,(tx.stderr,err)
    assert not (reference.stat().st_mode&0o077)
    for file in ("reference.mp4","sent.json"):assert (reference/file).is_file() and not (reference/file).stat().st_mode&0o077
finally:
    if listener.poll() is None:listener.kill();listener.wait()
    server.shutdown()
    server.server_close()
    shutil.rmtree(folder)

shifted=dest/"offset.mp4"
subprocess.run([*command,"-itsoffset","0.05","-i",new,"-i",new,"-map","0:v:0","-map","1:a:0","-c","copy",shifted],check=True)
wrong=dest/"wrong.mp4"
subprocess.run([*command,"-i",new,"-map","0:v:0","-map","0:a:0","-c:v","copy","-c:a","aac","-af","volume=0.5",wrong],check=True)

def verify(name,folder,files,code):
    started=time.monotonic()
    proc=subprocess.run([*check,"--reference",folder,"--received",*files],capture_output=True,timeout=190)
    elapsed=round(time.monotonic()-started,3)
    (dest/(name+".json")).write_bytes(proc.stdout)
    print(name,proc.returncode,elapsed,proc.stderr[-120:],flush=True)
    assert proc.returncode==code and not proc.stderr,(proc.stdout[-970:],proc.stderr[-970:])
    answer=json.loads(proc.stdout)
    assert answer["verified"]==(code==0),answer
    return answer,elapsed
positive,took=verify("direct",reference,[new],0)
ra=positive["reference"]
assert ra["video_frames"]==480 and ra["aac_packets"]==750
assert ra["sha256"]==json.loads(tx.stdout)["reference_sha256"]
cases,elapsed=verify("recheck",reference,[*(prior/k for k in sorted(old)),shifted,wrong,reference/"reference.mp4"],1)
by_name={r["file"]:r for r in cases["receivers"]}
for key,row in by_name.items():
    print(key,row.get("video",{}).get("matched_in_order"),row.get("audio",{}).get("matched_in_order"),row["verified"],row.get("error"),flush=True)
for key,v in old.items():
    row=by_name[key]
    assert row["sha256"]==v["sha256"] and row["verified"]==v["complete"],(row,v)
assert not by_name["0-late.mp4"]["verified"] and not by_name["0-long.mp4"]["verified"]
assert by_name["0-long.mp4"]["audio"]["received"]==749
offset=by_name["offset.mp4"]
assert not offset["verified"] and offset["audio"]["matched_in_order"]==750 and offset["video"]["matched_in_order"]==480
assert 48000<=offset["audio"]["max_time_error_us"]<=52000
assert not by_name["wrong.mp4"]["verified"] and by_name["wrong.mp4"]["video"]["verified"]
assert not by_name["reference.mp4"]["verified"]
saved=(reference/"sent.json").read_bytes()
original=(reference/"reference.mp4").read_bytes()
for tag in ("missing","altered","truncated"):
    try:
        if tag=="missing":(reference/"sent.json").unlink()
        if tag=="altered":
            changed=json.loads(saved)
            changed["sent"]["seconds"]=17
            (reference/"sent.json").write_text(json.dumps(changed))
        if tag=="truncated":(reference/"reference.mp4").write_bytes(original[:-1])
        invalid,_=verify(tag,reference,[new],1)
        assert invalid["error"]
    finally:
        (reference/"sent.json").write_bytes(saved)
        if tag=="truncated":(reference/"reference.mp4").write_bytes(original)
bad=[]
for arguments,expected in [(["--srt-port",str(port)],2),(["--out",str(dest/"unused"),"--seconds","16"],2),
    (["--srt-port",str(port),"--seconds","16"],1)]:
    proc=subprocess.run([*relay,*arguments,"--save-reference",reference],capture_output=True,timeout=10)
    assert proc.returncode==expected and b"Traceback" not in proc.stderr
    assert (reference/"sent.json").read_bytes()==saved and (reference/"reference.mp4").read_bytes()==original
    bad.append(proc.returncode)
(dest/"result.json").write_text(json.dumps(dict(source=os.environ["SOURCE"],parent=int(os.environ["PRIOR_RUN"]),
    aircheck=int(os.environ["AIR_RUN"]),input_sha256=manifest["tv"]["sha256"],direct_s=took,compare_s=elapsed,
    sender=tx.returncode,receiver=listener.returncode,negative_options=bad,http_resets=len(resets)),indent=2)+"\n")
