"""Compare the exact late join on which the independent PCM check failed."""
import os,subprocess,json,hashlib,tempfile,sys
from pathlib import Path
from array import array
from collections import Counter
origin,dest=map(Path,sys.argv[1:3])
key=origin/"webkit"
master=key/"recording"/"tv.mp4"
report=json.loads((key/"recording"/"measurement.json").read_text())
assert hashlib.sha256(master.read_bytes()).hexdigest()==report["tv"]["sha256"]
links=json.loads((key/"links.json").read_text())
def encode(path):
    rows=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_packets","-show_data_hash","sha256",
          "-show_entries","packet=codec_type,pts_time,data_hash","-of","json",str(path)]))["packets"]
    return {k:[p for p in rows if p["codec_type"]==k] for k in ("video","audio")}
common=["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1"]
def decode(file):
    pcm=subprocess.check_output([*common,"-i",str(file),"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","pipe:1"])
    return array("h",pcm)
full=encode(master)
samples=decode(master)
def dig(p):return [r["data_hash"] for r in p]
def difference(a,b):
    assert len(a)==len(b),(len(a),len(b))
    diff=[p-q for p,q in zip(a,b)]
    pos=[i for i,x in enumerate(diff) if x]
    return dict(values=len(a),different=len(pos),peak=max(map(abs,diff)),first=pos[0] if pos else None,last=pos[-1] if pos else None,
        blocks=sum(any(diff[i:i+1024]) for i in range(0,len(a),1024)),histogram=Counter(diff).most_common(9))
def clock(t):return float(t[0]["pts_time"])
summary=[]
for row in links:
    label=row["name"]
    path=key/(label+".mp4")
    obs=encode(path)
    a=obs["audio"]
    position=clock(full["video"])+row["video"]["first_match_s"]-clock(obs["video"])+clock(a)-clock(full["audio"])
    index=round(position*48000/1024)
    source=full["audio"][index:index+len(a)]
    match=sum(k==v for k,v in zip(dig(source),dig(a)))
    print("anchored",label,index,len(a),match,flush=True)
    # Make the cut halfway between the preceding AAC packet and this one,
    # only after selecting it from the video clock. Check the exact payloads.
    start=float(source[0]["pts_time"])-512/48000
    window=dest/(label+".m4a")
    subprocess.run([*common,"-i",str(master),"-map","0:a:0","-ss",str(start),"-c:a","copy",
          "-frames:a",str(len(a)),"-avoid_negative_ts","make_zero",window],check=True)
    extract=encode(window)["audio"]
    received=decode(path)
    fresh=decode(window)
    offset=index*1024
    r=dict(kind=label,master=report["tv"]["sha256"],received_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
         reference_index=index,join_s=row["video"]["first_match_s"],shift_ms=round(1000*(clock(source)-position),4),
         packets=len(a),bytes_matching=match,window_matches=dig(extract)==dig(source),
         continuous=difference(samples[offset:offset+len(received)],received),
         reset=difference(fresh,received) if len(fresh)==len(received) else dict(wanted=len(received),found=len(fresh)))
    print("audio",r,flush=True)
    summary.append(r)
    (dest/"audio.json").write_text(json.dumps(summary,indent=2)+"\n")
assert len(links)==5 and all(p["packets"]==p["bytes_matching"] and p["window_matches"] and p["reset"]["different"]==0 for p in summary)
