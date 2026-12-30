"""Original, two-voice station-to-HLS rehearsal. Build no video outside the sending console."""
import asyncio,hashlib,json,math,os,subprocess,sys,time
from pathlib import Path
import aiohttp
import numpy as np
root=Path.cwd()
sys.path[:0]=[str(root/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus
out=Path(sys.argv[1])
model=out.parent/"model"
program=[
 ("F2","유진","start","비가 그친 뒤","여기는 마스크 라디오입니다. 오늘 밤, 비가 그친 거리를 잠깐 같이 걸어 볼까요? 골목 끝에서 막차가 출발합니다."),
 ("M2","지호","rain","막차의 뒷모습","빨간 불빛 두 개가 점점 멀어지네요. 이상하죠. 버스가 떠나고 나서야, 처마 끝에 남은 빗방울 소리가 들려요."),
 ("F2","유진","booth","창문 너머의 불빛","저는 저기, 불이 켜진 빵집이 먼저 보여요. 우리에겐 하루의 끝인데, 저 안에서는 벌써 내일 아침을 굽고 있네요."),
 ("M2","지호","tide","가장 이른 아침","그러고 보니 첫차를 타는 사람보다, 첫차를 기다리는 빵이 먼저 깨어 있군요. 내일은 조금 일찍 나와 봐야겠어요."),
 ("F2","유진","booth","오늘의 마지막 인사","오늘도 수고 많으셨습니다. 지금까지 마스크 라디오, 보이는 라디오 시험 방송이었습니다. 편안한 밤 보내세요."),
]
dialogue=os.environ.get("PROBE")=="radio-dialogue"
extended=os.environ.get("PROBE")=="radio-feature" or dialogue
if extended:
    import feature
    if dialogue:
        import discussion
        feature.turns=discussion.turns
    program=feature.turns

def media(*args,content=None):
    return subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1",*args],input=content)
def decode(path,ch=1):
    return np.frombuffer(media("-i",str(path),"-map","0:a:0","-ac",str(ch),"-ar","48000","-f","s16le","pipe:1"),dtype="<i2")
def render(audio):
    lines=[];start=0
    if dialogue:
        clips=discussion.load_airfiles(out)
        assert len(clips)==len(program)
    for i,(style,name,scene,title,words) in enumerate(program):
        then=time.monotonic()
        file=audio/f"evening_{i:02d}.mp3"
        if dialogue:
            record,mp3=clips[i]
            file.write_bytes(mp3)
            file.chmod(0o600)
            samples=decode(file)
            assert len(samples)==record["samples"]
            assert np.max(np.abs(samples))>1024
            spacing={"unchanged_recording":True}
            duration=len(samples)/48000
            line=dict(index=i,spacing=spacing,style=style,speaker=name,title=title,scene=scene,text=words,
                start=start,seconds=duration,file=file.name,sha256=record["sha256"],desk_recording=i)
            line["slot"]=math.ceil(duration*30)/30
            start+=line["slot"]
            print(line,flush=True)
        else:
            cli=[sys.executable,"-B","addons/radio/say_live.py","--model",str(model),"--style",style,"--threads","2","--lang","ko"]
            scan=json.loads(subprocess.check_output(cli+["--check"],input=words.encode(),timeout=60))
            assert not scan["refused"],scan
            wav=subprocess.check_output(cli,input=words.encode(),timeout=90)
            delay=(1300 if extended else 900) if i==0 else 125
            pause=2.99 if extended and i==4 else .10
            filters=f"highpass=f=75,loudnorm=I=-23:TP=-2:LRA=7,aresample=48000,adelay={delay}:all=1,apad=pad_dur={pause},asetpts=N/SR/TB"
            spacing={}
            if extended:
                mono=media("-i","pipe:0","-af","highpass=f=75,loudnorm=I=-23:TP=-2:LRA=7,aresample=48000",
                    "-ac","1","-ar","48000","-f","s16le","pipe:1",content=wav)
                pcm=np.frombuffer(mono,dtype="<i2")
                hot=np.flatnonzero(np.abs(pcm.astype(np.int32))>=33)
                assert hot.size>4800
                first,last=int(hot[0]),int(hot[-1])+1
                before=(1400 if i==0 else 440)*48
                after=(2540 if i==4 else 650 if i==len(program)-1 else 170)*48
                a=max(0,first-before);b=min(len(pcm),last+after)
                quiet=np.r_[pcm[:a],pcm[b:]]
                spacing=dict(leading=before,trailing=after,trimmed_samples=len(quiet),
                    max_removed=int(np.max(np.abs(quiet.astype(np.int32)),initial=0)))
                assert spacing["max_removed"]<33
                raw=np.pad(pcm[a:b],(before-(first-a),after-(b-last))).astype("<i2")
                media("-f","s16le","-ac","1","-ar","48000","-i","pipe:0","-c:a","libmp3lame","-b:a","160k",str(file),
                    content=raw.tobytes())
            else:
                media("-i","pipe:0","-af",filters,"-ac","1","-ar","48000","-c:a","libmp3lame","-b:a","160k",str(file),content=wav)
            raw=decode(file)
            duration=len(raw)/48000
            assert duration>4 and np.max(np.abs(raw))>1024
            line=dict(index=i,spacing=spacing,style=style,speaker=name,title=title,scene=scene,text=words,start=start,seconds=duration,
                file=file.name,sha256=hashlib.sha256(file.read_bytes()).hexdigest(),synthesis_seconds=round(time.monotonic()-then,3))
            line["slot"]=math.ceil(duration*30)/30
            start+=line["slot"]
            print(line,flush=True)
        lines.append(line)
    (out/"script.json").write_text(json.dumps(lines,ensure_ascii=False,indent=2))
    return lines,math.ceil(start+.35)
def compare(lines,audio,preset):
    folder=out/"recording"
    recorded=decode(folder/"tv.mp4",2)
    signal=decode(folder/"radio.m4a",2)
    assert len(recorded)==len(signal) and np.array_equal(recorded,signal)
    clip=recorded.reshape(-1,2).astype(np.float32).mean(axis=1).astype(np.float64)
    observations=[]
    for line in lines:
        master=decode(audio/line["file"]).astype(np.float64)
        # Match the whole spoken turn, not just a marker. Limit search to
        # two seconds near its playout time. FFT gives the dot products.
        expected=int(line["start"]*48000)
        # The very first turn includes a silent roll-in. HLS can begin
        # after its first samples. Search both signs of lag, then compare
        # only bytes actually received and check every omitted sample.
        start=expected-96000
        part=np.pad(clip[max(0,start):expected+len(master)+96000],(max(0,-start),0))
        size=1<<(len(master)+len(part)-1).bit_length()
        dots=np.fft.irfft(np.fft.rfft(part,n=size)*np.conj(np.fft.rfft(master,n=size)),n=size)
        overlap=min(len(master),len(part))
        lag=int(np.argmax(dots[:len(part)-int(overlap*.88)]))
        left=max(0,-start-lag)
        heard=part[lag+left:lag+len(master)]
        ref=master[left:left+len(heard)]
        lost=np.r_[master[:left],master[left+len(heard):]]
        missing_peak=int(np.max(np.abs(lost),initial=0))
        score=float(np.dot(heard,ref)/np.sqrt(np.dot(heard,heard)*np.dot(ref,ref)))
        observations.append(dict(title=line["title"],at=round((start+lag)/48000,4),correlation=round(score,6),
            fraction=round(len(heard)/len(master),6),omitted_peak=missing_peak,missing_samples=len(lost)))
    result=dict(matching_pcm=len(recorded),voice_waveforms=observations)
    print(result,flush=True)
    (out/"received.json").write_text(json.dumps(result,ensure_ascii=False,indent=2))
    assert all(row["correlation"]>.92 and row["fraction"]>.96 and row["omitted_peak"]==0 for row in observations)
    report=json.loads((folder/"measurement.json").read_text())
    assert not report["tv"]["intervals_s"]["black"] and not report["tv"]["intervals_s"]["freeze"]
    for i,x in enumerate(observations):
        media("-ss",str(x["at"]+min(2,lines[i]["seconds"]*.56)),"-i",str(folder/"tv.mp4"),"-frames:v","1","-threads","1","-vf","scale=960:540",str(out/f"received-{i}.png"))
async def exercise():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    console=recorder=upstream=relay=sink=None
    routes=[]
    air_times=[]
    try:
        audio=t.store.audio_dir
        turns,length=await asyncio.to_thread(render,audio)
        private=t.data_dir/"studio-output.toml"
        if not dialogue:
            pins=[line["sha256"] for line in turns]
            private.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)+"\n")
            private.chmod(0o600)
        cfg=t.data_dir/"station.toml"
        text=cfg.read_text()
        for src,dest in (("Receiver Test FM","MASC Radio"),("Multi-channel receiver tests","보이는 라디오 · 기술 시험 방송"),
                         ("Main Stream","첫차보다 먼저"),("Main All Day","안 뛰어도 되는 십오 분" if dialogue else "방송실의 두 사람" if extended else "새벽 산책"),("DJ Alpha","유진"),("DJ Beta","지호")):
            text=text.replace(src,dest)
        if dialogue:text=text.replace("Guest Charlie","지호").replace('host-b = "지호"', 'host-b = "예비 진행자"')
        cfg.write_text(text)
        t.config.reload_strict()
        if dialogue: ids=discussion.prepare(t,turns,private,out)
        epoch=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-epoch
        options=[]
        if extended:
            from radio_output_browser import TestServer,unused_port,build_app,build_receiver,SCHEDULE_CHECKED
            port=unused_port()
            origin=f"http://127.0.0.1:{port}"
            upstream=TestServer(build_app(t.store,t.config,t.search,t.air,allowed_origin=origin,local_only=False))
            await upstream.start_server()
            relay=TestServer(build_receiver(origin=origin,port=upstream.port,data=t.data_dir,
                serve_site=True,clock=t.air.clock),port=port)
            # Chromium loads worklet modules outside page routing.
            # Serve this single passive measurement module in the test app.
            from aiohttp import web
            @web.middleware
            async def measurement(request,handler):
                if request.method=="GET" and request.path=="/measurement-tap.js":
                    return web.Response(body=Path(__file__).with_name("listen.js").read_bytes(),
                        content_type="application/javascript")
                return await handler(request)
            relay.app.middlewares.insert(0,measurement)
            await relay.start_server()
            await asyncio.wait_for(relay.app[SCHEDULE_CHECKED].wait(),5)
            options=[origin]
        console=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),t.origin,out,str(len(turns)),*options,
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
        async def expect(reply):
            actual=(await asyncio.wait_for(console.stdout.readline(),30)).decode().strip()
            assert actual==reply,(actual,reply)
        async def send(name):
            console.stdin.write((name+"\n").encode())
            await console.stdin.drain()
        await expect("ready")
        if extended:
            assert os.environ["PULSE_SINK"]=="masc_listener"
            with (out/"sink.pcm").open("wb") as fd:
                sink=await asyncio.create_subprocess_exec("parec","--raw","--device=masc_listener.monitor",
                    "--format=s16le","--channels=1","--rate=48000","--latency-msec=30",stdout=fd)
            ready=time.monotonic()
            while (out/"sink.pcm").stat().st_size<48000:
                assert sink.returncode is None and time.monotonic()-ready<9
                await asyncio.sleep(.1)
        data=[]
        async with aiohttp.ClientSession() as client:
            async def sample():
                async with client.get(t.origin+"/studio/status?ch=main") as r:
                    info=await r.json()
                    snapshot=info["transmission"]
                    snapshot["output"].pop("playlists",None)
                    data.append(dict(at=t.air.clock()-t.now,programme=info["programme"],delivery=snapshot))
                    (out/"snapshots.json").write_text(json.dumps(data,ensure_ascii=False,indent=2))
                    return snapshot
            base=time.monotonic()
            for line in turns:
                due=base+line["start"]
                await asyncio.sleep(max(0,due-time.monotonic()))
                when=t.air.clock()
                current=t.store.current_segment("main")
                if current:
                    t.store.finish_segment(current["id"],status=SegmentStatus.FINISHED,now=when)
                if dialogue:
                    segment=t.store.get_segment(ids[line["index"]])
                    assert segment["status"]==SegmentStatus.QUEUED
                    if segment["is_panel"]:assert t.store.reply_origin_current(segment["id"],when,starting=True)
                else:
                    segment=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="station",
                        speaker_name=line["speaker"],title=line["title"],text=line["text"],duration=line["slot"]+(6 if line==turns[-1] else 0),
                        audio_file=line["file"],now=when)
                assert t.store.start_segment(segment["id"],when)
                slot=t.air.public_on_air("main",observe=True)["playing"]
                assert slot and slot["id"]==segment["id"] and slot["speaker"]==line["speaker"]
                if dialogue:assert slot["is_panel"]==bool(line["index"]%2)
                air_times.append(dict(at=round(time.time()*1000),id=segment["id"],title=line["title"],speaker=line["speaker"],is_panel=slot["is_panel"]))
                (out/"onair.json").write_text(json.dumps(air_times,ensure_ascii=False,indent=2))
                t.air.notify_change("main","segment_start")
                await send(line["scene"])
                await expect(line["scene"])
                if not recorder:
                    recorder=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py","--port",str(t.port),
                        "--channel","main","--seconds",str(length),"--out",out/"recording")
                    if extended:
                        routes=[asyncio.create_task(feature.receive(out,t.port,length,k)) for k in ("srt","rtmp")]
                await asyncio.sleep(.45)
                if sink and line["index"] in (0,len(turns)//2,len(turns)-1):
                    clients=await asyncio.to_thread(subprocess.check_output,["pactl","list","short","sink-inputs"])
                    (out/("devices-"+str(line["index"])+".txt")).write_bytes(clients)
                s=await sample()
                assert s["output"]["state"]=="live" and s["output"]["sound"]=="air",s
            assert await asyncio.wait_for(recorder.wait(),max(length*2,110))==0
            if routes:await asyncio.gather(*routes)
            s=await sample()
            if sink:
                assert sink.returncode is None
                sink.terminate()
                terminated=await asyncio.wait_for(sink.wait(),5)
                (out/"tap-exit.txt").write_text(str(terminated)+"\n")
                print('monitor recorder stopped on request',terminated,flush=True)
            await send("finish")
            assert await asyncio.wait_for(console.wait(),32)==0
            assert s["output"]["slate_frames"]==0,s
        await asyncio.to_thread(compare,turns,audio,length)
        if extended:
            import edition
            await asyncio.to_thread(edition.listener,out)
            import outside
            await asyncio.to_thread(outside.compare,out)
            await asyncio.to_thread(feature.verify,out)
            await asyncio.to_thread(edition.captions,out)
            mobile=feature.read(out/"mobile.json")
            assert mobile["selected"]==len(turns),mobile["turns"]
            assert not mobile["programmeGaps"],mobile["programmeGaps"]
            if dialogue:
                starts=mobile["traced"]
                assert len(starts)==len(turns)
                assert [r["scriptIndex"] for r in starts]==list(range(len(turns)))
                for i,r in enumerate(starts):
                    assert r["observed"]["sha256"]==turns[i]["sha256"],r
                    assert r["samples"]>0 and r["samples"]==r["observed"]["samples"]
                    assert r["hz"]==r["observed"]["hz"]
                    assert r["endedAt"]>r["audio"],r
                    print("decoder",i,r["samples"],r["hz"],r["seconds"],r["legacy"],r["endedAt"]-r["audio"])
            monitor=feature.read(out/"output-comparison.json")["summary"]
            assert monitor["count"]>len(turns) and monitor["scores_above_094"]==monitor["count"],monitor
    finally:
        if routes:
            for job in routes:job.cancel()
            await asyncio.gather(*routes,return_exceptions=True)
        for proc in [sink,recorder,console]:
            if proc is not None and proc.returncode is None:
                proc.terminate()
                try:await asyncio.wait_for(proc.wait(),4)
                except TimeoutError:proc.kill();await proc.wait()
        if relay:await relay.close()
        if upstream:await upstream.close()
        await t.asyncTearDown()
asyncio.run(exercise())
