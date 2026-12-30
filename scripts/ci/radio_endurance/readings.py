"""Read four independent simulated invitations with the station's own Korean voice."""
import base64,hashlib,json,math,subprocess,sys,statistics
from array import array
from pathlib import Path
out=Path(sys.argv[1])
sets=[["화면에는 '최종', '진짜 최종', '진짜 진짜 최종', 원고 세 개가 나란히 있어요. 고치기 전이 나았던 적이 있나요, 지호 씨?","와인가튼 기사에서 모텐슨은 출근 전 삼 분밖에 없어 잠깐 지켜봤고, 틴들리는 같은 자리에서 이미 가게를 지키고 있었어요. 지호 씨, 당신이었으면 멈췄겠습니까?","미녀는 괴로워 초반, 가수 아미의 노래를 한나가 대신 부릅니다. 관객의 박수는 누구 몫일까요, 지호 씨?","방금 나간 '스페이스 송'이 실린 비치 하우스의 다섯 번째 음반 '디프레션 체리', 여기서 몇 가지 악기로 다시 단순함을 택했어요. 단순해지기까지 왜 이렇게 오래 걸릴까요, 지호 씨?"],["화면에는 최종, 진짜 최종, 진짜 진짜 최종, 세 개의 파일이 나란히 있는데 정작 수정 날짜는 가려져 있어요. 저는 이름이 거듭될수록 뭘 고쳤는지 더 궁금해지는데, 지호 씨는 고치기 전이 나았던 적이 있나요?","워싱턴 지하철역에서 연주를 지켜보던 모텐슨은 출근 전에 쓸 수 있는 시간이 삼 분밖에 없다고 했고, 같은 장소에서 틴들리는 이미 가게를 지키고 있었어요. 저는 시간이 정해져 있으면 멈추기가 더 어려워지는 것 같은데, 지호 씨였으면 멈췄을지 궁금하네요.","영화 미녀는 괴로워 초반에서는 한나가 가수 아미 대신 노래를 부르는데요. 박수가 터진다면 저는 그게 목청보다 이름을 향하지 않을까 싶은데, 지호 씨 생각은 어떠세요?","조금 전에 나간 비치 하우스의 스페이스 송이 실린 디프레션 체리는 다섯 번째 정규 음반이고, 음반사 소개에는 선율과 몇 가지 악기로 곡을 짜며 다시 단순함을 택했다고 적혀 있어요. 저는 빼내는 일이 채우는 것보다 시간이 든다고 느끼는데, 지호 씨는 단순해지기까지 왜 이렇게 오래 걸린다고 보세요?"],["파일 이름이 최종, 진짜 최종, 진짜 진짜 최종이면 사이에서 두 번 뒤엎었다는 뜻인데, 지호 씨, 수정 날짜가 가려져 있으니 어느 판이 나았는지는 귀로 판별해야죠. 고치기 전이 나았던 적, 저도 있어요 — 보통 그 판은 덮어쓰기 뒤에야 알아챠요.","지호 씨, 출근 전에 쓸 수 있는 시간이 삼 분뿐이라던 모텐슨은 그 연주를 지켜봤고, 같은 자리에서 틴들리는 이미 가게를 지키고 있었어요. 멈춤도 시간을 내는 일이라, 저였으면 그 삼 분은 멈춰서 썼을 것 같아요.","미녀는 괴로워 초반에서 한나가 가수 아미 대신 노래를 부르는데, 박수는 관객이 치지만 그 자리에선 아미라는 이름으로 떨어지죠. 노래를 낸 사람은 한나라서, 저는 그 절반을 돌려 주고 싶어요.","방금 나간 스페이스 송이 실린 디프레션 체리는 비치 하우스의 다섯 번째 정규 음반인데, 선율과 몇 가지 악기로 곡을 짜다가 다시 단순함을 택했다고 하네요. 단순함은 쌓아서 되는 게 아니라 지워서 남는 자리라고, 저는 그래서 오래 걸린다고 생각해요."],["지호 씨, 원고 세 개의 이름이 최종, 진짜 최종, 진짜 진짜 최종이에요. 이름이 길어질수록 오히려 최종이 아니라는 뜻 같아서 자꾸 웃음이 나요.","지호 씨, 워싱턴 지하철역 연주에서 모텐슨은 출근 전 삼 분이 전부였고, 틴들리는 이미 가게를 지키고 있었어요. 멈춰서 듣느냐는 취향이 아니라 시간표 문제일 수도 있겠어요.","지호 씨, 미녀는 괴로워 초반에서 한나가 가수 아미 대신 노래를 불러요. 부르는 사람이 바뀌면 그 노래가 누구 것이 되는지, 저는 잘 모르겠어요.","지호 씨, 방금 나간 스페이스 송이 실린 비치 하우스의 디프레션 체리가 다섯 번째 정규 음반이에요. 다시 단순함을 택했다는데, 저는 줄이는 일이 더 오래 걸린다고 느껴요."]]
def media(*args,source=None):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*args],input=source)
def read_pcm(dest):
    return media("-i",str(dest),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","-")
def render(who,words,dest):
    style={"host-a":"F2","guest-c":"M2"}[who]
    if not dest.exists():
        model=out.parent/"model"
        cli=[sys.executable,"-B","addons/radio/say_live.py","--model",str(model),"--style",style,"--threads","2","--lang","ko"]
        scan=json.loads(subprocess.check_output(cli+["--check"],input=words.encode(),timeout=60))
        said=words
        if scan["refused"]:
            # Map typography only. Abort on an unrenderable word.
            said=words.translate(str.maketrans({"—":"-","“":'"',"”":'"',"‘":"'","’":"'","…":"..."}))
            assert said!=words
            check=json.loads(subprocess.check_output(cli+["--check"],input=said.encode(),timeout=60))
            assert not check["refused"]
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
    return dict(samples=len(samples),peak_dbfs=round(20*math.log10(peak/32768),2),
                sha256=hashlib.sha256(dest.read_bytes()).hexdigest(),voice=who,style=style,text=words,tts_input=said)


records=[]
# Vary the displayed order between stories. The table is an informal listening aid.
for scene,order in enumerate([[1,3,0,2],[2,0,3,1],[3,2,1,0],[0,1,2,3]]):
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
template=Path(__file__).with_name("readings.html").read_text()
page=template.replace("/*DATA*/",json.dumps(manifest,ensure_ascii=False).replace("<","\\u003c"))
(out/"listen.html").write_text(page)
print(scores,flush=True)
