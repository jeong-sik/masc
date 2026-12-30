"""One public origin, one relay, and simultaneous local listeners on a disposable host."""
import asyncio,hashlib,json,math,os,platform,resource,subprocess,sys,time,threading
from collections import Counter
from pathlib import Path
out=Path(sys.argv[1])
if len(sys.argv)==2:
    runs=[]
    for i,pair in enumerate((("before","after"),("after","before"),("before","after"))):
        for side in pair:
            subprocess.run([sys.executable,"-u","-B",__file__,str(out),side,str(i)],check=True,timeout=180)
            runs.append(json.loads((out/f"{i}-{side}.json").read_text()))
    (out/"burst.json").write_text(json.dumps(runs,indent=2)+"\n")
    assert all(row["ok"]==row["n"] for x in runs for row in x["rows"])
    raise SystemExit
side,trial=sys.argv[2:]
folder=out/(trial+"-"+side)
folder.mkdir(exist_ok=False)
root=Path.cwd()/("previous" if side=="before" else ".")
sys.path[:0]=[str(root/k) for k in ("addons/radio","addons/tests","addons")]
import aiohttp
from test_radio_web import MultiChannelWebReceiverTests
from radio_output_browser import OutputExercise,calibration
from models import SegmentKind
import web
assert Path(web.__file__).resolve().parent==root/"addons/radio"
info=dict(source=os.environ["ORIGINAL" if side=="before" else "SOURCE"],side=side,trial=int(trial),
          web_sha=hashlib.sha256(Path(web.__file__).read_bytes()).hexdigest(),python=platform.python_version(),
          lib=aiohttp.__version__,rows=[],limit=resource.getrlimit(resource.RLIMIT_NOFILE))
def stats(seq):
    a=sorted(seq)
    return [round(a[math.ceil(k*len(a))-1],3) for k in (.50,.95,.99,1)] if a else []
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    voice=folder/"announcer.mp3"
    calibration(voice,1500)
    relay=OutputExercise(t,folder,voice,"full-hd",links=False,stereo=True)
    try:
        seed=t.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="host-a",duration=240,title="준비",now=t.now)
        assert t.store.start_segment(seed["id"],t.now)
        url=await relay.start()
        count=Counter()
        def observe(name,fn):
            def invoke(*args,**kwargs):
                count[name]+=1
                return fn(*args,**kwargs)
            return invoke
        t.air.public_on_air=observe("air",t.air.public_on_air)
        t.air.public_channel_schedule=observe("station",t.air.public_channel_schedule)
        io=Counter()
        guard=threading.Lock()
        actual=web._read_voice_safe
        def sample(*args,**kwargs):
            data=actual(*args,**kwargs)
            with guard:
                io["disk_reads"]+=1
                if data:io["disk_bytes"]+=len(data[1])
            return data
        web._read_voice_safe=sample
        now=time.monotonic
        async with aiohttp.ClientSession(connector=aiohttp.TCPConnector(limit=0,keepalive_timeout=60),
                      timeout=aiohttp.ClientTimeout(total=15)) as client:
            async def batch(n,mode,index):
                label="approved" if index%2==0 else "announcer"
                relay.cut(label)
                item=t.store.current_segment("main")
                original=(t.store.audio_dir/item["audio_file"]).read_bytes()
                # Replace by a byte-identical new inode before each cold request.
                if mode in ("range","file"):
                    original_path=t.store.audio_dir/item["audio_file"]
                    changed=original_path.with_suffix(".next")
                    changed.write_bytes(original)
                    changed.replace(original_path)
                wanted=original[:32768] if mode=="range" else original
                expected=hashlib.sha256(wanted).hexdigest()
                async def ask(route,params):
                    async with client.get(url+route,params=params) as r:
                        assert r.status==200,("HTTP",r.status,route)
                        assert r.headers.get("X-Radio-Receiver")=="origin"
                        assert r.headers.get("X-Content-Type-Options")=="nosniff"
                        return await r.json()
                arrived=asyncio.Event()
                async def listen(i):
                    await arrived.wait()
                    result={}
                    try:
                        params={"ch":"main"}
                        if mode in ("station","range","file"):
                            station=await ask("/station",params)
                            assert station["selected_channel"]=="main"
                            ch=next(row for row in station["channels"] if row["id"]=="main")
                            assert ch["playing_id"]==item["id"],("stale station",ch["playing_id"],item["id"])
                            assert not {"live_voice","studio"}.intersection(station["capabilities"])
                            result["station_ms"]=1000*(now()-stamp)
                        if mode!="station":
                            air=await ask("/on-air",params)
                            assert air["channel"]["id"]=="main" and air["playing"]["id"]==item["id"],"stale cue"
                            assert not air.get("continuity") and air["state"]=="live"
                            result["air_ms"]=1000*(now()-stamp)
                            result["cue"]=air["playing"]["id"]
                            result["at"]=air["now"]
                        if mode in ("range","file"):
                            path=air["playing"]["audio_url"]
                            assert path=="/voice/"+item["audio_file"]
                            headers={"Range":"bytes=0-32767"} if mode=="range" else {}
                            async with client.get(url+path,headers=headers) as response:
                                assert response.status==(206 if mode=="range" else 200),("media",response.status)
                                body=await response.read()
                                assert hashlib.sha256(body).hexdigest()==expected
                                result["bytes"]=len(body)
                        result["ok"]=True
                    except Exception as err:
                        result["failure"]=repr(err)[:250]
                    result["ms"]=round(1000*(now()-stamp),3)
                    return result
                jobs=[asyncio.create_task(listen(i)) for i in range(n)]
                await asyncio.sleep(0)
                count.clear()
                io.clear()
                cpu=time.process_time()
                stamp=now()
                arrived.set()
                obs=await asyncio.gather(*jobs)
                wall=now()-stamp
                cpu=time.process_time()-cpu
                row=dict(n=n,mode=mode,order=index,tag=label,ok=sum(bool(a.get("ok")) for a in obs),
                         reads=dict(count),io=dict(io),bytes=sum(a.get("bytes",0) for a in obs),hash=expected,
                         cpu_ms=round(cpu*1000,3),wall_ms=round(1000*wall,3),
                         delays=stats([a["ms"] for a in obs]),air=stats([a["air_ms"] for a in obs if "air_ms" in a]),
                         station=stats([a["station_ms"] for a in obs if "station_ms" in a]),
                         failures=[a.get("failure") for a in obs if not a.get("ok")][:6],cue=relay.current)
                print(side,trial,mode,n,row["ok"],row["reads"],row["io"],row["delays"],row["failures"][:1],flush=True)
                if mode in ("range","file"):
                    assert io["disk_reads"]>=1 and io["disk_bytes"]==io["disk_reads"]*len(original)
                (out/f"{trial}-{side}-{index}-{mode}-{n}.json").write_text(json.dumps(obs)+"\n")
                info["rows"].append(row)
                (out/f"{trial}-{side}.json").write_text(json.dumps(info,indent=2)+"\n")
            tests=[(16,"warmup")]
            for users in (1,16,64,128,256):
                tests.extend((users,k) for k in ("air","station","range"))
                if users in (1,16,64):tests.append((users,"file"))
            for i,(n,mode) in enumerate(tests):await batch(n,mode,i)
            async with client.get(url+"/on-air?ch=cinema") as r:
                data=await r.json()
                assert r.status==200 and data["channel"]["id"]=="cinema" and not data.get("playing")
            assert all(r["ok"]==r["n"] for r in info["rows"]),info["rows"][-1]
    finally:
        await relay.close()
        await t.asyncTearDown()
asyncio.run(main())
