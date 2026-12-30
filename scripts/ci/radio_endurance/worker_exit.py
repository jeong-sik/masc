"""Verify original worker and recovery paths using the product's own player and station."""
import asyncio,hashlib,json,math,os,sys,subprocess,time
from array import array
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
out=Path(sys.argv[1])

def decode(p):
    tool=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1","-i",p]
    description=json.loads(subprocess.check_output(["ffprobe","-v","error","-count_frames","-show_entries",
        "stream=codec_name,width,height,channels,nb_read_frames,sample_rate","-of","json",p]))
    data=subprocess.check_output([*tool,"-map","0:a:0","-ac","2","-ar","48000","-f","s16le","pipe:1"])
    section=data[4*12000:4*60000]
    assert len(section)==4*48000
    hits=[]
    for ch in [0,1]:
        y=array("h",section)[ch::2]
        rms=math.sqrt(sum(x*x for x in y)/len(y))
        hz=sum(a<=0<b for a,b in zip(y,y[1:]))
        assert abs(hz-500)<=2 and rms>500
        hits.append([hz,round(rms,2)])
    video=[s for s in description["streams"] if s["codec_name"]=="h264"]
    if p.name.endswith("-tv.mp4"):
        assert len(video)==1 and video[0]["width"]==1920 and video[0]["height"]==1080 and int(video[0]["nb_read_frames"])==60
    else:assert not video
    return dict(sha=hashlib.sha256(p.read_bytes()).hexdigest(),central=hashlib.sha256(section).hexdigest(),
       signal=hits,samples=len(data)//2,streams=description["streams"])
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    try:
        recording=t.store.audio_dir/"test_worker.mp3"
        subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-f","lavfi","-i",
            "sine=frequency=500:sample_rate=48000:duration=220","-c:a","libmp3lame","-b:a","128k",recording],check=True)
        permissions=t.data_dir/"studio-output.toml"
        permissions.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+
                json.dumps([hashlib.sha256(recording.read_bytes()).hexdigest()])+"\n")
        permissions.chmod(0o600)
        start=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-start
        row=t.store.enqueue_segment(channel="main",speaker="host-a",speaker_name="시험실",kind=SegmentKind.VOICE,
                duration=220,title="작업 전환 확인 · 500 Hz",text="영상 송출 점검 신호입니다.",audio_file=recording.name,now=t.air.clock())
        assert t.store.start_segment(row["id"],t.air.clock())
        t.air.notify_change("main","playback")
        browser=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),t.origin,out)
        try:
            assert await asyncio.wait_for(browser.wait(),190)==0
        finally:
            if browser.returncode is None:
                browser.terminate()
                await browser.wait()
    finally:
        await t.asyncTearDown()
    report=json.loads((out/"browser.json").read_text())
    assert len(report)==9
    clips={}
    for r in report:
        if r["name"]=="cancel":continue
        pair=clips[r["name"]]={k:decode(out/(r["name"]+"-"+k+".mp4")) for k in ("radio","tv")}
        assert pair["tv"]["central"]==pair["radio"]["central"]
    result=dict(source=os.environ["SOURCE"],clips=clips)
    (out/"readback.json").write_text(json.dumps(result,indent=2)+"\n")
    print("received",len(clips),"pairs",flush=True)
asyncio.run(main())
