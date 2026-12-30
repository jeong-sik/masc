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
        media("-f","s16le","-ar","48000","-ac","1","-i","pipe:0","-c:a","libmp3lame","-b:a","160k",str(dest),source=voiced)
    else:
        raise ValueError(tag)
    dest.chmod(0o600)
    samples=array("h",read_pcm(dest))
    peak=max(map(abs,samples))
    assert len(samples)>48000 and peak>256 and peak<32767
    return dict(samples=len(samples),peak_dbfs=round(20*math.log10(peak/32768),2),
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
        self.music_review_show()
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
        lines=["제야의 종을 서른세 번 치는 게, 옛날 새벽에 도성 문을 열던 파루에서 왔대요. 전 여태 한 해 마지막 소리라고만 생각했거든요.","저는 그중에 스물아홉 번째가 제일 기다려져요.","왜 하필 스물아홉이에요?","밤에 문을 닫을 때는 스물여덟 번 쳤대요. 거기서 한 번 더 울리면, 아, 지금은 여는 쪽이구나.","그럼 스물여덟까진 제가 셀게요. 그다음엔 같이 들어요."]
        first=await self.draft(track_id=None,text=lines[0],ask_guest="guest-c")
        await self.review(EDITOR,**first,decision="approve",feedback="제야 서른세 번을 도성 문을 열던 파루에 연결한 근거를 확인했습니다.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(invite["host_text"],lines[0])
        await self.call("guest-c","radio_panel_reply",ask_id=invite["ask_id"],decision="accept",
                        text=lines[1],consent=True)
        choices=await self.panel_choices()
        prep=choices["panel_followup"]
        self.assertNotIn("panel_comment",choices)
        self.assertEqual(prep["basis"],"prepared")
        call=prep["suggested_call"]
        draft=await self.call("host-a",**call,consent=True,text=lines[2])
        await self.review(EDITOR,script_id=draft["script_id"],revision=draft["revision"],
                          decision="approve",feedback="바로 전에 손님이 말한 스물아홉 번째가 왜 특별한지를 묻습니다.")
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
        solo=options["panel_comment"]["suggested_call"]
        self.assertEqual(solo["panel_reply_id"],played[-1]["id"])
        await self.call("host-a",**solo,text=lines[4],consent=False,rejected=True)
        reference={"publisher":"서울특별시 서울문화포털","url":"https://culture.seoul.go.kr/culture/main/contents.do?menuNo=200147","checked_on":"2026-12-31","fact":"도성 문을 닫을 때는 스물여덟 번, 여는 새벽에는 서른세 번 타종했다. 스물아홉 번째의 의미는 가상 인물의 상상이다."}
        last=await self.call("host-a",**solo,text=lines[4],consent=True,script_source=reference)
        self.assertEqual(len(voices),4)
        ref={"script_id":last["script_id"],"revision":last["revision"]}
        editor=await self.call(EDITOR,"radio_scripts",grant=self.event(ref))
        self.assertEqual(editor["history"][0]["copy"]["script_source"],reference)
        self.assertIn("source_check",editor)
        feedback="스물여덟까지 세겠다는 말이 문을 닫을 때 치던 횟수와 맞고 그다음은 두 사람의 상상입니다."
        await self.review(EDITOR,**ref,decision="approve",feedback=feedback,rejected=True)
        self.assertEqual(len(voices),4)
        await self.review(EDITOR,**ref,decision="approve",feedback=feedback,verified_source=True)
        await self.air.tick()
        played.append(self.store.current_segment("main"))
        self.assertEqual(played[-1]["text"],lines[4])
        public=self.air.public_on_air("main")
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
                "last_reference":reference,"confirmation_required":True,"reference_off_air":True,"test_routing":"simulated consent and assigned review calls","recordings":voices,"same_thread":True,"song_paired":False,"script":"Codex edited a separate version based on Yujin and Jiho's fictional exchange. Rehearsal only."}
        if tag=="candidate":
            result["listening_copy"]=listen(played,voices)
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


class Correction(PanelTurns):
    async def runTest(self):
        self.now=datetime.fromtimestamp(self.now,timezone(timedelta(hours=9))).replace(year=2026,month=12,day=31).timestamp()
        script="미즈호은행 소식에서 한 가지 바로잡습니다. 현금자동입출금기는 계속 열려 있다고 전해 드렸는데요. 연휴에 쉬는 곳도 있고, 기기마다 이용 시간이 다릅니다. 가시려는 곳의 운영 시간을 은행의 연말연시 안내에서 먼저 확인해 주세요."
        # Original copy written for this rehearsal, no recording or private material from the broadcast.
        initial="인터넷뱅킹이 쉬는 동안 현금자동입출금기는 계속 열려 있습니다."
        ref={"publisher":"みずほ銀行","url":"https://www.mizuhobank.co.jp/oshirase/nenmatsu2026.html","checked_on":"2026-12-31","fact":"미즈호은행 연말연시 공지에는 급한 송금 시 이용 대안으로 현금자동입출금기가 언급되지만 기기별 운영 시간과 휴무 예외가 있다."}
        voices=[]
        async def record(who,words,*,eligible=None,**_):
            if eligible is not None and not eligible():return None,0
            self.assertEqual(words,script)
            self.assertFalse(voices)
            f=self.store.audio_dir/"clarification.mp3"
            x=await asyncio.to_thread(render,who,words,f)
            voices.append(x)
            (out/f.name).write_bytes(f.read_bytes())
            return f.name,x["samples"]/48000
        self.voice.synthesize=record
        first=await self.draft(text=initial,track_id=None,delivery="scripted",script_source=ref)
        await self.review(EDITOR,**first,decision="revise",feedback="실제로 쉬는 곳이 있으니 계속 열린다는 단정을 고쳐 주세요.")
        change=await self.call("host-a","radio_script_revise",**first,text=script,consent=True)
        latest=dict(first,revision=change["revision"])
        view=await self.call(EDITOR,"radio_scripts",grant=self.event(latest))
        self.assertEqual([v["copy"]["script_source"] for v in view["history"]],[ref,ref])
        self.assertEqual(view["history"][0]["copy"]["text"],script)
        self.assertEqual([v["decision"] for v in view["history"]],[None,"revise"])
        await self.review(EDITOR,**latest,decision="approve",feedback="대체 경로의 예외가 있습니다.",rejected=True)
        self.assertFalse(voices)
        reviewed=await self.review(EDITOR,**latest,decision="approve",verified_source=True,
                                    feedback="은행의 연말연시 운영 시간 표와 예외를 확인했습니다.")
        await self.air.tick()
        playing=self.store.current_segment("main")
        self.assertEqual(playing["id"],reviewed["voice_segment_id"])
        self.assertEqual(playing["text"],script)
        on_air=self.air.public_on_air("main")
        self.assertNotIn(ref["url"],str(on_air))
        self.assertNotIn(ref["fact"],str(on_air))
        self.now=playing["ends_at"]
        await self.air.tick()
        final=self.store.get_segment(playing["id"])
        self.assertEqual(final["status"],"finished")
        self.assertEqual(len(voices),1)
        voice=voices[0]
        self.assertEqual(voice["text"],script)
        row=dict(last=latest["revision"],source=ref,rewrite=True,unconfirmed_rejected=True,
                 exact_spoken_text=playing["text"],voice=voice,finish=final["status"],duration_s=voice["samples"]/48000,
                 test_only="One correction written by Codex, simulated clock and review, no live deployment")
        print(json.dumps(row,ensure_ascii=False))
        (out/"clarification.json").write_text(json.dumps(row,ensure_ascii=False,indent=2))

if not unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Correction(),Demonstration()])).wasSuccessful():
    sys.exit(1)

