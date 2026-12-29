"""Exercise a disposable station and terminate only an encoder created by this fixture."""
import asyncio
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch
import aiohttp
root = Path.cwd()
sys.path[:0]=[str(root/f) for f in ('addons/radio','addons/tests','addons')]
from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests
import studio_hls
out = Path(sys.argv[1])
duration = 300
defer=os.environ.get("PROFILE")=="radio-recover"
full=defer or os.environ.get("PROFILE")=="radio-full"
if defer:import recovery
width=1920 if full else 1280
preset='full-hd' if full else 'hd'
layout='stereo' if full else 'mono'
def pcm_hash(file):
    return subprocess.check_output(["ffmpeg","-v","error","-xerror","-nostdin","-threads","1","-i",str(file),"-map","0:a:0","-c:a","pcm_s16le","-f","hash","-hash","sha256","pipe:1"],text=True).strip()
def save(name,data):
    (out/name).write_text(json.dumps(data,indent=2,allow_nan=False)+"\n")
def audio(file,hz):
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration=420",
      "-af","volume=-2dB","-c:a","libmp3lame","-b:a","96k",str(file)],check=True)
    return hashlib.sha256(file.read_bytes()).hexdigest()
def peak(path):
    raw=(path/"status").read_text()
    return int(re.search(r'VmRSS:\s+(\d+)',raw)[1]) if 'VmRSS:' in raw else None
def stats(items):
    return {k:round(v,3) for k,v in [
        ('min',min(items)),('median',statistics.median(items)),
        ('p95',statistics.quantiles(items,n=100,method="inclusive")[94]),('max',max(items))]}
