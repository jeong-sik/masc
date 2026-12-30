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
            first=clock
            current=Cue("line",Speech(mp3.name),clock,clock+.8)
            for n in [0,1,2,3,4,5,6,7,31,47,48,49,1599,1600,1601,4096]:
                stream=Simulcast(config,permit,"main","0"*32,lambda:None,no_picture,lambda:clock+.2,5)
                try:
                    async with asyncio.timeout(5):
                        actual=await stream._audio(current,first+n/48000)
                        target=truth[n*stride:n*stride+slot]
                        offset=truth.find(actual)//stride if any(actual) else -1
                        metrics=dict(mode=mode,shape=shape,request=n,detected=offset,
                            state=stream.sound.state,nonzero=any(actual),match=target==actual,
                            actual=sha(actual),expected=sha(target))
                        if n==1:audio(out/(shape+"-"+mode+"-1.wav"),actual,channels)
                        report["rows"].append(metrics)
                finally:await stream.sound.close()
    ffmpeg=[]
    for n in range(8):
        for method,secs in (("float",str(n/48000)),("decimal",f"{n/48000:.6f}")):
            p=subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-xerror","-protocol_whitelist","pipe",
                "-f","mp3","-threads","1","-i","pipe:0","-ss",secs,"-vn","-ac","1","-ar","48000",
                "-f","s16le","pipe:1"],input=recording,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=5)
            match=bool(p.stdout) and p.stdout[:3200]==truth[n*2:n*2+3200]
            ffmpeg.append(dict(index=n,method=method,argument=secs,status=p.returncode,stderr=p.stderr.decode(),match=match))
    report["ffmpeg"]=ffmpeg
    report["match"]=sum(r["match"] for r in report["rows"])
    (out/"microseconds.json").write_text(json.dumps(report,indent=2)+"\n")
    print("verified",source,report["match"],len(report["rows"]),flush=True)
    assert all(t["match"] for t in ffmpeg if t["method"]=="decimal"),ffmpeg
    if "--expect-exact" in sys.argv:assert report["match"]==96
with tempfile.TemporaryDirectory() as t:
    asyncio.run(main(Path(t)))
