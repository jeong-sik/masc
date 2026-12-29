"""Line-check via real HTTP before publishing any picture. Read channel peaks separately."""
import asyncio
import hashlib
import json
import math
import subprocess
import sys
import time
from pathlib import Path
from array import array

import aiohttp
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons/tests","addons")]
from test_radio_web import MultiChannelWebReceiverTests
from models import SegmentKind, SegmentStatus, TrackSource

out=Path(sys.argv[1])
receipts={}
def save():
    (out/"input.json").write_text(json.dumps(receipts,indent=2,ensure_ascii=False,allow_nan=False)+"\n")

def build(path):
    expr="aevalsrc=0.1*sin(2*PI*700*t)*lt(t\\,4)|0.05*sin(2*PI*1400*t)*between(t\\,2\\,6):s=48000:d=10"
    subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-f","lavfi","-i",expr,
        "-c:a","libmp3lame","-b:a","192k",str(path)],check=True)
    data=subprocess.check_output(["ffmpeg","-nostdin","-v","error","-xerror","-i",str(path),
         "-map","0:a","-ar","48000","-ac","2","-c:a","pcm_s16le","-f","s16le","pipe:1"])
    assert len(data)==48000*4*10
    return data

def reference(data,frame,count):
    values=array("h",data[4*frame:4*(frame+count)])
    assert len(values)==2*count
    if sys.byteorder!="little":values.byteswap()
    peaks=[max(map(abs,values[i::2])) for i in range(2)]
    return [None if x==0 else round(20*math.log10(x/32768),1) for x in peaks]

async def observe(t,http):
    original=out/"sides.mp3"
    decoded=await asyncio.to_thread(build,original)
    source=original.read_bytes()
    digest=hashlib.sha256(source).hexdigest()
    master=t.store.audio_dir/"input_sample.mp3"
    master.write_bytes(source)
    start=t.now
    timecode=t.store.enqueue_segment(channel="main",speaker="host-a",kind=SegmentKind.VOICE,
        text="not for the measurement API",duration=10,audio_file=master.name,now=start)
    assert t.store.start_segment(timecode["id"],start)
    t.air.notify_change("main","playback")
    headers={"X-Studio-Check":"input"}
    async def sample(h=headers,path="/studio/signal?ch=main"):
        at=time.monotonic()
        async with http.get(t.origin+path,headers=h) as resp:
            data=await resp.json() if resp.status==200 else None
            if data is not None:
                assert set(data)<={"channel","segment","at","sound","peak_dbfs","frames","sample_rate","offset","input_revision"}
                if "input_revision" in data:assert len(data["input_revision"])==32 and digest not in json.dumps(data)
                assert "no-store" in resp.headers.get("Cache-Control","")
            return dict(status=resp.status,result=data,ms=round(1000*(time.monotonic()-at),2))
    async def one(label,status,state=None,**args):
        row=await sample(**args)
        receipts[label]=row
        save()
        print("probe",label,row,flush=True)
        assert row["status"]==status and (state is None or row["result"]["sound"]==state)
        return row["result"]
    profile=t.data_dir/"studio-output.toml"
    def approve(sha):
        profile.write_text('[channels.main]\nprofile="hd"\naudio="stereo"\napproved_sha256=["'+sha+'"]\n')
        profile.chmod(0o600)
    await one("off",403)
    approve("a"*64)
    await one("not-granted",200,"unapproved")
    approve(digest)
    await one("ordinary-request",403,h={})
    await one("cross-site",403,h={**headers,"Sec-Fetch-Site":"cross-site"})
    await one("wrong-origin",403,h={**headers,"Origin":"https://unrelated.example"})
    await one("proxy",404,h={**headers,"X-Forwarded-For":"127.0.0.1"})
    await one("requested-path",400,path="/studio/signal?ch=main&file=sides.mp3")
    await one("other-channel",403,path="/studio/signal?ch=cinema")
    for label,sec in [("left",.5),("both",2.5),("right",4.5),("quiet",6.5),("near-end",9.75)]:
        t.now=start+sec
        current=await one(label,200,"air")
        assert current["at"]==t.now and current["segment"]==timecode["id"]
        assert current["offset"]==round(sec*48000)
        assert current["frames"]==min(48000,round((10-sec)*48000))
        expected=reference(decoded,current["offset"],current["frames"])
        receipts[label]["decoded_file_peak_dbfs"]=expected
        save()
        assert expected==current["peak_dbfs"], (label,expected,current)
    t.now=start+4.5
    concurrent=await asyncio.gather(*(sample() for _ in range(12)))
    receipts["concurrent"]=concurrent
    print("concurrent",[x["status"] for x in concurrent],flush=True)
    save()
    assert {x["status"] for x in concurrent}=={200,409}
    async with http.get(t.origin+"/studio/status?ch=main") as r:
        info=await r.json()
        assert not info["occupied"] and not info["transmission"]
        assert info["programme"]["segment"]==timecode["id"]
        receipts["after"]={k:info[k] for k in ("occupied","viewers","transmission","profile","simulcast")}
    master.write_bytes(source[:-1]+bytes([source[-1]^1]))
    await one("changed-one-byte",200,"unapproved")
    assert t.store.current_segment("main")["id"]==timecode["id"]
    t.store.finish_segment(timecode["id"],status=SegmentStatus.SKIPPED,now=t.now)
    t.search.music_dir=out
    tid="local:"+hashlib.sha256(b"test left and right").hexdigest()
    t.store.upsert_track(track_id=tid,source=TrackSource.LOCAL,local_path=str(original),
        artist="Station",title="Split signal",seconds=10)
    track=t.store.enqueue_segment(channel="main",kind=SegmentKind.TRACK,track_id=tid,speaker="host-a",duration=10,now=t.now)
    assert t.store.start_segment(track["id"],t.now)
    t.air.notify_change("main","playback")
    t.now+=2.5
    live=await one("track",200,"air")
    assert live["peak_dbfs"]==reference(decoded,120000,48000)
    profile.unlink()
    await one("revoked",403)
    receipts["source"]={"file":"sides.mp3","digest":digest,"samples_per_channel":len(decoded)//4,"pcm_sha256":hashlib.sha256(decoded).hexdigest()}
    save()
async def main():
    t=MultiChannelWebReceiverTests()
    await t.asyncSetUp()
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=10)) as http:
            await observe(t,http)
    finally:await t.asyncTearDown()
asyncio.run(main())
