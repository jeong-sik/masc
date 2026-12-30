"""Compare uninterrupted HLS, SRT and RTMP reception during live cuts."""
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
minutes=3 if os.environ["PROFILE"]=="radio-trial" else 121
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

import socket
bridge_seconds=(minutes-1)*60
bridges={}
recorder_runs=[]
async def distribution(name,station,children):
    udp=name=="srt"
    with socket.socket(type=socket.SOCK_DGRAM if udp else socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1",0))
        port=sock.getsockname()[1]
    source=["-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=12000000"] if udp else [
        "-listen","1","-timeout","12","-i",f"rtmp://127.0.0.1:{port}/live/main"]
    output=out.parent/(name+".mp4")
    row=bridges[name]=dict(seconds=bridge_seconds,started=time.time())
    procs=[]
    try:
        rx=await asyncio.create_subprocess_exec("ffmpeg","-nostdin","-v","error","-n",*source,
            "-map","0:v:0","-map","0:a:0","-c","copy",output,stderr=asyncio.subprocess.PIPE)
        procs.append(rx);children.append(rx)
        await asyncio.sleep(.3)
        # Use each relay's own packet stream. Earlier recordings had
        # no local copies for RTMP. Each path now has its own reference.
        args=[]
        if Path("scripts/radio-check-receiver.py").is_file():
            free=shutil.disk_usage(out.parent).free
            print(name,"starting free bytes",free,flush=True)
            row["free_at_start"]=free
            if bridge_seconds<=120 or free>=18_000_000_000:
                args=["--save-reference",str(out.parent/("source-"+name))]
        row["reference_requested"]=bool(args)
        tx=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py","--port",str(station.port),
            "--channel","main","--seconds",str(bridge_seconds),"--"+name+"-port",str(port),*args,
            stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
        procs.append(tx);children.append(tx)
        async with asyncio.timeout(bridge_seconds+45):
            (_,a),(b,c)=await asyncio.gather(rx.communicate(),tx.communicate())
        row.update(sender_exit=tx.returncode,receiver_exit=rx.returncode,end=time.time(),received_bytes=output.stat().st_size if output.is_file() else 0,
            result=json.loads(b) if b else None,sender_error=c.decode()[-800:],receiver_error=a.decode()[-800:])
        (out/(name+".log")).write_bytes(a+c+b)
    except Exception as exc:
        row["exception"]=repr(exc)
    finally:
        for p in procs:
            if p.returncode is None:
                p.kill()
                await p.wait()
        save("transports.json",bridges)
        print("transport finish",name,row,flush=True)

def fingerprints(path):
    stats=hashlib.sha256()
    stride=None
    size=0
    first=last=None
    data=bytearray()
    worst=0
    with open(path) as lines:
        for line in lines:
            if line.startswith("#tb 0:"):scale=Fraction(line.split()[-1])
            if not line or line.startswith("#"):continue
            row=line.split(",")
            pts=int(row[2])
            if first is None:first=pts
            else:
                gap=pts-last
                assert gap>0
                if stride is None:stride=gap
                worst=max(worst,abs(gap-stride))
            last=pts
            digest=bytes.fromhex(row[5].strip())
            assert len(digest)==32
            data.extend(digest)
            size+=1
    assert size and last is not None
    return bytes(data),dict(count=size,time_base=str(scale),first=first,last=last,first_gap=stride,
        largest_gap_change_ms=round(worst*float(scale)*1000,4),sequence_sha256=hashlib.sha256(data).hexdigest())
def comparison(name):
    output=out.parent/(name+".mp4")
    if not output.is_file() or not output.stat().st_size:return
    child=bridges[name]
    with output.open("rb") as f:child["mp4_sha256"]=hashlib.file_digest(f,"sha256").hexdigest()
    cmd=["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","2","-filter_threads","1","-i",str(output),
        "-map","0:v:0","-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough",
        "-c:v","rawvideo","-threads:v","1","-enc_time_base:v","1:90000","-f","framehash","-hash","sha256",str(out/(name+"-video.sha256")),
        "-map","0:a:0","-c:a","copy","-f","framehash","-hash","sha256",str(out/(name+"-aac.sha256"))]
    started=time.monotonic()
    subprocess.run(cmd,check=True)
    child["decode_seconds"]=round(time.monotonic()-started,2)
    for track,rate in [("video",30),("aac",48000/1024)]:
        base,ref=fingerprints(out/(track+".sha256"))
        received,meta=fingerprints(out/(name+"-"+track+".sha256"))
        start=base.find(received)
        expected=round(bridge_seconds*rate)
        meta.update(reference=ref,expected=expected,all_payloads_match=start>=0 and start%32==0)
        if start>=0:
            meta.update(first_match=start//32,first_match_s=round(start/32/rate,6),matches=len(received)//32)
        else:
            # Find a unique two-second run around the first cut only for
            # diagnosis. Never let a partial match count as success.
            a=0
            for at in (0,60,62,1,4):
                i=round(rate*at)*32
                if i+round(2*rate)*32>len(received):continue
                match=base.find(received[i:i+round(2*rate)*32])
                if match>=0:
                    a=match-i;break
            missing=[i//32 for i in range(0,len(received),32) if base[a+i:a+i+32]!=received[i:i+32]]
            meta.update(likely_offset=a//32,different=len(missing),first_different=missing[:8],last_different=missing[-8:])
        child[track]=meta
    for edge in ("start","end"):
        cmd=["ffmpeg","-nostdin","-v","error","-threads","1","-ss",str(0 if edge=="start" else max(0,bridge_seconds-8)),
           "-i",str(output),"-map","0:v","-map","0:a","-c","copy","-t","8",str(out/(name+"-"+edge+".mp4"))]
        subprocess.run(cmd,check=True)
    print("transport comparison",name,child,flush=True)
    save("transports.json",bridges)
async def late(station,start,children):
    for m in [0,1,15,30,60,90,119]:
        if m>=minutes:break
        await asyncio.sleep(max(0,start+m*60+27.1-time.monotonic()))
        target=out/("aircheck-%03d"%m)
        row=dict(start_after=round(time.monotonic()-start,3),minute=m,folder=target.name)
        recorder_runs.append(row)
        try:
            process=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py",
               "--port",str(station.port),"--channel","main","--seconds","8","--out",target,
               "--max-channel-silence-seconds",".5","--max-mono-loss-db","1",
               stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
            children.append(process)
            output,log=await asyncio.wait_for(process.communicate(),60)
            (target/"record.log").write_bytes(log)
            row.update(exit=process.returncode,elapsed=round(time.monotonic()-start-row["start_after"],3))
            if output:
                rep=json.loads(output)
                row["comparison"]=rep["audio_comparison"]
                row["measurement_seconds"]=rep["measurement_seconds"]
                row["checks"]=rep["programme_check"]
                assert row["checks"]["within_limits"]
                row["video"]=next(v for v in rep["tv"]["streams"] if v["codec_type"]=="video")
        except Exception as exc:
            row["exception"]=repr(exc)
        print("late sample",m,row,flush=True)
        save("aircheck.json",recorder_runs)
def verify_late():
    base,_=fingerprints(out/"video.sha256")
    for r in recorder_runs:
        target=out/r["folder"]
        if r.get("exit")!=0:continue
        subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","2","-filter_threads","1",
            "-i",str(target/"tv.mp4"),"-map","0:v:0","-an","-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough",
            "-c:v","rawvideo","-threads:v","1","-enc_time_base:v","1:90000","-f","framehash","-hash","sha256",str(target/"video.sha256")],check=True)
        sample,info=fingerprints(target/"video.sha256")
        first=base.find(sample)
        r["against_main"]=dict(complete=first>=0 and first%32==0,frame=first//32,details=info)
        save("aircheck.json",recorder_runs)

async def radio(client,station,children):
    pins=await asyncio.to_thread(render,station.store.audio_dir)
    grant=station.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)+"\n")
    grant.chmod(0o600)
    epoch=time.monotonic()
    clock=lambda:station.now+time.monotonic()-epoch
    station.air.clock=clock
    # Read the actual encoder's scheduled frame time at cue changes.
    # No waits, extra frames or audio conversion in the clock observer.
    from studio_hls import Simulcast
    previous_sample=Simulcast._sample
    # Measure the deployed path without decoding the signal twice. Hold
    # each immutable half second once, and collect costs on this sender.
    from studio_sound import StereoMeter
    previous_add=StereoMeter.add
    windows=[]
    costs=[]
    def observe_meter(meter,block,end_frame,*args):
        before=time.thread_time_ns()
        peak=previous_add(meter,block,end_frame,*args)
        costs.append(time.thread_time_ns()-before)
        if not end_frame%meter.window:windows.append(meter.latest)
        return peak
    StereoMeter.add=observe_meter
    events=[]
    previous_cue=None
    async def observe_input(simulcast,due,previous,slate):
        nonlocal previous_cue
        frame,block=await previous_sample(simulcast,due,previous,slate)
        cue=frame.programme.cue if frame else None
        if cue and cue.segment!=previous_cue:
            previous_cue=cue.segment
            now=asyncio.get_running_loop().time()
            at=time.monotonic()-epoch
            events.append(dict(frame=simulcast.frames,slot_s=round(at-(now-due),6),observed_s=round(at,6),
                 playout_s=round(cue.start-station.now,6),pcm_not_zero=any(block),picture=frame.number,
                 advance_ms=round(getattr(simulcast,'_advance',0)*1000,6)))
        return frame,block
    Simulcast._sample=observe_input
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
    console=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("tour.cjs"),station.origin,out,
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
            command+=["-map","0:a:0","-t",str(total),"-c:a","copy","-f","framehash","-hash","sha256",str(out/"aac.sha256"),
                "-map","0:v:0","-t",str(total),"-vf","scale=64:36:flags=area,format=yuv420p","-fps_mode:v","passthrough",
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
    observations=[]
    def log_silence(output,final=False):
        history=output.get("silence_history")
        if history is None:return
        if final or not observations or observations[-1]["history"]!=history:
            observations.append(dict(frames=output["frames"],silent=output["silent_blocks"],
                history=history,ongoing_ms=output["silent_ms"],final=final))
            save("input-history.json",observations)
    async def sample():
        while (at:=time.monotonic())-start<total:
            s=await status()
            o=s["output"]
            assert o["state"]=="live" and o["playlists"]==links and s["viewers"]>=1
            log_silence(o)
            assert o["stereo_input"]==windows[o["frames"]//15-1]
            rows.append(dict(at=round(at-start,3),status_ms=round((time.monotonic()-at)*1000,3),frames=o["frames"],
                source=s["accepted"],painted=s["painted"],skipped=s["skipped"],hold=o["held_frames"],bars=o["slate_frames"],
                silence=o["silent_blocks"],cap=o["input_fps_limit"],reductions=o["input_reductions"],
                max_late_ms=o["max_encoder_late_ms"],max_cut_ms=o["max_cut_wait_ms"],ack_ms=s["paint_delay_ms"],advance_ms=o.get("cue_advance_ms")))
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
        for name in ("srt","rtmp"):tasks.create_task(distribution(name,station,children))
        tasks.create_task(late(station,start,children))
        tasks.create_task(schedule())
        tasks.create_task(sample())
        decoded=tasks.create_task(compare())
    report=decoded.result()
    current=await status()
    log_silence(current["output"],final=True)
    await expect("end","closed")
    Simulcast._sample=previous_sample
    StereoMeter.add=previous_add
    fees=percentile([x/1000 for x in costs])
    assert len(windows)==len(costs)//15 and len(windows)>=total*2
    assert all(r["end_frame"]==15*(i+1) for i,r in enumerate(windows))
    pops=[r for r in windows if r.get("low")]
    mean=sum(costs)/1000/len(costs)
    summary=dict(sha=os.environ["SOURCE"],frames=len(costs),windows=len(windows),signals=len(pops),
                 matched_status=len(rows),mean_thread_us=mean,thread_us=fees,process_s=sum(costs)/1e9)
    print("measured channels",summary,flush=True)
    save("stereo-receipts.json",dict(summary=summary,windows=windows))
    assert not pops and all(r["low_windows"]==0 and r["last_low"] is None for r in windows)
    assert all(r["checks"]["within_limits"] for r in recorder_runs)
    save("input-events.json",events)
    print("input hits",len(events),events[:3],events[-1:],flush=True)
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
    for i,file in enumerate(sorted(clips.glob("*.mp4"),key=lambda p:int(p.stem.split("-")[-1]))):
        with file.open("rb") as packet:digest=hashlib.file_digest(packet,"sha256").hexdigest()
        copied.append(dict(name=file.name,minute=i+1,bytes=file.stat().st_size,sha256=digest))
        if i in (0,minutes//2,minutes-1):shutil.copyfile(file,samples/file.name)
    save("files.json",copied)
    report.update(source=os.environ["SOURCE"],format="full-hd",minutes=minutes,frames=len(frames),
        counter_time_base="1/90000",first_video_pts=pts[0],last_video_pts=pts[-1],
        discontinuities=video_gaps[:20],gap_count=len(video_gaps),longest_same_small_image=worst+1,
        recorded_files=len(copied),recorded_bytes=sum(x["bytes"] for x in copied),first=rows[0],last=rows[-1],
        inspected=len(rows),air_still_live=current["output"]["state"]=="live",stopped=True,
        status_ms=percentile([r["status_ms"] for r in rows]),ack_ms=percentile([r["ack_ms"] for r in rows if r["ack_ms"] is not None]))
    save("report.json",report)
    print("HLS result",{k:v for k,v in report.items() if k!="second_changes"},flush=True)
    await asyncio.to_thread(verify_late)
    for name in ("srt","rtmp"):
        try:await asyncio.to_thread(comparison,name)
        except Exception as exc:
            bridges[name]["analysis_failure"]=repr(exc)
            print("compare failed",name,str(exc),flush=True)
    save("transports.json",bridges)
    assert len(recorder_runs)==(2 if minutes==3 else 7),recorder_runs
    for row in recorder_runs:
        assert row["exit"]==0 and row["comparison"]["match"] and row["against_main"]["complete"]
        assert row["against_main"]["details"]["count"]==240
    for name,item in bridges.items():
        assert item["sender_exit"]==item["receiver_exit"]==0,(name,item)
        for track in ("aac","video"):
            assert item[track]["expected"]==item[track]["count"] and item[track]["all_payloads_match"],item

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
            async with asyncio.timeout(total+3300):await radio(client,station,children)
    finally:
        for p in children:
            if p.returncode is None:
                p.terminate()
                try:await asyncio.wait_for(p.wait(),4)
                except TimeoutError:p.kill();await p.wait()
        await station.asyncTearDown()
asyncio.run(main())
