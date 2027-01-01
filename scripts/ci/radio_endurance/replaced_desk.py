"""Three late changes at 06, 10 and 12. The withdrawn 18:00 show stays out."""
from pathlib import Path
import json,sys,unittest
from html.parser import HTMLParser
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests
version,output=sys.argv[1:]
seen=[]
class Cards(HTMLParser):
    def __init__(self):
        super().__init__()
        self.groups={}
        self.active=None
        self.heading=False
    def handle_starttag(self,t,a):
        attrs=dict(a)
        if t=="details" and "data-card" in attrs:
            self.active=attrs["data-card"] if attrs.get("data-ch")=="main" else None
        if t=="b":
            self.heading=True
    def handle_data(self,d):
        if self.active and self.heading:
            self.groups.setdefault(self.active,[]).append(d)
            self.heading=False
            self.active=None
    def handle_endtag(self,t):
        if t=="b":
            self.heading=False
class Compare(DailyTests):
    async def runTest(self):
        self.enable()
        self.air.wired_outputs={"desk-news-cal","desk-news-ed"}
        midnight=self.cfg.station.broadcast_day(self.clock())[1]
        def slot(h):
            return {"channel":"main","slot_start":midnight+h*3600}
        def line(change):
            extra=""
            for n,h in enumerate([6,10,12],1):
                extra+='\n[[channels.shows]]\nindex = %s\nstart_hour = %s\nend_hour = %s\ntitle = "%s %s"\nhost = "host-a"\n'%(n,h,h+2,"교체"if change else "이전",h)
            self.station.write_text(self.schedule.replace('id = "main"','id = "main"\nbrief_editor = "news-cal"').replace('[[channels]]\nid = "lounge"',extra+'\n[[channels]]\nid = "lounge"'))
            self.cfg.reload_strict()
        line(False)
        for h in (6,10,12,18):
            ready=await self.prepare("숨김 원고 "+str(h),slot=slot(h))
        reply=await self.call(args={"action":"withdraw_brief",**slot(18),"brief_revision":ready["brief_revision"]})
        self.assertFalse(reply["isError"],reply)
        line(True)
        async def inspect(label):
            before=self.store.db.total_changes
            response=await self.call("news-cal",args={"action":"day_plan",**slot(0)})
            self.assertFalse(response["isError"],response)
            plan=response["structuredContent"]["shows"]
            await self.refresh()
            self.assertEqual(before,self.store.db.total_changes)
            html=(self.output/"tomorrow.html").read_text()
            self.assertNotIn("숨김 원고",html)
            cards=Cards()
            cards.feed(html)
            view=cards.groups
            report={"pass":label,"groups":view,"missing":[r["programme"]for r in plan if r["status"]=="missing"],"changed":[r["programme"]for r in plan if r.get("reason")=="programme_changed"],"withdrawn":[r["programme"]for r in plan if r["status"]=="withdrawn"],"preview_writes":self.store.db.total_changes-before}
            seen.append(report)
            Path(output,version+"-"+label+".html").write_text(html)
            self.assertEqual(report["withdrawn"],["Evening Talk"])
            self.assertEqual(report["missing"],["교체 6","교체 10","교체 12"] if label=="reopen" else [])
            if version=="change":
                self.assertEqual(view.get("missing",[]),report["missing"])
                self.assertEqual(view.get("withdrawn",[]),report["withdrawn"])
                self.assertEqual(report["missing"],report["changed"])
            else:
                self.assertIn("Evening Talk",view.get("missing",[]))
            print(report,flush=True)
        await inspect("reopen")
        for h in (6,10,12):
            await self.prepare("새 회차 준비 "+str(h),slot=slot(h))
        await inspect("after")
        self.assertFalse(self.voice.calls)
res=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Compare("runTest")]))
Path(output,version+"-overview.json").write_text(json.dumps(seen,ensure_ascii=False))
if not res.wasSuccessful() or res.skipped:raise SystemExit(1)
