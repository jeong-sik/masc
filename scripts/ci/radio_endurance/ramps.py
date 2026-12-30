"""Probe native seek behaviour on approved synthetic stereo MP3, without any outside network."""
import asyncio,hashlib,json,os,sys,time
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise,calibration
from models import SegmentKind
out=Path(sys.argv[1])
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    voice=out/"announcer.mp3"
    calibration(voice,1500)
    app=OutputExercise(t,out,voice,"full-hd",links=False,stereo=True)
    worker=None
    try:
        row=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="준비",now=t.now)
        assert t.store.start_segment(row["id"],t.now)
        url=await app.start()
        worker=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,url,
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
        async def send(cmd):
            worker.stdin.write((json.dumps(cmd)+"\n").encode())
            await worker.stdin.drain()
            reply=await asyncio.wait_for(worker.stdout.readline(),60)
            assert reply.strip()==b"done",reply
        for engine in ["firefox","chromium","webkit"]:
            for gap in [0,.2,.45,.75,1,1.4,1.8,2.4,3,3.8,4.6,5.8]:
                if t.store.current_segment("main") is None:raise RuntimeError("fixture ended")
                app.cut("approved")
                t.now+=gap
                await send([engine,gap])
        worker.stdin.close()
        assert await asyncio.wait_for(worker.wait(),15)==0
    finally:
        if worker and worker.returncode is None:
            worker.terminate()
            await worker.wait()
        await app.close()
        await t.asyncTearDown()
asyncio.run(main())
