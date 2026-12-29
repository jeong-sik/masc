"""Compare studio request timing in an isolated live station.
For the exploratory run only, load two local timing variants on the same station code.
Every trial drives the console and monitor, records HLS and decodes each received frame.
"""
import asyncio,hashlib,importlib.util,json,math,os,statistics,subprocess,sys,tempfile,time
from array import array
from fractions import Fraction
from pathlib import Path
from unittest.mock import patch
import aiohttp
root=Path.cwd()
sys.path[:0]=[str(root/q) for q in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
import studio_hls,studio_stream

out=Path(sys.argv[1])
engine=os.environ.get("ENGINE","chromium")
master=Path(studio_stream.__file__)
template=master.read_text()
timing="due = max(now, due + period)\n            await asyncio.sleep(due - now)"
assert timing in template
methods={"reset":None,
    "half":"due = max(now - period / 2, due + period)",
    "keep":"due = due + period if now < due + 2 * period else now"}
def write(file,obj):
    (out/file).write_text(json.dumps(obj,indent=2,allow_nan=False)+"\n")
def variant(folder,name,rule):
    if rule is None:return studio_stream.Transmission.publish
    text=template.replace(timing,rule+"\n            await asyncio.sleep(max(0.0, due - now))")
    here=Path(folder)/(name+".py")
    here.write_text(text)
    spec=importlib.util.spec_from_file_location(name,here)
    version=importlib.util.module_from_spec(spec)
    sys.modules[name]=version
    spec.loader.exec_module(version)
    return version.Transmission.publish
def stats(a):
    return dict(median=round(statistics.median(a),3),p95=round(statistics.quantiles(a,n=100,method="inclusive")[94],3),max=round(max(a),3))
def cpu():
    raw=list(map(int,Path("/proc/stat").read_text().splitlines()[0].split()[1:9]))
    return sum(raw),raw[3]+raw[4]
def inspect(file,seconds):
    command=["ffmpeg","-v","error","-nostdin","-xerror","-filter_threads","1","-threads","1","-i",file]
    raw=subprocess.check_output([*command,"-map","0:v:0","-vf","scale=64:36:flags=area",
        "-c:v","rawvideo","-threads:v","1","-fps_mode:v","passthrough","-enc_time_base:v","1:90000",
        "-f","framehash","-hash","sha256","pipe:1"],text=True)
    entries=[line.split(",") for line in raw.splitlines() if line and not line.startswith("#")]
    v=[int(x[2]) for x in entries]
    assert len(v)==30*seconds and all(y-x==3000 for x,y in zip(v,v[1:]))
    samples=array("h",subprocess.check_output([*command,"-map","0:a:0","-ac","1","-ar","48000","-f","s16le","pipe:1"]))
    hz=sum(a<=0<b for a,b in zip(samples,samples[1:]))*48000/len(samples)
    assert abs(hz-500)<2 and abs(len(samples)-48000*seconds)<=1024
    return dict(length=file.stat().st_size,sha256=hashlib.sha256(file.read_bytes()).hexdigest(),frames=len(v),
        sample_count=len(samples),hz=round(hz,3),equal_neighbors=sum(x[5]==y[5] for x,y in zip(entries,entries[1:])))
async def run():
    with tempfile.TemporaryDirectory() as folder:
        versions={k:variant(folder,k,r) for k,r in methods.items()}
    browser=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,engine,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    async def message(cmd=None,**rest):
        if cmd:
            browser.stdin.write((json.dumps(dict(command=cmd,**rest))+"\n").encode())
            await browser.stdin.drain()
        if cmd=="done":return
        return json.loads(await asyncio.wait_for(browser.stdout.readline(),45))
    meta={"source":os.environ["SOURCE"],"studio":hashlib.sha256(master.read_bytes()).hexdigest(),"methods":methods,
        "cpu_count":os.cpu_count(),"engine":engine,"browser":await message(),"rows":[]}
    rows=meta["rows"]
    async def observe(client,station):
        async with client.get(station.origin+"/studio/status?ch=main") as response:
            assert response.status==200
            row=(await response.json())["transmission"]
            assert row["viewers"]==1 and row["output"]["state"]=="live",row
            return row
    async def capture(seq,method,slow,client):
        t=MultiChannelWebReceiverTests()
        await t.asyncSetUp()
        file=out/(seq+".mp4")
        recorder=None
        delivered=[]
        original=studio_hls.Simulcast._delivered
        def record(self,n,previous,block,late):
            original(self,n,previous,block,late)
            delivered.append((time.monotonic(),n,n==previous,round(late*1000,3),self.input_fps))
        try:
            recording=t.store.audio_dir/"test_tone500.mp3"
            subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-f","lavfi","-i",
                "sine=frequency=500:sample_rate=48000:duration=75","-c:a","libmp3lame","-b:a","128k",recording],check=True)
            permissions=t.data_dir/"studio-output.toml"
            permissions.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+
                    json.dumps([hashlib.sha256(recording.read_bytes()).hexdigest()])+"\n")
            permissions.chmod(0o600)
            from audio_files import stat_voice_safe
            assert stat_voice_safe(t.store.audio_dir,recording.name) is not None
            start=time.monotonic()
            t.air.clock=lambda:t.now+time.monotonic()-start
            item=t.store.enqueue_segment(channel="main",speaker="host-a",speaker_name="기술팀",kind=SegmentKind.VOICE,
                duration=75,title="연속 송출 시험 01 · 500 Hz",text="송출 점검 신호입니다.",audio_file=recording.name,now=t.air.clock())
            assert t.store.start_segment(item["id"],t.air.clock())
            t.air.notify_change("main","playback")
            with patch.object(studio_stream.Transmission,"publish",versions[method]),patch.object(studio_hls.Simulcast,"_delivered",record):
                assert (await message("start",seq=seq,origin=t.origin,slow=slow))["started"]==seq
                init=await observe(client,t)
                samples=[init]
                first=len(delivered)
                x,y=cpu()
                epoch=time.monotonic()
                recorder=await asyncio.create_subprocess_exec("ffmpeg","-v","error","-nostdin","-xerror","-n",
                    "-protocol_whitelist","http,tcp","-f","hls","-live_start_index","-1","-i",t.origin+init["output"]["playlists"]["tv"],
                    "-t","16","-map","0","-c","copy",file)
                for i in range(1,49):
                    await asyncio.sleep(max(0,epoch+i*.5-time.monotonic()))
                    samples.append(await observe(client,t))
                a,b=cpu()
                final=samples[-1]
                observed=delivered[first:]
                assert await asyncio.wait_for(recorder.wait(),8)==0
                state=await message("stop")
                assert state["ended"]==seq and not state["errors"]
                events=json.loads((out/(seq+"-encoder.json")).read_text())
                def delta(k):return final[k]-init[k]
                def bump(k):return final["output"][k]-init["output"][k]
                sec=delta("elapsed_ms")/1000
                row=dict(trial=seq,mode=method,delayed=slow,seconds=sec,observed_screens=state["proof"],
                   held=bump("held_frames"),total=bump("frames"),slate=bump("slate_frames"),silent=bump("silent_blocks"),
                   sent=delta("accepted"),seen=delta("painted"),skipped=delta("skipped"),
                   accepted_fps=round(delta("accepted")/sec,4),painted_fps=round(delta("painted")/sec,4),
                   hold_pct=round(100*bump("held_frames")/bump("frames"),3),busy_pct=round(100*(1-(b-y)/(a-x)),2),
                   time_at_cap=sum(e[4]!=30 for e in observed),injected=sum(p[4] for p in events),
                   jpeg_ms=stats([p[1]-p[0] for p in events]),returned_ms=stats([p[2]-p[0] for p in events]),
                   delay_ms=stats([i["paint_delay_ms"] for i in samples if i["paint_delay_ms"] is not None]),
                   late_ms=stats([max(0,q[3]) for q in observed]))
                write(seq+"-frames.json",observed)
                assert not row["slate"] and not row["silent"] and row["total"]>690 and row["seen"]>0
                rows.append(row)
                write("summary.json",meta)
                print("cadence",seq,row,flush=True)
        finally:
            if recorder and recorder.returncode is None:recorder.kill();await recorder.wait()
            await t.asyncTearDown()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=8)) as client:
            for slow,order in ((False,("reset","half","keep","keep","half","reset")),
                               (True,("keep","reset","half","half","reset","keep"))):
                for method in order:
                    await capture(f"{len(rows)+1:02d}",method,slow,client)
        await message("done")
        assert await asyncio.wait_for(browser.wait(),18)==0
    finally:
        if browser.returncode is None:browser.kill();await browser.wait()
    for row in rows:
        row["clip"]=inspect(out/(row["trial"]+".mp4"),16)
        write("summary.json",meta)
    print("received",len(rows),sum(r["clip"]["frames"] for r in rows),flush=True)
asyncio.run(run())
