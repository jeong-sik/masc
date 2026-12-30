"""Exercise the actual caption CLI on earlier, independently received files."""
import hashlib,json,os,subprocess,sys,shutil
from pathlib import Path

source,late,out=map(Path,sys.argv[1:])
def read(file):return json.loads(file.read_text())
def signed(p):
    with p.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def write(file,item):(out/file).write_text(json.dumps(item,ensure_ascii=False,allow_nan=False,indent=2)+"\n")
def decoded(file):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",
        "-i",str(file),"-map","0:a:0","-c:a","pcm_s16le","-f","hash","-hash","sha256","pipe:1"]).decode().strip().split("=")[1]

checks=[]
def call(case,original,captions,folder,expected,*,name="사라진 3초",language="kor"):
    cmd=[sys.executable,"-B","scripts/radio-caption.py","--recording",str(original),"--captions",str(captions),
         "--language",language,"--title",name,"--out",str(folder)]
    response=subprocess.run(cmd,timeout=140,capture_output=True,text=True)
    item=dict(case=case,expected=expected,exit=response.returncode,err=response.stderr[-680:])
    checks.append(item)
    write("checks.json",checks)
    print(case, item,flush=True)
    assert response.returncode==expected and "Traceback" not in response.stderr
    if expected:
        if case!="exists":assert not folder.exists()
        return
    data=read(folder/"captions.json")
    item.update(json.loads(response.stdout))
    report=read(original/"measurement.json")
    assert signed(original/"tv.mp4")==data["sources_sha256"]["tv"]==report["tv"]["sha256"]
    assert signed(original/"radio.m4a")==data["sources_sha256"]["radio"]==signed(folder/"radio.m4a")==report["radio"]["sha256"]
    assert signed(original/"measurement.json")==data["sources_sha256"]["measurement"]
    assert signed(captions)==data["sources_sha256"]["captions"]
    for key,sha in data["files_sha256"].items():assert signed(folder/key)==sha
    streams=json.loads(subprocess.check_output(["ffprobe","-v","error","-show_streams","-count_packets","-of","json",str(folder/"tv.mp4")]))["streams"]
    assert [(s["codec_type"],s["codec_name"]) for s in streams]==[("video","h264"),("audio","aac"),("subtitle","mov_text")]
    assert streams[2]["tags"]["language"]==language
    item.update(pcm={},subtitles=streams[2]["tags"]["language"])
    for key,filename in [("tv","tv.mp4"),("radio","radio.m4a")]:
        assert decoded(folder/filename)==decoded(original/filename)==report[key]["pcm_s16le_sha256"]
        item["pcm"][key]=decoded(folder/filename)
    for stream,selector in zip(streams[:2],["v:0","a:0"]):
        assert item["matched_packets"][selector]["count"]==int(stream["nb_read_packets"])
    assert len(data["cues"])==item["captions"]
    write("checks.json",checks)
    return data

assert read(source/"streams.json")["source"]==(source/"source.txt").read_text().split()[0]
recording=source/"recording"
tv=recording/"tv.mp4"
captions=source/"episode.ko.vtt"
meta=read(source/"episode.json")
assert signed(tv)==meta["source"] and signed(captions)==meta["vtt"]
episode=out/"episode"
test=source/"probe.vtt"
sample="WEBVTT\n\n00:00:00.120 --> 00:00:00.420\n기준음\n\n00:00:00.600 --> 00:00:01.400\n[잠시 쉼]\n"
test.write_text(sample)
fault=source/"invalid.vtt"
for case,contents in [("unordered",sample.replace("00:00:00.600","00:00:00.300")),
    ("end",sample.replace("00:00:01.400","00:12:01.400")),("empty","WEBVTT\n\n"),
    ("unpaired",sample.replace("00:00:00.120","00:00:00.002")),("styled",sample.replace("기준음","<b>시험</b>")),
    ("zero",sample.replace("00:00:00.420","00:00:00.120")),("tag",sample.replace("기준음","</script>"))]:
    fault.write_text(contents)
    call(case,late,fault,out/"no",1)
call("invalid-language",late,test,out/"no",1,language="Korean")
bad=source/"poor"
bad.mkdir()
for original in ["measurement.json","tv.mp4","radio.m4a"]:shutil.copyfile(late/original,bad/original)
for key,value in [("capture_verified",False),("publisher_check","unavailable"),("audio_match",False)]:
    doc=read(late/"measurement.json")
    doc[key]=value
    (bad/"measurement.json").write_text(json.dumps(doc))
    call(key,bad,test,out/"no",1)
doc=read(late/"measurement.json")
doc["programme_check"]={}
(bad/"measurement.json").write_text(json.dumps(doc))
call("incomplete",bad,test,out/"no",1)
shutil.copyfile(late/"measurement.json",bad/"measurement.json")
for filename in ("radio.m4a","tv.mp4"):
    with (bad/filename).open("ab") as f:f.write(b"additional")
    call(filename,bad,test,out/"no",1)
    shutil.copyfile(late/filename,bad/filename)
call("exists",late,test,bad,1)
assert signed(late/"tv.mp4")==signed(bad/"tv.mp4")
owner='확인 </script><img src="never" onerror="throw 1">'
offset=call("late",late,test,out/"late",0,name=owner)
assert offset["radio_offset_ms"]==16 and "00:00:00.136 --> 00:00:00.436" in (out/"late"/"radio.vtt").read_text()
view=call("programme",recording,captions,episode,0)
assert view["radio_offset_ms"]==0 and len(view["cues"])==13
assert view["cues"][5]["text"]=="[두 사람이 잠시 쉬어 갑니다]"
for i,cue in enumerate(meta["cues"]):
    row=view["cues"][i+int(i>4)]
    assert row["text"]==cue["speaker"]+" · "+cue["text"]
    for k in ["begin","end"]:assert abs(row[k]-cue[k]*1000)<=.5
write("checks.json",checks)
print("media",checks[-2:],flush=True)
