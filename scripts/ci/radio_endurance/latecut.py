"""Delay one sample inside the actual encoder deadline. Capture only the HLS bytes it serves."""
import asyncio,hashlib,json,re,shutil,subprocess,sys,tempfile,time
from array import array
from pathlib import Path
from itertools import pairwise
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons")]
from studio_stream import Transmission,PICTURE_TIMEOUT,Frame,Programme
from studio_output import Output,Permit
from studio_hls import Simulcast,State
from studio_sound import Cue,Speech
out=Path(sys.argv[1])
details={}
def save():
    (out/"cut.json").write_text(json.dumps(details,indent=2))
def run(*params):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*params])
def still(color,size):
    return run("-f","lavfi","-i","color=c="+color+":s="+size,"-frames:v","1","-threads","1","-c:v","mjpeg","-f","mjpeg","pipe:1")
def signal(f,hz):
    run("-f","lavfi","-i",f"sine=frequency={hz}:sample_rate=48000:duration=20","-c:a","libmp3lame","-b:a","96k",str(f))
    return hashlib.sha256(f.read_bytes()).hexdigest()
async def trial(home,profile):
    pins=[signal(home/name,hz) for name,hz in (("test_first.mp3",600),("test_second.mp3",1000))]
    file=home/"studio-output.toml"
    file.write_text('[channels.main]\nprofile="'+profile+'"\napproved_sha256='+json.dumps(pins)+"\n")
    file.chmod(0o600)
    owner=Output(home,home,shutil.which("ffmpeg"))
    grant=owner.permission("main")
    assert isinstance(grant,Permit)
    fps=grant.channel.picture.fps
    size=grant.channel.picture.dimensions
    red,blue=still("red",size),still("blue",size)
    loop=asyncio.get_running_loop()
    epoch=loop.time()
    clock=lambda:loop.time()-epoch
    a=Programme({},None,Cue("one",Speech("test_first.mp3"),0,20))
    b=Programme({},None,Cue("two",Speech("test_second.mp3"),3,20))
    tx=Transmission(lambda:b,clock)
    tx.programme=a
    tx.picture=Frame(a,red,1,time.monotonic())
    class SlowCut(Simulcast):
        async def _sample(self,due,previous,slate):
            if self.frames==3*fps+1:
                details["cap_after_stall"]=self.input_fps
            if self.frames==4*fps:
                details["observed_interval"]=self.report().get("last_interval")
            if self.frames!=3*fps:
                return await super()._sample(due,previous,slate)
            tx.invalidate()
            await asyncio.sleep(5)
            started=loop.time()
            details.update(late_s=started-due,write_budget_s=self.timeout-(started-due))
            save()
            picture,sound=await super()._sample(due,previous,slate)
            details.update(wait_s=loop.time()-started,slate=picture is None,mute=sound==self.sound.silence)
            # Resume the publisher after it has missed the cut.
            tx.programme=b
            tx.picture=Frame(b,blue,2,time.monotonic())
            tx.advanced.set()
            return picture,sound
    enc=SlowCut(owner,grant,"main",tx.identity,tx.latest,tx.next_frame,clock,PICTURE_TIMEOUT)
    try:
        enc.start()
        async with asyncio.timeout(19):
            while enc.state in (State.STARTING,State.LIVE) and enc.frames<11*fps:await asyncio.sleep(.05)
        details["status"]={k:v for k,v in enc.report().items() if k!="playlists"}
        print(details,flush=True)
        save()
        assert enc.state==State.LIVE and enc.frames>=11*fps
        assert details["cap_after_stall"]==12 and enc.input_fps==fps
        assert enc.reductions==int(fps>12)
        for name in ["tv","radio"]:
            body=(await enc.read(name+".m3u8"))[0]
            lines=body.decode().splitlines()
            # Mark the immutable copy complete for offline decoding.
            (out/(name+".m3u8")).write_bytes(body.rstrip()+b"\n#EXT-X-ENDLIST\n")
            for f in ["init_"+name+".mp4",*[l for l in lines if l.endswith(".m4s")]]:
                piece=await enc.read(f)
                assert piece
                (out/f).write_bytes(piece[0])
    finally:
        await enc.close()
    tv=out/"cut.mp4"
    run("-i",str(out/"tv.m3u8"),"-map","0","-c","copy",str(tv))
    colors=run("-i",str(tv),"-an","-vf","scale=1:1:flags=area,format=rgb24","-fps_mode:v","passthrough","-f","rawvideo","pipe:1")
    rgb=[list(colors[i:i+3]) for i in range(0,len(colors),3)]
    pcm=array("h",run("-i",str(tv),"-map","0:a","-f","s16le","pipe:1"))
    def cycles(at):
        return sum(x<=0<y for x,y in pairwise(pcm[at*48000:(at+1)*48000]))
    start,stop={12:(3.052,3.070),24:(3.038,3.046),30:(3.036,3.040)}[fps]
    cut=fps*3
    details.update(decoded_frames=len(rgb),colors=rgb[cut-1:cut+2],first_hz=cycles(1),next_hz=cycles(8),
                   middle_peak=max(map(abs,pcm[round(start*48000):round(stop*48000)])))
    print(details,flush=True)
    save()
    assert details["slate"] and details["mute"] and details["wait_s"]<details["write_budget_s"]
    assert len(rgb)>=10*fps and rgb[cut-1][0]>230 and min(rgb[cut])>40 and rgb[cut+1][2]>230
    assert abs(cycles(1)-600)<=2 and abs(cycles(8)-1000)<=2
    assert details["middle_peak"]<8 and enc.slate_frames==1
    if row:=details["observed_interval"]:
        assert row=={"seconds":2,"end_frame":4*fps,"fresh":1,"slate":1,"held":2*fps-2,"silent":1},row
root=out
for profile in ("studio","hd","full-hd"):
    if profile!="studio":
        out=root/profile
        out.mkdir()
        details={}
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(trial(Path(tmp),profile))
