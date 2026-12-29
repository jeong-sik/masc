"""One browser process per engine, independent private stations for 720p three-view and 1080p solo."""
import asyncio,hashlib,json,os,subprocess,sys,time
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/part) for part in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
import contextlib,re
out=Path(sys.argv[1]);engine=sys.argv[2]
assert engine in ("webkit","firefox","chromium")
out.mkdir()
@contextlib.asynccontextmanager
async def station(profile):
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    try:
        tone=t.store.audio_dir/"voice_test01.mp3"
        subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","sine=frequency=500:sample_rate=48000:duration=460",
            "-c:a","libmp3lame","-b:a","96k",str(tone)],check=True)
        mark=hashlib.sha256(tone.read_bytes()).hexdigest()
        path=t.data_dir/"studio-output.toml"
        path.write_text('[channels.main]\nprofile="'+profile+'"\naudio="stereo"\napproved_sha256='+json.dumps([mark])+"\n")
        path.chmod(0o600)
        epoch=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-epoch
        start=t.air.clock()
        item=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="기술팀",
            duration=458,title="같은 방송, 다른 수신 경로",text="브라우저 영상 점검입니다.",audio_file=tone.name,now=start)
        assert t.store.start_segment(item["id"],start)
        t.air.notify_change("main","playback")
        yield t.origin
    finally:
        await t.asyncTearDown()

async def run():
    async with station("hd") as hd,station("full-hd") as full:
        node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),hd,full,out,engine)
        try:
            code=await asyncio.wait_for(node.wait(),405)
        finally:
            if node.returncode is None:node.terminate();await node.wait()
    assert code==0
    evidence=[]
    for name in ["booth","rain","tide","vinyl"]:
        files=[out/"hd"/(mode+"-"+name+".jpg") for mode in ("control","read")]
        cmd=["ffmpeg","-nostdin","-hide_banner","-loglevel","info","-threads","1","-i",str(files[0]),
             "-threads","1","-i",str(files[1]),"-filter_complex_threads","1","-filter_complex","[0:v][1:v]ssim",
             "-an","-f","null","-"]
        result=subprocess.run(cmd,capture_output=True,text=True,check=True,timeout=22)
        (out/(name+"-quality.txt")).write_text(result.stderr)
        ssim=float(re.findall(r"\bAll:([0-9.]+)",result.stderr)[-1])
        shas=[hashlib.sha256(f.read_bytes()).hexdigest() for f in files]
        evidence.append(dict(scene=name,sha256=shas,identical=shas[0]==shas[1],ssim=ssim))
    (out/"quality.json").write_text(json.dumps(evidence,indent=2,allow_nan=False))
    print("compared",engine,evidence,flush=True)
asyncio.run(run())
