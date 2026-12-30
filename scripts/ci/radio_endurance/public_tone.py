"""Observe public Web Audio across short live cuts in a disposable receiver."""
import asyncio,hashlib,json,os,subprocess,sys,time
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise,calibration
from models import SegmentKind
out=Path(sys.argv[1])
async def main():
    voice=out/"announcer.mp3"
    calibration(voice,1500)
    browser=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    async def command(cmd,want=None,**q):
        print("begin",cmd,q.get("i"),flush=True)
        browser.stdin.write((json.dumps(dict(cmd=cmd,**q))+"\n").encode())
        await browser.stdin.drain()
        if want:assert (await asyncio.wait_for(browser.stdout.readline(),80)).strip().decode()==want
    records=[]
    try:
        for i in range(1,7):
            t=MultiChannelWebReceiverTests()
            await t.asyncSetUp()
            app=OutputExercise(t,out,voice,"full-hd",links=False,stereo=True)
            try:
                row=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="첫 순서",now=t.now)
                assert t.store.start_segment(row["id"],t.now)
                server=await app.start()
                await command("start","ready",i=i,public=server,origin=t.origin)
                points={}
                for wait,action in [(3,"refused"),(4,"master"),(3,"replace"),(2,"announcer")]:
                    if action=="refused":wait+=[0,.5,1,1.5,2,2.5][i-1]
                    await asyncio.sleep(wait)
                    points[action]=round(time.time()*1000)
                    if action=="replace":app.master.write_bytes((app.home/"test_refused.mp3").read_bytes())
                    else:app.cut(action)
                await asyncio.sleep(3)
                await command("stop","finished")
                info=json.loads((out/f"trial-{i}.json").read_text())
                y=info["player"]["audio"]
                def samples(start,end,k):
                    seq=[r for r in y if start<=r[0]<end]
                    found=[q for q in seq if q[2]>.001 and q[k]>.8]
                    return dict(total=len(seq),detected=len(found),first_ms=found[0][0]-start if found else None,
                          last_ms=found[-1][0]-start if found else None,gesture=sum(not q[-1] for q in seq))
                assert not info["errors"],info["errors"]
                obs=dict(trial=i,cuts=points,private=info["desk"]["sound"],
                    refused=samples(points["refused"],points["master"],7),
                    master=samples(points["master"],points["replace"],6),timeline=info["player"]["schedule"],media=info["player"]["media"])
                records.append(obs)
                (out/"receipts.json").write_text(json.dumps(dict(source=os.environ["SOURCE"],runs=records),indent=2)+"\n")
                print("observed",i,obs["master"],obs["refused"],flush=True)
            except BaseException:
                browser.stdin.close()
                try:await asyncio.wait_for(browser.wait(),6)
                except TimeoutError:browser.kill();await browser.wait()
                raise
            finally:
                print("closing",i,flush=True)
                await app.close()
                await t.asyncTearDown()
        await command("end")
        browser.stdin.close()
        assert await asyncio.wait_for(browser.wait(),15)==0
    finally:
        if browser.returncode is None:
            browser.stdin.close()
            try:await asyncio.wait_for(browser.wait(),10)
            except TimeoutError:browser.kill();await browser.wait()
asyncio.run(main())
