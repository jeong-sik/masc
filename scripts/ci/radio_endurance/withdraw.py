"""Receive a separately cleared panel answer. All speech and pictures are local test inputs."""
import asyncio,contextlib,hashlib,json,math,os,subprocess,sys,time
from pathlib import Path
import numpy as np
from aiohttp import ClientSession
out,version=Path(sys.argv[1]),sys.argv[2]
root=Path("previous").resolve() if version=="before" else Path.cwd()
sys.path[:0]=[str(root/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise
from models import SegmentKind,SegmentStatus,AskState
from radio_link_receivers import receive, listener_ports, inspect_link, fingerprints, packets
import studio_sound
assert root/"addons/radio/studio_sound.py"==Path(studio_sound.__file__)
FF=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1"]
script=Path("scripts/radio-aircheck.py").resolve()
def save(file,data):file.write_text(json.dumps(data,indent=2,allow_nan=False,ensure_ascii=False)+"\n")
def read(file):return json.loads(file.read_text())
def checksum(file):return hashlib.sha256(file.read_bytes()).hexdigest()
def make_inputs():
    speech="한쪽 이어폰을 빼고 걸을 때가 있어요. 반대쪽 귀로는 건널목 소리도 좀 들어야 하니까요. 그런데 그쪽에만 목소리가 담겨 있었다면, 저는 건널목을 건너는 동안 이야기의 반을 놓치는 거죠. 두 쪽을 합치면 다 들릴 줄 알았거든요. 방금 해 보니까 그게 또 아니었어요. 양쪽에서 분명히 소리가 나는데, 모노로 바꾸자마자 뚝 끊겼어요. 다시 왼쪽을 누르니까 어느새 다음 말이 나오고 있어요. 그 사이 지나간 말을 하나만 더 해 볼게요. 두 쪽의 파형이 정확히 반대라면, 더하는 순간 사라져요."
    (out/"speech.txt").write_text(speech)
    wav=out/"panel.wav"
    subprocess.run(["espeak-ng","-v","ko","-s","155","-w",wav,speech],check=True)
    subprocess.run([*FF,"-i",wav,"-ac","1","-ar","48000","-c:a","libmp3lame","-b:a","128k",out/"panel.mp3"],check=True)
def slides():
    data=subprocess.check_output([*FF,"-f","lavfi","-i","testsrc2=size=480x270:rate=12:duration=5","-frames:v","60",
       "-threads","1","-c:v","mjpeg","-q:v","4","-f","image2pipe","pipe:1"])
    result=[chunk+b"\xff\xd9" for chunk in data.split(b"\xff\xd9") if chunk]
    assert len(result)==60 and all(j.startswith(b"\xff\xd8") for j in result)
    return result
def pcm(file):
    return np.frombuffer(subprocess.check_output([*FF,"-i",file,"-map","0:a:0","-ar","48000","-ac","1",
        "-f","s16le","pipe:1"]),dtype="<i2")
def stats(x):
    data=x.astype(float)
    return {"samples":len(x),"nonzero":int(np.count_nonzero(x)),"peak":int(np.max(np.abs(data))),
            "rms":round(float(np.mean(data**2)**.5),4),"sha":hashlib.sha256(x.tobytes()).hexdigest()}
def similarity(src,x):
    # Compare the waveform and report the offset; the publisher joins the
    # running answer and an AAC decoder has an initial priming interval.
    a=src[:6*48000].astype(float)
    b=x[24000:24000+2*48000].astype(float)
    n=1<<(len(a)+len(b)-1).bit_length()
    corr=np.fft.irfft(np.fft.rfft(a,n)*np.fft.rfft(b[::-1],n),n)
    i=int(np.argmax(corr[len(b)-1:len(a)]))
    return {"lag_samples":i-24000,"correlation":round(float(np.corrcoef(a[i:i+len(b)],b)[0,1]),6)}
async def command(exe,args,where):
    began=time.monotonic()
    p=await asyncio.create_subprocess_exec(sys.executable,"-B",str(exe),*map(str,args),stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
    try:
        a,b=await asyncio.wait_for(p.communicate(),110)
    finally:
        if p.returncode is None:p.kill();await p.wait()
    cmd=dict(script=str(exe),args=[Path(str(t)).name if str(t).startswith("/") else str(t) for t in args],
        exit=p.returncode,seconds=round(time.monotonic()-began,4),message=b.decode()[-550:])
    save(where.parent/(where.name+"-command.json"),cmd)
    print("run",where.name,p.returncode,cmd["seconds"],cmd["message"][-160:],flush=True)
    if not a:
        assert p.returncode==2 and b"Traceback" not in b
        return cmd,None
    data=json.loads(a)
    assert data==read(where/"measurement.json") and data["publisher_check"]=="confirmed" and data["audio_match"] and data["capture_verified"]
    return cmd,data

async def station(kind,source,frames):
    folder=out/kind
    folder.mkdir()
    clear=True
    finished=kind.endswith("after_cut")
    seconds=24 if clear else 6
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    app=OutputExercise(t,folder,out/"panel.mp3","studio",links=False,stereo=False)
    record={"case":kind,"build":version,"seconds":seconds,"source":stats(source)}
    def save_record():save(folder/"proof.json",record)
    try:
        slot=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="setup",now=t.now)
        assert t.store.start_segment(slot["id"],t.now)
        origin=await app.start()
        at=t.air.clock()
        t.store.finish_segment(app.current,status=SegmentStatus.SKIPPED,now=at)
        key=t.air._programme_key(t.config.station.channel("main"),at)
        q=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker="host-a",duration=.5,audio_file="test_approved.mp3",
                    text="어느 쪽으로 들으셨어요?",thread_id="a"*64,programme_key=key,now=at)
        ask=t.store.create_panel_ask(ask_segment_id=q["id"],guest="guest-c",prompt="private production note",now=at)
        a=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker="guest-c",duration=8 if finished else len(source)/48000,
                    audio_file="test_announcer.mp3",is_panel=True,text=(out/"speech.txt").read_text(),
                    thread_id=ask["thread_id"],programme_key=key,now=at)
        assert t.store.resolve_panel_ask(ask["id"],AskState.ANSWERED,reply_segment_id=a["id"],now=at)
        digest=checksum(out/"panel.mp3")
        assert digest in app.grant
        if kind not in ("before","ordinary"):
            index=q["id"] if kind=="another" else a["id"]
            filename_pin="0"*64 if kind=="different" else digest
            grant=app.grant.replace(", \""+digest+"\"","")
            assert digest not in grant
            app.profile.write_text(grant+"approved_panel_replies = {\""+index+"\" = \""+filename_pin+"\"}\n")
        assert t.store.start_segment(q["id"],at)
        t.air.notify_change("main","playback")
        async def read_signal():
            async with t.client.get("/studio/signal?ch=main",headers={"X-Studio-Check":"input"}) as s:
                assert s.status==200,(s.status,await s.text())
                return await s.json()
        record["queued_http"]=(await t.client.get("/voice/test_announcer.mp3")).status
        assert record["queued_http"]==404
        live=await read_signal()
        record["host_check"]=live["sound"]
        assert live["segment"]==q["id"]
        assert live["sound"]=="air",live
        await asyncio.sleep(max(0,at+.5-t.air.clock()))
        start=t.air.clock()
        t.store.finish_segment(q["id"],now=start)
        assert t.store.start_segment(a["id"],start)
        t.air.notify_change("main","playback")
        async with ClientSession() as client:
            async with client.get(origin+"/on-air?ch=main") as r:
                public=await r.json()
            assert public["playing"]["id"]==a["id"] and public["playing"]["is_panel"] is True,public["playing"]
            assert "private production note" not in str(public)
            async with client.get(origin+public["playing"]["audio_url"]) as r:
                public_bytes=await r.read()
                record.update(web_http=r.status,web_bytes=len(public_bytes),web_digest=hashlib.sha256(public_bytes).hexdigest())
            assert record["web_http"]==200 and record["web_digest"]==digest,record
        check=await read_signal()
        record.update(signal={k:v for k,v in check.items() if k not in ("segment","input_revision")})
        save_record()
        assert check["segment"]==a["id"]
        assert check["sound"]==("air" if clear else "none" if version=="before" else "unapproved"),check
        if clear:assert check["frames"]==48000 and max(check["peak_dbfs"])>-40
        async with t.client.ws_connect("/studio/publish?ch=main&output=hls",origin=t.origin) as ws:
            async def publish():
                i=0
                while not ws.closed:
                    event=await ws.receive_json()
                    assert not any(x in str(event) for x in (digest,"private production note","test_announcer.mp3"))
                    await ws.send_bytes(frames[i%len(frames)])
                    i+=1
            sender=asyncio.create_task(publish())
            async def status():
                async with t.client.get("/studio/status?ch=main") as rr:
                    resp=await rr.json()
                    return (resp["transmission"] or {}).get("output")
            try:
                async with asyncio.timeout(14):
                    while not ((live:=await status()) and live["state"]=="live"):
                        if sender.done():sender.result()
                        await asyncio.sleep(.075)
                async with asyncio.timeout(12):
                    while (live:=await status())["frames"]<74:await asyncio.sleep(.05)
                paths=live["playlists"]
                async def fetch(path):
                    async with t.client.get(path) as r:return r.status,await r.read()
                async def get_status(links):
                    return {k:(await fetch(path))[0] for k,path in links.items()}
                # Save only the previously advertised URLs of our two
                # synthetic recordings, to check an ordinary user refresh.
                pending={}
                for k,path in paths.items():
                    code,body=await fetch(path)
                    assert code==200
                    name=next(x.strip() for x in body.decode().splitlines() if x.strip().endswith(".m4s"))
                    pending[k+"-part"]=path.rsplit("/",1)[0]+"/"+name
                pending.update(paths)
                if finished:
                    await asyncio.sleep(max(0,start+8-t.air.clock()))
                    t.store.finish_segment(a["id"],status=SegmentStatus.FINISHED,now=t.air.clock())
                    nxt=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker="host-a",duration=30,
                        audio_file="test_approved.mp3",text="마이크가 돌아왔습니다.",now=t.air.clock())
                    assert t.store.start_segment(nxt["id"],t.air.clock())
                    t.air.notify_change("main","playback")
                    await asyncio.sleep(.45)
                    assert t.air.public_on_air("main")["playing"]["id"]==nxt["id"]
                record["before"]=await get_status(pending)
                assert set(record["before"].values())=={200}
                if not finished:
                    try:await t.air.panel_withdraw(actor="host-a",ask_id=ask["id"])
                    except ValueError:pass
                    else:raise AssertionError("the host must not retract an accepted appearance")
                    assert (await status())["state"]=="live"
                before=time.monotonic()
                answer=await t.air.panel_withdraw(actor="guest-c",ask_id=ask["id"])
                assert answer["state"]=="withdrawn" and answer["retracted_segment"]==a["id"]
                record.update(after=await get_status(pending),state=(await status())["state"],
                    web_after=(await fetch("/voice/test_announcer.mp3"))[0],
                    source_removed=not (app.home/"test_announcer.mp3").exists(),ms=round(1000*(time.monotonic()-before),2))
                frame=(await t.client.get("/studio/status?ch=main"))
                assert frame.status==200
                observed=await frame.json()
                record["video_open"]=bool(observed["publisher"])
                n=observed["transmission"]["accepted"]
                async with asyncio.timeout(5):
                    while True:
                        info=await (await t.client.get("/studio/status?ch=main")).json()
                        if info["transmission"]["accepted"]>n:
                            record["new_frame"]=True
                            break
                        await asyncio.sleep(.08)
                save_record()
                assert record["video_open"] and record["source_removed"] and record["web_after"]==404
                if version=="after":
                    assert record["state"]=="revoked" and set(record["after"].values())=={404},record
                print(kind,record["state"],record["before"],record["after"],record["web_after"],record["new_frame"])
            finally:
                sender.cancel()
                with contextlib.suppress(asyncio.CancelledError):await sender
    finally:
        await app.close()
        await t.asyncTearDown()
        save_record()
async def main():
    if version=="before":make_inputs()
    source=pcm(out/"panel.mp3")
    frames=slides()
    for case in ("current","after_cut"):
        await station(version+"-"+case,source,frames)
asyncio.run(main())
