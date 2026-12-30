"""An editorial rehearsal using only the same five spoken recordings from the desk test."""
from pathlib import Path
import hashlib
import json
from models import SegmentKind,AskState
facts=[
 {"source":"Beach House, Depression Cherry (Sub Pop Records, 2015)",
  "url":"https://www.subpop.com/releases/beach_house/depression_cherry",
  "facts":{"3":"Space Song is on the group's fifth album. The band explains that the record returned to simplicity, centering melody and a few instruments."}},
 {"source":"MASC Radio rehearsal desk",
  "url":"https://github.com/jeong-sik/masc/actions/runs/52805063798",
  "facts":{"1,2,4,5":"An original fictional exchange written by Codex. Neither a listener story nor the words of the artists. No music or real radio guests."}}
]
parts=[
 [
  "미완성 클럽, 유진입니다.",
  "지호 씨, 원고가 세 개예요.",
  "최종, 진짜 최종, 진짜 진짜 최종.",
  "전 자꾸 맨 앞에 게 눈에 밟혀요."
 ],
 [
  "전 수정한 시간부터 볼래요.",
  "진짜를 두 번이나 붙였다가 좀 민망해서,",
  "도로 최종이라고 저장했을 수도 있잖아요."
 ],
 [
  "아, 그게 맨 나중에 쓴 걸 수도 있겠다.",
  "비치 하우스가 스페이스 송을 실은",
  "다섯 번째 음반을 내면서 그랬어요.",
  "멜로디와 악기 몇 개를 중심에 두고,",
  "다시 단순하게 갔다고요."
 ],
 [
  "전 그 다시가 좋아요.",
  "처음부터 한 줄인 거랑,",
  "열 줄 쓰고 한 줄 남긴 건 다르잖아요."
 ],
 [
  "그럼 저도 한마디만 남길게요. 진짜."
 ]
]
turns=[
 ("F2","유진","start","세 개의 최종"," ".join(parts[0])),
 ("M2","지호","rain","수정한 시간부터"," ".join(parts[1])),
 ("F2","유진","booth","비치 하우스의 다섯 번째 음반"," ".join(parts[2])),
 ("M2","지호","tide","열 줄 쓰고 한 줄 남기기"," ".join(parts[3])),
 ("F2","유진","booth","한마디만 남길게요"," ".join(parts[4])),
]
def load_airfiles(out):
    directory=out.parent/"desk"
    proof=json.loads((directory/"candidate.json").read_text())
    assert (directory/"source.txt").read_text().split()==["57c64d0c67bf7795402129604be8e8bc876c06ef","d48477eba3bc94ff12c252f4a9f1a6e391786b83"]
    assert proof["status"]==["finished"]*5 and proof["same_thread"] and proof["invited"]==2 and proof["open"]==0 and not proof["song_paired"]
    assert proof["playing"]==[x[-1] for x in turns]
    assert len(proof["recordings"])==5
    outputs=[]
    for i,record in enumerate(proof["recordings"]):
        audio=(directory/f"candidate-spoken_{i:02d}.mp3").read_bytes()
        assert record["sha256"]==hashlib.sha256(audio).hexdigest()==["9081228bc349cb07d51bfc74e41ba2d9859ad03b68e72765dde0a76429559f5c","1f4452101e3d0111c5d9b84bb54e91ef199819148e39bdbccbb43621e324b7ba","85b3351bb25a6e05297fd10e7470bbd15e35c16ba28b3b6dd16a84635a28bcb6","c9947abf3aba95671fba0e747781b546ac8273b0d511d93caac81fc703ebae50","1b5430e25cdb23b4a0cff4dcf6abf2270534e8b0699bd8fb9c89a933551db88f"][i]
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
    (out/"research.json").write_text(json.dumps({"facts":facts,"title":"미완성 클럽","pairs":pairs,"closing":ids[4],"same_thread":True,
         "unrelated_approvals":len(set(replies.values())&set(pins))},ensure_ascii=False,indent=2))
    return ids
