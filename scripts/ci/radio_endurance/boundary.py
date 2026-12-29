"""Characterize framehash rounding against the unchanged recordings, including the last packet."""
from pathlib import Path
import concurrent.futures,hashlib,json,os,subprocess,sys
from itertools import pairwise
from fractions import Fraction
tour,files,out=map(Path,sys.argv[1:])
def read(path):return json.loads(path.read_text())
def save(name,content):(out/name).write_text(json.dumps(content,indent=2)+"\n")
def digest(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def rows(data):
    table=[line.split(",") for line in data.splitlines() if line and not line.startswith("#")]
    unit=next(line.split()[-1] for line in data.splitlines() if line.startswith("#tb 0:"))
    ticks=[int(line[2]) for line in table]
    unit_time=Fraction(unit)
    hashes=[line[-1].strip() for line in table]
    return dict(unit=unit,frames=len(hashes),first=ticks[0],last=ticks[-1],first_s=float(ticks[0]*unit_time),
        last_s=float(ticks[-1]*unit_time),first_hash=hashes[0],last_hash=hashes[-1],
        gaps=sum((b-a)*unit_time!=Fraction(1,30) for a,b in pairwise(ticks))),hashes
rec=read(tour/"report.json")
clips=read(tour/"files.json")
assert len(clips)==30 and rec["source"]==os.environ["SOURCE"] and rec["gap_count"]==0
ref,original=rows((tour/"video.sha256").read_text())
assert len(original)==rec["frames"]
report=dict(source=os.environ["SOURCE"],original_run=os.environ["AIR_RUN"],live=ref,files=[],comparisons=[])
print("live",ref,flush=True)
def inspect(clip):
    index=clip["minute"]-1
    assert clip["name"]==f"minute-{index:02d}.mp4"
    path=files/clip["name"]
    assert digest(path)==clip["sha256"] and path.stat().st_size==clip["bytes"]
    probe=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1","-select_streams","v",
        "-show_packets","-show_entries","packet=pts_time,duration_time","-of","json",str(path)]))["packets"]
    return dict(name=clip["name"],packets=len(probe),first=probe[0],last=probe[-1],
        gaps=sum(abs(float(b["pts_time"])-float(a["pts_time"])-1/30)>.0001 for a,b in pairwise(probe)))
report["files"]=[inspect(c) for c in clips]
save("boundary.json",report)
print("packets",sum(x["packets"] for x in report["files"]),report["files"][0],report["files"][-1],flush=True)
def decode(index,kind):
    path=files/clips[index]["name"]
    flags=[] if kind=="unbounded" else ["-t","60"]
    tb=[] if kind!="precise" else ["-enc_time_base:v","1:90000"]
    command=["ffmpeg","-nostdin","-hide_banner","-v","error","-xerror","-threads","2","-filter_threads","1",
        "-i",str(path),"-map","0:v:0",*flags,"-vf","scale=64:36:flags=area,format=yuv420p",
        "-fps_mode:v","passthrough","-c:v","rawvideo","-threads:v","1",*tb,"-f","framehash","-hash","sha256","-"]
    raw=subprocess.check_output(command,text=True)
    info,hashes=rows(raw)
    if index==0 or index==29:(out/f"{index}-{kind}.sha256").write_text(raw)
    return dict(name=path.name,setting=kind,**info),hashes
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
    for i in (0,29):
        trials=[pool.submit(decode,i,k) for k in ("unbounded","default","precise")]
        base=trials[0].result()[1]
        for job in trials:
            row,values=job.result()
            row["equal_prefix"]=base[:len(values)]==values
            report["comparisons"].append(row)
            save("boundary.json",report)
            print("experiment",row,flush=True)
    remaining=list(range(1,29))
    middle=list(pool.map(lambda i:decode(i,"unbounded"),remaining))
all_hashes=rows((out/"0-unbounded.sha256").read_text())[1]
for row,values in middle:all_hashes.extend(values)
all_hashes.extend(rows((out/"29-unbounded.sha256").read_text())[1])
(out/"all.txt").write_text("\n".join(all_hashes)+"\n")
report["unbounded"]=len(all_hashes)
report["packet_count"]=sum(x["packets"] for x in report["files"])
report["matching"]=sum(a==b for a,b in zip(original,all_hashes))
report["extra"]=all_hashes[len(original):][:5]
report["empty_or_wrong"]=[i for i,(a,b) in enumerate(zip(original,all_hashes)) if a!=b][:10]
save("boundary.json",report)
print("reopened",{k:v for k,v in report.items() if k not in ("comparisons","files")},flush=True)
assert report["packet_count"]==report["unbounded"]==54000
assert report["matching"]==len(original)
assert all(x["packets"]==1800 and not x["gaps"] for x in report["files"])
assert all(x["frames"]==1800 and not x["gaps"] and x["equal_prefix"] for x in report["comparisons"] if x["setting"]!="default")
