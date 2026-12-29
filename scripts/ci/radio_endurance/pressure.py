"""One native sender per run. Compare controlled canvas changes using three actual WebKit views."""
import asyncio,hashlib,json,os,subprocess,sys,time
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/part) for part in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
out=Path(sys.argv[1])
async def run():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    node=None
    try:
        tone=t.store.audio_dir/"voice_test01.mp3"
        subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","sine=frequency=500:sample_rate=48000:duration=460",
            "-c:a","libmp3lame","-b:a","96k",str(tone)],check=True)
        mark=hashlib.sha256(tone.read_bytes()).hexdigest()
        path=t.data_dir/"studio-output.toml"
        path.write_text('[channels.main]\nprofile="hd"\naudio="stereo"\napproved_sha256='+json.dumps([mark])+"\n")
        path.chmod(0o600)
        epoch=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-epoch
        start=t.air.clock()
        item=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="기술팀",
            duration=458,title="같은 방송, 다른 수신 경로",text="브라우저 영상 점검입니다.",audio_file=tone.name,now=start)
        assert t.store.start_segment(item["id"],start)
        t.air.notify_change("main","playback")
        node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),t.origin,out)
        assert not await asyncio.wait_for(node.wait(),405)
    finally:
        if node and node.returncode is None:node.terminate();await node.wait()
        await t.asyncTearDown()
asyncio.run(run())
