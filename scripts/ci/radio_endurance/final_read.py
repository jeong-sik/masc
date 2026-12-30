"""Read eight separate prompts and four takes apiece with the station's own Korean voice."""
import base64,hashlib,json,math,subprocess,sys,statistics
from array import array
from pathlib import Path
out=Path(sys.argv[1])
sets=[["마틴 루터 킹 목사가 있던 민권운동의 비공식 찬가로 여겨졌다는 노래, 임프레션즈의 '피플 겟 레디'입니다.","표 한 장은 온전한데 한 장은 반으로 찢겨 있어서, 반 쪽이 더 마음에 남네요.","그런 의견이 있었다는 것까지는 맞는데, 손님들이 다 그랬다고는 못 해요, 몇 명이었는지는 안 나와서요.","발행 시각을 12월 31일이라고 잘못 읽었어요, 서울 기준으로는 2027년 1월 1일 0시 2분이었네요.","새해 첫날이에요, 지금 보신각에 걸린 종은 1985년 8월 14일에 걸려 이튿날 처음 타종됐으니 첫 타종은 광복절이었네요.","그때 그 손전등은 누가 들고 있었어요?","1월 1일에 나왔다고 잘못 전했어요, 서울 기준 2026년 12월 31일 밤 11시 59분에 발행된 거였네요.","아, 그 말을 듣고 보니 저도 그 아이한테 눈이 가네요, 다만 누가 제일 늦었는지는 모르죠."],["마틴 루서 킹 목사 시절, 민권운동의 비공식 찬가로 여겨진 노래, 임프레션즈의 '피플 겟 레디'입니다.","표가 두 장이 있어요, 하나는 온전하고 하나는 반으로 찢긴 채로요. 찢긴 반쪽이 온전한 표 옆에 그대로 남아 있는 게 자꾸 눈을 붙잡네요.","아, 줄여 달라는 분들은 있었어요. 다만 '다'까지는 아니고, 몇 분이셨는지는 저도 몰라서 숫자는 못 말해요.","발행 시각을 바로잡을게요. 이 공지는 12월 31일이 아니라 서울 기준 2027년 1월 1일 0시 2분에 나온 거예요, 행사 날짜와 도착 시각은 그대로입니다.","새해 복 많이 받으세요. 지금 보신각종은 1985년 8월 14일에 걸려 이튿날 처음 타종된 종이래요. 올해는 저희도 그 종처럼 제 자리에서 제 소리를 내 볼게요.","불이 나간 생방송을 손전등 하나로 마무리하셨다던데, 그때 손전등을 들었던 사람이 누구였나요?","정정합니다, 그 기사는 1월 1일 발행이 아니에요. 서울 기준 2026년 12월 31일 23시 59분, 자정 일 분 전에 나온 거예요.","그런가요, 그렇다면 제일 바뻐 보이던 분은 늦게 남는 게 아니었을 수도 있겠네요. 순서는 저도 몰라서, 그 끈 묶던 손부터 다시 보고 싶어졌어요."],["임프레션즈의 피플 겟 레디, 이 노래를 민권운동의 비공식 찬가로 여겼다고 하니, 쓴 사람 커티스 메이필드의 마음이 조금은 전해지려나요.","표가 두 장이네요. 하나는 온전하고, 하나는 반으로 찢어져서, 반쪽이 어디로 갔을지 자꾸 눈이 가요.","배차 시간을 줄여 달라는 손님도 있었다고 들었는데, 몇 분이나 되는지는 제가 아직 몰라요.","정정합니다. 이 공지는 서울 기준 1월 1일 자정 두 분에 발행된 것이었어요, 12월 31일이 아니라요.","보신각의 이 종은 1985년 8월 14일에 걸리고 이튿날 처음 타종됐다고 하니, 올해 종소리에도 사십 년 넘는 시간이 함께 울리는 셈이죠.","그럼 여쭤볼게요, 그때 손전등을 들었던 사람이 누구였는지, 기사님 본인이 직접 기억하고 계신가요?","바로잡겠습니다. 그 기사 발행 시각은 서울 기준 2026년 12월 31일 밤 11시 59분이었어요, 1월 1일이 아니었습니다.","신발끈을 묶던 아이가 제일 늦게 나왔을 수도 있겠네요, 순서는 저도 몰라서, 그냥 그 아이가 제일 바빠 보였다고만 할게요."],["마틴 루서 킹 목사가 이 노래를 민권 운동의 비공식 찬가로 꼽았죠. 임프레션즈가 부릅니다. 피플 겟 레디.","멀쩡한 표가 한 장 있는데, 전 자꾸 저 반쪽을 한 장으로 세네요.","그런 분도 계셨죠. 저, 방금 다들 그랬다는 데서 잠깐 멈칫했어요.","제가 공지 날짜를 잘못 읽었어요. 서울 시각으로 일월 일일 영 시 이 분에 나왔습니다.","지금의 보신각종을 걸고 처음 친 건 이튿날이래요. 새해 첫날부터 저는 그 하룻밤이 좀 부러운데요.","그 손전등, 누가 들고 계셨어요?","발행일을 제가 하루 늦게 말씀드렸어요. 서울 시각으로 십이월 삼십일 일 밤 열한 시 오십구 분이었습니다.","아, 제 눈도 그만 신발끈에 묶였네요."]]
def media(*args,source=None):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*args],input=source)
def read_pcm(dest):
    return media("-i",str(dest),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","-")
def render(who,words,dest):
    style={"host-a":"F2","guest-c":"M2"}[who]
    if not dest.exists():
        model=out.parent/"model"
        cli=[sys.executable,"-B","addons/radio/say_live.py","--model",str(model),"--style",style,"--threads","2","--lang","ko"]
        said=words.translate(str.maketrans({"—":"-","“":'"',"”":'"',"‘":"'","’":"'","…":"..."}))
        for number,reading in [
            ("2027년","이천이십칠 년"),("1985년","천구백팔십오 년"),("2026년","이천이십육 년"),
            ("12월","십이 월"),("8월","팔 월"),("14일","십사 일"),("15일","십오 일"),
            ("1월","일 월"),("23시","이십삼 시"),("11시","열한 시"),("59분","오십구 분"),("2분","이 분"),("0시","영 시"),("31일","삼십일 일"),("1일","일 일"),("02:00","두 시"),("08:00","여덟 시"),
            ("2시","두 시"),("8시","여덟 시"),("6시간","여섯 시간"),
            ("수박(상자)","수박, 괄호 열고 상자, 괄호 닫고")]:
            said=said.replace(number,reading)
        assert not any(s.isdigit() for s in said),said
        scan=json.loads(subprocess.check_output(cli+["--check"],input=said.encode(),timeout=60))
        assert not scan["refused"],(said,scan["refused"])
        wav=subprocess.check_output(cli,input=said.encode(),timeout=90)
        raw=media("-i","pipe:0","-af","highpass=f=75,loudnorm=I=-23:TP=-2:LRA=7,aresample=48000",
                  "-ar","48000","-ac","1","-f","s16le","pipe:1",source=wav)
        xs=array("h",raw)
        sound=[i for i,x in enumerate(xs) if abs(x)>=33]
        assert len(sound)>4800
        start=sound[0]
        end=sound[-1]+1
        # Leave a short breath either side. Keep every voiced sample.
        before,after=12000,16800
        n,m=max(0,start-before),min(len(xs),end+after)
        assert all(abs(sample)<33 for sample in xs[:n]+xs[m:])
        voiced=bytes(2*(before-start+n))+xs[n:m].tobytes()+bytes(2*(after-m+end))
        media("-f","s16le","-ar","48000","-ac","1","-i","pipe:0","-c:a","libmp3lame","-b:a","160k",str(dest),source=voiced)
    else:
        raise ValueError("duplicate output")
    dest.chmod(0o600)
    samples=array("h",read_pcm(dest))
    peak=max(map(abs,samples))
    assert len(samples)>48000 and peak>256
    peaks=[max(map(abs,samples[i*len(samples)//96:(i+1)*len(samples)//96])) for i in range(96)]
    peaks=[max(1,round(22*math.sqrt(p/peak))) for p in peaks]
    return dict(samples=len(samples),peaks=peaks,peak_dbfs=round(20*math.log10(peak/32768),2),
                sha256=hashlib.sha256(dest.read_bytes()).hexdigest(),voice=who,style=style,text=words,tts_input=said)


records=[]
# Vary the displayed order between stories. The table is an informal listening aid.
for scene,order in enumerate([[2,1,3,0],[3,2,0,1],[1,0,2,3],[0,3,1,2],[1,3,2,0],[2,0,3,1],[3,1,0,2],[0,2,1,3]]):
    group=[]
    for slot,idx in enumerate(order):
        words=sets[idx][scene]
        dest=out/f"scene-{scene+1}-{slot+1}.mp3"
        m=render("host-a",words,dest)
        samples=read_pcm(dest)
        assert len(samples)==2*m["samples"] and m["peak_dbfs"]<0 and m["samples"]>=48000
        m.update(source=idx,scene=scene+1,file=dest.name,position=slot+1,duration=m["samples"]/48000,
                 pcm=hashlib.sha256(samples).hexdigest())
        group.append(m)
        print(m,flush=True)
    records.append(group)
by_source=[[next(t for t in group if t["source"]==n) for group in records] for n in range(len(sets))]
scores=[]
for source,rows in enumerate(by_source):
    assert [e["text"] for e in rows]==sets[source]
    scores.append(dict(n=len(rows),median_seconds=statistics.median([e["duration"] for e in rows]),
        sum_seconds=sum(e["duration"] for e in rows),median_characters=statistics.median([len(e["text"]) for e in rows])))
manifest=dict(records=records,stats=scores,model=(out/"model.txt").read_text().strip(),voice="F2",lang="ko",sample_rate=48000)
(out/"clips.json").write_text(json.dumps(manifest,indent=2,ensure_ascii=False))
for r in records:
    for entry in r:
        entry["clip"]=base64.b64encode((out/entry["file"]).read_bytes()).decode("ascii")
template=Path(__file__).with_name("final_read.html").read_text()
page=template.replace("/*DATA*/",json.dumps(manifest,ensure_ascii=False).replace("<","\\u003c"))
(out/"listen.html").write_text(page)
print(scores,flush=True)
