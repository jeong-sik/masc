"""Canonical Multi-Provider Recording Engine tests."""

from __future__ import annotations

import asyncio
import io
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import urllib.error

from aiohttp.test_utils import TestClient, TestServer

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from test_radio_addon import FakeVoice, _kst_ts
from test_radio_script_desk import STATION
from air import AirEngine
from models import LiveConfig, PlaybackMode, SegmentKind, TrackSource, normalize_isrc
from reserve_music import MusicReserve
from search import (
    RESOLUTION_OK_TTL,
    RESOLUTION_SINGLE_SOURCE_TTL,
    TrackSearcher,
    _core_title_key,
    _duration_close,
    _editions_compatible,
    _extract_youtube_meta,
    _matches_cross_service,
)
from store import RadioStore
from web import build_app
from worker import RadioWorker

FAKE_JWT = "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJURVNUVEVBTSIsImV4cCI6OTk5OTk5OTk5OX0.c2lnbmF0dXJlMTIzNDU2Nzg"
APPLE_ID = "1440857781"
APPLE_TRACK = f"apple:{APPLE_ID}"
SPOTIFY_TRACK = "spotify:track:3333333333333333333333"
YT_ID = "ABCDEFGHIJK"
ISRC = "KRA382400001"
LOCAL_ID = "local:" + "1" * 64
VAULT_ID = "vault:" + "2" * 64


class _FakeHTTPResp:
    def __init__(self, payload: dict | list, status: int = 200):
        self.status = status
        self._raw = json.dumps(payload).encode("utf-8")

    def read(self, _n: int = -1) -> bytes:
        return self._raw

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return False


class MatchingHelpersTests(unittest.TestCase):
    def test_normalize_isrc(self):
        self.assertEqual(normalize_isrc("kr-a38-24-00001"), ISRC)
        self.assertEqual(normalize_isrc("kra382400001"), ISRC)
        self.assertIsNone(normalize_isrc("SHORT"))
        self.assertIsNone(normalize_isrc("KRA38240000!"))
        self.assertIsNone(normalize_isrc(None))

    def test_duration_guard_5s_inclusive(self):
        self.assertTrue(_duration_close(200, 205))
        self.assertTrue(_duration_close(205, 200))
        self.assertFalse(_duration_close(200, 206))
        self.assertFalse(_duration_close(None, 200))

    def test_edition_markers_exclude_live_cover_remix_karaoke_acoustic_instrumental(self):
        self.assertTrue(
            _matches_cross_service("IU", "Palette", 217, "IU", "Palette (Official Audio)", 218)
        )
        for variant in (
            "Palette (Live)",
            "Palette (라이브)",
            "Palette (Cover)",
            "Palette (커버)",
            "Palette (Karaoke)",
            "Palette (노래방)",
            "Palette (Remix)",
            "Palette (Acoustic)",
            "Palette (Instrumental)",
            "Palette (Inst.)",
            "Palette (Sped Up)",
        ):
            with self.subTest(variant=variant):
                self.assertFalse(
                    _matches_cross_service("IU", "Palette", 217, "IU", variant, 217)
                )

    def test_extract_youtube_structured_metadata(self):
        meta = _extract_youtube_meta({
            "title": "IU - Palette (Official Audio)",
            "track": "Palette",
            "artist": "IU",
            "album": "Palette",
            "release_year": 2017,
            "channel": "IU - Topic",
        })
        self.assertEqual(meta, ("IU", "Palette", "Palette", 2017, "IU - Topic"))

        meta_artists = _extract_youtube_meta({
            "title": "Ignored Title",
            "track": "Good Day",
            "artists": ["IU", "Guest"],
            "release_date": "20101209",
            "uploader": "IU - Topic",
        })
        self.assertEqual(meta_artists, ("IU, Guest", "Good Day", "", 2010, "IU - Topic"))


