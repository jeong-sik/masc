"""An editorial rehearsal using only the same five spoken recordings from the desk test."""
from pathlib import Path
import hashlib
import json
from models import SegmentKind,AskState
facts=[
    {
        "source": "서울특별시농수산식품공사 가락시장 청과부류 경매 개시 시각표, 현행화 2026년 8월 31일",
        "url": "https://www.garak.co.kr/homepage/M0000196/content/view.do",
        "details": "가락시장 청과부류 품목별 경매 개시 시각표의 02:00에 수박(상자), 08:00에 수박이 있다. 표의 현행화일은 2026년 8월 31일이다. 시각은 출하시기와 반입량, 법인과 계절에 따라 달라질 수 있다. 수박이 잠을 잔다는 말은 두 진행자의 농담이다."
    },
    {
        "source": "MASC Radio rehearsal desk",
        "url": "https://github.com/jeong-sik/masc/actions/runs/52839940179",
        "details": "Two fictional presenters play with a real auction schedule. Original dialogue by Codex. No recordings at the market, real guest or music."
    }
]
parts=[
    [
        "가락시장 경매표에 수박이 두 번 나와요.",
        "새벽 두 시 수박 옆에만,",
        "괄호 열고 상자, 괄호 닫고."
    ],
    [
        "저는 아침 여덟 시 수박 옆에도",
        "괄호 하나 그려 넣고 싶은데요."
    ],
    [
        "어, 거긴 그냥 수박인데."
    ],
    [
        "제 마음대로 쓰는 거죠.",
        "괄호 열고, 여섯 시간 더 잔 수박,",
        "괄호 닫고."
    ],
    [
        "아, 제가 그 괄호 안에 들어가고 싶네요.",
        "실제 경매 시각은 계절이나 반입량에 따라",
        "달라질 수 있대요.",
        "여섯 시간 더 자는 건,",
        "우리 둘만 아는 걸로 해요."
    ]
]
turns=[
    ("F2","유진","start","새벽 두 시의 괄호"," ".join(parts[0])),
    ("M2","지호","rain","아침 여덟 시"," ".join(parts[1])),
    ("F2","유진","booth","그냥 수박"," ".join(parts[2])),
    ("M2","지호","rain","여섯 시간 더 잔 수박"," ".join(parts[3])),
    ("F2","유진","booth","괄호 안에 들어가고 싶어"," ".join(parts[4])),
]
def load_airfiles(out):
    directory=out.parent/"desk"
    proof=json.loads((directory/"candidate.json").read_text())
    assert (directory/"source.txt").read_text().split()==["583548139db951bf63b52f46c76135dc15c79357","fc28c24af1db15d56c5a2161000aef6a2f598561"]
    assert proof["status"]==["finished"]*5 and proof["same_thread"] and proof["invited"]==2 and proof["open"]==0 and not proof["song_paired"]
    assert proof["confirmation_required"] and proof["reference_off_air"] and proof["last_reference"]["url"]==facts[0]["url"]
    assert proof["first_reference"] is None and proof["free_opening"] and proof["offers"]==["panel_comment"]
    assert proof["playing"]==[x[-1] for x in turns]
    assert len(proof["recordings"])==5
    outputs=[]
    for i,record in enumerate(proof["recordings"]):
        audio=(directory/f"candidate-spoken_{i:02d}.mp3").read_bytes()
        assert record["sha256"]==hashlib.sha256(audio).hexdigest()==["3c46f68da59f3197e84193109d911bc6d48fbf9f33abc87cad08d40e8d1ba346","56bec6dbc4ad60de4c0e0dd68a4cc3c26ff61664fa324bde1ff255fc2133ce94","db420846cc28e72832e195bb9fe8a3b70c55d4efc5945b46a97550cd494975ee","7eea52286768f3b366c68bfcb58b310de3af44f8f35902064bd902396cbfe811","2a25881c868cb15259572d47d8de9f274aba36a08854eb3e7c93bd7c4f02642c"][i]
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
    (out/"research.json").write_text(json.dumps({"facts":facts,"title":"수박은 두 번","pairs":pairs,"closing":ids[4],"same_thread":True,
         "unrelated_approvals":len(set(replies.values())&set(pins))},ensure_ascii=False,indent=2))
    return ids
