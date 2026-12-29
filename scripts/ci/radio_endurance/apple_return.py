"""Measure the received audio after browser decode on both HLS playlists."""
import asyncio,hashlib,json,os,subprocess,sys,time
import aiohttp
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus

out=Path(sys.argv[1])
tone=[500,1000,1500]
changes=[]
def ms():return round(time.time_ns()/1000000,3)
def save(name,item):
    (out/name).write_text(json.dumps(item,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def render(audio):
    approved=[]
    for hz in tone:
        path=audio/f"tour_{hz:04d}.mp3"
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-f","lavfi","-i",
            f"sine=frequency={hz}:sample_rate=48000:duration=135","-af","volume=-2dB","-c:a","libmp3lame",
            "-b:a","128k",str(path)],check=True)
        approved.append(hashlib.sha256(path.read_bytes()).hexdigest())
    return approved

async def radio(client,station,children):
    pins=await asyncio.to_thread(render,station.store.audio_dir)
    grant=station.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)+"\n")
    grant.chmod(0o600)
    epoch=time.monotonic()
    clock=lambda:station.now+time.monotonic()-epoch
    station.air.clock=clock
    def cut(m):
        begin=ms()
        hz=tone[m%len(tone)]
        at=clock()
        before=station.store.current_segment("main")
        if before:station.store.finish_segment(before["id"],status=SegmentStatus.FINISHED,now=at)
        item=station.store.enqueue_segment(channel="main",speaker="host-a",speaker_name="기술팀",
            kind=SegmentKind.SPOT if m%2 else SegmentKind.VOICE,
            duration=132,title=f"연속 송출 시험 {m+1:02d} · {hz} Hz",text="송출 점검 신호입니다.",
            audio_file=f"tour_{hz:04d}.mp3",now=at)
        assert station.store.start_segment(item["id"],at)
        station.air.notify_change("main","playback")
        changes.append(dict(index=m,started_utc_ms=begin,notified_utc_ms=ms(),hz=hz,at=round(at-station.now,4),kind="spot" if m%2 else "voice"))
        save("cuts.json",changes)
    async def status():
        async with client.get(station.origin+"/studio/status?ch=main") as res:
            assert res.status==200
            return (await res.json())["transmission"]
    cut(0)
    console=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),station.origin,out,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    children.append(console)
    async def expect(command,expected):
        if command:
            console.stdin.write((command+"\n").encode())
            await console.stdin.drain()
        message=await asyncio.wait_for(console.stdout.readline(),112)
        assert message.decode().strip()==expected,(message,expected)
    await expect(None,"sender")
    original=await status()
    links=original["output"]["playlists"]
    assert original["output"]["state"]=="live" and links
    async def sample(kind):
        mp4=out/(kind+".mp4")
        args=["ffmpeg","-nostdin","-hide_banner","-loglevel","error","-xerror","-threads","1","-protocol_whitelist","http,tcp",
            "-f","hls","-live_start_index","-1","-i",station.origin+links[kind],"-t","10","-map","0","-c","copy","-n",mp4]
        proc=await asyncio.create_subprocess_exec(*args)
        children.append(proc)
        assert await asyncio.wait_for(proc.wait(),42)==0
        raw=await asyncio.to_thread(subprocess.check_output,["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1",
            "-i",mp4,"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","pipe:1"])
        from array import array
        signal=array("h",raw)
        rates=[]
        for i in range(1,9):
            v=signal[i*48000:(i+1)*48000]
            rates.append(sum(a<=0<b for a,b in zip(v,v[1:])))
        count=await asyncio.to_thread(subprocess.check_output,["ffprobe","-v","error","-count_frames","-show_streams",
            "-show_entries","stream=codec_name,width,height,nb_read_frames","-of","json",mp4])
        return dict(name=kind,rates=rates,samples=len(signal),peak=max(map(abs,signal)),streams=json.loads(count)["streams"],
            sha256=hashlib.sha256(mp4.read_bytes()).hexdigest())
    files=await asyncio.gather(sample("tv"),sample("radio"))
    save("clips.json",files)
    assert all(all(abs(rate-500)<3 for rate in row["rates"]) for row in files)
    await expect("join","listening")
    during=await status()
    assert during["output"]["playlists"]==links
    grant.unlink()
    revoked=ms()
    await expect("revoke","stopped")
    withdrawn=await status()
    save("server.json",dict(source=os.environ["SOURCE"],original=original,during=during,withdrawn=withdrawn,at=revoked))
    assert withdrawn["output"]["state"]=="revoked"
    assert withdrawn["accepted"]>during["accepted"]
    await expect("end","closed")
    console.stdin.close()
    assert await asyncio.wait_for(console.wait(),12)==0
    for item in links.values():
        async with client.get(station.origin+item) as res:assert res.status==404
    q=json.loads((out/"browser.json").read_text())
    assert not q["errors"],q["errors"]
    print("webkit return",q["version"],q["choices"],q["requests"],flush=True)
async def main():
    station=MultiChannelWebReceiverTests()
    children=[]
    await station.asyncSetUp()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=12)) as client:
            async with asyncio.timeout(265):await radio(client,station,children)
    finally:
        for p in children:
            if p.returncode is None:
                p.terminate()
                try:await asyncio.wait_for(p.wait(),4)
                except TimeoutError:p.kill();await p.wait()
        await station.asyncTearDown()
asyncio.run(main())
