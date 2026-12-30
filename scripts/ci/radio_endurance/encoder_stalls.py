"""A real WebSocket publisher encodes colored programme IDs with approved and denied calibration files.
Only Simulcast's encoder coroutine is delayed. All clocks, disk checks and network paths stay live.
"""
import asyncio,contextlib,hashlib,json,os,subprocess,sys,time
from pathlib import Path
from array import array
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise,calibration
from models import SegmentKind
from studio_hls import Simulcast
out=Path(sys.argv[1])
ff=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1"]
def save(file,x):file.write_text(json.dumps(x,ensure_ascii=False,indent=2)+"\n")
def picture(color):
    return subprocess.check_output([*ff,"-f","lavfi","-i","color=size=480x270:color="+color,"-frames:v","1","-threads","1",
        "-c:v","mjpeg","-q:v","3","-f","image2pipe","pipe:1"])
def decode(mp4):
    raw=subprocess.check_output([*ff,"-i",mp4,"-map","0:v","-vf","scale=16:9:flags=area,format=rgb24","-fps_mode","passthrough",
                                  "-threads","1","-f","rawvideo","pipe:1"])
    tags=[]
    for start in range(0,len(raw),16*9*3):
        p=raw[start:start+16*9*3]
        rgb=[sum(p[i::3])/144 for i in range(3)]
        tags.append(["approved","refused","announcer"][rgb.index(max(rgb))] if max(rgb)-min(rgb)>110 else "fallback")
    pcm=array("h",subprocess.check_output([*ff,"-i",mp4,"-map","0:a","-ac","1","-ar","48000","-f","s16le","pipe:1"]))
    hz=[]
    for i in range(0,len(pcm)-4799,4800):
        block=pcm[i:i+4800]
        crossings=sum(v<=0<w for v,w in zip(block,block[1:]))
        hz.append(0 if max(map(abs,block))<70 else crossings*10)
    def changes(a):return [[i,v] for i,v in enumerate(a) if i==0 or a[i-1]!=v]
    return dict(frames=len(tags),labels=changes(tags),audio_samples=len(pcm),frequencies=hz,
                denied_blocks=sum(1870<=q<=2130 for q in hz),pcm_sha=hashlib.sha256(pcm.tobytes()).hexdigest())
async def run(profile,fps):
    folder=out/profile;folder.mkdir()
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    voice=folder/"probe.mp3"
    calibration(voice,1500)
    app=OutputExercise(t,folder,voice,profile,links=False,stereo=fps!=12)
    previous_sample=Simulcast._sample
    first=None
    readings=[]
    times=[]
    stalls={6*fps:4.0169,12*fps:1.2174}
    loop=asyncio.get_running_loop()
    tasks=[]
    sent=[]
    async def timed(self,due,previous,slate):
        nonlocal first
        if first is None:first=due
        if self.frames in stalls:
            before=loop.time()
            await asyncio.sleep(stalls[self.frames])
            times.append(dict(planned=stalls[self.frames],slept=loop.time()-before,slot=self.frames))
        image,audio=await previous_sample(self,due,previous,slate)
        cue=image.programme.cue if image else None
        readings.append(dict(index=self.frames,scheduled=round(due-first,6),observed=round(loop.time()-first,6),
              title=ids.get(cue.segment) if cue else None,
              pcm=any(audio),state=self.sound.state))
        return image,audio
    Simulcast._sample=timed
    ids={}
    try:
        slot=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="setup",now=t.now)
        assert t.store.start_segment(slot["id"],t.now)
        await app.start()
        ids[app.current]="approved"
        jpeg={name:picture(color) for name,color in zip(("approved","refused","announcer"),("red","lime","blue"))}
        async with t.client.ws_connect("/studio/publish?ch=main&output=hls",origin=t.origin) as ws:
            async def publish():
                key=None
                while not ws.closed:
                    r=await ws.receive_json()
                    if "programme" in r:
                        key=ids[r["programme"]["segment"]]
                    sent.append(key)
                    await ws.send_bytes(jpeg[key])
            sender=asyncio.create_task(publish())
            tasks.append(sender)
            async def status():
                async with t.client.get("/studio/status?ch=main") as response:
                    return (await response.json())["transmission"]["output"]
            async with asyncio.timeout(13):
                while True:
                    if sender.done():sender.result()
                    await asyncio.sleep(.1)
                    state=await status()
                    if state["state"]=="live":break
            offset=t.air.clock()-(loop.time()-first)
            assert first and loop.time()-first<5
            async def record(name,script):
                target=folder/name
                args=[sys.executable,"-B",script,"--port",str(t.port),"--channel","main","--seconds","24","--capture-only",target]
                task=await asyncio.create_subprocess_exec(*args,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
                try:
                    data,err=await asyncio.wait_for(task.communicate(),65)
                finally:
                    if task.returncode is None:task.kill();await task.wait()
                save(folder/(name+"-capture.json"),dict(exit=task.returncode,stdout=data.decode()[:1000],err=err.decode()[-1100:]))
                return task.returncode
            scripts={"before":"previous/scripts/radio-aircheck.py","paired":"scripts/radio-aircheck.py"}
            jobs={key:asyncio.create_task(record(key,script)) for key,script in scripts.items()}
            tasks.extend(jobs.values())
            for at,label in ((8.03,"refused"),(12.60,"announcer"),(18.30,"approved")):
                await asyncio.sleep(max(0,first+at-loop.time()))
                app.cut(label)
                ids[app.current]=label
            await asyncio.gather(*jobs.values())
            final=await status()
            assert final["state"]=="live"
            sender.cancel()
            with contextlib.suppress(asyncio.CancelledError):await sender
        cuts=[dict(label=x["source"],at=round(x["at"]-offset,6)) for x in app.changes]
        save(folder/"observations.json",dict(stalls=times,cuts=cuts,reports=readings))
        item=dict(profile=profile,fps=fps,cuts=cuts,stalls=times,accepted=len(sent),latest={k:v for k,v in final.items() if k!="playlists"},recorded={})
        for key,script in scripts.items():
            target=folder/key
            info=dict(exit=jobs[key].result())
            item["recorded"][key]=info
            if not info["exit"]:
                r=await asyncio.to_thread(subprocess.run,[sys.executable,"-B",script,"--analyze",target],capture_output=True,timeout=75)
                info.update(check=r.returncode,message=r.stderr.decode()[-450:])
                if (target/"tv.mp4").exists():
                    info.update(decode(target/"tv.mp4"))
                    changes=info["labels"]
                    info["drifts"]=[]
                    for point in cuts[1:]:
                        seen=[n for n,tag in changes if tag==point["label"] and n>fps]
                        if seen:info["drifts"].append(round((seen[0]/fps-point["at"])*1000,3))
        save(folder/"result.json",item)
        item["recorded"]={k:{name:x for name,x in v.items() if name!="frequencies"} for k,v in item["recorded"].items()}
        print(profile,times,item["recorded"],flush=True)
        return item
    finally:
        for task in tasks:
            if not task.done():task.cancel()
        await asyncio.gather(*tasks,return_exceptions=True)
        Simulcast._sample=previous_sample
        await app.close()
        await t.asyncTearDown()
async def main():
    matrix=[]
    for profile,fps in (("hd",24),("full-hd",30),("studio",12)):
        row=await run(profile,fps)
        matrix.append(row)
        save(out/"stalls.json",matrix)
    for row in matrix:
        got=row["recorded"]["paired"]
        assert not got["exit"] and not got["check"]
        assert got["frames"]==24*row["fps"] and len(got["drifts"])==3 and not got["denied_blocks"]
asyncio.run(main())
