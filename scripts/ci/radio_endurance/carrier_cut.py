"""Cross-check MPEG-TS/SRT cuts against unrounded input packet PTS before MP4 muxing."""
import hashlib,json,math,os,runpy,socket,subprocess,sys,tempfile,time
from pathlib import Path
from fractions import Fraction
out=Path(sys.argv[1])
test=runpy.run_path("addons/tests/radio_link_receivers.py")
before=runpy.run_path("previous/addons/tests/radio_link_receivers.py")
ff=["ffmpeg","-nostdin","-hide_banner","-loglevel","error","-n"]
def call(command):
    subprocess.run(command,check=True,timeout=25)
def packets(file):
    return json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","a:0","-show_packets",
        "-show_entries","packet=pts,pts_time:stream=time_base","-of","json",file],timeout=10))
def hashes(rows):
    return [r["data_hash"] for r in rows["audio"]]
def measure(f,offset,transport):
    ts,complete,legacy,exact=[f/(str(offset)+transport+suffix) for suffix in (".ts","all.mp4","legacy.mp4","exact.mp4")]
    call([*ff,"-f","lavfi","-i","testsrc2=size=144x80:rate=30:duration=6","-itsoffset",f"{offset/48000:.8f}",
          "-i",tone,"-c:v","libx264","-threads","1","-bf","0","-g","30","-c:a","copy","-muxdelay","0",ts])
    raw=packets(ts)
    tb=Fraction(raw["streams"][0]["time_base"])
    source=[p["pts"]*tb*48000 for p in raw["packets"]]
    assert all(t.denominator==1 for t in source)
    assert source[0]==offset and source==[offset+i*1024 for i in range(len(source))],(source[:4],offset,tb)
    want=len([q for q in source if q<192000])
    call([*ff,"-i",ts,"-map","0","-c","copy","-movie_timescale","48000",complete])
    ref=test["packets"](complete)
    assert len(ref["audio"])==len(source)
    stdin=["-i",str(ts)]
    if transport=="srt":
        with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.1",0))
            address="srt://127.0.0.1:"+str(sock.getsockname()[1])
        stdin=["-i",address+"?mode=listener&latency=200000&listen_timeout=9000000"]
    cmd=test["receiver_command"](stdin,exact,interrupted=True)
    # A single demuxer and the same input packets feed both simultaneous MP4 cuts.
    cmd += ["-map","0:v:0","-map","0:a:0","-c","copy","-t","4",str(legacy)]
    tx=None
    if transport=="srt":
        rx=subprocess.Popen(cmd,stderr=subprocess.PIPE)
        try:
            time.sleep(.55)
            tx=subprocess.run([*ff,"-re","-i",ts,"-map","0","-c","copy","-muxdelay","0","-f","mpegts",
                          address+"?mode=caller&latency=200000"],timeout=20,capture_output=True)
            _,errs=rx.communicate(timeout=12)
            assert rx.returncode==0,errs[-390:]
        finally:
            if rx.poll() is None:rx.kill()
            rx.wait()
    else:
        call(cmd)
    old=before["packets"](legacy)
    new=test["packets"](exact)
    original=hashes(ref)[:want]
    assert hashes(old)==hashes(new)==original and len(new["video"])==len(old["video"])==120
    assert [v["data_hash"] for v in old["video"]]==[v["data_hash"] for v in new["video"]]
    prior=round(float(old["audio"][0]["pts_time"])*48000)
    recorded=new["audio"][0]["pts"]
    measured=test["audio_packets"](4,recorded)
    prior_count=math.ceil((4-float(old["audio"][0]["pts_time"]))*48000/1024)
    assert measured==want and recorded==offset,(measured,want,offset,recorded)
    assert [p["pts"] for p in new["audio"]]==source[:want]
    return dict(start=offset,link=transport,old_first=prior,first=recorded,old_expected=prior_count,
        expected=measured,received=len(original),source_before_cut=want,next_input=int(source[want]),
        packet_hashes_match=True,video=120,near_miss_rejected=(measured!=want-1 and measured!=want+1),
        srt_exit=tx.returncode if tx is not None else None,
        first_ticks=raw["packets"][0]["pts"],clock=str(tb),signature=hashlib.sha256("".join(original).encode()).hexdigest())
rows=[]
with tempfile.TemporaryDirectory() as d:
    root=Path(d)
    tone=root/"signal.aac"
    call([*ff,"-f","lavfi","-i","sine=frequency=650:sample_rate=48000:duration=6","-c:a","aac",tone])
    for kind,starts in [("ts",[0,8,64,128,256,384,448,464,472,480,488,496,504,512,520,528,536,544,552,624,752,888,1000,1016]),
                        ("srt",[504,512,520])]:
        for start in starts:
            obs=measure(root,start,kind)
            print(obs,flush=True)
            rows.append(obs)
            (out/"clocks.json").write_text(json.dumps(rows,indent=2)+"\n")
    test["check_half_block_cut"](root)
    assert len(rows)==27
    assert sum(m["old_expected"]!=m["received"] for m in rows)>=2
