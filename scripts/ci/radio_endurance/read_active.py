"""Profile the fixed recording while a real 1080p studio publishes and a browser paints."""
import asyncio,hashlib,json,os,statistics,subprocess,sys,time
from pathlib import Path
import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind
out=Path(sys.argv[2])
results=dict(source=os.environ["SOURCE"],measurements=[],observed=[])
live=out.parent/"local-media"
live.mkdir()
def save():
    (out/"load.json").write_text(json.dumps(results,indent=2,allow_nan=False)+"\n")
async def run(t,client):
    audio=t.store.audio_dir/"benchmark.mp3"
    subprocess.run(["ffmpeg","-nostdin","-v","error","-f","lavfi","-i","sine=frequency=500:sample_rate=48000:duration=1220",
        "-c:a","libmp3lame","-b:a","64k",str(audio)],check=True)
    grant=t.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256=["'+hashlib.sha256(audio.read_bytes()).hexdigest()+'"]\n')
    grant.chmod(0o600)
    epoch=time.monotonic()
    t.air.clock=lambda:t.now+time.monotonic()-epoch
    row=t.store.enqueue_segment(channel="main",speaker="host-a",speaker_name="기술팀",kind=SegmentKind.VOICE,duration=1220,
        title="송출 도중 분석 · 500 Hz",text="시험 신호",audio_file=audio.name,now=t.now)
    assert t.store.start_segment(row["id"],t.now)
    t.air.notify_change("main","playback")
    async def get(path):
        async with client.get(t.origin+path) as res:
            assert res.status==200
            return await res.read()
    async def status():
        row=json.loads(await get("/studio/status?ch=main"))["transmission"]
        o=row["output"]
        assert o["state"]=="live"
        return dict(at=round(time.monotonic()-epoch,3),frames=o["frames"],accepted=row["accepted"],painted=row["painted"],viewers=row["viewers"],
            held=o["held_frames"],cap=o["input_fps_limit"],bars=o["slate_frames"],silent=o["silent_blocks"],
            delay_ms=o["encoder_late_ms"],worst_ms=o["max_encoder_late_ms"],ack_ms=row["paint_delay_ms"],links=o["playlists"])
    node=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("tour.cjs"),t.origin,out,
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
    files={"tv":set(),"radio":set()}
    stop=asyncio.Event()
    async def watch():
        while not stop.is_set():
            row=await status()
            links=row.pop("links")
            for k in files:
                m=(await get(links[k])).decode()
                path=links[k].rsplit("/",1)[0]+"/"
                names=["init_"+k+".mp4"]+[f for f in m.splitlines() if f and not f.startswith("#")]
                for name in names:
                    if name not in files[k]:
                        assert Path(name).name==name
                        (live/name).write_bytes(await get(path+name))
                        files[k].add(name)
            results["observed"].append(row)
            save()
            try:await asyncio.wait_for(stop.wait(),1.5)
            except asyncio.TimeoutError:pass
    try:
        assert (await asyncio.wait_for(node.stdout.readline(),40)).strip()==b"ready"
        prior=None
        async with asyncio.TaskGroup() as tasks:
            tasks.create_task(watch())
            try:
                for j,threads in enumerate([0,1,2,2,1,0]):
                    label=f"{j+1:02d}"
                    dest=out/label;dest.mkdir()
                    node.stdin.write((label+"/500\n").encode())
                    await node.stdin.drain()
                    assert (await node.stdout.readline()).decode().strip()==label
                    first=await status()
                    entry=dict(threads=threads,folder=label)
                    if threads:
                        proc=await asyncio.create_subprocess_exec(sys.executable,"-u","-B",Path(__file__).with_name("read_one.py"),
                            sys.argv[1],dest,str(threads))
                        try:assert await asyncio.wait_for(proc.wait(),250)==0
                        finally:
                            if proc.returncode is None:proc.kill();await proc.wait()
                        measured=json.loads((dest/"trial.json").read_text())
                        if prior is None:prior=measured["measurements"]
                        assert prior==measured["measurements"]
                        entry.update(measured["trials"][0])
                    else:await asyncio.sleep(25)
                    last=await status()
                    entry.update(seconds=round(last["at"]-first["at"],3),
                        **{k:last[k]-first[k] for k in ["frames","accepted","painted","held","bars","silent"]})
                    entry["held_pct"]=round(100*entry["held"]/entry["frames"],3)
                    samples=[r for r in results["observed"] if first["at"]<=r["at"]<=last["at"]]
                    entry["max_ms"]=max(r["delay_ms"] for r in samples)
                    entry["ack_median_ms"]=statistics.median([r["ack_ms"] for r in samples])
                    assert entry["bars"]==entry["silent"]==0 and entry["painted"]>0
                    results["measurements"].append(entry)
                    save()
                    print("live",label,threads,entry["seconds"],entry["frames"],entry["held_pct"],entry["ack_median_ms"],flush=True)
            finally:stop.set()
        node.stdin.write(b"end\n")
        await node.stdin.drain()
        assert (await asyncio.wait_for(node.stdout.readline(),18)).strip()==b"closed"
        node.stdin.close();assert await node.wait()==0
    finally:
        if node.returncode is None:node.kill();await node.wait()
    def inspect(key):
        path=live/(key+".mp4")
        names=sorted(f for f in files[key] if f.endswith(".m4s"))
        ids=[int(n.split("-")[1].split(".")[0]) for n in names]
        assert ids==list(range(ids[-1]+1)) and len(ids)>10
        with path.open("wb") as writer:
            for name in ["init_"+key+".mp4"]+names:writer.write((live/name).read_bytes())
        data=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","2","-count_frames",
          "-show_entries","stream=codec_type,sample_rate,channels,width,height,nb_read_frames","-of","json",str(path)]))["streams"]
        if key=="tv":assert int(next(z for z in data if z["codec_type"]=="video")["nb_read_frames"])==len(ids)*60
        result=dict(segments=len(ids),first=ids[0],last=ids[-1],bytes=path.stat().st_size,decoded=data)
        print("reopen",key,result,flush=True)
        return result
    results["media"]={name:await asyncio.to_thread(inspect,name) for name in files}
    save()
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=13)) as client:
            async with asyncio.timeout(1215):await run(t,client)
    finally:await t.asyncTearDown()
asyncio.run(main())
