"""Blind whole-track Korean recognitions. Read the reference only after both recognizers have returned."""
import hashlib,json,os,subprocess,sys,time,unicodedata
from pathlib import Path
root,cli,models,out=map(Path,sys.argv[1:])
tap=os.environ.get("SOURCE_AUDIO")
mobile=tap in {"listener","device"}
recording=root/(str(tap)+".wav") if mobile else root/"recording"/"radio.m4a"
assert (root/"source.txt").read_text().splitlines()[0]==os.environ["SOURCE"]
def digest(file):
    with file.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def write(name,doc):
    (out/name).write_text(json.dumps(doc,ensure_ascii=False,indent=2,allow_nan=False)+"\n")
audio=out/"short.wav"
assert audio.is_file() and digest(audio)==json.loads((out/"tails.json").read_text())["paired"]["sha256"]
checks={}
for model in ["small","large-v3-turbo-q5_0"]:
    weights=models/("ggml-"+model+".bin")
    command=[str(cli),"-m",str(weights),"-f",str(audio),"-l","ko","-t","3","-ng","-nf","-bs","5","-oj","-of",str(out/model)]
    t=time.monotonic()
    answer=subprocess.run(command,text=True,capture_output=True,timeout=525)
    wall=round(time.monotonic()-t,3)
    (out/(model+".log")).write_text(answer.stderr)
    answer.check_returncode()
    result=json.loads((out/(model+".json")).read_text())
    checks[model]=dict(model_sha256=digest(weights),wall_s=wall,text="".join(q["text"] for q in result["transcription"]).strip())
    print(model,wall,checks[model]["text"],flush=True)
cue=json.loads((root/"cues.json").read_text())
evidence=(json.loads((root/"output-comparison.json").read_text())["summary"] if tap=="device" else
          json.loads((root/"listening.json").read_text()) if mobile else cue["radio"])
assert evidence["sha256"]==digest(recording)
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
script=[normalize(s["text"]) for s in cue["chapters"]]
reference="".join(script)
for name,row in checks.items():
    aligned,cost=compare(reference,normalize(row["text"]))
    start=0;turns=[]
    for n,s in enumerate(script):
        part=[a for a in aligned if start<=a[0]<start+len(s)]
        errors=[dict(at=a[0]-start,expected=a[1],recognized=a[2],edit=a[3]) for a in part if a[3]!="match"]
        turns.append(dict(speaker=cue["chapters"][n]["speaker"],expected=s,recognized="".join(x[2] for x in part),
            edits=len(errors),errors=errors))
        start+=len(s)
    assert cost==sum(t["edits"] for t in turns)
    row.update(edits=cost,cer=cost/len(reference),turns=turns)
    print(name,"distance",cost,len(reference),"cer",row["cer"],[q["edits"] for q in turns],flush=True)
write("recognition.json",dict(source=cue["sha"],programme=cue["run"],viewer=os.environ["AIR_RUN"],
    recording_sha256=digest(recording),wav_sha256=digest(audio),reference_characters=len(reference),
    recognizer=os.environ["ASR_VERSION"],weights=os.environ["WEIGHTS"],models=checks))
assert len(script)==(12 if (root/"streams.json").is_file() else 5) and all(s["text"] for s in checks.values())

prior=json.loads((Path(os.environ["RUNNER_TEMP"])/"earlier"/"listener"/"recognition.json").read_text())
assert prior["recording_sha256"]==digest(recording) and prior["wav_sha256"]==digest(out/"listener.wav")
assert prior["reference_characters"]==len(reference) and prior["viewer"]==os.environ["AIR_RUN"]
assert prior["recognizer"]==os.environ["ASR_VERSION"] and prior["weights"]==os.environ["WEIGHTS"]
results={}
for model,item in checks.items():
    before=prior["models"][model]
    assert before["model_sha256"]==item["model_sha256"]
    results[model]=dict(original=before["edits"],short=item["edits"],full_end=before["turns"][-1],
        cut_end=item["turns"][-1],distance=compare(normalize(before["text"]),normalize(item["text"]))[1])
write("comparison.json",results)
print("paired",results,flush=True)
