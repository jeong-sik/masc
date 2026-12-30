"""Measure visible programme credits at the public loopback receiver."""
import asyncio,json,os,sys,time
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import calibration,TestServer,unused_port,build_app,build_receiver,SCHEDULE_CHECKED
from models import SegmentKind,SegmentStatus
out=Path(sys.argv[1])
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    upstream=relay=browser=None
    try:
        cfg=t.data_dir/"station.toml"
        cfg.write_text(cfg.read_text().replace("Receiver Test FM","MASC Radio")
            .replace("Main Stream","라디오").replace('  end_hour = 24','''  end_hour = 12
  title = "오전 방송"
  host = "host-b"

  [[channels.shows]]
  start_hour = 12
  end_hour = 24''').replace("Main All Day","오늘의 스튜디오"))
        t.config.reload_strict()
        filename="test_cast.mp3"
        calibration(t.store.audio_dir/filename,1000)
        def speak(name,who="host-a"):
            old=t.store.current_segment("main")
            if old:
                t.now+=5
                t.store.finish_segment(old['id'],status=SegmentStatus.FINISHED,now=t.now)
            row=t.store.enqueue_segment(kind=SegmentKind.VOICE,speaker=who,speaker_name=name,
                duration=60,now=t.now,audio_file=filename,title="지금은 보이는 라디오",
                text="여기는 MASC 라디오입니다. 출연자 표시와 화면 배치를 확인하고 있습니다.")
            assert t.store.start_segment(row["id"],t.now)
            t.air.notify_change("main","playback")
        speak("기술팀")
        port=unused_port()
        origin=f"http://127.0.0.1:{port}"
        upstream=TestServer(build_app(t.store,t.config,t.search,t.air,allowed_origin=origin,local_only=False))
        await upstream.start_server()
        relay=TestServer(build_receiver(origin=origin,port=upstream.port,data=t.data_dir,
            serve_site=True,clock=t.air.clock),port=port)
        await relay.start_server()
        await asyncio.wait_for(relay.app[SCHEDULE_CHECKED].wait(),5)
        browser=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,origin,
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
        async def command(cmd,**q):
            browser.stdin.write((json.dumps(dict(cmd=cmd,at=round(time.time()*1000),**q))+"\n").encode())
            await browser.stdin.drain()
            print("requested",cmd,q,flush=True)
            got=(await asyncio.wait_for(browser.stdout.readline(),130)).decode().strip()
            assert got=="ok",(got,cmd)
        await command("open",name="기술팀",size=4)
        for n,(who,name) in enumerate([("host-a","DJ Alpha"),("host-a","서울현장"),
            ("host-a","야간편성특집공개방송현장기술지원팀조정실오디오담당자"),
            ("host-a","DJ Alpha")]):
            speak(name,who)
            await command("voice",name=name,size=[4,5,6,6][n],step=n+1)
        await command("switch")
        browser.stdin.close()
        assert await asyncio.wait_for(browser.wait(),20)==0
    finally:
        if browser and browser.returncode is None:
            browser.terminate()
            await browser.wait()
        if relay:await relay.close()
        if upstream:await upstream.close()
        await t.asyncTearDown()
asyncio.run(main())
