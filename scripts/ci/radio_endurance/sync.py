"""Simultaneous 1 kHz pulse and white frame at the input of the production HLS writer."""
import asyncio,hashlib,json,math,shutil,subprocess,sys,tempfile,time
from array import array
from pathlib import Path
from itertools import pairwise
sys.path[:0]=[str(Path.cwd()/p) for p in ("addons/radio","addons")]
from studio_stream import Transmission,PICTURE_TIMEOUT,Frame,Programme
from studio_output import Output,Permit
from studio_hls import Simulcast,State
from studio_sound import Cue,Speech

out=Path(sys.argv[1])/"sync"
out.mkdir(exist_ok=True)
points=(1,3,5,7,9)
def run(*args,content=None):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*args],input=content)
def image(wh,size):
    return run("-f","lavfi","-i","color=c="+("white" if wh else "black")+":s="+size,
        "-frames:v","1","-threads","1","-c:v","mjpeg","-q:v","2","-f","mjpeg","pipe:1")
def sound(file,fps):
    block=array("h",[0])*(12*48000)
    tone=array("h",[round(32767*10**(-18/20)*math.sin(2*math.pi*1000*i/48000)) for i in range(48000//fps)])
    for at in points:
        block[at*48000:at*48000+len(tone)]=tone
    run("-f","s16le","-ar","48000","-ac","1","-i","pipe:0","-c:a","libmp3lame","-b:a","160k",str(file),content=block.tobytes())
    return hashlib.sha256(file.read_bytes()).hexdigest()
def inspect(directory,fps):
    file=directory/"received.mp4"
    if not file.exists():
        run("-i",str(directory/"tv.m3u8"),"-map","0","-c","copy",str(file))
        run("-i",str(directory/"radio.m3u8"),"-map","0:a","-c","copy",str(directory/"received.m4a"))
    frames=run("-i",str(file),"-an","-vf","scale=1:1:flags=area,format=rgb24","-fps_mode:v","passthrough","-threads","1","-f","rawvideo","pipe:1")
    timing=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1","-select_streams","v:0",
       "-show_frames","-show_entries","frame=best_effort_timestamp_time","-of","json",str(file)]))["frames"]
    start=float(subprocess.check_output(["ffprobe","-v","error","-select_streams","a:0","-show_entries",
       "stream=start_time","-of","csv=p=0",str(file)]))
    def audio(p):
        return run("-i",str(p),"-map","0:a","-ac","1","-ar","48000","-f","s16le","pipe:1")
    pcm=array("h",audio(file))
    radio=array("h",audio(directory/"received.m4a"))
    # The two playlists can end on opposite sides of a full AAC block.
    common=min(len(pcm),len(radio))
    assert pcm[:common]==radio[:common] and common>9.5*48000
    assert len(frames)==len(timing)*3
    white=[n for n in range(len(timing)) if min(frames[n*3:n*3+3])>=240]
    assert white==[s*fps for s in points],white
    # 1 ms RMS windows, half of the highest RMS of each pulse, measured
    # relative to the first AAC PTS. No attempt at subjective lip sync.
    samples=[]
    for second,n in zip(points,white):
        first_ms=second*1000-80
        bins=range(first_ms,second*1000+180)
        levels=[math.sqrt(sum(s*s for s in pcm[i*48:i*48+48])/48) for i in bins]
        top=max(levels)
        hit=[ms for ms,l in zip(bins,levels) if l>=top*.5]
        assert top>1000 and abs(len(hit)-1000/fps)<=2
        stamp=float(timing[n]["best_effort_timestamp_time"])
        onset=start+hit[0]*.001
        cycles=sum(x<=0<y for x,y in pairwise(pcm[hit[0]*48:(hit[-1]+1)*48]))
        # At the gate edges, tiny oscillations near zero after MP3/AAC
        # can add sign changes. Keep the original count. Measure pitch
        # and power from 20 whole cycles inside each received pulse.
        middle=(hit[0]+hit[-1]+1)*24
        core=pcm[middle-480:middle+480]
        def power(hz):
            w=math.tau*hz/48000
            a=sum(value*math.cos(w*j) for j,value in enumerate(core))
            b=sum(value*math.sin(w*j) for j,value in enumerate(core))
            return 2*(a*a+b*b)/(len(core)*sum(value*value for value in core))
        peak_hz=max(range(900,1101),key=power)
        ref_level=power(1000)
        inner=sum(x<=0<y for x,y in pairwise(core))
        print("measured",second,n,hit[0],hit[-1],cycles,inner,peak_hz,ref_level,flush=True)
        samples.append(dict(index=n,video_s=stamp,audio_s=round(onset,6),duration_ms=len(hit),
            audio_minus_video_ms=round(1000*(onset-stamp),3),peak_rms=round(top,2),positive_crossings=cycles,
            interior_cycles=inner,interior_peak_hz=peak_hz,interior_1khz_fraction=round(ref_level,6)))
    return dict(fps=fps,decoded_frames=len(timing),common_mono_pcm=common,markers=samples)
