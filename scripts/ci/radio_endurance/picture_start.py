"""Use a real public relay of the station with a fresh cue and a fresh storage partition per visit."""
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
        async with asyncio.timeout(1390):
            while cmd:=await worker.stdout.readline():
                assert cmd.strip()==b"start",cmd[:100]
                app.cut("approved")
                worker.stdin.write(b"ok\n")
                await worker.stdin.drain()
            assert await worker.wait()==0
        data=json.loads((out/"screens.json").read_text())
        assert set(data["browsers"])=={"chromium","webkit","firefox"}
        summaries={}
        from statistics import median
        for engine in data["browsers"]:
            for mode in ([] if data["instrumented"] else ["auto","manual"]):
                for delay in (0,750):
                    notes={}
                    for side in ("before","after"):
                        rows=[x for x in data["checks"] if x["engine"]==engine and x["delay"]==delay
                              and x["mode"]==mode and x["side"]==side]
                        assert len(rows)==3
                        notes[side]=[round(x["screen"]["ms"],2) for x in rows]
                    vs=[round(a-b,2) for a,b in zip(notes["before"],notes["after"])]
                    summaries[f"{engine}-{mode}-{delay}"]=dict(notes,delta=vs,median_saved_ms=median(vs))
            if data["controller"]:
                for delay in (0,750):
                    for metric in ("title","received","after_click"):
                        note={}
                        for side in ("before","after"):
                            rows=[x for x in data["checks"] if x["engine"]==engine and x["delay"]==delay and x["mode"]=="listen" and x["side"]==side]
                            assert len(rows)==(12 if data["instrumented"] else 3)
                            note[side]=[round(x["liveAt"] if metric=="title" else x["sound"]["ms"]-(x["click"] if metric=="after_click" else 0),2) for x in rows]
                        summaries[f"{engine}-{metric}-{delay}"]=note
        print(json.dumps(summaries,indent=2),flush=True)
        (out/"overall.json").write_text(json.dumps(summaries,indent=2)+"\n")
    finally:
        if worker and worker.returncode is None:
            worker.terminate()
            await worker.wait()
        await app.close()
        await t.asyncTearDown()
asyncio.run(main())
