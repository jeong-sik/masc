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
proof={"groups":[],"events":{}}
def save():
    (out/"reserve.json").write_text(json.dumps(proof,indent=2))
def prepare(hz,length):
    target=out/f"test_{hz}.mp3"
    subprocess.run(["ffmpeg","-nostdin","-v","error","-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration={length}","-c:a","libmp3lame","-b:a","96k",str(target)],check=True)
    return target.read_bytes()
def inspect(payload):
    raw=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-f","mp3","-i","pipe:0","-t","3","-ar","48000","-ac","1","-f","s16le","pipe:1"],input=payload)
    window=array("h",raw)[48000:96000]
    return sum(x<=0<y for x,y in pairwise(window))
def hexsum(payload):
    return hashlib.sha256(payload).hexdigest()
async def trial():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    relay=app=node=None
    try:
        port,station_port=unused_port(),unused_port()
        origin=f"http://127.0.0.1:{port}"
        first,second,alternate=prepare(600,90),prepare(1500,90),prepare(1000,60)
        home=t.data_dir
        (home/"station-breaks").mkdir(exist_ok=True,mode=0o700)
        mark=hexsum(alternate)
        (home/"station-breaks"/f"{mark}.mp3").write_bytes(alternate)
        clip=dict(title="임시 안내 신호",notice="잠시 후 방송을 이어갑니다.",sha256=mark,seconds=60,kind="bumper")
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
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=8)) as client:
            async def group(label,source,payload,hz):
                async def single():
                    then=time.monotonic()
                    async with client.get(origin+"/on-air?ch=main") as r:
                        assert r.status==200,(label,r.status)
                        assert r.headers["x-radio-receiver"]==source
                        data=await r.json()
                    assert data.get("playing"),data
                    item=data["playing"]
                    after=time.monotonic()
                    async with client.get(origin+item["audio_url"]) as r:
                        assert r.status==200,(label,r.status)
                        body=await r.read()
                    until=time.monotonic()
                    assert body==payload
                    return dict(snapshot_ms=round((after-then)*1e3,3),media_ms=round((until-after)*1e3,3),
                        url=item["audio_url"],elapsed=item["elapsed"],cue=item["id"],bytes=len(body),sha256=hexsum(body)),body
                batch=await asyncio.gather(*(single() for _ in range(8)))
                values=[x[0] for x in batch]
                assert len({v["cue"] for v in values})==1
                actual=await asyncio.to_thread(inspect,batch[0][1])
                assert abs(actual-hz)<=1,actual
                data=dict(phase=label,source=source,frequency=actual,receipts=values,seconds_spread=round(max(v["elapsed"] for v in values)-min(v["elapsed"] for v in values),3))
                for k in ("snapshot_ms","media_ms"):
                    times=[x[k] for x in values]
                    data[k]=dict(median=round(statistics.median(times),3),max=max(times))
                proof["groups"].append(data)
                print(label,source,actual,len(values),data["snapshot_ms"],data["media_ms"],flush=True)
                save()
                return values[0]["url"]
            node=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("reserve.cjs"),origin,out,
                stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
            async def step(expected):
                line=(await asyncio.wait_for(node.stdout.readline(),65)).decode().strip()
                assert line==expected,(line,expected)
            async def signal(name):
                stamp=time.time()*1000
                proof["events"][name]=stamp
                node.stdin.write(f"{name} {stamp}\n".encode())
                await node.stdin.drain()
            await step("on")
            await group("live","origin",first,600)
            proof["events"]["stopping"]=time.time()*1000
            await asyncio.wait_for(app.close(),6)
            app=None
            await signal("down")
            old=await group("outage","continuity",alternate,1000)
            await step("heard")
            assert await group("late","continuity",alternate,1000)==old
            app=await station(second,1500,"복귀 신호")
            await signal("up")
            await group("returned","origin",second,1500)
            async with client.get(origin+old) as r:
                proof["old_url_after_rejoin"]=r.status
                assert r.status==404
            save()
            assert await asyncio.wait_for(node.wait(),65)==0
            assert not t.store.count_pending_requests()
    finally:
        save()
        if node and node.returncode is None:
            node.terminate()
            try: await asyncio.wait_for(node.wait(),6)
            except TimeoutError:
                node.kill()
                await node.wait()
        if relay:await relay.close()
        if app:await app.close()
        await t.asyncTearDown()
asyncio.run(trial())
