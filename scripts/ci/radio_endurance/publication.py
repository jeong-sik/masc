"""Link a dated report to the exact edition. Read public publisher metadata only. The desk, consent and review are simulated."""
import asyncio,hashlib,json,math,subprocess,sys,unittest
from pathlib import Path
from array import array
from datetime import datetime,timedelta,timezone
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase,EDITOR
from unittest.mock import patch
import news_wire,aiohttp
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
pages=[
  {
    "title": "신년 해돋이 수도권-강원-영남서 구름사이로 볼듯",
    "publisher": "동아일보",
    "source_id": "donga-society",
    "url": "https://www.donga.com/news/Society/article/all/20261230/135294579/2",
    "published_at": 1798659000,
    "expires_at": 1798745400
  },
  {
    "title": "태릉CC에 6800채 주택 공급, 세계유산평가 통과",
    "publisher": "동아일보",
    "source_id": "donga-society",
    "url": "https://www.donga.com/news/Economy/article/all/20261230/135294581/2",
    "published_at": 1798659000,
    "expires_at": 1798745400
  },
  {
    "title": "조기정신증 첫 국가검진서 청년 16만명 ‘전문의 진단 필요’···우울증 의심 비율도 전 연령대서 최고",
    "publisher": "경향신문",
    "source_id": "khan-society",
    "url": "https://www.khan.co.kr/article/202612310500001",
    "published_at": 1798660800,
    "expires_at": 1798747200
  },
  {
    "title": "2027 해맞이 총정리! 서울 명소 15곳, 랜선까지 OK",
    "publisher": "내 손안에 서울",
    "source_id": "seoul",
    "url": "https://mediahub.seoul.go.kr/archives/2020471",
    "published_at": 1798614000,
    "expires_at": 1798700400
  },
  {
    "title": "보신각 타종, 광화문·DDP 카운트다운…서울 곳곳 송년·새해맞이",
    "publisher": "연합뉴스",
    "source_id": "yonhap-society",
    "url": "https://www.yna.co.kr/view/AKR20261230145900004",
    "published_at": 1798660801,
    "expires_at": 1798747201
  }
]
web=pages[0]["url"]
posted=datetime.fromtimestamp(pages[0]["published_at"],kst)
words="바로잡습니다. 앞서 새해 해돋이 전망을 전하면서 동아일보 어제자 기사라고 말씀드렸죠. 기사가 나온 때는 오늘, 십이월 마지막 날 새벽 네 시 반입니다. 기사 주소에 적힌 날짜를 발행일로 잘못 읽었습니다. 죄송합니다."
meta=dict(role="ScriptDeskCase. Simulated clock, consent and review. The previous version stops before recording. No live operation.",author="Codex",url=web,published=posted.isoformat(),spoken=words,observations=[],version=tag,sample=[])
def save():
    (out/(tag+"-clock.json")).write_text(json.dumps(meta,ensure_ascii=False,indent=2)+"\n")
