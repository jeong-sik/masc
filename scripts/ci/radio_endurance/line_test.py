"""Check late joins, a changed grant, a busy decoder, abnormal exit and a hung decoder on a test station."""
from pathlib import Path
import asyncio, json, sys, subprocess, hashlib, time, os
from unittest.mock import patch
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind

out=Path(sys.argv[1])
out.mkdir(exist_ok=True)
events=[]
def save():
    (out/"server.json").write_text(json.dumps(events,indent=2,ensure_ascii=False)+"\n")
async def exercise(t):
    item=t.store.audio_dir/"input_long.mp3"
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i",
        r"aevalsrc=if(lt(t\,1800)\,0\,0.1*sin(2*PI*900*t)):s=48000:d=1820",
        "-c:a","libmp3lame","-b:a","64k",str(item)],check=True)
    sha=hashlib.sha256(item.read_bytes()).hexdigest()
    assert 14*1000*1000<item.stat().st_size<16*1024*1024
    mark=t.now
    seg=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker="host-a",duration=1820,channel="main",title="30분 뒤의 송출 점검",
        text="private test",audio_file=item.name,now=mark)
    assert t.store.start_segment(seg["id"],mark)
    t.now=mark+1805.125
    t.air.notify_change("main","playback")
    permission=t.data_dir/"studio-output.toml"
    def grant(value):
        permission.write_text('[channels.main]\nprofile="hd"\naudio="stereo"\napproved_sha256=["'+value+'"]\n')
        permission.chmod(0o600)
    grant(sha)
    events.append(dict(at="opened",source=sha,bytes=item.stat().st_size,seconds=1820,offset=t.now-mark))
    save()
    real=asyncio.create_subprocess_exec
    mode="actual"
    decoders=[]
    async def start(program,*args,**kwargs):
        if "pipe:0" not in args or "mp3" not in args:
            return await real(program,*args,**kwargs)
        if mode=="timeout":
            replacement=(sys.executable,"-c","import time; time.sleep(45)")
        elif mode=="broken":
            replacement=(sys.executable,"-c","raise SystemExit(17)")
        else:replacement=(program,*args)
        p=await real(*replacement,**kwargs)
        decoders.append((mode,p))
        return p
    node=await real("node",Path(__file__).with_suffix(".cjs"),t.origin,out,stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    try:
        with patch("asyncio.create_subprocess_exec",start):
            async with asyncio.timeout(90):
                while line:=await node.stdout.readline():
                    action=line.decode().strip()
                    if action=="switch":grant("9"*64)
                    elif action=="grant":grant(sha)
                    elif action in ("timeout","broken","actual"):mode=action
                    elif action=="early":t.now=mark+17.5
                    elif action=="done":break
                    else:raise ValueError(action)
                    events.append(dict(at=action,spawned=len(decoders),codes=[v.returncode for _,v in decoders]))
                    save()
                    node.stdin.write((action+"\n").encode())
                    await node.stdin.drain()
                node.stdin.close()
                assert await node.wait()==0
        receipt=[dict(mode=state,code=p.returncode) for state,p in decoders]
        assert t.store.current_segment("main")["id"]==seg["id"]
        events.append(dict(at="end",children=receipt,playout_unchanged=True))
        save()
        print("closed",receipt,flush=True)
        assert all(p.returncode is not None for _,p in decoders)
        assert any(v["mode"]=="broken" and v["code"]==17 for v in receipt)
        assert any(v["mode"]=="timeout" and v["code"]==-9 for v in receipt)
    finally:
        if node.returncode is None:
            node.kill();await node.wait()
        for _,p in decoders:
            if p.returncode is None:
                p.kill();await p.wait()
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    try:await exercise(t)
    finally:await t.asyncTearDown()
asyncio.run(main())