async def perform(profile,fps,home):
    folder=out/profile
    folder.mkdir()
    file=home/"sync_test.mp3"
    digest=sound(file,fps)
    private=home/"studio-output.toml"
    private.write_text(f'[channels.main]\nprofile="{profile}"\naudio="stereo"\napproved_sha256=["{digest}"]\n')
    private.chmod(0o600)
    owner=Output(home,home,shutil.which("ffmpeg"))
    grant=owner.permission("main")
    assert isinstance(grant,Permit) and grant.channel.picture.fps==fps
    black,white=[image(wh,grant.channel.picture.dimensions) for wh in (False,True)]
    loop=asyncio.get_running_loop()
    epoch=loop.time()
    clock=lambda:loop.time()-epoch
    show=Programme({},None,Cue("sync",Speech(file.name),0,12))
    tx=Transmission(lambda:show,clock)
    tx.programme=show
    class Aligned(Simulcast):
        async def _sample(self,due,previous,slate):
            nonlocal epoch
            if self.frames==0:epoch=due
            bright=self.frames in {x*fps for x in points}
            tx.picture=Frame(show,white if bright else black,self.frames+1,time.monotonic())
            return await super()._sample(due,previous,slate)
    enc=Aligned(owner,grant,"main",tx.identity,tx.latest,tx.next_frame,clock,PICTURE_TIMEOUT)
    try:
        enc.start()
        async with asyncio.timeout(18):
            while enc.state in (State.STARTING,State.LIVE) and enc.frames<11*fps:await asyncio.sleep(.05)
        assert enc.state==State.LIVE
        for name in ("tv","radio"):
            body=(await enc.read(name+".m3u8"))[0]
            (folder/(name+".m3u8")).write_bytes(body.rstrip()+b"\n#EXT-X-ENDLIST\n")
            for frag in ["init_"+name+".mp4",*[l for l in body.decode().splitlines() if l.endswith(".m4s")]]:
                (folder/frag).write_bytes((await enc.read(frag))[0])
    finally:await enc.close()
    row=inspect(folder,fps)
    row.update(source=digest,source_ms=round(1000/fps,3))
    return row
all_rows={}
for name,fps in [("studio",12),("hd",24),("full-hd",30)]:
    if (out/name/"received.mp4").is_file():
        data=inspect(out/name,fps)
        data["read_existing"]=True
    else:
        with tempfile.TemporaryDirectory() as temp:
            data=asyncio.run(perform(name,fps,Path(temp)))
    print(name,data,flush=True)
    all_rows[name]=data
    (out/"result.json").write_text(json.dumps(all_rows,indent=2))
assert all(abs(p["interior_cycles"]-20)<=1 and abs(p["interior_peak_hz"]-1000)<=2 and p["interior_1khz_fraction"]>.98
    for row in all_rows.values() for p in row["markers"])
assert all(-5<=point["audio_minus_video_ms"]<=15 for row in all_rows.values() for point in row["markers"])
