"""Link a dated report to the exact edition. No publisher request or real radio station."""
import asyncio,hashlib,json,math,subprocess,sys,unittest
from pathlib import Path
from array import array
from datetime import datetime,timedelta,timezone
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase,EDITOR
from models import NewsroomKind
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

kst=timezone(timedelta(hours=9))
web="https://mediahub.seoul.go.kr/archives/2020442"
guide="https://www.seoul.go.kr/story/skate/pc.html"
posted=datetime(2026,12,24,13,0,tzinfo=kst)
updated=datetime(2026,12,24,15,29,tzinfo=kst)
words="서울광장 스케이트장 소식입니다. 저라면 천 원부터 챙겼을 텐데, 양손을 먼저 봐야겠어요. 서울시 안내를 보니 이번 겨울 한 시간에 천 원, 스케이트화랑 헬멧 빌리는 값도 들어 있어요. 손 전체를 덮는 장갑은 꼭 끼셔야 합니다. 눈이나 비, 미세먼지로 쉬어 갈 수도 있으니, 나서기 전에 운영 여부도 확인해 주세요."
meta=dict(role="ScriptDeskCase, simulated consent and review, isolated test clock. The before test uses a stub recorder. The candidate renders a new Korean clip with say_live.",author="Codex",url=web,guide=guide,source="내 손안에 서울 · 최승훈 시민기자",published=posted.isoformat(),updated=updated.isoformat(),spoken=words,observations=[],version=tag)
def save():
    (out/(tag+"-wire.json")).write_text(json.dumps(meta,ensure_ascii=False,indent=2)+"\n")