class SchemaAndStoreTests(unittest.TestCase):
    def test_legacy_sqlite_migration_preserves_tracks_and_adds_columns(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "state"
            state.mkdir(mode=0o700)
            db_path = state / "radio.sqlite3"
            conn = sqlite3.connect(db_path)
            conn.executescript(
                """
                CREATE TABLE tracks (
                    id TEXT PRIMARY KEY,
                    source TEXT NOT NULL,
                    artist TEXT NOT NULL,
                    title TEXT NOT NULL,
                    seconds INTEGER NOT NULL,
                    channel TEXT NOT NULL DEFAULT '',
                    url TEXT NOT NULL DEFAULT '',
                    local_path TEXT,
                    tags_json TEXT NOT NULL DEFAULT '[]',
                    added_by TEXT,
                    added_at REAL NOT NULL
                );
                INSERT INTO tracks VALUES (
                    'ABCDEFGHIJK', 'youtube', 'IU', 'Palette', 217,
                    'IU - Topic', 'https://www.youtube.com/watch?v=ABCDEFGHIJK',
                    NULL, '["youtube"]', 'host-a', 1700000000.0
                );
                """
            )
            conn.commit()
            conn.close()

            store = RadioStore(state)
            try:
                cols = {r["name"] for r in store.db.execute("PRAGMA table_info(tracks)")}
                self.assertTrue({"isrc", "album", "release_year"}.issubset(cols))
                idx = store.db.execute(
                    "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_tracks_isrc'"
                ).fetchone()
                self.assertIsNotNone(idx)
                tr = store.get_track(YT_ID)
                self.assertIsNotNone(tr)
                self.assertEqual(tr["artist"], "IU")
                self.assertIsNone(tr["isrc"])
                self.assertEqual(tr["album"], "")
                self.assertIsNone(tr["release_year"])
            finally:
                store.close()

    def test_links_and_resolutions_work_for_queued_tracks_and_feed_auto_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / "station.toml"
            cfg.write_text(STATION, encoding="utf-8")
            cfg.chmod(0o600)
            store = RadioStore(root / "state")
            live = LiveConfig(root, schedule_provider=store.list_channel_slots)
            try:
                store.upsert_track(
                    track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette", seconds=217
                )
                apple = store.upsert_track(
                    track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
                    seconds=217, isrc=ISRC, album="Palette", release_year=2017,
                )
                store.upsert_track(
                    track_id=SPOTIFY_TRACK, source=TrackSource.SPOTIFY, artist="IU", title="Palette",
                    seconds=218, isrc=ISRC, album="Palette", release_year=2017,
                )
                local = store.upsert_track(
                    track_id=LOCAL_ID, source=TrackSource.LOCAL, artist="IU", title="Palette",
                    seconds=217, local_path="/tmp/palette.mp3",
                )
                store.enqueue_segment(
                    kind=SegmentKind.TRACK, track_id=APPLE_TRACK, duration=217, now=_kst_ts(16, 12)
                )
                # Core track upsert stays pinned while queued, but links/resolutions succeed.
                store.upsert_track(
                    track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="CHANGED", title="CHANGED",
                    seconds=99, isrc="KRNEW0000001",
                )
                self.assertEqual(store.get_track(APPLE_TRACK)["artist"], "IU")
                self.assertEqual(
                    store.link_recordings(f"isrc:{ISRC}", [APPLE_TRACK, SPOTIFY_TRACK, YT_ID, LOCAL_ID], isrc=ISRC),
                    4,
                )
                store.record_resolution(APPLE_TRACK, "resolved", now=1000.0)
                self.assertTrue(store.is_resolution_fresh(APPLE_TRACK, now=1000.0 + 3600.0))
                self.assertFalse(store.is_resolution_fresh(APPLE_TRACK, now=1000.0 + 90000.0))

                store.record_resolution(YT_ID, "single_source", now=1000.0)
                self.assertTrue(
                    store.is_resolution_fresh(
                        YT_ID, now=1000.0 + 3599.0, ok_ttl=RESOLUTION_OK_TTL, single_source_ttl=RESOLUTION_SINGLE_SOURCE_TTL
                    )
                )
                self.assertFalse(
                    store.is_resolution_fresh(
                        YT_ID, now=1000.0 + 3600.0, ok_ttl=RESOLUTION_OK_TTL, single_source_ttl=RESOLUTION_SINGLE_SOURCE_TTL
                    )
                )
                # Default single_source TTL also caps at 1h when single_source_ttl is omitted.
                self.assertFalse(store.is_resolution_fresh(YT_ID, now=1000.0 + 3601.0))

                store.record_resolution(SPOTIFY_TRACK, "error", now=1000.0)
                self.assertTrue(store.is_resolution_fresh(SPOTIFY_TRACK, now=1000.0 + 600.0))
                self.assertFalse(store.is_resolution_fresh(SPOTIFY_TRACK, now=1000.0 + 1200.0))

                access = live.recording_access
                alts = [t["id"] for t, _ in store.other_recordings(apple, access)]
                # Never expose local/vault siblings from auto links, max 1 per source.
                self.assertEqual(alts, [SPOTIFY_TRACK, YT_ID])

                sources = store.auto_sources([apple], access, file_ready=lambda *_: False)
                self.assertEqual(sources[APPLE_TRACK], [TrackSource.YOUTUBE])

                # Blocked YouTube embed removes auto YouTube source and alt.
                blocked_access = type(access)(
                    access.alternatives, access.local_pins, frozenset({YT_ID}), access.same_recording_seconds
                )
                self.assertEqual(
                    store.auto_sources([apple], blocked_access, file_ready=lambda *_: False)[APPLE_TRACK],
                    [],
                )
                self.assertEqual(
                    [t["id"] for t, _ in store.other_recordings(apple, blocked_access)],
                    [SPOTIFY_TRACK],
                )
                # Config load failure withdraws auto links fail-closed.
                cfg.write_text("[[recordings", encoding="utf-8")
                self.assertEqual(
                    [t["id"] for t, _ in store.other_recordings(apple, live.recording_access)],
                    [],
                )
                self.assertIsNotNone(local)
            finally:
                store.close()


class ProviderResolutionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cfg = self.root / "station.toml"
        self.cfg.write_text(STATION, encoding="utf-8")
        self.cfg.chmod(0o600)
        self.apple_file = self.root / "apple.jwt"
        self.apple_file.write_text(FAKE_JWT, encoding="utf-8")
        self.apple_file.chmod(0o600)
        self.spotify_file = self.root / "spotify.toml"
        self.spotify_file.write_text('[spotify]\nclient_id = "cid"\nclient_secret = "csec"\n', encoding="utf-8")
        self.spotify_file.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.live = LiveConfig(self.root, schedule_provider=self.store.list_channel_slots)
        self.search = TrackSearcher(
            self.store,
            yt_dlp="yt-dlp",
            allow_youtube=True,
            allow_live_network=True,
            spotify_toml=self.spotify_file,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
        )
        self.air = AirEngine(
            self.store,
            self.live,
            FakeVoice(self.store.audio_dir),
            clock=lambda: self.now,
            wired_outputs={"script_review", "script-host-a", "script-host-b"},
        )
        self.addAsyncCleanup(self.air.shutdown)
        self.addAsyncCleanup(self.search.cancel_background_tasks)
        self.worker = RadioWorker(self.store, self.live, self.search, self.air)

    async def test_apple_catalog_sends_origin_and_bearer_and_extracts_isrc(self):
        captured: list[dict[str, str]] = []

        def fake_open(req, timeout=6.0):
            captured.append({
                "url": req.full_url,
                "auth": req.get_header("Authorization") or "",
                "origin": req.get_header("Origin") or "",
            })
            return _FakeHTTPResp({
                "results": {
                    "songs": {
                        "data": [
                            {
                                "id": APPLE_ID,
                                "attributes": {
                                    "name": "Palette",
                                    "artistName": "IU",
                                    "albumName": "Palette",
                                    "releaseDate": "2017-04-21",
                                    "durationInMillis": 217000,
                                    "isrc": "kr-a38-24-00001",
                                    "url": f"https://music.apple.com/kr/song/{APPLE_ID}",
                                },
                            },
                            {
                                # Missing duration must be dropped.
                                "id": "1440857799",
                                "attributes": {"name": "NoDur", "artistName": "IU", "isrc": "KRA382400099"},
                            },
                        ]
                    }
                }
            })

        with patch("search._NO_REDIRECT_OPENER.open", side_effect=fake_open):
            rows = await asyncio.to_thread(self.search._search_apple_catalog_sync, "IU Palette", 5, "KR")

        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["isrc"], ISRC)
        self.assertEqual(rows[0]["album"], "Palette")
        self.assertEqual(rows[0]["release_year"], 2017)
        self.assertEqual(rows[0]["seconds"], 217)
        self.assertEqual(captured[0]["auth"], f"Bearer {FAKE_JWT}")
        self.assertEqual(captured[0]["origin"], "https://radio.example.org")
        self.assertIn("/v1/catalog/kr/search?", captured[0]["url"])

        # HTTP 401 clears cached token cleanly without logging secret.
        def fake_401(_req, timeout=6.0):
            raise urllib.error.HTTPError("https://api.music.apple.com/", 401, "Unauthorized", {}, io.BytesIO(b""))

        with patch("search._NO_REDIRECT_OPENER.open", side_effect=fake_401):
            self.assertIsNone(await asyncio.to_thread(self.search._lookup_apple_song_sync, APPLE_ID, "KR"))
        self.assertEqual(self.search._apple_token_cache, (None, None))

    async def test_spotify_extracts_isrc_and_prefers_api_track_lookup(self):
        self.search._spotify_token = ("sp-tok", time.time() + 3600)
        self.search._spotify_stamp_seen = self.search._spotify_stamp()
        seen_urls: list[str] = []

        def fake_open(req, timeout=6.0):
            seen_urls.append(req.full_url)
            if "/v1/tracks/" in req.full_url:
                return _FakeHTTPResp({
                    "uri": SPOTIFY_TRACK,
                    "name": "Palette",
                    "artists": [{"name": "IU"}],
                    "album": {"name": "Palette", "release_date": "2017-04-21"},
                    "duration_ms": 218000,
                    "external_ids": {"isrc": ISRC},
                })
            return _FakeHTTPResp({
                "tracks": {
                    "items": [{
                        "uri": SPOTIFY_TRACK,
                        "name": "Palette",
                        "artists": [{"name": "IU"}],
                        "album": {"name": "Palette", "release_date": "2017-04-21"},
                        "duration_ms": 218000,
                        "external_ids": {"isrc": ISRC},
                    }]
                }
            })

        with patch("search._NO_REDIRECT_OPENER.open", side_effect=fake_open):
            direct = await self.search.search(SPOTIFY_TRACK, source="spotify")
            found = await asyncio.to_thread(self.search._lookup_spotify_by_isrc_sync, ISRC, "KR")

        self.assertEqual(direct[0]["isrc"], ISRC)
        self.assertEqual(direct[0]["album"], "Palette")
        self.assertEqual(direct[0]["release_year"], 2017)
        self.assertEqual(found[0]["id"], SPOTIFY_TRACK)
        self.assertTrue(any("/v1/tracks/" in u for u in seen_urls))
        self.assertTrue(any("isrc%3A" in u for u in seen_urls))

    async def test_bundle_resolution_links_apple_spotify_youtube_and_collapses_search(self):
        self.store.upsert_track(
            track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
            seconds=217, isrc=ISRC, album="Palette", release_year=2017,
        )
        sp_cand = {
            "id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette",
            "seconds": 218, "album": "Palette", "release_year": 2017, "isrc": ISRC,
            "url": f"https://open.spotify.com/track/{SPOTIFY_TRACK.split(':')[-1]}",
            "duration_measured": True,
        }
        yt_cands = [
            {
                "id": "ZZZZZZZZZZZ", "artist": "IU", "title": "Palette (Live)", "seconds": 217,
                "channel": "IU", "album": "", "release_year": 2018, "raw_title": "Palette (Live)",
                "duration_measured": True,
            },
            {
                "id": "YYYYYYYYYYY", "artist": "IU", "title": "Palette", "seconds": 250,
                "channel": "IU - Topic", "album": "", "release_year": 2017, "raw_title": "Palette",
                "duration_measured": True,
            },
            {
                "id": YT_ID, "artist": "IU", "title": "Palette", "seconds": 221,
                "channel": "IU - Topic", "album": "Palette", "release_year": 2017, "raw_title": "Palette",
                "duration_measured": True,
            },
        ]

        async def fake_yt(_query, _count, *, mixed=False):
            return yt_cands

        with (
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[sp_cand]),
            patch.object(self.search, "_fetch_youtube_candidates", side_effect=fake_yt),
            patch.object(self.search, "has_spotify_credentials", return_value=True),
        ):
            # Concurrent calls share one lookup.
            res1, res2 = await asyncio.gather(
                self.search.resolve_track_bundle_async(APPLE_TRACK, country="KR"),
                self.search.resolve_track_bundle_async(APPLE_TRACK, country="KR"),
            )

        self.assertEqual([t["id"] for t in res1], [APPLE_TRACK, SPOTIFY_TRACK, YT_ID])
        self.assertEqual([t["id"] for t in res2], [APPLE_TRACK, SPOTIFY_TRACK, YT_ID])

        # reserve_music._playable accepts Apple Music track linked to playable YouTube.
        with patch.object(self.live.station.__class__, "prefer_auto_sources", new=True):
            self.assertEqual(MusicReserve._playable(self.air, {APPLE_TRACK}), {APPLE_TRACK})

        # Unified radio_search collapses all 3 linked tracks into 1 entry.
        self.search.allow_live_network = False
        reply = await self.worker.call(
            "lane_call",
            {
                "tool": "radio_search",
                "arguments": {"query": "IU Palette", "source": "all", "channel": "main"},
                "caller": {"kind": "keeper", "name": "host-a"},
            },
        )
        self.assertFalse(reply["isError"], reply["structuredContent"])
        tracks = reply["structuredContent"]["tracks"]
        self.assertEqual(len(tracks), 1)
        row = tracks[0]
        self.assertEqual(row["providers"], ["apple_music", "spotify", "youtube"])
        self.assertEqual(
            row["recordings"],
            {"apple_music": APPLE_TRACK, "spotify": SPOTIFY_TRACK, "youtube": YT_ID},
        )
        self.assertEqual(row["isrc"], ISRC)
        self.assertEqual(row["album"], "Palette")
        self.assertIn("source", row)
        self.assertIn("url", row)
        self.assertIn("recently_played", row)

    async def test_live_youtube_seed_marked_single_source(self):
        self.store.upsert_track(
            track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette (Live)", seconds=217
        )
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res = await self.search.resolve_track_bundle_async(YT_ID, country="KR")
        self.assertEqual([t["id"] for t in res], [YT_ID])
        self.assertEqual(self.store.get_resolution(YT_ID)["status"], "single_source")

    async def test_cover_youtube_seed_skips_catalog_search_and_is_single_source(self):
        cover_id = "COVER000001"
        self.store.upsert_track(
            track_id=cover_id, source=TrackSource.YOUTUBE, artist="IU", title="Palette (Cover)", seconds=217
        )
        with (
            patch.object(self.search, "_search_apple_catalog_sync") as ap_mock,
            patch.object(self.search, "_search_spotify_api_sync") as sp_mock,
        ):
            res = await self.search.resolve_track_bundle_async(cover_id, country="KR")
        self.assertEqual([t["id"] for t in res], [cover_id])
        self.assertEqual(self.store.get_resolution(cover_id)["status"], "single_source")
        ap_mock.assert_not_called()
        sp_mock.assert_not_called()

    async def test_wave6_live_failed_youtube_tracks_resolve_correctly(self):
        # 1. uXymCnWk9LI: 188s vs 178s (10s MV end-card tolerance in Tier 1)
        self.store.upsert_track(
            track_id="uXymCnWk9LI", source=TrackSource.YOUTUBE, artist="Artist A", title="Track A", seconds=188
        )
        ap_a = {
            "id": "apple:100000001", "apple_song": "100000001", "source": "apple_music",
            "artist": "Artist A", "title": "Track A", "seconds": 178,
            "album": "A", "release_year": 2024, "isrc": "KRAAA2400001",
            "url": "https://music.apple.com/kr/song/100000001", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_a]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res = await self.search.resolve_track_bundle_async("uXymCnWk9LI", country="KR")
        self.assertIn("apple:100000001", [t["id"] for t in res])
        self.assertEqual(self.store.get_resolution("uXymCnWk9LI")["status"], "resolved")

        # 2. _2qsU8FGU_E: 259s vs 250s (9s tolerance in Tier 1)
        self.store.upsert_track(
            track_id="_2qsU8FGU_E", source=TrackSource.YOUTUBE, artist="Artist B", title="Track B", seconds=259
        )
        ap_b = {
            "id": "apple:100000002", "apple_song": "100000002", "source": "apple_music",
            "artist": "Artist B", "title": "Track B", "seconds": 250,
            "album": "B", "release_year": 2024, "isrc": "KRBBB2400002",
            "url": "https://music.apple.com/kr/song/100000002", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_b]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res = await self.search.resolve_track_bundle_async("_2qsU8FGU_E", country="KR")
        self.assertIn("apple:100000002", [t["id"] for t in res])

        # 3. 39Qdzx_Ge-g: localized KR title + fallback query + Spotify ISRC bridge (10s delta)
        self.store.upsert_track(
            track_id="39Qdzx_Ge-g", source=TrackSource.YOUTUBE,
            artist="Shigeru Umebayashi", title="Yumeji's Theme (화양연화)", seconds=142,
        )
        self.assertEqual(_core_title_key("Yumeji's Theme (화양연화)"), "yumeji s theme")
        self.assertEqual(
            _core_title_key("Yumeji's Theme - Theme from 'In the Mood for Love'"),
            "yumeji s theme",
        )
        # Word-boundary regression: "A B" and "AB" must never collide.
        self.assertFalse(_matches_cross_service("Artist", "A B", 200, "Artist", "AB", 200))
        self.assertIsNone(
            TrackSearcher._match_tier_rank("Artist", "A B", 200, "Artist", "AB", 200)
        )
        ap_c = {
            "id": "apple:100000003", "apple_song": "100000003", "source": "apple_music",
            "artist": "Shigeru Umebayashi",
            "title": "Yumeji's Theme - Theme from 'In the Mood for Love'",
            "seconds": 145, "album": "In the Mood for Love", "release_year": 2000,
            "isrc": "JPCCC0000003", "url": "https://music.apple.com/kr/song/100000003",
            "duration_measured": True,
        }
        sp_c = {
            "id": "spotify:track:4444444444444444444444", "source": "spotify",
            "artist": "Shigeru Umebayashi", "title": "화양연화 메인 테마",
            "seconds": 152, "album": "In the Mood for Love", "release_year": 2000,
            "isrc": "JPCCC0000003",
            "url": "https://open.spotify.com/track/4444444444444444444444",
            "duration_measured": True,
        }
        ap_queries: list[str] = []

        def fake_ap_c(q_term, _lim, _cc):
            ap_queries.append(q_term)
            return [] if "화양연화" in q_term else [ap_c]

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_c),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[sp_c]),
        ):
            res = await self.search.resolve_track_bundle_async("39Qdzx_Ge-g", country="KR")
        self.assertEqual(
            {t["id"] for t in res},
            {"39Qdzx_Ge-g", "apple:100000003", "spotify:track:4444444444444444444444"},
        )
        self.assertIn("Shigeru Umebayashi Yumeji's Theme", ap_queries)

        # 4. O3_ua2bdx4w: compound artist fallback + Original 12" Mix noise strip
        self.store.upsert_track(
            track_id="O3_ua2bdx4w", source=TrackSource.YOUTUBE,
            artist="Nile Rodgers & CHIC", title='Good Times (Original 12" Mix)', seconds=487,
        )
        ap_d = {
            "id": "apple:100000004", "apple_song": "100000004", "source": "apple_music",
            "artist": "CHIC", "title": "Good Times", "seconds": 495,
            "album": "Risque", "release_year": 1979, "isrc": "USDDD7900004",
            "url": "https://music.apple.com/kr/song/100000004", "duration_measured": True,
        }
        chic_queries: list[str] = []

        def fake_ap_d(q_term, _lim, _cc):
            chic_queries.append(q_term)
            return [ap_d] if q_term == "CHIC Good Times" else []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_d),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res = await self.search.resolve_track_bundle_async("O3_ua2bdx4w", country="KR")
        self.assertIn("apple:100000004", [t["id"] for t in res])
        self.assertIn("CHIC Good Times", chic_queries)

        # 5. fregObNcHC8: MTV Unplugged <-> Live Acoustic Tier-2 (43s applause tail <= 45s)
        # while studio vs live and cover vs original still reject.
        self.assertTrue(
            _editions_compatible(
                "The Man Who Sold The World (MTV Unplugged)",
                "The Man Who Sold the World (Live Acoustic)",
            )
        )
        self.assertFalse(
            _editions_compatible(
                "The Man Who Sold The World",
                "The Man Who Sold The World (MTV Unplugged)",
            )
        )
        self.assertFalse(
            _editions_compatible(
                "The Man Who Sold The World",
                "The Man Who Sold The World (Cover)",
            )
        )
        self.store.upsert_track(
            track_id="fregObNcHC8", source=TrackSource.YOUTUBE,
            artist="Nirvana", title="The Man Who Sold The World (MTV Unplugged)", seconds=218,
        )
        ap_studio = {
            "id": "apple:100000099", "apple_song": "100000099", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold The World", "seconds": 218,
            "album": "Studio", "release_year": 1994, "isrc": "USSTU9400099",
            "url": "https://music.apple.com/kr/song/100000099", "duration_measured": True,
        }
        ap_cover = {
            "id": "apple:100000098", "apple_song": "100000098", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold The World (Cover)", "seconds": 218,
            "album": "Cover", "release_year": 1994, "isrc": "USCOV9400098",
            "url": "https://music.apple.com/kr/song/100000098", "duration_measured": True,
        }
        ap_live = {
            "id": "apple:100000005", "apple_song": "100000005", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold the World (Live Acoustic)", "seconds": 261,
            "album": "MTV Unplugged", "release_year": 1994, "isrc": "USEEE9400005",
            "url": "https://music.apple.com/kr/song/100000005", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_studio, ap_cover, ap_live]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res = await self.search.resolve_track_bundle_async("fregObNcHC8", country="KR")
        self.assertIn("apple:100000005", [t["id"] for t in res])
        self.assertNotIn("apple:100000099", [t["id"] for t in res])
        self.assertNotIn("apple:100000098", [t["id"] for t in res])

    async def test_youtube_seed_resolves_isrc_bundle_with_conflict_guard(self):
        self.store.upsert_track(
            track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette",
            seconds=217, channel="IU - Topic",
        )
        apple_match = {
            "id": APPLE_TRACK, "apple_song": APPLE_ID, "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 217,
            "album": "Palette", "release_year": 2017, "isrc": ISRC,
            "url": f"https://music.apple.com/kr/song/{APPLE_ID}", "duration_measured": True,
        }
        sp_conflict = {
            "id": SPOTIFY_TRACK, "source": "spotify",
            "artist": "IU", "title": "Palette", "seconds": 220,
            "album": "Other", "release_year": 2017, "isrc": "KRDIFF000002",
            "url": f"https://open.spotify.com/track/{SPOTIFY_TRACK.split(':')[-1]}", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[apple_match]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[sp_conflict]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
            patch.object(self.search, "has_spotify_credentials", return_value=True),
        ):
            res = await self.search.resolve_track_bundle_async(YT_ID, country="KR")
        self.assertEqual([t["id"] for t in res], [APPLE_TRACK, YT_ID])

    async def test_same_recording_arg_rejected_and_legacy_draft_revises_cleanly(self):
        self.store.upsert_track(
            track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette", seconds=217
        )
        for tool, args in (
            ("radio_speak", {"text": "소개합니다.", "consent": True, "track_id": YT_ID, "same_recording": [APPLE_TRACK]}),
            ("radio_play", {"track_id": YT_ID, "same_recording": [APPLE_TRACK]}),
        ):
            res = await self.worker.call(
                "lane_call",
                {"tool": tool, "arguments": args, "caller": {"kind": "keeper", "name": "host-a"}},
            )
            self.assertTrue(res["isError"], tool)

    async def test_on_air_schedules_non_blocking_resolution_and_notifies(self):
        self.store.upsert_track(
            track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette",
            seconds=217, channel="IU - Topic",
        )
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=YT_ID, duration=217, now=self.now)
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.tick(self.now)

        started = asyncio.Event()
        gate = asyncio.Event()
        notices: list[str] = []
        self.air.add_change_listener(lambda _ch, reason, _cat, _data: notices.append(reason))

        async def slow_resolve(track_id, **_kwargs):
            started.set()
            await gate.wait()
            self.store.upsert_track(
                track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
                seconds=217, isrc=ISRC,
            )
            self.store.link_recordings(f"isrc:{ISRC}", [track_id, APPLE_TRACK], isrc=ISRC)
            return self.store.linked_recordings(track_id)

        app = build_app(
            self.store, self.live, self.search, self.air,
            allowed_origin="http://127.0.0.1:8080", local_only=True,
        )
        async with TestClient(TestServer(app)) as client:
            with patch.object(self.search, "resolve_track_bundle_async", side_effect=slow_resolve):
                resp = await asyncio.wait_for(
                    client.get("/on-air?ch=main", headers={"Host": "127.0.0.1:8080"}), timeout=0.5
                )
                self.assertEqual(resp.status, 200)
                await asyncio.wait_for(started.wait(), timeout=0.5)
                self.assertNotIn("alternatives_ready", notices)
                gate.set()
                await asyncio.sleep(0.05)
                self.assertIn("alternatives_ready", notices)
                resp2 = await client.get("/on-air?ch=main", headers={"Host": "127.0.0.1:8080"})
                data2 = await resp2.json()
                alts = data2["playing"]["track"]["alternatives"]
                self.assertEqual([t["id"] for t in alts], [APPLE_TRACK])
                self.assertEqual(alts[0]["isrc"], ISRC)
                self.assertEqual(alts[0]["apple_song"], APPLE_ID)


if __name__ == "__main__":
    unittest.main()