# The model's unedited reading never enters the air queue.
raw=["제야의 종이 서른세 번인 건 새벽에 문을 열던 파루에서 온 숫자래요. 일 년을 닫는 밤에 열던 쪽을 쓰는 셈이에요.","여는 숫자로 한 해를 닫는다니, 그 반전이 좋아요. 저는 오히려 밤에 문을 닫던 인정 종 스물여덟 번이 끌리네요.","닫는 종이라니 오늘 처음 듣는 각이에요. 그런데 지금 보신각에 걸린 종은 팔십오 년에 새로 만든 종이고, 조선 때 종은 국립중앙박물관에 보관돼 있어요.","팔십오 년 종이었을 줄은 몰랐어요. 첫 타종이 걸고 바로 다음 날 광복절이었다니, 여는 종이 여는 날에 처음 울린 셈이라 나쁘지 않네요.","저는 결국 여는 쪽에 서게 됐어요. 다음 제야엔 서른셋을 세면서, 이 종이 밤을 닫는 게 아니라 새해 문을 미리 열어 두는 소리라고 생각할게요."]
voices=[]
draft=[]
for i,text in enumerate(raw):
    who="guest-c" if i%2 else "host-a"
    name=f"spoken_{i:02d}.mp3"
    meta=render(who,text,out/("raw-"+name))
    voices.append(meta)
    draft.append(dict(text=text,speaker=who,audio_file=name))
listen_raw=listen(draft,voices,prefix="draft",material="raw")
print("original model reading",listen_raw,flush=True)
(out/"draft.json").write_text(json.dumps(dict(lines=raw,recordings=voices,listening_copy=listen_raw,
    local_rehearsal=True,queued=False,source="Isolated GLM 5.3 Flash conversation over the deployed role text"),ensure_ascii=False,indent=2))
