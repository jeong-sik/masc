"""Exercise the reviewer and the presenter against the station with a generated spoken exchange."""
import asyncio
import hashlib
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
from test_radio_desk_newsroom import SegmentKind,FillSource,_kst_ts


def media(*args,source=None):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror","-threads","1","-filter_threads","1",*args],input=source)
def read_pcm(dest):
    return media("-i",str(dest),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","-")
def render(who,words,dest):
    style={"host-a":"F2","guest-c":"M2"}[who]
    if tag=="previous":
        model=out.parent/"model"
        cli=[sys.executable,"-B","addons/radio/say_live.py","--model",str(model),"--style",style,"--threads","2","--lang","ko"]
        scan=json.loads(subprocess.check_output(cli+["--check"],input=words.encode(),timeout=60))
        assert not scan["refused"]
        wav=subprocess.check_output(cli,input=words.encode(),timeout=90)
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
        i=int(dest.stem.rsplit("_",1)[1])
        previous=json.loads((out/"previous.json").read_text())["recordings"][i]
        assert (previous["voice"],previous["text"])==(who,words)
        dest.write_bytes((out/("previous-"+dest.name)).read_bytes())
    dest.chmod(0o600)
    samples=array("h",read_pcm(dest))
    peak=max(map(abs,samples))
    assert len(samples)>48000 and peak>256
    return dict(samples=len(samples),peak_dbfs=round(20*math.log10(peak/32768),2),
                sha256=hashlib.sha256(dest.read_bytes()).hexdigest(),voice=who,style=style,text=words)
def stamp(sec):
    ms=round(sec*1000)
    return f"00:{ms//60000:02}:{ms//1000%60:02}.{ms%1000:03}"
def listen(segments,voices):
    outpcm=bytearray()
    subs=["WEBVTT",""]
    for i,part in enumerate(segments):
        assert part["audio_file"]==f"spoken_{i:02d}.mp3"
        dest=out/(tag+"-"+part["audio_file"])
        assert hashlib.sha256(dest.read_bytes()).hexdigest()==voices[i]["sha256"] and part["text"]==voices[i]["text"]
        data=read_pcm(dest)
        assert len(data)==2*voices[i]["samples"]
        start=len(outpcm)/96000
        outpcm.extend(data)
        stop=len(outpcm)/96000
        speaker="유진" if part["speaker"]=="host-a" else "지호"
        subs.extend([stamp(start)+" --> "+stamp(stop),speaker+" · "+part["text"],""])
    (out/"window.ko.vtt").write_text("\n".join(subs)+"\n")
    for suffix,opts in (("wav",["-c:a","pcm_s16le"]),("m4a",["-c:a","aac","-b:a","160k","-movflags","+faststart"])):
        media("-ar","48000","-ac","1","-f","s16le","-i","pipe:0",*opts,str(out/("window."+suffix)),source=bytes(outpcm))
    assert outpcm==read_pcm(out/"window.wav")
    decoded=read_pcm(out/"window.m4a")
    assert abs(len(decoded)-len(outpcm))<4096
    return dict(bytes=len(outpcm),samples=len(outpcm)//2,seconds=len(outpcm)/96000,
                sha256=hashlib.sha256(outpcm).hexdigest(),aac_samples=len(decoded)//2,
                method="join the separately decoded recordings in playout order, without broadcast effects or bed")

class Demonstration(PanelTurns):
    async def runTest(self):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace("start_hour = 0","start_hour = 2",1).replace(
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
        zero=_kst_ts(2,0)
        self.now=zero
        snapshots=[]
        # Open the scheduled shift. Raw segment insertions alone cannot put a host on duty.
        channel=self.cfg_live.station.channel("main")
        def shift():
            host,row,_,_=self.air.effective_host(channel,self.now,self.cfg_live.station.tz())
            return dict(host=host,active=self.air._presenter_on_air(channel,host,row),slot=row["status"] if row else None)
        before=shift()
        await self.air.tick()
        live=shift()
        print("host before/after the opening tick",before,live)
        self.assertTrue(live["active"])
        key=self.air._programme_key(channel,self.now)
        def pick(delta,secs,track):
            part=self.store.enqueue_segment(channel="main",kind=SegmentKind.TRACK,duration=secs,
                                              speaker="station",track_id=track,programme_key=key,now=zero+delta)
            self.assertTrue(self.store.start_segment(part["id"],zero+delta,fill=FillSource.STANDBY))
            return part["id"]
        async def snapshot(total,ref):
            quick=await self.call("host-a","radio_status",channel="main",discussion=True)
            actual=quick["channel"].get("slot_progress")
            grant=self.event(ref)
            self.assertTrue(grant)
            review=await self.call(EDITOR,"radio_scripts",grant=grant)
            self.assertEqual(actual,review.get("slot_progress"))
            self.assertNotIn("slot_progress",str(self.air.public_on_air("main")))
            guest=await self.call("guest-c","radio_status",channel="main",discussion=True)
            self.assertNotIn("slot_progress",guest["channel"])
            if tag=="candidate":
                self.assertEqual(actual,dict(slot_start=zero,as_of=self.now,elapsed_seconds=self.now-zero,
                                             tracks_started=total))
            else:
                self.assertIsNone(actual)
            snapshots.append(dict(at=self.now-zero,expected=total,host=actual,editor=review.get("slot_progress")))
        a=pick(29,281,self.track["id"])
        self.now=zero+71
        lines=[
            "미완성 클럽, 유진입니다. 지호 씨, 원고가 세 개예요. 최종, 진짜 최종, 진짜 진짜 최종. 전 자꾸 맨 앞에 게 눈에 밟혀요.",
            "전 수정한 시간부터 볼래요. 진짜를 두 번이나 붙였다가 좀 민망해서, 도로 최종이라고 저장했을 수도 있잖아요.",
            "아, 그게 맨 나중에 쓴 걸 수도 있겠다. 비치 하우스가 스페이스 송을 실은 다섯 번째 음반을 내면서 그랬어요. 멜로디와 악기 몇 개를 중심에 두고, 다시 단순하게 갔다고요.",
            "전 그 다시가 좋아요. 처음부터 한 줄인 거랑, 열 줄 쓰고 한 줄 남긴 건 다르잖아요.",
            "그럼 저도 한마디만 남길게요. 진짜."
        ]
        first=await self.draft(track_id=None,text=lines[0],ask_guest="guest-c")
        await snapshot(1,first)
        self.store.finish_segment(a,now=zero+310)
        pick(348,436,self._second_cinema_song())
        self.now=zero+386
        await snapshot(2,first)
        await self.review(EDITOR,**first,decision="approve",feedback="저장한 순서를 단정하지 않아 손님이 뒤집을 수 있어요.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(invite["host_text"],lines[0])
        await self.call("guest-c","radio_panel_reply",ask_id=invite["ask_id"],decision="accept",
                        text=lines[1],consent=True)
        choices=await self.panel_choices()
        if "panel_followup" not in choices:
            print("desk state",json.dumps((await self.call("host-a","radio_status",channel="main",discussion=True))["channel"],ensure_ascii=False))
        prep=choices["panel_followup"]
        self.assertNotIn("panel_comment",choices)
        self.assertEqual(prep["basis"],"prepared")
        call=prep["suggested_call"]
        draft=await self.call("host-a",**call,consent=True,text=lines[2])
        await self.review(EDITOR,script_id=draft["script_id"],revision=draft["revision"],
                          decision="approve",feedback="음반사가 올린 밴드의 소개 글과 대조했습니다.")
        second,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(second["host_text"],lines[2])
        self.assertNotEqual(invite["ask_id"],second["ask_id"])
        self.assertEqual(invite["thread_id"],second["thread_id"])
        await self.call("guest-c","radio_panel_reply",ask_id=second["ask_id"],decision="accept",
                        text=lines[3],consent=True)
        played=[await self.next_daily_item() for _ in range(4)]
        self.assertEqual([item["text"] for item in played],lines[:4])
        self.assertEqual(played[0]["started_at"],zero+784)
        self.assertNotIn("panel_comment",await self.panel_choices())
        self.now=played[-1]["ends_at"]
        await self.air.tick()
        options=await self.panel_choices()
        solo=options["panel_comment"]["suggested_call"]
        self.assertEqual(solo["panel_reply_id"],played[-1]["id"])
        await self.call("host-a",**solo,text=lines[4],consent=False,rejected=True)
        last=await self.call("host-a",**solo,text=lines[4],consent=True)
        self.assertEqual(len(voices),4)
        await self.review(EDITOR,script_id=last["script_id"],revision=last["revision"],decision="approve")
        await self.air.tick()
        played.append(self.store.current_segment("main"))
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
        result={"version":tag,"shift":[before,live],"snapshots":snapshots,"spoken_at":played[0]["started_at"]-zero,
                "scenario":"Whole seconds from the submitted, reviewed and aired opening. Two simulated station tracks, no music in the audio. New fictional dialogue.",
                "source":"https://www.subpop.com/releases/beach_house/depression_cherry","prepared":prep.get("guidance"),"offers":sorted(k for k in options if k.startswith("panel_")),
                "invited":2,"open":self.store.count_open_panel_asks(),"playing":[p["text"] for p in played],"status":states,
                "recordings":voices,"same_thread":True,"song_paired":False,"script":"Original fixed Korean dialogue supplied by Codex. Neither a Keeper output nor live audio."}
        if tag=="candidate":
            old=json.loads((out/"previous.json").read_text())
            self.assertIsNone(old["prepared"])
            self.assertTrue(result["prepared"])
            self.assertEqual(old["recordings"],voices)
            result["listening_copy"]=listen(played,voices)
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    sys.exit(1)
