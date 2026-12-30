"""An original dramatized studio conversation. Facts about two people are sourced,
not archival speech. Only the fictional presenters speak, without music.
"""
from pathlib import Path
import json
from models import SegmentKind,AskState
facts=[
    {"source":"Gene Weingarten, The Washington Post Magazine, Pearls Before Breakfast, 8 April 2007",
     "url":"https://www.pulitzer.org/winners/gene-weingarten",
     "copy":"https://ia801300.us.archive.org/18/items/PearlsBeforeBreakfast-Article-GeneWeingarten/pearls.pdf",
     "facts":{"3,4,5":"January 12, 2007 at the Washington Metro. Joshua Bell. 43 minutes, 1,097 passers-by, seven stops of at least one minute.",
              "7,8,9":"John David Mortensen checked his phone and listened for the three minutes he had in hand.",
              "10,11":"George Tindley was already working at a cafe. He kept his toes inside the shop and leaned out to watch."}},
]
turns=[
 ("F2","유진","start","누구의 삼 분","마스크 라디오, 방송실의 두 사람. 지호 씨, 출근 시간보다 삼 분 일찍 도착하면 그 삼 분은 누구 거예요?"),
 ("M2","지호","rain","책상에 앉는 순간","제 거죠. 근데 이상하게 책상에 앉으면 바로 일을 해요. 잠깐만요. 그럼 여태 누구한테 준 거지."),
 ("F2","유진","booth","워싱턴의 금요일","그 삼 분을 바이올린 듣는 데 쓴 사람이 있어요. 이천칠 년 일월 십이일, 미국 워싱턴의 한 지하철역 출구에서요."),
 ("M2","지호","tide","지나쳐도 되는 날","아, 조슈아 벨이 연주한 날. 저는 그 얘기만 나오면 좀 억울해요. 그냥 지나쳤으면 제가 음악을 모르는 사람이 될 것 같아서."),
 ("F2","유진","booth","일 분이라는 조건","워싱턴 포스트 기사를 보면, 사십삼 분 동안 천구십칠 명이 지나갔어요. 일 분 이상 발을 멈춘 사람은 일곱 명. 우리도 잠깐만 멈춰 볼게요."),
 ("M2","지호","rain","시계부터 봤어요","어, 저 벌써 시계 봤어요. 일 분은커녕 몇 초도 가만히 못 있겠는데요."),
 ("F2","유진","booth","휴대전화를 꺼낸 사람","삼 초쯤 지났어요. 그날 처음 멈춘 사람도 휴대전화로 시간을 확인했대요. 존 데이비드 모텐슨 씨요."),
 ("M2","지호","tide","삼 분 일찍 온 사람","아까 삼 분 일찍 왔다는 분이죠. 그분은 어디서 들었어요?"),
 ("F2","유진","booth","벽에 기대서","벽에 기대서요. 한 번 지나치고, 도로 돌아와서 그 삼 분을 다 듣고 갔대요."),
 ("M2","지호","rain","유리문 건너편","저는 유리문 건너편 카페에서 일하던 분이 자꾸 생각나요. 그분은 벌써 출근을 했잖아요."),
 ("F2","유진","booth","발끝은 가게 안에","조지 틴들리 씨요. 발끝은 가게 안에 딱 붙여 놓고, 상체만 복도 쪽으로 쭉 내밀고 연주를 지켜봤대요."),
 ("M2","지호","tide","가방부터 출근","아, 그분은 발끝만 근무 중이었네요. 저도 내일 삼 분 일찍 가면, 책상에 가방만 먼저 출근시킬래요."),
]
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
            programme_key=key,thread_id="d"*64,speaker_name=line["speaker"],title=line["title"],text=line["text"],
            duration=line["slot"]+(6 if i+1==len(lines) else 0),audio_file=line["file"],now=t.now)
        ids.append(segment["id"])
        if panel:
            assert t.store.resolve_panel_ask(invite["id"],AskState.ANSWERED,reply_segment_id=segment["id"],now=t.now)
            assert not t.store.reply_origin_current(segment["id"],t.now,starting=True)
            replies[segment["id"]]=line["sha256"]
            pairs.append({"question":ids[-2],"answer":ids[-1],"index":invite["turn_index"]})
        else:
            invite=t.store.create_panel_ask(ask_segment_id=segment["id"],guest="guest-c",
                  prompt="Off-air note for this invitation",now=t.now)
            pins.append(line["sha256"])
    assert len(replies)==len(pins)==6 and not set(replies.values()).intersection(pins)
    private.write_text('[channels.main]\nprofile="full-hd"\naudio="stereo"\napproved_sha256='+json.dumps(pins)
        +"\n[channels.main.approved_panel_replies]\n"+"".join(f'"{k}" = "{v}"\n' for k,v in replies.items()))
    private.chmod(0o600)
    (out/"research.json").write_text(json.dumps({"facts":facts,"title":"누구의 삼 분","pairs":pairs,
         "unrelated_approvals":len(set(replies.values())&set(pins))},ensure_ascii=False,indent=2))
    return ids
