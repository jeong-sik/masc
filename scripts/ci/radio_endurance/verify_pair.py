"""Verify each independent timed file after the live channels have stopped."""
import concurrent.futures
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

def read(file):
    return json.loads(Path(file).read_text())

proof=Path("native")
proof.mkdir()
shutil.copyfile("proof/source.txt",proof/"source.txt")
streams=read("proof/transports.json")
checker=Path(sys.argv[1]).resolve(strict=True)

def verify(mode):
    row=streams[mode]
    folder=proof if mode=="srt" else proof/mode
    folder.mkdir(exist_ok=True)
    if not row["reference_requested"]:
        (folder/"skipped.txt").write_text("No second copy for "+mode+" due to free disk space.\n")
        raise RuntimeError("No reference: "+mode)
    reference=Path("source-"+mode)
    shutil.copyfile(reference/"sent.json",folder/"sent.json")
    mark=time.monotonic()
    with (folder/"check.json").open("wb") as result,(folder/"diagnostic.log").open("wb") as problems:
        outcome=subprocess.run(["/usr/bin/time","-v","-o",folder/"resource.log","timeout","11000",
              sys.executable,"-B",checker,"--reference",reference,"--received",mode+".mp4"],
              stdout=result,stderr=problems)
    elapsed=round(time.monotonic()-mark,3)
    (folder/"duration.txt").write_text(str(elapsed)+"\n")
    print("verification",mode,elapsed,"seconds",outcome.returncode,flush=True)
    data=read(folder/"check.json")
    print(mode,data,flush=True)
    receiver,=data["receivers"]
    assert outcome.returncode==0 and data["verified"] and receiver["verified"]
    assert row["result"]["reference_sha256"]==read(folder/"sent.json")["sent"]["sha256"]==data["reference"]["sha256"]
    assert data["reference"]["protocol"]==mode and data["reference"]["seconds"]==row["seconds"]
    assert row["mp4_sha256"]==receiver["sha256"] and receiver["width"]==1920 and receiver["height"]==1080
    assert receiver["video"]["matched_in_order"]==row["video"]["count"]==row["seconds"]*30
    assert receiver["audio"]["matched_in_order"]==row["aac"]["count"]==row["seconds"]*48000//1024
    return dict(elapsed=elapsed,video=receiver["video"],audio=receiver["audio"],reference=data["reference"]["sha256"],
        received=receiver["sha256"])

with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
    jobs={key:executor.submit(verify,key) for key in ("srt","rtmp")}
    outcome={name:f.result() for name,f in jobs.items()}
(proof/"pair.json").write_text(json.dumps(outcome,indent=2)+"\n")
