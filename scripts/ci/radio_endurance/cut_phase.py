"""Phase sweep of real scheduled cuts. Capture TV and radio, then compare in decoded time."""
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
from tone_edges import locate,UNIT,RATE,SPAN
from title_frames import W,H,BYTES,mask,anchor
from tempfile import TemporaryDirectory
import math
total=200
count=64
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

def trim(audio):
    pins=[]
    for hz in tone:
        path=audio/f"cut_{hz:04d}.mp3"
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-f","lavfi","-i",
            f"sine=frequency={hz}:sample_rate=48000:duration=3","-af","volume=-2dB","-c:a","libmp3lame",
            "-b:a","128k",str(path)],check=True)
        pins.append(hashlib.sha256(path.read_bytes()).hexdigest())
    return pins

async def radio(client,station,children):
    pins=await asyncio.to_thread(render,station.store.audio_dir)
    # After the opening, a second run uses finite three-second recordings.
    limited=os.environ["PROFILE"]=="radio-cut-tail"
    if limited:pins+=await asyncio.to_thread(trim,station.store.audio_dir)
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
    events=[]
    previous_cue=None
    first_due=None
    async def observe_input(simulcast,due,previous,slate):
        nonlocal previous_cue,first_due
        if first_due is None:first_due=due
        frame,block=await previous_sample(simulcast,due,previous,slate)
        cue=frame.programme.cue if frame else None
        if cue and cue.segment!=previous_cue:
            previous_cue=cue.segment
            now=asyncio.get_running_loop().time()
            at=time.monotonic()-epoch
            events.append(dict(frame=simulcast.frames,slot_s=round(at-(now-due),6),observed_s=round(at,6),
                 playout_s=round(cue.start-station.now,6),pcm_not_zero=any(block),picture=frame.number))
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
            audio_file=f"cut_{hz:04d}.mp3" if limited and m>0 else f"tour_{hz:04d}.mp3",now=at)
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

    save("startup.json",first)
    assert first["output"]["frames"]<5*30 and first_due is not None
    async def receive(name):
        output=out/(name+".mp4")
        p=await asyncio.create_subprocess_exec("ffmpeg","-nostdin","-hide_banner","-v","error","-xerror",
            "-threads","1","-protocol_whitelist","http,tcp","-f","hls","-live_start_index","0",
            "-i",station.origin+links[name],"-t",str(total),"-map","0","-c","copy",output)
        children.append(p)
        return p
    tv,solo=await asyncio.gather(receive("tv"),receive("radio"))
    loop=asyncio.get_running_loop()
    details=[]
    for i in range(count):
        # The two rounds traverse every one of the 32 phase bins.
        phase=((i*19)%32+.5)/32
        when=first_due+6+i*3+phase/30
        await asyncio.sleep(max(0,when-loop.time()))
        before=loop.time()
        cut(i+1)
        details.append(dict(target_ms=round(phase*1000/30,5),wake_ms=round((before-when)*1000,5)))
        await asyncio.sleep(.62)
        if i in [0,1,14,31,32,48,63]:
            number=f"{i+2:02d}"
            await expect(number+"/"+str(tone[(i+1)%3]),number)
        s=await status()
        assert s["output"]["playlists"]==links and s["output"]["state"]=="live" and s["viewers"]==1
        rows.append(dict(frames=s["output"]["frames"],painted=s["painted"],silent=s["output"]["silent_blocks"],
             held=s["output"]["held_frames"],bars=s["output"]["slate_frames"],accepted=s["accepted"]))
        if i%8==7:
            print("submitted",i+1,rows[-1],flush=True)
            save("events.json",events)
            save("schedule.json",details)
    assert await asyncio.gather(tv.wait(),solo.wait())==[0,0]
    last=await status()
    assert last["output"]["state"]=="live"
    save("final.json",last)
    await expect("end","closed")
    console.stdin.close()
    assert await asyncio.wait_for(console.wait(),12)==0
    Simulcast._sample=previous_sample
    save("events.json",events)
    save("windows.json",rows)
    assert len(events)==count+1
    assert all(b["painted"]>a["painted"] for a,b in pairwise(rows))
    await asyncio.to_thread(analyse,events,details,last)

