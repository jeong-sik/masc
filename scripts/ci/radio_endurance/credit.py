"""Hold a metadata-only provider cue on the public relay. No provider request is sent."""
from pathlib import Path
import asyncio,sys,time,json
import aiohttp
from aiohttp.test_utils import TestServer, unused_port
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from models import SegmentKind,TrackSource
from test_radio_web import MultiChannelWebReceiverTests
from public_receiver import build_receiver,SCHEDULE_CHECKED
from web import build_app
out=Path(sys.argv[1])
async def show():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    app=relay=None
    try:
        port=unused_port()
        origin=f"http://127.0.0.1:{port}"
        base=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-base
        tid="creditcheck"
        t.store.upsert_track(track_id=tid,source=TrackSource.YOUTUBE,title="표시 확인용 시험 항목",artist="기술팀",seconds=90)
        turn=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=90,track_id=tid,now=t.air.clock())
        assert t.store.start_segment(turn["id"],t.air.clock())
        app=TestServer(build_app(t.store,t.config,t.search,t.air,allowed_origin=origin,local_only=False))
        await app.start_server()
        relay=TestServer(build_receiver(origin=origin,port=app.port,data=t.data_dir,clock=t.air.clock,serve_site=True),port=port)
        await relay.start_server()
        await asyncio.wait_for(relay.app[SCHEDULE_CHECKED].wait(),5)
        async with aiohttp.ClientSession() as cl:
            async def check():
                async with cl.get(origin+"/on-air?ch=main") as r:
                    response=await r.json()
                    print(r.status,r.headers["x-radio-receiver"],response["playing"]["id"])
                    assert response["playing"]["id"]==turn["id"]
            await check()
            await app.close()
            app=None
            await check()
        node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),origin,out)
        assert await asyncio.wait_for(node.wait(),55)==0
    finally:
        if relay:await relay.close()
        if app:await app.close()
        await t.asyncTearDown()
asyncio.run(show())
