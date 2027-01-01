"""Read the incoming shift's actual message and an authenticated status reply."""
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path("addons/tests").resolve()))
from radio_broadcast_case import BroadcastCase
from models import SegmentKind, SignalKind
from radio_fixture import _kst_ts

version, folder = sys.argv[1:]


class Transition(BroadcastCase):
    async def runTest(self):
        self.now = _kst_ts(23, 59) + 60
        spoken, room = {"clipped": (59.42, 8.346), "full": (46.02, 181.397),
                        "equal": (59.42, 59.42), "short": (4.0, 5.0)}[self.scenario]
        phrase = "안녕." if self.scenario == "short" else "아침이에요. " * 40 + "마무리 인사입니다. 🌇"
        for host, start, duration, line in [
                ("host-b", self.now - 600, 4, "Earlier"),
                ("host-a", self.now - room, spoken, phrase)]:
            obj = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker=host,
                                             duration=duration, text=line, audio_file=host + ".mp3", now=start)
            self.store.start_segment(obj["id"], start, until=self.now)
            self.store.finish_segment(obj["id"], now=min(self.now, start + duration))
        await self.air.tick()
        opening, = (s for s in self.store.due_signals(self.now)
                    if s["kind"] == SignalKind.SHIFT_START and s["binding"] == "mic-host-a")
        cue = json.loads(opening["payload_json"])["previous_show_handover"]
        reply = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        history = reply["structuredContent"]["channel"]["active_shift"]["previous_show_handover"]
        value = cue["closing_words"]
        data = dict(version=version, case=self.scenario, recorded=spoken, available=room,
                    host=cue["previous_host"], original=len(phrase), quote=len(value) if value is not None else None,
                    ending=phrase[-240:] == value, beginning=phrase[:240] == value,
                    agrees=history["closing_words"] == value)
        print("Observed " + json.dumps(data), flush=True)
        Path(folder, version + "-" + self.scenario + ".json").write_text(json.dumps(data))
        self.assertEqual(data["host"], "host-a")
        self.assertTrue(data["agrees"])
        if version == "parent":
            self.assertTrue(data["beginning"])
        elif self.scenario == "clipped":
            self.assertIsNone(value)
        else:
            self.assertTrue(data["ending"])


suite = unittest.TestSuite()
for scenario in ("short", "equal", "full", "clipped"):
    test = Transition("runTest")
    test.scenario = scenario
    suite.addTest(test)
run = unittest.TextTestRunner(verbosity=2).run(suite)
if not run.wasSuccessful() or run.skipped:
    raise SystemExit(1)
