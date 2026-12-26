"""What waits to be played: revisions, introductions and work that outlived its slot."""

from __future__ import annotations

import asyncio
import json
import os
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import AirEngine
from models import (
    ControlCommand,
    ReplyDecision,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    TrackSource,
)
from station_breaks import load_breaks
from worker import RadioWorker


class Queue(BroadcastCase):
    def test_playout_page_has_its_own_track_data_after_the_programme_filter(self):
        ch = self.config.station.channel("main")
        for _ in range(101):
            self.store.enqueue_segment(channel=ch.id, kind=SegmentKind.TRACK, speaker="host-b", duration=5,
                                       track_id=self.track["id"], programme_key="prior", now=self.now)
        songs = [self.store.enqueue_segment(channel=ch.id, kind=SegmentKind.TRACK, speaker="host-a", duration=5,
                                            track_id=self.track["id"], now=self.now) for _ in range(3)]
        inserted = self.store.db.total_changes
        page = self.air.queued_air(ch, self.now, limit=2, offset=1)
        self.assertEqual(page, songs[1:])
        page[0]["track"]["title"] = "edited locally"
        self.assertEqual(page[1]["track"], self.track)
        self.assertEqual(self.store.db.total_changes, inserted)

    async def test_status_can_inspect_later_queue_entries_without_writing(self):
        # Stale items still participate in the revision, not in visible offsets.
        for i in range(101):
            self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, text="old", duration=5,
                                       speaker="host-b", programme_key="prior", now=self.now - i)
        rows = [self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, text=str(i), duration=5, now=self.now + i,
        ) for i in range(11)]
        before = self.store.db.total_changes
        first = (await self._call_keeper("host-a", "radio_status", {"channel": "main"}))["structuredContent"]
        self.assertEqual(first["channel"]["queued_count"], 11)
        self.assertEqual(next(c["queued_count"] for c in first["channels"] if c["id"] == "main"), 11)
        page = first["channel"]["next_queue_offset"]
        second = (await self._call_keeper("host-a", "radio_status", {
            "channel": "main", "queue_offset": page,
        }))["structuredContent"]
        self.assertEqual(first["queue_revision"], second["queue_revision"])
        self.assertEqual([item["id"] for item in first["channel"]["queued"] + second["channel"]["queued"]],
                         [item["id"] for item in rows])
        self.assertIsNone(second["channel"]["next_queue_offset"])
        self.assertEqual(before, self.store.db.total_changes)
        self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, text="last", duration=5, now=self.now+12)
        self.assertNotEqual(first["queue_revision"], self.air.queue_revision("host-a", "main", self.now))

    async def test_replacement_requires_a_fresh_queue_decision_and_does_not_duplicate(self):
        async def status():
            result = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            self.assertFalse(result["isError"], result)
            return result["structuredContent"]["queue_revision"]

        old = await status()
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)
        fresh = await status()
        self.assertNotEqual(old, fresh)
        self.assertNotEqual(fresh, self.air.queue_revision("host-b", "main", self.now))
        self.assertNotEqual(fresh, self.air.queue_revision("host-a", "cinema", self.now))
        args = {"channel": "main", "track_id": self.track["id"]}
        for tool, request in (
            ("radio_search", {"query": "Cinema", "source": "catalog"}),
            ("radio_play", args),
            ("radio_speak", {**args, "text": "Now playing", "consent": True}),
        ):
            refused = await self._call_keeper("host-a", tool, {**request, "queue_revision": old})
            self.assertEqual(refused["structuredContent"]["code"], "queue_changed")
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.current_segment("main"))
        request = {**args, "queue_revision": fresh}
        sent = await self._call_keeper("host-a", "radio_play", request)
        self.assertFalse(sent["isError"], sent)
        repeat = await self._call_keeper("host-a", "radio_play", request)
        self.assertEqual(repeat["structuredContent"]["code"], "queue_changed")
        self.assertEqual(self.store.current_segment("main")["track_id"], self.track["id"])
        self.assertEqual(self.store.queued_segments("main"), [])

    async def test_queue_change_during_synthesis_does_not_commit_an_obsolete_intro(self):
        revision = self.air.queue_revision("host-a", "main", self.now)
        self.voice.on_before_finish = lambda: self.store.enqueue_segment(
            channel="main", kind=SegmentKind.SPOT, title="Station", duration=12, now=self.now)
        result = await self._call_keeper("host-a", "radio_play", {
            "channel": "main", "track_id": self.track["id"], "queue_revision": revision,
            "intro": "Now playing", "consent": True,
        })
        self.assertEqual(result["structuredContent"]["code"], "queue_changed")
        self.assertEqual([item["title"] for item in self.store.queued_segments("main")], ["Station"])
        self.assertEqual(list(self.store.audio_dir.glob("fake_*")), [])

    async def test_fresh_queue_revisions_keep_intros_next_to_tracks_across_pages_and_playout(self):
        current = self._station_track("First track")
        self.store.upsert_track(
            track_id="apple:123456789", source=TrackSource.APPLE_MUSIC, artist="B", title="Other", seconds=130,
        )
        expected = []
        for i in range(6):
            revision = self.air.queue_revision("host-a", "main", self.now)
            result = await self.air.play_track(
                actor="host-a", channel="main", consent=True,
                track_id=self.track["id"] if i % 2 == 0 else "apple:123456789",
                intro="{previous_song}에 이어 {song}" if not i else "이어서 {song}",
                queue_revision=revision,
            )
            expected.extend([result["voice_segment"]["id"], result["track_segment"]["id"]])
            self.now += 0.0005

        visible = []
        offset = 0
        while offset is not None:
            status = await self._call_keeper("host-a", "radio_status", {"channel": "main", "queue_offset": offset})
            page = status["structuredContent"]["channel"]
            visible.extend(item["id"] for item in page["queued"])
            offset = page["next_queue_offset"]
        self.assertEqual(visible, expected)

        for wanted in expected:
            self.now = current["ends_at"] + 0.01
            await self.air.tick()
            current = self.store.current_segment("main")
            self.assertEqual(current["id"], wanted)

    async def test_back_announcement_uses_the_last_aired_recording_on_this_channel(self):
        first = self._station_track("Host choice")
        self.store.finish_segment(first["id"], now=self.now + 180)
        self.now += 180
        self._station_track("Station choice [Audio]")
        self._station_track("Another show", "cinema")
        intro = await self.air.play_track(
            actor="host-a", channel="main", track_id=self.track["id"],
            intro="방금 {previous_song}, 다음은 {song}입니다.", consent=True,
        )
        self.assertEqual(self.voice.calls, [(
            "host-a", "방금 Station choice Audio, 다음은 Ennio Morricone - Cinema Paradiso Official Audio입니다.",
        )])
        self.assertEqual(intro["track_segment"]["track"]["id"], self.track["id"])
        with self.assertRaisesRegex(ValueError, "previous_song"):
            await self.air.speak(actor="host-a", text="방금 {previous_song}이었습니다.", consent=True)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_previous_song_uses_the_live_clock_even_before_the_next_tick(self):
        segment = self._station_track("Over")
        self.now = segment["ends_at"]
        with self.assertRaisesRegex(ValueError, "previous_song"):
            await self.air.speak(actor="host-a", text="We heard {previous_song}", consent=True)
        self.assertFalse(self.voice.calls)
        self.assertEqual(self.store.queued_segments("main"), [])

    async def test_previous_song_expires_during_synthesis_without_a_tick(self):
        segment = self._station_track("Almost over")
        self.now = segment["ends_at"] - 0.1
        self.voice.on_before_finish = lambda: setattr(self, "now", segment["ends_at"])
        with self.assertRaisesRegex(ValueError, "previous_song"):
            await self.air.speak(actor="host-a", text="We heard {previous_song}", consent=True)
        self.assertEqual(self.store.queued_segments("main"), [])
        self.assertFalse(list(self.store.audio_dir.glob("*.mp3")))

    async def test_intervening_auto_track_during_synthesis_discards_the_stale_recording(self):
        first = self._station_track("Host choice")
        def auto_dj():
            self.store.finish_segment(first["id"], now=self.now + 180)
            self.now += 180
            self._station_track("Station choice")
        self.voice.on_before_finish = auto_dj
        with self.assertRaisesRegex(ValueError, "previous_song"):
            await self.air.speak(
                actor="host-a", text="방금 {previous_song}, 다음은 {song}입니다.",
                track_id=self.track["id"], consent=True,
            )
        self.assertEqual(self.store.queued_segments("main"), [])
        self.assertEqual(self.store.current_segment("main")["title"], "Station choice")
        self.assertEqual(list(self.store.audio_dir.glob("*.mp3")), [])

    async def test_track_labels_use_the_final_speech_budget(self):
        title = "가" * 120
        nxt = self.store.upsert_track(
            track_id="B" * 11, source=TrackSource.YOUTUBE, artist="Singer", title=title, seconds=130,
        )
        self._station_track(f"Live - {title}")
        words = "방금 {previous_song}, 이어서 {song}입니다."
        with self.assertRaisesRegex(ValueError, "Shorten spoken text"):
            await self.air.speak(
                actor="host-a", channel="main", text=words + "요" * 350, track_id=nxt["id"], consent=True,
            )
        await self.air.speak(actor="host-a", channel="main", text=words, track_id=nxt["id"], consent=True)
        self.assertEqual(self.voice.calls, [("host-a", f"방금 Live - {title}, 이어서 Singer - {title}입니다.")])

    async def test_track_changed_during_host_or_standby_synthesis_is_not_queued(self):
        for standby in (False, True):
            with self.subTest(standby=standby):
                def replace_track():
                    self.store.upsert_track(
                        track_id=self.track["id"], source=TrackSource.YOUTUBE,
                        artist="Other", title="New recording" if standby else "Different mix", seconds=184,
                    )
                self.voice.on_before_finish = replace_track
                args = dict(text="다음은 {song}입니다.", track_id=self.track["id"], consent=True)
                if standby:
                    _, start, _ = self.config.station.channel("main").current_show(self.now, self.config.station.tz())
                    offer = self.store.create_standby_offer(
                        channel="main", slot_start=start, primary_host="host-a",
                        programme_key=self.air._programme_key(self.config.station.channel("main"), self.now),
                        relief_host="guest-c", expires_at=self.now + 120, now=self.now,
                    )
                with self.assertRaisesRegex(ValueError, "recording"):
                    if standby:
                        await self.air.standby_reply(
                            actor="guest-c", offer_id=offer["id"], decision=ReplyDecision.ACCEPT, **args,
                        )
                    else:
                        await self.air.speak(actor="host-a", **args)
                if standby:
                    self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
                self.assertEqual(self.store.queued_segments("main"), [])
                self.assertIsNone(self.store.current_segment("main"))
                self.assertEqual(list(self.store.audio_dir.glob("*.mp3")), [])

    async def test_refresh_cannot_retarget_a_local_recording_while_queued_or_playing(self):
        def register(name):
            return self.store.upsert_track(
                track_id="local:" + "a" * 64, source=TrackSource.LOCAL, artist="Band",
                title=name, local_path=f"{name}.mp3", seconds=180 if name == "Live" else 240,
            )
        track = register("Live")
        intro = await self.air.speak(
            actor="host-a", text="이어서 {song}입니다.", track_id=track["id"], consent=True,
        )
        key = intro["track_segment"]["id"]
        self.assertEqual(register("Cover"), track)
        self.now += 6
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], key)
        self.assertEqual(register("Cover"), track)
        self.assertEqual(self.store.get_segment(key)["track"]["local_path"], "Live.mp3")
        self.store.finish_segment(key, now=self.now + 180)
        self.assertEqual(register("Cover")["title"], "Cover")

    async def test_panel_reply_starts_immediately_when_the_question_just_finished(self):
        ask = await self.air.speak(actor="host-a", text="A question", ask_guest="guest-c", consent=True)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.panel_reply(actor="guest-c", ask_id=ask["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.ACCEPT, text="An answer", consent=True)
        self.assertEqual(self.store.current_segment("main")["speaker"], "guest-c")

    async def test_station_retires_a_busy_panelist_from_the_queue_during_music(self):
        takeover = _kst_ts(16, 0)
        self.now = takeover - 80
        ask = await self.air.speak(actor="host-a", text="Your pick?", ask_guest="host-b", consent=True,
                                   track_id=self.track["id"])
        self.now += 6
        await self.air.tick(self.now)
        song = self.store.current_segment("main")
        self.assertEqual(song["kind"], SegmentKind.TRACK)
        await self.air.panel_reply(actor="host-b", ask_id=ask["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.ACCEPT, text="My pick", consent=True)
        reply, = self.store.queued_segments("main")
        self.now = takeover
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["id"], song["id"])
        self.assertEqual(self.store.get_segment(reply["id"])["status"], "cancelled")
        self.assertTrue(any(json.loads(s["payload_json"]).get("reason") == "pre_break"
                            and s["binding"] == "mic-host-a" for s in self.store.due_signals(self.now)))

    async def test_queue_cleanup_includes_work_beyond_the_public_page(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        song = self.store.current_segment("main")
        with self.store.transaction():
            for _ in range(100):
                self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=30,
                                           speaker="host-a", programme_key=song["programme_key"], now=self.now)
            stale = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=5, is_panel=True,
                                               speaker="host-b", programme_key=song["programme_key"], now=self.now)
            tail = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=5,
                                              speaker="host-a", programme_key=song["programme_key"], now=self.now)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["id"], song["id"])
        self.assertEqual(self.store.get_segment(stale["id"])["status"], "cancelled")
        self.assertEqual(self.store.get_segment(tail["id"])["status"], "queued")
        self.assertEqual(self.store.count_segments(SegmentStatus.QUEUED, "main"), 101)

    async def test_guest_reply_queued_when_the_guest_becomes_a_host_is_never_broadcast(self):
        self.now = _kst_ts(16, 0) - 4
        original = await self.air.speak(actor="host-a", text="A question", ask_guest="host-b", consent=True)
        await self.air.panel_reply(actor="host-b", ask_id=original["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.ACCEPT, text="My answer", consent=True)
        reply, = self.store.queued_segments("main")
        revision = self.air.queue_revision("host-a", "main", self.now)
        self.now += 4
        self.assertNotEqual(self.air.queue_revision("host-a", "main", self.now), revision)
        self.now += 2
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(reply["id"])["status"], "cancelled")
        if fallback := self.store.current_segment("main"):
            self.assertEqual(fallback["speaker"], "station")
            self.assertFalse(fallback["is_panel"])
        self.assertEqual(self.air.active_shift("host-b", self.now)["channel"], "cinema")

    async def test_missing_current_intro_never_releases_its_song_on_restart(self):
        await self.air.speak(actor="host-a", text="The next record", track_id=self.track["id"], consent=True)
        intro = self.store.current_segment("main")
        song, = self.store.queued_segments("main")
        (self.store.audio_dir / intro["audio_file"]).unlink()
        self.now += 1
        self.assertIsNone(self.air.current_air(self.config.station.channel("main"), self.now))
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.air.reconcile_on_boot()
        self.now = intro["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(intro["id"])["status"], "failed")
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")
        self.assertIsNone(self.store.get_segment(song["id"])["started_at"])

    async def test_lost_queued_question_is_never_counted_as_an_appearance(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        invite = await self.air.speak(actor="host-a", text="What do you hear?", consent=True, ask_guest="guest-c")
        question, = self.store.queued_segments("main")
        (self.store.audio_dir / question["audio_file"]).unlink()
        await self.finish_current()
        self.assertEqual(self.store.get_segment(question["id"])["status"], "failed")
        self.assertEqual(self.store.get_panel_ask(invite["panel_ask"]["ask_id"])["state"], "withdrawn")
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_ASK for s in self.store.due_signals(self.now)))
        self.assertEqual(self.air.active_shift("host-a", self.now)["breaks_delivered"], 0)

    async def test_missing_speech_does_not_generate_a_fake_break_or_voice(self):
        await self.air.tick(self.now)
        with patch.object(self.voice, "synthesize", return_value=(None, 6.0)):
            with self.assertRaisesRegex(ValueError, "synthesis unavailable"):
                await self.air.speak(actor="host-a", text="No voice", consent=True, track_id=self.track["id"])
        self.assertEqual(self.air.active_shift("host-a", self.now)["breaks_delivered"], 0)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertFalse(self.store.queued_segments("main"))

    async def test_an_already_reserved_or_mismatched_request_is_refused_before_tts(self):
        other = self.store.upsert_track(
            track_id="M7lc1UVf-VE", source=TrackSource.YOUTUBE, artist="Other", title="Other track",
            seconds=169, channel="Another Channel", added_by="host-b",
        )
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        args = {"request_id": req["id"], "track_id": self.track["id"]}
        mismatch = await self._call_keeper("host-b", "radio_play", {**args, "track_id": other["id"]})
        self.assertTrue(mismatch["isError"])
        self.assertIsNone(self.store.current_segment("cinema"))
        await self.air.speak(actor="host-b", text="Before the request", consent=True)
        self.assertFalse((await self._call_keeper("host-b", "radio_play", args))["isError"])
        queue, = self.store.queued_segments("cinema")
        listed = await self._call_keeper("host-b", "radio_requests", {"channel": "cinema"})
        self.assertEqual(listed["structuredContent"]["requests"][0]["queued_segment_id"], queue["id"])
        self.assertEqual(self.store.count_pending_requests("cinema"), 0)
        for call in (args, {**args, "intro": "Again", "consent": True}):
            duplicate = await self._call_keeper("host-b", "radio_play", call)
            self.assertTrue(duplicate["isError"])
            self.assertEqual(duplicate["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"],
                             "proven_pre_effect")
        self.assertEqual(len(self.voice.calls), 1)
        self.store.cancel_queued("cinema")
        self.assertEqual(self.store.count_pending_requests("cinema"), 1)

    async def test_new_roster_first_line_survives_reconciliation_before_next_tick(self):
        self._add_substitute()
        await self.air.tick(self.now)
        self.cfg_path.write_text(self.cfg_path.read_text().replace('host = "host-b"', 'host = "guest-c"'))
        self.config.reload_strict()
        await self.air.speak(actor="guest-c", text="Opening line", consent=True)
        self.assertEqual(self.store.current_segment("cinema")["speaker"], "guest-c")

    async def test_migrated_queue_does_not_bypass_a_release(self):
        await self.air.tick(self.now)
        row = self.air.active_shift("host-b", self.now)
        legacy = self.store.enqueue_segment(
            channel="cinema", kind=SegmentKind.VOICE, speaker="host-b", duration=12, now=self.now,
        )
        await self._call_op("radio_shifts", {"action": "release", "shift_id": row["id"]})
        self.air.reconcile_on_boot(self.now)
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(legacy["id"])["status"], "cancelled")

    async def test_library_and_recently_aired_cache_survive_seven_day_retirement(self):
        self._add_breaks()
        for name in ("old.mp3", "reused.mp3", "station-original.mp3"):
            file = self.store.audio_dir / name
            file.write_bytes(b"ID3EXAMPLE")
            os.utime(file, (1, 1))
        for name, age in (("old.mp3", 8), ("reused.mp3", 6)):
            at = self.now - age * 86400
            row = self.store.enqueue_segment(
                channel="main", kind=SegmentKind.VOICE, speaker="host-a", duration=10,
                text="Archive words", audio_file=name, now=at,
            )
            self.store.start_segment(row["id"], at)
            self.store.finish_segment(row["id"], now=at + 10)
        removed = self.store.retire_expired_audio(now=self.now, library=self.air.breaks.library)
        self.assertEqual(removed, 1)
        self.assertFalse((self.store.audio_dir / "old.mp3").exists())
        self.assertTrue((self.store.audio_dir / "reused.mp3").exists())
        self.assertTrue((self.store.audio_dir / "station-original.mp3").exists())
        self.assertEqual(len([r for r in self.store.recent_segments() if r["text"] == "Archive words"]), 2)

    async def test_breaks_require_the_declared_master_and_station_notice(self):
        import hashlib
        clips = []
        folder = self.data_dir / "station-breaks"
        folder.mkdir(mode=0o700)
        for title, offset in (("First", None), ("Second", 5)):
            raw = b"ID3" + title.encode()
            digest = hashlib.sha256(raw).hexdigest()
            clips.append(dict(sha256=digest, title=title, notice="Station announcement",
                              seconds=12, music_after=offset))
            source = folder / (digest + ".mp3")
            source.write_bytes(raw)
        manifest = self.data_dir / "station-breaks.json"
        manifest.write_text(json.dumps(dict(version=1, clips=clips)))
        with patch("station_breaks.probe_audio_duration", return_value=12) as probe:
            loaded = load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())
            self.assertEqual(len(loaded.library), 2)
            probe.return_value = 3
            with self.assertRaisesRegex(ValueError, "duration"):
                load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())
            probe.return_value = 12
            for name in loaded.library:
                (self.store.audio_dir / name).unlink()
            self.assertTrue(loaded.ready())
            target = self.store.audio_dir / loaded.music[0].filename
            target.write_bytes(b"corrupt")
            self.assertTrue(loaded.ready())
            self.assertEqual(target.read_bytes(), raw)
            target.unlink()
            source.write_bytes(b"other file")
            self.assertFalse(loaded.ready())
            with self.assertRaisesRegex(ValueError, "differs"):
                load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())

    async def test_clock_waits_only_until_the_first_channel_needs_a_cut(self):
        from worker import air_loop
        await self.air.speak(actor="host-a", text="First", consent=True)
        self.now += 5.95
        await self.air.speak(actor="host-b", text="Second", consent=True)
        await self.air.speak(actor="host-a", text="Follow up", consent=True)
        waits = []

        async def advance(delay):
            if waits:
                raise asyncio.CancelledError()
            waits.append(delay)
            self.now += delay

        with patch("worker.asyncio.sleep", side_effect=advance):
            with self.assertRaises(asyncio.CancelledError):
                await air_loop(self.air)
        self.assertAlmostEqual(waits[0], .05, places=5)
        self.assertEqual(self.store.current_segment("main")["text"], "Follow up")
        self.assertEqual(self.store.current_segment("cinema")["text"], "Second")

    async def test_pausing_a_station_intro_does_not_create_an_unheard_playlist_entry(self):
        self._add_breaks()
        await self.air.tick(self.now)
        self.now += 8
        await self.air.tick(self.now)
        self.assertEqual(self.air.public_on_air("main")["playing"]["music_after"], 6)
        self.now += 1
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.now += 12
        for cid in ("main", "cinema"):
            self.assertFalse(self.store.playlist(cid, now=self.now))
            self.assertIsNone(self.store.current_segment(cid))
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual(self.store.current_segment("main")["text"], "Station notice begins")
        self.now += 8
        await self.air.tick(self.now)
        self.now += 8
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        song, = self.store.playlist("main", now=self.now)
        self.assertEqual(song["duration"], 2)
        self.assertEqual(self.store.previous_show_handover("main", self.now)["last_track"], song["title"])

    async def test_paused_intro_cannot_authorize_song_and_old_continuous_queue_retires(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.config.reload_strict()
        await self.air.speak(actor="host-a", text="Listen to this", track_id=self.track["id"], consent=True)
        self.now += 0.1
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.now += 8
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertFalse(self.store.playlist("main", now=self.now))
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.speak(actor="host-a", text="A line for tonight only", consent=True)
        seg, = self.store.queued_segments()
        path = self.store.audio_dir / seg["audio_file"]
        os.utime(path, (self.now, self.now))
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.now += 8 * 86400
        await self.air.tick(self.now)
        self.assertFalse(path.exists())
        self.assertFalse(self.store.queued_segments())
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual(self.store.get_segment(seg["id"])["status"], "cancelled")

    async def test_paused_station_still_retires_old_speech_without_playing_or_waking(self):
        self._add_breaks()
        await self.air.speak(actor="host-a", text="A closing thought", consent=True)
        seg = self.store.current_segment("main")
        path = self.store.audio_dir / seg["audio_file"]
        os.utime(path, (self.now, self.now))
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        prior = self.store.due_signals(self.now)
        self.now += 8 * 86400
        await self.air.tick(self.now)
        self.assertFalse(path.exists())
        self.assertFalse(self.store.playing_segments())
        self.assertEqual(self.store.get_segment(seg["id"])["text"], "A closing thought")
        self.assertEqual(prior, self.store.due_signals(self.now))
        self.assertTrue(self.air.breaks.ready())

    async def test_missing_introduction_returns_request_to_host_and_plays_station_notice(self):
        self._add_breaks()
        await self.air.tick(self.now)
        req = self.store.add_listener_request(
            channel="main", listener_name="L", query_text="Theme", track_id=self.track["id"], now=self.now,
        )
        await self.air.speak(actor="host-a", text="Listen for the opening notes", consent=True,
                             track_id=self.track["id"], request_id=req["id"])
        intro, song = self.store.queued_segments("main")
        (self.store.audio_dir / intro["audio_file"]).unlink()
        self.now += 8
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(intro["id"])["status"], "failed")
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")
        self.assertEqual(self.store.count_pending_requests("main"), 1)
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        self.assertEqual(self.air.active_shift("host-a", self.now)["breaks_delivered"], 0)

    async def test_voice_stamp_detects_in_place_size_change_with_same_mtime(self):
        import hashlib
        from voice import voice_stamp

        folder = self.data_dir / "station-breaks"
        folder.mkdir(mode=0o700)
        raw_short = b"ID3-SHORT-NOTICE"
        raw_music = b"ID3-MUSIC-ORIGINAL-PAYLOAD"
        clips = []
        for title, offset, raw in (("Short", None, raw_short), ("Music", 5, raw_music)):
            digest = hashlib.sha256(raw).hexdigest()
            clips.append(dict(sha256=digest, title=title, notice="Station announcement",
                              seconds=12, music_after=offset))
            (folder / (digest + ".mp3")).write_bytes(raw)
        (self.data_dir / "station-breaks.json").write_text(json.dumps(dict(version=1, clips=clips)))
        with patch("station_breaks.probe_audio_duration", return_value=12):
            loaded = load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())
        target = self.store.audio_dir / loaded.music[0].filename
        before_stat = os.lstat(target)
        before_stamp = voice_stamp(self.store.audio_dir, target.name)
        self.assertEqual(before_stamp[-1], before_stat.st_size)
        # In-place truncation preserving st_ino and restoring exact coarse mtime_ns.
        with open(target, "wb") as handle:
            handle.write(b"ID3X")
        os.utime(target, ns=(before_stat.st_atime_ns, before_stat.st_mtime_ns))
        after_stamp = voice_stamp(self.store.audio_dir, target.name)
        self.assertNotEqual(before_stamp, after_stamp)
        self.assertTrue(loaded.available(target.name))
        self.assertEqual(target.read_bytes(), raw_music)

    async def test_reboot_without_the_reel_keeps_station_policy_and_can_identify_itself(self):
        self._add_breaks()
        await self.air.tick(self.now)
        for _ in range(2):
            playing = self.store.current_segment("main")
            self.assertEqual(playing["kind"], "spot")
            self.now = playing["ends_at"]
            if not self.store.music_offset(playing):
                await self.air.tick(self.now)
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.air.reconcile_on_boot()
        self.assertTrue(self.air.uses_station_breaks)
        await self.air.tick(self.now)
        self.assertIsNone(self.store.current_segment("main"))
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)
        revision = self.air.queue_revision("host-a", "main", self.now)
        self.now += self.config.station.idle_spot_delay_seconds
        await self.air.tick(self.now)
        await self.air._standby["main"].pending
        await self.air.tick(self.now)
        item = self.store.current_segment("main")
        self.assertEqual(item["kind"], "spot")
        self.assertEqual(item["text"], self.config.station.name)
        result = await self._call_keeper("host-a", "radio_search", {
            "query": "Cinema", "channel": "main", "source": "catalog", "queue_revision": revision,
        })
        self.assertFalse(result["isError"], result)
        self.assertGreater(result["structuredContent"]["count"], 0)
