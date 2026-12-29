"""Repartition unchanged H.264 and AAC packets at 1800-frame boundaries for offline inspection."""
from pathlib import Path
import hashlib,json,os,subprocess,sys
from itertools import pairwise
from fractions import Fraction
def file_hash(p):
    with p.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def pieces(path):
    result=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1","-show_packets",
        "-show_streams","-show_data_hash","sha256","-show_entries",
        "packet=flags,codec_type,pts_time,dts_time,duration_time,data_hash:stream=codec_type,codec_name,start_time,time_base,nb_frames,duration",
        "-of","json",str(path)]))
    items=result["packets"]
    info={"name":path.name,"bytes":path.stat().st_size,"sha256":file_hash(path),"streams":result["streams"]}
    hashes={}
    for key,step in (("video",1/30),("audio",1024/48000)):
        packets=[r for r in items if r["codec_type"]==key]
        pts=[float(p["pts_time"]) for p in packets]
        gaps=[(i,a,b) for i,(a,b) in enumerate(pairwise(pts)) if abs(b-a-step)>.0001]
        info[key]=dict(packets=len(packets),first=packets[0],last=packets[-1],gaps=len(gaps),examples=gaps[:4])
        if key=="video":info["keyframes"]=[i for i,p in enumerate(packets) if "K" in p["flags"]]
        hashes[key]=[p["data_hash"] for p in packets]
    return info,hashes
def inspect(folder):
    info=[];hashes={"video":[],"audio":[]}
    for p in sorted(folder.glob("minute-*.mp4")):
        row,group=pieces(p)
        info.append(row)
        for key in hashes:hashes[key].extend(group[key])
    return info,hashes
def concat(folder,rows):
    path=folder/"transfer.ffconcat"
    lines=["ffconcat version 1.0"]
    for i,row in enumerate(rows):
        assert row["name"]==f"minute-{i:02d}.mp4"
        lines.append("file "+row["name"])
        # The segmenter reset each timestamp independently. Derive file spacing
        # from the recorded PTS of its first and last frames and its successor.
        if i+1<len(rows):
            t=Fraction(row["video"]["last"]["pts_time"])+Fraction(1,30)-Fraction(rows[i+1]["video"]["first"]["pts_time"])
            lines.append(f"duration {float(t):.6f}")
    path.write_text("\n".join(lines)+"\n")
    return ["-f","concat","-safe","1","-auto_convert","0","-i",str(path)]
base=["ffmpeg","-nostdin","-hide_banner","-v","error","-xerror","-threads","1","-filter_threads","1"]
def signal(args,original):
    process=subprocess.Popen([*base,*args,"-map","0:a:0","-ar","48000","-ac","2","-f","s16le","pipe:1"],stdout=subprocess.PIPE)
    h=hashlib.sha256();different=[];length=0
    for i,row in enumerate(original):
        buf=process.stdout.read(192000)
        if hashlib.sha256(buf).hexdigest()!=row["sha256"]:different.append(i)
        length+=len(buf);h.update(buf)
    extra=len(process.stdout.read())
    assert process.wait(timeout=15)==0
    return dict(sha256=h.hexdigest(),bytes=length,tail_bytes=extra,mismatch=len(different),examples=different[:10])
def split(tour,files,clips,receipt):
    clips.mkdir(parents=True,exist_ok=True)
    original=json.loads((tour/"files.json").read_text())
    measures=json.loads((tour/"report.json").read_text())
    timings=[json.loads(line) for line in (tour/"decoded.jsonl").read_text().splitlines()]
    assert len(original)==30 and len(timings)==1800
    assert measures["source"]==os.environ["SOURCE"]
    raw,hashes=inspect(files)
    assert len(raw)==30
    for a,b in zip(raw,original,strict=True):
        assert all(a[k]==b[k] for k in ("name","bytes","sha256"))
    raw_args=concat(files,raw)
    baseline=signal(raw_args,timings)
    doc=dict(source=measures["source"],run=os.environ.get("AIR_RUN"),inputs=raw,counts={k:len(s) for k,s in hashes.items()},before=baseline)
    def save():receipt.write_text(json.dumps(doc,indent=2)+"\n")
    save()
    print("input",doc["counts"],baseline,"pictures",[s["video"]["packets"] for s in raw],flush=True)
    print("first",raw[0]["audio"]["first"],raw[0]["audio"]["last"],"second",raw[1]["audio"]["first"],flush=True)
    # Only the separate inspection copies are remuxed. Do this solely for
    # the exact original stereo samples and the known constant AAC cadence.
    assert len(hashes["audio"])==84375 and all(not item["audio"]["gaps"] for item in raw)
    assert baseline["bytes"]==345600000 and not baseline["tail_bytes"] and not baseline["mismatch"]
    assert all(next(z for z in e["streams"] if z["codec_type"]=="audio")["time_base"]=="1/48000" for e in raw)
    doc["timing"]="AAC sample clock, 1024 samples per packet. The source files were left intact."
    cuts=",".join(str(i*1800) for i in range(1,30))
    subprocess.run([*base,*raw_args,"-map","0:v:0","-map","0:a:0","-c","copy","-bsf:a","setts=ts=N*1024:duration=1024",
        "-f","segment","-segment_format_options","movie_timescale=384000",
        "-reference_stream","v:0","-segment_frames",cuts,"-reset_timestamps","1",str(clips/"minute-%02d.mp4")],check=True)
    recut,observed=inspect(clips)
    doc["matches"]={}
    for k in hashes:
        want,got=hashes[k],observed[k]
        doc["matches"][k]={"expected":len(want),"observed":len(got),"same":sum(a==b for a,b in zip(want,got)),
            "identical":want==got}
    doc["outputs"]=recut
    doc["after"]=signal(concat(clips,recut),timings)
    save()
    print("results",doc["matches"],doc["after"],[s["video"]["packets"] for s in recut],flush=True)
    print("after",recut[0]["video"]["first"],recut[1]["audio"]["first"],flush=True)
    assert len(recut)==30 and all(s["video"]["packets"]==1800 and not s["video"]["gaps"] and not s["audio"]["gaps"] and s["keyframes"][0]==0 for s in recut)
    def phase(i,row):
        index=sum(x["audio"]["packets"] for x in recut[:i])
        value=float(row["audio"]["first"]["pts_time"])-float(row["video"]["first"]["pts_time"])
        expect=index*1024/48000-i*60-float(raw[0]["video"]["first"]["pts_time"])
        return round(1e6*(value-expect),3)
    doc["offset_error_us"]=[phase(i,item) for i,item in enumerate(recut)]
    save()
    print("first audio vs video phase error in microseconds",doc["offset_error_us"],flush=True)
    assert max(map(abs,doc["offset_error_us"]))<=100
    assert all(doc["matches"][k]["identical"] for k in ("video","audio"))
    assert doc["before"]==doc["after"] and doc["before"]["mismatch"]==0
    assert doc["after"]["sha256"]==measures["sha256"][0]==measures["sha256"][1]
    return [dict(name=v["name"],minute=i+1,sha256=v["sha256"],bytes=v["bytes"]) for i,v in enumerate(recut)]
if __name__=="__main__":
    tour,files,out=map(Path,sys.argv[1:4])
    clips=out.parent/"recut"
    info=split(tour,files,clips,out/"partition.json")
    (out/"files.json").write_text(json.dumps(info,indent=2))
