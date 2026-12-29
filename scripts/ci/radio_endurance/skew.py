"""Feed only this test station's SRT packets over a scheduled loopback UDP path."""
import http.server,json,os,socket,subprocess,sys,threading,time
from pathlib import Path
import re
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
def playlist(span):
    n=min(len(chunks),span+int((time.monotonic()-epoch)/2))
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
            data=playlist(int(parts.path.split("/")[-2]))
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

def quantiles(vals):
    return dict(median=round(statistics.median(vals),2),p95=round(statistics.quantiles(vals,n=100,method="inclusive")[94],2),
        max=round(max(vals),2)) if len(vals)>1 else {}
class Impaired:
    def __init__(self,target,profile,seed):
        self.dest=("127.0.0.1",target)
        self.sender=None
        self.inlet=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
        self.returning=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
        for s in (self.inlet,self.returning):
            s.bind(("127.0.0.1",0))
            s.setblocking(False)
        self.name,self.latency,self.variable,self.period,self.outage=profile
        self.rng=random.Random(seed)
        self.port=self.inlet.getsockname()[1]
        self.rows=[dict(observed=0,forwarded=0,bytes=0,dropped=0,dropped_bytes=0,max_inflight=0) for _ in range(2)]
        self.delays=[[],[]]
        self.queue=[]
        self.stop=threading.Event()
        self.order=0
        self.origins=[]
        self.initial=None
        self.first=None
        self.outage_start=None
        self.fault=None
        self.errors=[]
        self.worker=threading.Thread(target=self.exchange)
    def exchange(self):
        try:
            with selectors.DefaultSelector() as wait:
                wait.register(self.inlet,selectors.EVENT_READ,0)
                wait.register(self.returning,selectors.EVENT_READ,1)
                while not self.stop.is_set() or self.queue:
                    until=max(0,min(.03,self.queue[0][0]-time.monotonic())) if self.queue else .03
                    for k,events in wait.select(until):
                        data,src=k.fileobj.recvfrom(65535)
                        now=time.monotonic()
                        if self.first is None:self.first=now
                        dt=now-self.first
                        down=k.data
                        if not down:
                            if self.sender is None:self.sender=src
                            assert src==self.sender and src[0]=="127.0.0.1"
                            s=self.returning;peer=self.dest
                        else:
                            assert src==self.dest and self.sender
                            s=self.inlet;peer=self.sender
                        row=self.rows[down]
                        row["observed"]+=1
                        row["bytes"]+=len(data)
                        # Deliberately leave setup and the last second free of injected loss.
                        # Count all datagrams in each direction, including control traffic.
                        active=1.0<=dt<=15
                        if not down and len(data)>188 and not self.initial:self.initial=dt
                        if active and not down and len(data)>188:self.origins.append(dt)
                        if self.outage and self.outage_start is None and 8<=dt<=13 and not down and len(data)>188:
                            self.outage_start=dt
                        blackout=self.outage_start is not None and dt<self.outage_start+self.outage
                        if active and ((self.period and row["observed"]%self.period==0) or blackout):
                            row["dropped"]+=1
                            row["dropped_bytes"]+=len(data)
                            continue
                        delay=self.latency+self.rng.uniform(-self.variable,self.variable)
                        self.order+=1
                        heapq.heappush(self.queue,(now+delay*.001,self.order,s,peer,data,now,down))
                        row["max_inflight"]=max(row["max_inflight"],len(self.queue))
                    while self.queue and self.queue[0][0]<=time.monotonic():
                        _,_,s,peer,packet,t,direction=heapq.heappop(self.queue)
                        n=s.sendto(packet,peer)
                        assert n==len(packet)
                        self.rows[direction]["forwarded"]+=1
                        self.delays[direction].append(1e3*(time.monotonic()-t))
        except BaseException as e:
            self.errors.append(str(e));self.fault=e
    def close(self):
        self.stop.set()
        self.worker.join(5)
        self.inlet.close();self.returning.close()
        assert not self.worker.is_alive() and not self.fault,self.errors
        for j,row in enumerate(self.rows):
            assert row["observed"]==row["forwarded"]+row["dropped"]
            row["delay_ms"]=quantiles(self.delays[j])

