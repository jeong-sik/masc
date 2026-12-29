"""Measure the received audio after browser decode on both HLS playlists."""
import asyncio,hashlib,json,os,subprocess,sys,time
import aiohttp
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests, radio_web
from aiohttp import web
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
    grant.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)+"\n")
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
        message=await asyncio.wait_for(console.stdout.readline(),77)
        assert message.decode().strip()==expected,(message,expected)
    await expect(None,"sender")
    original=await status()
    links=original["output"]["playlists"]
    assert original["output"]["state"]=="live" and links
    await expect("start","heard")
    measures=[await status()]
    for i in range(1,5):
        cut(i)
        await expect(str(tone[i%3]),"heard")
        measures.append(await status())
    save("sender.json",measures)
    assert all(row["output"]["state"]=="live" and row["output"]["playlists"]==links for row in measures)
    await expect("check","checked")
    healthy=await status()
    assert healthy["output"]["state"]=="live" and healthy["accepted"]>measures[-1]["accepted"]
    grant.unlink()
    when=ms()
    await expect("withdraw","released")
    last=await status()
    assert last["output"]["state"]=="revoked"
    assert last["accepted"]>healthy["accepted"] and last["viewers"]==0
    await expect("end","closed")
    console.stdin.close()
    assert await asyncio.wait_for(console.wait(),15)==0
    for item in links.values():
        async with client.get(station.origin+item) as res:assert res.status==404
    played=json.loads((out/"players.json").read_text())
    for row in played["history"]:
        doc=changes[row["index"]]
        assert all(r["hz"]==doc["hz"] for r in row["pages"])
        for r in row["pages"]:
            r["arrival_ms"]=round(r["at"]-doc["notified_utc_ms"],3)
            if row["index"]>0:assert r["arrival_ms"]>=0
        print("observed",doc["index"],doc["hz"],[t["arrival_ms"] for t in row["pages"]],flush=True)
    result=dict(source=os.environ["SOURCE"],published=changes,withdrawn=404,samples=played["history"],
        receivers=played["receivers"],version=played["version"],errors=played["errors"],
        withdrawal=dict(when=when,ack=played["withdrawn"],after=last["accepted"],before=healthy["accepted"]),checks=played["checks"])
    save("observed.json",result)
    assert not played["errors"] and len(played["history"])==5
async def main():
    station=MultiChannelWebReceiverTests()
    children=[]
    # Serve the measurement code on the test server. The browser's worklet
    # loader may not pass through Playwright request interception.
    original=radio_web.build_app
    async def analyser(request):
        return web.Response(body=Path(__file__).with_name("tones.js").read_bytes(),content_type="application/javascript")
    def fixture(*args,**kwargs):
        app=original(*args,**kwargs)
        app.router.add_get("/studio/meter-test.js",analyser)
        return app
    radio_web.build_app=fixture
    try:await station.asyncSetUp()
    finally:radio_web.build_app=original
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=12)) as client:
            async with asyncio.timeout(310):await radio(client,station,children)
    finally:
        for p in children:
            if p.returncode is None:
                p.terminate()
                try:await asyncio.wait_for(p.wait(),4)
                except TimeoutError:p.kill();await p.wait()
        await station.asyncTearDown()
asyncio.run(main())
