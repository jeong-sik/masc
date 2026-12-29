"""Reproduce both recorded hashes before comparing unshifted signed 16 bit values."""
from pathlib import Path
from array import array
from collections import Counter
import sys,json,hashlib,math,subprocess,tempfile,gzip,os
station,out=map(Path,sys.argv[1:3])
apple=len(sys.argv)>3
if apple:originals,mac=map(Path,sys.argv[3:5])
assert sys.byteorder=="little"
def read(path):return json.loads(path.read_text())
def decode(file):
    return subprocess.check_output(["ffmpeg","-v","error","-xerror","-nostdin","-threads","1","-i",str(file),
        "-map","0:a:0","-threads:a","1","-c:a","pcm_s16le","-f","s16le","pipe:1"],timeout=90)
def sha(samples):return hashlib.sha256(samples).hexdigest()
metadata={"sha":os.environ["SOURCE"],"linux":int(os.environ["AIR_RUN"]),"apple":int(os.environ["APPLE_RUN"]),"values":{}}
for group in ("recording","interrupted"):
    before=read(station/group/"measurement.json")
    each={}
    for key,name in (("tv","tv.mp4"),("radio","radio.m4a")):
        basename=group+"-"+key+".s16.gz"
        file=station/group/name
        a=before[key]
        assert sha(file.read_bytes())==a["sha256"]
        pcm=decode(file)
        if not apple:
            assert sha(pcm)==a["pcm_s16le_sha256"]
            with gzip.open(out/basename,"wb",compresslevel=1) as z:z.write(pcm)
            print(basename,len(pcm),sha(pcm),flush=True)
            continue
        b=read(mac/group/"measurement.json")[key]
        assert a["sha256"]==b["sha256"] and sha(pcm)==b["pcm_s16le_sha256"]
        with gzip.open(originals/basename,"rb") as z:ref=z.read()
        assert sha(ref)==a["pcm_s16le_sha256"] and len(pcm)==len(ref)
        channels=int(next(x for x in a["streams"] if x["codec_type"]=="audio")["channels"])
        assert channels==2
        x=memoryview(ref).cast("h");y=memoryview(pcm).cast("h")
        counts=[Counter(),Counter()]
        for ch in range(channels):
            counts[ch].update(cv-rv for cv,rv in zip(y[ch::channels],x[ch::channels],strict=True))
        delta=counts[0]+counts[1]
        assert delta.total()==len(x)
        rms=math.sqrt(sum(v*v*cnt for v,cnt in delta.items())/len(x))
        each[key]=dict(sha256=a["sha256"],linux=sha(ref),apple=sha(pcm),length=len(x),channels=channels,
            different=len(x)-delta[0],histogram=delta,left=counts[0],right=counts[1],max_abs=max(map(abs,delta)),
            rms_dbfs=round(20*math.log10(rms/32768),3) if rms else None)
        print(group,key,each[key],flush=True)
    metadata["values"][group]=each
if apple:
    (out/"differences.json").write_text(json.dumps(metadata,indent=2)+"\n")
