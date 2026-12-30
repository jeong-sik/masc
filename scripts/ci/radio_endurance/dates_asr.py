"""Recognize the titles and dates in scenes one, four, five and seven independently before loading the scripts or the authors."""
import hashlib,json,os,subprocess,sys,time,unicodedata,statistics,collections
from pathlib import Path
root,cli,models,out=map(Path,sys.argv[1:])
assert (root/"source.txt").read_text().splitlines()[0]==os.environ["SOURCE"]
assert (root/"source.txt").read_text().splitlines()[1]==os.environ["READ_DRIVER"]
def digest(file):
    with file.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def write(name,doc):
    (out/name).write_text(json.dumps(doc,ensure_ascii=False,indent=2,allow_nan=False)+"\n")
def normalize(text):
    return "".join(c.lower() for c in unicodedata.normalize("NFC",text) if c.isalnum())
def compare(a,b):
    # Equal matches are free. Insertions, removals and substitutions each cost one.
    costs=[list(range(len(b)+1))]
    for i,left in enumerate(a,1):
        row=[i]
        for j,right in enumerate(b,1):
            row.append(min(costs[-1][j-1]+(left!=right),costs[-1][j]+1,row[-1]+1))
        costs.append(row)
    aligned=[]
    i,j=len(a),len(b)
    while i or j:
        value=costs[i][j]
        if i and j and costs[i-1][j-1]+(a[i-1]!=b[j-1])==value:
            aligned.append((i-1,a[i-1],b[j-1],"match" if a[i-1]==b[j-1] else "substitute"));i-=1;j-=1
        elif i and costs[i-1][j]+1==value:
            aligned.append((i-1,a[i-1],"","delete"));i-=1
        else:
            aligned.append((min(i,len(a)-1),"",b[j-1],"insert"));j-=1
    aligned.reverse()
    assert "".join(x[1] for x in aligned)==a and "".join(x[2] for x in aligned)==b
    return aligned,costs[-1][-1]

cases=(1,4,5,7)
all_clips=sorted(root.glob("scene-?-?.mp3"))
assert len(all_clips)==32
clips=[p for p in all_clips if int(p.name.split("-")[1]) in cases]
assert len(clips)==16
samples={}
for clip in clips:
    pcm=out/(clip.stem+".wav")
    subprocess.run(["ffmpeg","-xerror","-v","error","-nostdin","-threads","1","-i",str(clip),"-ar","16000","-ac","1","-c:a","pcm_s16le",str(pcm)],check=True)
    samples[clip.name]=dict(wav_sha256=digest(pcm),sha256=digest(clip),asr={})
weights_info={}
for model in ["small","large-v3-turbo-q5_0"]:
    weights=models/("ggml-"+model+".bin")
    weights_info[model]=digest(weights)
    for clip in clips:
        dst=out/(model+"-"+clip.stem)
        audio=out/(clip.stem+".wav")
        command=[str(cli),"-m",str(weights),"-f",str(audio),"-l","ko","-t","3","-ng","-nf","-bs","5","-oj","-of",str(dst)]
        start=time.monotonic()
        answer=subprocess.run(command,text=True,capture_output=True,timeout=260)
        wall=round(time.monotonic()-start,3)
        dst.with_suffix(".log").write_text(answer.stderr)
        answer.check_returncode()
        result=json.loads(dst.with_suffix(".json").read_text())
        text="".join(q["text"] for q in result["transcription"]).strip()
        samples[clip.name]["asr"][model]=dict(wall_s=wall,text=text)
        print(model,clip.name,wall,text,flush=True)
    write("raw.json",samples)
meta=json.loads((root/"clips.json").read_text())
assert len(meta["records"])==8 and all(len(row)==4 for row in meta["records"])
for scene,group in enumerate(meta["records"],1):
    assert all(t["scene"]==scene for t in group)
    if scene not in cases: continue
    assert sorted(x["source"] for x in group)==list(range(4))
    for clip in group:
        result=samples[clip["file"]]
        assert result["sha256"]==clip["sha256"]
        result.update(origin=clip["source"],scene=clip["scene"],script=clip["text"],reference=clip["tts_input"],duration=clip["duration"])
        for model,item in result["asr"].items():
            a,b=map(normalize,[clip["tts_input"],item["text"]])
            alignment,distance=compare(a,b)
            errors=[q for q in alignment if q[3]!="match"]
            assert len(errors)==distance
            item.update(characters=len(a),edits=distance,cer=distance/len(a),errors=errors)
summary=[]
for origin in [0,1,2,3,None]:
    for model in weights_info:
        rows=[r for r in samples.values() if origin is None or r["origin"]==origin]
        aligned=[r["asr"][model] for r in rows]
        total=sum(x["characters"] for x in aligned)
        errors=sum(x["edits"] for x in aligned)
        mismatches=collections.Counter(v[3] for x in aligned for v in x["errors"])
        assert sum(mismatches.values())==errors
        summary.append(dict(origin=origin,model=model,n=len(aligned),characters=total,edits=errors,
            exact=sum(x["edits"]==0 for x in aligned),cer=errors/total,counts=mismatches,
            blank=sum(not x["text"] for x in aligned),seconds=sum(x["wall_s"] for x in aligned)))
        print(summary[-1],flush=True)
write("recognition.json",dict(scenes=cases,run=os.environ["AIR_RUN"],read_driver=os.environ["READ_DRIVER"],
    sha=os.environ["SOURCE"],recognizer=os.environ["ASR_VERSION"],weights=os.environ["WEIGHTS"],
    models=weights_info,summary=summary,samples=samples))