def run(job):
    batch,position,profile,trial=job
    span=1
    mode,latency=[("copy",200),("delta",200),("pipe",200),("record",200)][trial]
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as f:
        f.bind(("127.0.0.1",0));port=f.getsockname()[1]
    link=Impaired(port,profile,batch*100+position)
    file=dest/(str(batch)+"-"+link.name+"-"+str(latency)+"-"+mode+".mp4")
    rx=[*command,"-i",f"srt://127.0.0.1:{port}?mode=listener&latency={latency*1000}&listen_timeout=12000000","-map","0:v:0","-map","0:a:0","-c","copy",str(file)]
    rx[rx.index("error")]="info"
    rx[1:1]=["-debug_ts","-nostats"]
    diagnostic=file.with_suffix(".log")
    log=diagnostic.open("wb")
    listener=subprocess.Popen(rx,stderr=log)
    link.worker.start()
    try:
        time.sleep(.35)
        started=time.monotonic()
        target=f"srt://127.0.0.1:{link.port}?mode=caller&transtype=live&pkt_size=1316&latency=200000&linger=1"
        stream=f"http://127.0.0.1:{server.server_port}/{span}/tv.m3u8"
        ff=["ffmpeg","-nostdin","-nostats","-loglevel","error","-xerror"]
        src=["-protocol_whitelist","http,tcp","-f","hls","-live_start_index","-1","-i",stream]
        options=["-map","0:v:0","-map","0:a:0","-c","copy","-f","mpegts","-muxdelay","0","-flush_packets","1"]
        before=None
        pipe=None
        try:
            if mode in ("pipe","record"):
                before=subprocess.Popen([*ff,*src,"-t","16",*options,"pipe:1"],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
                pipe=before.stdout
                src=["-probesize","512000","-analyzeduration","120000","-f","mpegts","-i","pipe:0"]
            if mode=="delta":options.extend(["-max_interleave_delta","50000"])
            archive=file.with_suffix(".source.mp4")
            saved=["-t","16","-map","0:v:0","-map","0:a:0","-c","copy","-f","mp4",str(archive)] if mode=="record" else []
            tx=subprocess.run([*ff,"-readrate","1",*src,"-t","16",*options,target,*saved],stdin=pipe,capture_output=True,text=True,timeout=44)
        finally:
            if before:
                pipe.close()
                try:before.wait(6)
                except subprocess.TimeoutExpired:before.kill();before.wait()
        _,err=listener.communicate(timeout=19)
        elapsed=round(time.monotonic()-started,4)
    finally:
        if listener.poll() is None:listener.kill();listener.wait()
        link.close()
        log.close()
    err=diagnostic.read_bytes()
    skew=[]
    samples={"video":[],"audio":[]}
    for line in err.decode(errors="replace").splitlines():
        if "demuxer ->" not in line:continue
        found=re.search(r"type:(audio|video).*?pkt_pts_time:([0-9.e-]+)",line)
        if not found:continue
        kind,t=found[1],float(found[2])
        samples[kind].append(t)
        delta=(samples["video"] or [0])[-1]-(samples["audio"] or [0])[-1]
        skew.append(round(1000*abs(delta),2))
    if batch or profile[0]!="direct":diagnostic.unlink()
    source_timing=None
    if mode=="record" and archive.is_file():
        source_timing=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_entries","stream=codec_type,nb_frames,start_time,duration,time_base","-of","json",str(archive)]))["streams"]
        if batch or profile[0]!="direct":archive.unlink()
    notes=dict(exit=before.returncode if before else None,first_elapsed=round(link.first+link.initial-started,3) if link.initial else None,
        skew=quantiles(skew),read={k:len(v) for k,v in samples.items()},archive=source_timing)
    gaps=[round((t2-t1)*1000,1) for t1,t2 in zip(link.origins,link.origins[1:])]
    return dict(file=file.name,batch=batch,diagnostic=notes,mode=mode,first_data_s=round(link.initial,3) if link.initial else None,data_gaps_ms=sorted(gaps,reverse=True)[:15],condition=profile[0]+"_"+mode,receiver_latency_ms=latency,first_drop_window_s=link.outage_start,latency_ms=profile[1],jitter_ms=profile[2],
        drop_each=profile[3],blackout_s=profile[4],elapsed=elapsed,tx=tx.returncode,rx=listener.returncode,
        transport=json.loads(tx.stdout) if tx.stdout else None,errors=tx.stderr[-360:],log=err.decode(errors="replace")[-580:],
        sent=link.rows[0],back=link.rows[1])

def rotate(file,reference=False):
    # Exact access unit payloads for audio. All decoded frames for video.
    prefix=folder/file.stem
    cfg=["-map","0:v:0"]+(["-t","16"] if reference else [])
    cfg+=["-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough","-c:v","rawvideo","-threads:v","1",
          "-enc_time_base:v","1:90000","-f","framehash","-hash","sha256",str(prefix)+".pictures","-map","0:a:0"]
    if reference:cfg+=["-t","16"]
    cfg+=["-c:a","copy","-f","framehash","-hash","sha256",str(prefix)+".aac"]
    decoded=subprocess.run([*command,"-filter_threads","1","-i",str(file),*cfg],capture_output=True,text=True,timeout=38)
    signatures={}
    for label in ("pictures","aac"):
        p=Path(str(prefix)+"."+label)
        entries=[]
        if p.exists():
            for line in p.read_text().splitlines():
                if not line or line[0]=="#":continue
                row=line.split(",")
                entries.append((int(row[2]),row[5].strip()))
        signatures[label]=entries
    return decoded.returncode,decoded.stderr[-680:],signatures

def assess(row):
    file=dest/row["file"]
    row["bytes"]=file.stat().st_size if file.exists() else 0
    row["sha256"]=hashlib.sha256(file.read_bytes()).hexdigest() if row["bytes"] else None
    code,msg,found=rotate(file)
    ok=code==row["tx"]==row["rx"]==0 and not msg
    row.update(decoder_exit=code,decoder_error=msg)
    for key,data in found.items():
        ref=expected[key]
        step=3000 if key=="pictures" else 1024
        first=data[0][0] if data else 0
        count=len(data)
        bad=[i for i in range(1,count) if data[i][0]-data[i-1][0]!=step]
        ordered=sum(g[1]==w[1] for g,w in zip(data,ref))
        timed=0
        for at,h in data:
            offset,rest=divmod(at-first,step)
            if rest==0 and 0<=offset<len(ref) and ref[offset][1]==h:timed+=1
        row[key]=dict(total=count,reference=len(ref),sequential=ordered,at_expected_time=timed,discontinuities=len(bad),
            gap_examples=bad[:5],start=first,last=data[-1][0] if data else None)
        ok=ok and len(ref)==count==ordered==timed and not bad
    row["complete"]=ok
    print(row["batch"],row["condition"],row["receiver_latency_ms"],"status",row["tx"],row["rx"],"drop",row["sent"]["dropped"],"received",
          row["pictures"]["total"],row["aac"]["total"],"ordered",row["pictures"]["sequential"],row["aac"]["sequential"],"proof",ok,flush=True)
    if row["batch"]!=0 or not row["condition"].startswith("direct_"):file.unlink(missing_ok=True)

code,msg,expected=rotate(master,True)
assert code==0 and not msg and len(expected["pictures"])==480 and len(expected["aac"])==750
profiles=[("direct",0,0,0,0),
          ("late",35,6,50,0),("long",14,2,0,.420)]
info=dict(source=os.environ["SOURCE"],aircheck=int(os.environ["AIR_RUN"]),input_sha256=manifest["tv"]["sha256"],
      seconds=16,expected={k:len(v) for k,v in expected.items()},runs=[])
try:
    # No listener overlap across batches. All paths in a batch share a paced HLS window.
    # Pure FFmpeg conditions. Compare interleaving and pacing at the same media position.
    for batch in range(3):
        group=profiles.copy();random.Random(100+batch).shuffle(group)
        for profile in group:
            order=[0,1,2,3]
            random.Random(batch+10*profiles.index(profile)).shuffle(order)
            epoch=time.monotonic()
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as workers:
                rows=list(workers.map(run,[(batch,profiles.index(profile),profile,ms) for ms in order]))
            for row in rows:
                assess(row)
                info["runs"].append(row)
                info["http_resets"]=len(resets)
                (dest/"paths.json").write_text(json.dumps(info,indent=2)+"\n")
finally:
    server.shutdown()
    server.server_close()
    shutil.rmtree(folder)
assert len(info["runs"])==36
assert all(r["complete"] for r in info["runs"] if r["condition"]=="direct_copy" and r["receiver_latency_ms"]==200)
assert all(r["sent"]["dropped"]>0 for r in info["runs"] if r["drop_each"] or r["blackout_s"])
