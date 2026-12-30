"""Observe the same fictional role reversal with two script desks. All verdicts are explicit."""
import json
from pathlib import Path
import sys
import unittest

out, tag = Path(sys.argv[1]), sys.argv[2]
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_desk_host_notes import HostNotes, EDITOR, STATION


class Demonstration(HostNotes):
    async def runTest(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        heard = []
        for sentence in ("오늘 동화에선 단추라는 강아지가 집배원을 구했어요.",
                         "눈 덮인 길에 장갑 한 짝만 덩그러니 남았습니다.",
                         "귀를 대면 장갑 안에서 작은 방울 소리가 났대요.",
                         "이 동화요, 집에 와서는 그 장갑 생각만 났어요."):
            ref = await self.draft(track_id=None, text=sentence)
            await self.review(EDITOR, **ref, decision="approve")
            await self.air.tick()
            v = self.store.current_segment()
            self.assertEqual(v["text"], sentence)
            self.now = v["ends_at"]
            await self.air.tick()
            self.assertEqual(self.store.get_segment(v["id"])["status"], "finished")
            heard.append(sentence)
        wrong = "집배원이 단추를 구해 준 날, 잃어버린 장갑 한 짝."
        corrected = "단추가 집배원을 구한 날, 장갑 한 짝은 누구 손에 돌아갔을까요."
        ref = await self.draft(track_id=None, text=wrong)
        event = self.event(ref)
        self.assertTrue(event)
        reviewer = await self.call(EDITOR, "radio_scripts", grant=event)
        state = reviewer["recent_host_lines"]
        host = await self.host_lines()
        for view in (host, state):
            self.assertEqual([v["aired_text"] for v in view["lines"]], heard[:0:-1])
            self.assertTrue(view["untrusted_content"])
            self.assertEqual(view.get("first_line", {}).get("aired_text"), heard[0] if tag == "candidate" else None)
        self.assertIsNone(await self.host_lines("guest-c"))
        self.assertNotIn("first_line", str(reviewer["history"]))
        self.assertNotIn("first_line", str(self.air.public_on_air("main")))
        await self.review(EDITOR, **ref, decision="revise", feedback="원문을 다시 봤습니다. 집배원을 구한 쪽이 단추예요.")
        self.assertEqual(len(self.voice.calls), 4)
        updated = await self.call("host-a", "radio_script_revise", **ref, text=corrected, consent=True)
        second = dict(ref, revision=updated["revision"])
        self.assertEqual(second["revision"], ref["revision"] + 1)
        await self.review(EDITOR, **second, decision="approve")
        await self.air.tick()
        on_air = self.store.current_segment()
        self.assertEqual(on_air["text"], corrected)
        self.now = on_air["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(on_air["id"])["status"], "finished")
        self.assertEqual([phrase for _, phrase in self.voice.calls], [*heard, corrected])
        receipt = {"version": tag, "method": "explicit revise and approve on both, synthetic station clock and fake voice",
                   "prior": heard, "draft": wrong, "reviewer": state, "presenter": host, "synthesis": self.voice.calls,
                   "revisions": [ref["revision"], second["revision"]], "aired": on_air["text"]}
        print(json.dumps(receipt, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(receipt, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    raise SystemExit(1)
