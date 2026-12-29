"""Open the previously measured MP4 and reuse only verified video transition labels."""
import hashlib,json,os,re,subprocess,sys
from pathlib import Path
from tone_edges import compare
root,out=map(Path,sys.argv[1:])
repo=os.environ["GITHUB_REPOSITORY"]
source=os.environ["SOURCE"]
assert re.fullmatch("[a-f0-9]{40}",source)
def read(p):return json.loads(p.read_text())
def digest(p):
    with p.open("rb") as fp:return hashlib.file_digest(fp,"sha256").hexdigest()
def fetch(n,name,titles,dest):
    assert str(n).isdecimal()
    result=json.loads(subprocess.check_output(["gh","api","repos/"+repo+"/actions/runs/"+str(n)]))
    assert result["conclusion"]=="success" and result["head_branch"]=="verify/radio-aircheck-av"
    assert result["display_title"] in [t+" · "+source for t in titles]
    subprocess.run(["gh","run","download",str(n),"--repo",repo,"--name",name+"-"+source,"--dir",dest],check=True)
    return result["head_sha"]
ref=root/"reopened";media=root/"minutes"
air=os.environ["AIR_RUN"]
driver=fetch(air,"reopened",["radio-reopen"],ref)
receipt=read(ref/"summary.json")
assert receipt["sha"]==source and (ref/"source.txt").read_text().split()==[source,driver]
assert receipt["air_driver"]==fetch(receipt["air_run"],"shift-files",["radio-trial","radio-shift"],media)
rows=read(ref/"minutes.json")
assert len(rows)==receipt["minutes"]
for i,f in enumerate(rows):
    assert f["name"]=="minute-%02d.mp4"%i and digest(media/f["name"])==f["sha256"]
print("verified",len(rows),flush=True)
ff=["ffmpeg","-hide_banner","-nostdin","-v","error","-xerror","-threads","1"]
concat=media/"order.ffconcat"
concat.write_text("ffconcat version 1.0\n"+"".join("file "+f["name"]+"\nduration 60.000000\n" for f in rows))
pcm=root/"audio.s16le"
subprocess.run([*ff,"-f","concat","-safe","1","-auto_convert","0","-i",str(concat),
   "-map","0:a:0","-c:a","pcm_s16le","-ar","48000","-ac","2","-f","s16le",str(pcm)],check=True)
rate=48000*2*2
h=hashlib.sha256()
with pcm.open("rb") as fp:
    for i in range(len(rows)*60):
        block=fp.read(rate)
        assert len(block)==rate
        h.update(block)
    remaining=fp.read()
assert h.hexdigest()==receipt["pcm"]["sha256"]
assert hashlib.sha256(remaining).hexdigest()==receipt["pcm"]["padding_sha256"]
edges=read(ref/"edges.json")
titles=read(ref/"title-frames.json")["transitions"]
summary=compare(root,pcm,edges,titles,out)
(out/"timing.json").write_text(json.dumps(dict(source=source,origin=receipt["air_run"],reader=int(air),driver=driver,
       matched=receipt["pcm"],measured=summary),indent=2)+"\n")
