"""Reproduce a changed end while retaining or discarding real MP3 decoder blocks."""
import asyncio,array,hashlib,json,os,random,subprocess,sys,tempfile,wave
from pathlib import Path
root,out=map(Path,sys.argv[1:3])
sys.path[:0]=[str(root/"addons/radio"),str(root/"addons")]
from studio_output import Output,Permit
from studio_hls import Simulcast
from studio_sound import Speech,Cue
source=subprocess.check_output(["git","-C",root,"rev-parse","HEAD"],text=True).strip()
out.mkdir(exist_ok=True)
def audio(path,b,channels):
    with wave.open(str(path),"wb") as f:
        f.setparams((channels,2,48000,0,"NONE","not compressed"))
        f.writeframes(b)
def ff(command,data):
    return subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1",*command],
                          input=data,stdout=subprocess.PIPE,check=True,timeout=10).stdout
sha=lambda data:hashlib.sha256(data).hexdigest()
async def main(tmp):
    synth=random.Random(12115)
    data=array.array("h",(synth.randint(-2200,2200) for _ in range(96000)))
    assert sys.byteorder=="little"
    mp3=tmp/"test_cut.mp3"
    ff(["-f","s16le","-ar","48000","-ac","2","-i","pipe:0","-c:a","libmp3lame","-b:a","192k",mp3],data.tobytes())
    mp3.chmod(0o600)
    recording=mp3.read_bytes()
    refused=tmp/"test_missing.mp3"
    refused.write_bytes(recording[::-1]);refused.chmod(0o600)
    (out/"signal.mp3").write_bytes(recording)
    report=dict(source=source,mp3=sha(recording),rows=[])
    clock=1790000000.0
    profile=tmp/"studio-output.toml"
    async def no_picture(_):raise AssertionError
    for mode,channels in (("stereo",2),("mono",1)):
        truth=ff(["-protocol_whitelist","pipe","-f","mp3","-i","pipe:0","-ar","48000","-ac",str(channels),"-f","s16le","pipe:1"],recording)
        assert len(truth)>=48000*channels*2 and any(truth)
        audio(out/(mode+".wav"),truth,channels)
        for shape in ["full-hd","hd","studio"]:
            profile.write_text('[channels.main]\nprofile="'+shape+'"\naudio="'+mode+'"\napproved_sha256=["'+sha(recording)+'"]\n')
            profile.chmod(0o600)
            config=Output(tmp,tmp,"ffmpeg")
            permit=config.permission("main")
            assert isinstance(permit,Permit),permit
            fps=permit.channel.picture.fps
            count=48000//fps
            stride=channels*2
            slot=count*stride
            first=clock-1.41/fps
            cut=round(4.35*count)
            original=Cue("line",Speech(mp3.name),clock,clock+.80)
            shorter=Cue("line",original.source,clock,clock+cut/48000)
            target=truth[:cut*stride].ljust(slot*6,b"\0")
            assert len(target)==slot*6
            for scenario in ["same","shorten","retry","late","replacement"]:
                stream=Simulcast(config,permit,"main","0"*32,lambda:None,no_picture,lambda:clock+.2,5)
                try:
                    async with asyncio.timeout(7):
                        blocks=[]
                        reloaded=None;discarded=None
                        expected=target
                        if scenario=="same":expected=truth[:slot*6]
                        if scenario=="late":expected=truth[count*stride:7*slot]
                        if scenario=="replacement":expected=truth[:slot].ljust(6*slot,b"\0")
                        for i in range(6):
                            at=first+i/fps
                            current=original if i==0 or scenario=="same" else shorter
                            if scenario=="late":
                                at=clock+(i+1)/fps
                                current=original
                            if scenario=="replacement" and i>0:
                                current=Cue("line",Speech(refused.name),clock,shorter.end)
                            if scenario=="retry" and i==1:
                                discarded=await stream._audio(original,at)
                            received=await stream._audio(current,at)
                            assert len(received)==slot
                            if scenario=="retry" and i==1:
                                reloaded=discarded==received
                            blocks.append(received)
                        joined=b"".join(blocks)
                        name=shape+"-"+mode+"-"+scenario+".wav"
                        audio(out/name,joined,channels)
                        matched=[]
                        for b in blocks:
                            if not any(b):matched.append("quiet")
                            else:
                                begin=truth.find(b[:stride*min(count,256)])
                                matched.append(begin//stride if begin>=0 else -1)
                        pairs=list(zip(array.array("h",expected),array.array("h",joined)))
                        diff=sum(a!=b for a,b in pairs)
                        record=dict(profile=shape,fps=fps,mode=mode,scenario=scenario,file=name,
                             samples=len(pairs),mismatch=diff,identical=joined==expected,
                             actual=sha(joined),expected=sha(expected),offsets=matched,
                             same_slot_identical=reloaded,requested_end=cut,
                             advance_ms=stream.report()["cue_advance_ms"])
                        report["rows"].append(record)
                        print(shape,mode,scenario,diff,matched,flush=True)
                finally:await stream.sound.close()
    report["match"]=sum(r["identical"] for r in report["rows"])
    (out/"comparison.json").write_text(json.dumps(report,indent=2)+"\n")
    print("verified",source,report["match"],len(report["rows"]),flush=True)
    if source==os.environ["SOURCE"]:assert report["match"]==30
with tempfile.TemporaryDirectory() as t:
    asyncio.run(main(Path(t)))
