"""Test the real MP3 --> studio HLS --> two MP4 paths with left/right faults.
No external player or input device. Independently sum the decoded samples in NumPy.
"""
import asyncio,contextlib,hashlib,json,math,os,shutil,subprocess,sys,time
from pathlib import Path
import numpy as np
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise
from models import SegmentKind
out=Path(sys.argv[1])
FF=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1"]
script=Path("scripts/radio-aircheck.py")
old=Path("previous/scripts/radio-aircheck.py")
candidate=Path("scripts/lib/radio_channel_levels.py").exists()
def save(file,data):
    file.write_text(json.dumps(data,indent=2,allow_nan=False,ensure_ascii=False)+"\n")
def read(file):
    return json.loads(file.read_text())
def checksum(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()
def generate(file,kind):
    t=np.arange(32*48000)/48000
    a=.12*np.sin(2*np.pi*1000*t)
    b=.12*np.sin(2*np.pi*500*t)
    left=a.copy()
    right=a.copy()
    if kind=="mixed":
        left[(4<=t)&(t<6)]=0
        right[(8<=t)&(t<10)]=0
        right[(12<=t)&(t<16)]*=-1
        other=(18<=t)&(t<20)
        right[other]=b[other]
    if kind=="silent":
        left[:]=0;right[:]=0
    raw=np.stack([left,right],axis=1).astype("<f4").tobytes()
    subprocess.run([*FF,"-f","f32le","-ar","48000","-ac","2","-i","pipe:0","-c:a","libmp3lame","-b:a","192k",file],check=True,input=raw)
def independent(file,n):
    raw=subprocess.check_output([*FF,"-i",file,"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","pipe:1"])
    pcm=np.frombuffer(raw,dtype="<i2").reshape(-1,n).astype(np.int64)
    def silence(x):
        edges=np.diff(np.r_[False,np.abs(x)/32768.<1e-3,False].astype(int))
        hits=[(int(b-a),int(a),int(b)) for a,b in zip(np.where(edges==1)[0],np.where(edges==-1)[0])]
        return max(hits,key=lambda t:t[0],default=(0,0,0))
    readings=[silence(pcm[:,k]) for k in range(n)]
    cells=[]
    if n==2:
        starts=list(range(0,len(pcm)-23999,24000))
        if starts and starts[-1]+24000!=len(pcm):starts.append(len(pcm)-24000)
        for start in starts:
            w=pcm[start:start+24000].astype(float)/32768.
            mono=np.mean(w,axis=1)
            a=float(np.mean(w*w))
            b=float(np.mean(mono*mono))
            loss=None if a<1e-6 or b==0 else float(10*np.log10(a/b))
            cells.append(dict(start=start,rms=a**.5,down=b**.5,loss=loss,cancelled=bool(a>=1e-6 and b==0)))
    return dict(sha=hashlib.sha256(raw).hexdigest(),frames=len(pcm),quiet=readings,windows=cells)
async def command(exe,args,where):
    began=time.monotonic()
    p=await asyncio.create_subprocess_exec(sys.executable,"-B",str(exe),*map(str,args),stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
    try:
        a,b=await asyncio.wait_for(p.communicate(),110)
    finally:
        if p.returncode is None:p.kill();await p.wait()
    cmd=dict(script=str(exe),args=[Path(str(t)).name if str(t).startswith("/") else str(t) for t in args],
        exit=p.returncode,seconds=round(time.monotonic()-began,4),message=b.decode()[-550:])
    save(where.parent/(where.name+"-command.json"),cmd)
    print("run",where.name,p.returncode,cmd["seconds"],cmd["message"][-160:],flush=True)
    if not a:
        assert p.returncode==2 and b"Traceback" not in b
        return cmd,None
    data=json.loads(a)
    assert data==read(where/"measurement.json") and data["publisher_check"]=="confirmed" and data["audio_match"] and data["capture_verified"]
    return cmd,data
async def station(kind,seconds,stereo):
    folder=out/kind
    folder.mkdir()
    signal=folder/"source.mp3"
    generate(signal,kind)
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    app=OutputExercise(t,folder,signal,"studio",links=False,stereo=stereo)
    still=subprocess.check_output([*FF,"-f","lavfi","-i","testsrc2=size=480x270","-frames:v","1","-threads","1","-c:v","mjpeg","-q:v","4","-f","image2pipe","pipe:1"])
    try:
        slot=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="setup",now=t.now)
        assert t.store.start_segment(slot["id"],t.now)
        await app.start()
        app.cut("announcer")
        trace=None
        if os.getenv("LIVE_STEREO")=="true":
            from live_channels import Trace
            trace=Trace(folder)
            trace.start()
        async with t.client.ws_connect("/studio/publish?ch=main&output=hls",origin=t.origin) as ws:
            async def publish():
                while not ws.closed:
                    event=await ws.receive_json()
                    if trace:trace.observe("ws",event.get("output"))
                    await ws.send_bytes(still)
            sender=asyncio.create_task(publish())
            async def status():
                async with t.client.get("/studio/status?ch=main") as reply:
                    return (await reply.json())["transmission"]["output"]
            observer=asyncio.create_task(trace.sample(status)) if trace else None
            try:
                async with asyncio.timeout(14):
                    while (await status())["state"]!="live":
                        if sender.done():sender.result()
                        await asyncio.sleep(.075)
                opts=["--port",t.port,"--channel","main","--seconds",seconds,"--out"]
                path=folder/"original"
                pair=[command(old,[*opts,path,"--max-silence-seconds",".5"],path)]
                latest=folder/"live"
                limits=["--max-channel-silence-seconds","1","--max-mono-loss-db","6"]
                if candidate:pair.append(command(script,[*opts,latest,*limits],latest))
                checks=await asyncio.gather(*pair)
                info=await status()
                assert info["state"]=="live" and info["channels"]==(2 if stereo else 1)
                save(folder/"output.json",info)
            finally:
                if observer:
                    observer.cancel()
                    with contextlib.suppress(asyncio.CancelledError):await observer
                sender.cancel()
                with contextlib.suppress(asyncio.CancelledError):await sender
    finally:
        await app.close()
        await t.asyncTearDown()
    if trace: trace.finish()
    cmd,original=checks[0]
    assert cmd["exit"]==int(kind=="silent") and original["first_segment"]==0
    def analysis(path,record):
        values={}
        for stream,filename in (("tv","tv.mp4"),("radio","radio.m4a")):
            expected=independent(path/filename,2 if stereo else 1)
            assert expected["sha"]==record[stream]["pcm_s16le_sha256"]
            values[stream]=expected
        assert values["tv"]==values["radio"]
        save(path/"reference.json",values)
        return values["radio"]
    ref=analysis(path,original)
    losses=[v["loss"] for v in ref["windows"] if v["loss"] is not None]
    row=dict(case=kind,seconds=seconds,old=cmd["exit"],quiet=ref["quiet"],loss=max(losses) if losses else None,
           cancelled=sum(t["cancelled"] for t in ref["windows"]),samples=ref["frames"],sha=ref["sha"],
           silence=original["tv"]["intervals_s"]["silence"],integrated=original["tv"]["integrated_lufs"])
    print("independent",row,flush=True)
    if candidate:
        for file,check in [("live",checks[1]),("repeated",None)]:
            dest=folder/file
            if not check:
                dest.mkdir()
                for k in ("tv.mp4","radio.m4a","capture.json"):shutil.copyfile(path/k,dest/k)
                check=await command(script,["--analyze",dest,*limits],dest)
            status,decoded=check
            sample=analysis(dest,decoded)
            if file=="repeated":
                assert sample==ref
                assert all(decoded[k]["sha256"]==original[k]["sha256"] for k in ("tv","radio"))
            policy=decoded["programme_check"]
            row[file]=dict(exit=status["exit"],measurements=policy["measurements"],passed=policy["within_limits"])
            save(folder/"received.json",row)
    return row
async def main():
    tests=[]
    for case,seconds,stereo in [("mixed",24,True),("clean",6,True),("mono",6,False),("silent",6,True)]:
        result=await station(case,seconds,stereo)
        tests.append(result)
        save(out/"stereo.json",tests)
    assert len(tests)==4
asyncio.run(main())
