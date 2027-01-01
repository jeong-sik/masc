"""Exercise both local publications with five synthetic news bulletins. No production reports or audio."""
from pathlib import Path
from zipfile import ZipFile
from html.parser import HTMLParser
import sys,json,unittest
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests,Delivery,Verdict
import daily_studio
version,folder=sys.argv[1:]
records=[]
class Links(HTMLParser):
    def __init__(self):
        super().__init__();self.hrefs=[]
    def handle_starttag(self,name,attrs):
        if name=="a":self.hrefs.append(dict(attrs).get("href"))
class Run(DailyTests):
    async def runTest(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20","end_hour = 24"))
        self.cfg.reload_strict()
        end=self.cfg.station.broadcast_day(self.clock())[1]
        self.clock.advance(end-self.clock()-320)
        engine=self.voice.synthesize
        times=[27.052018,48.7,23.308005,54.557279,72.7]
        items=[]
        async def length(*args,**kwargs):
            f,t=await engine(*args,**kwargs)
            return f,times[len(self.voice.calls)-1]
        self.voice.synthesize=length
        async def mark(name,n,corrected=0):
            await self.refresh()
            with ZipFile(self.output/(self.day+".zip"))as f:document=f.read("index.html")
            html=(self.output/(self.day+".html")).read_bytes()
            urls={w["source"]["url"]for w in items}
            counts=[]
            for page in [html,document]:
                links=Links()
                links.feed(page.decode())
                counts.append(len(urls.intersection(links.hrefs)))
            rows=[r for r in self.csv("news")[1:]if r[1].startswith("뉴스 송출")]
            spoken=self.csv("spoken")[1:]
            count=sum(1 for q in rows if any(z[0]==q[0] and q[2]in z for z in spoken))
            linked=sum(1 for q in rows if q[-1]in urls)
            row=dict(event=name,spoken=len(spoken),rows=len(rows),paired=count,references=linked,
                     local=counts[0],offline=counts[1],changed=sum("변경 감지"in q[1]for q in rows))
            print("Observed",version,row,flush=True);records.append(row)
            if name in ("all","after"):
                Path(folder,version+"-"+name+".html").write_bytes(document)
            self.assertEqual(len(spoken),n)
            expected=n if version=="change" else 0
            self.assertEqual([len(rows),count,linked,*counts],[expected]*5)
            self.assertEqual(row["changed"],corrected if version=="change" else 0)
        for i,seconds in enumerate(times):
            item=self.store.get_newsroom_item(self.add_lead(i+2))
            items.append(item)
            draft=await self.air.air_newsroom_item(item=item,verified_source=True,actor="host-a",consent=True,
                      spoken_text=f"오늘 연습실에서는 제 {i+1}회 시험 방송을 준비합니다.",delivery=Delivery.SCRIPTED)
            desk=self.air.scripts
            grant=desk._get(draft["script_id"])["review_event_id"]
            await desk.review("news-ed",draft["script_id"],1,Verdict.APPROVE,"시험용 시각을 대조했습니다.",None,
                              grant,lambda:None,verified_source=True)
            await self.air.tick()
            active=self.store.current_segment()
            self.assertAlmostEqual(active["duration"],seconds,places=5)
            self.assertEqual(self.air.public_on_air("main")["playing"]["source"]["url"],item["source"]["url"])
            if i==0:await mark("playing",0)
            self.clock.advance(seconds)
            await self.air.tick()
            self.assertEqual(self.store.get_segment(active["id"])["status"],"finished")
        await mark("all",5)
        self.clock.advance(end-self.clock())
        await mark("closed",5)
        self.clock.advance(86400-10)
        self.assertTrue(all(x["source"]["expires_at"]<self.clock() for x in items))
        self.store.accept_lead("main",{**items[0]["source"],"title":"Revised headline"},self.clock())
        await mark("after",5,1)
        self.clock.advance(1)
        self.store.accept_lead("main",{**items[0]["source"],"title":"Revised headline"},self.clock())
        await mark("repeated",5,1)
        self.assertFalse(self.store.unreported_leads("main",self.clock()))
        if version=="change":
            db=self.store.db
            def work():
                callbacks=[]
                db.set_progress_handler(lambda: callbacks.append(1) or 0,10)
                try:
                    data=daily_studio._aired_wires(db,end-86400,end,self.clock())
                    self.assertEqual(len(data),5)
                finally:db.set_progress_handler(None,0)
                return len(callbacks)*10
            work()
            cold=work()
            db.executemany("INSERT INTO newsroom_items(id,channel,kind,author,title,body,created_at,updated_at) VALUES(?,'main','bulletin','station-wire','new','unverified',?,?)",[(str(i),end,end)for i in range(30000)])
            work()
            more=work()
            print("Observed database steps",cold,more)
            records.append(dict(without=cold,pending=30000,with_pending=more))
            self.assertLess(more,2*cold)
result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Run("runTest")]))
Path(folder,version+"-published.json").write_text(json.dumps(records,indent=1))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
