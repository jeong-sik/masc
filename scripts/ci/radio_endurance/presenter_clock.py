"""Measure an identical presenter policy on isolated, deterministic station fixtures."""
import json
import sys
import unittest
from pathlib import Path

build, output = sys.argv[1:]
sys.path.insert(0, str(Path("addons/tests").resolve()))
import test_radio_show_songs as songs


class Planning(songs.ShowSongTests):
    async def runTest(self):
        booked, shorter = await self.before_campaign(self.room)
        current = self.store.current_segment()
        first = current["id"]
        advice = []
        for mode in ({}, {"discussion": True}, {"music_reserve_only": True}):
            status = await self.call("host-a", "radio_status", channel="main", **mode)
            advice.append(status["channel"]["next_break"].get("timed_notice"))
        wanted = None if build == "parent" else {
            "opens_at": booked, "seconds_after_track": max(0, int(booked - current["ends_at"]))}
        self.assertEqual(advice, [wanted] * 3)
        self.assertFalse(self.store.next_queued("main"))
        self.assertEqual(self.store.current_segment()["id"], first)

        # Same two choices in both arms. No independent access to the wall clock or playlist.
        # In either arm, budget the known six-second introduction in this fixture.
        hint = advice[1]
        target = next((t for t in (self.sea, shorter)
                       if hint is None or t["seconds"] + 6 <= hint["seconds_after_track"]), None)
        if target:
            response = await self.air.speak(actor="host-a", channel="main", text="이어서 듣습니다. {song}.",
                                            consent=True, delivery="scripted", track_id=target["id"])
            script = response["script_id"]
            event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                           (script,)).fetchone()
            await self.air.scripts.review("editor", script, 1, songs.Verdict.APPROVE, None, None, event, None)
            await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], first)
        self.now = current["ends_at"]
        history = []
        missing = 0.0
        spot = None
        for _ in range(600):
            await self.air.tick()
            row = self.store.current_segment()
            if not row:
                step = min(1, booked - self.now) if self.now < booked else 1
                self.now += step
                missing += step
                if self.now > booked + 62:
                    break
                continue
            history.append([row["kind"], row["speaker"], round(row["started_at"]-booked, 3),
                            round(row["ends_at"]-row["started_at"], 3)])
            if row["audio_file"] == "spot-1630.mp3":
                spot = round(row["started_at"]-booked, 3)
                break
            self.assertGreater(row["ends_at"], self.now)
            self.now = row["ends_at"]
            if self.now > booked + 62:
                break
        fact = dict(version=build, room=self.room, seconds=hint and hint["seconds_after_track"],
                    requested=target and target["seconds"], events=history, delay=spot,
                    empty_steps_s=round(missing,3))
        print(json.dumps(fact), flush=True)
        Path(output, f"{build}-{self.room}.json").write_text(json.dumps(fact, indent=2))
        if target and self.room>0:
            self.assertIn(["voice","host-a",-self.room,6], history)
            self.assertIn(["track","host-a",round(6-self.room,3),target["seconds"]], history)


cases = unittest.TestSuite()
for seconds in [230, 224, 200, 190, 189.3, -10]:
    case = Planning("runTest")
    case.room = seconds
    cases.addTest(case)
result = unittest.TextTestRunner(verbosity=1).run(cases)
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