class Desk(ScriptDeskCase):
    async def runTest(self):
        self.now=posted.replace(hour=16,minute=12).timestamp()
        self.enable_newsroom()
        meta["clock"]=datetime.fromtimestamp(self.now,kst).isoformat()
        (self.root/"news-feeds.json").write_text(json.dumps({"version":1,"channels":{"main":["seoul"]}}))
        desk="radio_newsroom"
        actor="host-a"
        for i in range(15):
            self.store.create_newsroom_item(channel="main",kind=NewsroomKind.PITCH,author="writer",title="방송 기획 "+str(i),body="내부 기획",priority=5,now=self.now-120+i)
        headline="1,000원으로 즐기는 야간 스케이팅! '서울광장 스케이트장' 운영 시간은?"
        item=self.store.accept_lead("main",dict(source_id="seoul",title=headline,publisher="서울시",url=web,
             published_at=posted.timestamp(),expires_at=posted.timestamp()+72*3600),self.now)
        batch=(await self.call(actor,desk,channel="main",action="list",limit=20))["items"]
        self.assertEqual(batch[0]["kind"],"pitch")
        self.assertEqual(batch[15]["id"],item)
        meta["row"]=16
        meta["first_kind"]=batch[0]["kind"]
        reject=meta["observations"]
        async def deny(kind,tool=desk,who=actor,**arg):
            await self.call(who,tool,**arg,rejected=True)
            reject.append(kind)
            save()
        error=dict(action="resolve",channel="main",item_id=batch[0]["id"],status="approved",verified_source=True)
        await deny("proposal_and_script",**error,spoken_text=words)
        await deny("pitch_is_not_article",**error)
        self.assertEqual(self.store.get_newsroom_item(batch[0]["id"])["status"],"pending")
        args=dict(action="resolve",item_id=item,channel="main",spoken_text=words,consent=True,air_now=True,verified_source=True,delivery="scripted")
        read=dict(action="lookup",source_url=web,channel="main")
        voices=[]
        if tag=="candidate":
            async def record(speaker, text, *, eligible=None, **options):
                if eligible is not None and not eligible():return None,0
                dest=self.store.audio_dir/"spoken_00.mp3"
                assert speaker=="host-a" and text==words
                data=await asyncio.to_thread(render,speaker,text,dest)
                voices.append(data)
                (out/"seoul-ice.mp3").write_bytes(dest.read_bytes())
                return dest.name,data["samples"]/48000
            self.voice.synthesize=record
            await deny("guest",who="guest-c",**read)
            await deny("url_differs",**{**read,"source_url":web+"?a=2"})
            await deny("non_station_url",**{**read,"source_url":"https://example.invalid/press"})
            chosen=await self.call(actor,desk,**read)
            self.assertEqual(chosen["title"],headline)
            self.assertEqual(chosen["item_id"],item)
            self.assertEqual(chosen["source"]["published_at"],posted.timestamp())
            self.assertNotIn("body",chosen)
            self.assertIsNone(chosen["source"]["verified_at"])
            args.update(edition=chosen["edition"])
            other=self.store.accept_lead("main",dict(source_id="seoul",title="다른 공연 소식",publisher="서울시",url="https://mediahub.seoul.go.kr/archives/5",published_at=posted.timestamp(),expires_at=self.now+600),self.now)
            for title,change in [("mismatched_lead",dict(item_id=other)),("wrong_channel",dict(channel="lounge")),
                    ("no_source",dict(verified_source=False)),("no_consent",dict(consent=False)),
                    ("pitch_id",dict(item_id=batch[0]["id"]))]:
                await deny(title,**{**args,**change})
            self.assertIsNone(self.store.get_newsroom_item(other)["source"]["verified_at"])
        else:
            await deny("no_url_lookup",**read)
        draft=await self.call(actor,desk,**args)
        ref={"script_id":draft["script_id"],"revision":1}
        grant=self.event(ref)
        edited=await self.call(EDITOR,"radio_scripts",grant=grant)
        meta["review_source"]=edited.get("wire_source")
        if tag=="candidate":
            source=edited["wire_source"]
            self.assertEqual(source["url"],web)
            self.assertEqual(source["published_at"],posted.timestamp())
            self.assertEqual(edited["history"][0]["copy"]["newsroom"]["edition"],chosen["edition"])
            self.assertNotIn("wire_source",await self.call(actor,"radio_scripts",script_id=draft["script_id"]))
            for key,who,mod in [
                ("review_missing_evidence",EDITOR,{"verified_source":True}),
                ("review_missing_attestation",EDITOR,{"feedback":"근거 대조"}),
                ("author_approval",actor,{"feedback":"근거 대조","verified_source":True}),
                ("plain_review",EDITOR,{})]:
                await deny(key,"radio_script_review",who,grant=grant,decision="approve",**mod,**ref)
            self.assertFalse(voices)
            self.assertFalse(self.store.queued_segments())
            self.assertIsNone(self.air.public_on_air("main")["playing"])
            await self.review(EDITOR,**ref,decision="approve",verified_source=True,feedback="서울광장 기사와 서울시 안내에서 대여 항목, 한 시간 기준 요금, 장갑과 기상 예외를 대조했습니다.")
            self.assertEqual(len(voices),1)
            meta["rendered"]=voices[0]
            meta["approval_without_check"]=False
        else:
            await self.review(EDITOR,**ref,decision="approve")
            self.assertTrue(self.voice.calls)
            meta["approval_without_check"]=True
        await self.air.tick()
        now=self.air.public_on_air("main")["playing"]
        self.assertTrue(now["is_newsroom"])
        self.assertEqual(now["source"]["url"],web)
        self.assertEqual(self.store.get_newsroom_item(item)["status"],"aired")
        current=self.store.current_segment("main")
        self.assertEqual(current["text"],words)
        meta["source_at_start"]=dict(now["source"])
        meta["air_seconds"]=current["duration"]
        meta["is_newsroom"]=now["is_newsroom"]
        if tag=="candidate":
            # The event clock stores two Unix timestamps. Check both the exact
            # station length and every decoded PCM sample at the media clock.
            nominal=voices[0]["samples"]/48000
            meta["nominal"]=nominal
            meta["epoch_error_s"]=current["duration"]-nominal
            meta["actual_samples"]=round(current["duration"]*48000)
            self.assertEqual(current["duration"],current["ends_at"]-current["started_at"])
            self.assertEqual(current["ends_at"],current["started_at"]+nominal)
            self.assertEqual(meta["actual_samples"],voices[0]["samples"])
            self.assertLessEqual(abs(meta["epoch_error_s"]),math.ulp(current["started_at"]))
            self.assertEqual(hashlib.sha256((self.store.audio_dir/current["audio_file"]).read_bytes()).hexdigest(),voices[0]["sha256"])
            await deny("already_aired",**read)
        self.now=current["ends_at"]
        await self.air.tick()
        meta["final"]=self.store.get_segment(current["id"])["status"]
        self.assertEqual(meta["final"],"finished")
        save()
        print(tag,len(reject),meta["final"],meta["air_seconds"],flush=True)
if not unittest.TextTestRunner(verbosity=2).run(Desk()).wasSuccessful():sys.exit(1)
