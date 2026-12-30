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
        assert await asyncio.wait_for(worker.stdout.readline(),95)==b"listening\n"
        cases=[]
        def cut(name):
            when=round(time.time()*1000)
            app.cut(name)
            return when
        for i in range(24):
            delay=[0,.015,.045,.080,.127,.225,.48,.71,.845,1.065,1.53,4.25][i%12]
            cue=dict(id=i+1,moved=delay,spot=cut("refused"))
            await asyncio.sleep(2.35)
            cue['master']=cut("master")
            # Additional station elapsed time at the instant of the next on-air read.
            t.now+=delay
            await asyncio.sleep(3.12)
            cue['end']=round(time.time()*1000)
            cases.append(cue)
            (out/"cuts.json").write_text(json.dumps(cases,indent=2)+"\n")
            print(cue,flush=True)
        cut("announcer")
        await asyncio.sleep(2.4)
        worker.stdin.write(b"finish\n")
        await worker.stdin.drain()
        worker.stdin.close()
        assert await asyncio.wait_for(worker.wait(),35)==0
        report=json.loads((out/"receivers.json").read_text())
        assert report["source"]==os.environ["SOURCE"] and not report["errors"] and not report["blocked"]
        summaries={}
        for which,env in report["engines"].items():
            stream=json.loads((out/(which+".json")).read_text())
            results=[]
            for r in cases:
                spot,at,end=r["spot"],r["master"],r["end"]
                def detect(start,stop,i):
                    active=[y for y in stream["audio"] if start<y[0]<stop]
                    streak=0
                    for n,q in enumerate(active):
                        streak=streak+1 if q[2]>.001 and q[i]>.8 else 0
                        if streak==5:return active[n-4][0]-start
                trace=[z for z in stream["media"] if at<=z[0]<end and z[1]=="direct-audio"]
                errors=[e[4] for e in trace if e[2]=="error"]
                starts=[(s[0]-at,s[2]) for s in stream["starts"] if at+100<=s[0]<end]
                fetches=[e[2] for e in env["fetches"] if at<=e[0]<end]
                first=detect(at,end,6)
                results.append({**r,"spot_ms":detect(spot,at,7),"signal_ms":first,"errors":errors,
                    "native_seek":[x[3] for x in trace if x[2]=="seeking"],"http":fetches,"buffer":starts})
            summaries[which]=dict(count=len(cases),spot=sum(r["spot_ms"]!=None for r in results),
                signals=sum(r["signal_ms"]!=None for r in results),errors=sum(3 in r["errors"] for r in results),
                restored=sum(r["signal_ms"]!=None and 3 in r["errors"] and len(r["buffer"])>=1 for r in results),cases=results)
            print(which,{k:v for k,v in summaries[which].items() if k!="cases"},flush=True)
        assert len(summaries)==6
        (out/"seen.json").write_text(json.dumps(summaries,indent=2)+"\n")
    finally:
        if worker and worker.returncode is None:
            worker.terminate()
            await worker.wait()
        await app.close()
        await t.asyncTearDown()
asyncio.run(main())
