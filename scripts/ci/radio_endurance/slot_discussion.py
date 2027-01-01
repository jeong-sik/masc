"""Replay status timing around a shift cut with synthetic copies."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_programme_briefs import PreparationTests
from models import SegmentStatus,PlaybackMode

version,folder=sys.argv[1:]
rows=[]
class Change(PreparationTests):
    async def runTest(self):
        kind=self.kind
        actor="host-a" if kind=="staying" else "host-b"
        busy=kind=="other_channel"
        self.schedule=self.schedule.replace('default_host = "host-b"', "")
        self.station.write_text(self.schedule.replace('[[channels]]\nid = "lounge"', f'''[[channels.shows]]
index = 1
start_hour = 20
end_hour = 22
title = "Next"
host = "{actor}"

[[channels]]
id = "lounge"
enabled = {str(busy).lower()}'''))
        self.cfg.reload_strict()
        cut=self.slot["slot_start"]+7200
        self.slot["slot_start"]=cut
        self.clock.advance(cut-self.clock()-self.cfg.station.handover_seconds-1)
        await self.air.tick()
        if kind!="no_copy":
            saved=await self.write((await self.read())["brief_revision"])
        self.assertNotIn("next_show",await self.status(actor,discussion=True))
        words="A fully synthetic presenter line before a change."
        result=await self.call("host-a","radio_speak",{"channel":"main","text":words,"consent":True})
        self.assertFalse(result["isError"],result)
        await self.air.tick()
        if kind=="cut_off":
            self.clock.advance(3)
            now=self.store.current_segment("main")
            self.store.finish_segment(now["id"],SegmentStatus.SKIPPED,now=self.clock())
        else:self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(cut-self.clock()-44)
        await self.air.tick()
        before=await self.status(actor,discussion=True)
        pointer=before.get("next_show")
        should=(kind not in ("no_copy","other_channel") and (version=="change" or kind=="staying"))
        self.assertEqual(bool(pointer),should)
        if pointer:
            self.assertNotIn("preparation",pointer)
            call=dict(pointer["suggested_call"])
            data=await self.call(actor,call.pop("tool"),call)
            self.assertEqual(data["structuredContent"]["preparation"],saved["preparation"])
        self.assertEqual(before["active_host"],"host-a")
        if actor!="host-a":
            early=await self.call(actor,"radio_speak",{"channel":"main","text":"early","consent":True})
            self.assertTrue(early["isError"])
        self.assertIsNone(self.store.next_queued("main"))
        self.clock.advance(44)
        await self.air.tick()
        matched=0
        for offset in (9,25,28):
            self.clock.advance(cut+offset-self.clock())
            status=await self.status(actor,discussion=True)
            self.assertEqual(status["active_host"],actor)
            h=(status.get("active_shift")or{}).get("previous_show_handover")
            if version=="change":
                self.assertTrue(h["untrusted_content"])
                self.assertNotIn("panel_recap",h)
                self.assertEqual(h["previous_host"],"host-a")
                self.assertEqual(h["closing_words"],None if kind=="cut_off" else words)
            else:self.assertIsNone(h)
            if h and h.get("closing_words")==words:matched+=1
            self.assertNotIn("active_shift",await self.status("guest-c",discussion=True))
        reply=await self.call(actor,"radio_speak",{"channel":"main","text":"first new line","consent":True})
        self.assertFalse(reply["isError"],reply)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["speaker"],actor)
        self.assertNotIn("active_shift",await self.status(actor,discussion=True))
        observation=dict(scenario=kind,pointer=bool(pointer),opening=matched,total=3,first_started=True,guest_copy=False)
        print("MEASURE",json.dumps(observation),flush=True)
        rows.append(observation)

suite=unittest.TestSuite()
for scenario in ["incoming","staying","other_channel","cut_off","no_copy"]:
    item=Change("runTest")
    item.kind=scenario
    suite.addTest(item)
res=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-changes.json").write_text(json.dumps(rows))
if not res.wasSuccessful()or res.skipped: raise SystemExit(1)
