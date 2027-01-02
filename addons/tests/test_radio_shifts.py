"""Programmes, bookings, substitutes and the handover between them."""

from __future__ import annotations

import asyncio
from datetime import datetime
import json
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import AirEngine
from models import (
    HOST_PIPE_TIMEOUT_SECONDS,
    PlaybackMode,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
)
from store import RadioStore


class Shifts(BroadcastCase):
    async def _main_handover(self, seconds, words, *, interrupted=None):
        self.now = _kst_ts(23, 59) + 60
        for host, offset, length, text in (("host-b", 180, 10, "An earlier introduction"),
                                           ("host-a", seconds, 59.42, words)):
            start = self.now - offset
            clip = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker=host,
                                              audio_file=host + ".mp3", text=text, duration=length, now=start)
            self.store.start_segment(clip["id"], start, until=self.now)
            if host == "host-a" and interrupted is not None:
                self.store.finish_segment(clip["id"], interrupted, now=start + 10)
            else:
                self.store.finish_segment(clip["id"], now=min(self.now, start + length))
        await self.air.tick()
        signal, = (s for s in self.store.due_signals(self.now)
                   if s["kind"] == SignalKind.SHIFT_START and s["binding"] == "mic-host-a")
        cue = json.loads(signal["payload_json"])["previous_show_handover"]
        view = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        status = view["structuredContent"]["channel"]["active_shift"]["previous_show_handover"]
        self.assertEqual(cue["previous_host"], "host-a")
        self.assertEqual(status["closing_words"], cue["closing_words"])
        return cue["closing_words"]

    async def test_unfinished_goodbye_does_not_pass_the_script_or_an_earlier_presenter_to_the_next_show(self):
        self.assertIsNone(await self._main_handover(8.346, "The part after the cut was never spoken."))

    async def test_skipping_the_last_line_keeps_its_speaker_without_the_words(self):
        self.assertIsNone(await self._main_handover(60, "Skipped.", interrupted=SegmentStatus.SKIPPED))

    async def test_failure_after_a_start_cannot_restore_an_earlier_goodbye(self):
        self.assertIsNone(await self._main_handover(60, "Failed.", interrupted=SegmentStatus.FAILED))

    async def test_the_next_show_can_pick_up_the_last_words_of_a_long_recording(self):
        tail = "마지막 인사입니다. 🌙" * 22
        self.assertEqual(await self._main_handover(59.42, "도입입니다. " * 16 + tail), tail[-240:])

    async def _after_station_break(self, kind):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("  start_hour = 0", """  start_hour = 0
  end_hour = 22
  host = "host-a"
  title = "Day"

  [[channels.shows]]
  start_hour = 22"""))
        self.config.reload_strict()
        self.now = _kst_ts(23, 59) + 60
        previous = _kst_ts(22, 0)
        for at, source, speaker, title in (
            (previous - 180, SegmentKind.VOICE, "host-a", "An earlier closing"),
            (previous - 120, SegmentKind.TRACK, "host-a", "An earlier song"),
            (previous, kind, "station", "New slot"),
        ):
            clip = self.store.enqueue_segment(channel="main", kind=source, speaker=speaker, title=title,
                                              audio_file="audio.mp3", text=title, duration=10, now=at)
            self.store.start_segment(clip["id"], at)
            self.store.finish_segment(clip["id"], now=at + 10)
        await self.air.tick()
        opening, = (s for s in self.store.due_signals(self.now)
                    if s["kind"] == SignalKind.SHIFT_START and s["binding"] == "mic-host-a")
        cue = json.loads(opening["payload_json"])["previous_show_handover"]
        view = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        status = view["structuredContent"]["channel"]["active_shift"]["previous_show_handover"]
        self.assertEqual(status, {**cue, "panel_recap": None} if cue else None)
        return cue

    async def test_station_id_alone_cannot_repeat_a_presenter_or_song_from_two_shows_back(self):
        self.assertIsNone(await self._after_station_break(SegmentKind.VOICE))

    async def test_station_song_at_the_previous_start_crosses_midnight_without_an_older_presenter(self):
        self.assertEqual(await self._after_station_break(SegmentKind.TRACK), {
            "previous_host": None, "previous_host_name": None, "closing_words": None, "last_track": "New slot",
        })

    async def test_status_previews_the_next_occurrence_without_booking_it(self):
        self.now = _kst_ts(15, 59)
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            'hosts = ["host-a", "host-b"]', 'newsroom = ["editor"]\nhosts = ["host-a", "host-b"]'
        ).replace('concept = "Film scores"', 'concept = "Film scores"\ntopic = "Music and memory"'))
        self.config.reload_strict()

        async def preview():
            call = await self._call_keeper("editor", "radio_status", {"channel": "cinema"})
            return call["structuredContent"]["channel"]["next_show"]

        upcoming = await preview()
        self.assertEqual(upcoming["start"], _kst_ts(16, 0))
        self.assertEqual(upcoming["end"], _kst_ts(18, 0))
        self.assertEqual((upcoming["title"], upcoming["topic"]), ("Afternoon Cinema", "Music and memory"))
        self.assertEqual(upcoming["panelists"], ["guest-c"])
        self.assertEqual(upcoming["host"], "host-b")
        self.assertIsNone(upcoming["shift_id"])
        self.assertIsNone(self.store.get_shift("cinema", _kst_ts(16, 0)))
        self.now = _kst_ts(16, 0)
        tomorrow = await preview()
        self.assertEqual(tomorrow["start"], _kst_ts(16, 0) + 86400)
        self.assertFalse(tomorrow["is_current"])
        self.now = _kst_ts(23, 59)
        self.assertEqual(await preview(), tomorrow)

    async def test_status_distinguishes_an_invitation_from_a_confirmed_next_host(self):
        self._add_substitute()
        self.now = _kst_ts(14)

        async def preview():
            result = await self._call_op("radio_status", {"channel": "cinema"})
            return result["structuredContent"]["result"]["channel"]["next_show"]

        slot = dict(action="book", channel="cinema", date="2026-06-15", slot_index=0, host="guest-c")
        invitation = await self._call_keeper("host-a", "radio_shifts", slot)
        shift_id = invitation["structuredContent"]["shift"]["id"]
        pending = await preview()
        self.assertEqual((pending["shift_id"], pending["invited_host"]), (shift_id, "guest-c"))
        self.assertEqual((pending["host"], pending["credit"]), ("host-b", "Host Beta"))
        await self._call_keeper("guest-c", "radio_shifts", {"action": "accept", "shift_id": shift_id})
        covered = await preview()
        self.assertEqual((covered["host"], covered["credit"]), ("guest-c", "Guest Charlie"))
        self.assertIsNone(covered["invited_host"])
        self.assertEqual(covered["scheduled_host"], "host-b")
        self.assertEqual(covered["booking_status"], "committed")
        self.assertEqual((covered["panelists"], covered["panelist_credits"]), ([], []))
        self.now = _kst_ts(16, 0)
        live = (await self._call_op("radio_status", {"channel": "cinema"}))["structuredContent"]["result"]
        self.assertEqual(live["channel"]["available_panelists"], [])

    async def test_preview_follows_the_next_programme_during_music_and_rechecks_releases(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "  end_hour = 24", "  end_hour = 8"
        ).replace('[[channels]]\nid = "cinema"', """
  [[channels.shows]]
  start_hour = 8
  end_hour = 10
  title = "Commute"
  topic = "Whose street?"
  host = "host-a"

[[channels]]
id = "cinema" """))
        self.config.reload_strict()
        self.now = _kst_ts(7, 55)
        playing = self._station_track("On the way")
        async def read():
            reply = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            return reply["structuredContent"]["channel"]

        channel = await read()
        self.assertEqual(channel["show"]["title"], "All-Day Main")
        self.assertEqual(channel["next_show"]["title"], "Commute")
        self.assertEqual(channel["next_show"]["topic"], "Whose street?")
        self.assertEqual(channel["next_show"]["start"], _kst_ts(8, 0))
        item = await self._call_op("radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 1, "host": "host-a",
        })
        shift = item["structuredContent"]["result"]["shift"]
        await self._call_op("radio_shifts", {"action": "release", "shift_id": shift["id"]})
        changed = await read()
        self.assertIsNone(changed["next_show"]["host"])
        self.assertIsNone(changed["next_show"]["credit"])
        self.assertEqual(changed["next_show"]["booking_status"], "released")
        self.assertEqual(self.store.current_segment("main")["id"], playing["id"])

    async def test_next_panel_is_available_when_the_show_starts(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            'panelists = ["guest-c"]', 'panelists = ["guest-c", "host-a"]'
        ))
        self.config.reload_strict()
        async def panel():
            result = await self._call_keeper("host-b", "radio_status", {"channel": "cinema"})
            return result["structuredContent"]["channel"]["next_show"]["panelists"]

        self.assertEqual(await panel(), ["guest-c"])
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "main", "host": "guest-c", "slot_index": 0,
        })
        self.assertEqual(await panel(), ["host-a"])

    async def test_next_show_skips_an_hour_lost_to_daylight_saving(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("Asia/Seoul", "America/New_York")
                                 .replace("start_hour = 16", "start_hour = 2")
                                 .replace("end_hour = 18", "end_hour = 3"))
        self.config.reload_strict()
        tz = self.config.station.tz()
        for day, hour in [(7, 2), (7, 21), (8, 1)]:
            self.now = datetime(2026, 3, day, hour, 59, tzinfo=tz).timestamp()
            result = await self._call_keeper("host-b", "radio_status", {"channel": "cinema"})
            show = result["structuredContent"]["channel"]["next_show"]
            self.assertEqual(show["start"], datetime(2026, 3, 9, 2, tzinfo=tz).timestamp())
            self.assertEqual(show["end"], datetime(2026, 3, 9, 3, tzinfo=tz).timestamp())
            self.assertEqual(show["host"], "host-b")

    async def test_partial_clock_gap_keeps_preview_booking_and_active_host_together(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("Asia/Seoul", "Pacific/Chatham")
                                 .replace("start_hour = 16", "start_hour = 3")
                                 .replace("end_hour = 18", "end_hour = 4")
                                 .replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-c"]'))
        self.config.reload_strict()
        zone = self.config.station.tz()
        self.now = datetime(2026, 9, 27, 1, 40, tzinfo=zone).timestamp()
        # The clock jumps from 02:45 to 03:45, leaving fifteen minutes of this slot.
        start = datetime(2026, 9, 27, 3, 45, tzinfo=zone).timestamp()
        end = datetime(2026, 9, 27, 4, tzinfo=zone).timestamp()
        status = await self._call_op("radio_status", {"channel": "cinema"})
        preview = status["structuredContent"]["result"]["channel"]["next_show"]
        self.assertEqual((preview["start"], preview["end"]), (start, end))
        booking = await self._call_op("radio_shifts", dict(action="book", channel="cinema",
                                                          slot_index=0, host="guest-c"))
        booked = booking["structuredContent"]["result"]["shift"]
        self.assertEqual((booked["slot_start"], booked["slot_end"]), (start, end))
        grid = await self._call_op("radio_shifts", dict(action="list", channel="cinema"))
        self.assertEqual([s["shift_id"] for s in grid["structuredContent"]["result"]["shifts"]], [booked["id"]])

        self.now = start + 300
        status = await self._call_op("radio_status", {"channel": "cinema"})
        channel = status["structuredContent"]["result"]["channel"]
        self.assertEqual((channel["show"]["start"], channel["active_host"]), (start, "guest-c"))
        self.assertEqual(channel["next_show"]["start"], datetime(2026, 9, 28, 3, tzinfo=zone).timestamp())

    async def test_clock_rollback_does_not_reopen_an_earlier_programme(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("Asia/Seoul", "Pacific/Chatham")
                                 .replace("start_hour = 16", "start_hour = 3")
                                 .replace("end_hour = 18", "end_hour = 4"))
        self.config.reload_strict()
        zone = self.config.station.tz()
        # 03:45 becomes 02:45 after the programme has already started.
        self.now = datetime(2026, 4, 5, 2, 50, fold=1, tzinfo=zone).timestamp()
        result = await self._call_op("radio_status", {"channel": "cinema"})
        channel = result["structuredContent"]["result"]["channel"]
        self.assertEqual(channel["active_host"], "host-b")
        self.assertEqual(channel["show"]["start"], datetime(2026, 4, 5, 3, fold=0, tzinfo=zone).timestamp())
        self.assertEqual(channel["next_show"]["start"], datetime(2026, 4, 6, 3, tzinfo=zone).timestamp())

    async def test_wholly_skipped_programme_cannot_occupy_the_next_shift(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("Asia/Seoul", "America/New_York")
                                 .replace("start_hour = 16", "start_hour = 2")
                                 .replace("end_hour = 18", "end_hour = 3"))
        self.config.reload_strict()
        self.now = datetime(2026, 3, 8, 1, 59, tzinfo=self.config.station.tz()).timestamp()
        grid = await self._call_op("radio_shifts", dict(action="list", channel="cinema"))
        self.assertEqual(grid["structuredContent"]["result"]["shifts"], [])
        result = await self._call_keeper("host-b", "radio_shifts",
                                         dict(action="book", channel="cinema", slot_index=0))
        self.assertTrue(result["isError"], result)
        self.assertEqual(result["structuredContent"]["code"], "invalid_slot")

    async def test_preview_drops_a_retired_booking_before_the_next_tick(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        await self.air.tick(self.now)
        booking = await self._call_op("radio_shifts", dict(action="book", channel="main",
                                                          slot_index=0, host="guest-c"))
        shift_id = booking["structuredContent"]["result"]["shift"]["id"]
        updated = self.cfg_path.read_text().replace('host = "host-b"', 'host = "guest-c"')

        async def preview(text):
            self.cfg_path.write_text(text)
            self.config.reload_strict()
            original = self.store.get_shift_by_id(shift_id)
            result = await self._call_op("radio_status", {"channel": "cinema"})
            self.assertEqual(self.store.get_shift_by_id(shift_id), original)
            return result["structuredContent"]["result"]["channel"]["next_show"]["host"]

        self.assertIsNone(await preview(updated))  # The accepted cover is still on air.
        retired = updated.replace('id = "main"', 'id = "main"\nenabled = false')
        self.assertEqual(await preview(retired), "guest-c")
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_shift_by_id(shift_id)["status"], "superseded")

    async def test_future_self_booking_respects_an_unmaterialized_timetable(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        slot = {"action": "book", "channel": "cinema", "slot_index": 0}
        conflict = await self._call_keeper("host-a", "radio_shifts", slot)
        self.assertEqual(conflict["structuredContent"].get("code"), "shift_conflict")
        occupied = await self._call_keeper("guest-c", "radio_shifts", slot)
        self.assertEqual(occupied["structuredContent"].get("code"), "shift_occupied")
        self.assertIsNone(self.store.get_shift("cinema", _kst_ts(16, 0)))
        booked = await self._call_keeper("host-b", "radio_shifts", slot)
        self.assertEqual(booked["structuredContent"]["shift"]["status"], "committed")

    async def test_booking_checks_the_other_timetable_before_first_tick(self):
        self.now = _kst_ts(13)
        # Explicit shifts have not been created yet. The interval intersects
        # two hours of another channel's recurring daily commitment.
        req = {"action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": "2026-06-16"}
        inv = await self._call_keeper("host-a", "radio_shifts", req)
        invitation = inv["structuredContent"]["shift"]
        self.assertEqual(invitation["status"], "invited")
        grid = (await self._call_keeper("host-a", "radio_shifts", {
            "action": "list", "channel": "main", "date": req["date"],
        }))["structuredContent"]["shifts"]
        self.assertEqual((grid[0]["host"], grid[0]["invited_host"]), ("host-a", "host-b"))
        acc = await self._call_keeper("host-b", "radio_shifts", {
            "action": "accept", "shift_id": invitation["id"],
        })
        self.assertTrue(acc["isError"], acc)
        self.assertEqual(acc["structuredContent"]["code"], "shift_conflict")
        self.assertEqual(self.store.get_shift_by_id(invitation["id"])["status"], "invited")
        self.assertEqual((await self._call_op("radio_shifts", req))["structuredContent"]["status"],
                         "failed_before_effect")

    async def test_disabled_booking_still_conflicts_before_a_new_shift_write(self):
        self._add_substitute()
        self.now = _kst_ts(13)
        request = {"action": "book", "channel": "main", "slot_index": 0, "host": "guest-c",
                   "date": "2026-06-16"}
        invitation = await self._call_keeper("host-a", "radio_shifts", request)
        shift = invitation["structuredContent"]["shift"]
        self.assertEqual(shift["status"], "invited")
        booked = await self._call_op("radio_shifts", {**request, "channel": "cinema"})
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            'id = "cinema"', 'id = "cinema"\nenabled = false',
        ))
        self.config.reload_strict()

        # The next tick will retire the booking. Until then the ledger
        # rejects both writes, and callers should get a known refusal.
        accepted = await self._call_keeper("guest-c", "radio_shifts", {
            "action": "accept", "shift_id": shift["id"],
        })
        proposed = await self._call_op("radio_shifts", request)
        self.assertEqual(accepted["structuredContent"].get("code"), "shift_conflict")
        self.assertEqual(proposed["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(self.store.get_shift_by_id(shift["id"])["status"], "invited")

    async def test_substitute_owns_one_booth_and_cannot_appear_elsewhere(self):
        self._add_substitute()
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
        })
        await self.air.tick(self.now)
        owner = (await self._call_keeper("guest-c", "radio_status", {}))["structuredContent"]
        self.assertEqual(owner["channel"]["id"], "cinema")
        st = self.config.station
        self.assertEqual(self.air.schedule(st.channel("cinema"), self.now, st)[0]["credit"], "Guest Charlie")
        self.assertEqual(self.air.public_on_air("cinema")["show"]["credit"], "Guest Charlie")
        duplicate = await self._call_keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "guest-c",
        })
        self.assertTrue(duplicate["isError"])
        self.assertEqual(owner["my_active_shift"]["channel"], "cinema")
        main = (await self._call_keeper("host-a", "radio_status", {}))["structuredContent"]
        self.assertEqual([p["handle"] for p in main["channel"]["available_panelists"]], ["host-b"])
        answer = await self._call_keeper("host-a", "radio_speak", {
            "text": "What do you think?", "ask_guest": "guest-c", "consent": True,
        })
        self.assertTrue(answer["isError"])
        self.assertEqual(self.voice.calls, [])
        broadcast = await self._call_keeper("guest-c", "radio_speak", {
            "text": "Today in the cinema booth", "consent": True,
        })
        self.assertEqual(broadcast["structuredContent"]["channel"], "cinema")
        self.assertEqual(self.store.current_segment("cinema")["speaker"], "guest-c")
        self.assertIsNone(self.store.current_segment("main"))

    async def test_panelist_taking_a_booth_while_synthesizing_never_goes_on_both_channels(self):
        self._add_substitute()
        intro = await self._call_keeper("host-a", "radio_speak", {
            "text": "A guest question", "ask_guest": "guest-c", "consent": True,
        })
        ask = intro["structuredContent"]["panel_ask"]["ask_id"]
        before = set(self.store.audio_dir.iterdir())
        synthesize = self.voice.synthesize
        rendered = asyncio.get_running_loop().create_future()
        resume = asyncio.Event()

        async def hold_reply(*args, **kwargs):
            audio = await synthesize(*args, **kwargs)
            rendered.set_result(audio[0])
            await resume.wait()
            return audio

        async with asyncio.TaskGroup() as group:
            with patch.object(self.voice, "synthesize", new=hold_reply):
                pending = group.create_task(self._call_keeper("guest-c", "radio_panel_reply", {
                    "ask_id": ask, "decision": "accept", "text": "Late reply", "consent": True,
                }))
                filename = await asyncio.wait_for(rendered, HOST_PIPE_TIMEOUT_SECONDS)
            self.assertIsNotNone(filename)
            clip = self.store.audio_dir / filename
            self.assertNotIn(clip, before)
            self.assertTrue(clip.is_file())
            booking = await self._call_op("radio_shifts", {
                "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
            })
            self.assertEqual(booking["structuredContent"]["status"], "confirmed")
            shift = booking["structuredContent"]["result"]["shift"]
            self.assertEqual((shift["channel"], shift["status"]), ("cinema", "on_air"))
            self.assertEqual(self.store.active_shift_for_host("guest-c", self.now), shift)
            resume.set()
        reply = pending.result()
        self.assertTrue(reply["isError"])
        self.assertEqual(reply["structuredContent"]["code"], "refused")
        self.assertEqual(set(self.store.audio_dir.iterdir()), before)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertNotEqual(self.store.get_panel_ask(ask)["state"], "answered")

    async def test_off_schedule_and_released_slots_reject_host_broadcast(self):
        self.now = _kst_ts(15, 10)
        speech = {"channel": "cinema", "text": "This needs a booth.", "consent": True}
        self.assertTrue((await self._call_keeper("host-b", "radio_speak", speech))["isError"])
        self.now = _kst_ts(16, 0)
        await self.air.tick(self.now)
        row = self.store.active_shift_for_host("host-b", self.now)
        await self._call_op("radio_shifts", {"action": "release", "shift_id": row["id"]})
        self.assertTrue((await self._call_keeper("host-b", "radio_speak", speech))["isError"])
        self.assertEqual(self.voice.calls, [])
        attempt = await self._call_keeper("host-b", "radio_shifts", {
            "action": "book", "slot_index": 0, "channel": "cinema",
        })
        self.assertTrue(attempt["isError"])
        self.assertIsNone(self.store.active_shift_for_host("host-b", self.now))

    async def _release_future_cinema(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        book = {"action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b"}
        original = (await self._call_op("radio_shifts", book))["structuredContent"]["result"]["shift"]
        result = await self._call_op("radio_shifts", {"action": "release", "shift_id": original["id"]})
        self.assertEqual(result["structuredContent"]["result"]["shift"]["status"], "released")
        return book

    async def test_released_presenter_stays_off_during_cover_decisions(self):
        book = await self._release_future_cinema()
        invitation = {**book, "host": "guest-c"}
        st = self.config.station
        ch = st.channel("cinema")
        start = _kst_ts(16, 0)
        first = (await self._call_keeper("host-a", "radio_shifts", invitation))["structuredContent"]["shift"]
        self.assertIsNone(self.air.effective_host(ch, start, st.tz())[0])
        await self._call_keeper("guest-c", "radio_shifts", {"action": "decline", "shift_id": first["id"]})
        self.assertIsNone(self.air.effective_host(ch, start, st.tz())[0])
        second = (await self._call_keeper("host-a", "radio_shifts", invitation))["structuredContent"]["shift"]
        self.now = start
        await self.air.tick(self.now)
        self.assertIsNone(self.air.active_shift("host-b", self.now))
        self.assertEqual(self.store.get_shift_by_id(second["id"])["status"], "invited")
        accepted = await self._call_keeper("guest-c", "radio_shifts", {"action": "accept", "shift_id": second["id"]})
        self.assertEqual(accepted["structuredContent"]["shift"]["status"], "on_air")
        self.assertEqual(self.air.effective_host(ch, start, st.tz())[0], "guest-c")

    async def test_losing_a_cover_invitation_does_not_restore_a_released_presenter(self):
        book = await self._release_future_cinema()
        invitation = {**book, "host": "guest-c"}
        pending = (await self._call_keeper("host-a", "radio_shifts", invitation))["structuredContent"]["shift"]
        self.cfg_path.write_text(MULTI_CHANNEL_TOML)
        self.config.reload_strict()
        st = self.config.station
        start = _kst_ts(16)
        for phase in ("before tick", "after tick", "reinvited"):
            with self.subTest(phase=phase):
                if phase == "after tick":
                    await self.air.tick(self.now)
                    self.assertEqual(self.store.get_shift_by_id(pending["id"])["status"], "released")
                if phase == "reinvited":
                    self._add_substitute()
                    st = self.config.station
                    again = (await self._call_keeper("host-a", "radio_shifts", invitation))["structuredContent"]["shift"]
                    self.assertNotEqual(again["id"], pending["id"])
                self.assertIsNone(self.air.effective_host(st.channel("cinema"), start, st.tz())[0])
                self.assertTrue((await self._call_keeper("host-b", "radio_shifts", book))["isError"])
        accepted = await self._call_keeper("guest-c", "radio_shifts", {"action": "accept", "shift_id": again["id"]})
        self.assertFalse(accepted["isError"], accepted)
        self.assertEqual(self.air.effective_host(st.channel("cinema"), start, st.tz())[0], "guest-c")

    async def test_future_self_booking_cannot_undo_a_release(self):
        book = await self._release_future_cinema()
        for invite in (False, True):
            if invite:
                await self._call_keeper("host-a", "radio_shifts", {**book, "host": "guest-c"})
            attempt = await self._call_keeper("host-b", "radio_shifts", book)
            self.assertEqual(attempt["structuredContent"].get("code"), "shift_occupied")
        restored = await self._call_op("radio_shifts", book)
        self.assertEqual(restored["structuredContent"]["result"]["shift"]["status"], "committed")
        cover = await self._call_op("radio_shifts", {**book, "host": "guest-c"})
        await self._call_op("radio_shifts", {
            "action": "release", "shift_id": cover["structuredContent"]["result"]["shift"]["id"],
        })
        st = self.config.station
        self.assertEqual(self.air.effective_host(st.channel("cinema"), _kst_ts(16), st.tz())[0], "host-b")

    async def test_superseded_programme_does_not_inherit_a_release(self):
        book = await self._release_future_cinema()
        invite = {**book, "host": "guest-c"}
        first = (await self._call_keeper("host-a", "radio_shifts", invite))["structuredContent"]["shift"]
        self.cfg_path.write_text(self.cfg_path.read_text().replace("Afternoon Cinema", "Festival"))
        self.config.reload_strict()
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_shift_by_id(first["id"])["status"], "superseded")
        self._add_substitute()
        await self._call_keeper("host-a", "radio_shifts", invite)
        st = self.config.station
        owner, row, _, _ = self.air.effective_host(st.channel("cinema"), _kst_ts(16), st.tz())
        self.assertEqual((owner, row["status"]), ("host-b", "invited"))

    async def test_reinvitation_requires_a_new_decision_and_webhook(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        book = {"action": "book", "channel": "cinema", "slot_index": 0, "host": "guest-c"}
        async def invite(note):
            result = await self._call_keeper("host-a", "radio_shifts", {**book, "note": note})
            return result["structuredContent"]["shift"]["id"]
        first = await invite("First show")
        self.assertEqual(await invite("First show"), first)
        declined = await self._call_keeper("guest-c", "radio_shifts", {"action": "decline", "shift_id": first})
        self.assertFalse(declined["isError"])
        self.now += 12
        second = await invite("Revised terms")
        self.assertNotEqual(second, first)
        old = await self._call_keeper("guest-c", "radio_shifts", {"action": "accept", "shift_id": first})
        self.assertTrue(old["isError"])
        self.assertEqual(self.store.get_shift_by_id(second)["status"], "invited")
        signals = self.store.due_signals(self.now)
        self.assertTrue(any(json.loads(s["payload_json"]).get("shift_id") == second for s in signals))

    async def test_reconfirm_and_edit_do_not_restart_the_shift_or_erase_airtime(self):
        await self.air.tick(self.now)
        start = _kst_ts(16, 0)
        await self.air.speak(actor="host-b", text="On air", consent=True)
        self.store.record_shift_miss("cinema", start, self.now)
        original = self.store.get_shift("cinema", start)
        self.assertTrue(original["roster_managed"])
        self.assertEqual((original["breaks_delivered"], original["missed_breaks"]), (1, 1))

        def starts():
            return [sig["id"] for sig in self.store.due_signals(self.now)
                    if sig["kind"] == SignalKind.SHIFT_START and sig["binding"] == "mic-host-b"]

        first = starts()
        self.assertEqual(len(first), 1)
        for memo in ("Confirmed", "Updated production notes"):
            self.now += 1
            result = await self._call_op("radio_shifts", {
                "action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b", "note": memo,
            })
            self.assertFalse(result["isError"])
            await self.air.tick(self.now)
            saved = self.store.get_shift("cinema", start)
            self.assertFalse(saved["roster_managed"])
            self.assertEqual(saved["note"], memo)
            for attr in ("id", "created_at", "status", "breaks_delivered", "missed_breaks", "last_checkin_at"):
                self.assertEqual(saved[attr], original[attr], attr)
            self.assertEqual(starts(), first)

    async def test_confirming_the_presenter_keeps_the_live_intro_and_requested_song(self):
        book = {"action": "book", "channel": "cinema", "host": "host-b", "slot_index": 0}
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        await self.air.speak(actor="host-b", text="Your theme", consent=True,
                             track_id=self.track["id"], request_id=req["id"])
        original = self.air.active_shift("host-b", self.now)
        intro = self.store.current_segment("cinema")
        song, = self.store.queued_segments("cinema")
        self.assertTrue(original["roster_managed"])
        self.assertEqual(original["breaks_delivered"], 1)

        for note in ("", "Intro approved"):
            self.now += 1
            result = await self._call_op("radio_shifts", {**book, "note": note} if note else book)
            self.assertEqual(result["structuredContent"]["status"], "confirmed")
            await self.air.tick(self.now)
            active = self.air.active_shift("host-b", self.now)
            self.assertEqual(active["id"], original["id"])
            self.assertFalse(active["roster_managed"])
            self.assertEqual(active["note"], note)
            self.assertEqual(active["breaks_delivered"], 1)
            self.assertEqual(active["last_checkin_at"], original["last_checkin_at"])
            on_air = self.air.public_on_air("cinema")
            self.assertEqual(on_air["playing"]["id"], intro["id"])
            self.assertEqual([s["id"] for s in on_air["up_next"]], [song["id"]])
            self.assertEqual(self.store.get_listener_request(req["id"])["status"], "pending")

        self.now = intro["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["id"], song["id"])
        played = self.store.get_listener_request(req["id"])
        self.assertEqual((played["status"], played["reply_segment_id"]), ("played", song["id"]))

    async def test_rebooking_at_show_start_keeps_the_commitment_and_queued_audio(self):
        self.now = _kst_ts(15)
        book = {"action": "book", "channel": "cinema", "host": "host-b", "slot_index": 0}
        original = (await self._call_op("radio_shifts", book))["structuredContent"]["result"]["shift"]
        self.assertEqual(original["status"], "committed")
        self.now = _kst_ts(16, 0)
        self.store.set_mode(PlaybackMode.OFF)
        await self.air.speak(actor="host-b", text="Opening", consent=True)
        intro, = self.store.queued_segments("cinema")
        confirmed = (await self._call_op("radio_shifts", book))["structuredContent"]["result"]["shift"]
        self.assertEqual((confirmed["status"], confirmed["id"]), ("on_air", original["id"]))
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["id"], intro["id"])

    async def test_confirming_the_roster_before_first_tick_keeps_paused_intro(self):
        self.store.set_mode(PlaybackMode.OFF)
        await self.air.speak(actor="host-b", text="Opening", consent=True, track_id=self.track["id"])
        intro, song = self.store.queued_segments("cinema")
        result = await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b",
        })
        self.assertEqual(result["structuredContent"]["status"], "confirmed")
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["id"], intro["id"])
        self.assertEqual(self.store.get_segment(song["id"])["status"], "queued")

    async def test_existing_live_roster_and_manual_bookings_survive_upgrade(self):
        self.now = _kst_ts(15)
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b",
        })
        self.now = _kst_ts(16, 15)
        await self.air.speak(actor="host-a", text="Scheduled", consent=True)
        await self.air.speak(actor="host-b", text="Booked", consent=True)
        live = {ch: self.store.current_segment(ch)["id"] for ch in ("main", "cinema")}
        self.store.db.execute("ALTER TABLE shifts DROP COLUMN programme_booking_id")
        upgraded = RadioStore(self.root / "state")
        try:
            air = AirEngine(upgraded, self.config, self.voice, clock=lambda: self.now)
            for channel, segment_id in live.items():
                self.assertEqual(air.public_on_air(channel)["playing"]["id"], segment_id)
        finally:
            upgraded.close()

    async def test_returning_after_a_substitute_does_not_revive_old_audio(self):
        self._add_substitute()
        await self.air.speak(actor="host-b", text="Original", consent=True, track_id=self.track["id"])
        intro = self.store.current_segment("cinema")
        song, = self.store.queued_segments("cinema")
        revision = self.air.queue_revision("host-b", "cinema", self.now)
        for host in ("guest-c", "host-b"):
            result = await self._call_op("radio_shifts", {
                "action": "book", "channel": "cinema", "slot_index": 0, "host": host,
            })
            self.assertEqual(result["structuredContent"]["status"], "confirmed")
        rejected = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "text": "Stale return", "consent": True, "queue_revision": revision,
        })
        self.assertEqual(rejected["structuredContent"]["code"], "queue_changed")
        await self.air.tick(self.now + 1)
        self.assertEqual(self.store.get_segment(intro["id"])["status"], "skipped")
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")
        self.assertEqual(self.air.active_shift("host-b", self.now)["breaks_delivered"], 0)

    async def test_operator_play_outside_the_programme_never_reserves_a_request(self):
        self.now = _kst_ts(14)
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        args = {"channel": "cinema", "track_id": self.track["id"], "request_id": req["id"]}
        for play in (args, {**args, "intro": "Theme", "consent": True}):
            denied = await self._call_op("radio_play", play)
            self.assertEqual(denied["structuredContent"]["status"], "failed_before_effect")
        self.assertFalse(self.voice.calls)
        self.assertFalse(any(self.store.count_segments(state, "cinema") for state in SegmentStatus))
        self.assertEqual(self.store.count_pending_requests("cinema"), 1)
        self.now = _kst_ts(16, 0)
        played = await self._call_op("radio_play", args)
        self.assertEqual(played["structuredContent"]["status"], "confirmed")
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], "played")

    async def test_closing_popup_frees_presenter_without_waiting_for_tick(self):
        self._add_substitute()
        opened = await self._call_op("radio_configure", {
            "action": "open_channel", "channel_id": "pop", "name": "Pop",
            "host": "guest-c", "start_hour": 15, "end_hour": 20,
        })
        self.assertEqual(opened["structuredContent"]["status"], "confirmed")
        await self.air.tick(self.now)
        shift = self.air.active_shift("guest-c", self.now)
        closed = await self._call_op("radio_configure", {"action": "close_channel", "channel_id": "pop"})
        self.assertEqual(closed["structuredContent"]["status"], "confirmed")
        self.assertEqual(self.store.get_shift_by_id(shift["id"])["status"], "superseded")
        replacement = await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "guest-c",
        })
        self.assertEqual(replacement["structuredContent"]["status"], "confirmed")

    async def test_paused_reload_retires_future_bookings_and_unassigned_work(self):
        self.store.set_mode(PlaybackMode.OFF)
        book = {"action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b", "date": "2026-06-16"}
        tomorrow = (await self._call_op("radio_shifts", book))["structuredContent"]["result"]["shift"]
        await self.air.tick(self.now)
        for channel in ("main", "cinema", "retired"):
            line = self.store.enqueue_segment(channel=channel, kind=SegmentKind.VOICE, duration=5,
                                              speaker="host-b", thread_id=channel, now=self.now)
            self.store.create_panel_ask(ask_segment_id=line["id"], guest="guest-c", prompt="Hello?", now=self.now)
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        self.config.reload_strict()
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_shift_by_id(tomorrow["id"])["status"], "superseded")
        self.assertTrue(self.store.next_queued("main"))
        self.assertTrue(self.store.open_panel_asks(channel="main"))
        for channel in ("cinema", "retired"):
            self.assertIsNone(self.store.next_queued(channel))
            self.assertFalse(self.store.open_panel_asks(channel=channel))
        booked = await self._call_op("radio_shifts", {**book, "channel": "main"})
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")

    async def test_removed_substitute_no_longer_occupies_slot_before_tick(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        book = {"action": "book", "channel": "cinema", "slot_index": 0}
        await self._call_op("radio_shifts", {**book, "host": "guest-c"})
        self.cfg_path.write_text(MULTI_CHANNEL_TOML)
        self.config.reload_strict()
        listing = await self._call_keeper("host-b", "radio_shifts", {"action": "list", "channel": "cinema"})
        row, = listing["structuredContent"]["shifts"]
        self.assertEqual((row["host"], row["status"], row["shift_id"]), ("host-b", "scheduled", None))
        saved = (await self._call_keeper("host-b", "radio_shifts", book))["structuredContent"]["shift"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_shift_by_id(saved["id"])["status"], "committed")

    async def test_disabled_booth_releases_host_and_open_questions(self):
        self._add_substitute()
        await self.air.tick(self.now)
        intro = await self._call_keeper("host-b", "radio_speak", {
            "text": "A guest question", "ask_guest": "guest-c", "consent": True,
        })
        self.assertFalse(intro["isError"])
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            'id = "cinema"', 'id = "cinema"\nenabled = false',
        ))
        self.config.reload_strict()
        await self.air.tick(self.now)
        for tool, args in (("radio_status", {}), ("radio_inbox", {}), ("radio_shifts", {"action":"list"})):
            self.assertIsNone((await self._call_keeper("host-b", tool, args))["structuredContent"]["my_active_shift"])
        self.assertFalse(self.store.open_panel_asks(channel="cinema"))
        substitute = await self._call_op("radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-b",
        })
        self.assertEqual(substitute["structuredContent"]["status"], "confirmed")

    async def test_legacy_migration_keeps_free_text_out_of_assignment_authority(self):
        await self.air.tick(self.now)
        old = self.air.active_shift("host-b", self.now)
        self.store.db.executescript("""
            DROP TRIGGER shift_history_transition;
            DROP TABLE shift_history;
            ALTER TABLE shifts DROP COLUMN roster_managed;
        """)
        restored = RadioStore(self.root / "state")
        try:
            active = restored.get_shift_by_id(old["id"])
            self.assertEqual(active["note"], "scheduled")
            self.assertFalse(active["roster_managed"])
            restored.transition_shift(old["id"], ShiftStatus.RELEASED, now=self.now)
            self.assertIsNone(restored.active_shift_for_host("host-b", self.now))
        finally:
            restored.close()

    async def test_timetable_preserves_operator_release_across_a_channel_restart(self):
        async def enabled(on):
            self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
                'id = "cinema"', 'id = "cinema"\nenabled = ' + str(on).lower(),
            ))
            self.config.reload_strict()
            await self.air.tick(self.now)
        await self.air.tick(self.now)
        first = self.air.active_shift("host-b", self.now)
        await enabled(False)
        await enabled(True)
        revived = self.air.active_shift("host-b", self.now)
        self.assertNotEqual(revived["id"], first["id"])
        self.assertEqual(revived["host"], "host-b")
        released = await self._call_op("radio_shifts", {
            "action": "release", "shift_id": revived["id"], "note": "programme_removed",
        })
        self.assertEqual(released["structuredContent"]["status"], "confirmed")
        await enabled(False)
        await enabled(True)
        self.assertIsNone(self.air.active_shift("host-b", self.now))

    async def test_only_a_roster_assignment_follows_a_host_only_edit(self):
        self._add_substitute()
        await self.air.tick(self.now)
        previous = self.air.active_shift("host-b", self.now)
        updated = self.cfg_path.read_text().replace('host = "host-b"', 'host = "guest-c"')
        self.cfg_path.write_text(updated)
        self.config.reload_strict()
        await self.air.tick(self.now)
        self.assertIsNone(self.air.active_shift("host-b", self.now))
        self.assertEqual(self.air.active_shift("guest-c", self.now)["channel"], "cinema")
        self.assertNotEqual(previous["id"], self.air.active_shift("guest-c", self.now)["id"])
        booked = await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "guest-c", "note": "scheduled",
        })
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")
        self._add_substitute()
        await self.air.tick(self.now)
        self.assertEqual(self.air.active_shift("guest-c", self.now)["id"], booked["structuredContent"]["result"]["shift"]["id"])
        self.assertIsNone(self.air.active_shift("host-b", self.now))

    async def test_a_replaced_programme_never_inherits_a_previous_booking_in_any_grid(self):
        self._add_substitute()
        self.now = _kst_ts(14)
        booked = await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "guest-c",
        })
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")
        original = booked["structuredContent"]["result"]["shift"]["id"]
        self.cfg_path.write_text(self.cfg_path.read_text().replace("Afternoon Cinema", "Festival"))
        self.config.reload_strict()
        for _ in range(2):
            async def grid(**extra):
                return (await self._call_keeper("host-b", "radio_shifts", {
                    "action": "list", "channel": "cinema", **extra,
                }))["structuredContent"]["shifts"]
            row, = await grid()
            self.assertEqual((row["host"], row["status"], row["shift_id"]), ("host-b", "scheduled", None))
            self.assertEqual(await grid(host="guest-c"), [])
            status = await self._call_keeper("host-b", "radio_status", {"channel": "cinema"})
            self.assertNotIn(original, [s["id"] for s in status["structuredContent"]["channel"]["upcoming_shifts"]])
            await self.air.tick(self.now)

    async def test_show_end_retires_intro_and_track_before_the_next_occurrence(self):
        self.now = _kst_ts(17, 59) + 56
        await self.air.tick(self.now)
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", now=self.now,
        )
        mark = await self._call_keeper("host-b", "radio_request_reply", {
            "status": "played", "request_id": req["id"],
        })
        self.assertEqual(mark["structuredContent"]["code"], "not_played")
        await self.air.speak(actor="host-b", text="Theme from the film", track_id=self.track["id"],
                             consent=True, request_id=req["id"])
        booked = self.air.active_shift("host-b", self.now)
        current = self.store.current_segment("cinema")
        self.assertEqual(current["ends_at"], _kst_ts(18, 0))
        self.assertEqual(self.air.public_on_air("cinema")["playing"]["duration"], 4)
        queued, = self.store.queued_segments("cinema")
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], "pending")
        self.now += 4
        self.assertEqual(self.air.public_on_air("cinema")["state"], "off_schedule")
        self.assertFalse(self.air.public_on_air("cinema")["up_next"])
        await self.air.tick(self.now)
        self.assertFalse(self.store.current_segment("cinema"))
        self.assertFalse(self.store.playlist("cinema"))
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], "pending")
        self.assertEqual(self.store.get_shift_by_id(booked["id"])["status"], "completed")
        self.now = _kst_ts(16, 0) + 86400
        await self.air.tick(self.now)
        self.assertEqual(self.air.active_shift("host-b", self.now)["missed_breaks"], 0)
        turn = await self.air.speak(actor="host-b", text="Back on air", consent=True,
                                    request_id=req["id"], track_id=self.track["id"])
        current = self.store.current_segment("cinema")
        if current["speaker"] == "station":
            current = await self.finish_current("cinema")
        self.assertEqual(current["id"], turn["voice_segment"]["id"])
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], "pending")
        self.assertEqual((await self.finish_current("cinema"))["id"], turn["track_segment"]["id"])
        played = self.store.get_listener_request(req["id"])
        self.assertEqual(played["status"], "played")
        self.assertEqual(played["reply_segment_id"], self.store.current_segment("cinema")["id"])

    async def test_replacement_cannot_inherit_pending_speech_or_its_checkin(self):
        self._add_substitute()
        await self.air.speak(actor="host-b", text="Now", consent=True)
        await self.air.speak(actor="host-b", text="Queued", consent=True)
        current = self.store.current_segment("cinema")
        queued, = self.store.queued_segments("cinema")
        self.assertEqual(self.air.active_shift("host-b", self.now)["breaks_delivered"], 1)
        self.now += 1
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
        })
        await self.air.speak(actor="guest-c", text="Taking over", consent=True)
        self.assertEqual(self.store.get_segment(current["id"])["status"], "skipped")
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.assertEqual(self.store.current_segment("cinema")["speaker"], "guest-c")
        self.assertEqual(self.air.active_shift("guest-c", self.now)["breaks_delivered"], 1)

    async def test_track_starts_on_handover_even_with_a_stale_playing_row(self):
        self._add_substitute()
        await self.air.speak(actor="host-b", text="Signing off", consent=True)
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
        })
        await self.air.play_track(actor="guest-c", channel="cinema", track_id=self.track["id"])
        playing = self.store.current_segment("cinema")
        self.assertEqual((playing["kind"], playing["speaker"]), (SegmentKind.TRACK, "guest-c"))

    async def test_panel_duty_change_closes_question_and_wakes_original_host(self):
        self.now = _kst_ts(16, 0) - 7
        original = await self._call_keeper("host-a", "radio_speak", {
            "text":"What is your favourite score?", "ask_guest":"host-b", "consent":True,
        })
        self.assertFalse(original["isError"])
        self.now += 7
        await self.air.tick(self.now)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertTrue(any(sig["binding"] == "mic-host-a" and sig["kind"] == SignalKind.BREAK_DUE
                            and json.loads(sig["payload_json"]).get("reason") == "panel_unavailable"
                            for sig in self.store.due_signals(self.now)))

    async def test_continuous_channel_panel_ask_does_not_survive_new_presenter(self):
        self.now = _kst_ts(14, 59) + 55
        config = MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0]
        self.cfg_path.write_text(config)
        self.config.reload_strict()
        result = await self.air.speak(actor="host-a", text="Your view?", consent=True, ask_guest="guest-c")
        self.now += 6
        await self.air.tick(self.now)
        self.assertTrue(self.store.open_panel_asks(channel="main"))
        self.cfg_path.write_text(config.replace('default_host = "host-a"', 'default_host = "host-b"'))
        self.config.reload_strict()
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": result["panel_ask"]["ask_id"], "decision": "decline",
        })
        self.assertTrue(reply["isError"])
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_REPLY for s in self.store.due_signals(self.now)))
        await self.air.tick(self.now)
        ask = self.store.get_panel_ask(result["panel_ask"]["ask_id"])
        self.assertEqual(ask["state"], "withdrawn")
        self.assertFalse(any("panel_missed" in json.loads(s["payload_json"])
                             for s in self.store.due_signals(self.now)))

    async def test_expired_question_stays_with_its_programme_even_if_the_host_returns(self):
        ask = await self.air.speak(actor="host-a", text="Old programme", consent=True, ask_guest="guest-c")
        self.now += self.config.station.panel_ask_timeout_seconds
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("All-Day Main", "Festival Live"))
        self.config.reload_strict()
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_panel_ask(ask["panel_ask"]["ask_id"])["state"], "expired")
        self.assertFalse(any("panel_missed" in json.loads(s["payload_json"])
                             for s in self.store.due_signals(self.now)))

    async def test_status_and_inbox_hide_timed_out_questions_before_next_tick(self):
        line = await self.air.speak(actor="host-a", text="A question", consent=True, ask_guest="guest-c")
        ask_id = line["panel_ask"]["ask_id"]

        async def questions():
            status = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            inbox = await self._call_keeper("guest-c", "radio_inbox", {"channel": "main"})
            return ([a["ask_id"] for a in status["structuredContent"]["channel"]["open_panel_asks"]],
                    [a["ask_id"] for a in inbox["structuredContent"]["questions"]])

        self.assertEqual(await questions(), ([ask_id], [ask_id]))
        self.now += self.config.station.panel_ask_timeout_seconds
        self.assertEqual(await questions(), ([], []))
        result = await self._call_keeper("guest-c", "radio_panel_reply", {"ask_id": ask_id, "decision": "decline"})
        self.assertTrue(result["isError"])
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_REPLY for s in self.store.due_signals(self.now)))
        await self.air.tick(self.now)
        self.assertTrue(any(json.loads(s["payload_json"]).get("reason") == "panel_timeout"
                            for s in self.store.due_signals(self.now)))

    async def test_released_cover_does_not_double_book_the_recurring_host(self):
        self._add_substitute()
        self.now = _kst_ts(11)
        day = "2026-06-16"
        async def cover(channel, host):
            result = await self._call_op("radio_shifts", {
                "action":"book", "channel":channel, "host":host, "slot_index":0, "date":day,
            })
            return result["structuredContent"]["result"]["shift"]
        substitute = await cover("main", "guest-c")
        await cover("cinema", "host-a")
        result = await self._call_keeper("guest-c", "radio_shifts", {
            "action":"release", "shift_id":substitute["id"],
        })
        self.assertFalse(result["isError"])
        self.now = _kst_ts(1) + 86400
        await self.air.tick(self.now)
        main = (await self._call_keeper("host-a", "radio_status", {"channel":"main"}))["structuredContent"]
        self.assertIsNone(main["channel"]["active_host"])
        self.assertNotIn("mic-host-a", {s["binding"] for s in self.store.due_signals(self.now)})
        self.assertTrue(self.air.public_on_air("main")["channel"]["on_schedule"])
