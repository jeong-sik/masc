"""Keep the relay alive while closing only the disposable origin's HTTP listener."""
import math,os,asyncio,hashlib,json,statistics,subprocess,sys,time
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
proof={"source":os.environ["SOURCE"],"groups":[],"events":{}}
def save():
    (out/"listeners.json").write_text(json.dumps(proof,indent=2))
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
    relay=app=None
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
        source_script=Path("addons/radio/site/air_screen.mjs").read_bytes()
        async def receive(phase,expected,asset,expected_hz,concurrent,client):
            expected_hash=hexsum(asset)
            start=time.monotonic()
            async def visitor(slot):
                cohort=time.monotonic()
                v=dict(slot=slot,video_ok=False,programme_ok=False,media_ok=False)
                try:
                    async with client.get(origin+"/air_screen.mjs") as response:
                        v["video_http"]=response.status
                        v["video_ok"]=response.status==200 and await response.read()==source_script
                    moment=time.monotonic()
                    async with client.get(origin+"/on-air?ch=main") as response:
                        v["programme_http"]=response.status
                        v["route"]=response.headers.get("x-radio-receiver")
                        if response.status!=200:return v
                        reading=await response.json()
                    item=reading.get("playing") or {}
                    v["programme_ok"]=v["route"]==expected and reading["state"]=="live" and item.get("audio_url","").startswith("/voice/")
                    if not v["programme_ok"]:return v
                    v.update(id=item["id"],snapshot_clock=reading["now"],elapsed=item["elapsed"])
                    stamp=time.monotonic()
                    async with client.get(origin+item["audio_url"]) as response:
                        v["media_http"]=response.status
                        v["media_route"]=response.headers.get("x-radio-receiver")
                        buf=await response.read()
                    read=time.monotonic()
                    v.update(bytes=len(buf),sha256=hexsum(buf))
                    v["media_ok"]=response.status==200 and v["media_route"]==expected and v["sha256"]==expected_hash
                    v["script_ms"]=round(1e3*(moment-cohort),3)
                    v["schedule_ms"]=round(1e3*(stamp-moment),3)
                    v["receive_ms"]=round(1e3*(read-stamp),3)
                    v["each_ms"]=round(1e3*(read-cohort),3)
                    v["since_start_ms"]=round(1e3*(read-start),3)
                    if expected=="continuity" and v["media_ok"]:proof["standby_url"]=item["audio_url"]
                except (asyncio.TimeoutError,aiohttp.ClientError,ValueError) as exc:
                    v["error"]=type(exc).__name__
                return v
            events=await asyncio.gather(*(visitor(i) for i in range(concurrent)))
            elapsed=round((time.monotonic()-start)*1e3,3)
            good=[row for row in events if row["programme_ok"] and row["video_ok"] and row["media_ok"]]
            summary=dict(phase=phase,concurrent=concurrent,hz=expected_hz,received=len(good),
                distinct_items=len({row["id"] for row in good}),bytes=sum(v.get("bytes",0) for v in events),
                wall_ms=elapsed,asset_sha256=expected_hash,script_bytes=len(source_script))
            for key in ("schedule_ms","receive_ms","each_ms","since_start_ms"):
                times=sorted(v[key] for v in good)
                if times:summary[key]=dict(median=round(statistics.median(times),3),p95=times[math.ceil(.95*len(times))-1],maximum=max(times))
            print(phase,concurrent,"received",len(good),"latency",summary.get("each_ms"),"total_ms",elapsed,flush=True)
            summary["observations"]=events
            proof["groups"].append(summary)
            save()
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=8),connector=aiohttp.TCPConnector(limit=64,force_close=True)) as client:
            async def wave(phase,expected,asset,hz):
                actual=await asyncio.to_thread(inspect,asset)
                assert abs(actual-hz)<=1
                for count in (1,8,32,64,64,32,8,1):
                    await receive(phase,expected,asset,actual,count,client)
            await wave("live","origin",first,600)
            proof["events"]["stopping"]=time.time()
            await app.close()
            app=None
            await wave("down","continuity",alternate,1000)
            app=await station(second,1500,"복귀 신호")
            proof["events"]["restored"]=time.time()
            await wave("returned","origin",second,1500)
            async with client.get(origin+proof["standby_url"]) as res:
                proof["retired"]=res.status
            assert proof["retired"]==404
            for group in proof["groups"]:
                assert group["received"]==group["concurrent"] and group["distinct_items"]==1,group["phase"]
    finally:
        save()
        if relay:await relay.close()
        if app:await app.close()
        await t.asyncTearDown()
asyncio.run(trial())
