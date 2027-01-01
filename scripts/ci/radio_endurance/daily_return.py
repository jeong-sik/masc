"""Observe station rendering with a presenter opening, a guest and a separate return."""
import json
import sys
import unittest
from pathlib import Path

version, folder = sys.argv[1:]
out = Path(folder)
sys.path.insert(0, str(Path("addons/tests").resolve()))
import test_radio_daily_studio as desk


class Guest(desk.DailyTests):
    async def runTest(self):
        self.enable()
        air = self.air
        first = await air.speak(actor="host-a", channel="main", consent=True, delivery=desk.Delivery.AD_LIB,
            text="저는 첫차 타는 사람이 제일 부지런한 줄 알았어요.", ask_guest="guest-c")
        invite = first["panel_ask"]
        thread = invite["thread_id"]
        reply = await air.panel_reply(actor="guest-c", ask_id=invite["ask_id"], decision="accept",
            text="첫차가 출발할 때 차고지에서 퇴근하는 사람도 있어요.", consent=True)
        self.clock.advance(8)
        await air.tick()
        guest = reply["segment"]["id"]
        self.assertEqual(self.store.current_segment()["id"],guest)
        words = "그럼 저는 반대편을 보고 있었네요. 오늘 첫 인사는 막 일을 마친 분들께 드릴게요."
        draft = await air.speak(actor="host-a",channel="main",thread_id=thread,no_reply=True,
                                delivery=desk.Delivery.SCRIPTED,consent=True,text=words)
        script = draft["script_id"]
        event = air.scripts._get(script)["review_event_id"]
        self.store.mark_signal_delivered(draft["delivery"]["delivery_id"], event, self.clock())
        self.clock.advance(8)
        await air.tick()
        self.assertEqual(self.store.get_segment(guest)['status'],'finished')
        self.clock.advance(7.404)
        await air.scripts.review("news-ed", script, 1, desk.Verdict.APPROVE, None, None, event, lambda: None)
        self.clock.advance(.031)
        await air.tick()
        current = self.store.current_segment()
        self.assertEqual(current["text"],words)
        captures = []
        for phase in ("playing","finished"):
            if phase=="finished":
                self.clock.advance(8)
                await air.tick()
            await self.refresh()
            html = (self.output/"index.html").read_bytes()
            (out/(version+"-"+phase+".html")).write_bytes(html)
            rows = self.csv("dialogue")
            self.assertEqual(len(rows),2)
            self.assertNotIn(event,str(rows))
            self.assertNotIn(thread,str(rows))
            self.assertEqual(words in rows[1],version=="change" and phase=="finished")
            if version=="change":
                self.assertEqual(rows[1][-2:],["7.404","7.404"] if phase=="finished" else ["",""])
            captures.append(dict(phase=phase,dialogue=rows,spoken_count=len(self.csv("spoken"))-1))
        (out/(version+".json")).write_text(json.dumps(captures,indent=2,ensure_ascii=False))
        (out/(version+"-desk.zip")).write_bytes((self.output/(self.day+".zip")).read_bytes())
        print(version,"rows",[(v["phase"],len(v["dialogue"][1]),v["spoken_count"])for v in captures],flush=True)


result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Guest("runTest")]))
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
