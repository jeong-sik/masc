"""Change only an approval list, then cross a real console presentation cut."""
from pathlib import Path
import asyncio, json, sys, subprocess, hashlib
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus
out=Path(sys.argv[1])
async def exercise(t):
    source=t.store.audio_dir/"input_cut.mp3"
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","sine=frequency=990:sample_rate=48000:duration=30",
                  "-c:a","libmp3lame","-b:a","64k",str(source)],check=True)
    sha=hashlib.sha256(source.read_bytes()).hexdigest()
    grant=t.data_dir/"studio-output.toml"
    def allow(code=sha):
        grant.write_text('[channels.main]\nprofile="hd"\naudio="stereo"\napproved_sha256=["'+code+'"]\n')
        grant.chmod(0o600)
    allow()
    def new(start,title):
        if old:=t.store.current_segment("main"):
            t.store.finish_segment(old["id"],status=SegmentStatus.FINISHED,now=start)
        t.now=start
        seg=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker="host-a",duration=30,channel="main",title=title,
            text="synthetic fixture",audio_file=source.name,now=t.now)
        assert t.store.start_segment(seg["id"],start)
        t.air.notify_change("main","playback")
    station=t.now
    first=station
    node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),t.origin,out,
         stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    try:
        async with asyncio.timeout(160):
            while line:=await node.stdout.readline():
                cmd=line.decode().strip()
                if cmd=="next":
                    allow()
                    first=t.now+31
                    new(first,"수신 시험")
                    t.now=first+2
                elif cmd=="revoke":allow("f"*64)
                elif cmd=="restore":allow()
                elif cmd=="cut":t.now=first+29.40
                elif cmd=="another":new(first+30,"다음 순서")
                elif cmd=="done":break
                else:raise ValueError(cmd)
                print("at",cmd,t.now-station,flush=True)
                node.stdin.write(line)
                await node.stdin.drain()
            node.stdin.close()
            assert await node.wait()==0
    finally:
        if node.returncode is None:node.kill();await node.wait()

async def main():
    s=MultiChannelWebReceiverTests()
    await s.asyncSetUp()
    try:await exercise(s)
    finally:await s.asyncTearDown()
asyncio.run(main())
