"""Reproduce the elapsed lookups on a local test catalogue, with no broadcast content."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_desk_guest_answers import GuestAnswers
version,folder=sys.argv[1:]
offsets=[17.626,46.0,46.812,48.767,49.571,55.253,60.213,68.517,69.354,70.19,71.065,73.949,
         74.758,80.836,81.902,82.793,84.137,85.326,86.139,90.207,91.449,92.242,97.378,98.75]
results=[]
class Schedule(GuestAnswers):
    async def runTest(self):
        ask=await self.review_invitation()
        self.review_window(opening=180,review=900,idle=360)
        signal,grant=self.reserve_invitation(ask)
        self.store.mark_signal_delivered(signal,grant,self.now)
        start=self.now
        async def find(actor="guest-c",channel="main"):
            return await self.call(actor,"radio_search",channel=channel,source="catalog",query=self.track["title"])
        clocks=[]
        for elapsed in offsets:
            self.now=start+elapsed
            result=await find()
            for private in ("question","host_text","ask_id","thread_id"):
                self.assertNotIn(ask[private],str(result))
            window=result.get("first_reply_window")
            if window is not None:
                self.assertEqual(window["hold_limit_at"],start+180)
                self.assertEqual(window["remaining_seconds"],int(180-elapsed))
                clocks.append([elapsed,window["remaining_seconds"]])
        self.assertEqual(len(clocks),len(offsets)if version=="change"else 0)
        self.assertNotIn("first_reply_window",await find(actor="host-b"))
        self.assertNotIn("first_reply_window",await find(channel="cinema"))
        self.now=start+144.765
        q,=(await self.call("guest-c","radio_inbox"))["questions"]
        at_inbox=q.get("first_reply_window",{}).get("remaining_seconds")
        self.assertEqual(at_inbox,35 if version=="change"else None)
        if self.submit:
            await self.answer_draft(q)
            self.assertNotIn("first_reply_window",await find())
        at_cut=await self.next_daily_item()
        state=self.store.get_panel_ask(ask["ask_id"])["state"]
        self.assertEqual(state,"open"if self.submit else "withdrawn")
        result=dict(submitted=self.submit,searches=len(offsets),clocks=clocks,
                    first_inbox=at_inbox,cut_s=round(self.now-start,3),state=state,kind=at_cut["kind"])
        results.append(result)
        print("Observed "+json.dumps(result),flush=True)
suite=unittest.TestSuite()
for submitted in [False,True]:
    station=Schedule("runTest")
    station.submit=submitted
    suite.addTest(station)
out=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-guest.json").write_text(json.dumps(results))
if not out.wasSuccessful()or out.skipped:raise SystemExit(1)