async def serve(station,client,children):
    files=[station.store.audio_dir / f"test_{ch}.mp3" for ch in ("main","cinema")]
    pins=[await asyncio.to_thread(audio,f,hz) for f,hz in zip(files,(1000,2000))]
    profile=station.data_dir/"studio-output.toml"
    def write(secondary):
        raw=f'[channels.main]\nprofile="{preset}"\naudio="{layout}"\napproved_sha256=["{pins[0]}"]\n'
        if secondary: raw+=f'[channels.cinema]\nprofile="studio"\napproved_sha256=["{pins[1]}"]\n'
        fresh=station.data_dir/"next.toml"
        fresh.write_text(raw)
        fresh.chmod(0o600)
        fresh.replace(profile)
    write(True)
    clock=time.monotonic()
    station.air.clock=lambda:station.now+time.monotonic()-clock
    owned={}
    for ch,f in zip(("main","cinema"),files):
        row=station.store.enqueue_segment(channel=ch,kind=SegmentKind.VOICE,speaker="host-a",speaker_name="기술팀",
            title="연속 송출 시험 · "+ch,text="수신 상태를 측정하고 있습니다.",audio_file=f.name,duration=420,now=station.air.clock())
        assert station.store.start_segment(row["id"],station.air.clock())
        owned[ch]=row["id"]
    processes={}
    encode=studio_hls._start
    async def watch(encoder,folder,reader,picture,**options):
        process=await encode(encoder,folder,reader,picture,**options)
        processes[picture.width]=(process,folder)
        return process
    async def read(page):
        async with client.get(station.origin+page) as r:
            if r.status!=200: raise AssertionError((page.split("/")[-1],r.status))
            return await r.read()
    async def transmission(ch):
        return json.loads(await read("/studio/status?ch="+ch))["transmission"]
    async def missing(url):
        async with client.get(station.origin+url) as r: return r.status==404
    async def playlist(url):
        raw=(await read(url)).decode()
        seq=int(re.search(r"#EXT-X-MEDIA-SEQUENCE:(\d+)",raw)[1])
        names=[x for x in raw.splitlines() if x and not x.startswith("#")]
        assert 1<=len(names)<=6 and seq==int(names[0].split("-")[1].split(".")[0])
        d=url.rsplit("/",1)[0]+"/"
        return seq,len(names),d+names[0],len(await read(d+names[-1]))
    rows=[]
    experiment={}
    with patch("studio_hls._start",watch):
        node=await asyncio.create_subprocess_exec("node",Path(__file__).with_name("consoles.cjs"),station.origin,out,
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE)
        children.append(node)
        async def step(value,expected):
            if value:
                node.stdin.write((value+"\n").encode())
                await node.stdin.drain()
            signal=(await asyncio.wait_for(node.stdout.readline(),45)).decode().strip()
            assert signal==expected,(signal,expected)
        await step(None,"ready")
        first=await transmission("main")
        second=await transmission("cinema")
        oldlinks=second["output"]["playlists"]
        mainlinks=first["output"]["playlists"]
        old=(await playlist(mainlinks["tv"]))[2]
        epoch=time.monotonic()
        options={}
        if defer:
            # Only the recorder's binary is present on its search path. FFprobe
            # cannot run while the live studio is active in this mode.
            binaries=out.parent/"demux-only"
            binaries.mkdir()
            (binaries/"ffmpeg").symlink_to("/usr/bin/ffmpeg")
            options={"env":{**os.environ,"PATH":str(binaries)},"stdout":asyncio.subprocess.PIPE}
        recorder=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py",
            "--port",str(station.port),"--channel","main","--capture-only" if defer else "--out",out/"recording",
            "--seconds",str(duration),**options)
        children.append(recorder)
        async def take():
            started=time.monotonic()
            row=await transmission("main")
            latency=1000*(time.monotonic()-started)
            assert row["output"]["playlists"]==mainlinks
            tv,radio=await asyncio.gather(*(playlist(mainlinks[key]) for key in ("tv","radio")))
            child,folder=processes[width]
            assets=[p for p in folder.iterdir() if p.suffix==".m4s"]
            sizes=[]
            for a in assets:
                try: sizes.append(a.stat().st_size)
                except FileNotFoundError: pass
            result={"at":round(started-epoch,3),"status_ms":round(latency,3),"tv":tv[:2],"radio":radio[:2],
              "latest_bytes":[tv[3],radio[3]],"files":len(sizes),"bytes":sum(sizes),
              "rss_kib":peak(Path("/proc",str(child.pid))),"confirmed":row["viewers"],"painted":row["painted"],
              "last_interval":row["output"].get("last_interval"),
              "input_cap":row["output"].get("input_fps_limit"),"reductions":row["output"].get("input_reductions"),
              "encoder_late_ms":row["output"].get("encoder_late_ms"),"worst_encoder_late_ms":row["output"].get("max_encoder_late_ms"),
              "largest_jpeg_bytes":row.get("largest_jpeg_bytes"),"jpeg_limit_bytes":row.get("jpeg_limit_bytes"),
              "ack_ms":row["paint_delay_ms"],"accepted":row["accepted"],"held":row["output"]["held_frames"],
              "slate":row["output"]["slate_frames"],"silent":row["output"]["silent_blocks"],"sent":row["output"]["frames"]}
            if (recent:=result["last_interval"]):
                assert sum(recent[k] for k in ("fresh","held","slate"))==recent["seconds"]*row["output"]["fps"]
                assert recent["end_frame"]<=result["sent"]
            if rows: assert rows[-1]["painted"]<result["painted"]
            rows.append(result)
            if len(rows)%15==0: print('sample',result,flush=True)
            save("samples.json",rows)
        async def observe():
            while time.monotonic()-epoch<duration:
                await take()
                await asyncio.sleep(2)
        async def trouble():
            await asyncio.sleep(12)
            # Join a real WebSocket, then stop acknowledging pictures.
            async with client.ws_connect(station.origin+"/studio/watch?ch=main",origin=station.origin) as slow:
                await slow.receive_bytes()
                await slow.send_str("shown")
                await slow.receive_bytes()
                await asyncio.sleep(8)
                result=await asyncio.wait_for(slow.receive(),6)
                assert result.type in [aiohttp.WSMsgType.CLOSE,aiohttp.WSMsgType.CLOSED]
                experiment["stalled_viewer_close"]=slow.close_code
            await asyncio.sleep(25)
            assert await missing(old)
            experiment["first_main_fragment_expired_s"]=round(time.monotonic()-epoch,2)
            before=await transmission("cinema")
            when=time.monotonic()
            secondary=processes[960][0]
            assert secondary.returncode is None
            secondary.kill()
            await secondary.wait()
            await step("stopped","restarted")
            after=await transmission("cinema")
            experiment["manual_restart_ms"]=round(1000*(time.monotonic()-when),2)
            experiment["old_secondary_acks"]=before["painted"]
            assert await missing(oldlinks["tv"]) and await missing(oldlinks["radio"])
            assert after["output"]["state"]=="live" and after["output"]["playlists"]!=oldlinks and after["painted"]>0
            links=after["output"]["playlists"]
            await asyncio.sleep(35)
            write(False)
            when=time.monotonic()
            assert await missing(links["tv"]) and await missing(links["radio"])
            experiment["both_secondary_links_withdrawn_ms"]=round(1000*(time.monotonic()-when),2)
            await step("revoked","secondary-closed")
            save("failure.json",experiment)
        async with asyncio.TaskGroup() as tasks:
            tasks.create_task(observe())
            tasks.create_task(trouble())
            if defer:tasks.create_task(recovery.stop_measurement(station,out,children,epoch))
        tail=time.monotonic()
        assert await asyncio.wait_for(recorder.wait(),90)==0
        experiment["analysis_and_tail_s"]=round(time.monotonic()-tail,3)
        final=await transmission("main")
        end=final["output"]
        assert end["state"]=="live" and end["playlists"]==mainlinks
        experiment["after_analysis"]={k:v for k,v in end.items() if k!="playlists"}
        save("failure.json",experiment)
        if defer:
            recovery.no_reports(out/"recording")
            captured=json.loads(await recorder.stdout.read())
            assert captured["analyzed"] is False and captured["status"]=="captured"
            receipt=recovery.read(out/"recording"/"capture.json")
            assert captured["capture_sha256"]==receipt["sha256"]
            details=dict(capture_only=captured,ended_live=round(time.monotonic()-epoch,3),hashes=recovery.verify(out/"recording"))
            save("captured.json",details)
        else:report=json.loads((out/"recording/measurement.json").read_text())
        for ch in owned: assert station.store.current_segment(ch)["id"]==owned[ch]
        node.stdin.write(b"finish\n")
        await node.stdin.drain()
        assert await asyncio.wait_for(node.wait(),22)==0
        if defer:
            assert await missing(mainlinks["tv"]) and await missing(mainlinks["radio"])
            details["hls_gone_s"]=round(time.monotonic()-epoch,3)
            save("captured.json",details)
            await asyncio.to_thread(recovery.inspect_both,out,out)
            report=recovery.read(out/"recording"/"measurement.json")
            both=recovery.read(out/"recovery.json")
            hashes={key:"SHA256="+both["recording"]["details"][tag]["pcm"] for key,tag in (("tv.mp4","tv"),("radio.m4a","radio"))}
        else:hashes={name:pcm_hash(out/"recording"/name) for name in ("tv.mp4","radio.m4a")}
        print("Decoded 48 kHz PCM",hashes,flush=True)
        assert len(set(hashes.values()))==1
        assert any(k.get("channels")== (2 if full else 1) for k in report["tv"]["streams"])
        assert any(k.get("width")==width for k in report["tv"]["streams"])
        assert await missing(mainlinks["tv"]) and await missing(mainlinks["radio"])
        summary={"source":os.environ["SOURCE"],"format":preset,"layout":layout,"pcm_hashes":hashes,"capture_s":duration,"failures_injected":experiment,
            "readings":len(rows), "first":rows[0],"last":rows[-1],
            "sampled":{k:stats([r[k] for r in rows if r[k] is not None]) for k in ("status_ms","ack_ms","rss_kib","files","bytes")},
            "removed":not any(folder.exists() for child,folder in processes.values())}
        save('endurance.json',summary)
        print(summary,flush=True)
        assert summary["removed"] and rows[-1]["slate"]==rows[-1]["silent"]==0
        assert all(not i for track in ("radio","tv") for i in report[track]["intervals_s"].values())
        assert all(rows[-1][link][0]>130 for link in ("tv","radio"))
        assert max(row["files"] for row in rows)<=30
        assert all(row["confirmed"]>=1 for row in rows)
async def main():
    fixture=MultiChannelWebReceiverTests()
    children=[]
    await fixture.asyncSetUp()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=12)) as client:
            async with asyncio.timeout(780 if defer else 560):
                await serve(fixture,client,children)
    finally:
        for child in children:
            if child.returncode is None:
                child.terminate()
                try: await asyncio.wait_for(child.wait(),8)
                except TimeoutError:
                    child.kill()
                    await child.wait()
        await fixture.asyncTearDown()
asyncio.run(main())
