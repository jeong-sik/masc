"""Canonical Multi-Provider Recording Engine tests."""

from __future__ import annotations

import asyncio
from contextlib import nullcontext
import io
import json
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest.mock import AsyncMock, patch
import urllib.error
from urllib.parse import urlencode

try:
    from aiohttp.test_utils import TestClient, TestServer
except ModuleNotFoundError as missing:
    raise unittest.SkipTest("aiohttp is not installed") from missing

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from radio_fixture import FakeVoice, _kst_ts, discovery_replies
from radio_script_desk_case import STATION
from test_radio_searches_in_ocaml import where
from air import AirEngine
from models import LiveConfig, PlaybackMode, SegmentKind, TrackSource, normalize_isrc
from recording_decider import Pair, names_line
from reserve_music import MusicReserve
from search import (
    RESOLUTION_OK_TTL,
    RESOLUTION_SINGLE_SOURCE_TTL,
    TrackSearcher,
    Upload,
    Videos,
    _read_upload,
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


needs_the_program = unittest.skipUnless(
    shutil.which("masc-radio-recording"), "masc-radio-recording is not on PATH, and nothing else judges a recording")


class ScriptedProgram:
    """Answers as masc-radio-recording would, for the songs named in `same`, and None once `silent`."""

    def __init__(self, same: dict[str, str], *, queries: tuple[str, ...] = ("q",), us_bridge_query: str | None = None,
                 pair: Pair = Pair.BOTH):
        self.same, self.queries, self.us_bridge_query, self.stays = same, queries, us_bridge_query, pair
        self.silent = False
        self.asked: list[tuple[str | None, str | None]] = []

    async def plan(self, _reference):
        return None if self.silent else {"plan": {"queries": list(self.queries), "us_bridge_query": self.us_bridge_query}}

    async def select(self, reference, candidates, *, excluded_ids=(), preferred_isrc=None):
        self.asked.append((reference["isrc"], preferred_isrc))
        if self.silent:
            return None
        found = next((c["id"] for c in candidates if c["id"] in self.same and c["id"] not in excluded_ids), None)
        return {"winner": None if found is None else {"id": found, "tier": self.same[found]}, "evaluations": []}

    async def pair(self, _duration_s, _first, _second):
        return None if self.silent else self.stays

    async def split(self, uploads):
        return None if self.silent else [("Artist", title) for title, _uploader in uploads]

    async def close(self):
        pass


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

    def test_what_yt_dlp_says_of_a_video(self):
        self.assertEqual(_read_upload({
            "title": "IU - Palette (Official Audio)", "track": "Palette", "artist": "IU", "album": "Palette",
            "release_year": 2017, "channel": "IU - Topic",
        }), Upload("IU - Palette (Official Audio)", "IU - Topic", ("IU", "Palette"), "Palette", 2017))
        self.assertEqual(_read_upload({
            "title": "Ignored Title", "track": "Good Day", "artists": ["IU", "Guest"], "release_date": "20101209",
            "uploader": "IU - Topic",
        }), Upload("Ignored Title", "IU - Topic", ("IU, Guest", "Good Day"), "", 2010))
        # Without both names, the title is still to be read.
        self.assertEqual(_read_upload({"title": "IU - Palette", "track": "Palette", "channel": "Fan"}),
                         Upload("IU - Palette", "Fan", None, "", None))
        self.assertIsNone(_read_upload({"artist": "IU"}))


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

    @needs_the_program
    async def test_bundle_resolution_links_apple_spotify_youtube_and_collapses_search(self):
        self.store.upsert_track(
            track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
            seconds=217, isrc=ISRC, album="Palette", release_year=2017,
        )
        sp_cand = {
            "id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette",
            "seconds": 218, "album": "Palette", "release_year": 2017, "isrc": ISRC,
            "url": f"https://open.spotify.com/track/{SPOTIFY_TRACK.split(':')[-1]}",
        }
        yt_cands = [
            {
                "id": "ZZZZZZZZZZZ", "artist": "IU", "title": "Palette (Live)", "seconds": 217,
                "channel": "IU", "album": "", "release_year": 2018, "raw_title": "Palette (Live)",
            },
            {
                "id": "YYYYYYYYYYY", "artist": "IU", "title": "Palette", "seconds": 250,
                "channel": "IU - Topic", "album": "", "release_year": 2017, "raw_title": "Palette",
            },
            {
                "id": YT_ID, "artist": "IU", "title": "Palette", "seconds": 221,
                "channel": "IU - Topic", "album": "Palette", "release_year": 2017, "raw_title": "Palette",
            },
        ]

        async def fake_yt(_query, _count, *, mixed=False):
            return Videos(yt_cands)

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

    @needs_the_program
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

    @needs_the_program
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

    @needs_the_program
    async def test_wave6_live_failed_youtube_tracks_resolve_correctly(self):
        # 1. uXymCnWk9LI: 188s vs 178s (10s MV end-card tolerance in Tier 1)
        self.store.upsert_track(
            track_id="uXymCnWk9LI", source=TrackSource.YOUTUBE, artist="Artist A", title="Track A", seconds=188
        )
        ap_a = {
            "id": "apple:100000001", "apple_song": "100000001", "source": "apple_music",
            "artist": "Artist A", "title": "Track A", "seconds": 178,
            "album": "A", "release_year": 2024, "isrc": "KRAAA2400001",
            "url": "https://music.apple.com/kr/song/100000001",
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
            "url": "https://music.apple.com/kr/song/100000002",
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
        ap_c = {
            "id": "apple:100000003", "apple_song": "100000003", "source": "apple_music",
            "artist": "Shigeru Umebayashi",
            "title": "Yumeji's Theme - Theme from 'In the Mood for Love'",
            "seconds": 145, "album": "In the Mood for Love", "release_year": 2000,
            "isrc": "JPCCC0000003", "url": "https://music.apple.com/kr/song/100000003",
        }
        sp_c = {
            "id": "spotify:track:4444444444444444444444", "source": "spotify",
            "artist": "Shigeru Umebayashi", "title": "화양연화 메인 테마",
            "seconds": 152, "album": "In the Mood for Love", "release_year": 2000,
            "isrc": "JPCCC0000003",
            "url": "https://open.spotify.com/track/4444444444444444444444",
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
            "url": "https://music.apple.com/kr/song/100000004",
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
        self.store.upsert_track(
            track_id="fregObNcHC8", source=TrackSource.YOUTUBE,
            artist="Nirvana", title="The Man Who Sold The World (MTV Unplugged)", seconds=218,
        )
        ap_studio = {
            "id": "apple:100000099", "apple_song": "100000099", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold The World", "seconds": 218,
            "album": "Studio", "release_year": 1994, "isrc": "USSTU9400099",
            "url": "https://music.apple.com/kr/song/100000099",
        }
        ap_cover = {
            "id": "apple:100000098", "apple_song": "100000098", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold The World (Cover)", "seconds": 218,
            "album": "Cover", "release_year": 1994, "isrc": "USCOV9400098",
            "url": "https://music.apple.com/kr/song/100000098",
        }
        ap_live = {
            "id": "apple:100000005", "apple_song": "100000005", "source": "apple_music",
            "artist": "Nirvana", "title": "The Man Who Sold the World (Live Acoustic)", "seconds": 261,
            "album": "MTV Unplugged", "release_year": 1994, "isrc": "USEEE9400005",
            "url": "https://music.apple.com/kr/song/100000005",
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

    @needs_the_program
    async def test_youtube_seed_resolves_isrc_bundle_with_conflict_guard(self):
        self.store.upsert_track(
            track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette",
            seconds=217, channel="IU - Topic",
        )
        apple_match = {
            "id": APPLE_TRACK, "apple_song": APPLE_ID, "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 217,
            "album": "Palette", "release_year": 2017, "isrc": ISRC,
            "url": f"https://music.apple.com/kr/song/{APPLE_ID}",
        }
        # Compatible reissue with divergent ISRC within <= 5s keeps both providers.
        sp_reissue = {
            "id": SPOTIFY_TRACK, "source": "spotify",
            "artist": "IU", "title": "Palette", "seconds": 220,
            "album": "Compilation", "release_year": 2018, "isrc": "KRDIFF000002",
            "url": f"https://open.spotify.com/track/{SPOTIFY_TRACK.split(':')[-1]}",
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

    @needs_the_program
    async def test_catalog_normalization_v2_overnight_cases_and_guards(self):
        # 1. GAFwrXOsL68: Reversed <Title> - <Artist> YouTube fallback (321s vs 320.5s)
        self.store.upsert_track(
            track_id="GAFwrXOsL68", source=TrackSource.YOUTUBE,
            artist="Space Song", title="Beach House (OFFICIAL AUDIO)", seconds=321, channel="IndieVault",
        )
        ap_space = {
            "id": "apple:200000001", "apple_song": "200000001", "source": "apple_music",
            "artist": "Beach House", "title": "Space Song", "seconds": 321,
            "album": "Depression Cherry", "release_year": 2015, "isrc": "USBBB1500001",
            "url": "https://music.apple.com/kr/song/200000001",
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
            "url": "https://music.apple.com/kr/song/200000002",
        }
        sp_moon = {
            "id": "spotify:track:6666666666666666666666", "source": "spotify",
            "artist": "헨리 맨시니", "title": "문 리버", "seconds": 162,
            "album": "티파니에서 아침을", "release_year": 1961, "isrc": "USMRC6100002",
            "url": "https://open.spotify.com/track/6666666666666666666666",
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
            "url": "https://open.spotify.com/track/7777777777777777777777",
        }
        ap_delf = {
            "id": "apple:200000003", "apple_song": "200000003", "source": "apple_music",
            "artist": "The Delfonics", "title": "Didn't I (Blow Your Mind This Time)", "seconds": 199,
            "album": "The Delfonics", "release_year": 1970, "isrc": "USAR19700271",
            "url": "https://music.apple.com/kr/song/200000003",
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
            "url": "https://music.apple.com/kr/song/200000099",
        }
        ap_slow = {
            "id": "apple:200000004", "apple_song": "200000004", "source": "apple_music",
            "artist": "Slowdive", "title": "Sugar for the Pill", "seconds": 271,
            "album": "Slowdive", "release_year": 2017, "isrc": "GBSLD1700004",
            "url": "https://music.apple.com/kr/song/200000004",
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
            "url": "https://music.apple.com/kr/song/200000005",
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
            "url": "https://music.apple.com/kr/song/200000097",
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
            "url": "https://music.apple.com/kr/song/200000006",
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_badco]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_badco = await self.search.resolve_track_bundle_async("BADCO000001", country="KR")
        self.assertIn("apple:200000006", [t["id"] for t in res_badco])

    @needs_the_program
    async def test_catalog_normalization_v3_cases_and_guards(self):
        # 1. (Single Version / Mono) / (Album Version / Stereo) noise (wdHYbyik-p4)
        self.store.upsert_track(
            track_id="wdHYbyik-p4", source=TrackSource.YOUTUBE,
            artist="The Marvelettes", title="Please Mr. Postman (Remastered)",
            seconds=149, channel="The Marvelettes - Topic",
        )
        ap_postman = {
            "id": "apple:300000001", "apple_song": "300000001", "source": "apple_music",
            "artist": "The Marvelettes", "title": "Please Mr. Postman (Single Version / Mono)",
            "seconds": 149, "album": "Motown", "release_year": 1961, "isrc": "USMOT6100001",
            "url": "https://music.apple.com/kr/song/300000001",
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_postman]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_postman = await self.search.resolve_track_bundle_async("wdHYbyik-p4", country="KR")
        self.assertIn("apple:300000001", [t["id"] for t in res_postman])

        # 2. Pure-noise right-hand title recovery (etSbOs3aUqI) + negative guards
        self.store.upsert_track(
            track_id="etSbOs3aUqI", source=TrackSource.YOUTUBE,
            artist='"Mad World" (feat. Gary Jules)', title="Official Music Video",
            seconds=190, channel="Gary Jules Official",
        )
        ap_mad = {
            "id": "apple:208118932", "apple_song": "208118932", "source": "apple_music",
            "artist": "Michael Andrews & Gary Jules", "title": "Mad World",
            "seconds": 190, "album": "Donnie Darko", "release_year": 2001, "isrc": "USMAD0100001",
            "url": "https://music.apple.com/kr/song/208118932",
        }
        with (
            patch.object(self.search, "_search_apple_catalog_sync", return_value=[ap_mad]),
            patch.object(self.search, "_search_spotify_api_sync", return_value=[]),
            patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_mad = await self.search.resolve_track_bundle_async("etSbOs3aUqI", country="KR")
        self.assertIn("apple:208118932", [t["id"] for t in res_mad])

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
            "url": "https://music.apple.com/kr/song/1738889871",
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
        cand_third_party = {
            "id": "apple:1738889899", "apple_song": "1738889899", "source": "apple_music",
            "artist": "ThirdPartyChannel", "title": "Mad World",
            "seconds": 190, "album": "Single", "release_year": 2020, "isrc": "US3RD2000099",
            "url": "https://music.apple.com/kr/song/1738889899",
        }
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
        program = ScriptedProgram({"999000111": "tier_1", "306677750": "tier_isrc"},
                                  us_bridge_query="Henry Mancini Moon River")
        search = TrackSearcher(
            self.store,
            yt_dlp="yt-dlp",
            allow_youtube=True,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=program,
        )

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
                assert [c["id"] for c in candidates] == ["111", "222"]
                assert list(excluded_ids) == ["111"]
                winner_id = "111" if self.select_calls == 1 else "222"
                m = {
                    "id": winner_id, "tier": "tier_1", "rank": 0, "duration_delta_s": 0,
                    "artist_evidence": "primary_artist", "title_evidence": "exact_normalized", "isrc": None,
                }
                return {"winner": m, "evaluations": [{"id": winner_id, "accepted": m}]}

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
            {"apple_song": "111", "artist": "IU", "title": "Palette", "seconds": 217, "isrc": None},
            {"apple_song": "222", "artist": "IU", "title": "Palette", "seconds": 217, "isrc": None},
        ]
        with patch.object(search, "_search_apple_catalog_sync", return_value=rows):
            self.assertIsNone(await search.resolve_apple_song_for_storefront_async(track, country="KR", exclude_song_id="111"))
            res = await search.resolve_apple_song_for_storefront_async(track, country="KR", exclude_song_id="111")
        self.assertEqual(res, {"apple_song": "222", "seconds": 217, "storefront": "kr"})
        self.assertEqual(decider.plan_calls, 2)
        self.assertEqual(decider.select_calls, 2)
        await search.cancel_background_tasks()
        self.assertTrue(decider.closed)

    async def test_storefront_plan_rejection_does_not_cache_failed_isrc_lookup(self):
        program = ScriptedProgram({"556677": "tier_isrc"})
        search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=program,
        )
        track = {
            "id": "spotify:track:2222222222222222222222",
            "source": TrackSource.SPOTIFY,
            "artist": "Artist",
            "title": "TransientSong",
            "seconds": 0,
            "isrc": "KRA382400088",
        }
        recovered = [{
            "apple_song": "556677", "seconds": 200, "isrc": track["isrc"],
        }]
        with (
            patch.object(program, "plan", return_value={"rejected": "Unmeasured_reference_duration"}) as plan,
            patch.object(search, "_lookup_apple_by_isrc_checked_sync", side_effect=[None, recovered]) as lookup,
        ):
            self.assertIsNone(await search.resolve_apple_song_for_storefront_async(track, country="KR"))
            plan.assert_awaited_once()
            self.assertEqual(plan.await_args.args[0]["duration_s"], 0)
            hit = await search.resolve_apple_song_for_storefront_async({**track, "seconds": 200}, country="KR")
            self.assertEqual(hit, {"apple_song": "556677", "seconds": 200, "storefront": "kr"})
            self.assertEqual(lookup.call_count, 2)

    async def test_storefront_apple_song_unmeasured_and_isrc_error_not_cached(self):
        search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            apple_token_file=self.apple_file,
            apple_origin="https://radio.example.org",
            recording_decider=ScriptedProgram({"556677": "tier_isrc", "889900": "tier_isrc", "999000": "tier_1"},
                                              us_bridge_query="BridgeErr Song"),
        )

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
            return [{"apple_song": "556677", "seconds": 200, "isrc": "KRA382400088"}]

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
            return [{"apple_song": "889900", "seconds": 180, "isrc": "USBRG0000001"}]

        def fake_search_bridge(_q, _lim, cc):
            if cc.upper() == "US":
                return [{"apple_song": "999000", "artist": "BridgeErr", "title": "Song", "seconds": 180, "isrc": "USBRG0000001"}]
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
            "isrc": "KRA382400099",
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
        program = ScriptedProgram({"777001": "tier_1"})
        self.assertEqual(await resolve(searcher(program), "spotify:track:3333333333333333333331", []), found)
        self.assertEqual(program.asked, [(None, code)])
        # No answer about the code is not an answer that the storefront lacks it.
        program = ScriptedProgram({"777001": "tier_1"})
        await resolve(searcher(program), "spotify:track:3333333333333333333332", None)
        self.assertEqual({isrc for isrc, _ in program.asked}, {code})

    async def test_nothing_is_chosen_without_an_answer_and_the_track_is_asked_about_again(self):
        found = {"id": "apple:222", "apple_song": "222", "source": "apple_music", "artist": "IU", "title": "Palette",
                 "seconds": 217, "isrc": None, "url": "https://music.apple.com/kr/song/222"}
        for n, (missing, spotify) in enumerate((("plan", False), ("select", False), ("select", True), ("program", False))):
            with self.subTest(missing=missing, spotify=spotify):
                track = self.store.upsert_track(track_id=f"NOANSWER{n:03d}", source=TrackSource.YOUTUBE, artist="IU",
                                                title="Palette", seconds=217, channel="IU - Topic")
                program = ScriptedProgram({"222": "tier_1", "apple:222": "tier_1"})
                search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=True,
                                       apple_token_file=self.apple_file, apple_origin="https://radio.example.org",
                                       spotify_toml=self.spotify_file if spotify else None, recording_decider=program)
                if missing == "program":
                    search._recording_decider = None
                silent = patch.object(program, missing, AsyncMock(return_value=None)) if missing != "program" else nullcontext()
                with (
                    patch.object(search, "_search_apple_catalog_sync", return_value=[found]) as apple,
                    patch.object(search, "_search_spotify_api_sync", return_value=[]),
                    patch.object(search, "_lookup_spotify_by_isrc_sync", return_value=[]),
                ):
                    with silent:
                        self.assertIsNone(await search.resolve_apple_song_for_storefront_async(track, country="KR"))
                        self.assertEqual(
                            [t["id"] for t in await search.resolve_track_bundle_async(track["id"], country="KR")], [track["id"]])
                        self.assertEqual(self.store.get_resolution(track["id"])["status"], "error")
                        # At most one search each: a program that does not answer is not asked the next question.
                        self.assertLessEqual(apple.call_count, 2)
                    search._recording_decider = program
                    self.assertEqual(await search.resolve_apple_song_for_storefront_async(track, country="KR"),
                                     {"apple_song": "222", "seconds": 217, "storefront": "kr"})
                    bundle = await search.resolve_track_bundle_async(track["id"], country="KR", force=True)
                    self.assertEqual({t["id"] for t in bundle}, {track["id"], "apple:222"})

    def bundle_search(self, program) -> TrackSearcher:
        return TrackSearcher(self.store, allow_youtube=False, allow_live_network=True, apple_token_file=self.apple_file,
                             apple_origin="https://radio.example.org", spotify_toml=self.spotify_file,
                             recording_decider=program)

    async def test_a_recording_found_before_a_lost_answer_is_not_kept(self):
        apple = {"id": "apple:222", "apple_song": "222", "source": "apple_music", "artist": "IU", "title": "Palette",
                 "seconds": 225, "isrc": "KRA381700222", "url": "https://music.apple.com/kr/song/222"}
        spotify = {"id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette", "seconds": 216,
                   "isrc": "KRA381700333", "url": "https://open.spotify.com/track/3333333333333333333333"}
        track = self.store.upsert_track(track_id="LOSTANSWER1", source=TrackSource.YOUTUBE, artist="IU",
                                        title="Palette", seconds=217, channel="IU - Topic")
        program = ScriptedProgram({"apple:222": "tier_1", SPOTIFY_TRACK: "tier_1"}, pair=Pair.SECOND)
        search, answer = self.bundle_search(program), program.select

        async def silent_about_spotify(*args, **kwargs):
            found = await answer(*args, **kwargs)
            return found if len(program.asked) == 1 else None

        async def linked() -> set[str]:
            return {t["id"] for t in await search.resolve_track_bundle_async(track["id"], country="KR", force=True)}

        with (
            patch.object(search, "_search_apple_catalog_sync", return_value=[apple]),
            patch.object(search, "_search_spotify_api_sync", return_value=[spotify]),
            patch.object(search, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            with patch.object(program, "select", side_effect=silent_about_spotify):
                self.assertEqual(await linked(), {track["id"]})
            self.assertEqual(self.store.get_resolution(track["id"])["status"], "error")
            with patch.object(program, "pair", AsyncMock(return_value=None)):
                self.assertEqual(await linked(), {track["id"]})
            self.assertEqual(self.store.get_resolution(track["id"])["status"], "error")
            # The two are different releases, and the program keeps the Spotify one.
            self.assertEqual(await linked(), {track["id"], SPOTIFY_TRACK})
            self.assertEqual(self.store.get_resolution(track["id"])["status"], "resolved")
            # What was linked stays, but a later lookup without an answer is not a finished one.
            program.silent = True
            self.assertEqual(await linked(), {track["id"], SPOTIFY_TRACK})
        self.assertEqual(self.store.get_resolution(track["id"])["status"], "error")

    async def test_the_program_says_which_of_two_services_stays(self):
        for n, (stays, kept) in enumerate(((Pair.BOTH, {0, 1}), (Pair.FIRST, {0}), (Pair.SECOND, {1}))):
            with self.subTest(stays=stays):
                track = self.store.upsert_track(track_id=f"PAIRSTAYS{n:02d}", source=TrackSource.YOUTUBE, artist="IU",
                                                title="Palette", seconds=217, channel="IU - Topic")
                apple = {"id": f"apple:22{n}", "apple_song": f"22{n}", "source": "apple_music", "artist": "IU",
                         "title": "Palette", "seconds": 216, "isrc": f"KRA38170022{n}",
                         "url": f"https://music.apple.com/kr/song/22{n}"}
                spotify_id = f"spotify:track:{str(n + 4) * 22}"
                spotify = {**apple, "id": spotify_id, "source": "spotify", "seconds": 218, "isrc": f"KRA38170033{n}",
                           "url": f"https://open.spotify.com/track/{str(n + 4) * 22}"}
                program = ScriptedProgram({apple["id"]: "tier_1", spotify_id: "tier_1"}, pair=stays)
                search = self.bundle_search(program)
                with (
                    patch.object(search, "_search_apple_catalog_sync", return_value=[apple]),
                    patch.object(search, "_search_spotify_api_sync", return_value=[spotify]),
                    patch.object(program, "pair", AsyncMock(wraps=program.pair)) as pair,
                ):
                    linked = {t["id"] for t in await search.resolve_track_bundle_async(track["id"], country="KR")}
                self.assertEqual(linked, {track["id"]} | {(apple["id"], spotify_id)[side] for side in kept})
                seconds, first, second = pair.await_args.args
                self.assertEqual((seconds, first["id"], second["id"]), (217, apple["id"], spotify_id))

    async def test_a_catalogue_song_is_linked_only_by_the_programs_answer(self):
        self.store.upsert_track(track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
                                seconds=217, isrc=ISRC)
        spotify = {"id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette", "seconds": 218,
                   "isrc": ISRC, "url": "https://open.spotify.com/track/3333333333333333333333"}
        video = {"id": YT_ID, "artist": "IU", "title": "Palette", "raw_title": "IU - Palette (Official Audio)",
                 "channel": "IU - Topic", "seconds": 219, "album": "", "release_year": 2017}
        program = ScriptedProgram({SPOTIFY_TRACK: "tier_isrc", YT_ID: "tier_1"})
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_youtube=True, allow_live_network=True,
                               apple_token_file=self.apple_file, apple_origin="https://radio.example.org",
                               spotify_toml=self.spotify_file, recording_decider=program)

        async def linked() -> set[str]:
            return {t["id"] for t in await search.resolve_track_bundle_async(APPLE_TRACK, country="KR", force=True)}

        with (
            patch.object(search, "_lookup_spotify_by_isrc_sync", return_value=[spotify]) as by_code,
            patch.object(search, "_fetch_youtube_candidates", AsyncMock(return_value=Videos([video]))) as videos,
        ):
            program.silent = True
            self.assertEqual(await linked(), {APPLE_TRACK})
            self.assertEqual(self.store.get_resolution(APPLE_TRACK)["status"], "error")
            by_code.assert_not_called()
            videos.assert_not_called()
            program.silent = False
            with patch.object(program, "select", AsyncMock(wraps=program.select)) as select:
                self.assertEqual(await linked(), {APPLE_TRACK, SPOTIFY_TRACK, YT_ID})
        self.assertEqual(self.store.get_resolution(APPLE_TRACK)["status"], "resolved")
        # The channel and the full title of a video reach the program, which reads them.
        asked = [(call.args[0]["isrc"], [(c["id"], c["channel"], c["raw_title"]) for c in call.args[1]])
                 for call in select.call_args_list]
        self.assertEqual(asked, [
            (ISRC, [(SPOTIFY_TRACK, None, None)]),
            (ISRC, [(YT_ID, "IU - Topic", "IU - Palette (Official Audio)")]),
        ])

    def video_search(self, program, printed: list[dict]) -> TrackSearcher:
        """A search whose yt-dlp prints these descriptions of videos."""
        yt_dlp = self.root / "yt-dlp"
        yt_dlp.write_text("#!/bin/sh\ncat <<'EOF'\n" + "\n".join(map(json.dumps, printed)) + "\nEOF\n", encoding="utf-8")
        yt_dlp.chmod(0o700)
        return TrackSearcher(self.store, yt_dlp=str(yt_dlp), allow_youtube=True, allow_live_network=True,
                             recording_decider=program)

    async def test_a_video_that_nobody_named_is_not_a_finished_search(self):
        self.store.upsert_track(track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette", seconds=217)
        program = ScriptedProgram({"namedByTube": "tier_1"})
        search = self.video_search(program, [
            {"id": "namedByTube", "title": "Any title", "track": "Palette", "artist": "IU", "channel": "IU - Topic",
             "duration": 217.4},
            {"id": "readByOcaml", "title": "IU - Good Day", "channel": "Fan", "duration": 234},
            {"id": "readByOcaml", "title": "The same video", "duration": 234},
            {"id": "tenHours001", "title": "Rain", "duration": 36000},
            {"id": "onAirNow001", "title": "Live", "duration": None},
        ])
        with patch.object(program, "split", AsyncMock(return_value=None)):
            # YouTube names the song of one video, so only the other video is left out.
            videos = await search._fetch_youtube_candidates("IU", 5)
            self.assertEqual(([video["id"] for video in videos.rows], videos.unread), (["namedByTube"], 1))
            self.assertEqual([t["id"] for t in await search.search("IU", source="youtube")], ["namedByTube"])
            await search.resolve_track_bundle_async(APPLE_TRACK, country="KR")
            self.assertEqual(self.store.get_resolution(APPLE_TRACK)["status"], "error")
        await search.resolve_track_bundle_async(APPLE_TRACK, country="KR", force=True)
        self.assertEqual(self.store.get_resolution(APPLE_TRACK)["status"], "resolved")
        found = await search.search("IU", source="youtube")
        self.assertEqual([(t["id"], t["artist"], t["title"], t["seconds"]) for t in found],
                         [("namedByTube", "IU", "Palette", 217), ("readByOcaml", "Artist", "IU - Good Day", 234)])

    async def test_a_looked_up_video_takes_the_first_names_that_fit(self):
        everyone = {"title": "Together", "track": "Together", "artists": [f"Singer {n}" for n in range(20)],
                    "channel": "Label", "duration": 300}
        search = self.video_search(ScriptedProgram({}), [everyone])
        with patch("search.youtube_metadata", return_value={"title": "Everyone - Together", "author_name": "Label"}):
            row, = (await search._look_up_youtube(YT_ID, measure=True)).rows
            self.assertEqual((row["id"], row["artist"], row["title"], row["seconds"]),
                             (YT_ID, "Artist", "Everyone - Together", 300))
        address = f"https://www.youtube.com/watch?v={YT_ID}"
        detail = where("https://www.youtube.com/oembed?" + urlencode({"url": address, "format": "json"}))
        replies = [[detail, [503, ""]]]
        app = build_app(self.store, self.live, search, self.air,
                        allowed_origin="http://127.0.0.1:8080", local_only=True)
        with discovery_replies(replies) as asked:
            async with TestClient(TestServer(app), headers={"Host": "127.0.0.1:8080"}) as client:
                failed = await client.get("/discover", params={"q": address})
                self.assertEqual(failed.status, 503)
                replies[0][1] = [200, json.dumps({"title": "Everyone - Together", "author_name": "Label"})]
                retried = await client.get("/discover", params={"q": address})
                self.assertEqual(retried.status, 200)
                shown, = (await retried.json())["items"]
            self.assertEqual(asked, [detail, detail])
        self.assertEqual((shown["id"], shown["artist"], shown["title"]), (YT_ID, "Everyone", "Together"))
        self.assertIsNone(self.store.get_track(YT_ID))
        # YouTube names the song of this video, so nobody has to read a title.
        search = self.video_search(ScriptedProgram({}), [{"title": "Any title", "track": "Palette", "artist": "IU", "duration": 217}])
        with (
            patch("search.youtube_metadata", return_value={"title": "Any title", "author_name": "Label"}),
            patch.object(search._recording_decider, "split", AsyncMock(return_value=None)) as split,
        ):
            row, = await search.search(address)
        self.assertEqual((row["artist"], row["title"]), ("IU", "Palette"))
        split.assert_not_awaited()

    @needs_the_program
    async def test_a_video_titled_like_a_cover_finds_the_song_its_code_names(self):
        track = self.store.upsert_track(track_id="COVERME0001", source=TrackSource.YOUTUBE, artist="Björk",
                                        title="Cover Me", seconds=127, channel="Björk - Topic")
        sold = {"apple_song": "1440857781", "artist": "Björk", "title": "Cover Me", "seconds": 126, "isrc": ISRC}
        with patch.object(self.search, "_lookup_apple_by_isrc_checked_sync", return_value=[sold]):
            found = await self.search.resolve_apple_song_for_storefront_async(track, country="JP", isrc_hint=ISRC)
        self.assertEqual(found, {"apple_song": "1440857781", "seconds": 126, "storefront": "jp"})

    async def test_a_storefront_that_cannot_be_reached_is_tried_again(self):
        spotify = {"id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette", "seconds": 217,
                   "isrc": None, "url": "https://open.spotify.com/track/3333333333333333333333"}
        # The query, or the storefront, that the network loses. `kr` is the station's own.
        for n, (lost, found, status) in enumerate((
            (None, [spotify], "resolved"), (None, [], "single_source"),
            (("q", "KR"), [spotify], "error"), (("IU Palette", "KR"), [spotify], "error"),
            (("us", "US"), [spotify], "error"), (("us", "US"), [], "error"),
        )):
            with self.subTest(lost=lost, spotify=bool(found)):
                track = self.store.upsert_track(track_id=f"UNREACHED{n:02d}", source=TrackSource.YOUTUBE, artist="IU",
                                                title="Palette", seconds=217, channel="IU - Topic")
                program = ScriptedProgram({SPOTIFY_TRACK: "tier_1"}, us_bridge_query="us")
                search = self.bundle_search(program)

                def apple(query, _limit, country):
                    return None if (query, country) == lost else []

                with (
                    patch.object(search, "_search_apple_catalog_sync", side_effect=apple),
                    patch.object(search, "_search_spotify_api_sync", return_value=found),
                ):
                    bundle = await search.resolve_track_bundle_async(track["id"], country="KR")
                # What the working service found is used at once.
                self.assertEqual({t["id"] for t in bundle} >= {track["id"], *(t["id"] for t in found)}, True)
                self.assertEqual(self.store.get_resolution(track["id"])["status"], status)

    async def test_a_private_video_is_an_answer_and_a_refused_station_is_not(self):
        app = build_app(self.store, self.live, self.search, self.air,
                        allowed_origin="http://127.0.0.1:8080", local_only=True)
        video, song = ("https://www.youtube.com/watch?v=PRIVATE0001",
                       "https://open.spotify.com/track/3333333333333333333333")

        def forbidden(req, timeout=6.0):
            raise urllib.error.HTTPError(req.full_url, 403, "Forbidden", {}, io.BytesIO(b""))

        async with TestClient(TestServer(app)) as client:
            with patch("search._NO_REDIRECT_OPENER.open", side_effect=forbidden):
                asked = await self.worker.call("lane_call", {
                    "tool": "radio_search", "arguments": {"query": video, "channel": "main"},
                    "caller": {"kind": "keeper", "name": "host-a"},
                })
            youtube = where("https://www.youtube.com/oembed?" + urlencode({"url": video, "format": "json"}))
            spotify = where("https://open.spotify.com/oembed?" + urlencode({"url": song}))
            with discovery_replies([[youtube, [403, ""]], [spotify, [403, ""]]]) as calls:
                private, refused = [
                    await client.get("/discover", params={"q": link}, headers={"Host": "127.0.0.1:8080"})
                    for link in (video, song)
                ]
                shown = await private.json()
                self.assertEqual(calls, [youtube, spotify])
        reply = asked["structuredContent"]
        self.assertEqual((reply["tracks"], reply.get("unanswered")), ([], None))
        self.assertEqual((private.status, shown, refused.status), (200, {"items": []}, 503))

    async def test_a_service_that_gave_no_answer_is_not_one_without_the_song(self):
        yt_dlp = self.root / "yt-dlp"
        yt_dlp.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        yt_dlp.chmod(0o700)
        self.search.yt_dlp = str(yt_dlp)
        self.search._recording_decider = ScriptedProgram({SPOTIFY_TRACK: "tier_isrc"})
        self.store.upsert_track(track_id=APPLE_TRACK, source=TrackSource.APPLE_MUSIC, artist="IU", title="Palette",
                                seconds=217, isrc=ISRC)
        self.store.upsert_track(track_id=YT_ID, source=TrackSource.YOUTUBE, artist="IU", title="Palette", seconds=217)
        spotify = {"id": SPOTIFY_TRACK, "source": "spotify", "artist": "IU", "title": "Palette", "seconds": 218,
                   "isrc": ISRC, "url": "https://open.spotify.com/track/3333333333333333333333"}
        app = build_app(self.store, self.live, self.search, self.air,
                        allowed_origin="http://127.0.0.1:8080", local_only=True)

        def too_many(req, timeout=6.0):
            raise urllib.error.HTTPError(req.full_url, 429, "Too Many Requests", {}, io.BytesIO(b""))

        async with TestClient(TestServer(app)) as client:
            def look_up():
                return client.get("/discover?q=Together", headers={"Host": "127.0.0.1:8080"})

            with patch("search._NO_REDIRECT_OPENER.open", side_effect=too_many):
                with patch.object(self.search, "_lookup_spotify_by_isrc_sync", return_value=[spotify]):
                    found = await self.search.resolve_track_bundle_async(APPLE_TRACK, country="KR")
                with patch.object(self.search, "_search_apple_catalog_sync", return_value=[]):
                    await self.search.resolve_track_bundle_async(YT_ID, country="KR")
                asked = await self.worker.call("lane_call", {
                    "tool": "radio_search", "arguments": {"query": "Everyone - Together", "channel": "main"},
                    "caller": {"kind": "keeper", "name": "host-a"},
                })
            itunes = where("https://itunes.apple.com/search?term=Together&media=music&entity=song&limit=8&country=US")
            replies = [[itunes, [429, ""]]]
            with discovery_replies(replies) as calls:
                self.assertEqual((await look_up()).status, 503)
                replies[0][1] = [200, json.dumps({"results": [
                    {"trackId": 777, "artistName": "Everyone", "trackName": "Together", "trackTimeMillis": 200000},
                ]})]
                retry = await look_up()
                self.assertEqual(retry.status, 200)
                again = await retry.json()
                self.assertEqual(calls, [itunes, itunes])
        # The song that Spotify has is used at once. YouTube is asked again for the first track, Spotify for the second.
        self.assertEqual({t["id"] for t in found}, {APPLE_TRACK, SPOTIFY_TRACK})
        self.assertEqual([self.store.get_resolution(tid)["status"] for tid in (APPLE_TRACK, YT_ID)], ["error", "error"])
        self.assertEqual(asked["structuredContent"]["unanswered"], ["apple_music", "spotify", "youtube"])
        self.assertEqual([item["title"] for item in again["items"]], ["Together"])

    async def test_a_length_that_nobody_read_is_told_and_not_stored(self):
        yt_dlp = self.root / "yt-dlp"
        yt_dlp.write_text("""#!/bin/sh
case "$*" in
  *soundcloud.com*) echo '{"title": "Tape", "duration": 253.886}' ;;
  *) echo '{"title": "Rain", "track": "Rain", "artist": "Nature", "duration": 36000}' ;;
esac
""", encoding="utf-8")
        yt_dlp.chmod(0o700)
        self.search.yt_dlp = str(yt_dlp)
        tape, rain, song = ("https://soundcloud.com/artist/tape", f"https://www.youtube.com/watch?v={YT_ID}",
                            "https://open.spotify.com/track/3333333333333333333333")

        async def call(tool: str, **arguments: object) -> dict:
            reply = await self.worker.call("lane_call", {
                "tool": tool, "arguments": arguments, "caller": {"kind": "keeper", "name": "host-a"},
            })
            return reply["structuredContent"]

        page = {"title": "Tape", "author_name": "Artist", "html": "https://api.soundcloud.com/tracks/1"}
        with (
            patch("search._http_get_json_sync", return_value=page),
            patch.object(self.search, "_verify_spotify_api_sync", return_value=None),
        ):
            found = [await call("radio_search", query=link, channel="main") for link in (tape, rain, song)]
            unread = await call("radio_media", action="register", title="Tape", url=song)
            self.assertEqual([t["seconds"] for t in self.store.list_tracks()], [254])
            given = await call("radio_media", action="register", title="Tape", url=song, duration=231)
        self.assertEqual([[t["seconds"] for t in reply["tracks"]] for reply in found], [[254], [], []])
        self.assertEqual([[(s["source"], s["seconds"]) for s in reply.get("unregistered", [])]
                          for reply in (*found, unread, given)],
                         [[], [("youtube", 36000)], [("spotify", None)], [("spotify", None)], []])
        self.assertEqual(given["track"]["seconds"], 231)

    async def test_a_direct_link_preserves_every_saved_duration_without_contacting_a_provider(self):
        sc = "https://soundcloud.com/artist/tape"
        links = (
            (TrackSource.SOUNDCLOUD, sc, sc),
            (TrackSource.YOUTUBE, YT_ID, f"https://www.youtube.com/watch?v={YT_ID}"),
            (TrackSource.SPOTIFY, SPOTIFY_TRACK, "https://open.spotify.com/track/" + SPOTIFY_TRACK.split(":")[-1]),
            (TrackSource.APPLE_MUSIC, APPLE_TRACK, f"https://music.apple.com/kr/song/{APPLE_ID}"),
        )
        with (
            patch.object(self.search, "_read_page_sync", side_effect=AssertionError("unexpected page request")),
            patch.object(self.search, "_verify_spotify_api_sync", side_effect=AssertionError("unexpected Spotify request")),
            patch.object(self.search, "_verify_apple_lookup_sync", side_effect=AssertionError("unexpected Apple request")),
        ):
            for seconds in (209, 210, 211):
                for source, reference, link in links:
                    with self.subTest(service=source, seconds=seconds):
                        saved = self.store.upsert_track(
                            track_id=reference, source=source, url=link, artist="Artist", title="Song", seconds=seconds,
                        )
                        for choice in ("all", source.value):
                            result, = await self.search.search(link, source=choice)
                            self.assertEqual((result["id"], result["seconds"]), (saved["id"], seconds))
                        self.assertEqual(self.store.get_track(saved["id"]), saved)

    async def test_an_explicit_catalogue_correction_preserves_a_queued_song(self):
        current = self.store.upsert_track(track_id=YT_ID, source=TrackSource.YOUTUBE,
                                          artist="Artist", title="Song", seconds=210)
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=YT_ID, duration=210, now=self.now)
        path = self.root / "library.json"
        path.write_text(json.dumps([{"source": "youtube", "video": YT_ID, "artist": "Artist",
                                     "title": "Song", "seconds": 254}]))
        path.chmod(0o600)

        async def reload():
            answer = await self.worker.call("lane_operator", {
                "tool": "radio_configure", "arguments": {"action": "reload"},
            })
            self.assertEqual(answer["structuredContent"]["status"], "confirmed", answer)
            self.assertEqual(answer["structuredContent"]["result"]["seeded_tracks"], 1)

        await reload()
        self.assertEqual(self.store.get_track(YT_ID), current)
        self.store.cancel_queued("main")
        await reload()
        self.assertEqual(self.store.get_track(YT_ID)["seconds"], 254)
        result, = await self.search.search(YT_ID)
        self.assertEqual(result["seconds"], 254)

    async def test_health_says_whether_the_program_runs(self):
        program = self.root / "matcher"
        program.write_text(f"#!/bin/sh\necho '{names_line()}'\ncat >/dev/null\n", encoding="utf-8")
        program.chmod(0o700)
        for path, runs in ((program, True), (self.root / "missing", False)):
            with self.subTest(runs=runs):
                search = TrackSearcher(self.store, allow_youtube=False, recording_bin=str(path))
                self.addAsyncCleanup(search.cancel_background_tasks)
                self.assertFalse(search.has_recording_decider())
                with nullcontext() if runs else self.assertLogs("radio.recording", "ERROR"):
                    search.start_recording_decider()
                    await search._recording_decider._transition
                self.assertEqual(search.has_recording_decider(), runs)

    async def test_bundle_delegates_to_recording_decider_and_handles_errors(self):
        def _match(cid: str, tier: str = "tier_1", isrc_val: str | None = None) -> dict:
            return {
                "id": cid, "tier": tier, "rank": 0, "duration_delta_s": 0,
                "artist_evidence": "primary_artist", "title_evidence": "exact_normalized", "isrc": isrc_val,
            }

        class BundleDecider:
            def __init__(self, *, plan_resp, select_fn):
                self._plan_resp = plan_resp
                self._select_fn = select_fn
                self.plan_refs: list[dict] = []
                self.select_calls: list[tuple[dict, list[dict], str | None]] = []

            async def plan(self, ref):
                self.plan_refs.append(ref)
                return self._plan_resp

            async def select(self, ref, candidates, *, excluded_ids=(), preferred_isrc=None):
                self.select_calls.append((ref, candidates, preferred_isrc))
                return self._select_fn(ref, candidates, preferred_isrc)

            async def pair(self, _duration_s, _first, _second):
                return Pair.BOTH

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
            "url": "https://music.apple.com/kr/song/501",
        }
        ap_t1 = {
            "id": "apple:502", "apple_song": "502", "source": "apple_music",
            "artist": "Artist", "title": "Track", "seconds": 200, "isrc": "USAAA2400502",
            "url": "https://music.apple.com/kr/song/502",
        }
        sp_pref = {
            "id": "spotify:track:5555555555555555555555", "source": "spotify",
            "artist": "Artist", "title": "Track", "seconds": 201, "isrc": "USAAA2400502",
            "url": "https://open.spotify.com/track/5555555555555555555555",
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
            "url": "https://music.apple.com/kr/song/601",
        }
        sp_clean_hit = {
            "id": "spotify:track:6666666666666666666666", "source": "spotify",
            "artist": "CleanArt", "title": "CleanSong", "seconds": 180, "isrc": "USCLN2400601",
            "url": "https://open.spotify.com/track/6666666666666666666666",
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
            "url": "https://music.apple.com/us/song/701",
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
            "url": "https://open.spotify.com/track/7777777777777777777778",
        }
        ap_rev_hit = {
            "id": "apple:702", "apple_song": "702", "source": "apple_music",
            "artist": "RevArt", "title": "RevSong", "seconds": 185, "isrc": "USREV2400702",
            "url": "https://music.apple.com/kr/song/702",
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

        # 4. Empty queries from decider.plan does not raise.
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

        # 5. SPOTIFY seed transient _lookup_apple_by_isrc_checked_sync None records "error" not "single_source".
        sp_seed = self.store.upsert_track(
            track_id="spotify:track:9999999999999999999999", source=TrackSource.SPOTIFY,
            artist="ErrSeed", title="ErrSong", seconds=205, isrc="USERR2400999",
        )
        with (
            patch.object(s_empty, "_lookup_apple_by_isrc_checked_sync", return_value=None) as mock_seed_checked,
            patch.object(s_empty, "_lookup_spotify_by_isrc_sync", return_value=[]),
        ):
            res_seed = await s_empty.resolve_track_bundle_async(sp_seed["id"], country="KR")
        self.assertEqual([t["id"] for t in res_seed], [sp_seed["id"]])
        mock_seed_checked.assert_called_once()
        self.assertEqual(self.store.get_resolution(sp_seed["id"])["status"], "error")

    async def test_unexpected_sibling_lookup_exceptions_warn_and_propagate_cancellation(self):
        ap_hit = {
            "id": "apple:801", "apple_song": "801", "source": "apple_music",
            "artist": "WarnArt", "title": "WarnSong", "seconds": 195, "isrc": "USWRN2400801",
            "url": "https://music.apple.com/kr/song/801",
        }
        sp_hit = {
            "id": "spotify:track:8888888888888888888888", "source": "spotify",
            "artist": "WarnArt", "title": "WarnSong", "seconds": 195, "isrc": "USWRN2400802",
            "url": "https://open.spotify.com/track/8888888888888888888888",
        }

        def make_searcher(same: dict[str, str], *, queries=("initial query",), us_bridge_query=None):
            decider = ScriptedProgram(same, queries=queries, us_bridge_query=us_bridge_query)
            return TrackSearcher(
                self.store, allow_youtube=False, allow_live_network=True,
                apple_token_file=self.apple_file, spotify_toml=self.spotify_file,
                apple_origin="https://radio.example.org", recording_decider=decider,
            )

        # 1. Unexpected exception in ISRC sibling gather logs WARNING with exc_info and records error.
        sp_seed = self.store.upsert_track(
            track_id="spotify:track:8111111111111111111111", source=TrackSource.SPOTIFY,
            artist="WarnArt", title="WarnSong", seconds=195, isrc="USWRN2400811",
        )
        s_isrc = make_searcher({})
        with (
            patch.object(s_isrc, "_lookup_apple_by_isrc_checked_sync", side_effect=KeyError("apple_isrc_bug")),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_isrc.resolve_track_bundle_async(sp_seed["id"], country="KR")
        self.assertTrue(any("KeyError" in msg and "apple_isrc_bug" in msg for msg in logs.output), logs.output)
        self.assertTrue(any(rec.exc_info is not None for rec in logs.records))
        self.assertEqual(self.store.get_resolution(sp_seed["id"])["status"], "error")

        # 2. CancelledError in ISRC sibling gather is propagated, not swallowed or recorded as error.
        sp_cancel = self.store.upsert_track(
            track_id="spotify:track:8222222222222222222222", source=TrackSource.SPOTIFY,
            artist="WarnArt", title="CancelSong", seconds=195, isrc="USWRN2400822",
        )
        s_cancel_isrc = make_searcher({})
        with patch.object(s_cancel_isrc, "_lookup_apple_by_isrc_checked_sync", side_effect=asyncio.CancelledError):
            with self.assertRaises(asyncio.CancelledError):
                await s_cancel_isrc.resolve_track_bundle_async(sp_cancel["id"], country="KR")
        self.assertIsNone(self.store.get_resolution(sp_cancel["id"]))

        # 3. Unexpected exceptions in catalog gather emit WARNINGs; CancelledError propagates.
        yt_gather = self.store.upsert_track(
            track_id="WRNGATH0001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="GatherSong", seconds=195, channel="WarnArt - Topic",
        )
        s_gather = make_searcher({})
        with (
            patch.object(s_gather, "_search_apple_catalog_sync", side_effect=TypeError("apple_gather_bug")),
            patch.object(s_gather, "_search_spotify_api_sync", side_effect=AttributeError("spotify_gather_bug")),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_gather.resolve_track_bundle_async(yt_gather["id"], country="KR")
        self.assertTrue(any("TypeError" in msg and "apple_gather_bug" in msg for msg in logs.output), logs.output)
        self.assertTrue(any("AttributeError" in msg and "spotify_gather_bug" in msg for msg in logs.output), logs.output)
        self.assertEqual(self.store.get_resolution(yt_gather["id"])["status"], "error")

        yt_cancel = self.store.upsert_track(
            track_id="WRNCANC0001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="CancelGather", seconds=195, channel="WarnArt - Topic",
        )
        s_cancel_cat = make_searcher({})
        with (
            patch.object(s_cancel_cat, "_search_apple_catalog_sync", side_effect=asyncio.CancelledError),
            patch.object(s_cancel_cat, "_search_spotify_api_sync", return_value=[]),
        ):
            with self.assertRaises(asyncio.CancelledError):
                await s_cancel_cat.resolve_track_bundle_async(yt_cancel["id"], country="KR")
        self.assertIsNone(self.store.get_resolution(yt_cancel["id"]))

        # 4. Apple-matched fallback blocks (Spotify ISRC + Spotify clean search) both log WARNING.
        yt_ap_fb = self.store.upsert_track(
            track_id="WRNAPFB0001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="AppleFallback", seconds=195, channel="WarnArt - Topic",
        )
        s_ap_fb = make_searcher({"apple:801": "tier_1"})
        with (
            patch.object(s_ap_fb, "_search_apple_catalog_sync", return_value=[ap_hit]),
            patch.object(s_ap_fb, "_search_spotify_api_sync", side_effect=[[], TypeError("sp_clean_bug")]),
            patch.object(s_ap_fb, "_lookup_spotify_by_isrc_sync", side_effect=KeyError("sp_isrc_bug")),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_ap_fb.resolve_track_bundle_async(yt_ap_fb["id"], country="KR")
        self.assertTrue(any("KeyError" in msg and "sp_isrc_bug" in msg for msg in logs.output), logs.output)
        self.assertTrue(any("TypeError" in msg and "sp_clean_bug" in msg for msg in logs.output), logs.output)
        self.assertEqual(self.store.get_resolution(yt_ap_fb["id"])["status"], "error")

        # 5. Spotify-matched fallback blocks (Apple ISRC + Apple clean search) both log WARNING.
        yt_sp_fb = self.store.upsert_track(
            track_id="WRNSPFB0001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="SpotifyFallback", seconds=195, channel="WarnArt - Topic",
        )
        s_sp_fb = make_searcher({"spotify:track:8888888888888888888888": "tier_1"})
        with (
            patch.object(s_sp_fb, "_search_apple_catalog_sync", side_effect=[[], AttributeError("ap_clean_bug")]),
            patch.object(s_sp_fb, "_search_spotify_api_sync", return_value=[sp_hit]),
            patch.object(s_sp_fb, "_lookup_apple_by_isrc_checked_sync", side_effect=KeyError("ap_isrc_bug")),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_sp_fb.resolve_track_bundle_async(yt_sp_fb["id"], country="KR")
        self.assertTrue(any("KeyError" in msg and "ap_isrc_bug" in msg for msg in logs.output), logs.output)
        self.assertTrue(any("AttributeError" in msg and "ap_clean_bug" in msg for msg in logs.output), logs.output)
        self.assertEqual(self.store.get_resolution(yt_sp_fb["id"])["status"], "error")

        # 6. US bridge search and US bridge ISRC lookup blocks both log WARNING.
        yt_us_search = self.store.upsert_track(
            track_id="WRNUSS00001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="UsBridgeSearch", seconds=195, channel="WarnArt - Topic",
        )
        s_us_search = make_searcher({}, us_bridge_query="WarnArt UsBridgeSearch")
        with (
            patch.object(
                s_us_search, "_search_apple_catalog_sync",
                side_effect=lambda _q, _lim, cc, **_kw: (_ for _ in ()).throw(RuntimeError("us_search_bug")) if cc == "US" else [],
            ),
            patch.object(s_us_search, "_search_spotify_api_sync", return_value=[]),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_us_search.resolve_track_bundle_async(yt_us_search["id"], country="KR")
        self.assertTrue(any("RuntimeError" in msg and "us_search_bug" in msg for msg in logs.output), logs.output)
        self.assertEqual(self.store.get_resolution(yt_us_search["id"])["status"], "error")

        yt_us_isrc = self.store.upsert_track(
            track_id="WRNUSI00001", source=TrackSource.YOUTUBE,
            artist="WarnArt", title="UsBridgeIsrc", seconds=195, channel="WarnArt - Topic",
        )
        s_us_isrc = make_searcher({"apple:801": "tier_1"}, us_bridge_query="WarnArt UsBridgeIsrc")
        with (
            patch.object(
                s_us_isrc, "_search_apple_catalog_sync",
                side_effect=lambda _q, _lim, cc, **_kw: [ap_hit] if cc == "US" else [],
            ),
            patch.object(s_us_isrc, "_search_spotify_api_sync", return_value=[]),
            patch.object(s_us_isrc, "_lookup_apple_by_isrc_checked_sync", side_effect=ValueError("us_isrc_bug")),
            self.assertLogs("radio.search", level="WARNING") as logs,
        ):
            await s_us_isrc.resolve_track_bundle_async(yt_us_isrc["id"], country="KR")
        self.assertTrue(any("ValueError" in msg and "us_isrc_bug" in msg for msg in logs.output), logs.output)
        self.assertEqual(self.store.get_resolution(yt_us_isrc["id"])["status"], "error")

    @needs_the_program
    async def test_a_later_query_can_find_a_better_match(self):
        t_tier = self.store.upsert_track(
            track_id="TIERORD0001", source=TrackSource.YOUTUBE,
            artist="IU", title="Palette (Official MV)", seconds=240, channel="IU Official",
        )
        ap_tier2 = {
            "id": "apple:903", "apple_song": "903", "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 218, "isrc": "KRA381700903",
            "url": "https://music.apple.com/kr/song/903",
        }
        ap_tier1 = {
            "id": "apple:904", "apple_song": "904", "source": "apple_music",
            "artist": "IU", "title": "Palette", "seconds": 238, "isrc": "KRA381700904",
            "url": "https://music.apple.com/kr/song/904",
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

    async def test_only_confident_youtube_siblings_become_recording_links(self):
        track_id = "apple:82797334"
        video_id = "DCCWVk1fgpY"
        video = {"id": video_id, "artist": "Suzanne Vega",
                 "title": "Tom's Diner (Live At Royal Albert Hall/1986)",
                 "raw_title": "Suzanne Vega - Tom's Diner (Live At Royal Albert Hall/1986)",
                 "channel": "Suzanne Vega", "seconds": 158}
        for tier in ("tier_2", "tier_swapped", "tier_1", "tier_isrc"):
            with self.subTest(tier=tier):
                store = RadioStore(self.root / tier)
                self.addCleanup(store.close)
                store.upsert_track(
                    track_id=track_id, source=TrackSource.APPLE_MUSIC, artist="Suzanne Vega",
                    title="Tom's Diner (Live in Amagansett, New York 8/29/03)", seconds=203,
                    isrc="USA6W0522013",
                )
                search = TrackSearcher(
                    store, yt_dlp="yt-dlp", allow_youtube=True, allow_live_network=True,
                    recording_decider=ScriptedProgram({video_id: tier}),
                )
                expected = {track_id, video_id} if tier in ("tier_1", "tier_isrc") else {track_id}
                with patch.object(search, "_fetch_youtube_candidates", return_value=Videos([video])):
                    bundle = await search.resolve_track_bundle_async(track_id, country="KR", force=True)
                self.assertEqual({item["id"] for item in bundle}, expected)
                self.assertEqual(store.get_resolution(track_id)["status"],
                                 "resolved" if video_id in expected else "single_source")


if __name__ == "__main__":
    unittest.main()
