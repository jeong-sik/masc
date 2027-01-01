"""Keep the relay alive while closing only the disposable origin's HTTP listener."""
import asyncio,hashlib,json,statistics,subprocess,sys,time
from pathlib import Path
import os,math,shutil,signal,struct,tempfile
from array import array
from itertools import pairwise
import aiohttp
from aiohttp.test_utils import TestServer,unused_port
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from receiver_breaks import Reserve
from public_receiver import BREAKS_CHECKED,SCHEDULE_CHECKED,build_receiver
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind,SegmentStatus
from web import build_app
out=Path(sys.argv[1])
def prepare(hz,length):
    target=Path(out.parent)/f"test_{hz}_{length}.mp3"
    if target.exists():return target.read_bytes()
    subprocess.run(["ffmpeg","-nostdin","-v","error","-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration={length}","-c:a","libmp3lame","-b:a","96k",str(target)],check=True)
    return target.read_bytes()
def inspect(payload):
    raw=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-f","mp3","-i","pipe:0","-t","3","-ar","48000","-ac","1","-f","s16le","pipe:1"],input=payload)
    window=array("h",raw)[48000:96000]
    return sum(x<=0<y for x,y in pairwise(window))
def hexsum(payload):
    return hashlib.sha256(payload).hexdigest()
async def trial(node,index,length):
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    relay=app=None
    try:
        port,station_port=unused_port(),unused_port()
        origin=f"http://127.0.0.1:{port}"
        first,second=prepare(600,98),prepare(1520,98)
        home=t.data_dir
        (home/"station-breaks").mkdir(exist_ok=True,mode=0o700)
        ids=[]
        for n,(hz,d) in enumerate(zip([910,1080,1270],[9.634,10.726,8.844],strict=True),1):
            raw=prepare(hz,d)
            sha=hexsum(raw)
            (home/"station-breaks"/(sha+".mp3")).write_bytes(raw)
            ids.append(dict(title=f"방송국 시험 안내 {n}",notice=f"지금은 {n}번 신호입니다.",sha256=sha,seconds=d,kind="bumper"))
        # The loader requires both inventory classes. Keep a separate
        # calibration file on cinema, never eligible for the main relay.
        other=dict(title="별도 채널 신호",notice="시네마 채널 신호입니다.",sha256=hexsum(second),
                   seconds=98,kind="original",channels=["cinema"],music_after=5)
        (home/"station-breaks"/(hexsum(second)+".mp3")).write_bytes(second)
        (home/"station-breaks.json").write_text(json.dumps(dict(version=2,clips=[*ids,other])))
        await asyncio.to_thread(Reserve.load,home)
        mark_at=time.monotonic()
        t.air.clock=lambda:t.now+time.monotonic()-mark_at
        async def station(payload,hz,title):
            at=t.air.clock()
            existing=t.store.current_segment("main")
            if existing:t.store.finish_segment(existing["id"],status=SegmentStatus.SKIPPED,now=at)
            name=f"test_{hz}.mp3"
            (t.store.audio_dir/name).write_bytes(payload)
            entry=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="기술팀",
                title=title,text="원본 방송국 재연결 점검입니다.",duration=98,audio_file=name,now=at)
            assert t.store.start_segment(entry["id"],at)
            service=TestServer(build_app(t.store,t.config,t.search,t.air,allowed_origin=origin,local_only=False),port=station_port)
            await service.start_server()
            return service
        app=await station(first,600,"원본 첫 신호")
        relay=TestServer(build_receiver(origin=origin,port=station_port,data=home,clock=t.air.clock,serve_site=True),port=port)
        await relay.start_server()
        for k in (SCHEDULE_CHECKED,BREAKS_CHECKED):await asyncio.wait_for(relay.app[k].wait(),10)
        async def expect(mark):
            tag=(await asyncio.wait_for(node.stdout.readline(),110)).decode().strip()
            assert tag==mark,(index,mark,tag)
        async def send(mark):
            node.stdin.write((mark+"\n").encode())
            await node.stdin.drain()
        with tempfile.NamedTemporaryFile("wb",dir=out.parent)as tmp:
            tap=await asyncio.create_subprocess_exec("parec","--raw","--device=speaker.monitor","--rate=48000","--channels=1","--format=s16le","--latency-msec=20",stdout=tmp)
            try:
                await send(f"{index} {length} {origin}")
                await expect("on")
                await asyncio.wait_for(app.close(),6)
                app=None
                await send(f"down {time.time()*1000}")
                await expect("heard")
                app=await station(second,1520,"복귀 신호")
                await send(f"up {time.time()*1000}")
                await expect("done")
            finally:
                if tap.returncode is None:tap.terminate()
                await asyncio.wait_for(tap.wait(),10)
            tmp.flush()
            sample=await asyncio.to_thread(analyse,tmp.name,index)
            (out/f"{index}-pcm.json").write_text(json.dumps(sample))
            print("Observed "+json.dumps(sample["summary"]),flush=True)
            assert set(sample['carrier'])=={600,910,1080,1270,1520},sample['carrier']
            assert sample['summary']['active_s']>50,sample['summary']
        assert not t.store.count_pending_requests()
    finally:
        if relay:await relay.close()
        if app:await app.close()
        await t.asyncTearDown()
