"""Stop a real analysis after packet capture, then verify both saved pairs away from HLS."""
import asyncio,hashlib,json,os,resource,shutil,signal,subprocess,sys,tempfile,time
from pathlib import Path
from fractions import Fraction

script=Path("scripts/radio-aircheck.py").resolve()
cli=[sys.executable,"-B",str(script)]
inputs=["capture.json","tv.mp4","radio.m4a"]
reports=["index.html","measurement.json"]
def read(p):
    return json.loads(p.read_text())
def sha(p):
    with p.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def save(p,v):
    p.write_text(json.dumps(v,indent=2,allow_nan=False)+"\n")
def no_reports(p):
    assert all(not (p/name).exists() for name in reports)

def verify(folder):
    record=read(folder/"capture.json")
    raw=record["recording"]
    data=json.dumps(raw,sort_keys=True,separators=(",",":"),allow_nan=False).encode()
    assert hashlib.sha256(data).hexdigest()==record["sha256"]
    hashes={k:sha(folder/k) for k in inputs}
    for k,file in (("tv","tv.mp4"),("radio","radio.m4a")):
        assert hashes[file]==raw["files"][k]["sha256"]
    return hashes

async def stop_measurement(station,out,children,epoch):
    await asyncio.sleep(125)
    path=out/"interrupted"
    task=await asyncio.create_subprocess_exec(*cli,"--port",str(station.port),"--channel","main","--seconds","16","--out",path,
        start_new_session=True,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
    children.append(task)
    where=Path("/proc",str(task.pid),"task",str(task.pid),"children")
    found=False
    try:
        async with asyncio.timeout(52):
            while task.returncode is None and not found:
                if (path/"capture.json").is_file():
                    for child in where.read_text().split():
                        try:
                            cmd=Path("/proc",child,"cmdline").read_bytes().split(b"\0")
                        except FileNotFoundError:
                            continue
                        if b"-progress" in cmd and b"pipe:1" in cmd and any(s.endswith(b"tv.mp4") for s in cmd):
                            observed=round(time.monotonic()-epoch,4)
                            found=True
                            break
                if not found:await asyncio.sleep(.02)
        assert found,(task.returncode,path)
    finally:
        if task.returncode is None:os.killpg(task.pid,signal.SIGKILL)
        answer,err=await task.communicate()
    assert task.returncode==-signal.SIGKILL and not answer
    no_reports(path)
    stop=dict(exit=task.returncode,capture_present=True,analysis_running=found,at_s=observed,hashes=verify(path),
              files=sorted(p.name for p in path.iterdir()),stderr=err.decode(errors="replace")[-500:])
    save(out/"interruption.json",stop)
    print("interrupted",stop,flush=True)

def controls(out,src):
    trials=[]
    with tempfile.TemporaryDirectory() as folder:
        root=Path(folder)
        baseline={key:(src/key).read_bytes() for key in inputs}
        def restore():
            for key,v in baseline.items():
                p=root/key
                p.unlink(missing_ok=True)
                p.write_bytes(v)
        for rule in ("tv.mp4","radio.m4a","receipt-clock","receipt-channel","missing","symlink","missing-decoder","flags","occupied"):
            restore()
            doc=read(root/"capture.json")
            args=[]
            if rule in ("tv.mp4","radio.m4a"):
                p=root/rule
                data=bytearray(p.read_bytes())
                data[len(data)//2]^=1
                p.write_bytes(data)
            elif rule.startswith("receipt-"):
                obs=doc["recording"]
                if rule=="receipt-channel":obs["observed"]["channel"]="another"
                else:obs["files"]["radio"]["first_aac"]+="\n"
                save(root/"capture.json",doc)
            elif rule=="missing":(root/"capture.json").unlink()
            elif rule=="symlink":
                (root/"tv.mp4").unlink()
                (root/"tv.mp4").symlink_to(src/"tv.mp4")
            elif rule=="flags":args=["--seconds","1"]
            elif rule=="occupied":(root/"measurement.json").write_text("keep me\n")
            job=subprocess.run([*cli,"--analyze",root,*args],capture_output=True,text=True,timeout=10,
                               env={**os.environ,"PATH":str(root/"no-decoder")})
            assert job.returncode==(2 if rule=="flags" else 1) and not job.stdout and "Traceback" not in job.stderr
            if rule=="occupied":
                assert (root/"measurement.json").read_text()=="keep me\n"
                (root/"measurement.json").unlink()
            no_reports(root)
            if rule=="missing-decoder":assert "ffprobe" in job.stderr
            else:assert "ffprobe" not in job.stderr
            trials.append(dict(name=rule,code=job.returncode,stderr=job.stderr.strip()[-190:]))
    save(out/"controls.json",trials)
    print("controls",trials,flush=True)

def reopen(folder,*,concurrent=False):
    assert all((folder/name).is_file() for name in inputs)
    no_reports(folder)
    hashes=verify(folder)
    data=read(folder/"capture.json")
    t=time.monotonic()
    jobs=[subprocess.Popen([*cli,"--analyze",folder],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
          for _ in range(2 if concurrent else 1)]
    answers=[]
    for job in jobs:
        result,errors=job.communicate(timeout=280)
        answers.append((job.returncode,result,errors.decode(errors="replace").strip()))
    elapsed=round(time.monotonic()-t,4)
    print("analyzed",folder.name,elapsed,[(a,len(b),c[:240]) for a,b,c in answers],flush=True)
    assert sorted(v[0] for v in answers)==([0,1] if concurrent else [0])
    if concurrent:assert all(not r and "Traceback" not in e for code,r,e in answers if code)
    report=read(folder/"measurement.json")
    assert json.loads(next(r for code,r,e in answers if not code))==report
    assert hashes==verify(folder)
    assert report["offline_analysis"] and report["capture_sha256"]==data["sha256"] and report["audio_match"]
    assert all(report[k]==v for k,v in data["recording"]["observed"].items())
    details={}
    for key,name in (("tv","tv.mp4"),("radio","radio.m4a")):
        file=folder/name
        assert report[key]["sha256"]==hashes[name]
        streams=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","2","-count_frames","-show_entries",
            "stream=codec_type,codec_name,width,height,avg_frame_rate,sample_rate,channels,nb_read_frames","-of","json",str(file)]))["streams"]
        sound=next(s for s in streams if s["codec_type"]=="audio")
        assert sound["channels"]==2 and sound["sample_rate"]=="48000" and sound["codec_name"]=="aac"
        if key=="tv":
            visual=next(s for s in streams if s["codec_type"]=="video")
            assert int(visual["nb_read_frames"])==report["seconds_requested"]*30 and Fraction(visual["avg_frame_rate"])==30
            assert visual["width"]==1920 and visual["height"]==1080 and visual["codec_name"]=="h264"
        digest=subprocess.check_output(["ffmpeg","-v","error","-xerror","-nostdin","-i",str(file),"-map","0:a:0",
            "-threads:a","1","-c:a","pcm_s16le","-f","hash","-hash","sha256","pipe:1"],text=True).strip().split("=")[1]
        assert digest==report[key]["pcm_s16le_sha256"]
        details[key]=dict(sha256=hashes[name],streams=streams,pcm=digest)
    m=report["audio_comparison"]
    if m["method"]=="aac_overlap":
        chunk=[]
        for name in inputs[1:]:
            info=json.loads(subprocess.check_output(["ffprobe","-v","error","-select_streams","a:0","-show_packets","-show_data_hash","sha256",
            "-show_entries","packet=data_hash,pts","-of","json",str(folder/name)]))["packets"]
            assert all(p["pts"]==info[0]["pts"]+i*1024 for i,p in enumerate(info))
            chunk.append([p["data_hash"] for p in info])
        assert chunk[1][1:]==chunk[0][:m["common_packets"]] and m["tv_minus_radio_samples"]==1024
    else:assert m["method"]=="pcm" and details["tv"]["pcm"]==details["radio"]["pcm"]
    assert not any(v for key in ("tv","radio") for v in report[key]["intervals_s"].values())
    return dict(seconds=report["seconds_requested"],wall=elapsed,measurement_seconds=report["measurement_seconds"],
                comparison=m,receipts=hashes,analysis_exit=[(a,c[-240:]) for a,b,c in answers],details=details)

def inspect_both(source,out,duplicate=False):
    controls(out,source/"interrupted")
    results={}
    for key in ("interrupted","recording"):
        raw=source/key
        if duplicate:
            target=out/key
            target.mkdir()
            for name in inputs:shutil.copyfile(raw/name,target/name)
        else:target=raw
        results[key]=reopen(target,concurrent=key=="interrupted")
        if duplicate:
            prior=read(raw/"measurement.json")
            current=read(target/"measurement.json")
            assert prior["capture_sha256"]==current["capture_sha256"]
            assert [prior[k]["sha256"] for k in ("tv","radio")]==[current[k]["sha256"] for k in ("tv","radio")]
            assert prior["audio_comparison"]["start_samples"]==current["audio_comparison"]["start_samples"]
            results[key]["cross_host"]={k:{"same_pcm":prior[k]["pcm_s16le_sha256"]==current[k]["pcm_s16le_sha256"],
                "lufs":[prior[k]["integrated_lufs"],current[k]["integrated_lufs"]]} for k in ("tv","radio")}
        save(out/"recovery.json",results)

if __name__=="__main__":
    src,out=map(Path,sys.argv[1:])
    assert read(src/"endurance.json")["source"]==os.environ["SOURCE"]
    inspect_both(src,out,True)
