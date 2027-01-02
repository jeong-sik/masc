"""Follow listener receipts and replay public recordings through the receiver."""
from __future__ import annotations

import asyncio
import base64
from contextlib import closing
from datetime import datetime
import json
import math
import sqlite3
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_receiver_version as receiver
from audio_files import MAX_VOICE_BYTES
from models import NewsroomKind, NewsroomStatus, SegmentKind, SegmentStatus, ShiftStatus, TrackSource, programme_identity
from stdio_decider import ExchangeFailure, StdioLineProcess, exchange_line

ORIGIN = "https://radio.example"
ADDRESS = {"Host": "radio.example"}
HEADERS = {**ADDRESS, "Origin": ORIGIN}
STATUS = "/request/status"
SUBMISSION = "a" * 32
PROGRAMME = "b" * 64
SOUND = "reply_001.mp3"
RECORDING = b"ID3reply"
QUERY = "My song"
MORNING = datetime.fromisoformat("2026-12-14T10:00:00+09:00")


@unittest.skipIf(receiver.TestClient is None, "aiohttp required")
class WaitingForSettings(receiver.StationCase):
    initial_station = None

    async def test_first_boot_takes_listener_posts_without_opening_the_microphone(self) -> None:
        await self.publish(receiver.RADIO)
        client = await self.listen(serve_site=True)
        path = self.config.station_path
        self.assertFalse(path.exists())
        self.assertTrue(self.config.settings_rejected)
        self.assertFalse(self.config.station.is_host("host-a"))
        post = {"channel": "main", "query": QUERY, "submission_id": SUBMISSION}
        answer = await client.post("/request", headers=HEADERS, json=post)
        self.assertEqual(answer.status, 201)
        receipt = await answer.json()
        self.assertEqual(receipt["channel"], "main")
        click = await client.post("/react", headers=HEADERS, json={"channel": "main", "kind": "music"})
        self.assertEqual(click.status, 200)
        self.assertEqual((await click.json())["reactions"]["music"], 1)
        self.assertFalse(self.config.station.allow_open_hosting)
        self.assertTrue(self.config.settings_rejected)
        self.assertFalse(path.exists())

        path.write_text(receiver.SAMPLE_STATION_TOML, encoding="utf-8")
        path.chmod(0o600)
        repeat = await client.post("/request", headers=HEADERS, json=post)
        self.assertEqual(repeat.status, 201)
        self.assertEqual((await repeat.json())["request_id"], receipt["request_id"])
        self.assertEqual(self.store.count_pending_requests(), 1)
        self.assertFalse(self.config.settings_rejected)
        self.assertTrue(self.config.station.is_host("host-a"))


