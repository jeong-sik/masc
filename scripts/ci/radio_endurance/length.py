"""Keep the relay alive while closing only the disposable origin's HTTP listener."""
import asyncio,hashlib,json,statistics,subprocess,sys,time
from pathlib import Path
from array import array
from itertools import pairwise
import aiohttp
from aiohttp.test_utils import TestServer,unused_port
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from receiver_breaks import Reserve
from public_receiver import BREAKS_CHECKED,SCHEDULE_CHECKED,build_receiver
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus
from web import build_app
out=Path(sys.argv[1])
def prepare(hz,length):
    target=out/f"test_{hz}_{length}.mp3"
    if target.exists():return target.read_bytes()
    subprocess.run(["ffmpeg","-nostdin","-v","error","-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration={length}","-c:a","libmp3lame","-b:a","96k",str(target)],check=True)
    return target.read_bytes()
def inspect(payload):
    raw=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-f","mp3","-i","pipe:0","-t","3","-ar","48000","-ac","1","-f","s16le","pipe:1"],input=payload)
    window=array("h",raw)[48000:96000]
    return sum(x<=0<y for x,y in pairwise(window))
def hexsum(payload):
    return hashlib.sha256(payload).hexdigest()
async def trial(node,index,length):
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    relay=app=None
    try:
        port,station_port=unused_port(),unused_port()
        origin=f"http://127.0.0.1:{port}"
        first,second,alternate=prepare(600,90),prepare(1500,90),prepare(1000,length)
        home=t.data_dir
        (home/"station-breaks").mkdir(exist_ok=True,mode=0o700)
        mark=hexsum(alternate)
        (home/"station-breaks"/f"{mark}.mp3").write_bytes(alternate)
        clip=dict(title="임시 안내 신호",notice="잠시 후 방송을 이어갑니다.",sha256=mark,seconds=length,kind="bumper")
        # The loader requires both inventory classes. Keep a separate
        # calibration file on cinema, never eligible for the main relay.
        other=dict(title="별도 채널 신호",notice="시네마 채널 신호입니다.",sha256=hexsum(second),
                   seconds=90,kind="original",channels=["cinema"],music_after=5)
        (home/"station-breaks"/(hexsum(second)+".mp3")).write_bytes(second)
        (home/"station-breaks.json").write_text(json.dumps(dict(version=2,clips=[clip,other])))
        await asyncio.to_thread(Reserve.load,home)
        mark_at=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-mark_at
        async def station(payload,hz,title):
            at=t.air.clock()
            existing=t.store.current_segment("main")
            if existing:t.store.finish_segment(existing["id"],status=SegmentStatus.SKIPPED,now=at)
            name=f"test_{hz}.mp3"
            (t.store.audio_dir/name).write_bytes(payload)
            entry=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="기술팀",
                title=title,text="원본 방송국 재연결 점검입니다.",duration=90,audio_file=name,now=at)
            assert t.store.start_segment(entry["id"],at)
            service=TestServer(build_app(t.store,t.config,t.search,t.air,allowed_origin=origin,local_only=False),port=station_port)
            await service.start_server()
            return service
        app=await station(first,600,"원본 첫 신호")
        relay=TestServer(build_receiver(origin=origin,port=station_port,data=home,clock=t.air.clock,serve_site=True),port=port)
        await relay.start_server()
        for k in (SCHEDULE_CHECKED,BREAKS_CHECKED):await asyncio.wait_for(relay.app[k].wait(),10)
        async def expect(mark):
            tag=(await asyncio.wait_for(node.stdout.readline(),40)).decode().strip()
            assert tag==mark,(index,mark,tag)
        async def send(mark):
            node.stdin.write((mark+"\n").encode())
            await node.stdin.drain()
        await send(f"{index} {length} {origin}")
        await expect("on")
        await asyncio.wait_for(app.close(),6)
        app=None
        await send(f"down {time.time()*1000}")
        await expect("heard")
        app=await station(second,1500,"복귀 신호")
        await send(f"up {time.time()*1000}")
        await expect("done")
        assert not t.store.count_pending_requests()
    finally:
        if relay:await relay.close()
        if app:await app.close()
        await t.asyncTearDown()
async def main():
    order=[60,9,9,60,9,60,60,9]
    node=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("length.cjs"),out,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    try:
        for n,length in enumerate(order):
            await trial(node,n,length)
        node.stdin.close()
        assert not await asyncio.wait_for(node.wait(),20)
    finally:
        if node.returncode is None:node.kill();await node.wait()
    rows=json.loads((out/"length.json").read_text())
    groups={}
    for length in [9,60]:
        values=[s for s in rows if s["length"]==length]
        assert len(values)==4
        for row in values:
            assert len(row["gaps"])==2 and not row["errors"]
            assert abs(row["gaps"][0]["to"]-length)<.1 and abs(row["gaps"][1]["to"]-90)<.1
            assert row["gaps"][0]["bytes"]==len(prepare(1000,length))
            assert row["gaps"][1]["bytes"]==len(prepare(1500,90))
        for i,which in enumerate(("out","back")):
            observations=[r["gaps"][i] for r in values]
            groups[str(length)+"-"+which]={}
            for k in ["bytes","scheduledMs","requestMs","bodyMs","decodingMs"]:
                array_=[q[k] for q in observations]
                groups[str(length)+"-"+which][k]=[round(v,3) for v in (min(array_),statistics.median(array_),max(array_))]
    print(groups,flush=True)
    (out/"summary.json").write_text(json.dumps(groups,indent=2))
asyncio.run(main())