def analyse(path,index):
    rate=48000
    raw=array("h",Path(path).read_bytes())
    # Classify independent engineering signals in 10 ms bins. The player
    # can speed a clip up slightly. Reject ambiguous transition bins.
    hz=(600,910,1080,1270,1520)
    window=rate//100
    spans=[]
    trace=[]
    for begin in range(0,len(raw)-window+1,window):
        a=raw[begin:begin+window]
        rms=math.sqrt(sum(x*x for x in a)/window)/32768
        db=20*math.log10(max(rms,0.000001))
        # A zero-crossing estimator using the distance across many cycles.
        n=[i for i in range(1,window)if a[i-1]<=0<a[i]]
        freq=rate*(len(n)-1)/(n[-1]-n[0]) if len(n)>1 else 0
        carrier=next((f for f in hz if f*.956<=freq<=f*1.094),-1)if db>=-55 else 0
        if not spans or spans[-1][0]!=carrier:spans.append([carrier,begin//window,0])
        spans[-1][2]+=1
        trace.append([round(db,1),round(freq)])
    groups=[p for p in spans if p[0] in hz and p[2]>=6]
    first=next((p[1] for p in groups if p[0]==600),0)
    last=max((p[1]+p[2]for p in groups if p[0]==1520),default=len(trace))
    middle=[p for p in spans if first<=p[1]<last]
    quarters=[p[2]*10 for p in middle if not p[0]]
    res=dict(index=index,from_ms=first*10,to_ms=last*10,measured_s=(last-first)/100,
      active_s=round(sum(v[2] for v in middle if v[0]>0)/100,2),low_ms=sum(quarters),max_ms=max(quarters,default=0),
      low_100ms=sum(n>=100 for n in quarters),bins_ms=10,
      tones=[p[0]for p in groups if p[2]>=20])
    return dict(summary=res,carrier=sorted(set(p[0]for p in groups)),spans=spans,rmsdb_hz=trace)
async def main():
    node=await asyncio.create_subprocess_exec("node",Path(__file__).with_suffix(".cjs"),out,stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    app=Path("addons/radio/site/app.js")
    assert (out/"affected.txt").read_text().strip()==app.as_posix()
    previous=(out.parent/"parent"/"app.js").read_bytes()
    changed=app.read_bytes()
    (out/'scripts.json').write_text(json.dumps({'parent':hexsum(previous),'change':hexsum(changed)}))
    try:
        for n,key in enumerate(("parent","change","change","parent","change","parent","parent","change")):
            app.write_bytes(previous if key=="parent"else changed)
            await trial(node,n,59.202)
            details=json.loads((out/f"{n}-screen.json").read_text())
            assert details["app"]==hexsum(app.read_bytes()), details.get('app')
        node.stdin.close()
        assert not await asyncio.wait_for(node.wait(),15)
    finally:
        app.write_bytes(changed)
        if node.returncode is None:node.kill();await node.wait()
asyncio.run(main())
