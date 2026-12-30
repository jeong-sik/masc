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
        segments = []
        for sentence in ("축구는 일단 여기까지만 들을게요.", "다음은 잠시 지역 소식입니다.",
                         "오늘 동화에선 단추라는 강아지가 집배원을 구했어요.",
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
            segments.append(v["id"])
        # Simulate an interruption retained in the playout ledger after
        # ordinary per-host metadata has been restored from an older copy.
        db=self.store.db
        db.execute("UPDATE segments SET programme_key='district' WHERE id=?", (segments[1],))
        db.execute("UPDATE segments SET started_at=started_at-95,ends_at=ends_at-95 WHERE id=?", (segments[-1],))
        wrong = "집배원이 단추를 구해 준 날, 잃어버린 장갑 한 짝."
        corrected = "단추가 집배원을 구한 날, 장갑 한 짝은 누구 손에 돌아갔을까요."
        ref = await self.draft(track_id=None, text=wrong)
        event = self.event(ref)
        self.assertTrue(event)
        reviewer = await self.call(EDITOR, "radio_scripts", grant=event)
        state = reviewer["recent_host_lines"]
        host = await self.host_lines()
        for view in (host, state):
            self.assertEqual([v["aired_text"] for v in view["lines"]], heard[-1:-4:-1])
            self.assertTrue(view["untrusted_content"])
            self.assertEqual(view.get("first_line", {}).get("aired_text"), heard[2] if tag == "candidate" else None)
            self.assertNotIn(heard[0], str(view))
        self.assertIsNone(await self.host_lines("guest-c"))
        self.assertNotIn("first_line", str(reviewer["history"]))
        self.assertNotIn("first_line", str(self.air.public_on_air("main")))
        await self.review(EDITOR, **ref, decision="revise", feedback="원문을 다시 봤습니다. 집배원을 구한 쪽이 단추예요.")
        self.assertEqual(len(self.voice.calls), 6)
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
        slot_counts=[]
        for additional in (0,4000):
            if additional:
                # Earlier on the same channel, with unambiguous sequence data.
                # Do not alter more recent starts.
                t0=int(self.now)-3*86400
                db.execute("UPDATE segments SET start_seq=start_seq+10000 WHERE start_seq>0")
                db.executemany("""INSERT INTO segments(id,channel,kind,status,speaker,duration,created_at,
                             started_at,ends_at,programme_key,text,audio_file,start_seq) VALUES(?, 'main',
                             'voice','finished','host-a',1,?,?,?+1,'old','오래된 문장','old.mp3',?)""",
                               [(f"earlier-{k}",t0+k,t0+k,t0+k,k) for k in range(1,additional+1)])
            import shift_log
            ch=self.cfg_live.station.channel("main")
            _,start,end=ch.current_show(self.now,self.cfg_live.station.tz())
            key=self.air._programme_key(ch,self.now)
            count=0
            def tick():
                nonlocal count
                count+=1
                return 0
            db.set_progress_handler(tick,100)
            try:
                view=shift_log.recent_host_lines(self.store,"main",start,end,key,"host-a",self.now,with_first=True)
            finally:
                db.set_progress_handler(None,0)
            self.assertEqual(view.get("first_line",{}).get("aired_text"), heard[2] if tag=="candidate" else None)
            slot_counts.append({"older":additional,"instructions_per_tick":100,"ticks":count})
        self.assertLess(slot_counts[1]["ticks"],slot_counts[0]["ticks"]+40)
        receipt = {"version": tag, "window":slot_counts, "method": "explicit revise and approve on both, synthetic station clock and fake voice",
                   "prior": heard, "draft": wrong, "reviewer": state, "presenter": host, "synthesis": self.voice.calls,
                   "revisions": [ref["revision"], second["revision"]], "aired": on_air["text"]}
        print(json.dumps(receipt, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(receipt, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    raise SystemExit(1)
