"""Run a disposable radio relay, using only a generated tone."""
import asyncio,os,sys
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
from radio_output_browser import OutputExercise,calibration

out=Path(sys.argv[1])
async def main():
    station=MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        current=station.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240.0,
            title="비가 그친 뒤의 산책",now=station.now-70)
        assert station.store.start_segment(current["id"],station.now-70)
        initial=station.data_dir/"station-tone.mp3"
        calibration(initial,1500)
        output=OutputExercise(station,out,initial,"hd",links=False,stereo=False)
        try:
            url=await output.start()
            output.cut("announcer")
            task=await asyncio.create_subprocess_exec("node",str(Path(__file__).with_suffix(".cjs")),url,str(out))
            try:
                async with asyncio.timeout(640):
                    assert await task.wait()==0
            finally:
                if task.returncode is None:task.kill();await task.wait()
        finally:
            await output.close()
    finally:
        await station.asyncTearDown()
asyncio.run(main())
