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
    _artist_aliases,
    _artist_matches,
    _clean_artist_label,
    _core_title_key,
    _duration_close,
    _editions_compatible,
    _extract_bilingual_inner_title,
    _extract_feat_artist,
    _extract_youtube_meta,
    _is_cross_script_alias,
    _is_pure_title_noise,
    _matches_cross_service,
    _split_artist_title,
    _split_artist_tokens,
    _strip_leading_artist,
    _strip_title_noise,
    _unwrap_leading_quoted_title,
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

        def fake_ap_c(q_term, _lim, _cc, **_kwargs):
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

        def fake_ap_d(q_term, _lim, _cc, **_kwargs):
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
        # Compatible reissue with divergent ISRC within <= 5s keeps both providers.
        sp_reissue = {
            "id": SPOTIFY_TRACK, "source": "spotify",
            "artist": "IU", "title": "Palette", "seconds": 220,
            "album": "Compilation", "release_year": 2018, "isrc": "KRDIFF000002",
            "url": f"https://open.spotify.com/track/{SPOTIFY_TRACK.split(':')[-1]}", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[apple_match]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[sp_reissue]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
            patch.object(self.search, "has_spotify_credentials", return_value=True),
        ):
            res = await self.search.resolve_track_bundle_async(YT_ID, country="KR")
        self.assertEqual([t["id"] for t in res], [APPLE_TRACK, SPOTIFY_TRACK, YT_ID])

        # Divergent ISRC differing by > 5s drops the farther candidate.
        yt_far = "FARISRC0001"
        apple_far_id = "1440857792"
        apple_far = {
            **apple_match,
            "id": f"apple:{apple_far_id}",
            "apple_song": apple_far_id,
            "isrc": "KRFAR2400009",
            "url": f"https://music.apple.com/kr/song/{apple_far_id}",
        }
        self.store.upsert_track(
            track_id=yt_far, source=TrackSource.YOUTUBE, artist="IU", title="Palette",
            seconds=217, channel="IU - Topic",
        )
        sp_far = {**sp_reissue, "id": "spotify:track:5555555555555555555555", "seconds": 224}
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[apple_far]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[sp_far]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
            patch.object(self.search, "has_spotify_credentials", return_value=True),
        ):
            res_far = await self.search.resolve_track_bundle_async(yt_far, country="KR")
        self.assertEqual([t["id"] for t in res_far], [f"apple:{apple_far_id}", yt_far])

    async def test_catalog_normalization_v2_overnight_cases_and_guards(self):
        # Pure helper checks (2A, 2B, 2C, 2E)
        self.assertEqual(_clean_artist_label("Slowdive Official"), "Slowdive")
        self.assertEqual(_clean_artist_label("IU - Topic"), "IU")
        self.assertEqual(_clean_artist_label("Artist VEVO"), "Artist")
        self.assertEqual(_artist_aliases("이지금 [IU Official]"), ["IU"])
        self.assertTrue(_artist_matches("Slowdive Official", "Slowdive"))
        self.assertTrue(_artist_matches("이지금 [IU Official]", "IU"))
        self.assertFalse(_artist_matches("Artist [Official]", "Official"))
        self.assertEqual(
            _strip_leading_artist("Henry Mancini", 'Henry Mancini "Moon River" (Official Visualizer)'),
            "Moon River",
        )
        self.assertEqual(
            _strip_leading_artist("Henry Mancini", 'Henry Mancini "Moon River" (Live)'),
            "Moon River (Live)",
        )
        self.assertEqual(_strip_leading_artist("Bad Company", "Bad Company"), "Bad Company")
        self.assertEqual(
            _strip_leading_artist("Bad Company", "Bad Company (Official Audio)"),
            "Bad Company (Official Audio)",
        )
        self.assertEqual(_strip_leading_artist("Henry Mancini", "Henry Mancini 'Don't'"), "Don't")
        self.assertEqual(
            _strip_leading_artist("Henry Mancini", "Henry Mancini 'Don't' (Official Audio)"),
            "Don't",
        )
        self.assertEqual(_strip_leading_artist("Henry Mancini", "Henry Mancini 'Don't"), "'Don't")
        self.assertEqual(
            _extract_bilingual_inner_title("Meaning of you (너의 의미 (feat. 김창완))"),
            "너의 의미",
        )
        self.assertEqual(
            _extract_bilingual_inner_title("Song (너의 의미 (feat. A (B)))"),
            "너의 의미",
        )
        self.assertIsNone(_extract_bilingual_inner_title("Palette (라이브)"))
        # Linear-time regression guards against adversarial artist noise strings.
        for bad, expected in (
            ("a" * 5000 + " " * 5000 + "x", "a" * 5000 + " " * 5000 + "x"),
            ("A" + " " * 2000 + "Official" + " " * 2000 + "x", "A" + " " * 2000 + "Official" + " " * 2000 + "x"),
            ("a" + " Official" * 2000, "a"),
            ("[" * 5000 + "a", "[" * 5000 + "a"),
        ):
            t0 = time.perf_counter()
            self.assertEqual(_clean_artist_label(bad), expected)
            self.assertEqual(_artist_aliases(bad), [])
            self.assertLess(time.perf_counter() - t0, 0.2)

        # 1. GAFwrXOsL68: Reversed <Title> - <Artist> YouTube fallback (321s vs 320.5s)
        self.store.upsert_track(
            track_id="GAFwrXOsL68", source=TrackSource.YOUTUBE,
            artist="Space Song", title="Beach House (OFFICIAL AUDIO)", seconds=321, channel="IndieVault",
        )
        ap_space = {
            "id": "apple:200000001", "apple_song": "200000001", "source": "apple_music",
            "artist": "Beach House", "title": "Space Song", "seconds": 321,
            "album": "Depression Cherry", "release_year": 2015, "isrc": "USBBB1500001",
            "url": "https://music.apple.com/kr/song/200000001", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_space]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_space = await self.search.resolve_track_bundle_async("GAFwrXOsL68", country="KR")
        self.assertIn("apple:200000001", [t["id"] for t in res_space])

        # Topic channel must NOT trigger reversed <Title> - <Artist> fallback.
        self.store.upsert_track(
            track_id="TOPICREV001", source=TrackSource.YOUTUBE,
            artist="Space Song", title="Beach House (OFFICIAL AUDIO)", seconds=321, channel="Space Song - Topic",
        )
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_space]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res_topic = await self.search.resolve_track_bundle_async("TOPICREV001", country="KR")
        self.assertEqual([t["id"] for t in res_topic], ["TOPICREV001"])

        # 2. CYcSiHRPYKA: Henry Mancini "Moon River" leading artist + KR localized ISRC bridge
        self.store.upsert_track(
            track_id="CYcSiHRPYKA", source=TrackSource.YOUTUBE,
            artist="Henry Mancini", title='Henry Mancini "Moon River" (Official Visualizer)',
            seconds=163, channel="Henry Mancini Official",
        )
        ap_moon = {
            "id": "apple:200000002", "apple_song": "200000002", "source": "apple_music",
            "artist": "Henry Mancini", "title": "Moon River", "seconds": 162,
            "album": "Breakfast at Tiffany's", "release_year": 1961, "isrc": "USMRC6100002",
            "url": "https://music.apple.com/kr/song/200000002", "duration_measured": True,
        }
        sp_moon = {
            "id": "spotify:track:6666666666666666666666", "source": "spotify",
            "artist": "헨리 맨시니", "title": "문 리버", "seconds": 162,
            "album": "티파니에서 아침을", "release_year": 1961, "isrc": "USMRC6100002",
            "url": "https://open.spotify.com/track/6666666666666666666666", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_moon]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[sp_moon]),
        ):
            res_moon = await self.search.resolve_track_bundle_async("CYcSiHRPYKA", country="KR")
        self.assertEqual(
            {t["id"] for t in res_moon},
            {"CYcSiHRPYKA", "apple:200000002", "spotify:track:6666666666666666666666"},
        )

        # 3. UYsOVrrDwNE: The Delfonics compilation ISRC divergence + Spotify->Apple clean fallback
        self.store.upsert_track(
            track_id="UYsOVrrDwNE", source=TrackSource.YOUTUBE,
            artist="The Delfonics", title="Didn't I (Blow Your Mind This Time) (Official Audio)",
            seconds=199, channel="The Delfonics - Topic",
        )
        sp_delf = {
            "id": "spotify:track:7777777777777777777777", "source": "spotify",
            "artist": "The Delfonics", "title": "Didn't I (Blow Your Mind This Time)", "seconds": 199,
            "album": "Compilation", "release_year": 2005, "isrc": "FR6V82593539",
            "url": "https://open.spotify.com/track/7777777777777777777777", "duration_measured": True,
        }
        ap_delf = {
            "id": "apple:200000003", "apple_song": "200000003", "source": "apple_music",
            "artist": "The Delfonics", "title": "Didn't I (Blow Your Mind This Time)", "seconds": 199,
            "album": "The Delfonics", "release_year": 1970, "isrc": "USAR19700271",
            "url": "https://music.apple.com/kr/song/200000003", "duration_measured": True,
        }
        ap_delf_queries: list[str] = []

        def fake_ap_delf(q_term, _lim, _cc, **_kwargs):
            ap_delf_queries.append(q_term)
            return [ap_delf] if q_term == "The Delfonics Didn't I (Blow Your Mind This Time)" else []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_delf),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[sp_delf]),
            patch.object(self.search, "_lookup_apple_by_isrc_checked_sync", return_value=[]),
        ):
            res_delf = await self.search.resolve_track_bundle_async("UYsOVrrDwNE", country="KR")
        self.assertEqual(
            {t["id"] for t in res_delf},
            {"UYsOVrrDwNE", "apple:200000003", "spotify:track:7777777777777777777777"},
        )
        self.assertIn("The Delfonics Didn't I (Blow Your Mind This Time)", ap_delf_queries)

        # 4. 0lHSzO-fUHU: Slowdive Official + (Mixed) Tier-2 exact match (294s vs 271s) while Remix rejects
        self.store.upsert_track(
            track_id="0lHSzO-fUHU", source=TrackSource.YOUTUBE,
            artist="Slowdive Official", title="Sugar For The Pill (Mixed)",
            seconds=294, channel="Slowdive Official",
        )
        ap_slow_remix = {
            "id": "apple:200000099", "apple_song": "200000099", "source": "apple_music",
            "artist": "Slowdive", "title": "Sugar for the Pill (Remix)", "seconds": 294,
            "album": "Remix", "release_year": 2017, "isrc": "GBREM1700099",
            "url": "https://music.apple.com/kr/song/200000099", "duration_measured": True,
        }
        ap_slow = {
            "id": "apple:200000004", "apple_song": "200000004", "source": "apple_music",
            "artist": "Slowdive", "title": "Sugar for the Pill", "seconds": 271,
            "album": "Slowdive", "release_year": 2017, "isrc": "GBSLD1700004",
            "url": "https://music.apple.com/kr/song/200000004", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_slow_remix, ap_slow]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_slow = await self.search.resolve_track_bundle_async("0lHSzO-fUHU", country="KR")
        self.assertIn("apple:200000004", [t["id"] for t in res_slow])
        self.assertNotIn("apple:200000099", [t["id"] for t in res_slow])

        # 5. LajvR3lH1cg: 이지금 [IU Official] + bilingual Meaning of you (너의 의미 (feat. 김창완))
        self.store.upsert_track(
            track_id="LajvR3lH1cg", source=TrackSource.YOUTUBE,
            artist="이지금 [IU Official]", title="Meaning of you (너의 의미 (feat. 김창완))",
            seconds=195, channel="이지금 [IU Official]",
        )
        ap_iu = {
            "id": "apple:200000005", "apple_song": "200000005", "source": "apple_music",
            "artist": "IU", "title": "너의 의미 (feat. 김창완)", "seconds": 195,
            "album": "꽃갈피", "release_year": 2014, "isrc": "KRAIU1400005",
            "url": "https://music.apple.com/kr/song/200000005", "duration_measured": True,
        }
        iu_queries: list[str] = []

        def fake_ap_iu(q_term, _lim, _cc, **_kwargs):
            iu_queries.append(q_term)
            return [ap_iu] if q_term == "IU 너의 의미" else []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_iu),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_iu = await self.search.resolve_track_bundle_async("LajvR3lH1cg", country="KR")
        self.assertIn("apple:200000005", [t["id"] for t in res_iu])
        self.assertIn("IU 너의 의미", iu_queries)

        # Negative test: John Coltrane - Naima (430s vs 265s) must reject
        self.store.upsert_track(
            track_id="NAIMA000001", source=TrackSource.YOUTUBE,
            artist="John Coltrane", title="Naima", seconds=430, channel="JazzChannel",
        )
        ap_naima = {
            "id": "apple:200000097", "apple_song": "200000097", "source": "apple_music",
            "artist": "John Coltrane", "title": "Naima", "seconds": 265,
            "album": "Giant Steps", "release_year": 1960, "isrc": "USJAZ6000097",
            "url": "https://music.apple.com/kr/song/200000097", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_naima]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res_naima = await self.search.resolve_track_bundle_async("NAIMA000001", country="KR")
        self.assertEqual([t["id"] for t in res_naima], ["NAIMA000001"])

        # Negative/preservation test: self-titled song Bad Company - Bad Company stays intact
        self.store.upsert_track(
            track_id="BADCO000001", source=TrackSource.YOUTUBE,
            artist="Bad Company", title="Bad Company", seconds=290, channel="Bad Company - Topic",
        )
        ap_badco = {
            "id": "apple:200000006", "apple_song": "200000006", "source": "apple_music",
            "artist": "Bad Company", "title": "Bad Company", "seconds": 290,
            "album": "Bad Company", "release_year": 1974, "isrc": "USBC74000006",
            "url": "https://music.apple.com/kr/song/200000006", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_badco]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_badco = await self.search.resolve_track_bundle_async("BADCO000001", country="KR")
        self.assertIn("apple:200000006", [t["id"] for t in res_badco])

    async def test_catalog_normalization_v3_cases_and_guards(self):
        # 1. Portuguese/Spanish "oficial" artist noise (YacrKDzDJo4)
        self.assertEqual(_clean_artist_label("Tom Jobim Oficial"), "Tom Jobim")
        self.assertEqual(_clean_artist_label("Tom Jobim Oficial Music"), "Tom Jobim")
        self.assertEqual(_clean_artist_label("Tom Jobim Oficial Channel"), "Tom Jobim")
        self.assertEqual(_clean_artist_label("Tom Jobim Oficial YouTube"), "Tom Jobim")
        self.assertEqual(_clean_artist_label("Tom Jobim Oficial Artist Channel"), "Tom Jobim")
        self.assertEqual(_clean_artist_label("Oficial"), "")
        self.assertTrue(_artist_matches("Tom Jobim Oficial", "Tom Jobim"))

        # 2. (Single Version / Mono) / (Album Version / Stereo) noise (wdHYbyik-p4)
        # Also guards against false-matching "Mr." or period-less "Mr" (sKmGWPb5N3I) as karaoke.
        for karaoke_title in (
            "(MR)",
            "[MR]",
            "{MR}",
            "Palette (MR)",
            "Palette [MR]",
            "Palette {MR}",
            "Palette MR",
            "Palette - MR",
            "Palette (MR Version)",
            "Palette (MR Ver.)",
            "Palette (Live MR)",
            "Palette (mr/inst)",
            "Palette (MR 반주)",
            "Palette (MR제거)",
            "Palette MR 제거",
            "Palette MR 포함",
        ):
            with self.subTest(karaoke_title=karaoke_title):
                self.assertFalse(
                    _matches_cross_service("IU", "Palette", 217, "IU", karaoke_title, 217)
                )
        for non_karaoke_title in (
            "Me & Mr Jones",
            "Amy Winehouse - Me & Mr Jones",
            "AMY WINEHOUSE - ME & MR JONES",
            "Mr Jones",
            "Mr Blue Sky",
            "Mr. Brightside",
            "Mr. Tambourine Man",
            "MR. BIG",
        ):
            with self.subTest(non_karaoke_title=non_karaoke_title):
                self.assertTrue(
                    _matches_cross_service("Artist", non_karaoke_title, 210, "Artist", non_karaoke_title, 210)
                )
        self.assertEqual(
            _split_artist_tokens("Nile Rodgers x CHIC & Friends, Foo / Bar feat. Baz ft. Qux"),
            ["Nile Rodgers", "CHIC", "Friends", "Foo", "Bar", "Baz", "Qux"],
        )
        self.assertEqual(_split_artist_tokens("Malcolm X"), ["Malcolm X"])
        self.assertEqual(_split_artist_tokens("X Ambassadors"), ["X Ambassadors"])
        self.assertTrue(
            _matches_cross_service(
                "The Marvelettes", "Please Mr. Postman (Remastered)", 149,
                "The Marvelettes", "Please Mr. Postman (Single Version / Mono)", 149,
            )
        )
        self.assertEqual(
            _strip_title_noise("Please Mr. Postman (Remastered)"),
            _strip_title_noise("Please Mr. Postman (Single Version / Mono)"),
        )
        self.assertEqual(
            _strip_title_noise("Please Mr. Postman"),
            _strip_title_noise("Please Mr. Postman (Album Version / Stereo)"),
        )
        self.assertEqual(
            _strip_title_noise("Please Mr. Postman"),
            _strip_title_noise("Please Mr. Postman - Radio Version / Mono"),
        )
        self.store.upsert_track(
            track_id="wdHYbyik-p4", source=TrackSource.YOUTUBE,
            artist="The Marvelettes", title="Please Mr. Postman (Remastered)",
            seconds=149, channel="The Marvelettes - Topic",
        )
        ap_postman = {
            "id": "apple:300000001", "apple_song": "300000001", "source": "apple_music",
            "artist": "The Marvelettes", "title": "Please Mr. Postman (Single Version / Mono)",
            "seconds": 149, "album": "Motown", "release_year": 1961, "isrc": "USMOT6100001",
            "url": "https://music.apple.com/kr/song/300000001", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_postman]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_postman = await self.search.resolve_track_bundle_async("wdHYbyik-p4", country="KR")
        self.assertIn("apple:300000001", [t["id"] for t in res_postman])

        # 3. Iterative artist-part leading-prefix stripping + 『...』 quotes (U3e4AOd-DzE)
        self.assertEqual(
            _strip_leading_artist("옥상달빛 / Okdal", "옥상달빛 OKDAL 「수고했어, 오늘도」"),
            "수고했어, 오늘도",
        )
        self.assertEqual(
            _strip_leading_artist("옥상달빛 / Okdal", "옥상달빛 / OKDAL 「수고했어, 오늘도」"),
            "수고했어, 오늘도",
        )
        self.assertEqual(
            _strip_leading_artist("옥상달빛 / Okdal", "옥상달빛/OKDAL『수고했어, 오늘도』"),
            "수고했어, 오늘도",
        )
        self.assertEqual(
            _strip_leading_artist("옥상달빛 / Okdal", "옥상달빛 - OKDAL 『수고했어, 오늘도』 (Official Video)"),
            "수고했어, 오늘도",
        )
        # Preservation guards
        self.assertEqual(_strip_leading_artist("Okdal / 옥상달빛", "Okdal / 옥상달빛"), "Okdal / 옥상달빛")
        self.assertEqual(_strip_leading_artist("Okdal", "Okdal-ish Song"), "Okdal-ish Song")
        self.assertEqual(
            _strip_leading_artist("옥상달빛 / Okdal", "옥상달빛 OKDAL - (Official Audio)"),
            "옥상달빛 OKDAL - (Official Audio)",
        )
        self.assertEqual(_strip_leading_artist("Foo Bar", "Foo Bar - ..."), "Foo Bar - ...")

        # 4. Pure-noise right-hand title recovery (etSbOs3aUqI) + negative guards
        self.assertTrue(_is_pure_title_noise("Official Music Video"))
        self.assertTrue(_is_pure_title_noise("Single Version / Mono"))
        self.assertTrue(_is_pure_title_noise("Remastered"))
        self.assertFalse(_is_pure_title_noise("My Song"))
        self.assertFalse(_is_pure_title_noise("From Me to You"))
        self.assertFalse(_is_pure_title_noise("From Yesterday"))
        self.assertFalse(_is_pure_title_noise("Theme from New York"))
        self.assertFalse(_is_pure_title_noise("feat. Gary Jules"))
        self.assertFalse(_is_pure_title_noise("(From Yesterday)"))
        self.assertEqual(_extract_feat_artist('"Mad World" (feat. Gary Jules)'), "Gary Jules")
        self.assertEqual(_extract_feat_artist('"Mad World" ft. Gary Jules Official'), "Gary Jules")
        self.assertEqual(_extract_feat_artist("Defeat. Enemy"), "")
        self.assertEqual(
            _unwrap_leading_quoted_title('"Mad World" (feat. Gary Jules)'),
            "Mad World (feat. Gary Jules)",
        )
        self.assertEqual(
            _split_artist_title('"Mad World" (feat. Gary Jules) - Official Music Video', "Gary Jules Official"),
            ("Gary Jules", "Mad World (feat. Gary Jules)"),
        )
        self.assertEqual(
            _split_artist_title('"Mad World" (feat. Gary Jules) - Official Music Video', ""),
            ("Gary Jules", "Mad World (feat. Gary Jules)"),
        )
        # Negative guards: no channel and no feat -> leave untouched; "From ..." and Spotify sentinel stay intact
        self.assertEqual(
            _split_artist_title("Some Song - Official Music Video", ""),
            ("Some Song", "Official Music Video"),
        )
        self.assertEqual(
            _split_artist_title("The Beatles - From Me to You", "ClassicRock"),
            ("The Beatles", "From Me to You"),
        )
        self.assertEqual(
            _split_artist_title("Some Song - Remastered", "Spotify"),
            ("Some Song", "Remastered"),
        )
        self.store.upsert_track(
            track_id="etSbOs3aUqI", source=TrackSource.YOUTUBE,
            artist='"Mad World" (feat. Gary Jules)', title="Official Music Video",
            seconds=190, channel="Gary Jules Official",
        )
        ap_mad = {
            "id": "apple:208118932", "apple_song": "208118932", "source": "apple_music",
            "artist": "Michael Andrews & Gary Jules", "title": "Mad World",
            "seconds": 190, "album": "Donnie Darko", "release_year": 2001, "isrc": "USMAD0100001",
            "url": "https://music.apple.com/kr/song/208118932", "duration_measured": True,
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_mad]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_mad = await self.search.resolve_track_bundle_async("etSbOs3aUqI", country="KR")
        self.assertIn("apple:208118932", [t["id"] for t in res_mad])

        self.assertEqual(
            _split_artist_title('"Mad World" (feat. Gary Jules) - Official Music Video', "Some Random Channel"),
            ("Gary Jules", "Mad World (feat. Gary Jules)"),
        )
        self.store.upsert_track(
            track_id="FEATPRIO001", source=TrackSource.YOUTUBE,
            artist='"Mad World" (feat. Gary Jules)', title="Official Music Video",
            seconds=190, channel="Some Random Channel",
        )
        feat_prio_queries: list[str] = []

        def fake_ap_feat_prio(q_term, _lim, _cc, **_kwargs):
            feat_prio_queries.append(q_term)
            return [ap_mad] if q_term == "Gary Jules Mad World" else []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_feat_prio),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_feat_prio = await self.search.resolve_track_bundle_async("FEATPRIO001", country="KR")
        self.assertIn("apple:208118932", [t["id"] for t in res_feat_prio])
        self.assertTrue(all(q.startswith("Gary Jules ") for q in feat_prio_queries))
        self.assertFalse(any("Some Random Channel" in q for q in feat_prio_queries))

        # Repaired derivative-only title (Cover) must still skip resolution.
        self.store.upsert_track(
            track_id="COVNOISE001", source=TrackSource.YOUTUBE,
            artist='"Mad World" (Cover)', title="Official Music Video",
            seconds=190, channel="Some Channel",
        )
        with (
            patch.object(self.search, "_search_apple_catalog_sync") as mock_ap_cov,
            patch.object(self.search, "_search_spotify_api_sync") as mock_sp_cov,
        ):
            res_cov = await self.search.resolve_track_bundle_async("COVNOISE001", country="KR")
        self.assertEqual([t["id"] for t in res_cov], ["COVNOISE001"])
        mock_ap_cov.assert_not_called()
        mock_sp_cov.assert_not_called()

        # 5. channel artist alias on YouTube tracks (5cvg1qPoOXM) + Tier-2 negative guard
        self.store.upsert_track(
            track_id="5cvg1qPoOXM", source=TrackSource.YOUTUBE,
            artist="너드커넥션", title="좋은 밤 좋은 꿈",
            seconds=258, channel="NERD CONNECTION",
        )
        ap_nerd = {
            "id": "apple:1738889871", "apple_song": "1738889871", "source": "apple_music",
            "artist": "Nerd Connection", "title": "좋은 밤 좋은 꿈",
            "seconds": 266, "album": "New Century Masterpiece Cinema", "release_year": 2020, "isrc": "KRNRD2000001",
            "url": "https://music.apple.com/kr/song/1738889871", "duration_measured": True,
        }
        nerd_queries: list[str] = []

        def fake_ap_nerd(q_term, _lim, _cc, **_kwargs):
            nerd_queries.append(q_term)
            return [ap_nerd] if q_term == "NERD CONNECTION 좋은 밤 좋은 꿈" else []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_nerd),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_nerd = await self.search.resolve_track_bundle_async("5cvg1qPoOXM", country="KR")
        self.assertIn("apple:1738889871", [t["id"] for t in res_nerd])
        self.assertIn("NERD CONNECTION 좋은 밤 좋은 꿈", nerd_queries)

        # Negative guard: channel alias MUST NOT match Tier-2 (delta 32s <= 45s, > 15s)
        self.store.upsert_track(
            track_id="CHANTIER201", source=TrackSource.YOUTUBE,
            artist="너드커넥션", title="좋은 밤 좋은 꿈",
            seconds=258, channel="NERD CONNECTION",
        )
        ap_nerd_far = {**ap_nerd, "id": "apple:1738889872", "apple_song": "1738889872", "seconds": 290}
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_nerd_far]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res_nerd_far = await self.search.resolve_track_bundle_async("CHANTIER201", country="KR")
        self.assertEqual([t["id"] for t in res_nerd_far], ["CHANTIER201"])

        # Negative guard: same-script third-party channel alias must NOT match even at delta 0s.
        self.assertTrue(_is_cross_script_alias("너드커넥션", "NERD CONNECTION"))
        self.assertTrue(_is_cross_script_alias("NERD CONNECTION", "너드커넥션"))
        self.assertFalse(_is_cross_script_alias("Mad World", "ThirdPartyChannel"))
        self.assertFalse(_is_cross_script_alias("가나다", "라마바"))
        cand_third_party = {
            "id": "apple:1738889899", "apple_song": "1738889899", "source": "apple_music",
            "artist": "ThirdPartyChannel", "title": "Mad World",
            "seconds": 190, "album": "Single", "release_year": 2020, "isrc": "US3RD2000099",
            "url": "https://music.apple.com/kr/song/1738889899", "duration_measured": True,
        }
        self.assertIsNone(
            TrackSearcher._pick_catalog_match(
                "Mad World", "Mad World", 190, [cand_third_party], alt_artist="ThirdPartyChannel"
            )
        )
        # Cross-script alias is capped at tier2 so primary-artist tier1 always wins.
        cand_alias_exact = {**ap_nerd, "id": "apple:1738889881", "apple_song": "1738889881", "seconds": 258}
        cand_primary_t1 = {
            **ap_nerd, "id": "apple:1738889882", "apple_song": "1738889882",
            "artist": "너드커넥션", "seconds": 263,
        }
        self.assertEqual(
            TrackSearcher._pick_catalog_match(
                "너드커넥션", "좋은 밤 좋은 꿈", 258,
                [cand_alias_exact, cand_primary_t1], alt_artist="NERD CONNECTION",
            )["id"],
            "apple:1738889882",
        )
        self.store.upsert_track(
            track_id="THIRDPARTY1", source=TrackSource.YOUTUBE,
            artist="Mad World", title="Mad World",
            seconds=190, channel="ThirdPartyChannel",
        )
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[cand_third_party]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res_third_party = await self.search.resolve_track_bundle_async("THIRDPARTY1", country="KR")
        self.assertEqual([t["id"] for t in res_third_party], ["THIRDPARTY1"])

        # Query cap is 5 (1 primary + 4 fallbacks) so cross-script channel alias isn't displaced
        self.store.upsert_track(
            track_id="QCAP0000001", source=TrackSource.YOUTUBE,
            artist="Alpha & Beta", title="Alpha Beta Meaning of you (너의 의미 (feat. 김창완))",
            seconds=200, channel="감마 Official",
        )
        cap_queries: list[str] = []

        def fake_ap_cap(q_term, _lim, cc, **_kwargs):
            if cc == "KR":
                cap_queries.append(q_term)
            return []

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_ap_cap),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            await self.search.resolve_track_bundle_async("QCAP0000001", country="KR")
        self.assertEqual(len(cap_queries), 5)
        self.assertTrue(any(q.startswith("감마 ") for q in cap_queries))

        # 6. Apple US -> target storefront ISRC bridge (CYcSiHRPYKA) + exact-storefront guard
        self.store.upsert_track(
            track_id="USBRIDGE001", source=TrackSource.YOUTUBE,
            artist="Henry Mancini", title='Henry Mancini "Moon River" (Official Visualizer)',
            seconds=164, channel="Henry Mancini Official",
        )
        apple_urls: list[str] = []

        def fake_apple_get(url):
            apple_urls.append(url)
            if "/v1/catalog/kr/search" in url:
                return {"results": {"songs": {"data": []}}}
            if "/v1/catalog/us/search" in url:
                return {"results": {"songs": {"data": [{
                    "id": "999000111",
                    "attributes": {
                        "artistName": "Henry Mancini",
                        "name": "Moon River",
                        "durationInMillis": 163000,
                        "isrc": "USRC18904293",
                        "url": "https://music.apple.com/us/song/999000111",
                    },
                }]}}}
            if "/v1/catalog/kr/songs?filter%5Bisrc%5D=USRC18904293" in url:
                return {"data": [{
                    "id": "306677750",
                    "attributes": {
                        "artistName": "헨리 맨시니",
                        "name": "Moon River",
                        "durationInMillis": 163000,
                        "isrc": "USRC18904293",
                        "url": "https://music.apple.com/kr/song/306677750",
                    },
                }]}
            return {"data": []}

        with (
            patch.object(self.search, "_apple_get_json_sync", side_effect=fake_apple_get),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_bridge = await self.search.resolve_track_bundle_async("USBRIDGE001", country="KR")
        self.assertIn("apple:306677750", [t["id"] for t in res_bridge])
        self.assertNotIn("apple:999000111", [t["id"] for t in res_bridge])

        # Negative guard: US hit NOT available in KR must NOT fall back to /v1/catalog/us/songs or commit US ID
        self.store.upsert_track(
            track_id="USONLY00001", source=TrackSource.YOUTUBE,
            artist="Rare Artist", title="Rare Song",
            seconds=180, channel="Rare Artist Official",
        )
        us_only_urls: list[str] = []

        def fake_apple_us_only(url):
            us_only_urls.append(url)
            if "/v1/catalog/kr/search" in url:
                return {"results": {"songs": {"data": []}}}
            if "/v1/catalog/us/search" in url:
                return {"results": {"songs": {"data": [{
                    "id": "999000222",
                    "attributes": {
                        "artistName": "Rare Artist",
                        "name": "Rare Song",
                        "durationInMillis": 180000,
                        "isrc": "USONL9900222",
                        "url": "https://music.apple.com/us/song/999000222",
                    },
                }]}}}
            if "/v1/catalog/kr/songs?filter%5Bisrc%5D=USONL9900222" in url:
                return {"data": []}
            if "/v1/catalog/us/songs?filter%5Bisrc%5D=USONL9900222" in url:
                return {"data": [{
                    "id": "999000222",
                    "attributes": {
                        "artistName": "Rare Artist",
                        "name": "Rare Song",
                        "durationInMillis": 180000,
                        "isrc": "USONL9900222",
                        "url": "https://music.apple.com/us/song/999000222",
                    },
                }]}
            return {"data": []}

        with (
            patch.object(self.search, "_apple_get_json_sync", side_effect=fake_apple_us_only),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
        ):
            res_us_only = await self.search.resolve_track_bundle_async("USONLY00001", country="KR")
        self.assertEqual([t["id"] for t in res_us_only], ["USONLY00001"])
        self.assertFalse(any("/v1/catalog/us/songs" in u for u in us_only_urls))

        # Adversarial O(n) linear-time guards (< 50ms each)
        adv_artist = "/".join(f"p{i}" for i in range(400))
        adv_cases = [
            ("clean_oficial", lambda: _clean_artist_label("a" + " Oficial" * 2000)),
            ("strip_many_parts", lambda: _strip_leading_artist(adv_artist, " ".join(f"p{i}" for i in range(20)) + " song")),
            ("strip_repeated", lambda: _strip_leading_artist("aa/" * 500, "aa " * 500 + "song")),
            ("pure_noise_spaces", lambda: _is_pure_title_noise("Single Version" + " " * 5000 + "x")),
            ("feat_spaces", lambda: _extract_feat_artist(" " * 5000 + "feat. " + "(" * 5000)),
            ("noise_bracket_spaces", lambda: _strip_title_noise("(Single Version" + " " * 5000 + "x")),
            ("dash_qual_spaces", lambda: _strip_title_noise("Song - Single Version" + " " * 5000 + "/ mono")),
            ("artist_split_spaces", lambda: _artist_matches("a" + " " * 5000 + "x", "b")),
            ("trailing_spaces_x", lambda: _strip_title_noise("a" + " " * 5000 + "x")),
            ("core_unclosed_parens_10k", lambda: _core_title_key("(" * 10000 + "a")),
        ]
        for label, fn in adv_cases:
            t0 = time.perf_counter()
            fn()
            elapsed_ms = (time.perf_counter() - t0) * 1000.0
            self.assertLess(elapsed_ms, 50.0, f"{label} took {elapsed_ms:.2f}ms")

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

    async def test_storefront_apple_song_cache_coalescing_exclude_and_us_bridge(self):
        track = self.store.upsert_track(
            track_id="SFBRIDGE001", source=TrackSource.YOUTUBE,
            artist="Henry Mancini", title='Henry Mancini "Moon River" (Official Visualizer)',
            seconds=164, channel="Henry Mancini Official",
        )
        # Ensure we test Python fallback path deterministically even if binary exists on PATH
        search = TrackSearcher(
            self.store,
            yt_dlp="yt-dlp",
            allow_youtube=True,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=None,
        )
        search._recording_decider = None

        calls: list[str] = []

        def fake_apple_get(url):
            calls.append(url)
            if "/v1/catalog/kr/search" in url:
                return {"results": {"songs": {"data": []}}}
            if "/v1/catalog/us/search" in url:
                return {"results": {"songs": {"data": [{
                    "id": "999000111",
                    "attributes": {
                        "artistName": "Henry Mancini",
                        "name": "Moon River",
                        "durationInMillis": 163000,
                        "isrc": "USRC18904293",
                    },
                }]}}}
            if "/v1/catalog/kr/songs?filter%5Bisrc%5D=USRC18904293" in url:
                return {"data": [{
                    "id": "306677750",
                    "attributes": {
                        "artistName": "헨리 맨시니",
                        "name": "Moon River",
                        "durationInMillis": 163000,
                        "isrc": "USRC18904293",
                    },
                }]}
            return {"data": []}

        # Storefront-aware Apple URL generated when item lacks attributes.url
        parsed_kr = TrackSearcher._parse_apple_song_item({
            "id": "306677750",
            "attributes": {"artistName": "헨리 맨시니", "name": "Moon River", "durationInMillis": 163000},
        }, "kr")
        self.assertEqual(parsed_kr["url"], "https://music.apple.com/kr/song/306677750")

        with patch.object(search, "_apple_get_json_sync", side_effect=fake_apple_get):
            # Single-flight coalescing: two concurrent calls trigger one upstream wave
            r1, r2 = await asyncio.gather(
                search.resolve_apple_song_for_storefront_async(track, country="KR"),
                search.resolve_apple_song_for_storefront_async(track, country="KR"),
            )
            self.assertEqual(r1, {"apple_song": "306677750", "seconds": 163, "storefront": "kr"})
            self.assertEqual(r2, r1)
            first_count = len(calls)
            self.assertGreater(first_count, 0)

            # Cached hit triggers zero extra calls
            r3 = await search.resolve_apple_song_for_storefront_async(track, country="KR")
            self.assertEqual(r3, r1)
            self.assertEqual(len(calls), first_count)

            # Excluding the only KR ID yields None (separate cache key, no SQLite mutation)
            r_excl = await search.resolve_apple_song_for_storefront_async(
                track, country="KR", exclude_song_id="306677750"
            )
            self.assertIsNone(r_excl)
            self.assertIsNone(self.store.get_track("apple:306677750"))

        # _verify_apple_lookup_sync uses storefront returned by iTunes lookup
        def fake_itunes_get(url, timeout=6.0):
            return {
                "results": [{
                    "wrapperType": "track",
                    "trackId": "1440857781",
                    "artistName": "Artist",
                    "trackName": "Song",
                    "trackTimeMillis": 200000,
                }]
            }

        with (
            patch.object(search, "has_apple_credentials", return_value=False),
            patch("search._http_get_json_sync", side_effect=fake_itunes_get),
        ):
            jp = search._verify_apple_lookup_sync("1440857781", "JP")
            self.assertEqual(jp["url"], "https://music.apple.com/jp/song/1440857781")

    async def test_storefront_apple_song_uses_recording_decider_when_available(self):
        track = self.store.upsert_track(
            track_id="DECIDER0001", source=TrackSource.YOUTUBE,
            artist="IU", title="Palette", seconds=217, channel="IU - Topic",
        )

        class FakeDecider:
            def __init__(self):
                self.plan_calls = 0
                self.select_calls = 0
                self.closed = False

            async def plan(self, _ref):
                self.plan_calls += 1
                return {"plan": {
                    "effective_artist": "IU",
                    "effective_title": "Palette",
                    "channel_alias": None,
                    "swapped_credit": None,
                    "queries": ["IU Palette"],
                    "us_bridge_query": None,
                }}

            async def select(self, _ref, candidates, *, excluded_ids=(), preferred_isrc=None):
                self.select_calls += 1
                assert "111" not in [c["id"] for c in candidates]
                assert list(excluded_ids) == ["111"]
                m = {
                    "id": "222", "tier": "tier_1", "rank": 0, "duration_delta_s": 0,
                    "artist_evidence": "primary_artist", "title_evidence": "exact_normalized", "isrc": None,
                }
                return {"winner": m, "evaluations": [{"id": "222", "accepted": m}]}

            async def close(self):
                self.closed = True

        decider = FakeDecider()
        search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=decider,
        )
        rows = [
            {"apple_song": "111", "artist": "IU", "title": "Palette", "seconds": 217, "isrc": None, "duration_measured": True},
            {"apple_song": "222", "artist": "IU", "title": "Palette", "seconds": 217, "isrc": None, "duration_measured": True},
        ]
        with patch.object(search, "_search_apple_catalog_sync", return_value=rows):
            res = await search.resolve_apple_song_for_storefront_async(track, country="KR", exclude_song_id="111")
        self.assertEqual(res, {"apple_song": "222", "seconds": 217, "storefront": "kr"})
        self.assertEqual(decider.plan_calls, 1)
        self.assertEqual(decider.select_calls, 1)
        await search.cancel_background_tasks()
        self.assertTrue(decider.closed)

    async def test_storefront_apple_song_unmeasured_and_isrc_error_not_cached(self):
        search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=None,
        )
        search._recording_decider = None

        # P2-2: Unmeasured track with placeholder duration must NOT match via Step 1 ISRC.
        unmeasured = self.store.upsert_track(
            track_id="spotify:track:1111111111111111111111", source=TrackSource.SPOTIFY,
            artist="Artist", title="Song", seconds=210, isrc="KRA382400099",
        )
        search._unmeasured_ids.add(unmeasured["id"])
        with patch.object(search, "_lookup_apple_by_isrc_checked_sync") as mock_isrc:
            self.assertIsNone(await search.resolve_apple_song_for_storefront_async(unmeasured, country="KR"))
            mock_isrc.assert_not_called()

        # P2-1 (Step 1): transient HTTP/network error in ISRC lookup must NOT cache negative miss.
        err_track = self.store.upsert_track(
            track_id="spotify:track:2222222222222222222222", source=TrackSource.SPOTIFY,
            artist="Artist", title="TransientSong", seconds=200, isrc="KRA382400088",
        )
        isrc_calls = 0

        def fake_isrc_then_ok(_isrc, _cc, *, exact_storefront=False):
            nonlocal isrc_calls
            isrc_calls += 1
            if isrc_calls == 1:
                return None
            return [{"apple_song": "556677", "seconds": 200, "isrc": "KRA382400088", "duration_measured": True}]

        with (
            patch.object(search, "_lookup_apple_by_isrc_checked_sync", side_effect=fake_isrc_then_ok),
            patch.object(search, "_search_apple_catalog_sync", return_value=[]),
        ):
            self.assertIsNone(await search.resolve_apple_song_for_storefront_async(err_track, country="KR"))
            hit = await search.resolve_apple_song_for_storefront_async(err_track, country="KR")
            self.assertEqual(hit, {"apple_song": "556677", "seconds": 200, "storefront": "kr"})
            self.assertEqual(isrc_calls, 2)

        # P2-1 (Step 3): transient error on US->KR ISRC bridge must NOT cache negative miss.
        bridge_track = self.store.upsert_track(
            track_id="BRGERR00001", source=TrackSource.YOUTUBE,
            artist="BridgeErr", title="Song", seconds=180, channel="BridgeErr Official",
        )
        bridge_calls = 0

        def fake_bridge_isrc(_isrc, _cc, *, exact_storefront=False):
            nonlocal bridge_calls
            bridge_calls += 1
            if bridge_calls == 1:
                return None
            return [{"apple_song": "889900", "seconds": 180, "isrc": "USBRG0000001", "duration_measured": True}]

        def fake_search_bridge(_q, _lim, cc, *, exact_storefront=False):
            if cc.upper() == "US":
                return [{"apple_song": "999000", "artist": "BridgeErr", "title": "Song", "seconds": 180, "isrc": "USBRG0000001", "duration_measured": True}]
            return []

        with (
            patch.object(search, "_search_apple_catalog_sync", side_effect=fake_search_bridge),
            patch.object(search, "_lookup_apple_by_isrc_checked_sync", side_effect=fake_bridge_isrc),
        ):
            self.assertIsNone(await search.resolve_apple_song_for_storefront_async(bridge_track, country="KR"))
            hit2 = await search.resolve_apple_song_for_storefront_async(bridge_track, country="KR")
            self.assertEqual(hit2, {"apple_song": "889900", "seconds": 180, "storefront": "kr"})
            self.assertEqual(bridge_calls, 2)

    async def test_storefront_apple_song_sold_under_another_recording_code(self):
        code = "KRA382400077"
        reissue = {
            "apple_song": "777001", "artist": "IU", "title": "Palette", "seconds": 217,
            "isrc": "KRA382400099", "duration_measured": True,
        }
        live = {**reissue, "apple_song": "777002", "title": "Palette (Live)", "isrc": "KRA382400100"}
        longer = {**reissue, "apple_song": "777003", "seconds": 260, "isrc": "KRA382400101"}

        def searcher(decider):
            search = TrackSearcher(
                self.store,
                allow_youtube=False,
                allow_live_network=True,
                apple_token_file=self.apple_file,
                apple_origin="https://radio.example.org",
                recording_decider=decider,
            )
            search._recording_decider = decider
            return search

        async def resolve(search, track_id, sold_under_the_code):
            track = self.store.upsert_track(
                track_id=track_id, source=TrackSource.SPOTIFY,
                artist="IU", title="Palette", seconds=217, isrc=code,
            )
            with (
                patch.object(search, "_lookup_apple_by_isrc_checked_sync", return_value=sold_under_the_code),
                patch.object(search, "_search_apple_catalog_sync", return_value=[live, longer, reissue]),
            ):
                return await search.resolve_apple_song_for_storefront_async(track, country="KR")

        found = {"apple_song": "777001", "seconds": 217, "storefront": "kr"}
        python_only = searcher(None)
        self.assertEqual(await resolve(python_only, "spotify:track:3333333333333333333331", []), found)
        # No answer about the code is not an answer that the storefront lacks it.
        self.assertIsNone(await resolve(python_only, "spotify:track:3333333333333333333332", None))

        asked = []

        class RecordingDecider:
            async def plan(self, _ref):
                return {"plan": {"queries": ["IU Palette"], "us_bridge_query": None}}

            async def select(self, ref, candidates, *, excluded_ids=(), preferred_isrc=None):
                asked.append((ref["isrc"], preferred_isrc))
                winner = next(c for c in candidates if c["id"] == "777001")
                return {"winner": {"id": winner["id"], "tier": "tier_1"}}

            async def close(self):
                pass

        self.assertEqual(
            await resolve(searcher(RecordingDecider()), "spotify:track:3333333333333333333333", []), found
        )
        self.assertEqual(asked, [(None, code)])

    async def test_storefront_apple_song_falls_through_on_decider_select_none(self):
        track = self.store.upsert_track(
            track_id="FALLTHRU001", source=TrackSource.YOUTUBE,
            artist="IU", title="Palette", seconds=217, channel="IU - Topic",
        )

        class DropSelectDecider:
            async def plan(self, _ref):
                return {"plan": {
                    "effective_artist": "IU",
                    "effective_title": "Palette",
                    "channel_alias": None,
                    "swapped_credit": None,
                    "queries": ["IU Palette", "IU Palette Fallback"],
                    "us_bridge_query": None,
                }}

            async def select(self, _ref, _cands, **_kw):
                return None

            async def close(self):
                pass

        search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=DropSelectDecider(),
        )
        rows = [{"apple_song": "222", "artist": "IU", "title": "Palette", "seconds": 217, "isrc": None, "duration_measured": True}]
        with patch.object(search, "_search_apple_catalog_sync", return_value=rows) as mock_search:
            res = await search.resolve_apple_song_for_storefront_async(track, country="KR")
        self.assertEqual(res, {"apple_song": "222", "seconds": 217, "storefront": "kr"})
        self.assertEqual(mock_search.call_count, 1)

    def test_editions_compatible_equivalence_laws(self):
        self.assertTrue(_editions_compatible("Song (Live)", "Song (Live Acoustic)"))
        self.assertTrue(_editions_compatible("Song (Live Acoustic)", "Song (Live)"))
        self.assertTrue(_editions_compatible("Song (Live)", "Song (Unplugged)"))
        self.assertTrue(_editions_compatible("Song (Unplugged)", "Song (Live)"))
        self.assertTrue(_editions_compatible("Song (Live Acoustic)", "Song (Unplugged)"))
        self.assertFalse(_editions_compatible("Song (Live)", "Song"))
        self.assertFalse(_editions_compatible("Song (Live)", "Song (Acoustic)"))
        self.assertFalse(_editions_compatible("Song (Live Remix)", "Song (Live)"))
        self.assertFalse(_editions_compatible("Song (Live Cover)", "Song (Live)"))

    async def test_bundle_delegates_to_recording_decider_and_handles_errors(self):
        def _match(cid: str, tier: str = "tier_1", isrc_val: str | None = None) -> dict:
            return {
                "id": cid, "tier": tier, "rank": 0, "duration_delta_s": 0,
                "artist_evidence": "primary_artist", "title_evidence": "exact_normalized", "isrc": isrc_val,
            }

        class BundleDecider:
            def __init__(self, *, plan_resp, select_fn, refused: str | None = None):
                self._plan_resp = plan_resp
                self._select_fn = select_fn
                self.refused = refused
                self.plan_refs: list[dict] = []
                self.select_calls: list[tuple[dict, list[dict], str | None]] = []

            async def plan(self, ref):
                self.plan_refs.append(ref)
                return self._plan_resp

            async def select(self, ref, candidates, *, excluded_ids=(), preferred_isrc=None):
                self.select_calls.append((ref, candidates, preferred_isrc))
                return self._select_fn(ref, candidates, preferred_isrc)

            async def close(self):
                pass

        # 1. Derivative rejection from decider.plan records single_source without searching.
        deriv_track = self.store.upsert_track(
            track_id="BNDDERIV001", source=TrackSource.YOUTUBE,
            artist="Singer", title="Song (Cover)", seconds=200,
        )
        deriv_decider = BundleDecider(
            plan_resp={"rejected": "derivative_only_reference"},
            select_fn=lambda *_a: None,
        )
        s_deriv = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=deriv_decider,
        )
        self.assertTrue(s_deriv.has_recording_decider())
        with (
            patch.object(s_deriv, "_search_apple_catalog_sync") as mock_ap,
            patch.object(s_deriv, "_search_spotify_api_sync") as mock_sp,
        ):
            res = await s_deriv.resolve_track_bundle_async(deriv_track["id"], country="KR")
        self.assertEqual([t["id"] for t in res], [deriv_track["id"]])
        self.assertEqual(len(deriv_decider.plan_refs), 1)
        self.assertEqual(self.store.get_resolution(deriv_track["id"])["status"], "single_source")
        mock_ap.assert_not_called()
        mock_sp.assert_not_called()

        # 2. Primary pool dedupe + Tier_2 deferred until post-loop + preferred_isrc forwarded to Spotify.
        main_track = self.store.upsert_track(
            track_id="BNDMAIN0001", source=TrackSource.YOUTUBE,
            artist="Artist", title="Track", seconds=200, channel="Artist - Topic",
        )
        ap_t2 = {
            "id": "apple:501", "apple_song": "501", "source": "apple_music",
            "artist": "Artist", "title": "Track", "seconds": 218, "isrc": "USAAA2400501",
            "url": "https://music.apple.com/kr/song/501", "duration_measured": True,
        }
        ap_t1 = {
            "id": "apple:502", "apple_song": "502", "source": "apple_music",
            "artist": "Artist", "title": "Track", "seconds": 200, "isrc": "USAAA2400502",
            "url": "https://music.apple.com/kr/song/502", "duration_measured": True,
        }
        sp_pref = {
            "id": "spotify:track:5555555555555555555555", "source": "spotify",
            "artist": "Artist", "title": "Track", "seconds": 201, "isrc": "USAAA2400502",
            "url": "https://open.spotify.com/track/5555555555555555555555", "duration_measured": True,
        }

        def main_select(ref, cands, pref):
            ids = [c["id"] for c in cands]
            if ref["source"] == "youtube" and ids == ["apple:501"]:
                m = _match("apple:501", tier="tier_2", isrc_val="USAAA2400501")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            if ref["source"] == "youtube" and "apple:502" in ids:
                m = _match("apple:502", tier="tier_1", isrc_val="USAAA2400502")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            if ref["source"] == "youtube" and "spotify:track:5555555555555555555555" in ids:
                assert pref == "USAAA2400502"
                m = _match("spotify:track:5555555555555555555555", tier="tier_isrc", isrc_val="USAAA2400502")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            return {"winner": None, "evaluations": []}

        main_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "Artist", "effective_title": "Track",
                "channel_alias": None, "swapped_credit": None,
                "queries": ["q1", "q2"], "us_bridge_query": None,
            }},
            select_fn=main_select,
        )
        s_main = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=main_decider,
        )
        with (
            patch.object(s_main, "_search_apple_catalog_sync", side_effect=[[ap_t2], [ap_t2, ap_t1]]),
            patch.object(s_main, "_search_spotify_api_sync", side_effect=[[], [sp_pref]]),
        ):
            res_main = await s_main.resolve_track_bundle_async(main_track["id"], country="KR")
        self.assertEqual(
            {t["id"] for t in res_main},
            {main_track["id"], "apple:502", "spotify:track:5555555555555555555555"},
        )

        # 3. Clean follow-up uses apple_music reference + US bridge uses youtube reference & checked ISRC.
        clean_track = self.store.upsert_track(
            track_id="BNDCLEAN001", source=TrackSource.YOUTUBE,
            artist="CleanArt", title="CleanSong", seconds=180, channel="CleanArt - Topic",
        )
        ap_clean_seed = {
            "id": "apple:601", "apple_song": "601", "source": "apple_music",
            "artist": "CleanArt", "title": "CleanSong", "seconds": 180, "isrc": "USCLN2400601",
            "url": "https://music.apple.com/kr/song/601", "duration_measured": True,
        }
        sp_clean_hit = {
            "id": "spotify:track:6666666666666666666666", "source": "spotify",
            "artist": "CleanArt", "title": "CleanSong", "seconds": 180, "isrc": "USCLN2400601",
            "url": "https://open.spotify.com/track/6666666666666666666666", "duration_measured": True,
        }

        def clean_select(ref, cands, _pref):
            ids = [c["id"] for c in cands]
            if ref["source"] == "youtube" and ids == ["apple:601"]:
                m = _match("apple:601", tier="tier_1", isrc_val="USCLN2400601")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            if ref["source"] == "apple_music" and ids == ["spotify:track:6666666666666666666666"]:
                m = _match("spotify:track:6666666666666666666666", tier="tier_isrc", isrc_val="USCLN2400601")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            return {"winner": None, "evaluations": []}

        clean_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "CleanArt", "effective_title": "CleanSong",
                "channel_alias": None, "swapped_credit": None,
                "queries": ["q_initial"], "us_bridge_query": None,
            }},
            select_fn=clean_select,
        )
        s_clean = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=clean_decider,
        )
        with (
            patch.object(s_clean, "_search_apple_catalog_sync", return_value=[ap_clean_seed]),
            patch.object(s_clean, "_search_spotify_api_sync", side_effect=[[], [sp_clean_hit]]),
            patch.object(s_clean, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_clean = await s_clean.resolve_track_bundle_async(clean_track["id"], country="KR")
        self.assertEqual(
            {t["id"] for t in res_clean},
            {clean_track["id"], "apple:601", "spotify:track:6666666666666666666666"},
        )
        self.assertIn("apple_music", [call[0]["source"] for call in clean_decider.select_calls])

        # 3b. Reverse clean follow-up uses spotify reference + US bridge transient ISRC error records "error".
        sp_bridge_track = self.store.upsert_track(
            track_id="BNDBRG00001", source=TrackSource.YOUTUBE,
            artist="BridgeArt", title="BridgeSong", seconds=190, channel="BridgeArt - Topic",
        )
        us_ap_cand = {
            "id": "apple:701", "apple_song": "701", "source": "apple_music",
            "artist": "BridgeArt", "title": "BridgeSong", "seconds": 190, "isrc": "USBRG2400701",
            "url": "https://music.apple.com/us/song/701", "duration_measured": True,
        }

        def bridge_select(ref, cands, _pref):
            ids = [c["id"] for c in cands]
            if ref["source"] == "youtube" and ids == ["apple:701"]:
                m = _match("apple:701", tier="tier_1", isrc_val="USBRG2400701")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            return {"winner": None, "evaluations": []}

        bridge_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "BridgeArt", "effective_title": "BridgeSong",
                "channel_alias": None, "swapped_credit": None,
                "queries": ["q_kr"], "us_bridge_query": "BridgeArt BridgeSong",
            }},
            select_fn=bridge_select,
        )
        s_bridge = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=bridge_decider,
        )

        def fake_bridge_search(_q, _lim, cc, **_kw):
            return [us_ap_cand] if cc.upper() == "US" else []

        with (
            patch.object(s_bridge, "_search_apple_catalog_sync", side_effect=fake_bridge_search),
            patch.object(s_bridge, "_search_spotify_api_sync", return_value=[]),
            patch.object(s_bridge, "_lookup_apple_by_isrc_checked_sync", return_value=None) as mock_checked,
        ):
            res_bridge = await s_bridge.resolve_track_bundle_async(sp_bridge_track["id"], country="KR")
        self.assertEqual([t["id"] for t in res_bridge], [sp_bridge_track["id"]])
        mock_checked.assert_called_once()
        self.assertEqual(self.store.get_resolution(sp_bridge_track["id"])["status"], "error")

        # 3c. Reverse clean follow-up uses spotify reference with preferred_isrc (reissue allowed).
        rev_track = self.store.upsert_track(
            track_id="BNDREV00001", source=TrackSource.YOUTUBE,
            artist="RevArt", title="RevSong", seconds=185, channel="RevArt - Topic",
        )
        sp_rev_seed = {
            "id": "spotify:track:7777777777777777777778", "source": "spotify",
            "artist": "RevArt", "title": "RevSong", "seconds": 185, "isrc": "USREV2400701",
            "url": "https://open.spotify.com/track/7777777777777777777778", "duration_measured": True,
        }
        ap_rev_hit = {
            "id": "apple:702", "apple_song": "702", "source": "apple_music",
            "artist": "RevArt", "title": "RevSong", "seconds": 185, "isrc": "USREV2400702",
            "url": "https://music.apple.com/kr/song/702", "duration_measured": True,
        }

        def rev_select(ref, cands, pref):
            ids = [c["id"] for c in cands]
            if ref["source"] == "youtube" and ids == ["spotify:track:7777777777777777777778"]:
                m = _match("spotify:track:7777777777777777777778", tier="tier_1", isrc_val="USREV2400701")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            if ref["source"] == "spotify" and ids == ["apple:702"]:
                assert ref["isrc"] is None and pref == "USREV2400701"
                m = _match("apple:702", tier="tier_1", isrc_val="USREV2400702")
                return {"winner": m, "evaluations": [{"id": m["id"], "accepted": m}]}
            return {"winner": None, "evaluations": []}

        rev_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "RevArt", "effective_title": "RevSong",
                "channel_alias": None, "swapped_credit": None,
                "queries": ["q_rev"], "us_bridge_query": None,
            }},
            select_fn=rev_select,
        )
        s_rev = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=rev_decider,
        )
        with (
            patch.object(s_rev, "_search_apple_catalog_sync", side_effect=[[], [ap_rev_hit]]),
            patch.object(s_rev, "_search_spotify_api_sync", return_value=[sp_rev_seed]),
            patch.object(s_rev, "_lookup_apple_by_isrc_checked_sync", return_value=[]),
        ):
            res_rev = await s_rev.resolve_track_bundle_async(rev_track["id"], country="KR")
        self.assertEqual(
            {t["id"] for t in res_rev},
            {rev_track["id"], "spotify:track:7777777777777777777778", "apple:702"},
        )
        self.assertIn("spotify", [call[0]["source"] for call in rev_decider.select_calls])

        # 4. Graceful Python fallback when decider.select returns None mid-batch (no extra API call).
        fb_track = self.store.upsert_track(
            track_id="BNDFALL0001", source=TrackSource.YOUTUBE,
            artist="FallbackArt", title="FallbackSong", seconds=210, channel="FallbackArt - Topic",
        )
        fb_ap = {
            "id": "apple:801", "apple_song": "801", "source": "apple_music",
            "artist": "FallbackArt", "title": "FallbackSong", "seconds": 210, "isrc": "USFBL2400801",
            "url": "https://music.apple.com/kr/song/801", "duration_measured": True,
        }
        fb_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "FallbackArt", "effective_title": "FallbackSong",
                "channel_alias": None, "swapped_credit": None,
                "queries": ["FallbackArt FallbackSong", "FallbackArt FallbackSong Alt"], "us_bridge_query": None,
            }},
            select_fn=lambda *_a: None,
        )
        s_fb = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=fb_decider,
        )
        with (
            patch.object(s_fb, "_search_apple_catalog_sync", return_value=[fb_ap]) as mock_fb_ap,
            patch.object(s_fb, "_search_spotify_api_sync", return_value=[]),
            patch.object(s_fb, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_fb = await s_fb.resolve_track_bundle_async(fb_track["id"], country="KR")
        self.assertEqual({t["id"] for t in res_fb}, {fb_track["id"], "apple:801"})
        self.assertEqual(mock_fb_ap.call_count, 1)

        # 5. Empty queries from decider.plan does not raise, and refused decider reports False.
        empty_track = self.store.upsert_track(
            track_id="BNDEMPTY001", source=TrackSource.YOUTUBE,
            artist="Empty", title="Song", seconds=180,
        )
        empty_decider = BundleDecider(
            plan_resp={"plan": {
                "effective_artist": "Empty", "effective_title": "Song",
                "channel_alias": None, "swapped_credit": None,
                "queries": [], "us_bridge_query": None,
            }},
            select_fn=lambda *_a: None,
        )
        s_empty = TrackSearcher(
            self.store, allow_youtube=False, allow_live_network=True,
            apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
            apple_origin="https://radio.example.org", recording_decider=empty_decider,
        )
        self.assertEqual([t["id"] for t in await s_empty.resolve_track_bundle_async(empty_track["id"], country="KR")], [empty_track["id"]])
        empty_decider.refused = "not_runnable"
        self.assertFalse(s_empty.has_recording_decider())

        # 6. SPOTIFY seed transient _lookup_apple_by_isrc_checked_sync None records "error" not "single_source".
        sp_seed = self.store.upsert_track(
            track_id="spotify:track:9999999999999999999999", source=TrackSource.SPOTIFY,
            artist="ErrSeed", title="ErrSong", seconds=205, isrc="USERR2400999",
        )
        with (
            patch.object(s_fb, "_lookup_apple_by_isrc_checked_sync", return_value=None) as mock_seed_checked,
            patch.object(s_fb, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_seed = await s_fb.resolve_track_bundle_async(sp_seed["id"], country="KR")
        self.assertEqual([t["id"] for t in res_seed], [sp_seed["id"]])
        mock_seed_checked.assert_called_once()
        self.assertEqual(self.store.get_resolution(sp_seed["id"])["status"], "error")

    async def test_python_fallback_isrc_and_tier_order_parity(self):
        # 1. Matching ref_isrc exceeding ISRC_MAX_DELTA_SECONDS (15s) is strictly rejected (no Tier-2 fallthrough).
        cand_same_isrc_far = {
            "id": "apple:901", "apple_song": "901", "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 240, "isrc": "KRA381700001",
            "duration_measured": True,
        }
        self.assertIsNone(
            TrackSearcher._pick_catalog_match(
                "IU", "Palette", 217, [cand_same_isrc_far], ref_isrc="KRA381700001"
            )
        )

        # 2. Swapped fallback enforces ref_isrc conflict rejection.
        cand_swapped_conflict = {
            "id": "apple:902", "apple_song": "902", "source": "apple_music",
            "artist": "Beach House", "title": "Space Song", "seconds": 321,
            "isrc": "USWRONG00001", "duration_measured": True,
        }
        self.assertIsNone(
            TrackSearcher._pick_swapped_catalog_match(
                "Beach House", "Space Song", 321, [cand_swapped_conflict], ref_isrc="USRIGHT00001"
            )
        )

        # 3. Per-query Python fallback must NOT short-circuit on Tier_2 before a later query returns Tier_1.
        t_tier = self.store.upsert_track(
            track_id="TIERORD0001", source=TrackSource.YOUTUBE,
            artist="IU", title="Palette (Official MV)", seconds=240, channel="IU Official",
        )
        ap_tier2 = {
            "id": "apple:903", "apple_song": "903", "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 218, "isrc": "KRA381700903",
            "url": "https://music.apple.com/kr/song/903", "duration_measured": True,
        }
        ap_tier1 = {
            "id": "apple:904", "apple_song": "904", "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 238, "isrc": "KRA381700904",
            "url": "https://music.apple.com/kr/song/904", "duration_measured": True,
        }
        calls = 0

        def fake_two_step(_q, _lim, _cc, **_kwargs):
            nonlocal calls
            calls += 1
            return [ap_tier2] if calls == 1 else [ap_tier1]

        with (
            patch.object(self.search, "_search_apple_catalog_sync", side_effect=fake_two_step),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_tier = await self.search.resolve_track_bundle_async(t_tier["id"], country="KR")
        self.assertEqual(calls, 2)
        self.assertIn("apple:904", [t["id"] for t in res_tier])
        self.assertNotIn("apple:903", [t["id"] for t in res_tier])


if __name__ == "__main__":
    unittest.main()
