"""Drive the daily desk with elapsed times only. No live words or guest IDs."""
import sys, unittest, json
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests
from models import SegmentKind, SegmentStatus
version,folder=sys.argv[1:]
rows=[]
samples=[[51.974704,180.006494,19.293071],[171.120103,180.077925,4.327037],[116.329637,180.023993,5.843924]]
class Clock(DailyTests):
    async def runTest(self):
        lead,close,tail=self.durations
        self.enable()
        t=self.clock()
        prev=self.start(kind=SegmentKind.SPOT,speaker="station",seconds=lead)
        line=self.store.enqueue_segment(kind=SegmentKind.VOICE,duration=12,speaker="host-a",
                                        thread_id="c"*64,text="private copy",now=t)
        ask=self.store.create_panel_ask(ask_segment_id=line["id"],guest="guest-c",prompt="private question",
                                         review_before_air=True,now=t)
        self.finish(prev,lead)
        self.clock.advance(close-lead)
        self.store.finish_segment(line["id"],SegmentStatus.CANCELLED,self.clock())
        self.clock.advance(tail)
        self.finish(self.start(text="a new line"))
        await self.refresh()
        intervals=[r for r in self.csv("unlogged")[1:] if r[0]=="main"]
        opening,gap=sorted(intervals,key=lambda z:z[2])
        measured=float(gap[4])
        self.assertAlmostEqual(measured,close-lead+tail,places=5)
        wait=first=None
        if version=="change":
            wait,first=map(float,gap[7:9])
            self.assertAlmostEqual(first,close-lead,places=5)
            self.assertEqual(wait,first)
            self.assertTrue(all(float(x)==0 for x in opening[7:9]))
        else:
            self.assertEqual(len(gap),7)
        html=(self.output/"index.html").read_text()
        for secret in (ask["id"],"private question","private copy"):
            self.assertNotIn(secret,html)
        row=dict(lead=lead,elapsed=close,after=tail,gap=measured,pending=wait,first=first)
        print("Observed "+json.dumps(row),flush=True)
        rows.append(row)
suite=unittest.TestSuite()
for sample in samples:
    item=Clock("runTest")
    item.durations=sample
    suite.addTest(item)
r=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-waits.json").write_text(json.dumps(rows))
if not r.wasSuccessful() or r.skipped:raise SystemExit(1)
