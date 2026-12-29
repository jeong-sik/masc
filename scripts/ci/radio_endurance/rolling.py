"""Start the real recorder on the first and rolled windows and compare AAC packets and PCM."""
import asyncio,hashlib,json,os,re,subprocess,sys,time
from pathlib import Path
import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind

out=Path(sys.argv[1]);summary=[]
def save():
    (out/"rolling.json").write_text(json.dumps(summary,indent=2,ensure_ascii=False,allow_nan=False)+"\n")
def origin_probe(url):
    start=time.monotonic()
    command=["ffprobe","-v","error","-protocol_whitelist","http,tcp","-f","hls","-live_start_index","0",
        "-analyzeduration","1","-probesize","32","-read_intervals","%+#1","-select_streams","a:0",
        "-show_entries","stream=time_base:packet=pts,data_hash","-show_data_hash","sha256","-of","json",url]
    item=json.loads(subprocess.check_output(command,timeout=7))
    return dict(raw=item,ms=round((time.monotonic()-start)*1000,2))
def analyze(folder,channels):
    detail=[]
    for name in ("tv.mp4","radio.m4a"):
        source=folder/name
        packet=json.loads(subprocess.check_output(["ffprobe","-loglevel","error","-select_streams","a:0",
            "-show_packets","-show_data_hash","sha256","-show_entries","packet=pts,duration,data_hash","-of","json",str(source)]))["packets"]
        pcm=subprocess.check_output(["ffmpeg","-loglevel","error","-nostdin","-xerror","-threads","1","-filter_threads","1",
            "-i",str(source),"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","-"])
        (folder/(name+".packets.json")).write_text(json.dumps(packet))
        detail.append(dict(src=name,sha=hashlib.sha256(pcm).hexdigest(),size=len(pcm),
            data=[p["data_hash"] for p in packet],pts=packet[0]["pts"],pcm=pcm))
    unit=1024*channels*2
    rows=[]
    for offset in range(-3,4):
        tv_at=max(0,-offset);radio_at=max(0,offset)
        tv,radio=detail
        common=min(len(tv["data"])-tv_at,len(radio["data"])-radio_at)
        hashes=[tv["data"][tv_at+n]==radio["data"][radio_at+n] for n in range(common)]
        mismatch=[n for n in range(common) if tv["pcm"][(tv_at+n)*unit:(tv_at+n+1)*unit]!=radio["pcm"][(radio_at+n)*unit:(radio_at+n+1)*unit]]
        rows.append(dict(offset=offset,count=common,packets=sum(hashes),pcm_mismatch=len(mismatch),first=mismatch[:6]))
    for r in detail:
        r.pop("pcm");r["packets"]=len(r.pop("data"))
    (folder/"match.json").write_text(json.dumps(rows,indent=2))
    return dict(measured=detail,best=max(rows,key=lambda x:x["packets"]),direct=rows[3])
