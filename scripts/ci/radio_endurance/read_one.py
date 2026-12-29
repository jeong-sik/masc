"""Re-read the actual TV and radio captured by the run whose post-capture wait expired."""
from pathlib import Path
from unittest.mock import patch
import json,os,runpy,subprocess,sys,time,resource
folder=Path(sys.argv[1])/"recording"
out=Path(sys.argv[2])
reader=runpy.run_path("scripts/radio-aircheck.py")["measure"]
settings=dict(width=1920,height=1080,fps=30,channels=2)
commands=[]
summary=dict(source=os.environ["SOURCE"],run=os.environ["SOAK"],settings=settings,
    previous_report=(folder/"measurement.json").exists(),trials=[],cpus=os.cpu_count(),original_recording=os.environ["OLD"])
def stamp():
    row=resource.getrusage(resource.RUSAGE_CHILDREN)
    return time.monotonic(),row.ru_utime+row.ru_stime
def elapsed(a):
    b=stamp()
    return [round(y-x,4) for x,y in zip(a,b)]
run=subprocess.run
def instrument(args,*rest,**kw):
    command=list(args)
    name="metadata"
    if "ffmpeg" in command:
        name="tv" if "-vf" in command else "audio"
        if name=="tv":
            command[command.index("-threads")+1]=str(threads)
    elif "-count_frames" in command:name="count"
    at=stamp()
    result=run(command,*rest,**kw)
    wall,cpu=elapsed(at)
    commands.append(dict(pass_name=name,elapsed=wall,cpu=cpu))
    return result
for threads in (int(sys.argv[3]),):
    commands=[]
    at=stamp()
    with patch("subprocess.run",instrument):
        item={key:reader(folder/name,300,settings,video=key=="tv") for key,name in [("tv","tv.mp4"),("radio","radio.m4a")]}
    clock,cpu=elapsed(at)
    if not summary["trials"]:summary["measurements"]=item
    result=dict(threads=threads,commands=commands,elapsed=clock,cpu=cpu,same_as_baseline=(summary["measurements"]==item),
        same_audio=item["tv"]["pcm_s16le_sha256"]==item["radio"]["pcm_s16le_sha256"])
    summary["trials"].append(result)
    (out/"trial.json").write_text(json.dumps(summary,ensure_ascii=False,indent=2)+"\n")
    print("trial",json.dumps(result),flush=True)
    assert result["same_as_baseline"] and result["same_audio"] and not summary["previous_report"]
