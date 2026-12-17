"""Stage 1 of RFC #60381: the clock records the model's choice beside its own and airs as before."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from clock_decider import Decider
from clock_model import Action, names_line
from clock_shadow import LOG_NAME, ClockShadow
from clock_state import taken
from models import ControlCommand, LiveConfig, SegmentKind
from store import RadioStore


class ClockShadowTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        config = self.home / "station.toml"
        config.write_text(MULTI_CHANNEL_TOML)
        config.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, LiveConfig(self.home), FakeVoice(self.store.audio_dir),
                             clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.asked = self.home / "asked.jsonl"
        program = self.home / "decide"
        # Answers `queue` to every state and keeps each request line.
        program.write_text(f"#!{sys.executable}\nimport sys\nprint({names_line()!r}, flush=True)\n"
                           f"with open({str(self.asked)!r}, 'a') as out:\n"
                           "    for line in sys.stdin:\n"
                           "        out.write(line); out.flush()\n"
                           "        print('{\"action\":\"queue\"}', flush=True)\n")
        program.chmod(0o700)
        self.air.shadow = ClockShadow(Decider(str(program)), self.home / "state")
        await self.air.shadow.decider.start()

    def lines(self, channel="main"):
        path = self.home / "state" / LOG_NAME
        rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [row for row in rows if row["channel"] == channel]

    async def test_a_presenter_line_is_recorded_with_the_model_choice_and_the_state(self):
        await self.air.speak(actor="host-a", channel="main", text="오늘 첫 곡 전에 한마디 할게요.", consent=True)
        await self.air.tick()
        started = self.store.current_segment("main")
        self.assertEqual(started["kind"], SegmentKind.VOICE)
        first = self.lines()[0]
        self.assertEqual((first["python"], first["model"]), ("queue", "queue"))
        self.assertEqual(first["started"]["id"], started["id"])
        state = first["world"]
        self.assertEqual((state["regime"], state["slot"], state["head"], state["air"], state["panel"]),
                         ("live", "hosted", "ready", "nothing", "none"))
        self.assertIn('"head":"ready"', self.asked.read_text().splitlines()[0])

    async def test_a_pair_is_recorded_once_until_it_changes(self):
        await self.air.speak(actor="host-a", channel="main", text="잠깐 이야기하고 갈게요.", consent=True)
        await self.air.tick()
        for _ in range(3):
            self.now += 1
            await self.air.tick()
        self.assertEqual([(row["python"], row["model"]) for row in self.lines()],
                         [("queue", "queue"), ("continue", "queue")])

    async def test_a_tool_cut_between_ticks_is_recorded_and_the_stop_holds_the_channel(self):
        await self.air.speak(actor="host-a", channel="main", text="이 말은 끝까지 못 갑니다.", consent=True)
        await self.air.tick()
        cut = self.store.current_segment("main")["id"]
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        self.now += 1
        await self.air.tick()
        between = [row["between_ticks"] for row in self.lines() if "between_ticks" in row]
        self.assertEqual(between[0]["was"], cut)
        self.assertEqual(self.lines()[-1]["world"]["regime"], "held")

    async def test_a_fault_in_the_shadow_is_recorded_and_the_clock_still_airs(self):
        await self.air.speak(actor="host-a", channel="main", text="그림자가 넘어져도 방송은 나갑니다.", consent=True)
        with patch("clock_shadow.world", side_effect=KeyError("state")):
            await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.VOICE)
        self.assertIn("KeyError", [row.get("state_error") for row in self.lines()])

    def test_the_clock_choice_is_read_from_the_segment_before_and_after(self):
        playing = {"id": "a", "ends_at": self.now + 30}
        ended = {"id": "a", "ends_at": self.now - 1}
        self.assertIs(taken(self.air, playing, playing, self.now), Action.CONTINUE)
        self.assertIs(taken(self.air, playing, None, self.now), Action.STOP)
        self.assertIs(taken(self.air, ended, None, self.now), Action.SILENCE)
        self.assertIs(taken(self.air, None, None, self.now), Action.SILENCE)


if __name__ == "__main__":
    unittest.main()