async def listen(station,client,profile,channels):
    dest=out/profile;dest.mkdir()
    w,h={"studio":(960,540),"hd":(1280,720),"full-hd":(1920,1080)}[profile]
    tone=station.store.audio_dir/"sweep001.mp3"
    subprocess.run(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i","aevalsrc=0.125*sin(2*PI*t*(430+7*t)):d=88:s=48000",
        "-c:a","libmp3lame","-b:a","128k",str(tone)],check=True)
    image=subprocess.check_output(["ffmpeg","-v","error","-nostdin","-f","lavfi","-i",f"smptebars=size={w}x{h}",
        "-frames:v","1","-threads","1","-c:v","mjpeg","-f","mjpeg","-"])
    grant=station.data_dir/"studio-output.toml"
    grant.write_text('[channels.main]\nprofile="'+profile+'"\naudio="'+("stereo" if channels==2 else "mono")+'"\napproved_sha256='+json.dumps([hashlib.sha256(tone.read_bytes()).hexdigest()])+"\n")
    grant.chmod(0o600)
    epoch=time.monotonic()
    station.air.clock=lambda:station.now+time.monotonic()-epoch
    now=station.air.clock()
    entry=station.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker="host-a",speaker_name="송출실",duration=85,
        title="방송 중간 녹화",text="시간에 따라 주파수가 달라지는 신호입니다.",audio_file=tone.name,now=now)
    assert station.store.start_segment(entry["id"],now)
    station.air.notify_change("main","playback")
    live=asyncio.Event()
    async def publish():
        async with client.ws_connect(station.origin+"/studio/publish?ch=main&output=hls",origin=station.origin) as ws:
            async for msg in ws:
                data=msg.json()
                if data["output"]["state"]=="live":live.set()
                await ws.send_bytes(image)
    async def fetch(url):
        async with client.get(station.origin+url) as res:
            assert res.status==200
            return await res.read()
    async def capture(goal,duration,rev):
        while True:
            status=json.loads(await fetch("/studio/status?ch=main"))["transmission"]
            output=status["output"];links=output["playlists"]
            m={k:(await fetch(v)).decode() for k,v in links.items()}
            pos=[int(re.search(r"#EXT-X-MEDIA-SEQUENCE:(\d+)",m[k])[1]) for k in ("tv","radio")]
            if min(pos)>=goal and min(pos)==max(pos) and (goal!=0 or status["elapsed_ms"]>5200):break
            await asyncio.sleep(.16)
        target=dest/("after-%02d"%goal)
        if rev=="base":target=dest/("before-%02d"%goal)
        path=Path(os.environ["PRIOR"])/"scripts/radio-aircheck.py" if rev=="base" else Path("scripts/radio-aircheck.py")
        probes=asyncio.gather(*(asyncio.to_thread(origin_probe,station.origin+links[k]) for k in ("tv","radio")))
        proc=await asyncio.create_subprocess_exec(sys.executable,"-B",path,"--port",str(station.port),"--channel","main",
            "--seconds",str(duration),"--out",target,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
        body,err=await asyncio.wait_for(proc.communicate(),50)
        orig=await probes
        print("anchor",profile,goal,orig,flush=True)
        if not target.exists():target.mkdir()
        (target/"recorder.log").write_bytes(err)
        meta=dict(profile=profile,channels=channels,elapsed=status["elapsed_ms"],frames=output["frames"],wanted=goal,
            anchors=orig,seq=pos,rev=rev,requested=duration,exit=proc.returncode,error=err.decode()[:260])
        summary.append(meta)
        save()
        print("started",meta,flush=True)
        assert body and (target/"measurement.json").exists()
        report=json.loads(body)
        meta["match"]=report["audio_match"]
        meta["comparison"]=report.get("audio_comparison")
        observed=await asyncio.to_thread(analyze,target,channels)
        meta.update(observed)
        assert all(report[k]["pcm_s16le_sha256"]==row["sha"] for row,k in zip(observed["measured"],("tv","radio")))
        for k in m:(target/(k+".m3u8")).write_text(m[k])
        save()
        print("observed",profile,goal,rev,meta["match"],observed["best"],str(meta["comparison"])[:460],flush=True)
        if profile=="studio" and goal==8:
            await controlled(output,links,m,fetch)
    task=asyncio.create_task(publish())
    try:
        await asyncio.wait_for(live.wait(),18)
        for goal in range(9):
            await capture(goal,[4,2,3,1,8,5,7,4,6][goal],"head")
    finally:
        task.cancel();await asyncio.gather(task,return_exceptions=True)
async def controlled(output,links,m,fetch):
    from aiohttp import web
    from aiohttp.test_utils import TestServer
    root=out/"single-packet"
    media=root/"input"
    media.mkdir(parents=True)
    base=links["tv"].rsplit("/",1)[0]+"/"
    for key,text in m.items():
        names=[f for f in text.splitlines() if f and not f.startswith("#")]
        assert len(names)>=4
        for name in ["init_"+key+".mp4"]+names:
            assert name==Path(name).name
            (media/name).write_bytes(await fetch(base+name))
        (media/(key+".m3u8")).write_text(text+"#EXT-X-ENDLIST\n")
    def substitute():
        track=next(f for f in m["radio"].splitlines() if f and not f.startswith("#"))
        init=(media/"init_radio.mp4").read_bytes()
        blob=(media/track).read_bytes()
        tmp=root/"source.mp4"
        joined=init+blob
        tmp.write_bytes(joined)
        packets=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_data_hash","sha256",
            "-show_entries","packet=pos,size,data_hash","-of","json",str(tmp)]))["packets"]
        sizes={}
        possible=[]
        for i,p in enumerate(packets):
            length=int(p["size"])
            if length in sizes:possible.append((i,sizes[length]))
            sizes[length]=i
        i,j=min(possible,key=lambda pair:abs(pair[0]-len(packets)//2))
        start,src=int(packets[i]["pos"]),int(packets[j]["pos"])
        size=int(packets[i]["size"])
        altered=joined[:start]+joined[src:src+size]+joined[start+size:]
        assert len(altered)==len(joined) and altered!=joined and start>len(init) and i>0
        (media/track).write_bytes(altered[len(init):])
        return dict(index=i,donor=j,bytes=size,before=packets[i]["data_hash"],after=packets[j]["data_hash"])
    async def status(_):
        return web.json_response(dict(simulcast="available",transmission=dict(output=output),programme=dict(channel="main")))
    app=web.Application()
    app.router.add_get("/studio/status",status)
    app.router.add_static(base,media)
    results=[]
    async with TestServer(app) as server:
        for mode in ("original","changed","different-windows"):
            target=root/mode
            change=None
            if mode=="changed":change=await asyncio.to_thread(substitute)
            if mode=="different-windows":
                f=media/"radio.m3u8"
                prefix,_,parts=f.read_text().partition("#EXTINF:")
                prefix=re.sub(r"(MEDIA-SEQUENCE:)(\d+)",lambda v:v[1]+str(1+int(v[2])),prefix)
                f.write_text(prefix+"#EXTINF:"+parts.split("#EXTINF:",1)[1])
            proc=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py","--port",str(server.port),
                "--channel","main","--seconds","4","--out",target,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
            body,err=await asyncio.wait_for(proc.communicate(),40)
            (target/"recorder.log").write_bytes(err)
            meta=json.loads(body)
            check=meta["audio_comparison"]
            inspect=await asyncio.to_thread(analyze,target,1)
            results.append(dict(case=mode,exit=proc.returncode,change=change,check=check,observed=inspect))
            (root/"controls.json").write_text(json.dumps(results,indent=2))
            print("control",mode,proc.returncode,change,str(check)[:250],inspect["best"],flush=True)
            assert (target/"index.html").exists() and meta==json.loads((target/"measurement.json").read_text())
            assert proc.returncode==int(mode!="original") and meta["audio_match"]==(mode=="original")
            if mode=="different-windows":
                assert check["method"]=="unverified" and abs(check["tv_minus_radio_samples"])>48000
                continue
            assert check["method"]=="aac_overlap" and check["tv_minus_radio_samples"]==1024
            best=inspect["best"]
            assert best["packets"]==best["count"]-int(mode=="changed") and best["offset"]==1
            if mode=="changed":
                def packets(k):return [v["data_hash"] for v in json.loads((root/k/"radio.m4a.packets.json").read_text())]
                a,b=packets("original"),packets("changed")
                assert [n for n,(x,y) in enumerate(zip(a,b)) if x!=y]==[change["index"]]
                assert b[change["index"]]==change["after"] and a[change["index"]]==change["before"]
async def main():
    for profile,n in [("studio",1),("hd",2),("full-hd",2)]:
        t=MultiChannelWebReceiverTests()
        await t.asyncSetUp()
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=14)) as http:
                async with asyncio.timeout(95):await listen(t,http,profile,n)
        finally:await t.asyncTearDown()
    assert len(summary)==27
    for e in summary:
        rows=e["anchors"]
        packets=[r["raw"]["packets"][0] for r in rows]
        delta=packets[0]["pts"]-packets[1]["pts"]
        assert all(p["raw"]["streams"][0]["time_base"]=="1/48000" for p in rows)
        print("proof",e["profile"],e["seq"],e["requested"],delta,e["best"],e["exit"])
        assert e["best"]["offset"]*1024==delta and e["best"]["count"]==e["best"]["packets"]
        folder=out/e["profile"]/("after-%02d"%e["wanted"])
        check=e["comparison"]
        assert e["exit"]==0 and e["match"] and check["match"]
        assert check["start_samples"]==dict(zip(("tv","radio"),[p["pts"] for p in packets]))
        assert check["tv_minus_radio_samples"]==delta and check["pcm_equal"]==(delta==0)
        if delta:
            assert check["method"]=="aac_overlap" and check["common_packets"]==e["best"]["packets"]
            assert check["radio_prefix_packets"]==1 and check["tv_tail_packets"]==e["measured"][0]["packets"]-check["common_packets"]
            for name,k in zip(["tv.mp4","radio.m4a"],["tv","radio"]):
                seq=json.loads((folder/(name+".packets.json")).read_text())
                at=int(k=="radio")
                buf=b"".join(bytes.fromhex(p["data_hash"].split(":")[1]) for p in seq[at:at+check["common_packets"]])
                assert check["packet_sequence_sha256"][k]==hashlib.sha256(buf).hexdigest()
        else:assert check["method"]=="pcm"
        for name,p in zip(["tv.mp4","radio.m4a"],packets):
            assert p["data_hash"]==json.loads((folder/(name+".packets.json")).read_text())[0]["data_hash"]
asyncio.run(main())
