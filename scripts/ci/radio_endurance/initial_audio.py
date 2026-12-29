"""Exercise the picture==0 receiver comparison using original real MP4s."""
import sys,hashlib,json,subprocess
from pathlib import Path
sys.path.insert(0,str(Path.cwd()/"addons/tests"))
from radio_link_receivers import packets,fingerprints,inspect_link
data,out=map(Path,sys.argv[1:3])
def sha(file):
    with file.open('rb') as f:return hashlib.file_digest(f,"sha256").hexdigest()
summary=[]
def report(row):
    summary.append(row)
    print("initial AAC",row,flush=True)
    (out/"initial.json").write_text(json.dumps(summary,indent=2)+"\n")
for name,fps in (('firefox',12),('chromium',30)):
    folder=data/name
    tv=folder/"recording/tv.mp4"
    measure=json.loads((tv.parent/'measurement.json').read_text())
    assert sha(tv)==measure["tv"]["sha256"]
    source=packets(tv)
    original=fingerprints(tv)
    for lane in ("interrupted","srt-interrupted","srt","rtmp","rtmp-slow"):
        path=folder/(lane+".mp4")
        receipt=dict(engine=name,lane=lane,master=measure["tv"]["sha256"],file=sha(path),lost=0)
        inspect_link(path,tv,source,original,fps,receipt)
        assert receipt["source_aac_index"]==0 and receipt["video"]["first_match_s"]==0
        assert receipt["video"]["contiguous_matches"]==fps*(4 if lane.endswith("interrupted") else 16)
        assert receipt["audio"]["contiguous_matches"]==(188 if lane.endswith("interrupted") else 750)
        report(receipt)
        if not lane.endswith("interrupted"):continue
        # In these files the first AAC and video start about one block
        # apart. The remaining first AAC may still round to less than a block.
        changed=out/(name+"-"+lane+"-lost.mp4")
        subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-n","-copyts","-i",path,
            "-map","0","-c","copy","-bsf:a",r"noise=amount=0:drop=lt(n\,1)","-avoid_negative_ts","disabled",changed],check=True)
        before,after=packets(path),packets(changed)
        def hashes(rows,key):return [r["data_hash"] for r in rows[key]]
        assert hashes(before,"video")==hashes(after,"video") and hashes(before,"audio")[1:]==hashes(after,"audio")
        check=dict(engine=name,lane=lane,lost=1,master=measure["tv"]["sha256"],file=sha(changed))
        try:
            inspect_link(changed,tv,source,original,fps,check)
        except AssertionError as exc:
            check["refused"]=exc.args[0]
            report(check)
            assert check["video"]["contiguous_matches"]==fps*4 and check["video"]["first_match_s"]==0
            assert check["audio"]["received"]==187 and check["refused"][2]==1
        else:raise AssertionError("A leading packet was lost")
assert len(summary)==14 and sum(bool(row.get("refused")) for row in summary)==4
