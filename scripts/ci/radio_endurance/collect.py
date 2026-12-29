"""Retrieve the immutable evidence for one head, without running any code from it."""
import json,os,re,subprocess,sys
from pathlib import Path

root=Path(sys.argv[1])
source=os.environ["SOURCE"]
merged=os.environ["MERGED"]
assert re.fullmatch(r"[a-f0-9]{40}",merged)
assert re.fullmatch(r"[a-f0-9]{40}",source)
repo=os.environ["GITHUB_REPOSITORY"]
sources=json.loads(os.environ["SOURCE_RUNS"])
jobs={"tour":("radio-tour","tour"),"watch":("radio-viewer","viewer"),
      "r":("radio-output","radio-output"),"s":("radio-full","endurance"),
      "sync":("radio-sync","audio"),"reserve":("radio-reserve","paths"),
      "stop":("radio-stop","stops"),"repeat":("radio-repeat","repeat")}
later={"aligned":("radio-aligned","radio-aligned"),"visitors":("radio-visitors","visitors"),"load":("radio-load","load")}
jobs.update(later)
assert set(sources)==set(jobs)
def fetch(run,artifact,folder,ref=source):
    subprocess.run(["gh","run","download",str(run),"--repo",repo,"--name",artifact+"-"+ref,
        "--dir",str(folder)],check=True,timeout=200)
for label,(job,artifact) in jobs.items():
    ref=merged if label in later else source
    run=sources[label]
    assert type(run) is int and run>0
    raw=json.loads(subprocess.check_output(["gh","api",f"repos/{repo}/actions/runs/{run}"]))
    assert raw["conclusion"]=="success" and raw["display_title"]==job+" · "+ref
    assert raw["head_branch"]=="verify/radio-aircheck-av" and raw["event"]=="workflow_dispatch"
    print("collect",label,run,raw["head_sha"],flush=True)
    folder=root/label
    fetch(run,artifact,folder,ref)
    path=folder/"masc-radio" if label=="watch" else folder
    assert (path/"source.txt").read_text().splitlines()[0]==ref
    driver=(folder/"viewer-source.txt").read_text().strip() if label=="watch" else (path/"source.txt").read_text().splitlines()[-1]
    assert driver==raw["head_sha"],(label,driver,raw["head_sha"])
fetch(sources["tour"],"minute-files",root/"files")
