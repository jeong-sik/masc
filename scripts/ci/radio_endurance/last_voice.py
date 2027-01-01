"""Exercise the actual script desk and programme clock on both sides of the change."""
from pathlib import Path
import json
import sys
import unittest

sys.path.insert(0, str(Path("addons/tests").resolve()))
import radio_script_desk_case as desk
from radio_fixture import _kst_ts
from models import TrackSource

version, folder = sys.argv[1:]


class Midnight(desk.ScriptDeskCase):
    async def runTest(self):
        end = _kst_ts(23, 59) + 60
        take = 59.42
        left = {"short": 8.346, "comment": 8.346, "exact": take, "late": take}[self.scenario]
        self.now = end - 393 - left
        track = self.store.upsert_track(track_id="TUVWXYZabcd", source=TrackSource.YOUTUBE,
                                        artist="Test", title="Clock", seconds=393)
        await self.call("host-a", "radio_play", track_id=track["id"])
        song = self.store.current_segment()
        synth = self.voice.synthesize

        async def recorded(*args, **kwargs):
            name, length = await synth(*args, **kwargs)
            return name, take if name else length

        self.voice.synthesize = recorded
        message = self.scenario == "comment"
        extra = {}
        if message:
            extra["request_id"] = self.store.add_listener_request(
                listener_name="L", query_text="Long day", now=self.now)["id"]
        ref = await self.draft(track_id=None, text="다음 시간까지 이 창에 불을 켜 둘게요.", **extra)
        self.now = end - 212.563
        approved = await self.review(desk.EDITOR, **ref, decision="approve")
        vid = approved["voice_segment_id"]
        await self.air.tick()
        before = self.store.get_segment(vid)["status"]
        self.now = song["ends_at"] + (0.125 if self.scenario == "late" else 0)
        await self.air.tick()
        state = self.store.get_segment(vid)["status"]
        self.now = end
        await self.air.tick()
        item = self.store.get_segment(vid)
        self.assertEqual(self.store.get_segment(song["id"])["status"], "finished")
        recorded_seconds = round(item["ends_at"] - item["started_at"], 4) if item["started_at"] else 0
        receipt = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        data = dict(version=version, case=self.scenario, voice_s=take, room_s=round(end - song["ends_at"], 4),
                    earlier=before, at_cut=state, last=item["status"], recorded_s=recorded_seconds,
                    reason=receipt.get("cancellation_reason"), pending=self.store.count_pending_requests("main"))
        Path(folder, version + "-" + self.scenario + ".json").write_text(json.dumps(data))
        print("Observed " + json.dumps(data), flush=True)
        if self.scenario == "exact":
            self.assertEqual(recorded_seconds, take)
            self.assertEqual(item["status"], "finished")
        elif version == "change":
            self.assertIsNone(item["started_at"])
            self.assertEqual(data["reason"], "no_airtime")
            self.assertEqual(data["pending"], int(message))
        else:
            self.assertGreater(recorded_seconds, 0)
            self.assertLess(recorded_seconds, take)
            self.assertEqual(data["pending"], 0)


cases = unittest.TestSuite()
for name in ("short", "comment", "exact", "late"):
    case = Midnight("runTest")
    case.scenario = name
    cases.addTest(case)
result = unittest.TextTestRunner(verbosity=2).run(cases)
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