@unittest.skipIf(receiver.TestClient is None, "aiohttp required")
class FollowRequest(receiver.StationCase):
    async def asyncSetUp(self) -> None:
        await super().asyncSetUp()
        self.at = receiver.NOW
        self.air.clock = lambda: self.at
        await self.publish(receiver.RADIO)
        self.receiver = await self.listen(serve_site=True)

    async def submit(self, proof: str = SUBMISSION, *, channel: str = "main") -> str:
        response = await self.receiver.post("/request", headers=HEADERS, json={
            "channel": channel, "query": QUERY, "submission_id": proof,
            "listener": "Private listener", "note": "Private message",
        })
        self.assertEqual(response.status, 201)
        receipt = await response.json()
        return receipt["request_id"]

    async def read(self, *proofs: str, channel: str = "main") -> list[dict[str, object] | None]:
        response = await self.receiver.post(STATUS, headers=HEADERS, json={
            "channel": channel, "submission_ids": proofs,
        })
        self.assertEqual(response.status, 200)
        self.assertEqual(response.headers["Cache-Control"], "no-store")
        payload = await response.json()
        self.assertEqual(set(payload), {"channel", "items"})
        self.assertEqual(payload["channel"], channel)
        return payload["items"]

    def answer(self, request: str) -> str:
        (self.store.audio_dir / SOUND).write_bytes(RECORDING)
        line = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, channel="main", speaker="host-a", speaker_name="Anna", duration=5,
            text="A public answer", programme_key=PROGRAMME, audio_file=SOUND, now=self.at,
        )
        self.store.attach_listener_request(request, line)
        return line["id"]

    async def completed(self) -> tuple[str, dict[str, object]]:
        created = self.at
        line = self.answer(await self.submit())
        self.at += 1
        started = self.at
        self.assertIsNotNone(self.store.start_segment(line, started))
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        return line, {
            "query": QUERY, "created_at": created, "state": "finished", "kind": "voice",
            "started_at": started, "ended_at": self.at, "replay": {"programme_id": PROGRAMME, "segment_id": line},
        }

    async def assert_unpublished(self, *segments: str) -> None:
        read = receiver.web_module._read_voice_safe
        with patch.object(receiver.web_module, "_read_voice_safe", wraps=read) as disk:
            for segment in segments:
                refused = await self.receiver.get(f"/replays/voice/{segment}.mp3", headers=ADDRESS)
                self.assertEqual(refused.status, 404, segment)
            disk.assert_not_called()

    async def test_a_past_programme_plays_only_finished_public_speech(self) -> None:
        slot = int(self.at) - 2 * 3600
        title = "The title it aired under"
        shift = self.store.upsert_shift(channel="main", slot_start=slot, slot_end=slot + 7200, show_title=title,
                                        host="host-a", status=ShiftStatus.COMMITTED, now=slot)
        key = programme_identity("main", title, slot, slot + 7200, "host-a", shift["programme_booking_id"])
        track = self.store.upsert_track(track_id="dQw4w9WgXcQ", source=TrackSource.YOUTUBE,
                                        artist="Test artist", title="The song", seconds=240)

        def aired(words, at, *, programme=key, kind=SegmentKind.VOICE, status=SegmentStatus.FINISHED):
            name = f"replay_{words.replace(' ', '_')}.mp3"
            voice = kind is SegmentKind.VOICE
            seg = self.store.enqueue_segment(
                channel="main", kind=kind, duration=5.0, speaker="host-a", speaker_name="Host Alpha", text=words,
                title=words, audio_file=name if voice else None, track_id=None if voice else track["id"],
                programme_key=programme, now=at,
            )
            self.assertIsNotNone(self.store.start_segment(seg["id"], at))
            self.store.finish_segment(seg["id"], status, at + 5)
            if voice:
                (self.store.audio_dir / name).write_bytes(b"ID3" + words.encode())
            return seg["id"]

        hello = aired("hello there", slot + 10)
        song = aired("the song", slot + 20, kind=SegmentKind.TRACK)
        cut = aired("cut short", slot + 30, status=SegmentStatus.SKIPPED)
        news = aired("news of the hour", slot + 40)
        self.store.create_newsroom_item(
            kind=NewsroomKind.SPOT, author="producer", title="News", body="news of the hour",
            status=NewsroomStatus.AIRED, aired_segment_id=news, now=slot + 40,
        )
        taken_back = aired("taken back", slot + 50)
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (taken_back,))
        bye = aired("good bye", slot + 60)
        too_old = aired("last week", self.at - self.store.AUDIO_RETENTION_SECONDS - 60, programme=PROGRAMME)

        listed = await self.receiver.get("/replays?ch=main", headers=ADDRESS)
        self.assertEqual(await listed.json(), {"channel": "main", "programmes": [
            {"id": key, "title": title, "started_at": slot + 10, "seconds": 10},
        ]})
        page = await (await self.receiver.get(f"/replays/{key}?ch=main", headers=ADDRESS)).json()
        self.assertEqual(set(page), {"channel", "items"})
        self.assertEqual(page["channel"], "main")
        self.assertEqual([item["id"] for item in page["items"]], [hello, song, bye])
        self.assertEqual(page["items"][1]["track"]["video"], track["id"])
        for public in (*page["items"], page["items"][1]["track"]):
            self.assertTrue({"audio_file", "file"}.isdisjoint(public))
        self.assertEqual((await self.receiver.get(f"/replays/{PROGRAMME}?ch=main", headers=ADDRESS)).status, 404)

        url = page["items"][0]["audio_url"]
        self.assertEqual(url, f"/replays/voice/{hello}.mp3")
        content = b"ID3hello there"
        whole = await self.receiver.get(url, headers=ADDRESS)
        self.assertEqual((whole.status, await whole.read()), (200, content))
        self.assertEqual(whole.headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(whole.headers["X-Frame-Options"], "DENY")
        self.assertEqual(whole.headers["Referrer-Policy"], "strict-origin-when-cross-origin")
        policy = whole.headers["Content-Security-Policy"]
        self.assertIn(["default-src", "'self'"], [rule.split() for rule in policy.split(";")])
        head = await self.receiver.head(url, headers=ADDRESS)
        self.assertEqual((head.status, await head.read()), (200, b""))
        for response in (head, whole):
            self.assertEqual((response.content_type, response.content_length), ("audio/mpeg", len(content)))
            self.assertEqual(response.headers["Accept-Ranges"], "bytes")
            self.assertEqual(response.headers["Cache-Control"], "no-store")
        last = len(content) - 1
        for bounds, start, end in (("3-7", 3, 7), ("9-999", 9, last), ("-2", last - 1, last)):
            part = await self.receiver.get(url, headers={**ADDRESS, "Range": "bytes=" + bounds})
            self.assertEqual((part.status, await part.read()), (206, content[start:end + 1]))
            self.assertEqual(part.headers["Content-Range"], f"bytes {start}-{end}/{len(content)}")
        past = await self.receiver.get(url, headers={**ADDRESS, "Range": f"bytes={len(content)}-"})
        self.assertEqual((past.status, past.headers["Content-Range"]), (416, f"bytes */{len(content)}"))

        # A retraction closes a URL the listener already has, before any disk read.
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (hello,))
        await self.assert_unpublished(song, cut, news, taken_back, too_old, hello)
        # The live route still opens nothing that is off the air.
        self.assertEqual((await self.receiver.get("/voice/replay_good_bye.mp3", headers=ADDRESS)).status, 404)

    async def test_a_retraction_during_the_disk_read_withholds_even_a_requested_range(self) -> None:
        segment, finished = await self.completed()
        lookup = StdioLineProcess.request_until
        read = receiver.web_module._read_voice_safe
        events = []

        async def recording(reader, line, deadline):
            answer = await lookup(reader, line, deadline)
            events.append((json.loads(line), json.loads(answer)))
            return answer

        def withdraw(folder, name, **kwargs):
            loaded = read(folder, name, **kwargs)
            events.append((folder, name, loaded[1] if loaded else None))
            # The media thread cannot use the playout thread's connection.
            with closing(sqlite3.connect(self.store.db_path)) as db, db:
                db.execute("UPDATE segments SET text=NULL WHERE id=?", (segment,))
            return loaded

        with (patch.object(StdioLineProcess, "request_until", recording),
              patch.object(receiver.web_module, "_read_voice_safe", withdraw)):
            failed = await self.receiver.get(f"/replays/voice/{segment}.mp3", headers={**ADDRESS, "Range": "bytes=1-"})
        question = ["recording", self.at, segment]
        self.assertEqual(events, [(question, {"ok": {"channel": "main", "file": SOUND}}),
                                  (self.store.audio_dir, SOUND, RECORDING), (question, {"ok": None})])
        self.assertEqual(failed.status, 404)
        self.assertNotIn("Content-Range", failed.headers)
        self.assertNotIn(RECORDING[1:], await failed.read())
        self.assertEqual(await self.read(SUBMISSION), [{**finished, "replay": None}])

    async def test_a_waiting_programme_listing_does_not_delay_replay_permissions(self) -> None:
        import stdio_decider

        segment, _ = await self.completed()
        started, release = asyncio.Event(), asyncio.Event()
        exchange = stdio_decider.exchange_line

        async def hold_listing(process, line):
            if json.loads(line)[0] == "programmes":
                started.set()
                await release.wait()
            return await exchange(process, line)

        # Hold the actual listing connection while both permission checks
        # and a partial audio read must finish on the same receiver.
        with patch.object(stdio_decider, "exchange_line", hold_listing):
            listing = asyncio.ensure_future(self.receiver.get("/replays?ch=main", headers=ADDRESS))
            try:
                await asyncio.wait_for(started.wait(), 5)
                response = await self.receiver.get(f"/replays/voice/{segment}.mp3",
                                                   headers={**ADDRESS, "Range": "bytes=3-"})
                self.assertEqual((response.status, await response.read()), (206, RECORDING[3:]))
                self.assertFalse(listing.done())
            finally:
                release.set()
                programmes = await listing
        self.assertEqual(programmes.status, 200)
        self.assertEqual((await programmes.json())["programmes"][0]["id"], PROGRAMME)

    async def test_two_replays_share_only_the_bytes_and_each_checks_its_permission_again(self) -> None:
        segment, _ = await self.completed()
        url = f"/replays/voice/{segment}.mp3"
        started, joined = asyncio.Event(), asyncio.Event()
        reads = receiver.web_module.VoiceReads
        share, lookup = reads.read, StdioLineProcess.request_until
        questions = []

        async def overlap(group, name, stamp, load):
            if started.is_set():
                joined.set()

            async def blocked():
                started.set()
                await asyncio.wait_for(joined.wait(), 5)
                return await load()

            return await share(group, name, stamp, blocked)

        async def capture(reader, line, deadline):
            questions.append(json.loads(line))
            return await lookup(reader, line, deadline)

        with (patch.object(reads, "read", overlap),
              patch.object(StdioLineProcess, "request_until", capture),
              patch.object(receiver.web_module, "_read_voice_safe", wraps=receiver.web_module._read_voice_safe) as disk):
            first = asyncio.ensure_future(self.receiver.get(url, headers=ADDRESS))
            await asyncio.wait_for(started.wait(), 5)
            whole, part = await asyncio.gather(first, self.receiver.get(url, headers={**ADDRESS, "Range": "bytes=3-"}))
        self.assertEqual((whole.status, await whole.read()), (200, RECORDING))
        self.assertEqual((part.status, await part.read()), (206, RECORDING[3:]))
        self.assertEqual(questions, [["recording", self.at, segment]] * 4)
        disk.assert_called_once()

    async def test_disabling_a_channel_stops_a_replay_in_progress_and_prevents_new_reads(self) -> None:
        segment, _ = await self.completed()
        url = f"/replays/voice/{segment}.mp3"
        station = self.config.station_path
        original = station.read_text(encoding="utf-8")
        read = receiver.web_module._read_voice_safe

        def close_channel(*args, **kwargs):
            loaded = read(*args, **kwargs)
            station.write_text(original.replace('id = "main"', 'id = "main"\nenabled = false'), encoding="utf-8")
            return loaded

        try:
            with patch.object(receiver.web_module, "_read_voice_safe", close_channel):
                interrupted = await self.receiver.get(url, headers=ADDRESS)
            self.assertEqual(interrupted.status, 400)
            self.assertNotIn(RECORDING, await interrupted.read())
            self.assertFalse(self.config.station.channel("main").enabled)
            with patch.object(receiver.web_module, "_read_voice_safe", wraps=read) as disk:
                for path in ("/replays?ch=main", f"/replays/{PROGRAMME}?ch=main", url):
                    self.assertEqual((await self.receiver.get(path, headers=ADDRESS)).status, 400)
                disk.assert_not_called()
        finally:
            station.write_text(original, encoding="utf-8")
        again = await self.receiver.get(url, headers=ADDRESS)
        self.assertEqual((again.status, await again.read()), (200, RECORDING))

    async def test_replacing_the_same_name_on_either_side_of_the_read_invalidates_the_range(self) -> None:
        segment, _ = await self.completed()
        url = f"/replays/voice/{segment}.mp3"
        sound = self.store.audio_dir / SOUND
        other = self.store.audio_dir / "other_001.mp3"
        replacement = b"ID3other"  # Same length, different file.
        read = receiver.web_module._read_voice_safe
        for before, bounds in ((True, "bytes=0-"), (False, "bytes=999-")):
            with self.subTest(before=before):
                sound.write_bytes(RECORDING)
                other.write_bytes(replacement)
                observed = []

                def swap(*args, **kwargs):
                    if before:
                        other.replace(sound)
                    loaded = read(*args, **kwargs)
                    observed.append(loaded[1] if loaded else None)
                    if not before:
                        other.replace(sound)
                    return loaded

                with patch.object(receiver.web_module, "_read_voice_safe", swap):
                    failed = await self.receiver.get(url, headers={**ADDRESS, "Range": bounds})
                self.assertEqual(observed, [replacement if before else RECORDING])
                self.assertEqual(failed.status, 404)
                self.assertNotIn("Content-Range", failed.headers)
                self.assertNotIn(observed[0], await failed.read())

    async def test_failed_archive_reads_never_release_a_recording_or_echo_worker_data(self) -> None:
        segment, _ = await self.completed()
        url = f"/replays/voice/{segment}.mp3"
        private = json.dumps({"unavailable": SOUND}).encode() + b"\n"
        for path in ("/replays?ch=main", f"/replays/{PROGRAMME}?ch=main", url):
            with (self.subTest(path=path), patch.object(StdioLineProcess, "request_until", return_value=private) as ask,
                  patch.object(receiver.web_module, "_read_voice_safe") as disk,
                  self.assertLogs("radio", level="WARNING") as logs):
                failed = await self.receiver.get(path, headers=ADDRESS)
                self.assertEqual(failed.status, 503)
                self.assertEqual(await failed.json(), {"error": "Archive unavailable"})
                ask.assert_awaited_once()
                disk.assert_not_called()
                self.assertNotIn(SOUND, str(logs.output))

        # Stop this station's own reader after it authorizes the file. A new
        # process can serve the next request, but cannot release these bytes.
        lookup = StdioLineProcess.request_until
        host = None

        async def exit_before_recheck(reader, line, deadline):
            nonlocal host
            answer = await lookup(reader, line, deadline)
            if host is None:
                host = reader
                child = reader._process
                self.assertIsNotNone(child)
                child.kill()
                await asyncio.wait_for(child.wait(), 5)
            return answer

        with (patch.object(StdioLineProcess, "request_until", exit_before_recheck),
              patch.object(receiver.web_module, "_read_voice_safe", wraps=receiver.web_module._read_voice_safe) as disk):
            failed = await self.receiver.get(url, headers=ADDRESS)
            disk.assert_called_once()
        self.assertEqual(failed.status, 503)
        self.assertEqual(await failed.json(), {"error": "Archive unavailable"})
        await asyncio.wait_for(host._transition, 5)
        recovered = await self.receiver.get(url, headers=ADDRESS)
        self.assertEqual((recovered.status, await recovered.read()), (200, RECORDING))

    async def test_private_fields_in_a_transcript_are_never_forwarded(self) -> None:
        segment, _ = await self.completed()
        url = f"/replays/{PROGRAMME}?ch=main"
        public = await (await self.receiver.get(url, headers=ADDRESS)).json()
        self.assertEqual(set(public), {"channel", "items"})
        self.assertEqual(public["items"][0]["id"], segment)
        for extra in ({"file": SOUND}, {"audio_url": "/private/" + SOUND}, {"kind": "unknown"}):
            with self.subTest(extra=extra):
                body = {**public, "videos": {}, "items": [{**public["items"][0], **extra}]}
                answer = json.dumps({"ok": body}).encode() + b"\n"
                with patch.object(StdioLineProcess, "request_until", return_value=answer):
                    refused = await self.receiver.get(url, headers=ADDRESS)
                self.assertEqual(refused.status, 503)
                self.assertEqual(await refused.json(), {"error": "Archive unavailable"})
        self.assertEqual(await (await self.receiver.get(url, headers=ADDRESS)).json(), public)

    async def test_a_full_page_preserves_duplicate_proofs_missing_entries_and_distinct_answers(self) -> None:
        _, finished = await self.completed()
        other, missing = "c" * 32, "d" * 32
        await self.submit(other)
        pending = {"query": QUERY, "created_at": self.at, "state": "received", "kind": None,
                   "started_at": None, "ended_at": None, "replay": None}
        # Same query, two submissions. Compare every public field, so a name,
        # private note, submission proof or recording filename would fail the read.
        proofs = [SUBMISSION, missing, other, SUBMISSION, other] * 20
        self.assertEqual(await self.read(*proofs), [finished, None, pending, finished, pending] * 20)
        self.assertEqual(await self.read(other, SUBMISSION), [pending, finished])

    async def test_only_a_single_regular_recording_within_the_size_limit_can_be_replayed(self) -> None:
        line, finished = await self.completed()
        hidden = {**finished, "replay": None}
        sound = self.store.audio_dir / SOUND
        other = self.store.audio_dir / "private_copy.mp3"
        url = f"/replays/voice/{line}.mp3"

        async def unavailable() -> None:
            self.assertEqual(await self.read(SUBMISSION), [hidden])
            self.assertEqual((await self.receiver.get(url, headers=ADDRESS)).status, 404)

        self.assertEqual(await self.read(SUBMISSION), [finished])
        other.hardlink_to(sound)
        await unavailable()
        sound.unlink()
        await unavailable()
        sound.symlink_to(other.name)
        await unavailable()
        sound.unlink()
        other.rename(sound)
        # Sparse files exercise the exact byte bound without allocating the recording.
        with sound.open("r+b") as stream:
            stream.truncate(MAX_VOICE_BYTES)
        self.assertEqual(await self.read(SUBMISSION), [finished])
        with sound.open("r+b") as stream:
            stream.truncate(MAX_VOICE_BYTES + 1)
        await unavailable()
        sound.write_bytes(RECORDING)
        self.assertEqual(await self.read(SUBMISSION), [finished])

    async def test_the_last_public_instant_depends_on_the_start_of_the_line(self) -> None:
        line, finished = await self.completed()
        started = finished["started_at"]
        assert isinstance(started, float)
        self.at = started + self.store.AUDIO_RETENTION_SECONDS
        self.assertEqual(await self.read(SUBMISSION), [finished])
        url = f"/replays/voice/{line}.mp3"
        self.assertEqual(await (await self.receiver.get(url, headers=ADDRESS)).read(), RECORDING)
        read = receiver.web_module._read_voice_safe

        def past_the_deadline(*args, **kwargs):
            loaded = read(*args, **kwargs)
            self.at = math.nextafter(self.at, math.inf)
            return loaded

        with patch.object(receiver.web_module, "_read_voice_safe", past_the_deadline):
            self.assertEqual((await self.receiver.head(url, headers=ADDRESS)).status, 404)
        self.assertEqual(await self.read(SUBMISSION), [{**finished, "replay": None}])
        self.assertEqual((await self.receiver.get(url, headers=ADDRESS)).status, 404)

    async def test_a_foreign_recording_cannot_prove_the_reply_or_expose_its_link(self) -> None:
        line, finished = await self.completed()
        self.assertEqual(await self.read(SUBMISSION), [finished])
        self.store.db.execute("UPDATE segments SET channel='cinema' WHERE id=?", (line,))
        self.assertEqual(await self.read(SUBMISSION), [{
            "query": QUERY, "created_at": finished["created_at"], "state": "unknown", "kind": None,
            "started_at": None, "ended_at": None, "replay": None,
        }])
        self.assertEqual(await self.read(SUBMISSION, channel="cinema"), [None])

    async def test_a_bulletin_cannot_replay_even_when_only_the_host_read_remains(self) -> None:
        station = self.config.station
        show, start, end = station.channel("main").current_show(self.at, station.tz())
        assert show is not None
        shift = self.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title=show.title,
                                        host="host-a", now=self.at)
        for proof, host_read in ((SUBMISSION, False), ("c" * 32, True)):
            line = self.answer(await self.submit(proof))
            item = self.store.create_newsroom_item(
                kind=NewsroomKind.BULLETIN, author="editor", title="Bulletin", body="Private copy",
                status=NewsroomStatus.QUEUED, aired_segment_id=line, now=self.at,
            )
            aired = self.at
            self.assertIsNotNone(self.store.start_segment(line, aired))
            if host_read:
                self.store.record_shift_break("main", start, aired, segment_id=line)
                self.store.db.execute("UPDATE newsroom_items SET aired_segment_id=NULL WHERE id=?", (item["id"],))
                recorded = self.store.db.execute(
                    "SELECT shift_id FROM newsroom_host_reads WHERE segment_id=?", (line,)).fetchone()
                self.assertEqual(recorded["shift_id"], shift["id"])
            self.at += 5
            self.store.finish_segment(line, now=self.at)
            self.assertEqual(await self.read(proof), [{
                "query": QUERY, "created_at": aired, "state": "finished", "kind": "voice",
                "started_at": aired, "ended_at": self.at, "replay": None,
            }])
            await self.assert_unpublished(line)

    async def test_an_unavailable_archive_recovers_on_a_new_request(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        # This temporary station has a private parent. A directory with a
        # group permission must be rejected even if the database is readable.
        folder = self.store.state_dir
        for _ in range(2):
            folder.chmod(0o750)
            try:
                with self.assertLogs("radio.web", level="WARNING") as logged:
                    refused = await self.receiver.post(STATUS, headers=HEADERS, json=body)
                self.assertEqual(refused.status, 503)
                self.assertEqual(await refused.json(), {"error": "Request status unavailable"})
                self.assertIn("Request status archive could not be opened",
                              [item.getMessage() for item in logged.records])
                self.assertNotIn(SUBMISSION, str(logged.output))
            finally:
                folder.chmod(0o700)
            self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")

    async def test_a_one_time_exit_before_greeting_does_not_disable_reads_or_retry_a_post(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        program = self.root / "one-missed-greeting"
        fail = self.root / "fail"
        program.write_text("""#!/bin/sh
if test -e "$(dirname "$0")/fail"; then
  mv "$(dirname "$0")/fail" "$(dirname "$0")/used"
  exit 1
fi
exec masc-addon-worker "$@"
""", encoding="utf-8")
        program.chmod(0o700)
        readers = []
        lookup = StdioLineProcess.request_until

        async def first_attempt(reader, line, deadline):
            readers.append(reader)
            return await lookup(reader, line, deadline)

        app = receiver.build_app(self.store, self.config, self.worker.search, self.air,
                                 allowed_origin=ORIGIN, companion=str(program))
        client = receiver.TestClient(receiver.TestServer(app))
        self.addAsyncCleanup(client.close)
        await client.start_server()
        fail.touch()
        with patch.object(StdioLineProcess, "request_until", first_attempt):
            self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 503)
        reader, = readers
        self.assertFalse(fail.exists())
        result = await client.post(STATUS, headers=HEADERS, json=body)
        self.assertEqual(result.status, 200)
        self.assertEqual((await result.json())["items"][0]["state"], "received")
        process = reader._process
        self.assertIsNotNone(process)
        fail.touch()
        process.kill()
        await asyncio.wait_for(process.wait(), 5)
        self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 503)
        await asyncio.wait_for(reader._transition, 5)
        self.assertFalse(fail.exists())
        self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 200)
        self.assertEqual(self.store.count_pending_requests(), 1)

    async def test_a_closed_channel_withholds_a_receipt_already_read_by_the_companion(self) -> None:
        await self.submit()
        lookup = StdioLineProcess.request_until
        station = self.config.station_path
        original = station.read_text(encoding="utf-8")

        async def close_before_delivery(process, line, deadline):
            answer = await lookup(process, line, deadline)
            self.assertIsInstance(answer, bytes)
            self.assertEqual(json.loads(line), ["follow", self.at, body])
            station.write_text(original.replace('id = "main"', 'id = "main"\nenabled = false'), encoding="utf-8")
            return answer

        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        try:
            with patch.object(StdioLineProcess, "request_until", close_before_delivery):
                refused = await self.receiver.post(STATUS, headers=HEADERS, json=body)
            self.assertEqual(refused.status, 400)
            self.assertEqual(set(await refused.json()), {"error"})
            self.assertFalse(self.config.station.channel("main").enabled)
        finally:
            station.write_text(original, encoding="utf-8")
        self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")

    async def test_a_failed_read_neither_replays_the_post_nor_echoes_the_private_reply(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        before = self.store.db.execute("PRAGMA data_version").fetchone()[0]
        for answer in (ExchangeFailure.EXITED, b'{"unavailable":true}\n', b'{"unavailable":"private"}\n',
                       b'{"ok":{"channel":"main","items":[]}}\n',
                       b'{"ok":{"channel":"cinema","items":[null]}}\n',
                       b'{"ok":null,"ok":{"channel":"main","items":[null]}}\n'):
            with self.subTest(answer=answer), patch.object(StdioLineProcess, "request_until", return_value=answer) as read:
                failed = await self.receiver.post(STATUS, headers=HEADERS, json=body)
                read.assert_awaited_once()
                self.assertEqual(failed.status, 503)
                self.assertEqual(await failed.json(), {"error": "Request status unavailable"})
        self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")
        self.assertEqual(self.store.count_pending_requests(), 1)
        self.assertEqual(self.store.db.execute("PRAGMA data_version").fetchone()[0], before)

    def request_alerts(self) -> list[tuple[str, dict]]:
        return [(binding, json.loads(payload)) for binding, payload in self.store.db.execute(
            "SELECT binding, payload_json FROM signals WHERE kind='radio_listener_request' ORDER BY rowid")]

    async def submit_during_edit(self, *, missing: bool) -> None:
        self.at = MORNING.timestamp()
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b", "requests"})
        wakes = []

        def notified() -> None:
            wakes.append(self.request_alerts())

        self.store.register_signal_listener(notified)
        self.addCleanup(self.store.unregister_signal_listener, notified)
        station = self.config.station_path
        assert station is not None
        if missing:
            station.unlink()
        else:
            station.write_text("[station", encoding="utf-8")

        async def react() -> None:
            response = await self.receiver.post("/react", headers=HEADERS, json={"channel": "main", "kind": "music"})
            self.assertEqual(response.status, 200)
            self.assertEqual(await response.json(), {
                "channel": "main", "reactions": {"enjoy": 0, "music": 1, "talk": 0},
            })

        # No prior submission has given the audience process a usable station.
        first = await self.submit()
        self.assertEqual(await self.submit(), first)
        await react()
        original = ("mic-host-a", {"channel": "main", "host": "host-a", "request_id": first})
        self.assertEqual(wakes, [[original]])
        self.assertEqual(self.request_alerts(), [original])

        station.write_text("""
            [station]
            name = "Morning FM"
            timezone = "Asia/Seoul"
            [participants]
            hosts = ["host-a", "host-b"]
            [[channels]]
            id = "main"
            name = "Main"
            [[channels.shows]]
            start_hour = 9
            end_hour = 12
            title = "Morning"
            host = "host-b"
        """, encoding="utf-8")
        station.chmod(0o600)
        second = await self.submit("b" * 32)
        await react()
        changed = ("mic-host-b", {"channel": "main", "host": "host-b", "request_id": second})
        self.assertEqual(wakes, [[original], [original, changed]])
        self.assertEqual(self.request_alerts(), [original, changed])
        self.assertEqual([row[0] for row in self.store.db.execute("SELECT id FROM listener_requests ORDER BY rowid")],
                         [first, second])
        self.assertEqual([tuple(row) for row in self.store.db.execute(
            "SELECT channel, slot_start, kind, count FROM reactions ORDER BY slot_start")],
            [("main", MORNING.replace(hour=hour).timestamp(), "music", 1) for hour in (0, 9)])

    async def test_the_first_request_during_an_invalid_edit_uses_the_accepted_station(self) -> None:
        await self.submit_during_edit(missing=False)

    async def test_the_first_request_with_a_missing_file_uses_the_accepted_station(self) -> None:
        await self.submit_during_edit(missing=True)

    async def test_a_removed_channel_cannot_redirect_a_live_channels_request(self) -> None:
        self.at = MORNING.timestamp()
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b", "requests"})
        db = self.store.db
        db.executemany("""INSERT INTO channel_slots(channel_id, slot_index, start_hour, end_hour, title, host, updated_at)
                          VALUES (?, 0, 9, ?, 'Morning', 'host-b', ?)""",
                       [("main", 12, self.at), ("gone", 9, self.at)])
        first = await self.submit()
        # An invalid edit uses the accepted roster. Its live programme
        # must still be selected before reading any removed channel.
        self.config.station_path.write_text("[station", encoding="utf-8")
        db.execute("UPDATE channel_slots SET panelists_json='invalid' WHERE channel_id='gone'")
        second = await self.submit("b" * 32)
        self.assertEqual(self.request_alerts(), [
            ("mic-host-b", {"channel": "main", "host": "host-b", "request_id": key}) for key in (first, second)
        ])
        absent = await self.receiver.post("/request", headers=HEADERS, json={"query": QUERY, "channel": "gone"})
        self.assertEqual(absent.status, 400)
        self.assertEqual(self.store.count_pending_requests(), 2)

    async def test_a_bad_pop_up_or_timetable_does_not_discard_the_other_group(self) -> None:
        self.at = MORNING.timestamp()
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b", "requests"})
        db = self.store.db
        db.executemany("""INSERT INTO dynamic_channels(id, name, frequency, start_hour, end_hour, updated_at)
                          VALUES (?, ?, 'FM', ?, ?, ?)""",
                       [("pop", "Live", 0, 24, self.at), ("broken", "Closed", 7, 7, self.at)])
        slot = """INSERT INTO channel_slots(channel_id, slot_index, start_hour, end_hour, title, host, updated_at)
                  VALUES (?, 0, ?, ?, 'Morning', 'host-b', ?)"""
        db.execute(slot, ("main", 9, 12, self.at))
        unavailable = await self.receiver.post("/request", headers=HEADERS, json={"query": QUERY, "channel": "pop"})
        self.assertEqual(unavailable.status, 400)
        scheduled = await self.submit()
        self.assertEqual(self.request_alerts(), [
            ("mic-host-b", {"channel": "main", "host": "host-b", "request_id": scheduled})])

        db.execute("DELETE FROM dynamic_channels WHERE id='broken'")
        db.execute(slot, ("cinema", 7, 7, self.at))
        original = await self.submit("b" * 32)
        pop = await self.submit("c" * 32, channel="pop")
        self.assertEqual(self.request_alerts(), [
            ("mic-host-b", {"channel": "main", "host": "host-b", "request_id": scheduled}),
            ("mic-host-a", {"channel": "main", "host": "host-a", "request_id": original}),
            ("requests", {"channel": "pop", "host": None, "request_id": pop}),
        ])

    async def test_only_the_private_error_stream_identifies_the_failed_submission_stage(self) -> None:
        self.store.db.execute("""CREATE TRIGGER reject_request BEFORE INSERT ON listener_requests
                                 BEGIN SELECT RAISE(ABORT, 'private storage detail'); END""")
        # This child has no station file. Only the request has a last
        # accepted document and can reach the failing write.
        child = await asyncio.create_subprocess_exec(
            "masc-addon-worker", "radio-audience", "--state", str(self.store.state_dir),
            "--station", str(self.root / "absent.toml"),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        accepted = base64.b64encode(self.config.active_document).decode("ascii")
        messages = [
            ["react", {"channel": "main", "kind": "music"}, None],
            ["submit", {"channel": "main", "query": QUERY, "note": "Private message"}, [], accepted],
        ]
        out, err = await child.communicate(b"".join(json.dumps([self.at, msg]).encode() + b"\n" for msg in messages))
        self.assertEqual(child.returncode, 0)
        events = []
        for line in err.splitlines():
            self.assertEqual(line[:3], b"<3>")
            events.append(json.loads(line[3:]))
        self.assertEqual(events, [
            {"radio_listener": "reaction", "failed_at": "read_station"},
            {"radio_listener": "request", "failed_at": "apply_submission"},
        ])
        _, click, request = [json.loads(line) for line in out.splitlines()]
        for receipt, key in ((click, "counted"), (request, "signals_ready")):
            self.assertEqual(receipt, {"ok": {"status": 500, "body": {"error": "Something went wrong here"},
                                              key: False}})
        self.assertEqual(self.store.count_pending_requests(), 0)
        self.assertEqual(self.request_alerts(), [])

    async def test_an_invalid_popup_cannot_hide_a_failed_schedule_read(self) -> None:
        db = self.store.db
        # Open the real writer on a valid schema before making the next
        # timetable query fail. A malformed row is a separate condition.
        warm = await self.receiver.post("/react", headers=HEADERS, json={"channel": "main", "kind": "music"})
        self.assertEqual(warm.status, 200)
        db.execute("""INSERT INTO dynamic_channels(id, name, frequency, start_hour, end_hour, updated_at)
                      VALUES ('broken', 'Closed', 'FM', 7, 7, ?)""", (self.at,))
        db.execute("ALTER TABLE channel_slots RENAME TO unavailable_slots")
        try:
            with self.assertLogs("radio.audience", level="ERROR") as logs:
                reply = await self.receiver.post("/request", headers=HEADERS, json={
                    "channel": "main", "query": QUERY, "submission_id": SUBMISSION, "note": "Private message",
                })
            self.assertEqual(reply.status, 500)
            self.assertNotIn("Private message", repr(logs.output))
            self.assertEqual(self.store.count_pending_requests(), 0)
            self.assertEqual(self.request_alerts(), [])
        finally:
            db.execute("ALTER TABLE unavailable_slots RENAME TO channel_slots")
        submitted = await self.submit()
        self.assertEqual([alert["request_id"] for _, alert in self.request_alerts()], [submitted])

    async def test_listener_posts_reject_unpaired_surrogates_before_writing(self) -> None:
        headers = {**HEADERS, "Content-Type": "application/json"}
        for path, data in (("/request", br'{"query":"\ud800"}'),
                           ("/request", br'{"query":"Song","note":"\udc00"}'),
                           ("/react", br'{"kind":"talk","channel":"\udc00"}'),
                           ("/react", br'{"kind":"music","label":"\ud800"}')):
            with self.subTest(path=path, data=data):
                response = await self.receiver.post(path, headers=headers, data=data)
                self.assertEqual(response.status, 400)
                self.assertEqual(set(await response.json()), {"error"})
        self.assertEqual(list(self.store.db.execute("SELECT id FROM listener_requests")), [])
        self.assertEqual(self.request_alerts(), [])
        self.assertEqual(list(self.store.db.execute("SELECT * FROM reactions")), [])
        valid = await self.receiver.post("/request", headers=headers, data=br'{"query":"Song \ud83c\udfb5"}')
        self.assertEqual(valid.status, 201)
        self.assertEqual((await valid.json())["query"], "Song \U0001f3b5")

    async def recover_submission(self, change: dict | None) -> None:
        body = {"channel": "main", "query": QUERY, "submission_id": SUBMISSION, "note": "Private message"}

        async def damage_reply(process, line):
            # The real station has committed the request before the pipe fails.
            reply = await exchange_line(process, line)
            if change is None:
                return b""
            frame = json.loads(reply)
            frame["ok"]["body"].update(change)
            return (json.dumps(frame) + "\n").encode()

        with patch("stdio_decider.exchange_line", side_effect=damage_reply) as sent:
            failed = await self.receiver.post("/request", headers=HEADERS, json=body)
            sent.assert_awaited_once()
        self.assertEqual(failed.status, 503)
        self.assertEqual(await failed.json(), {"error": "Request submission unavailable"})

        def saved():
            (request,), = self.store.db.execute("SELECT id FROM listener_requests")
            (signal, payload), = self.store.db.execute(
                "SELECT id, payload_json FROM signals WHERE kind='radio_listener_request'")
            self.assertEqual(json.loads(payload)["request_id"], request)
            return request, signal

        request, signal = saved()
        recovered = await self.receiver.post("/request", headers=HEADERS, json={**body, "receipt_only": True})
        self.assertEqual(recovered.status, 201)
        self.assertEqual(await recovered.json(), {
            "accepted": True, "repeated": True, "request_id": request, "channel": "main", "query": QUERY,
        })
        self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")
        self.assertEqual(saved(), (request, signal))

    async def test_no_resubmission_when_the_station_reply_is_lost(self) -> None:
        await self.recover_submission(None)

    async def test_no_resubmission_or_private_fields_when_the_station_reply_is_invalid(self) -> None:
        await self.recover_submission({"note": "Private message"})

    async def test_no_resubmission_on_a_valid_shaped_receipt_for_another_request(self) -> None:
        await self.recover_submission({"request_id": "e" * 64})

    async def test_receipt_lookup_cannot_report_a_new_request(self) -> None:
        request = await self.submit()

        async def report_new(process, line):
            frame = json.loads(await exchange_line(process, line))
            frame["ok"]["body"]["repeated"] = False
            return (json.dumps(frame) + "\n").encode()

        with patch("stdio_decider.exchange_line", side_effect=report_new) as checked:
            result = await self.receiver.post("/request", headers=HEADERS, json={
                "channel": "main", "query": QUERY, "submission_id": SUBMISSION, "receipt_only": True,
                "listener": "Private listener", "note": "Private message",
            })
            checked.assert_awaited_once()
        self.assertEqual(result.status, 503)
        self.assertEqual([row[0] for row in self.store.db.execute("SELECT id FROM listener_requests")], [request])

    async def test_only_the_original_browser_can_follow_the_receipt(self) -> None:
        missing = "e" * 32
        self.assertEqual(await self.read(missing), [None])
        self.assertEqual(self.store.count_pending_requests(), 0)
        request = await self.submit()
        self.assertEqual(await self.read(SUBMISSION, channel="cinema"), [None])
        self.assertEqual(await self.read(request[:32]), [None])
        self.assertEqual(await self.read(missing, SUBMISSION), [None, {
            "query": QUERY, "created_at": self.at, "state": "received", "kind": None,
            "started_at": None, "ended_at": None, "replay": None,
        }])
        data = {"channel": "main", "submission_ids": [SUBMISSION]}
        for headers in (ADDRESS, {**ADDRESS, "Origin": "https://elsewhere.example"}):
            response = await self.receiver.post(STATUS, headers=headers, json=data)
            self.assertEqual(response.status, 403)
        refused = await self.receiver.post(STATUS, headers=HEADERS, json={**data, "submission_ids": [request]})
        self.assertEqual(refused.status, 400)
        self.assertNotIn(request, await refused.text())
        self.assertEqual((await self.receiver.get(STATUS, headers=ADDRESS)).status, 405)
        self.assertEqual(await self.submit(), request)
        self.assertEqual(self.store.count_pending_requests(), 1)

    async def test_queued_start_and_finish_lead_to_the_exact_public_line(self) -> None:
        first = await self.submit()
        other = "f" * 32
        await self.submit(other)
        line = self.answer(first)
        pending = {"query": QUERY, "created_at": self.at, "state": "received", "kind": None,
                   "started_at": None, "ended_at": None, "replay": None}
        queued = {**pending, "state": "queued", "kind": "voice"}
        self.assertEqual(await self.read(SUBMISSION, other), [queued, pending])
        await self.assert_unpublished(line)
        self.at += 4
        self.store.start_segment(line, self.at)
        live = {**queued, "state": "playing", "started_at": self.at}
        self.assertEqual(await self.read(other, SUBMISSION), [pending, live])
        await self.assert_unpublished(line)
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        finished = {**live, "state": "finished", "ended_at": self.at}
        link = {"programme_id": PROGRAMME, "segment_id": line}
        self.assertEqual(await self.read(SUBMISSION), [{**finished, "replay": link}])
        page = await self.receiver.get(f"/replays/{PROGRAMME}?ch=main", headers=ADDRESS)
        self.assertEqual(page.status, 200)
        item, = (await page.json())["items"]
        self.assertEqual(item["id"], line)
        self.assertEqual(await (await self.receiver.get(item["audio_url"], headers=ADDRESS)).read(), RECORDING)
        # Retraction after the lookup must also close the saved playback URL.
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (line,))
        self.assertEqual(await self.read(SUBMISSION), [finished])
        self.assertEqual((await self.receiver.get(item["audio_url"], headers=ADDRESS)).status, 404)

    async def test_a_cut_short_reply_does_not_offer_a_replay(self) -> None:
        line = self.answer(await self.submit())
        start = self.at
        self.store.start_segment(line, self.at, until=self.at + 2)
        self.at += 2
        self.store.finish_segment(line, now=self.at)
        self.assertEqual(await self.read(SUBMISSION), [{
            "query": QUERY, "created_at": start, "state": "interrupted", "kind": "voice",
            "started_at": start, "ended_at": self.at, "replay": None,
        }])
        await self.assert_unpublished(line)
        self.assertEqual((await self.receiver.get(f"/replays/{PROGRAMME}?ch=main", headers=ADDRESS)).status, 404)

    async def test_replay_needs_both_the_recording_and_the_publication_window(self) -> None:
        line = self.answer(await self.submit())
        self.store.start_segment(line, self.at)
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        entry, = await self.read(SUBMISSION)
        assert entry is not None
        self.assertIsNotNone(entry["replay"])
        (self.store.audio_dir / SOUND).write_bytes(b"")
        self.assertEqual(await self.read(SUBMISSION), [{**entry, "replay": None}])
        self.assertEqual((await self.receiver.get(f"/replays/voice/{line}.mp3", headers=ADDRESS)).status, 404)
        (self.store.audio_dir / SOUND).write_bytes(RECORDING)
        self.at += self.store.AUDIO_RETENTION_SECONDS
        self.assertEqual(await self.read(SUBMISSION), [{**entry, "replay": None}])


if __name__ == "__main__":
    unittest.main()
