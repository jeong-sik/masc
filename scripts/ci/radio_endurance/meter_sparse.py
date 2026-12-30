"""Replay measured stereo PCM from a disposable station. Measure each build's own meter."""
import json,sys,inspect,math,hashlib
from pathlib import Path
source,out,radio,version=map(Path,sys.argv[1:])
sys.path[:0]=[str((radio/x).resolve()) for x in ("addons/radio","addons")]
from studio_sound import StereoMeter,Cue,Speech
read=lambda p:json.loads((source/p).read_text())
output=read("mixed/output.json")
frames=output["fps"]
assert frames==12
width=48000*4//frames
size=frames//2
cues=read("mixed/live-meter.json")["observations"]["ws"]
raw=(source/"mixed/delivered.s16le").read_bytes()
silent=(source/"silent/delivered.s16le").read_bytes()
quiet=silent[:width*size]
assert not any(quiet) and len(quiet)==96000
examples={l:next(e for f,s,e in cues if s=="live" and e and e["low"]==l) for l in (None,"left","right","mono")}
def pick(k):
    if k=="quiet":return quiet
    start=width*(examples[k]["end_frame"]-size)
    return raw[start:start+width*size]
# Two missed windows before one silence; then a real recovery at window
# 14 which is not shown during the 1.2s polling cycle.
plan=[None,"left","left",None,None,None,"right","right","quiet","quiet","quiet",
      "right","right",None,"quiet","mono","mono",None,None,None]
meter=StereoMeter(frames)
takes_cue="cue" in inspect.signature(meter.add).parameters
cue=Cue("same",Speech("test_pcm.mp3"),0,30)
windows=[]
for n,signal in enumerate(plan):
    clip=pick(signal)
    assert len(clip)==width*size
    for i in range(size):
        block=clip[i*width:(i+1)*width]
        meter.add(block if any(block) else None,n*size+i+1,*([cue] if takes_cue else []))
    row=dict(meter.latest)
    assert row["low"]==(signal if signal!="quiet" else None)
    if signal!="quiet":assert row["peak_dbfs"]==examples[signal]["peak_dbfs"]
    windows.append(row)
indices=[(500+1200*i)//500 for i in range(9)]
assert indices==[1,3,5,8,10,13,15,17,20]
scenes=[]
for n in indices:
    scene=windows[n-1]
    scenes.append(dict(**scene,frame=scene["end_frame"],state="live",pause=n==10,repeated=n==13))
is_new=str(version)=="head"
assert takes_cue==is_new
assert scenes[4].get("low_before_pause")==("right" if is_new else None)
assert not scenes[6].get("low_before_pause")
(out/f"{version}-scenes.json").write_text(json.dumps(scenes,ensure_ascii=False,indent=2))
(out/f"{version}-windows.json").write_text(json.dumps(windows,ensure_ascii=False,indent=2))
print("measured",version,indices,[(s["low"],s.get("low_before_pause")) for s in scenes])