class Desk(ScriptDeskCase):
    async def runTest(self):
        self.now=posted.replace(hour=5,minute=32).timestamp()
        self.enable_newsroom()
        meta["clock"]=datetime.fromtimestamp(self.now,kst).isoformat()
        (self.root/"news-feeds.json").write_text(json.dumps({"version":1,"channels":{"main":sorted({row["source_id"] for row in pages})}}))
        desk="radio_newsroom"
        actor="host-a"
        item=self.store.accept_lead("main",pages[0],self.now)
        read=dict(action="lookup",source_url=web,channel="main")
        chosen=await self.call(actor,desk,**read)
        self.assertEqual(chosen["item_id"],item)
        self.assertEqual(chosen["source"]["published_at"],posted.timestamp())
        args=dict(action="resolve",item_id=item,channel="main",spoken_text=words,consent=True,air_now=True,verified_source=True,delivery="scripted",edition=chosen["edition"])
        draft=await self.call(actor,desk,**args)
        ref=dict(script_id=draft["script_id"],revision=1)
        grant=self.event(ref)
        unopened=await self.call(EDITOR,"radio_scripts",grant=grant)
        meta["without_request"]=unopened.get("publication")
        self.assertEqual(len(self.air.publisher_previews.jobs),0)
        self.assertFalse(self.voice.calls)
        if tag=="candidate":
            self.assertEqual(unopened["publication"]["status"],"not_checked")
        else:
            self.assertNotIn("publication",unopened)
        async def check(lead):
            params=dict(action="read_source",channel="main",item_id=lead)
            first=await self.call(actor,desk,**params)
            self.assertEqual(first["state"],"checking")
            await asyncio.gather(*(job for _,job in self.air.publisher_previews.jobs.values()))
            return await self.call("producer",desk,**params)
        # Same three captured metadata fields in both versions. The preview
        # sentence is synthetic. Request the current publisher pages separately.
        sample=pages[0]
        raw=(f'<head><meta property="og:url" content="{web}">'
             f'<meta property="og:title" content="{sample["title"]}">'
             f'<meta property="article:published_time" content="{posted.isoformat()}">'
             '<meta property="og:description" content="Publication verification rehearsal."></head>').encode()
        with patch("news_wire._publisher_bytes",return_value=raw) as get:
            checked=await check(item)
            editor=await self.call(EDITOR,"radio_scripts",grant=grant)
            author=await self.call(actor,"radio_scripts",script_id=ref["script_id"])
            self.assertNotIn("publication",author)
            self.assertNotIn("publication",author["history"][0]["copy"])
            get.assert_awaited_once_with(web)
        meta["snapshot"]=dict(publication=checked.get("publication"),clock_at_review=editor.get("publication"),clock_to_author=author.get("publication"),feed=checked["source"]["published_at"],edition=chosen["edition"],url=web)
        save()
        if tag=="before":
            self.assertNotIn("publication",editor)
            self.assertNotIn("publication",checked)
            return
        self.assertEqual(checked["edition"],chosen["edition"])
        self.assertEqual(checked["publication"],editor["publication"])
        self.assertEqual(editor["publication"]["status"],"matches")
        self.assertEqual(editor["publication"]["article"],posted.isoformat())
        self.assertIsNone(checked["source"]["verified_at"])
        await self.air.publisher_previews.close()
        self.air.publisher_previews=news_wire.PublisherPreviews()
        for n,page in enumerate(pages):
            key=item if n==0 else self.store.accept_lead("main",page,self.now)
            summary=dict(url=page["url"],source_id=page["source_id"])
            stats=[]
            native=news_wire._publisher_bytes
            async def observe(url):
                self.assertEqual(url,page["url"])
                trace=aiohttp.TraceConfig()
                async def status(session,ctx,params):
                    summary["http"]=params.response.status
                trace.on_request_end.append(status)
                session=aiohttp.ClientSession
                with patch.object(aiohttp,"ClientSession",side_effect=lambda **options:session(trace_configs=[trace],**options)):
                    data=await native(url)
                stats.append(dict(at=datetime.now(kst).isoformat(),http=200,bytes=len(data),sha256=hashlib.sha256(data).hexdigest()))
                return data
            with patch("news_wire._publisher_bytes",side_effect=observe) as get:
                params=dict(action="read_source",channel="main",item_id=key)
                initial=await self.call(actor,desk,**params)
                self.assertEqual(initial["state"],"checking")
                await asyncio.gather(*(job for _,job in self.air.publisher_previews.jobs.values()))
                get.assert_awaited_once_with(page["url"])
                ok=self.air.publisher_previews.cached(self.store.get_newsroom_item(key),self.now) is not None
                review=await self.call("producer",desk,**params,rejected=not ok)
            summary.update(download=stats,usable=ok)
            if ok:
                self.assertEqual(review["source"]["url"],page["url"])
                self.assertEqual(review["source"]["published_at"],page["published_at"])
                self.assertTrue(review["untrusted_content"])
                self.assertIsNone(review["source"]["verified_at"])
                summary["publication"]=review["publication"]
                summary["edition"]=review["edition"]
                if n==0:
                    current=await self.call(EDITOR,"radio_scripts",grant=grant)
                    self.assertEqual(current["publication"],review["publication"])
                    self.assertEqual(current["publication"]["status"],"matches")
                    self.assertEqual(editor["history"][0]["copy"]["newsroom"]["edition"],review["edition"])
            else:
                summary["refused"]=True
            meta["sample"].append(summary)
            save()
        # The rehearsal is bound to the measured capture. A live reading that
        # differs from the capture must not silently stand in for it.
        if not meta["sample"][0]["usable"]:
            await self.air.publisher_previews.close()
            self.air.publisher_previews=news_wire.PublisherPreviews()
            with patch("news_wire._publisher_bytes",return_value=raw):
                await check(item)
        self.assertEqual((await self.call(EDITOR,"radio_scripts",grant=grant))["publication"],checked["publication"])
        reject=meta['observations']
        async def deny(kind,tool=desk,who=actor,**arg):
            await self.call(who,tool,**arg,rejected=True)
            reject.append(kind)
            save()
        voices=[]
        if tag=="candidate":
            async def record(speaker, text, *, eligible=None, **options):
                if eligible is not None and not eligible():return None,0
                dest=self.store.audio_dir/"spoken_00.mp3"
                assert speaker=="host-a" and text==words
                data=await asyncio.to_thread(render,speaker,text,dest)
                voices.append(data)
                (out/"correction.mp3").write_bytes(dest.read_bytes())
                return dest.name,data["samples"]/48000
            self.voice.synthesize=record
            for label,kwargs in [("no_note",{"verified_source":True}),("note_only",{"feedback":"발행 정보 확인"})]:
                await deny(label,"radio_script_review",EDITOR,grant=grant,decision="approve",**ref,**kwargs)
            self.assertFalse(self.voice.calls)
            self.assertFalse(voices)
            await self.review(EDITOR,**ref,decision="approve",verified_source=True,feedback="주소와 발행 시각이 다른 이유를 확인했습니다.")
            self.assertEqual(len(voices),1)
            meta["rendered"]=voices[0]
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