def analyse(events,details,last):
    tv=out/"tv.mp4"
    radio=out/"radio.mp4"
    def digest(path):
        with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
    def stream(p):
        q=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_entries",
          "stream=codec_name,codec_type,width,height,start_pts,time_base,sample_rate,channels:packet=codec_type,pts",
          "-show_packets","-of","json",p]))
        meta={s["codec_type"]:s for s in q["streams"]}
        for kind,s in meta.items():
            v=[p["pts"] for p in q["packets"] if p["codec_type"]==kind]
            base=Fraction(s["time_base"])
            assert all((b-a)*base==(Fraction(1,30) if kind=="video" else Fraction(1024,48000)) for a,b in pairwise(v))
            s.update(packets=len(v),first=v[0],last=v[-1])
        return meta
    data=stream(tv)
    a,v=data["audio"],data["video"]
    assert v["width"]==1920 and v["height"]==1080 and v["packets"]==total*30
    assert a["channels"]==2 and int(a["sample_rate"])==RATE
    alt=stream(radio)
    assert list(alt)==["audio"] and a["packets"]==alt["audio"]["packets"]
    diff=Fraction(v["first"])*Fraction(v["time_base"])-Fraction(a["first"])*Fraction(a["time_base"])
    base=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1","-i"]
    def pcm(path):
        return subprocess.check_output([*base,path,"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","-ar","48000","-ac","2","pipe:1"])
    raw=pcm(tv)
    assert len(raw)>=total*RATE*4 and raw==pcm(radio)
    rec=array("h",raw)
    pixels=[]
    with TemporaryDirectory() as d:
        root=Path(d)
        path=root/"raw.gray"
        subprocess.run([*base,tv,"-map","0:v:0","-an","-vf","crop=1056:144:640:728,format=gray",
            "-threads:v","1","-fps_mode","passthrough","-f","rawvideo",path],check=True)
        assert path.stat().st_size==v["packets"]*BYTES
        with path.open("rb") as f,(root/"pairs.gray").open("wb") as dest:
            for i in range(count):
                start=(6+i*3)*30-30
                f.seek(start*BYTES)
                pics=[f.read(BYTES) for _ in range(60)]
                # Identify the discontinuity before reading the encoder log.
                before,after=anchor(pics[1:16:5]),anchor(pics[-14::5])
                flag=before^after
                num=flag.bit_count()
                distance=[((before^mask(p))&flag).bit_count() for p in pics]
                status=['-' if 10*k<=num else '+' if 10*k>=9*num else '?' for k in distance]
                cut=status.index('+')
                assert num>=600 and 3<=cut<=len(status)-3 and status==['-']*cut+['+']*(len(status)-cut),(i,num,status)
                pixels.append(dict(index=i+1,frame=start+cut,pixels=num,states=''.join(status)))
                dest.write(pics[cut-1]);dest.write(pics[cut])
        (out/"titles").mkdir()
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-filter_threads","1","-f","rawvideo",
                "-video_size",f"{W}x{2*H}","-pixel_format","gray","-framerate","1","-i",root/"pairs.gray",
                "-threads:v","1","-c:v","png","-fps_mode","passthrough",out/"titles/%03d.png"],check=True)
    save("titles.json",pixels)
    assert len(list((out/"titles").glob("*.png")))==count
    readings=[]
    for i,item in enumerate(pixels):
        frame=item["frame"]
        cut=events[i+1]
        t=(diff+Fraction(frame,30))*RATE
        centre=round(t)
        assert frame==cut["frame"],(i,item,cut)
        key=changes[i+1]["hz"];prior=changes[i]["hz"]
        offsets=[]
        for ch in [0,1]:
            values=rec[2*(centre-SPAN)+ch:2*(centre+SPAN):2]
            found=locate(values,prior,key)
            offsets.append({k:round(float(centre-t+n)/UNIT,6) for k,n in found.items()})
        cue_ms=round((cut["playout_s"]-cut["slot_s"])*1000,5)
        spacing=round(1000*(events[i+1]["playout_s"]-events[i]["playout_s"]),5)
        readings.append(dict(index=i+1,frame=frame,phase=details[i],hz=key,clock_ms=cue_ms,interval_ms=spacing,
            valid=cut["pcm_not_zero"],relative_ms=offsets,gap_ms=round(offsets[0]["fit"]-offsets[0]["old_end"],6)))
    save("transitions.json",readings)
    cols={}
    for k in ["old_end","fit","ms2","ms4"]:
        values=[p[k] for r in readings for p in r["relative_ms"]]
        cols[k]=dict(**percentile(values),stage=sum(-5<=x<=15 for x in values),output=sum(-40<=x<=60 for x in values))
    summary=dict(source=os.environ["SOURCE"],profile=os.environ['PROFILE'],seconds=total,count=count,format=data,radio=alt,shift_ms=float(diff)*1000,
         tv=digest(tv),audio=digest(radio),samples=len(rec),pcm=hashlib.sha256(raw).hexdigest(),images=len(pixels),
         measurements=cols,gaps=percentile([r["gap_ms"] for r in readings]),silent=last["output"]["silent_blocks"],
         bars=last["output"]["slate_frames"],held=last["output"]["held_frames"],
         expected=percentile([max(0,r["interval_ms"]-3000) for r in readings[1:]]),
         silent_at_cut=sum(not t["valid"] for t in readings),clock=percentile([t["clock_ms"] for t in readings]))
    save("summary.json",summary)
    print("measured",summary,flush=True)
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
if len(sys.argv)==3 and sys.argv[2]=="read":
    def read(name):return json.loads((out/(name+".json")).read_text())
    events=read("events")
    changes=read("cuts")
    details=read("schedule")
    last=read("final")
    history=read("console")
    assert len(changes)==len(events)==count+1 and len(details)==count
    assert len(history["history"])==7 and history["errors"]==[]
    assert last["output"]["state"]=="live" and last["output"]["frames"]>=total*30
    assert read("startup")["output"]["width"]==1920
    assert all(c["minute"]==i+1 and c["hz"]==tone[i%3] for i,c in enumerate(changes))
    analyse(events,details,last)
else:
    asyncio.run(main())
