"""A listener request keeps its place until its song airs."""

from __future__ import annotations

import asyncio

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from models import (
    SegmentKind,
    SegmentStatus,
    TrackSource,
)


class ListenerRequests(BroadcastCase):
    async def test_open_channel_cannot_credit_a_listener_for_one_second_of_music(self):
        self.now = _kst_ts(18, 0) - 1
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        sent = await self._call_keeper("host-b", "radio_play", {
            "channel": "cinema", "track_id": self.track["id"], "request_id": request["id"],
        })
        self.assertEqual(sent["structuredContent"].get("code"), "no_airtime", sent)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        self.assertIsNone(self.store.current_segment("cinema"))

    async def test_retired_row_does_not_hide_the_last_live_signoff(self):
        self.now = _kst_ts(18, 0) - 4
        self.store.enqueue_segment(
            channel="cinema", speaker="host-b", kind=SegmentKind.TRACK, duration=185,
            track_id=self.track["id"], title="Yesterday", programme_key="expired", now=self.now,
        )
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        sent = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "track_id": self.track["id"], "request_id": request["id"],
            "text": "Goodnight", "consent": True,
        })
        self.assertFalse(sent["isError"], sent)
        voice = sent["structuredContent"]["voice_segment"]
        self.assertEqual(self.store.current_segment("cinema")["id"], voice["id"])
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")

    async def test_a_queued_goodbye_cannot_hide_another_signoff_between_ticks(self):
        end = _kst_ts(18, 0)
        self.now = end - self.track["seconds"] - 5
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        first = await self.air.speak(actor="host-b", channel="cinema", text="Goodnight", consent=True)
        self.now = end - 5
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], self.now)
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        sent = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "text": "A listener's song", "consent": True,
            "track_id": self.track["id"], "request_id": request["id"],
        })
        self.assertEqual(sent["structuredContent"].get("code"), "no_airtime")
        self.assertIsNone(self.store.get_listener_request(request["id"])["reply_segment_id"])
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["id"], first["voice_segment"]["id"])
        self.assertFalse(self.store.queued_segments("cinema"))

    async def test_late_start_keeps_an_exact_fit_request_available_for_another_show(self):
        self.now = _kst_ts(18, 0) - 2 * self.track["seconds"]
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        booked = await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"],
                                           request_id=request["id"])
        self.now = self.store.current_segment("cinema")["ends_at"] + 0.2
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(booked["track_segment"]["id"])["status"], "cancelled")
        pending = self.store.check_listener_request(request["id"], "cinema", self.track["id"])
        self.assertEqual(pending["status"], "pending")

    async def test_unplayable_request_does_not_block_a_shorter_one_between_ticks(self):
        end = _kst_ts(18, 0)
        self.now = end - 2 * self.track["seconds"]
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        long = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        first = await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"],
                                          request_id=long["id"])
        self.now = self.store.current_segment("cinema")["ends_at"] + 0.2
        short = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="저녁", title="밖으로", seconds=120)
        next_request = self.store.add_listener_request(
            channel="cinema", listener_name="M", query_text="OST", track_id=short["id"], now=self.now,
        )
        result = await self._call_keeper("host-b", "radio_play", {
            "channel": "cinema", "track_id": short["id"], "request_id": next_request["id"],
        })
        self.assertFalse(result["isError"], result)
        self.assertEqual(self.store.get_segment(first["track_segment"]["id"])["status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(long["id"])["status"], "pending")
        self.assertEqual(self.store.get_listener_request(next_request["id"])["status"], "played")
        self.assertEqual(self.store.current_segment("cinema")["track_id"], short["id"])

    async def _shorter_request_after_delayed_turn(self, *, intro):
        self.now = _kst_ts(18, 0) - self.track["seconds"] - (18 if intro else 12)
        for words in ("First line.", "Next line."):
            await self.air.speak(actor="host-b", channel="cinema", text=words, consent=True)

        def request(track):
            return self.store.add_listener_request(
                channel="cinema", listener_name="L", query_text="OST", track_id=track["id"], now=self.now,
            )["id"]

        first = request(self.track)
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"],
                                  request_id=first, intro="The original pick." if intro else None, consent=intro)
        self.now = self.store.current_segment("cinema")["ends_at"] + 0.5
        await self.air.tick()
        old = self.store.queued_segments("cinema")
        self.assertEqual(len(old), 2 if intro else 1)
        short = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="DJ", title="Shorter", seconds=self.track["seconds"] - 1)
        second = request(short)
        result = await self._call_keeper("host-b", "radio_play", {
            "channel": "cinema", "track_id": short["id"], "request_id": second,
            **({"intro": "A shorter pick.", "consent": True} if intro else {}),
        })
        self.assertFalse(result["isError"], result)
        # Admission must not cancel an earlier booking. A skip can still move it forward.
        for row in old:
            self.assertEqual(self.store.get_segment(row["id"])["status"], "queued")
        for _ in range(2 if intro else 1):
            self.assertEqual(self.store.get_listener_request(second)["status"], "pending")
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick()
        for row in old:
            self.assertEqual(self.store.get_segment(row["id"])["status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(first)["status"], "pending")
        self.assertEqual(self.store.get_listener_request(second)["status"], "played")
        self.assertEqual(self.store.current_segment("cinema")["track_id"], short["id"])

    async def test_earlier_request_is_checked_at_its_projected_start(self):
        await self._shorter_request_after_delayed_turn(intro=False)

    async def test_projected_late_request_releases_the_time_for_its_intro_too(self):
        await self._shorter_request_after_delayed_turn(intro=True)

    async def test_listener_song_that_cannot_follow_the_last_track_stays_pending(self):
        self.now = _kst_ts(18, 0) - 5
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        current = self.store.current_segment("cinema")
        self.assertEqual(current["ends_at"], _kst_ts(18, 0))
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        for tool, payload in (("radio_play", {}), ("radio_speak", {"text": "For our listener", "consent": True})):
            sent = await self._call_keeper("host-b", tool, {
                "channel": "cinema", "track_id": self.track["id"], "request_id": request["id"], **payload,
            })
            self.assertEqual(sent["structuredContent"].get("code"), "no_airtime", sent)
            self.assertFalse(self.store.queued_segments("cinema"))
            self.assertEqual(self.store.current_segment("cinema")["id"], current["id"])
            unchanged = self.store.get_listener_request(request["id"])
            self.assertEqual(unchanged["status"], "pending")
            self.assertIsNone(unchanged["reply_segment_id"])

    async def test_requested_song_can_finish_exactly_at_handover_after_live_music(self):
        self.now = _kst_ts(18, 0) - 2 * self.track["seconds"] - 6
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        sent = await self._call_keeper("host-b", "radio_play", {
            "channel": "cinema", "track_id": self.track["id"], "request_id": request["id"],
            "intro": "A listener's choice", "consent": True,
        })
        self.assertFalse(sent["isError"], sent)
        for _ in range(2):
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick(self.now)
        song = self.store.current_segment("cinema")
        self.assertEqual(song["ends_at"], _kst_ts(18, 0))
        self.assertEqual(song["ends_at"] - song["started_at"], self.track["seconds"])
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "played")

    async def test_one_available_second_does_not_mark_a_listener_song_as_played(self):
        self.now = _kst_ts(18, 0) - self.track["seconds"] - 1
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        current = self.store.current_segment("cinema")
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        sent = await self._call_keeper("host-b", "radio_play", {
            "channel": "cinema", "track_id": self.track["id"], "request_id": request["id"],
        })
        self.now = current["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        self.assertEqual(sent["structuredContent"].get("code"), "no_airtime", sent)

    async def test_listener_song_counts_only_current_programme_reservations(self):
        self.now = _kst_ts(18, 0) - 2 * self.track["seconds"]
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        older = await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        args = {"channel": "cinema", "request_id": request["id"], "track_id": self.track["id"]}
        blocked = await self._call_keeper("host-b", "radio_play", args)
        self.assertEqual(blocked["structuredContent"].get("code"), "no_airtime", blocked)
        self.assertIsNone(self.store.get_listener_request(request["id"])["reply_segment_id"])
        self.store.finish_segment(older["track_segment"]["id"], SegmentStatus.CANCELLED, self.now)
        self.store.enqueue_segment(channel="cinema", speaker="host-b", duration=185,
                                   track_id=self.track["id"], kind=SegmentKind.TRACK,
                                   title="Prior programme", programme_key="retired", now=self.now)
        accepted = await self._call_keeper("host-b", "radio_play", args)
        self.assertFalse(accepted["isError"], accepted)
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "played")

    async def test_notice_ignores_retired_reservations_that_end_exactly_at_handover(self):
        self.now = _kst_ts(18, 0) - 8 - self.track["seconds"]
        self._add_breaks()
        await self.air.tick()
        self.store.enqueue_segment(
            channel="cinema", speaker="host-b", duration=self.track["seconds"], track_id=self.track["id"],
            kind=SegmentKind.TRACK, title="Prior programme", programme_key="retired", now=self.now,
        )
        await self.air.speak(actor="host-b", channel="cinema", text="A final word.", consent=True)
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("cinema")["kind"], "voice")

    async def test_missing_introduction_leaves_room_for_another_listener(self):
        self.now = _kst_ts(18, 0) - 8 - 6 - self.track["seconds"]
        self._add_breaks()
        await self.air.tick()

        async def request(track):
            row = self.store.add_listener_request(
                channel="cinema", listener_name="L", query_text=track["title"], track_id=track["id"], now=self.now,
            )
            await self.air.play_track(actor="host-b", channel="cinema", track_id=track["id"],
                                      request_id=row["id"], intro="Our listener's choice.", consent=True)
            return row["id"]

        old = await request(self.track)
        intro, song = self.store.queued_segments("cinema")
        (self.store.audio_dir / intro["audio_file"]).unlink()
        new = await request(self.store.upsert_track(
            track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="DJ", title="Short", seconds=184,
        ))
        self.assertEqual(self.store.get_segment(song["id"])["status"], "queued")
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(old)["status"], "pending")
        self.assertEqual(self.store.get_listener_request(new)["status"], "played")

    async def test_request_can_start_before_tick_retires_a_broken_station_notice(self):
        cutoff = _kst_ts(18, 0)
        self.now = cutoff - self.track["seconds"] - 6
        self._add_breaks()
        await self.air.tick()
        notice = self.store.current_segment("cinema")
        self.assertEqual(notice["kind"], "spot")
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        args = {"channel": "cinema", "request_id": request["id"], "track_id": self.track["id"],
                "intro": "A listener's choice", "consent": True}
        blocked = await self._call_keeper("host-b", "radio_play", args)
        self.assertEqual(blocked["structuredContent"].get("code"), "no_airtime", blocked)
        self.store.db.execute("UPDATE segments SET ends_at=NULL WHERE id=?", (notice["id"],))
        accepted = await self._call_keeper("host-b", "radio_play", args)
        self.assertFalse(accepted["isError"], accepted)
        self.assertEqual(self.store.get_segment(notice["id"])["status"], "failed")
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], cutoff)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "played")

    def _request_wait(self, seconds):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\nrequest_hold_seconds = {seconds}", 1,
        ))
        self.config.reload_strict()

    async def test_request_hold_releases_a_booking_but_keeps_the_host_and_panel_cue(self):
        self.now = _kst_ts(16, 30) - 8
        self._request_wait(90)
        self._with_campaign()
        self.air.prepare_panel = True
        ch = self.config.station.channel("main")
        request = self.store.add_listener_request(channel=ch.id, listener_name="L",
                                                  query_text="Still listening", now=self.now - 89)
        await self.air.tick()
        self.assertEqual(self.air._track_cue(ch, "host-a", self.now, self.now), {"check_requests": True})
        self.assertNotEqual(self.store.current_segment(ch.id)["title"], "Campaign")
        campaign = await self.finish_current()
        self.assertEqual(campaign["title"], "Campaign")
        self.assertEqual(self.store.get_listener_request(request["id"]), request)
        self.assertEqual(self.air.next_break(ch, self.now)["state"], "at_mic")
        self.assertFalse(self.air.next_break(ch, self.now)["request_holds_fill"])
        self.assertEqual(self.air._track_cue(ch, "host-a", self.now, self.now),
                         {"check_requests": True, "prepare_panel": True})

    async def test_request_hold_a_new_request_preempts_the_old_preview(self):
        self.now = _kst_ts(16, 30) - 8
        self._request_wait(90)
        self._with_campaign()
        st = self.config.station
        ch = st.channel("main")
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Earlier", now=self.now - 91)
        await self.air.tick()
        self.assertEqual(self.air.breaks.upcoming[ch.id].clip.title, "Campaign")
        current = self.store.current_segment(ch.id)
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="New", now=self.now)
        self.assertIsNone(self.air.next_station_voice(ch, st, self.now, current))
        await self.finish_current()
        self.assertIsNone(self.store.last_station_slot(ch.id))
        self.assertEqual(self.store.count_pending_requests(ch.id), 2)

    async def test_request_hold_keeps_a_queued_reply_until_it_airs(self):
        self._request_wait(90)
        ch = self.config.station.channel("main")
        stale = self.store.add_listener_request(channel=ch.id, listener_name="L2",
                                                query_text="Another old note", now=self.now - 200)
        request = self.store.add_listener_request(channel=ch.id, listener_name="L",
                                                  query_text="Earlier", now=self.now - 91)
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        reply = await self.air.speak(actor="host-a", consent=True, text="Checking that version.",
                                     request_id=request["id"])
        self.assertTrue(self.air.listener_has_priority(ch, self.now, for_fill=True))
        snapshot = self.air.next_break(ch, self.now)
        self.assertEqual(reply["next_break"], snapshot)
        self.assertTrue(snapshot["request_holds_fill"])
        self.assertEqual(snapshot["state"], "ready")
        self.assertEqual(self.store.get_listener_request(stale["id"]), stale)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        self.assertEqual((await self.finish_current())["text"], "Checking that version.")

    async def test_request_hold_expires_at_the_cut_and_keeps_the_check_request_cue(self):
        self.now = _kst_ts(16, 30)
        self._request_wait(90)
        await self.air.tick(self.now - 1)
        self._with_campaign()
        self.air.prepare_panel = True
        ch = self.config.station.channel("main")
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Earlier", now=self.now - 90)
        self.assertTrue(self.air.listener_has_priority(ch, self.now - .01, for_fill=True))
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertEqual(self.air.next_break(ch, self.now - .01)["state"], "listener_request")
        self.assertEqual(self.air.next_break(ch, self.now)["state"], "at_mic")
        self.assertEqual(self.air._track_cue(ch, "host-a", self.now, self.now),
                         {"check_requests": True, "prepare_panel": True})
        await self.air.tick()
        self.assertEqual(self.store.current_segment(ch.id)["title"], "Campaign")

    async def test_request_hold_carryover_recording_owns_the_cut(self):
        self.now = _kst_ts(16, 30) - 8
        self._with_campaign()
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        request = self.store.add_listener_request(channel=ch.id, listener_name="L",
                                                  query_text="Last show", now=start - 1)
        await self.air.tick()
        self.assertEqual(self.air.breaks.upcoming[ch.id].clip.title, "Campaign")
        synthesize = self.voice.synthesize

        async def during_speech(*args, **kwargs):
            await self.finish_current()
            self.assertIsNone(self.store.last_station_slot(ch.id))
            return await synthesize(*args, **kwargs)

        self.voice.synthesize = during_speech
        result = await self.air.speak(actor="host-a", consent=True, text="About that song.",
                                      request_id=request["id"])
        self.assertEqual((await self.finish_current())["id"], result["voice_segment"]["id"])

    async def test_request_hold_carryover_recording_holds_both_priority_checks(self):
        self._request_wait(90)
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        request = self.store.add_listener_request(channel=ch.id, listener_name="L",
                                                  query_text="Last show", now=start - 1)
        self.assertFalse(self.air.listener_has_priority(ch, self.now))
        synthesize = self.voice.synthesize

        async def during_speech(*args, **kwargs):
            self.assertTrue(self.air.listener_has_priority(ch, self.now, for_fill=True))
            self.assertTrue(self.air.listener_has_priority(ch, self.now))
            return await synthesize(*args, **kwargs)

        self.voice.synthesize = during_speech
        await self.air.speak(actor="host-a", consent=True, text="A reply.", request_id=request["id"])

    async def test_request_hold_protects_a_live_answer_at_the_cut_during_synthesis(self):
        self.now = _kst_ts(16, 30) - 8
        self._request_wait(90)
        self._with_campaign()
        await self.air.tick()
        self.now += 5
        request = self.store.add_listener_request(channel="main", listener_name="L",
                                                  query_text="At the desk", now=self.now - 89)
        synthesize = self.voice.synthesize

        async def during_speech(*args, **kwargs):
            await self.finish_current()
            self.assertIsNone(self.store.last_station_slot("main"))
            return await synthesize(*args, **kwargs)

        self.voice.synthesize = during_speech
        result = await self.air.speak(actor="host-a", consent=True, text="Let's talk about it.",
                                      request_id=request["id"])
        self.assertEqual((await self.finish_current())["id"], result["voice_segment"]["id"])

    async def test_request_hold_releases_the_booth_when_live_synthesis_is_cancelled(self):
        self._request_wait(90)
        self._add_breaks()
        await self.air.tick()
        request = self.store.add_listener_request(channel="main", listener_name="L",
                                                  query_text="At the desk", now=self.now - 98)
        ch = self.config.station.channel("main")
        started = asyncio.Event()

        async def during_speech(*args, **kwargs):
            started.set()
            await asyncio.Future()

        self.voice.synthesize = during_speech
        task = asyncio.create_task(self.air.speak(actor="host-a", consent=True, text="Let's talk about it.",
                                                  request_id=request["id"]))
        try:
            await asyncio.wait_for(started.wait(), 5)
            self.assertTrue(self.air.listener_has_priority(ch, self.now, for_fill=True))
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")

    def test_a_request_at_the_programme_start_belongs_to_the_programme(self):
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Prior", now=start - 1)
        self.assertFalse(self.air.listener_has_priority(ch, start + 60, for_fill=True))
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Handover", now=start)
        self.assertTrue(self.air.listener_has_priority(ch, start + 60, for_fill=True))

    def test_an_expired_request_frees_only_the_fill_of_a_scheduled_programme(self):
        from dataclasses import replace
        ch = self.config.station.channel("main")
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Long ago", now=self.now - 900)
        self.assertTrue(self.air.listener_has_priority(replace(ch, shows=()), self.now, for_fill=True))
        self.assertTrue(self.air.listener_has_priority(ch, self.now))
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))

    async def test_carryover_stays_in_the_inbox_while_the_new_show_airs_a_campaign(self):
        self.now = _kst_ts(16, 30) - 8
        self._with_campaign()
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        old = self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Yesterday",
                                              now=start - 1)
        self.store.add_listener_request(channel="cinema", listener_name="L", query_text="Other channel", now=start)
        await self.air.tick(self.now)
        planned = self.air.breaks.upcoming[ch.id]
        self.assertEqual(planned.clip.title, "Campaign")
        self.now = self.store.current_segment(ch.id)["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment(ch.id)["id"], planned.segment_id)
        self.assertEqual(self.store.get_listener_request(old["id"]), old)
        self.assertEqual(self.store.count_pending_requests(ch.id), 1)
        cue = self.air.next_break(ch, self.now)
        self.assertFalse(cue["request_holds_fill"])
        self.assertEqual(cue["state"], "at_mic")

    async def test_carryover_does_not_hide_a_new_request(self):
        self.now = _kst_ts(16, 30) - 8
        self._with_campaign()
        st = self.config.station
        ch = st.channel("main")
        _, start, _ = ch.current_show(self.now, st.tz())
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Prior", now=start - 1)
        await self.air.tick(self.now)
        current = self.store.current_segment("main")
        self.assertEqual(self.air.breaks.upcoming[ch.id].clip.title, "Campaign")
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Fresh", now=self.now)
        self.assertIsNone(self.air.next_station_voice(ch, st, self.now, current))
        self.now = current["ends_at"]
        await self.air.tick(self.now)
        self.assertIsNone(self.store.last_station_slot(ch.id))
        self.assertEqual(self.store.count_pending_requests(ch.id), 2)

    async def test_carryover_keeps_its_place_when_a_reply_is_queued(self):
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        earlier = self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Prior", now=start - 1)
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        self.assertFalse(self.air.listener_has_priority(ch, self.now))
        await self.air.speak(actor="host-a", text="This one came in last night.", consent=True,
                             request_id=earlier["id"])
        self.assertEqual(self.store.count_pending_requests(ch.id), 0)
        self.assertTrue(self.air.listener_has_priority(ch, self.now))

    def test_carryover_keeps_priority_without_a_scheduled_handover(self):
        from dataclasses import replace
        ch = replace(self.config.station.channel("main"), shows=())
        self.store.add_listener_request(channel=ch.id, listener_name="L", query_text="Overnight", now=self.now - 86400)
        self.assertTrue(self.air.listener_has_priority(ch, self.now))
