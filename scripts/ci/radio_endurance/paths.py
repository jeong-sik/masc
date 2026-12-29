"""Start private and public fixtures with a real stage asset and one completed airing."""
from pathlib import Path
import asyncio
from array import array
from itertools import pairwise
import json
import subprocess
import sys
import time
sys.path[:0]=[str(Path.cwd()/d) for d in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from aiohttp.test_utils import TestServer, unused_port
from hub import BroadcastHub
from models import SegmentKind
from public_receiver import SCHEDULE_CHECKED, build_receiver
from web import build_app

async def exercise(out):
    test=MultiChannelWebReceiverTests()
    await test.asyncSetUp()
    servers=[]
    process=None
    hub=BroadcastHub(test.root/"media",clock=lambda:test.air.clock())
    try:
        video=out/"stage.mp4"
        audio=out/"replay.mp3"
        following=out/"following.mp4"
        reference={}
        for target,hz in ((video,750),(audio,500),(following,1000)):
            size="640x360" if target==video else "960x540"
            inputs=["-f","lavfi","-i",f"testsrc2=size={size}:rate=25:duration=60"] if target!=audio else []
            options=["-c:v","libx264","-preset","veryfast","-crf","25","-threads:v","1","-g","50","-movflags","+faststart","-c:a","aac"] if inputs else ["-c:a","libmp3lame"]
            subprocess.run(["ffmpeg","-nostdin","-v","error",*inputs,"-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration={60 if inputs else 15}",*options,str(target)],check=True)
            # Decode from the beginning so MP3 bit reservoir preroll
            # cannot be counted as silence in the reference interval.
            pcm=array("h",subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-i",str(target),"-map","0:a:0","-ar","48000","-ac","1","-t","3","-f","s16le","pipe:1"]))
            frames=pcm[48000:96000]
            frequency=sum(a<=0<b for a,b in pairwise(frames))*48000/len(frames)
            reference[target.name]=frequency
            print("Reference",target.name,len(frames),frequency,min(frames),max(frames),flush=True)
            assert abs(frequency-hz)<=2,(target.name,frequency)
        print("Reference frequencies",reference,flush=True)
        (out/"reference.json").write_text(json.dumps(reference))
        item=hub.vault.register_existing("operator",{"title":"Calibration","file_path":str(video),"duration":60},allow_any_path=True)
        second=hub.vault.register_existing("operator",{"title":"Next picture","file_path":str(following),"duration":60},allow_any_path=True)
        (test.store.audio_dir/"replay_check.mp3").write_bytes(audio.read_bytes())
        when=test.now-95
        entry=test.store.enqueue_segment(kind=SegmentKind.VOICE,duration=15,speaker="host-a",speaker_name="기술팀",
            text="다시듣기 시험 기준음입니다.",title="여기는 지난 방송",programme_key="a"*64,audio_file="replay_check.mp3",now=when)
        assert test.store.start_segment(entry["id"],when)
        test.store.finish_segment(entry["id"],now=when+15)
        port=unused_port()
        origin=f"http://127.0.0.1:{port}"
        begin=time.monotonic()
        test.air.clock=lambda:test.now+time.monotonic()-begin
        hub.stage.cue("operator",{"channel":"main","mode":"video","title":"영상 신호 점검",
            "subtitle":"테스트 패턴과 기준음","visual_asset":item["asset_id"],"duration":60},vault=hub.vault)
        upstream=TestServer(build_app(test.store,test.config,test.search,test.air,allowed_origin=origin,local_only=False,hub=hub))
        await upstream.start_server()
        servers.append(upstream)
        relay=TestServer(build_receiver(origin=origin,port=upstream.port,data=test.data_dir,serve_site=True,clock=test.air.clock),port=port)
        await relay.start_server()
        servers.append(relay)
        await asyncio.wait_for(relay.app[SCHEDULE_CHECKED].wait(),5)
        process=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("paths.cjs"),test.origin,origin,out,second["asset_id"],stdout=asyncio.subprocess.PIPE)
        async with asyncio.timeout(130):
            while line:=await process.stdout.readline():
                print(line.decode().strip(),flush=True)
                if line.strip()==b"NEXT":
                    hub.stage.cue("operator",{"channel":"main","mode":"video","title":"두 번째 영상 신호 점검",
                        "subtitle":"전체 화면 전환","visual_asset":second["asset_id"],"duration":60},vault=hub.vault)
                    test.air.notify_change("main","stage_cue")
            code=await process.wait()
        assert code==0
        assert not test.store.current_segment("main")
        assert not test.store.count_pending_requests()
    finally:
        if process and process.returncode is None:
            process.terminate()
            try: await asyncio.wait_for(process.wait(),6)
            except TimeoutError:
                process.kill()
                await process.wait()
        for server in reversed(servers):await server.close()
        hub.close()
        await test.asyncTearDown()
asyncio.run(exercise(Path(sys.argv[1])))
