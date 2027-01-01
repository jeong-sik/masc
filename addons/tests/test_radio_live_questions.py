"""The playout clock and both status views see the same eligible questions."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

from radio_broadcast_case import BroadcastCase  # noqa: E402
from clock_model import Panel  # noqa: E402
from clock_state import world  # noqa: E402
from models import AskState, SegmentKind  # noqa: E402


class LiveQuestions(BroadcastCase):
    def ask(self, guest, when):
        channel = self.config.station.channel("main")
        segment = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, speaker="host-a", thread_id=f"conversation-{when}",
            text="Your turn?", duration=1, programme_key=self.air._programme_key(channel, when), now=when,
        )
        ask = self.store.create_panel_ask(
            ask_segment_id=segment["id"], guest=guest, prompt="For the invited guest", now=when,
        )
        self.assertIsNotNone(self.store.start_segment(segment["id"], when))
        self.store.finish_segment(segment["id"], now=when + 1)
        return ask["id"]

    async def status(self, actor, discussion):
        result = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": discussion})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["channel"]

    async def test_live_question_survives_more_than_one_page_of_ineligible_guests(self):
        # host-b is on duty on another channel. Their earlier invitations
        # still exist until the next clock tick withdraws them.
        older = [self.ask("host-b", self.now - seconds) for seconds in range(102, 1, -1)]
        latest = self.ask("guest-c", self.now - 1)
        station = self.config.station
        channel = station.channel("main")
        self.assertEqual(self.store.count_open_panel_asks("main"), len(older) + 1)
        self.assertEqual(world(self.air, channel, station, self.now, None, None).world.panel, Panel.WAITING)
        for discussion in (False, True):
            view = await self.status("host-a", discussion)
            self.assertEqual([row["ask_id"] for row in view["open_panel_asks"]], [latest])
            self.assertFalse(view["more_open_panel_asks"])
        await self.air.tick()
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        self.assertEqual(self.store.get_panel_ask(older[-1])["state"], AskState.WITHDRAWN)
        self.assertEqual(self.store.get_panel_ask(latest)["state"], AskState.OPEN)
        self.now += station.panel_ask_timeout_seconds - 1
        self.assertFalse(self.air._has_live_question("main", self.now))
        self.assertEqual((await self.status("host-a", True))["open_panel_asks"], [])

    async def test_preview_counts_only_live_rows_and_keeps_prompts_private(self):
        self.ask("host-b", self.now - 22)
        live = [self.ask("guest-c", self.now - seconds) for seconds in range(21, 0, -1)]
        for discussion in (False, True):
            view = await self.status("host-b", discussion)
            self.assertTrue(view["more_open_panel_asks"])
            self.assertEqual([row["ask_id"] for row in view["open_panel_asks"]], live[:20])
            self.assertTrue(all("prompt" not in row for row in view["open_panel_asks"]))
        self.assertTrue(self.store.resolve_panel_ask(live[0], AskState.DECLINED, now=self.now))
        view = await self.status("host-a", False)
        self.assertFalse(view["more_open_panel_asks"])
        self.assertEqual([row["ask_id"] for row in view["open_panel_asks"]], live[1:])
        self.assertTrue(all(row["prompt"] == "For the invited guest" for row in view["open_panel_asks"]))


if __name__ == "__main__":
    unittest.main()
