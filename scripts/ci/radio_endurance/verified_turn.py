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
        # Record the exact leading/trailing samples. Leave whole 1152-sample MP3 frames so the
        # last few frames never require an end trim larger than the encoder can signal.
        room+=(-(raw_samples+room))%1152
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
        self.now=datetime.fromtimestamp(self.now,timezone(timedelta(hours=9))).replace(year=2027,month=1,day=1).timestamp()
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
        lines=["비틀스 노래에 에릭 클랩턴이 리드 기타를 쳤어요. 그런데 정작 음반엔 이름이 빠졌어요.","그럼 누가 일렀어요?","비틀스요.","아, 본인들이요? 난 또 누가 기타 소리만 듣고 맞힌 줄 알았네.","저도 귀 좋은 척 좀 해 볼걸 그랬어요. 비틀스 홈페이지에 답이 있어요. 조지 해리슨이 쓴 곡, 와일 마이 기타 젠틀리 윕스. 곡 소개에 클랩턴 이름이 딱 적혀 있습니다."]
        reference={"publisher":"The Beatles","checked_on":"2027-01-01","url":"https://www.thebeatles.com/while-my-guitar-gently-weeps","fact":"조지 해리슨이 쓴 곡의 리드 기타를 에릭 클랩턴이 연주했고 음반에는 정식 크레딧이 없었다."}
        opening=dict(track_id=None,text=lines[0],ask_guest="guest-c",delivery="scripted",script_source=reference)
        if tag=="before":
            before=await self.call("host-a","radio_speak",channel="main",consent=True,rejected=True,
                                   **{k:v for k,v in opening.items() if v is not None})
            self.assertFalse(voices)
            self.assertFalse((await self.call("guest-c","radio_inbox"))["questions"])
            print("former decision",json.dumps(before,ensure_ascii=False))
            (out/"before.json").write_text(json.dumps(before,ensure_ascii=False))
            return
        first=await self.draft(**opening)
        intro=await self.call(EDITOR,"radio_scripts",grant=self.event(first))
        self.assertFalse(intro["history"][0]["copy"].get("panel_report"))
        self.assertEqual(intro["history"][0]["copy"]["script_source"],reference)
        self.assertIn("source_check",intro)
        await self.review(EDITOR,**first,decision="approve",feedback="원문 확인 전",rejected=True)
        self.assertFalse((await self.call("guest-c","radio_inbox"))["questions"])
        self.assertFalse(voices)
        await self.review(EDITOR,**first,decision="approve",verified_source=True,feedback="공식 곡 소개에서 연주자와 크레딧 누락을 확인했습니다.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(invite["host_text"],lines[0])
        self.assertNotIn("panel_report",invite)
        self.assertNotIn("script_source",invite)
        for check in (invite,self.air.public_on_air("main"),list(self.store.due_signals(self.now,limit=50))):
            self.assertNotIn(reference["url"],str(check))
            self.assertNotIn(reference["fact"],str(check))
        await self.call("guest-c","radio_panel_reply",ask_id=invite["ask_id"],decision="accept",
                        text=lines[1],consent=True)
        choices=await self.panel_choices()
        prep=choices["panel_followup"]
        self.assertNotIn("panel_comment",choices)
        self.assertEqual(prep["basis"],"prepared")
        call=prep["suggested_call"]
        draft=await self.call("host-a",**call,consent=True,text=lines[2])
        await self.review(EDITOR,script_id=draft["script_id"],revision=draft["revision"],
                          decision="approve",feedback="진행자가 출처를 한마디로 답합니다.")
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
        last=await self.call("host-a",**solo,text=lines[4],consent=True,script_source=reference)
        self.assertEqual(len(voices),4)
        ref={"script_id":last["script_id"],"revision":last["revision"]}
        editor=await self.call(EDITOR,"radio_scripts",grant=self.event(ref))
        self.assertEqual(editor["aired_dialogue"]["latest"]["answer"],lines[3])
        self.assertEqual(editor["history"][0]["copy"]["script_source"],reference)
        self.assertIn("source_check",editor)
        feedback="비틀스 곡 소개에서 작곡과 연주를 대조했습니다."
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
                "first_reference":reference,"free_opening":False,"last_reference":reference,"confirmation_required":True,"reference_off_air":True,"test_routing":"simulated consent and assigned review calls","recordings":voices,"same_thread":True,"song_paired":False,"script":"Two original fictional presenters discuss The Beatles official credit. No music, field recording, model decision or live broadcast."}
        if tag=="candidate":
            result["listening_copy"]=listen(played,voices)
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    sys.exit(1)
