"""Real socket and exec with an isolated HTTP station and synthetic speech, no public endpoints."""
import asyncio, hashlib, json, os, shutil, subprocess, sys, tempfile, time
from pathlib import Path
from aiohttp import ClientSession, TCPConnector, web
from aiohttp.test_utils import TestServer, unused_port
version, directory = sys.argv[1:]
os.umask(0o077)
proof = Path(directory)
sys.path[:0]=[str(Path("addons/radio").resolve()),str(Path("addons").resolve())]
from receiver_version import CODE_HEADER, package_headers
from station_breaks import probe_audio_duration

def recording(home):
    title = "시험 방송입니다. 방송을 다시 연결하고 있습니다. 잠시만 기다려 주세요."
    source = proof/"spoken-id.mp3"
    if not source.exists():
        subprocess.run(["espeak-ng","-v","ko","-s","128","-w",str(home/"message.wav"),title], check=True)
        subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-i",str(home/"message.wav"),"-ac","1","-ar","44100",
                        "-c:a","libmp3lame","-b:a","128k",str(source)], check=True)
    body = source.read_bytes()
    name = hashlib.sha256(body).hexdigest()
    (home/"station-breaks").mkdir()
    track = home/"station-breaks"/(name+".mp3")
    track.write_bytes(body)
    seconds=probe_audio_duration("ffmpeg",track)
    assert seconds > 3
    meta={"version":2,"clips":[dict(kind="bumper",title="TEST",notice=title,seconds=seconds,music_after=None,sha256=name)]}
    # The library requires both classes. The negative control is five seconds of
    # silence tagged as the introduction+music class; it must NOT be selected.
    silent=home/"control.mp3"
    subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-f","lavfi","-i","anullsrc=channel_layout=mono:sample_rate=44100",
                    "-t","5","-c:a","libmp3lame","-b:a","128k",str(silent)],check=True)
    checksum=hashlib.sha256(silent.read_bytes()).hexdigest()
    meta["clips"].append(dict(kind="original",title="silence control",notice="Control",music_after=1,
                      sha256=checksum,seconds=probe_audio_duration("ffmpeg",silent)))
    silent.rename(home/"station-breaks"/(checksum+".mp3"))
    (home/"station-breaks.json").write_text(json.dumps(meta,ensure_ascii=False))
    return body, seconds

async def observe(home):
    mp3,seconds=recording(home)
    from receiver_breaks import Reserve
    masters=Reserve.load(home,ffmpeg=shutil.which('ffmpeg'))
    assert len(masters.clips)==2 and masters.audio(next(c for c in masters.clips if c.music_after is None))==mp3
    print("Checked station master",len(mp3),seconds,flush=True)
    packages=home/".radio.published"
    old,new=packages/("a"*64),packages/("c"*64)
    for path in old,new:
        shutil.copytree(Path("addons/radio"),path,ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copyfile("addons/protocol.py",path/"protocol.py")
    with (new/"web.py").open("a")as f:
        f.write("\n# Published successor for the controlled handover.\n")
    start=time.time()-90
    codes=set()
    changed=asyncio.Event()
    offline=True
    async def endpoint(request):
        if code:=request.headers.get(CODE_HEADER):codes.add(code)
        if len(codes)>1:
            changed.set()
            if offline:
                request.transport.close()
                return web.Response()
        return web.json_response(dict(
            station=dict(name="Studio test",timezone="Asia/Seoul",language="ko",mode="live" if offline else "off"),
            selected_channel="main",channels=[dict(id="main",name="Main",frequency="TEST",schedule_mode="scheduled")],
            schedule=[dict(start=start,end=start+600,title="present"),dict(start=start+600,end=start+1200,title="later")]),
            headers=package_headers(new))
    station=web.Application()
    station.router.add_get('/station',endpoint)
    station.router.add_get('/on-air',endpoint)
    async with TestServer(station) as origin:
        port=unused_port()
        proc=await asyncio.create_subprocess_exec(sys.executable,"-B",str(old/"public_receiver.py"),
            "--origin","https://radio.example","--public-port",str(origin.port),"--listen-port",str(port),
            "--data-dir",str(home),"--packages",str(packages),"--ffmpeg",shutil.which("ffmpeg"),
            stdout=asyncio.subprocess.DEVNULL)
        try:
            await asyncio.wait_for(changed.wait(),90)
            tick=time.perf_counter()
            async with ClientSession(connector=TCPConnector(force_close=True),headers={"Host":"radio.example"}) as client:
                async def take(route,headers=None):
                    async with client.get("http://127.0.0.1:"+str(port)+route,headers=headers or {}) as r:
                        body=await r.read()
                        return r.status,r.headers.get("X-Radio-Receiver"),(json.loads(body)if r.content_type=="application/json"else body)
                result=dict(version=version,bytes=len(mp3),seconds=seconds,checks=[],range=None)
                for target in (0,.25,.5,1,2,3):
                    await asyncio.sleep(max(0,tick+target-time.perf_counter()))
                    status,source,state=await take("/station")
                    status2,air_path,data=await take("/on-air")
                    playing=data.get("playing")or{} if isinstance(data,dict) else {}
                    elapsed=round(1000*(time.perf_counter()-tick),1)
                    result["checks"].append(dict(ms=elapsed,schedule=status,path=source,on_air=status2,kind=playing.get("kind")))
                    if status==200:
                        assert state.get("continuity") and len(state["schedule"])==1
                        assert state["schedule"][0]["end"]==start+600 and state["channels"][0]["on_schedule"]
                    if playing and not result["range"]:
                        assert playing["kind"]=="spot" and not playing["music_after"]
                        url=playing["audio_url"]
                        full,src,got=await take(url)
                        short,_,part=await take(url,{"Range":"bytes=1111-3158"})
                        assert full==200 and got==mp3 and short==206 and part==mp3[1111:3159]
                        result.update(first_verified_ms=round(1000*(time.perf_counter()-tick),1),full=full,
                                      range=short,returned=len(part),digest=hashlib.sha256(got).hexdigest())
                offline=False
                restored,via,info=await take("/station")
                assert restored==200 and via=="origin" and info["station"]["mode"]=="off"
                offline=True
                late,via,info=await take("/station")
                assert late==200 and via=="continuity" and info["station"]["mode"]=="off"
                if result["range"]:
                    result["withdrawn"]=(await take(url))[0]
                    assert result["withdrawn"]==404
                result.update(origin_off=restored,confirmed_off=late,code_versions=len(codes))
                (proof/(version+".json")).write_text(json.dumps(result,indent=2))
                print("Receiver",json.dumps(result),flush=True)
                expected=200 if version=="change" else 503
                assert all(c["schedule"]==c["on_air"]==expected for c in result["checks"])
                assert bool(result["range"])==(version=="change")
        finally:
            if proc.returncode is None:proc.terminate()
            await proc.wait()

with tempfile.TemporaryDirectory()as d:
    asyncio.run(observe(Path(d)))
