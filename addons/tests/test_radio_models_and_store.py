"""Station settings, the station store and what its files may hold."""

from __future__ import annotations

import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from models import (
    LiveConfig,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    StationConfig,
    TrackSource,
    read_private_file,
    speech_label,
)
from store import RadioStore, UnreadReview
from voice import VoiceSynthesizer


class ModelAndConfigTests(unittest.TestCase):
    def test_private_catalogue_ranker_rejects_bad_positions_and_failed_processes(self):
        from inputs import Refusal
        from store_tracks import _ranking_timeout

        with tempfile.TemporaryDirectory() as tmp:
            rules = Path(tmp) / "catalogue-search.toml"
            rules.write_text("rank_timeout_seconds=8\n")
            self.assertEqual(_ranking_timeout(rules), 8)
            for bad in ("", "rank_timeout_seconds=true", "rank_timeout_seconds=0", "rank_timeout_seconds=-1"):
                rules.write_text(bad)
                with self.subTest(bad=bad), self.assertRaises(ValueError):
                    _ranking_timeout(rules)
            store = RadioStore(Path(tmp) / "state", catalogue_program="/station/reader")
            self.addCleanup(store.close)
            rows = [{"artist": "Band", "title": "Demo\nTake", "channel": "", "tags": ["live"],
                     "local_path": "/private", "added_by": "speaker"}]
            cases = (b'{"count":0,"positions":[]}', b'{"count":1,"positions":[true]}',
                     b'{"count":1,"positions":[-1]}', b'{"count":1,"positions":[1]}',
                     b'{"count":1,"positions":[0,0]}', b'{"count":1,"positions":[],"positions":[0]}',
                     b'{"count":1,"positions":[0],"access":true}', b'\xff')
            for body in cases:
                result = subprocess.CompletedProcess([], 0, stdout=body)
                with self.subTest(body=body), patch("store_tracks.run_fed", return_value=result):
                    with self.assertLogs("radio.store_tracks", level="WARNING"), self.assertRaises(Refusal):
                        store.rank_tracks("Band", rows)
            for error, diagnosis in ((FileNotFoundError(2, "private", "/station/reader"), "errno 2"),
                                     (subprocess.CalledProcessError(19, "rank", stderr=b"private"), "status 19")):
                with self.subTest(error=type(error)), patch("store_tracks.run_fed", side_effect=error):
                    with self.assertLogs("radio.store_tracks", level="WARNING") as log, self.assertRaises(Refusal):
                        store.rank_tracks("Band", rows)
                    message, = log.output
                    self.assertIn(diagnosis, message)
                    for secret in ("private", "/station/reader", "Band"):
                        self.assertNotIn(secret, message)
            with patch("store_tracks.run_fed", side_effect=subprocess.TimeoutExpired("rank", 1)) as ask:
                with self.assertLogs("radio.store_tracks", level="WARNING") as log, self.assertRaises(Refusal) as stopped:
                    store.rank_tracks("Band", rows)
                self.assertEqual(stopped.exception.code, "unavailable")
                self.assertIn("timed out", log.output[0])
                command, lines = ask.call_args.args
                self.assertEqual(command, ["/station/reader", "radio-discover", "--rank"])
                self.assertEqual([json.loads(line) for line in lines.splitlines()], ["Band", "Band Demo\nTake  live"])

    def test_native_ranking_accepts_escaped_lines_and_rejects_a_partial_reply(self):
        import tomllib

        settings = Path(__file__).resolve().parents[1] / "radio" / "catalogue-search.toml"
        with settings.open("rb") as stream:
            bound = tomllib.load(stream)["rank_line_bytes"]

        def invoke(data):
            return subprocess.run(["masc-addon-worker", "radio-discover", "--rank"],
                                  input=data, capture_output=True, timeout=10)

        reply = invoke(b'"IU"\n"Genius"\n"IU\\nLive"\n"IU"\n')
        self.assertEqual(reply.returncode, 0)
        self.assertEqual(json.loads(reply.stdout), {"count": 3, "positions": [1, 2]})
        for body, failure in ((b"", "missing_query"), (b'"private"\nfalse\n', "invalid_request"),
                              (b'"private"\n"\\uD800"\n', "invalid_request"),
                              (b'"private"\n"' + b'a' * bound + b'"\n', "request_too_large")):
            with self.subTest(failure=failure):
                result = invoke(body)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(result.stderr[:3], b"<3>")
                self.assertEqual(json.loads(result.stderr[3:]), {"radio_discover": failure})

    def test_the_shared_standalone_roster_keeps_the_original_identity_and_access(self):
        from dataclasses import replace
        from models import identity

        original = StationConfig(allow_open_hosting=True)
        revision = identity("station-config-v2", original._revision_fields())
        self.assertEqual(LiveConfig(None).station, replace(original, revision=revision))
        with tempfile.TemporaryDirectory() as folder:
            configured = LiveConfig(Path(folder))
            self.assertFalse(configured.station.allow_open_hosting)

    def test_multi_channel_config_and_busy_host_panel_exclusion(self):
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp) / "data"
            data.mkdir(mode=0o700)
            cfg_path = data / "station.toml"
            cfg_path.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
            os.chmod(cfg_path, 0o600)

            st = StationConfig.load(cfg_path)
            self.assertEqual([c.id for c in st.channels], ["main", "cinema"])

            # At 16:10 KST, host-b hosts cinema -> excluded from main's active_panelists!
            at_16 = _kst_ts(16, 10)
            self.assertEqual(st.channel("main").active_host(at_16, st.tz()), "host-a")
            self.assertEqual(st.channel("cinema").active_host(at_16, st.tz()), "host-b")
            main_panels_16 = [p["handle"] for p in st.active_panelists("main", at_16, exclude="host-a")]
            self.assertEqual(main_panels_16, ["guest-c"])

            # At 14:10 KST, cinema has no active host -> host-b IS available as panelist on main!
            at_14 = _kst_ts(14, 10)
            self.assertIsNone(st.channel("cinema").active_host(at_14, st.tz()))
            main_panels_14 = [p["handle"] for p in st.active_panelists("main", at_14, exclude="host-a")]
            self.assertEqual(main_panels_14, ["host-b", "guest-c"])

    def test_reject_simultaneous_same_host_across_channels(self):
        bad_toml = MULTI_CHANNEL_TOML.replace('host = "host-b"', 'host = "host-a"')
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp) / "data"
            data.mkdir(mode=0o700)
            cfg_path = data / "station.toml"
            cfg_path.write_text(bad_toml, encoding="utf-8")
            os.chmod(cfg_path, 0o600)
            with self.assertRaises(ValueError):
                StationConfig.load(cfg_path)
            cfg_path.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
            station = StationConfig.load(cfg_path)
            self.assertEqual([ch.active_host(_kst_ts(16, 10), station.tz()) for ch in station.channels],
                             ["host-a", "host-b"])

    def test_live_config_is_fail_closed_when_station_toml_disappears(self):
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp) / "data"
            data.mkdir(mode=0o700)
            cfg_path = data / "station.toml"
            cfg_path.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
            os.chmod(cfg_path, 0o600)

            live = LiveConfig(data)
            self.assertFalse(live.station.allow_open_hosting)
            self.assertEqual(live.station.name, "Test Network FM")

            # Removing station.toml must NOT fall back to allow_open_hosting=True
            cfg_path.unlink()
            retained = live.station
            self.assertFalse(retained.allow_open_hosting)
            self.assertEqual(retained.name, "Test Network FM")
            self.assertIn("missing", live.last_error or "")

    def test_read_private_file_rejects_symlink_and_loose_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "priv"
            root.mkdir(mode=0o700)
            target = root / "real.txt"
            target.write_text("secret", encoding="utf-8")
            os.chmod(target, 0o600)
            link = root / "link.txt"
            link.symlink_to(target)
            with self.assertRaises(OSError):
                read_private_file(link, secret=True)
            os.chmod(target, 0o644)
            with self.assertRaises(ValueError):
                read_private_file(target, secret=True)

    def test_speech_label_strips_mv_brackets(self):
        self.assertEqual(speech_label("Artist - Song [Official MV] <HQ>"), "Artist - Song Official MV HQ")

    def test_default_host_conflict_binding_id_and_boot_fail_closed(self):
        from models import binding_id
        # Dotted, uppercase, and long handles map to valid lowercase dot-free MASC bindings
        for h in ("dj.alpha", "Host-Upper", "a" * 62):
            b = binding_id("panel", h)
            self.assertNotIn(".", b)
            self.assertLessEqual(len(b), 63)
            self.assertEqual(b, b.lower())
        self.assertEqual(binding_id("mic", "host-a"), "mic-host-a")

        # Partial-day show channel with conflicting default_host must be rejected
        bad_default = MULTI_CHANNEL_TOML.replace(
            'name = "Cinema Wave"\nfrequency = "FM 98.5"',
            'name = "Cinema Wave"\nfrequency = "FM 98.5"\ndefault_host = "host-a"',
        )
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp) / "data"
            data.mkdir(mode=0o700)
            # Explicit data_dir without station.toml must fail closed (allow_open_hosting=False)
            live_empty = LiveConfig(data)
            self.assertFalse(live_empty.station.allow_open_hosting)
            self.assertIn("missing", live_empty.last_error or "")

            cfg_path = data / "station.toml"
            cfg_path.write_text(bad_default, encoding="utf-8")
            os.chmod(cfg_path, 0o600)
            with self.assertRaises(ValueError):
                StationConfig.load(cfg_path)
            self.assertFalse(live_empty.station.allow_open_hosting)
            self.assertTrue(live_empty.last_error)
            cfg_path.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
            self.assertEqual(len(live_empty.station.channels), 2)
            self.assertIsNone(live_empty.last_error)

    def test_native_ranker_finds_older_catalog_rows_beyond_recent_limit(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = RadioStore(Path(tmp) / "state")
            try:
                # Insert target track first, then 50 newer tracks
                store.upsert_track(
                    track_id="oldTrack123", source=TrackSource.YOUTUBE,
                    artist="Rare Composer", title="Hidden Gem", seconds=200, now=100.0,
                )
                for i in range(50):
                    store.upsert_track(
                        track_id=f"newVid{i:05d}", source=TrackSource.YOUTUBE,
                        artist="Recent Band", title=f"Song {i}", seconds=200, now=200.0 + i,
                    )
                hits = store.rank_tracks("Hidden Gem", store.catalogue_rows())[:5]
                self.assertEqual(len(hits), 1)
                self.assertEqual(hits[0]["id"], "oldTrack123")

                # Filler words like "and" must not false-match unrelated substrings ("band")
                store.upsert_track(
                    track_id="bandVid1234", source=TrackSource.YOUTUBE,
                    artist="The Paper Kites", title="Bloom", channel="thepaperkitesband", seconds=214, now=500.0,
                )
                self.assertEqual(store.rank_tracks("Lana Del Rey Young and Beautiful", store.catalogue_rows()), [])
            finally:
                store.close()


class PickupHoldSettingTests(unittest.TestCase):
    def _load(self, line):
        with tempfile.TemporaryDirectory() as tmp:
            cfg_path = Path(tmp) / "station.toml"
            cfg_path.write_text(MULTI_CHANNEL_TOML.replace("[station]", f"[station]\n{line}", 1), encoding="utf-8")
            os.chmod(cfg_path, 0o600)
            return StationConfig.load(cfg_path)

    def test_default_waits_thirty_seconds_for_the_presenter(self):
        self.assertEqual(self._load("").panel_pickup_hold_seconds, 30)

    def test_limit_is_read_in_seconds(self):
        self.assertEqual(self._load("panel_pickup_hold_seconds = 90").panel_pickup_hold_seconds, 90)

    def test_limit_outside_one_second_to_an_hour_is_refused(self):
        for line in ("panel_pickup_hold_seconds = 0", "panel_pickup_hold_seconds = 3601",
                     'panel_pickup_hold_seconds = "90"', "panel_pickup_hold_seconds = true"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                self._load(line)

    def test_a_request_holds_three_minutes_unless_the_station_says_otherwise(self):
        self.assertEqual(self._load("").request_hold_seconds, 180)
        self.assertEqual(self._load("request_hold_seconds = 1").request_hold_seconds, 1)
        for line in ("request_hold_seconds = 0", "request_hold_seconds = 3601"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                self._load(line)


class RadioStoreLookupTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = RadioStore(Path(tmp.name) / "state")
        self.addCleanup(self.store.close)

    def fail_savepoint(self, operation):
        # Refuse one statement on the real connection. Subsequent cleanup
        # statements and the outer transaction are free to run.
        failures = []

        def refuse(action, op, name, db, source):
            if action == sqlite3.SQLITE_SAVEPOINT and op == operation and not failures:
                failures.append(name)
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        self.store.db.set_authorizer(refuse)
        self.addCleanup(self.store.db.set_authorizer, None)
        return failures

    def test_rejected_snapshot_release_does_not_wedge_the_store(self):
        store = self.store
        errors = self.fail_savepoint("RELEASE")
        with self.assertRaises(sqlite3.DatabaseError):
            with store.transaction(snapshot=True):
                self.assertEqual(store.queued_ownership("main"), [])
                with store.playout_queue("main") as rows:
                    self.assertEqual(list(rows), [])
        self.assertEqual(len(errors), 1)
        self.assertFalse(store.db.in_transaction)
        store.set_meta("probe", "available")
        self.assertEqual(store.get_meta("probe"), "available")

    def test_failed_release_cannot_publish_a_nested_change(self):
        store = self.store
        original = UnreadReview("main", 1, "first")
        with store.transaction():
            store.unread_reviews["draft"] = original
            failures = self.fail_savepoint("RELEASE")
            with self.assertRaises(sqlite3.DatabaseError):
                with store.transaction():
                    store.db.execute("INSERT INTO meta(key,value) VALUES('child','uncommitted')")
                    store.unread_reviews.clear()
            self.assertEqual(len(failures), 1)
            self.assertEqual(store.unread_reviews["draft"], original)
            store.set_meta("parent", "survived")
        self.assertIsNone(store.get_meta("child"))
        self.assertEqual(store.get_meta("parent"), "survived")
        self.assertFalse(store.db.in_transaction)

    def test_failed_savepoint_rollback_requires_an_outer_rollback(self):
        store = self.store
        failures = self.fail_savepoint("ROLLBACK")
        with self.assertRaises(sqlite3.Error):
            with store.transaction():
                store.set_meta("parent", "uncommitted")
                store.unread_reviews["draft"] = UnreadReview("main", 1, "first")
                try:
                    with store.transaction():
                        store.db.execute("INSERT INTO meta(key,value) VALUES('child','uncommitted')")
                        raise ValueError("withdraw")
                except (ValueError, sqlite3.Error):
                    pass
        self.assertEqual(len(failures), 1)
        self.assertFalse(store.db.in_transaction)
        self.assertIsNone(store.get_meta("parent"))
        self.assertIsNone(store.get_meta("child"))
        self.assertFalse(store.unread_reviews)
        store.set_meta("next", "ok")
        self.assertEqual(store.get_meta("next"), "ok")

    def test_outer_rollback_failure_does_not_expose_uncommitted_state(self):
        store = self.store
        original = UnreadReview("main", 1, "aired")
        store.unread_reviews["invitation"] = original
        store.set_meta("current", "original")
        refused = []

        def deny_once(action, op, name, db, source):
            if action == sqlite3.SQLITE_TRANSACTION and op == "ROLLBACK" and not refused:
                refused.append(op)
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        store.db.set_authorizer(deny_once)
        try:
            with self.assertRaisesRegex(ValueError, "withdraw"):
                with store.transaction():
                    store.unread_reviews.clear()
                    store.set_meta("current", "withdrawn")
                    raise ValueError("withdraw")
        finally:
            store.db.set_authorizer(None)
        self.assertEqual(refused, ["ROLLBACK"])
        self.assertEqual(store.unread_reviews, {"invitation": original})
        self.assertEqual(store.get_meta("current"), "original")
        self.assertFalse(store.db.in_transaction)
        store.set_meta("current", "next")
        self.assertEqual(store.get_meta("current"), "next")

    def test_a_permanently_failed_rollback_retires_the_connection(self):
        db = self.store.db

        def deny(action, op, name, database, source):
            if action == sqlite3.SQLITE_TRANSACTION and op == "ROLLBACK":
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        db.set_authorizer(deny)
        with self.assertRaisesRegex(ValueError, "withdraw"):
            with self.store.transaction():
                self.store.set_meta("temporary", "uncommitted")
                raise ValueError("withdraw")
        with self.assertRaises(sqlite3.ProgrammingError):
            db.execute("SELECT value FROM meta")
        with sqlite3.connect(self.store.db_path) as observer:
            self.addCleanup(observer.close)
            self.assertIsNone(observer.execute("SELECT 1 FROM meta WHERE key='temporary'").fetchone())

    def test_automatic_rollback_cannot_turn_followup_sql_into_autocommit(self):
        store = self.store
        db = store.db
        cursor = db.cursor()
        shortcut = db.execute("SELECT 1")
        self.addCleanup(cursor.close)
        self.addCleanup(shortcut.close)
        for name, change in (
                ("store", lambda: store.clear_mic_wait("main")),
                ("connection", lambda: db.execute("DELETE FROM meta WHERE key='mic_wait:main'")),
                ("batch", lambda: db.executemany("DELETE FROM meta WHERE key=?", [("mic_wait:main",)])),
                ("cursor", lambda: cursor.execute("DELETE FROM meta WHERE key='mic_wait:main'")),
                ("returned", lambda: shortcut.execute("DELETE FROM meta WHERE key='mic_wait:main'")),
                ("script", lambda: db.executescript("DELETE FROM meta WHERE key='mic_wait:main';"))):
            with self.subTest(route=name):
                store.save_mic_wait("main", "morning", "speech", 5.0)
                with self.assertRaises(sqlite3.Error):
                    with store.transaction():
                        try:
                            with store.transaction():
                                db.execute("INSERT OR ROLLBACK INTO meta(key,value) VALUES('mic_wait:main','x')")
                        except sqlite3.IntegrityError:
                            change()
                self.assertIsNotNone(store.get_meta("mic_wait:main"))
                self.assertFalse(db.in_transaction)

    def test_an_inner_commit_cannot_publish_the_outer_scope(self):
        db = self.store.db
        for commit in (db.commit, lambda: db.executescript("SELECT 1;")):
            with self.subTest(commit=commit):
                with self.assertRaises(sqlite3.ProgrammingError):
                    with self.store.transaction():
                        self.store.set_meta("temporary", "still private")
                        commit()
                self.assertIsNone(self.store.get_meta("temporary"))

    def test_connection_context_cannot_publish_the_parent_early(self):
        store = self.store
        with self.assertRaisesRegex(ValueError, "withdraw"):
            with store.transaction():
                with store.db:
                    store.set_meta("temporary", "pending")
                raise ValueError("withdraw")
        self.assertIsNone(store.get_meta("temporary"))
        self.assertFalse(store.db.in_transaction)

    def test_caught_connection_error_cannot_publish_an_incomplete_scope(self):
        store = self.store
        with self.assertRaises(sqlite3.Error):
            with store.transaction():
                try:
                    with store.db:
                        store.set_meta("temporary", "pending")
                        raise ValueError("withdraw")
                except ValueError:
                    pass
        self.assertIsNone(store.get_meta("temporary"))
        self.assertFalse(store.db.in_transaction)

    def test_playout_identity_retains_only_the_last_insertion_after_drain(self):
        store = self.store
        self.assertEqual(store.playout_identity("main"), [])
        for sid, ts in (("on-air", 10), ("b", 20), ("a", 20)):
            store.enqueue_segment(seg_id=sid, kind=SegmentKind.VOICE, duration=5, now=ts)
        store.start_segment("on-air", 15)
        # The last insertion is already queued, so it must appear exactly once.
        active = [("on-air", "playing", 15, 20), ("a", "queued", None, None), ("b", "queued", None, None)]
        self.assertEqual(store.playout_identity("main"), active)

        # A cancelled insertion still invalidates the old revision, even after
        # a clock correction and a newer insertion on a different channel.
        store.enqueue_segment(seg_id="late", kind=SegmentKind.VOICE, duration=5, now=1)
        store.finish_segment("late", SegmentStatus.CANCELLED, now=2)
        store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, duration=5, now=30)
        last = [("late", "cancelled", None, 2)]
        self.assertEqual(store.playout_identity("main"), last + active)
        store.finish_segment("on-air", now=20)
        store.cancel_queued("main")
        self.assertEqual(store.playout_identity("main"), last)

    def test_station_fill_upgrade_recovers_only_recorded_automatic_plays(self):
        store = self.store
        with store.transaction():
            for n, name in enumerate(("announced", "unregistered", "campaign", "interlude", "current")):
                at = 100 + n * 10
                seg = store.enqueue_segment(seg_id=name, speaker="station", kind=SegmentKind.SPOT,
                                            title="Same title", duration=10, now=at)
                store.start_segment(name, at)
                if name != "unregistered":
                    timed = name == "campaign"
                    store.record_station_play(seg, "campaign" if timed else "bumper", at if timed else None, None)
                if name != "current":
                    store.finish_segment(name, now=at + 10)
        store.db.executescript("""
            DROP INDEX idx_segments_decision;
            ALTER TABLE segments DROP COLUMN station_fill;
        """)
        reopened = RadioStore(store.state_dir)
        self.addCleanup(reopened.close)
        self.assertEqual(reopened.playout_identity("main"), [("campaign", "finished", 120, 130)])
        self.assertNotIn("station_fill", reopened.current_segment("main"))
        reopened.finish_segment("current", SegmentStatus.SKIPPED, now=141)
        self.assertEqual(reopened.playout_identity("main"), [("current", "skipped", 140, 141)])
        self.assertEqual(reopened.get_segment("unregistered")["title"], "Same title")

    def test_recent_track_ids_include_cutoff_and_all_pending_tracks_on_one_channel(self):
        store = self.store
        for tid in ("song0000001", "song0000002", "song0000003", "song0000004", "song0000005"):
            store.upsert_track(track_id=tid, source=TrackSource.YOUTUBE, artist="Test", title=tid, seconds=60)

        def enqueue(tid, channel="main"):
            return store.enqueue_segment(
                channel=channel, kind=SegmentKind.TRACK, track_id=tid, duration=60, now=1,
            )["id"]

        for tid, ts in (("song0000001", 99), ("song0000002", 100)):
            sid = enqueue(tid)
            store.start_segment(sid, ts)
            store.finish_segment(sid, now=ts + 60)
        store.start_segment(enqueue("song0000003"), 50)
        enqueue("song0000002")  # Also in recent history.
        enqueue("song0000004")
        other = enqueue("song0000005", "cinema")
        enqueue(None)  # Missing track reference.
        self.assertEqual(
            store.recently_played_track_ids("main", hours=1, now=3700),
            {"song0000002", "song0000003", "song0000004"},
        )
        store.cancel_queued("main")
        store.start_segment(other, 100)
        store.finish_segment(other, now=160)
        self.assertEqual(store.recently_played_track_ids("main", hours=1, now=3700), {"song0000002", "song0000003"})
        self.assertEqual(store.recently_played_track_ids("main", hours=1, now=3701), {"song0000003"})

    def test_unstarted_skip_appears_in_history_but_does_not_replace_handover(self):
        store = self.store
        store.enqueue_segment(seg_id="voice", kind=SegmentKind.VOICE, duration=5,
                              text="Goodnight", speaker="host-a", audio_file="voice_goodnight.mp3", now=10)
        store.start_segment("voice", 20)
        store.finish_segment("voice", now=25)
        store.enqueue_segment(seg_id="skip", kind=SegmentKind.VOICE, duration=5, now=30)
        store.finish_segment("skip", SegmentStatus.SKIPPED, now=31)
        store.enqueue_segment(seg_id="next", kind=SegmentKind.VOICE, duration=5, now=32)
        self.assertEqual([s["id"] for s in store.recent_segments("main")], ["skip", "voice"])
        self.assertIsNone(store.previous_show_handover("main", 20))
        self.assertEqual(store.previous_show_handover("main", 40)["closing_words"], "Goodnight")

    def test_equal_airtimes_keep_the_previous_playlist_and_handover_order(self):
        store = self.store
        for tid in ("song0000001", "song0000002"):
            store.upsert_track(track_id=tid, source=TrackSource.YOUTUBE, artist="Test", title=tid, seconds=60)
        for sid, tid, created in (("b", "song0000002", 11), ("z", "song0000001", 10), ("a", "song0000001", 10)):
            store.enqueue_segment(
                seg_id=sid, kind=SegmentKind.TRACK, title=sid, track_id=tid, duration=60, now=created,
            )
            store.start_segment(sid, 20)
            store.finish_segment(sid, now=80)
        for before in (None, 21):
            self.assertEqual([s["id"] for s in store.playlist(before=before)], ["z", "a", "b"])
        self.assertEqual([s["id"] for s in store.recent_segments()], ["a", "z", "b"])
        self.assertEqual(store.previous_show_handover("main", 21)["last_track"], "a")


class StoreAndVoiceSecurityTests(unittest.TestCase):
    def test_explicit_transaction_rollback_and_multi_channel_unique_playing(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = RadioStore(Path(tmp) / "state")
            try:
                # Verify real rollback inside explicit transaction()
                with self.assertRaises(RuntimeError):
                    with store.transaction():
                        store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=5.0, text="rolled back")
                        raise RuntimeError("boom")
                self.assertEqual(store.queued_segments("main"), [])

                # Concurrent PLAYING segments allowed on different channels, rejected on same channel
                s1 = store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=10.0, text="m1")
                s2 = store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=10.0, text="m2")
                c1 = store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, duration=10.0, text="c1")

                self.assertIsNotNone(store.start_segment(s1["id"], 1000.0))
                self.assertIsNone(store.start_segment(s2["id"], 1001.0))  # Blocked by partial unique index!
                self.assertIsNotNone(store.start_segment(c1["id"], 1001.0))  # Different channel succeeds!
                self.assertEqual(store.active_channels_count(), 2)

                # Orphan reconciliation closes expired rows while preserving still-live rows
                self.assertEqual(store.reconcile_orphaned_playing(1010.5), 1)
                self.assertIsNone(store.current_segment("main"))
                self.assertIsNotNone(store.current_segment("cinema"))
            finally:
                store.close()

    def test_signal_coalescing_and_priority_ordering(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = RadioStore(Path(tmp) / "state")
            try:
                id1 = store.enqueue_signal(
                    binding="mic-host-a", kind=SignalKind.BREAK_DUE,
                    payload={"reason": "idle"}, dedup_key="idle:1", coalesce_key="idle:main:host-a", now=100.0,
                )
                id2 = store.enqueue_signal(
                    binding="mic-host-a", kind=SignalKind.BREAK_DUE,
                    payload={"reason": "idle"}, dedup_key="idle:2", coalesce_key="idle:main:host-a", now=160.0,
                )
                ask_sig = store.enqueue_signal(
                    binding="panel-guest-c", kind=SignalKind.PANEL_ASK,
                    payload={"ask_id": "a"}, dedup_key="ask:1", now=170.0,
                )
                due = store.due_signals(200.0)
                due_ids = [d["id"] for d in due]
                self.assertNotIn(id1, due_ids)  # Superseded!
                self.assertEqual(due_ids, [ask_sig, id2])  # PANEL_ASK prioritized ahead of idle BREAK_DUE!
            finally:
                store.close()

    def test_signal_listener_and_close_callbacks_log_exceptions_and_continue(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = RadioStore(Path(tmp) / "state")
            events = []

            def failing_listener():
                raise RuntimeError("boom-listener")

            def healthy_listener():
                events.append("listener")

            def failing_close():
                raise RuntimeError("boom-close")

            def healthy_close():
                events.append("close")

            store.register_signal_listener(failing_listener)
            store.register_signal_listener(healthy_listener)
            with self.assertLogs("radio.store", level="WARNING") as listener_logs:
                store.notify_signal_listeners()
            self.assertEqual(events, ["listener"])
            self.assertTrue(
                any(
                    "Signal listener callback failed" in msg and "RuntimeError: boom-listener" in msg
                    for msg in listener_logs.output
                ),
                listener_logs.output,
            )

            store.register_close(healthy_close)
            store.register_close(failing_close)
            with self.assertLogs("radio.store", level="WARNING") as close_logs:
                store.close()
            self.assertEqual(events, ["listener", "close"])
            self.assertTrue(
                any(
                    "Store close callback failed" in msg and "RuntimeError: boom-close" in msg
                    for msg in close_logs.output
                ),
                close_logs.output,
            )

    def test_retire_expired_audio_never_deletes_active_segments(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = RadioStore(Path(tmp) / "state")
            try:
                active_mp3 = store.audio_dir / "active.mp3"
                playing_mp3 = store.audio_dir / "playing.mp3"
                stale_mp3 = store.audio_dir / "stale.mp3"
                active_mp3.write_bytes(b"active")
                playing_mp3.write_bytes(b"playing")
                stale_mp3.write_bytes(b"stale")
                old_ts = 1000.0
                os.utime(active_mp3, (old_ts, old_ts))
                os.utime(playing_mp3, (old_ts, old_ts))
                os.utime(stale_mp3, (old_ts, old_ts))

                store.enqueue_segment(
                    channel="main", kind=SegmentKind.VOICE, duration=10.0,
                    audio_file="active.mp3", now=old_ts,
                )
                playing = store.enqueue_segment(
                    channel="cinema", kind=SegmentKind.VOICE, duration=10.0,
                    audio_file="playing.mp3", now=old_ts,
                )
                store.start_segment(playing["id"], 9995.0)
                removed = store.retire_expired_audio(max_age_seconds=3600, now=10000.0)
                self.assertEqual(removed, 1)
                self.assertTrue(active_mp3.exists())
                self.assertTrue(playing_mp3.exists())
                self.assertFalse(stale_mp3.exists())
                store.finish_segment(playing["id"], now=10005.0)
                store.cancel_queued("main")
                # Broadcast time protects even an older source file for the retention window.
                self.assertEqual(store.retire_expired_audio(max_age_seconds=3600, now=10010.0), 1)
                self.assertTrue(playing_mp3.exists())
                self.assertFalse(active_mp3.exists())
                self.assertEqual(store.retire_expired_audio(max_age_seconds=3600, now=13606.0), 1)
                self.assertFalse(playing_mp3.exists())
            finally:
                store.close()

    def test_macos_fallback_uses_station_locale_including_for_cached_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            synth = VoiceSynthesizer(root, ffmpeg="/usr/bin/ffmpeg")
            synth.ffprobe = None
            chosen = []

            def fake_run(cmd, **kwargs):
                if cmd[-1] == "?":
                    listing = "English voice  en_US # Hi\nA (한국어)  ko_KR # 안녕\nUK voice  en_GB # Hello"
                    return subprocess.CompletedProcess(cmd, 0, listing, "")
                if cmd[0].endswith("say"):
                    chosen.append((cmd[cmd.index("-v") + 1], kwargs["stdin"].read().decode()))
                    Path(cmd[cmd.index("-o") + 1]).write_bytes(b"AIFF")
                else:
                    Path(cmd[-1]).write_bytes(b"MP3DATA")
                return subprocess.CompletedProcess(cmd, 0, b"", b"")

            with patch("voice.shutil.which", return_value="/usr/bin/say"), \
                 patch("voice.subprocess.run", side_effect=fake_run):
                def render(locale):
                    return synth._synthesize_sync("host", "하나", "same-copy", locale)[0]
                kr = render("ko")
                self.assertIsNotNone(kr)
                self.assertEqual(render("ko"), kr)
                self.assertNotEqual(render("en-GB"), kr)
                self.assertIsNone(render("fr"))
            self.assertEqual(chosen, [("A (한국어)", "하나"), ("UK voice", "하나")])

    def test_macos_say_passes_text_via_stdin_not_argv(self):
        with tempfile.TemporaryDirectory() as tmp:
            audio_dir = Path(tmp) / "audio"
            audio_dir.mkdir(mode=0o700)
            synth = VoiceSynthesizer(audio_dir, ffmpeg="/usr/bin/ffmpeg")
            captured_cmds: list[tuple[list[str], str | None]] = []

            def fake_run(cmd, **kwargs):
                captured_cmds.append((list(cmd), kwargs["stdin"].read().decode() if "stdin" in kwargs else None))
                # Simulate creating output file
                if cmd[0].endswith("say"):
                    Path(cmd[cmd.index("-o") + 1]).write_bytes(b"AIFF")
                else:
                    Path(cmd[-1]).write_bytes(b"MP3DATA")
                return subprocess.CompletedProcess(cmd, 0, b"", b"")

            with patch("voice.shutil.which", return_value="/usr/bin/say"), \
                 patch("voice.subprocess.run", side_effect=fake_run):
                ok = synth._synth_macos_say_sync("--input-file=/etc/passwd", audio_dir / "out.mp3")
            self.assertTrue(ok)
            say_cmd, say_stdin = captured_cmds[0]
            self.assertNotIn("--input-file=/etc/passwd", say_cmd)
            self.assertEqual(say_cmd[-2:], ["-f", "-"])
            self.assertEqual(say_stdin, "--input-file=/etc/passwd")
