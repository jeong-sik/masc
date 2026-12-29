"""Thirty minutes of continuous dual HLS reception, advancing the station with live cuts."""
import asyncio,hashlib,json,os,re,shutil,statistics,subprocess,sys,time
from array import array
from fractions import Fraction
from itertools import pairwise
from pathlib import Path
import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus

out=Path(sys.argv[1])
clips=out.parent/"received"
clips.mkdir()
minutes=30
total=minutes*60
tone=[500,1000,1500]
rows=[]
levels=[]
changes=[]
def save(name,item):
    (out/name).write_text(json.dumps(item,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def percentile(series):
    return {"min":round(min(series),3),"median":round(statistics.median(series),3),
        "p95":round(statistics.quantiles(series,n=100,method="inclusive")[94],3),"max":round(max(series),3)}
def render(audio):
    approved=[]
    for hz in tone:
        path=audio/f"tour_{hz:04d}.mp3"
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-f","lavfi","-i",
            f"sine=frequency={hz}:sample_rate=48000:duration=76","-af","volume=-2dB","-c:a","libmp3lame",
            "-b:a","128k",str(path)],check=True)
        approved.append(hashlib.sha256(path.read_bytes()).hexdigest())
    return approved

async def radio(client,station,children):
    pins=await asyncio.to_thread(render,station.store.audio_dir)
    grant=station.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)+"\n")
    grant.chmod(0o600)
    epoch=time.monotonic()
    clock=lambda:station.now+time.monotonic()-epoch
    station.air.clock=clock
    def cut(m):
        hz=tone[m%len(tone)]
        at=clock()
        before=station.store.current_segment("main")
        if before:station.store.finish_segment(before["id"],status=SegmentStatus.FINISHED,now=at)
        item=station.store.enqueue_segment(channel="main",speaker="host-a",speaker_name="기술팀",
            kind=SegmentKind.SPOT if m%2 else SegmentKind.VOICE,
            duration=75,title=f"연속 송출 시험 {m+1:02d} · {hz} Hz",text="송출 점검 신호입니다.",
            audio_file=f"tour_{hz:04d}.mp3",now=at)
        assert station.store.start_segment(item["id"],at)
        station.air.notify_change("main","playback")
        changes.append(dict(minute=m+1,hz=hz,at=round(at-station.now,4),kind="spot" if m%2 else "voice"))
        save("cuts.json",changes)
    async def status():
        async with client.get(station.origin+"/studio/status?ch=main") as res:
            assert res.status==200
            return (await res.json())["transmission"]
    cut(0)
    console=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),station.origin,out,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    children.append(console)
    async def expect(command,expected):
        if command:
            console.stdin.write((command+"\n").encode())
            await console.stdin.drain()
        message=await asyncio.wait_for(console.stdout.readline(),35)
        assert message.decode().strip()==expected,(message,expected)
    await expect(None,"ready")
    first=await status()
    links=first["output"]["playlists"]
    start=time.monotonic()-first["elapsed_ms"]/1000
    assert first["elapsed_ms"]<11000 and links,first["elapsed_ms"]
    save("origin.json",dict(source=os.environ["SOURCE"],seconds=total,master_sha256=pins,
        first_status_ms=first["elapsed_ms"],first_output=first["output"]["frames"],origin_offset=round(start-epoch,4)))
    async def receive(name):
        command=["nice","-n","6","ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1","-filter_threads","1",
            "-protocol_whitelist","http,tcp","-f","hls","-live_start_index","0","-i",station.origin+links[name],
            "-map","0:a:0","-t",str(total),"-ac","2","-ar","48000","-c:a","pcm_s16le","-f","s16le","pipe:1"]
        if name=="tv":
            command+=["-map","0:v:0","-t",str(total),"-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough",
                "-c:v","rawvideo","-threads:v","1","-enc_time_base:v","1:90000","-f","framehash","-hash","sha256",str(out/"video.sha256"),
                "-map","0:v:0","-map","0:a:0","-c","copy","-t",str(total),"-f","segment","-reference_stream","v:0",
                "-segment_frames",",".join(str(i*60*30) for i in range(1,minutes)),
                "-reset_timestamps","1",str(clips/"minute-%02d.mp4")]
        p=await asyncio.create_subprocess_exec(*command,stdout=asyncio.subprocess.PIPE)
        children.append(p)
        return p
    tv,solo=await asyncio.gather(receive("tv"),receive("radio"))
    async def schedule():
        for m in range(minutes):
            if m:
                await asyncio.sleep(max(0,start+m*60-time.monotonic()))
                cut(m)
            await asyncio.sleep(max(0,start+m*60+6-time.monotonic()))
            label=f"{m+1:02d}"
            await expect(label+"/"+str(tone[m%len(tone)]),label)
    async def sample():
        while (at:=time.monotonic())-start<total:
            s=await status()
            o=s["output"]
            assert o["state"]=="live" and o["playlists"]==links and s["viewers"]>=1
            rows.append(dict(at=round(at-start,3),status_ms=round((time.monotonic()-at)*1000,3),frames=o["frames"],
                source=s["accepted"],painted=s["painted"],skipped=s["skipped"],hold=o["held_frames"],bars=o["slate_frames"],
                silence=o["silent_blocks"],cap=o["input_fps_limit"],reductions=o["input_reductions"],
                max_late_ms=o["max_encoder_late_ms"],max_cut_ms=o["max_cut_wait_ms"],ack_ms=s["paint_delay_ms"]))
            if len(rows)%6==1:save("observed.json",rows)
            await asyncio.sleep(5)
        save("observed.json",rows)
    async def compare():
        hashes=[hashlib.sha256(),hashlib.sha256()]
        minute_hash=hashlib.sha256()
        caught=[]
        with (out/"decoded.jsonl").open("w") as receipt:
            for i in range(total):
                block=48000*2*2
                async with asyncio.timeout(26):
                    a,b=await asyncio.gather(tv.stdout.readexactly(block),solo.stdout.readexactly(block))
                hashes[0].update(a);hashes[1].update(b);minute_hash.update(a)
                left=array("h",a)[::2]
                mid=left[12000:36000]
                mid_hz=2*sum(x<=0<y for x,y in pairwise(mid))
                actual=next((h for h in tone if abs(mid_hz-h)<=4),None)
                if actual and (not caught or actual!=caught[-1][1]):caught.append([i,actual])
                zero_ms=max((len(x[0]) for x in re.finditer(b"\0{1920,}",a)),default=0)/192
                row=dict(sec=i,expected=tone[(i//60)%len(tone)],hz=mid_hz,quiet_ms=round(zero_ms,2),
                    identical=a==b,sha256=hashlib.sha256(a).hexdigest())
                levels.append(row)
                receipt.write(json.dumps(row)+"\n")
                if i%60==59:
                    row["minute_sha256"]=minute_hash.hexdigest()
                    minute_hash=hashlib.sha256()
                    receipt.flush()
                    print("received",i+1,"seconds",row["hz"],"Hz","stable_matches",
                        sum(abs(s["hz"]-s["expected"])<=4 for s in levels[-59:-1]),"of 58",rows[-1],flush=True)
        for p in [tv,solo]:
            assert not await asyncio.wait_for(p.stdout.read(),30)
            assert await asyncio.wait_for(p.wait(),15)==0
        return dict(decoded_samples=total*48000*2,sha256=[h.hexdigest() for h in hashes],second_changes=caught,
            matching_seconds=sum(r["identical"] for r in levels),longest_quiet_in_second_ms=max(r["quiet_ms"] for r in levels),
            stable_wrong=[r["sec"] for r in levels if 1<=r["sec"]%60<=58 and abs(r["hz"]-r["expected"])>4])
    async with asyncio.TaskGroup() as tasks:
        tasks.create_task(schedule())
        tasks.create_task(sample())
        decoded=tasks.create_task(compare())
    report=decoded.result()
    current=await status()
    await expect("end","closed")
    console.stdin.close()
    assert await asyncio.wait_for(console.wait(),10)==0
    for name in links:
        async with client.get(station.origin+links[name]) as revoked:
            assert revoked.status==404
    data=[v.split(",") for v in (out/"video.sha256").read_text().splitlines() if v and not v.startswith("#")]
    scale=Fraction(next(line.split()[-1] for line in (out/"video.sha256").read_text()[:500].splitlines() if line.startswith("#tb 0:")))
    assert scale==Fraction(1,90000),scale
    pts=[int(v[2]) for v in data]
    frames=[v[-1].strip() for v in data]
    video_gaps=[(i,b-a) for i,(a,b) in enumerate(pairwise(pts)) if b-a!=3000]
    same=0;worst=0
    for a,b in pairwise(frames):
        same=same+1 if a==b else 0
        worst=max(same,worst)
    copied=[]
    samples=out/"samples"
    samples.mkdir()
    for i,file in enumerate(sorted(clips.glob("*.mp4"))):
        with file.open("rb") as packet:digest=hashlib.file_digest(packet,"sha256").hexdigest()
        copied.append(dict(name=file.name,minute=i+1,bytes=file.stat().st_size,sha256=digest))
        if i in (0,14,29):shutil.copyfile(file,samples/file.name)
    save("files.json",copied)
    report.update(source=os.environ["SOURCE"],format="full-hd",minutes=minutes,frames=len(frames),
        counter_time_base="1/90000",first_video_pts=pts[0],last_video_pts=pts[-1],
        discontinuities=video_gaps[:20],gap_count=len(video_gaps),longest_same_small_image=worst+1,
        recorded_files=len(copied),recorded_bytes=sum(x["bytes"] for x in copied),first=rows[0],last=rows[-1],
        inspected=len(rows),air_still_live=current["output"]["state"]=="live",stopped=True,
        status_ms=percentile([r["status_ms"] for r in rows]),ack_ms=percentile([r["ack_ms"] for r in rows if r["ack_ms"] is not None]))
    save("report.json",report)
    print("result",report,flush=True)
    assert 0<=pts[0]<3000 and total*90000-3000<=pts[-1]<total*90000
    assert len(copied)==minutes and len(frames)==30*total and not video_gaps
    assert report["air_still_live"] and report["matching_seconds"]==total and not report["stable_wrong"]
    assert report["sha256"][0]==report["sha256"][1] and worst<60
    assert len(report["second_changes"])==minutes and all(abs(at-i*60)<=1 and hz==tone[i%len(tone)] for i,(at,hz) in enumerate(report["second_changes"]))
    assert rows[-1]["bars"]==0 and all(b["painted"]>a["painted"] for a,b in pairwise(rows))
async def main():
    station=MultiChannelWebReceiverTests()
    children=[]
    await station.asyncSetUp()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=12)) as client:
            async with asyncio.timeout(total+120):await radio(client,station,children)
    finally:
        for p in children:
            if p.returncode is None:
                p.terminate()
                try:await asyncio.wait_for(p.wait(),4)
                except TimeoutError:p.kill();await p.wait()
        await station.asyncTearDown()
asyncio.run(main())
