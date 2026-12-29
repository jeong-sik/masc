"""Start the real recorder on the first and rolled windows and compare AAC packets and PCM."""
import asyncio,hashlib,json,os,re,subprocess,sys,time
from pathlib import Path
import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind

out=Path(sys.argv[1]);summary=[]
def save():
    (out/"rolling.json").write_text(json.dumps(summary,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def analyze(folder,channels):
    detail=[]
    for name in ("tv.mp4","radio.m4a"):
        source=folder/name
        packet=json.loads(subprocess.check_output(["ffprobe","-loglevel","error","-select_streams","a:0",
            "-show_packets","-show_data_hash","sha256","-show_entries","packet=pts,duration,data_hash","-of","json",str(source)]))["packets"]
        pcm=subprocess.check_output(["ffmpeg","-loglevel","error","-nostdin","-xerror","-threads","1","-filter_threads","1",
            "-i",str(source),"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","-"])
        (folder/(name+".packets.json")).write_text(json.dumps(packet))
        detail.append(dict(src=name,sha=hashlib.sha256(pcm).hexdigest(),size=len(pcm),
            data=[p["data_hash"] for p in packet],pts=packet[0]["pts"],pcm=pcm))
    unit=1024*channels*2
    rows=[]
    for offset in range(-3,4):
        tv_at=max(0,-offset);radio_at=max(0,offset)
        tv,radio=detail
        common=min(len(tv["data"])-tv_at,len(radio["data"])-radio_at)
        hashes=[tv["data"][tv_at+n]==radio["data"][radio_at+n] for n in range(common)]
        mismatch=[n for n in range(common) if tv["pcm"][(tv_at+n)*unit:(tv_at+n+1)*unit]!=radio["pcm"][(radio_at+n)*unit:(radio_at+n+1)*unit]]
        rows.append(dict(offset=offset,count=common,packets=sum(hashes),pcm_mismatch=len(mismatch),first=mismatch[:6]))
    for r in detail:
        r.pop("pcm");r["packets"]=len(r.pop("data"))
    (folder/"match.json").write_text(json.dumps(rows,indent=2))
    return dict(measured=detail,best=max(rows,key=lambda x:x["packets"]),direct=rows[3])
async def listen(station,client,profile,channels):
    dest=out/profile;dest.mkdir()
    w,h={"studio":(960,540),"hd":(1280,720),"full-hd":(1920,1080)}[profile]
    tone=station.store.audio_dir/"sweep001.mp3"
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","aevalsrc=0.125*sin(2*PI*t*(430+7*t)):d=88:s=48000",
        "-c:a","libmp3lame","-b:a","128k",str(tone)],check=True)
    image=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i",f"smptebars=size={w}x{h}",
        "-frames:v","1","-threads","1","-c:v","mjpeg","-f","mjpeg","-"])
    grant=station.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="'+profile+'"\naudio="'+("stereo" if channels==2 else "mono")+'"\napproved_sha256='+json.dumps([hashlib.sha256(tone.read_bytes()).hexdigest()])+"\n")
    grant.chmod(0o600)
    epoch=time.monotonic()
    station.air.clock=lambda:station.now+time.monotonic()-epoch
    now=station.air.clock()
    entry=station.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="송출실",duration=85,
        title="방송 중간 녹화",text="시간에 따라 주파수가 달라지는 신호입니다.",audio_file=tone.name,now=now)
    assert station.store.start_segment(entry["id"],now)
    station.air.notify_change("main","playback")
    live=asyncio.Event()
    async def publish():
        async with client.ws_connect(station.origin+"/studio/publish?ch=main&output=hls",origin=station.origin) as ws:
            async for msg in ws:
                data=msg.json()
                if data["output"]["state"]=="live":live.set()
                await ws.send_bytes(image)
    async def fetch(url):
        async with client.get(station.origin+url) as res:
            assert res.status==200
            return await res.read()
    async def capture(goal,duration,rev):
        while True:
            status=json.loads(await fetch("/studio/status?ch=main"))["transmission"]
            output=status["output"];links=output["playlists"]
            m={k:(await fetch(v)).decode() for k,v in links.items()}
            pos=[int(re.search(r"#EXT-X-MEDIA-SEQUENCE:(\d+)",m[k])[1]) for k in ("tv","radio")]
            if min(pos)>=goal and min(pos)==max(pos) and (goal!=0 or status["elapsed_ms"]>5200):break
            await asyncio.sleep(.16)
        target=dest/("after-%02d"%goal)
        if rev=="base":target=dest/("before-%02d"%goal)
        path=Path(os.environ["PRIOR"])/"scripts/radio-aircheck.py" if rev=="base" else Path("scripts/radio-aircheck.py")
        proc=await asyncio.create_subprocess_exec(sys.executable,"-B",path,"--port",str(station.port),"--channel","main",
            "--seconds",str(duration),"--out",target,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
        body,err=await asyncio.wait_for(proc.communicate(),50)
        if not target.exists():target.mkdir()
        (target/"recorder.log").write_bytes(err)
        meta=dict(profile=profile,channels=channels,elapsed=status["elapsed_ms"],frames=output["frames"],wanted=goal,
            seq=pos,rev=rev,requested=duration,exit=proc.returncode,error=err.decode()[:260])
        summary.append(meta)
        save()
        print("started",meta,flush=True)
        assert body and (target/"measurement.json").exists()
        report=json.loads(body)
        meta["match"]=report["audio_match"]
        meta["comparison"]=report.get("audio_comparison")
        observed=await asyncio.to_thread(analyze,target,channels)
        meta.update(observed)
        assert all(report[k]["pcm_s16le_sha256"]==row["sha"] for row,k in zip(observed["measured"],("tv","radio")))
        for k in m:(target/(k+".m3u8")).write_text(m[k])
        save()
        print("observed",profile,goal,rev,meta["match"],observed["best"],str(meta["comparison"])[:460],flush=True)
    task=asyncio.create_task(publish())
    try:
        await asyncio.wait_for(live.wait(),18)
        for goal in [0,1,2,3,5]:
            await capture(goal,4,"head")
    finally:
        task.cancel();await asyncio.gather(task,return_exceptions=True)
async def main():
    for profile,n in [("studio",1),("hd",2),("full-hd",2)]:
        t=MultiChannelWebReceiverTests()
        await t.asyncSetUp()
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=14)) as http:
                async with asyncio.timeout(95):await listen(t,http,profile,n)
        finally:await t.asyncTearDown()
    assert len(summary)==15 and all(e["exit"]==0 and e["match"] for e in summary)
asyncio.run(main())
