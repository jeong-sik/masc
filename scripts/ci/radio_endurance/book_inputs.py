"""Retrieve only known test-station artifacts and verify run identities."""
from pathlib import Path
import json,os,subprocess,sys,re

folder=Path(sys.argv[1])
repo=os.environ["GITHUB_REPOSITORY"]
source=os.environ["SOURCE"]
assert re.fullmatch("[a-f0-9]{40}",source)
runs=json.loads(os.environ["SOURCE_RUNS"])
item=folder/"source-runs.json"
expected={
    "ordered":("radio-buffer","srt-delay","1f668c844eff2550f1a9f2e478fce7762463a6fd"),
    "impairment":("radio-buffer","srt-delay","35f4e8f7e642587fd6f76442afdc0cedc1a5839d"),
    "storage":("radio-reopen","reopened",source),
    "programme":("radio-archive","archive","f6bc7c5bbccd6c5842dfaf1ec303cc2a3e55a0ed"),
    "input":("radio-input","input","7b2cd29f83b66272f1bd842a3581af99d9ae028d"),
    "updated":("radio-input","input","b3ec66659e4a9afe1027188f9e27cc5fe8113735"),
    "negative":("radio-rolling","rolling","c35c13486f4e3ebbbbf738589e53cadab8ba8e21"),
    "positive":("radio-rolling-mac","rolling","c35c13486f4e3ebbbbf738589e53cadab8ba8e21"),
}
if "native" in runs:
    assert str(runs["native"])==os.environ["AIR_RUN"]
    expected["native"]=("radio-shift","native-receipt",source)
if "fine" in runs:
    expected["fine"]=("radio-fine","fine",source)
if "story" in runs:
    feature_source="3bc9495cec6243ef38c778a45be65dfc82e44057"
    expected["story"]=("radio-viewer","viewer",feature_source)
    expected["speech"]=("radio-recognition","speech",feature_source)
assert set(runs)==set(expected)
record={}
def fetch(key,identifier,title,prefix,sha):
    assert str(identifier).isdigit()
    path=folder/key
    meta=json.loads(subprocess.check_output(["gh","api","repos/"+repo+"/actions/runs/"+str(identifier)]))
    assert meta["conclusion"]=="success" and meta["head_branch"]=="verify/radio-aircheck-av"
    assert meta["display_title"] in [t+" · "+sha for t in title]
    subprocess.run(["gh","run","download",str(identifier),"--repo",repo,"--name",prefix+"-"+sha,"--dir",str(path)],check=True)
    if key=="story":
        refs=[(path/"masc-radio"/"source.txt").read_text().split()[0],(path/"viewer-source.txt").read_text().strip()]
    else:
        refs=(path/"source.txt").read_text().split()
    assert refs[0]==sha and refs[-1]==meta["head_sha"]
    record[key]=dict(run=int(identifier),url=meta["html_url"],timestamp=meta["created_at"],sha=sha,driver=refs[-1])
    print(key,record[key],flush=True)
fetch("studio",os.environ["AIR_RUN"],["radio-trial","radio-shift"],"shift",source)
for key,(title,prefix,sha) in expected.items():
    fetch(key,runs[key],[title,"radio-trial"] if key=="native" else [title],prefix,sha)
item.write_text(json.dumps(record,indent=2)+"\n")
