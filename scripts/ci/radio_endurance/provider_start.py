"""Serve own studio speech. Intercept all external embeds before the network."""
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
        async with asyncio.timeout(710):
            while cmd:=await worker.stdout.readline():
                assert cmd.strip()==b"start",cmd[:100]
                app.cut("approved")
                worker.stdin.write(b"ok\n")
                await worker.stdin.drain()
            assert await worker.wait()==0
        data=json.loads((out/"providers.json").read_text())
        assert set(data["browsers"])=={"chromium","webkit","firefox"}
        assert len(data["checks"])==60 and not data["errors"]
    finally:
        if worker and worker.returncode is None:
            worker.terminate()
            await worker.wait()
        await app.close()
        await t.asyncTearDown()
asyncio.run(main())
