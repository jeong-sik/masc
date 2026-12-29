"""Repeat all recording comparisons, then isolate clock, AAC and decoded PCM controls."""
import json
import sys
import hashlib
import subprocess
import shutil
from pathlib import Path

sys.path.insert(0, str(Path.cwd() / "addons/tests"))
from radio_link_receivers import compare, packets, fingerprints, check_audio

root, out = map(Path, sys.argv[1:3])

def digest(f):
    with f.open('rb') as input:
        return hashlib.file_digest(input, 'sha256').hexdigest()

proof = {"profiles": {}, "controls": []}
def save():
    (out / 'summary.json').write_text(json.dumps(proof, indent=2) + '\n')

for name, fps in (("webkit", 24), ("firefox", 12), ("chromium", 30)):
    folder = root / name
    receipt = json.loads((folder/'links.json').read_text())
    master = folder / 'recording' / 'tv.mp4'
    tag = json.loads((master.parent/'measurement.json').read_text())['tv']['sha256']
    assert digest(master) == tag
    proof["profiles"][name] = {"master":tag,"inputs":{
        r["name"]:digest(folder/(r["name"]+'.mp4')) for r in receipt}}
    shutil.copy2(folder/'links.json',out/(name+'-before.json'))
    compare(folder, fps, receipt)
    assert len(receipt) == 5 and all(r["source_aac_index"] == (95 if name == "webkit" else 0) for r in receipt)
    for tag in ('links','rtmp-receipt','srt-receipt'):
        shutil.copy2(folder/(tag+'.json'), out/(name+'-'+tag+'.json'))
    proof["profiles"][name]["verified"] = len(receipt)
    save()

folder = root / 'webkit'
master = folder / 'recording/tv.mp4'
good = folder / 'srt.mp4'
base = packets(master)
source_pcm = fingerprints(master)[1]
images, pcm = fingerprints(good)
received = packets(good)
picture = 48
assert check_audio(master,base,received,picture,source_pcm,pcm) == (95,750)
args = ["ffmpeg","-nostdin","-loglevel","error","-xerror","-threads","1"]
def run(*a):
    subprocess.run([*args, *a], check=True)
def control(label, file, changed=None):
    obs = packets(file)
    video, audio = fingerprints(file)
    assert len(video)==len(images)==384 and video == images
    assert len(obs["audio"])==len(received["audio"])==750, (label,len(obs["audio"]))
    shifted = float(obs["audio"][0]["pts_time"]) - float(received["audio"][0]["pts_time"])
    same = sum(i["data_hash"]==j["data_hash"] for i,j in zip(obs["audio"],received["audio"]))
    if changed is not None:
        audio[changed] = "0"*64
    try:
        check_audio(master, base, obs, picture, source_pcm, audio)
    except AssertionError as error:
        cause = error.args[0]
        assert cause[0] == ("AAC payload" if changed is None else "decoded PCM"), cause
        record = dict(label=label,sha256=digest(file),video_equal=len(video),aac_equal=same,
           received=len(obs['audio']),shift_us=round(shifted*1e6),mutated_hash=changed,refused=cause)
        proof['controls'].append(record)
        print('refused',record,flush=True)
        save()
        return record
    raise AssertionError(label+' was accepted')

control('first decoded hash',good,0)
control('last decoded hash',good,749)
offset = out/'shifted.mp4'
run('-i',good,'-itsoffset','0.050','-i',good,'-map','0:v:0','-map','1:a:0','-c','copy',offset)
delay=control('audio 50ms late',offset)
assert delay['shift_us']==50000 and delay['aac_equal']==750
reencoded=out/'quiet.m4a'
run('-i',good,'-map','0:a:0','-af','volume=0.5','-c:a','aac',reencoded)
trimmed=out/'quiet-trimmed.m4a'
run('-i',reencoded,'-ss','0','-map','0:a:0','-c:a','copy','-frames:a','750','-avoid_negative_ts','make_zero',trimmed)
quiet=out/'quiet.mp4'
run('-i',good,'-itsoffset',str(received['audio'][0]['pts_time']),'-i',trimmed,
    '-map','0:v:0','-map','1:a:0','-c','copy',quiet)
level=control('audio at half gain',quiet)
assert level['shift_us']==0 and level['aac_equal']<750
assert len(proof['controls']) == 4
save()
