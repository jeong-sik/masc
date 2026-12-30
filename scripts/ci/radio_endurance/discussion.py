"""An editorial rehearsal using only the same five spoken recordings from the desk test."""
from pathlib import Path
import hashlib
import json
from models import SegmentKind,AskState
facts=[
    {
        "source": "서울문화포털의 보신각 소개",
        "url": "https://culture.seoul.go.kr/culture/main/contents.do?menuNo=200147",
        "details": "새벽과 밤의 타종 횟수, 옛 종의 보관처, 1985년 새 종을 걸고 처음 친 날"
    },
    {
        "source": "서울미래유산의 보신각타종",
        "url": "https://futureheritage.seoul.go.kr/futureHeritageMeet/futureHeritage/view.do?htNo=2701",
        "details": "제야의 서른세 번과 조선 시대 새벽에 문을 열던 파루의 관계"
    },
    {
        "source": "MASC Radio rehearsal desk",
        "url": "https://github.com/jeong-sik/masc/actions/runs/52815116012",
        "details": "Original Korean adaptation written by Codex from a separate model reading. The guest imagines counting to 29. No bell field recording, music, live approval, or real guest."
    }
]
parts=[
   [
      "제야의 종을 서른세 번 치는 게,",
      "옛날 새벽에 도성 문을 열던 파루에서 왔대요.",
      "전 여태 한 해 마지막 소리라고만 생각했거든요."
   ],
   [
      "저는 그중에 스물아홉 번째가 제일 기다려져요."
   ],
   [
      "왜 하필 스물아홉이에요?"
   ],
   [
      "밤에 문을 닫을 때는 스물여덟 번 쳤대요.",
      "거기서 한 번 더 울리면,",
      "아, 지금은 여는 쪽이구나."
   ],
   [
      "그럼 스물여덟까진 제가 셀게요.",
      "그다음엔 같이 들어요."
   ]
]
turns=[
    ("F2","유진","start","제야에 문을 여는 소리"," ".join(parts[0])),
    ("M2","지호","rain","스물아홉 번째"," ".join(parts[1])),
    ("F2","유진","booth","왜 하필 스물아홉이에요?"," ".join(parts[2])),
    ("M2","지호","tide","한 번 더 울리면"," ".join(parts[3])),
    ("F2","유진","booth","그다음엔 같이 들어요"," ".join(parts[4])),
]
def load_airfiles(out):
    directory=out.parent/"desk"
    proof=json.loads((directory/"candidate.json").read_text())
    assert (directory/"source.txt").read_text().split()==["11c50736cac70f0ea7f77c43d91381efe4a6aaf4","b8e73d1f1fbc43a8f64a6079b907e4fbf7ae4b7c"]
    assert proof["status"]==["finished"]*5 and proof["same_thread"] and proof["invited"]==2 and proof["open"]==0 and not proof["song_paired"]
    assert proof["confirmation_required"] and proof["reference_off_air"] and proof["last_reference"]["url"]==facts[0]["url"]
    assert proof["playing"]==[x[-1] for x in turns]
    assert len(proof["recordings"])==5
    outputs=[]
    for i,record in enumerate(proof["recordings"]):
        audio=(directory/f"candidate-spoken_{i:02d}.mp3").read_bytes()
        assert record["sha256"]==hashlib.sha256(audio).hexdigest()==["2aa3856d0a7d6d7557d5d94d23209bca54fba63838437f416bf54edd93214be4","007429de1d1974065f532c9fe04741b69389a0a9283df9a78918f75f86220e22","ccc09ab617157234043d97ad1256585adca41c13d1c0e372f1e363dcba363928","3937c87fa4b348299d37b83c5b93e705fc5f2841b4e55857fd3fa4b97ae75b9f","fb35bd64f5624bd0427b52239059fc4fd2f8e96d7e6e7b5c9f10b4d7cd8ae97c"][i]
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
    (out/"research.json").write_text(json.dumps({"facts":facts,"title":"한밤에 열리는 문","pairs":pairs,"closing":ids[4],"same_thread":True,
         "unrelated_approvals":len(set(replies.values())&set(pins))},ensure_ascii=False,indent=2))
    return ids
