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
        app.cut("master")
        on=t.air.clock()
        t.air.clock=lambda:on+.2
        (out/"reference.mp3").write_bytes(app.master.read_bytes())
        key="/track/local:"+hashlib.sha256(b"studio test path").hexdigest()
        worker=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,url,key)
        assert await asyncio.wait_for(worker.wait(),420)==0
    finally:
        if worker and worker.returncode is None:
            worker.terminate()
            await worker.wait()
        await app.close()
        await t.asyncTearDown()
asyncio.run(main())
