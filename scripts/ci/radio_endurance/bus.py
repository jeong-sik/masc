"""Exercise the reviewer and the presenter against the station with a generated spoken exchange."""
import asyncio
import hashlib
from datetime import datetime,timezone,timedelta
import json
import math
from pathlib import Path
import subprocess
import sys
import unittest
from array import array

out, tag = Path(sys.argv[1]), sys.argv[2]
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_desk_panel_turns import PanelTurns, EDITOR


def media(*args,source=None):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*args],input=source)
def read_pcm(dest):
    return media("-i",str(dest),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","-")
def render(who,words,dest):
    style={"host-a":"F2","guest-c":"M2"}[who]
    if tag=="candidate":
        model=out.parent/"model"
        cli=[sys.executable,"-B","addons/radio/say_live.py","--model",str(model),"--style",style,"--threads","2","--lang","ko"]
        scan=json.loads(subprocess.check_output(cli+["--check"],input=words.encode(),timeout=60))
        said=words
        if scan["refused"]:
            said=words.translate(str.maketrans({"—":"-","“":'"',"”":'"',"‘":"'","’":"'","…":"...","〈":"","〉":""}))
            assert said!=words
            assert not json.loads(subprocess.check_output(cli+["--check"],input=said.encode(),timeout=60))["refused"]
        wav=subprocess.check_output(cli,input=said.encode(),timeout=90)
        raw=media("-i","pipe:0","-af","highpass=f=75,loudnorm=I=-23:TP=-2:LRA=7,aresample=48000",
                  "-ar","48000","-ac","1","-f","s16le","pipe:1",source=wav)
        xs=array("h",raw)
        sound=[i for i,x in enumerate(xs) if abs(x)>=33]
        assert len(sound)>4800
        start=sound[0]
        end=sound[-1]+1
        # Leave a short breath either side. Keep every voiced sample.
        before,after=(21000 if dest.name=="spoken_00.mp3" else 7200),(22000 if dest.name=="spoken_04.mp3" else 8400)
        n,m=max(0,start-before),min(len(xs),end+after)
        assert all(abs(sample)<33 for sample in xs[:n]+xs[m:])
        voiced=bytes(2*(before-start+n))+xs[n:m].tobytes()+bytes(2*(after-m+end))
        raw_samples=len(voiced)//2
        # The station reserves at least one second per voice. Let a quick
        # reaction breathe through that cut instead of lengthening speech.
        room=max(0,48000-raw_samples)
        print("spoken",dest.name,style,"original samples",raw_samples,"padding",room,flush=True)
        voiced+=bytes(2*room)
        media("-f","s16le","-ar","48000","-ac","1","-i","pipe:0","-c:a","libmp3lame","-b:a","160k",str(dest),source=voiced)
    else:
        raise ValueError(tag)
    dest.chmod(0o600)
    samples=array("h",read_pcm(dest))
    peak=max(map(abs,samples))
    print('decoded',len(samples),'peak',peak,flush=True)
    assert len(samples)==raw_samples+room and len(samples)>=48000 and 256<peak<32767
    return dict(samples=len(samples),unadjusted_samples=raw_samples,trailing_silence_added=room,peak_dbfs=round(20*math.log10(peak/32768),2),
                sha256=hashlib.sha256(dest.read_bytes()).hexdigest(),voice=who,style=style,text=words,tts_input=said)
def stamp(sec):
    ms=round(sec*1000)
    return f"00:{ms//60000:02}:{ms//1000%60:02}.{ms%1000:03}"
def listen(segments,voices,*,prefix="window",material=tag):
    assert material in {tag,"raw"} and prefix in {"window","draft"}
    outpcm=bytearray()
    subs=["WEBVTT",""]
    for i,part in enumerate(segments):
        assert part["audio_file"]==f"spoken_{i:02d}.mp3"
        dest=out/(material+"-"+part["audio_file"])
        assert hashlib.sha256(dest.read_bytes()).hexdigest()==voices[i]["sha256"] and part["text"]==voices[i]["text"]
        data=read_pcm(dest)
        assert len(data)==2*voices[i]["samples"]
        start=len(outpcm)/96000
        outpcm.extend(data)
        stop=len(outpcm)/96000
        speaker="유진" if part["speaker"]=="host-a" else "지호"
        subs.extend([stamp(start)+" --> "+stamp(stop),speaker+" · "+part["text"],""])
    (out/(prefix+".ko.vtt")).write_text("\n".join(subs)+"\n")
    for suffix,opts in (("wav",["-c:a","pcm_s16le"]),("m4a",["-c:a","aac","-b:a","160k","-movflags","+faststart"])):
        media("-ar","48000","-ac","1","-f","s16le","-i","pipe:0",*opts,str(out/(prefix+"."+suffix)),source=bytes(outpcm))
    assert outpcm==read_pcm(out/(prefix+".wav"))
    decoded=read_pcm(out/(prefix+".m4a"))
    assert abs(len(decoded)-len(outpcm))<4096
    return dict(bytes=len(outpcm),samples=len(outpcm)//2,seconds=len(outpcm)/96000,
                sha256=hashlib.sha256(outpcm).hexdigest(),aac_samples=len(decoded)//2,
                method="join the separately decoded recordings in playout order, without broadcast effects or bed")

class Demonstration(PanelTurns):
    async def runTest(self):
        self.now=datetime.fromtimestamp(self.now,timezone(timedelta(hours=9))).replace(year=2026,month=12,day=31).timestamp()
        self.current_affairs()
        self.cfg.write_text(self.cfg.read_text().replace(
            "[station]", "[station]\nexplicit_panel_turns = true\nauto_dj_enabled = false"))
        self.cfg_live.reload_strict()
        voices = []
        async def record(speaker, words, *, eligible=None, **_):
            if eligible is not None and not eligible():
                return None, 0
            name = "spoken_%02d.mp3" % len(voices)
            dest = self.store.audio_dir / name
            meta = await asyncio.to_thread(render, speaker, words, dest)
            voices.append(meta)
            (out / (tag + "-" + name)).write_bytes(dest.read_bytes())
            return name, meta["samples"] / 48000
        self.voice.synthesize = record
        self.air.prepare_panel = True
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b"})
        await self.air.play_track(actor=None,channel="main",track_id=self._second_cinema_song())
        lines=["이천이십삼 년 일월, 서울 상계동에 새벽 세 시 오십 분에 출발하는 팔일사육 번 버스가 생겼어요. 첫차가 십오 분 빨라졌대서, 전 도착 시각부터 십오 분 당겨 봤거든요.","그런데 어떤 분한텐 오히려 천천히 갈 수 있는 시간이더라고요.","천천히요?","갈아탈 때요. 그달 엠비시가 버스에서 만난 승객 한 분은, 이제 환승할 때 뛰지 않아도 돼서 한결 여유롭다고 하셨어요.","아, 안 뛰어도 되는 십오 분. 이듬해 서울시가 공개한 설문엔 차 안이 붐빈다는 얘기, 배차 간격을 줄여 달라는 얘기도 나왔어요. 첫차 얘길 하러 왔다가, 전 이제 두 번째 버스가 궁금해졌어요."]
        report={"publisher":"MBC 뉴스데스크 · 지윤수","published_on":"2023-01-18","url":"https://imnews.imbc.com/replay/2023/nwdesk/article/6446918_36199.html","fact":"서울 상계동에서 새벽 3시 50분 출발한 8146번은 기존 첫차보다 15분 빨랐다. 승객 한 명은 환승할 때 뛰지 않아도 돼 여유롭다고 말했다. 실제 도착 시각과 현재 시각표는 확인하지 않았다."}
        first=await self.draft(track_id=None,text=lines[0],ask_guest="guest-c",delivery="scripted",panel_report=report)
        intro=await self.call(EDITOR,"radio_scripts",grant=self.event(first))
        self.assertEqual(intro["history"][0]["copy"]["panel_report"],report)
        await self.review(EDITOR,**first,decision="approve",feedback="확인 표시를 누락한 시험입니다.",rejected=True)
        self.assertFalse((await self.call("guest-c","radio_inbox"))["questions"])
        self.assertFalse(voices)
        await self.review(EDITOR,**first,decision="approve",verified_source=True,feedback="당시 첫차 출발 시각과 비교 기준을 취재 원문에서 대조했습니다. 도착에 관한 생각은 진행자의 해석입니다.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(invite["host_text"],lines[0])
        self.assertEqual(invite["panel_report"],{**report,"untrusted_content":True})
        await self.call("guest-c","radio_panel_reply",ask_id=invite["ask_id"],decision="accept",
                        text=lines[1],consent=True)
        choices=await self.panel_choices()
        prep=choices["panel_followup"]
        self.assertNotIn("panel_comment",choices)
        self.assertEqual(prep["basis"],"prepared")
        call=prep["suggested_call"]
        draft=await self.call("host-a",**call,consent=True,text=lines[2])
        await self.review(EDITOR,script_id=draft["script_id"],revision=draft["revision"],
                          decision="approve",feedback="첫차가 빠른데 천천히 갈 수 있다는 손님의 말에 바로 되묻습니다.")
        second,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(second["host_text"],lines[2])
        self.assertNotEqual(invite["ask_id"],second["ask_id"])
        self.assertEqual(invite["thread_id"],second["thread_id"])
        await self.call("guest-c","radio_panel_reply",ask_id=second["ask_id"],decision="accept",
                        text=lines[3],consent=True)
        played=[await self.next_daily_item() for _ in range(4)]
        self.assertEqual([item["text"] for item in played],lines[:4])
        self.assertNotIn("panel_comment",await self.panel_choices())
        self.now=played[-1]["ends_at"]
        await self.air.tick()
        options=await self.panel_choices()
        self.assertNotIn('panel_song_intro',options)
        self.assertNotIn('panel_followup',options)
        solo=options["panel_comment"]["suggested_call"]
        self.assertEqual(solo["panel_reply_id"],played[-1]["id"])
        await self.call("host-a",**solo,text=lines[4],consent=False,rejected=True)
        reference={"publisher":"서울특별시 교통 분야","checked_on":"2026-12-31","url":"https://news.seoul.go.kr/traffic/archives/511129?listPage=8","fact":"2024년 1월 서울시가 공개한 8146번 탑승객 설문 결과에서 혼잡과 배차 간격이 불만으로 나왔고 간격 단축 의견도 있었다. 당시 이용객 전체의 뜻이나 현재 사정을 단정하지 않는다."}
        last=await self.call("host-a",**solo,text=lines[4],consent=True,script_source=reference)
        self.assertEqual(len(voices),4)
        ref={"script_id":last["script_id"],"revision":last["revision"]}
        editor=await self.call(EDITOR,"radio_scripts",grant=self.event(ref))
        self.assertEqual(editor["aired_dialogue"]["latest"]["answer"],lines[3])
        self.assertEqual(editor["history"][0]["copy"]["script_source"],reference)
        self.assertIn("source_check",editor)
        feedback="다음 해 서울시가 공개한 조사에서 승객이 지적한 혼잡, 간격 단축 제안을 확인했습니다. 현재 안내와 구별합니다."
        await self.review(EDITOR,**ref,decision="approve",feedback=feedback,rejected=True)
        self.assertEqual(len(voices),4)
        await self.review(EDITOR,**ref,decision="approve",feedback=feedback,verified_source=True)
        await self.air.tick()
        played.append(self.store.current_segment("main"))
        self.assertEqual(played[-1]["text"],lines[4])
        public=self.air.public_on_air("main")
        self.assertNotIn(report["url"],str(public))
        self.assertNotIn(reference["url"],str(public))
        self.assertNotIn(reference["fact"],str(public))
        self.now=played[-1]["ends_at"]
        await self.air.tick()
        states=[self.store.get_segment(p["id"])["status"] for p in played]
        self.assertTrue(all(s=="finished" for s in states))
        self.assertTrue(all(p["thread_id"]==invite["thread_id"] for p in played))
        self.assertEqual([p["speaker"] for p in played],["host-a","guest-c","host-a","guest-c","host-a"])
        self.assertFalse(any(p["track_id"] for p in played))
        self.assertEqual([i["text"] for i in voices],lines)
        self.assertEqual(self.store.count_open_panel_asks(),0)
        self.assertFalse(self.store.queued_segments())
        result={"version":tag,"prepared":prep.get("guidance"),"offers":sorted(k for k in options if k.startswith("panel_")),
                "invited":2,"open":self.store.count_open_panel_asks(),"playing":[p["text"] for p in played],"status":states,
                "first_reference":report,"citation_required_twice":True,"last_reference":reference,"confirmation_required":True,"reference_off_air":True,"test_routing":"simulated consent and assigned review calls","recordings":voices,"same_thread":True,"song_paired":False,"script":"Original by Codex. Two fictional presenters discuss the MBC interviews of January 2023 and the results reported by Seoul in January 2024. No field audio or live broadcast."}
        if tag=="candidate":
            result["listening_copy"]=listen(played,voices)
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    sys.exit(1)
