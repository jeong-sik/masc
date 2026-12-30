"""Create a portable viewing copy from the aircheck, with no edits to either recording."""
import datetime
import hashlib
import json
import os
import shutil
import subprocess
import sys
from array import array
from pathlib import Path

source = Path(sys.argv[1])
show = Path(sys.argv[2])
recording = show / "recording"
recording.mkdir(mode=0o700, parents=True)
def load(name):
    return json.loads((source/name).read_text())

def copy(name):
    shutil.copyfile(source/name, show/name)

for file in ["source.txt", "model.txt", "script.json", "received.json", "takes.json",
             "snapshots.json", "recording/measurement.json", "recording/index.html"]:
    copy(file)

sha, trial = (source/"source.txt").read_text().split()
assert sha == os.environ["SOURCE"]
raw = load("recording/measurement.json")
matches = load("received.json")
turns = load("script.json")
actions = load("takes.json")
ancestors = matches["voice_waveforms"]
feature = (source / "streams.json").is_file()
assert len(ancestors) == len(turns) == len(actions["actions"]) == (12 if feature else 5)
assert not actions["errors"]
for track,filename in (("tv","tv.mp4"), ("radio","radio.m4a")):
    copy("recording/"+filename)
    with (recording/filename).open("rb") as f:
        assert hashlib.file_digest(f,"sha256").hexdigest() == raw[track]["sha256"]
    assert (recording/filename).stat().st_size == raw[track]["bytes"]
assert not raw["tv"]["intervals_s"]["black"] and not raw["tv"]["intervals_s"]["freeze"]
def signal(name):
    return subprocess.check_output(["ffmpeg","-loglevel","error","-nostdin","-xerror","-threads","1",
        "-filter_threads","1","-i",str(recording/name),"-map","0:a:0","-ar","48000","-ac","2","-f","s16le","pipe:1"])

track = signal("tv.mp4")
assert track == signal("radio.m4a") and len(track)//2 == matches["matching_pcm"]
if feature:
    compare=load("streams.json")
    copy("streams.json")
    pcm_hash=hashlib.sha256(track).hexdigest()
    for name in ("tv","radio","srt","rtmp"):
        received=compare["media"][name]
        assert received["pcm"]==pcm_hash and received["samples"]==matches["matching_pcm"]
        if name in ("srt","rtmp"):
            path=recording/(name+".mp4")
            shutil.copyfile(source/name/"received.mp4",path)
            original=compare["protocols"][name]
            assert original["checked"]["verified"] and original["exit"]==0
            assert original["checked"]["receivers"][0]["sha256"]==received["sha256"]
            assert hashlib.sha256(path.read_bytes()).hexdigest()==received["sha256"]
            assert signal(name+".mp4")==track
pcm = array("h",track)
assert sys.byteorder == "little"
stereo = [(abs(a) + abs(b))/2 for a,b in zip(pcm[::2],pcm[1::2])]
def stamp(seconds):
    ms = round(seconds*1000)
    return f"{ms//3600000:02}:{ms//60000%60:02}:{ms//1000%60:02}.{ms%1000:03}"

vtt = ["WEBVTT", ""]
chapters = []
for i,line in enumerate(turns):
    hit = ancestors[i]
    assert hit["title"] == line["title"] and hit["omitted_peak"] == 0
    assert hit["correlation"] > .92 and hit["fraction"] > .96
    start = max(0,round(48000*hit["at"]))
    end = round((ancestors[i+1]["at"] if i+1<len(turns) else len(stereo)/48000)*48000)
    assert 0 <= start < end <= len(stereo)
    # Locate audible activity in 10 ms bins from the received stereo signal.
    # This is one cue per utterance. It does not infer word boundaries.
    high = [k for k in range(start,end,480) if max(stereo[k:min(k+480,end)]) >= 33]
    assert high
    begin, finish = high[0]/48000, min(end,high[-1]+480)/48000
    assert finish > begin + 2
    png = f"received-{i}.png"
    copy(png)
    subtitle = line["speaker"]+"  "+line["text"]
    vtt.extend([str(i+1),stamp(begin)+" --> "+stamp(finish),subtitle,""])
    chapters.append(dict(speaker=line["speaker"],title=line["title"],scene=actions["actions"][i]["scene"],
        text=line["text"],from_s=round(begin,4),to_s=round(finish,4),image=png,correlation=hit["correlation"]))
