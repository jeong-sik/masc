"""Read six separate prompts and four takes apiece with the station's own Korean voice."""
import base64,hashlib,json,math,subprocess,sys,statistics
from array import array
from pathlib import Path
out=Path(sys.argv[1])
sets=[["가락시장 경매 개시 시각표에는 상자에 담긴 수박이 새벽 두 시, 그 밑의 수박은 여덟 시로 적혀 있는데 왜 여섯 시간이 떨어졌는지는 표에 적혀 있지 않아요. 시각은 계절과 반입량에 따라 달라진다지만, 그 두 줄 사이 새벽에 가게 문을 여는 사람들이 문득 상상됩니다.","지호 씨, 컵은 하나인데 받침은 두 개네요. 저는 그 빈 짝을 치우기도, 그냥 두기도 애매해서 사진을 몇 번이고 다시 보고 있어요.","도윤 씨, 시상식 마이크가 끊긴 바로 그 순간 조정실에서 가장 먼저 하신 일이 무엇이었는지, 기억나는 대로 직접 들려주시겠어요?","마틴 루서 킹 목사가 이 노래를 민권 운동의 비공식 찬가로 꼽았다는 대목이 미국 의회도서관 글에 남아 있어요. 임프레션즈의 '피플 겟 레디', 잠시 그 목소리로 건너겠습니다.","저도 다시 보니 맨 뒤에서 의자 정리하던 그 분이 제일 부지런하더라고요, 준비해 온 주인공 결단 이야기는 여기서 접어 두겠습니다.","1468년에 주조한 옛 보신각종은 이제 국립중앙박물관에 있고, 지금의 종은 1985년 8월 15일 처음 쳤으니 조선 시대 그 종소리를 남긴 녹음은 없어요. 2026년의 마지막 소리는 기록 대신 오늘 밤 귀에 맡기려 합니다."],["가락시장 경매 개시 시각표를 새로 봤는데, '수박 상자'는 새벽 두 시, '수박'은 아침 여덟 시로 적혀 있네요. 여섯 시간 차이의 이유도, 둘째 줄의 포장 방식도 표에 쓰여 있지 않고, 시각이 법인이나 계절, 반입량에 따라 달라질 수 있어서 첫차 전 출근길 궁금증은 그대로 남겨 둡니다.","사진을 보다가 눈에 걸리는 게 있어요, 컵은 하나인데 받침은 두 개더라고요. 저 빈 받침을 치울지 두고 한참을 쳐다보게 되네요.","시상식 마이크가 끊긴 그 순간, 조정실에 계셨던 도윤 씨를 스튜디오로 모셨습니다. 끊긴 직후 처음 하신 일이 무엇이었는지, 이 자리에서 직접 들려 주시겠어요?","마틴 루서 킹 목사가 '피플 겟 레디'를 민권 운동의 비공식 찬가로 꼽았다는 문장이 미국 의회도서관에 수록된 글에 있네요. 임프레션즈가 부른 그 곡으로 들어가 봅니다.","주인공의 결단 이야기를 꺼내려던 참이었는데, 맨 뒤에서 의자 정리하시는 분이 제일 바쁘다는 말을 듣고 그쪽부터 다시 보게 되네요.","2026년 12월 31일, 조선 시대 종소리가 어땠을까 궁금해서 자료를 펴 봤더니 1468년에 만든 옛 보신각종은 국립중앙박물관에 있고, 지금의 종은 1985년 8월 14일에 걸려 이튿날 처음 쳤더라고요. 그 이전 소리는 남아 있는 녹음을 찾지 못했으니 상상으로만 채워 봅니다."],["요즘 가락시장 경매 시각표엔 수박 상자가 새 두 시, 수박이 여덟 시인데, 계절 따라 움직이는 표라서 갈라진 이유는 적혀 있지 않아요. 같은 물건에 밤과 아침이 나뉘어 있으면, 문 여는 사람들 하루도 그 틈 어딘가에 있겠지 싶네요.","컵은 하나인데 받침은 두 개네요. 사진을 보면서도 자꾸 그 빈 받침이 눈에 걸려서, 치우고 싶다가도 옆자리 것 같기도 해서 그냥 둬 볼까 해요.","마이크가 끊긴 그 순간에도 조정실에 계셨죠. 그 직후 처음으로 하신 일이 뭐였어요?","임프레션즈의 피플 겟 레디인데요, 미국 의회도서관에 실린 글에는 마틴 루서 킹 목사가 이 곡을 민권 운동의 비공식 찬가로 꼽았다고 나와요. 그 문장 하나를 들고 갑니다.","말 들으니 저도 눈이 뒷줄로 가네요. 준비해 왔던 주인공 결단 이야기는 여기서 접을게요.","1468년에 만든 옛 보신각종은 국립중앙박물관에 있고, 지금의 종은 1985년 8월 14일에 걸려 이튿날 처음 쳤어요. 조선 시대 소리는 녹음이 남아 있지 않아 상상에만 남는데, 올해 마지막 밤에 울릴 종소리에 그 상상 한 조각을 얹어 들어 볼게요."],["가락시장 경매표에 수박이 두 번 나와요. 새벽 두 시 수박 옆에만, 괄호 열고 상자, 괄호 닫고. 아침 여덟 시 수박은 그냥 수박이에요.","빈 받침이 하나 있을 뿐인데, 전 거기다 제 잔을 놓기가 좀 그래요.","도윤 씨, 마이크가 딱 끊겼죠. 그다음에 맨 먼저 뭘 하셨어요?","마틴 루서 킹 목사가 민권 운동의 비공식 찬가로 꼽은 곡이에요. 임프레션즈, 피플 겟 레디.","아, 이러면 제 눈도 자꾸 맨 뒤로 가는데요.","지금의 보신각종을 걸어 놓고, 처음 친 건 이튿날이래요. 저는 그 하룻밤이 좀 길었을 것 같아요."]]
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
            ("1468년","천사백육십팔 년"),("1985년","천구백팔십오 년"),("2026년","이천이십육 년"),
            ("12월","십이 월"),("8월","팔 월"),("14일","십사 일"),("15일","십오 일"),
            ("20일","이십 일"),("31일","삼십일 일"),("02:00","두 시"),("08:00","여덟 시"),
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
for scene,order in enumerate([[1,2,3,0],[2,3,0,1],[3,0,1,2],[0,1,2,3],[3,1,0,2],[0,2,3,1]]):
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
template=Path(__file__).with_name("third_read.html").read_text()
page=template.replace("/*DATA*/",json.dumps(manifest,ensure_ascii=False).replace("<","\\u003c"))
(out/"listen.html").write_text(page)
print(scores,flush=True)
