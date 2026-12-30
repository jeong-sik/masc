"""An editorial rehearsal using only the same five spoken recordings from the desk test."""
from pathlib import Path
import hashlib
import json
from models import SegmentKind,AskState
facts=[
    {
        "source": "MBC 뉴스데스크 지윤수 기자, 2023년 1월 18일",
        "url": "https://imnews.imbc.com/replay/2023/nwdesk/article/6446918_36199.html",
        "details": "서울 상계동에서 새벽 3시 50분 출발한 8146번은 기존 첫차보다 15분 빨랐다. 승객 한 명은 환승할 때 뛰지 않아도 돼 여유롭다고 말했다. 실제 도착 시각과 현재 시각표는 확인하지 않았다."
    },
    {
        "source": "서울특별시 교통 분야, 페이지 수정일 2024년 1월 22일",
        "url": "https://news.seoul.go.kr/traffic/archives/511129?listPage=8",
        "details": "2024년 1월 서울시가 공개한 8146번 탑승객 설문 결과에서 혼잡과 배차 간격이 불만으로 나왔고 간격 단축 의견도 있었다. 당시 이용객 전체의 뜻이나 현재 사정을 단정하지 않는다."
    },
    {
        "source": "MASC Radio rehearsal desk",
        "url": "https://github.com/jeong-sik/masc/actions/runs/52822763676",
        "details": "Original Korean script by Codex. Two fictional hosts paraphrase an interview and a survey. No field recordings, music, live approval, or real guest."
    }
]
parts=[
    [
        "이천이십삼 년 일월, 서울 상계동에",
        "새벽 세 시 오십 분에 출발하는",
        "팔일사육 번 버스가 생겼어요.",
        "첫차가 십오 분 빨라졌대서,",
        "전 도착 시각부터 십오 분 당겨 봤거든요."
    ],
    [
        "그런데 어떤 분한텐 오히려",
        "천천히 갈 수 있는 시간이더라고요."
    ],
    [
        "천천히요?"
    ],
    [
        "갈아탈 때요.",
        "그달 엠비시가 버스에서 만난 승객 한 분은,",
        "이제 환승할 때 뛰지 않아도 돼서",
        "한결 여유롭다고 하셨어요."
    ],
    [
        "아, 안 뛰어도 되는 십오 분.",
        "이듬해 서울시가 공개한 설문엔",
        "차 안이 붐빈다는 얘기,",
        "배차 간격을 줄여 달라는 얘기도 나왔어요.",
        "첫차 얘길 하러 왔다가,",
        "전 이제 두 번째 버스가 궁금해졌어요."
    ]
]
turns=[
    ("F2","유진","start","첫차가 앞당겨진 십오 분"," ".join(parts[0])),
    ("M2","지호","rain","천천히 갈 수 있는 시간"," ".join(parts[1])),
    ("F2","유진","booth","천천히요?"," ".join(parts[2])),
    ("M2","지호","rain","환승할 때 뛰던 사람"," ".join(parts[3])),
    ("F2","유진","booth","두 번째 버스"," ".join(parts[4])),
]
def load_airfiles(out):
    directory=out.parent/"desk"
    proof=json.loads((directory/"candidate.json").read_text())
    assert (directory/"source.txt").read_text().split()==["e619b81a42af53e47c3bbb8cd9d466280f95fc46","ad1e301b8e34eaecef40695720974719d638820e"]
    assert proof["status"]==["finished"]*5 and proof["same_thread"] and proof["invited"]==2 and proof["open"]==0 and not proof["song_paired"]
    assert proof["confirmation_required"] and proof["reference_off_air"] and proof["last_reference"]["url"]==facts[1]["url"]
    assert proof["first_reference"]["url"]==facts[0]["url"] and proof["citation_required_twice"] and proof["offers"]==["panel_comment"]
    assert proof["playing"]==[x[-1] for x in turns]
    assert len(proof["recordings"])==5
    outputs=[]
    for i,record in enumerate(proof["recordings"]):
        audio=(directory/f"candidate-spoken_{i:02d}.mp3").read_bytes()
        assert record["sha256"]==hashlib.sha256(audio).hexdigest()==["d8ba3a13227f4a6aca5e0c1145c349d527385e668d6d782ee8ac7762f1e7d8c4","f5b73006f41e8e678c54dda4fc169c93b42bce6c2141c617b178d95df9d8b9a5","442bc46ee716ffd2150e25034d0ceff3b371cb28390bdc5e7ae6eccdf51a4a3f","8985bf9a5b5f4deb9c9bf51ea831391fca41b3bfe9051aec3810cdbb74945993","55e48a5b252da693301b60d0f38c60873df03ba4a39f241c2c5f3f0b635d80ed"][i]
        assert record["text"]==turns[i][-1] and record["style"]==turns[i][0] and record["voice"]==("guest-c" if i%2 else "host-a")
        outputs.append((record,audio))
    (out/"desk.json").write_text(json.dumps(proof,indent=2,ensure_ascii=False))
    (out/"model.txt").write_bytes((directory/"model.txt").read_bytes())
    return outputs
def prepare(t, lines, private, out):
    # Put guest answers behind their actual, host-authored invitations.
    # Until the host has aired, even an exact panel grant is insufficient.
    ch=t.config.station.channel("main")
    key=t.air._programme_key(ch,t.now)
    assert key
    ids=[]
    pins=[]
    replies={}
    pairs=[]
    for i,line in enumerate(lines):
        panel=i%2==1
        speaker="guest-c" if panel else "host-a"
        segment=t.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,speaker=speaker,is_panel=panel,
            programme_key=key,thread_id="e"*64,speaker_name=line["speaker"],title=line["title"],text=line["text"],
            duration=line["slot"]+(6 if i+1==len(lines) else 0),audio_file=line["file"],now=t.now)
        ids.append(segment["id"])
        if panel:
            assert t.store.resolve_panel_ask(invite["id"],AskState.ANSWERED,reply_segment_id=segment["id"],now=t.now)
            assert not t.store.reply_origin_current(segment["id"],t.now,starting=True)
            replies[segment["id"]]=line["sha256"]
            pairs.append({"question":ids[-2],"answer":ids[-1],"index":invite["turn_index"]})
        elif i==4:
            assert not t.store.question_for_segment(segment["id"])
            pins.append(line["sha256"])
        else:
            invite=t.store.create_panel_ask(ask_segment_id=segment["id"],guest="guest-c",
                  prompt="Off-air note for this invitation",now=t.now)
            pins.append(line["sha256"])
    assert len(replies)==2 and len(pins)==3 and [p["index"] for p in pairs]==[1,2] and t.store.count_open_panel_asks()==0 and not set(replies.values()).intersection(pins)
    private.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)
        +"\n[channels.main.approved_panel_replies]\n"+"".join(f'"{k}" = "{v}"\n' for k,v in replies.items()))
    private.chmod(0o600)
    (out/"research.json").write_text(json.dumps({"facts":facts,"title":"안 뛰어도 되는 십오 분","pairs":pairs,"closing":ids[4],"same_thread":True,
         "unrelated_approvals":len(set(replies.values())&set(pins))},ensure_ascii=False,indent=2))
    return ids