(show/"speakers.ko.vtt").write_text("\n".join(vtt)+"\n")
video=next(s for s in raw["tv"]["streams"] if s["codec_type"]=="video")
when=datetime.datetime.fromisoformat(raw["started"]).astimezone(datetime.timezone(datetime.timedelta(hours=9)))
data=dict(station="MASC Radio",name="방송실의 두 사람" if feature else "새벽 산책",chapters=chapters,recorded=when.strftime("%Y. %m. %d · %H:%M KST"),
    sha=sha,driver=trial,run=os.environ["AIR_RUN"],pcm=matches["matching_pcm"],
    pcm_sha=hashlib.sha256(track).hexdigest(),media=raw["tv"],radio=raw["radio"],
    video=video,actual_capture=raw["while_recording"])
edition=(source/"episode.json").is_file()
if edition:
    for file in ["episode.json","episode.ko.vtt","episode.ko.mp4","listener.wav","listening.json","mobile.json",
                 "readback.vtt","recording/capture.json","onair.json"]:
        copy(file)
    heard=load("listening.json")
    mobile=load("mobile.json")
    captions=load("episode.json")
    assert captions["source"]==raw["tv"]["sha256"]
    for file,digest in [("episode.ko.mp4",captions["movie"]),("listener.wav",heard["sha256"])]:
        assert hashlib.sha256((show/file).read_bytes()).hexdigest()==digest
    assert not mobile["errors"] and not mobile["programmeGaps"] and mobile["selected"]==len(chapters)
    for i,row in enumerate(mobile["turns"]):
        assert row["label"] and chapters[i]["title"] in row["label"] and row["name"]==chapters[i]["speaker"]
        shot=f"listener-{i+1}.png"
        copy(shot)
        chapters[i]["listener"]=shot
    gap=captions["pause"]
    assert gap in raw["tv"]["intervals_s"]["silence"] and gap[1]>gap[0]
    lo,hi=round(48000*(gap[0]-1.5)),round(48000*(gap[1]+1.5))
    assert 0<lo<hi<len(stereo)
    profile=[max(stereo[k:k+480]) for k in range(lo,hi,480)]
    selected=raw["tv"]["intervals_s"]["silence"].index(gap)
    overlap=raw["input_overlaps"]["tv"][selected]
    data.update(name="사라진 3초",episode=dict(pause=gap,start=lo/48000,end=hi/48000,
        waveform=profile,aligned=overlap,rate=heard["rate"],samples=heard["samples"],count=heard["snapshots"],
        gaps=mobile["programmeGaps"],startup=mobile["missing"],inputs=len(raw["input_silence"]["intervals"])))
    if (source/"output-comparison.json").is_file():
        monitor=load("output-comparison.json")["summary"]
        for file in ["device.wav","output-comparison.json","devices.txt"]:
            copy(file)
        assert hashlib.sha256((show/"device.wav").read_bytes()).hexdigest()==monitor["sha256"]
        assert heard["sha256"]==monitor["reference"]
        data["episode"]["device"]=monitor
story = (source/"research.json").exists()
if story:
    record=load("research.json")
    plays=load("onair.json")
    assert edition and record["title"]=="누구의 삼 분" and not record["unrelated_approvals"]
    assert len(record["pairs"])==6 and len(plays)==len(chapters)==12
    for i,part in enumerate(plays):
        assert bool(part["is_panel"])==bool(i%2)
        assert part["id"]==record["pairs"][i//2]["answer" if i%2 else "question"]
        assert part["speaker"]==chapters[i]["speaker"] and part["title"]==chapters[i]["title"]
        chapters[i]["role"]="손님" if part["is_panel"] else "진행"
    data["name"]=record["title"]
    data["research"]=record
    copy("research.json")
    for n in (3,6,9,12):
        copy(f"phone-{n}.png")
text=json.dumps(data,allow_nan=False,ensure_ascii=False,indent=2)
(show/"cues.json").write_text(text+"\n")
template=Path(__file__).with_name("dialogue.html" if story else "episode.html" if edition else "feature.html" if feature else "replay.html").read_text()
(show/"index.html").write_text(template.replace("/*REPLAY_DATA*/",text.replace("<","\\u003c")))
print(dict(when=data["recorded"],source=sha,pcm=data["pcm_sha"],video=video,chapters=[(k["from_s"],k["to_s"]) for k in chapters]))
