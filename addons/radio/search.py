"""Dynamic multi-source track search & verification for the Radio Lane Add-on.

Provides live search so hosts are never trapped inside a static track list:
1. Local verified catalog (SQLite `tracks`, shared across channels)
2. Local music directory scan (`music_dir`, safe non-escaping files)
3. Live YouTube search via `yt-dlp` (cancellable subprocess, SQLite commits on main loop)
4. Live public listener discovery via iTunes Search + YouTube oEmbed (strictly sanitized)
"""

from __future__ import annotations

import asyncio
import base64
from collections import OrderedDict
from collections.abc import Collection, Iterator
from dataclasses import asdict, dataclass, field
from http.client import HTTPException
from itertools import islice
import json
import logging
import math
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import threading
import time
from typing import Awaitable, Callable, TypeVar
import urllib.error
import urllib.parse
import urllib.request

from audio_files import LOCAL_TRACK_ID_RE, LOCAL_TRACK_MIME, read_local_track_slice_safe
from listening import LocalMaster
from media_vault import MediaVault
from recording_decider import Pair, RecordingDecider, Tier
from models import (
    APPLE_SONG_RE,
    VIDEO_RE,
    TrackSource,
    apple_song_id,
    identity,
    load_spotify_toml,
    normalize_isrc,
    normalize_text,
    plain,
    public_track,
    read_private_file,
    soundcloud_track_url,
    spotify_track_uri,
    video_id,
)
from store import RadioStore

LOG = logging.getLogger("radio.search")
_Cached = TypeVar("_Cached")

MIN_TRACK_SECONDS = 45
MAX_TRACK_SECONDS = 900
YOUTUBE_CACHE_TTL = 600.0
YOUTUBE_QUERY_TIMEOUT = 12.0
DISCOVER_CACHE_TTL = 300.0
MAX_CACHE_ENTRIES = 128
MAX_HTTP_BYTES = 512 * 1024
USER_AGENT = "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"
RESOLUTION_OK_TTL = 86400.0
RESOLUTION_SINGLE_SOURCE_TTL = 3600.0
RESOLUTION_RETRY_TTL = 900.0
# Winners good enough to stop before every query was tried.
_FIRST_TIERS = frozenset({Tier.TIER_ISRC.value, Tier.TIER_1.value})
STOREFRONT_APPLE_CACHE_MAX = 256
STOREFRONT_APPLE_HIT_TTL = 3600.0
STOREFRONT_APPLE_MISS_TTL = 900.0
JWT_RE = re.compile(r"[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")

_YEAR_RE = re.compile(r"(\d{4})")


_SEPARATORS = (" - ", " – ", " — ", " | ")


def _query_label(value: str) -> str:
    return " ".join(value.casefold().split())


def _matches_label(query: str, item: dict) -> bool:
    artist = _query_label(item["artist"])
    title = _query_label(item["title"])
    return any(query == artist + sep + title for sep in (*_SEPARATORS, " "))


def _suggestion_rank(query: str, item: dict) -> int:
    # Matching labels help a host choose. They never authorize a playout swap.
    if not _matches_label(query, item):
        return 4
    if item.get("source") in (TrackSource.LOCAL, TrackSource.VAULT):
        return 0
    if item.get("source", TrackSource.YOUTUBE) == TrackSource.YOUTUBE:
        channel, artist = _query_label(item.get("channel") or ""), _query_label(item["artist"])
        if channel == f"{artist} - topic":
            return 1
        if channel and channel == artist:
            return 2
    return 3


def _ranked(norm_q: str, items: list[dict], preferred: set[str] | None) -> list[dict]:
    def priority(item: dict) -> int:
        return _suggestion_rank(norm_q, item)

    preferred_order = ("spotify", "apple_music", "youtube", "soundcloud", "vault", "local")

    def _interleave(items: list[dict]) -> list[dict]:
        buckets: dict[str, list[dict]] = {}
        for it in sorted(items, key=priority):
            buckets.setdefault(it["source"], []).append(it)
        keys = [k for k in preferred_order if k in buckets] + [k for k in buckets if k not in preferred_order]
        keys.sort(key=lambda key: priority(buckets[key][0]))
        merged: list[dict] = []
        if not keys:
            return merged
        max_len = max(len(buckets[k]) for k in keys)
        for i in range(max_len):
            for k in keys:
                if i < len(buckets[k]):
                    merged.append(buckets[k][i])
        return merged

    out = []
    for played in (False, True):
        rows = [tr for tr in items if tr["recently_played"] == played]
        for exact in (True, False):
            group = _interleave([tr for tr in rows if _matches_label(norm_q, tr) == exact])
            if preferred:
                group.sort(key=lambda tr: tr["id"] not in preferred)
            out.extend(group)
    return out


def _page(ordered: list[dict], limit: int, saved: set[str]) -> list[dict]:
    others = [tr["id"] for tr in ordered if tr["id"] not in saved]
    page = saved.union(others[:limit - len(saved)])
    return [tr for tr in ordered if tr["id"] in page]


@dataclass
class ComparisonPool:
    """Candidates to reconsider once both searches have finished writing the catalog."""

    candidates: dict[str, dict] | None = None
    uploads: set[str] = field(default_factory=set)
    file_tail: Iterator[dict] = field(default_factory=lambda: iter(()))

    def refill(self, lost: set[str]) -> list[dict]:
        """Replace lost files from this query without repeating provider lookups."""
        if not self.candidates:
            return []
        rows = list(islice(self.file_tail, len(self.candidates.keys() & lost)))
        self.candidates.update((row["id"], row) for row in rows)
        return rows

    def select(self, query: str, page: list[dict], current: dict[str, dict], preferred: set[str] | None,
               missing: set[str], limit: int) -> list[dict]:
        if self.candidates is None:  # Direct IDs and single-provider lookups keep their exact results.
            return [current[t["id"]] for t in page]
        available = [current[tid] for tid in self.candidates if tid in current and tid not in missing]
        return _page(_ranked(_query_label(query), available, preferred), limit, self.uploads)


@dataclass(frozen=True, slots=True)
class Unregistered:
    """A song that was found, but that the catalogue does not take.

    `seconds` is None if nobody could read its length. Otherwise a song is not that long, or not that short.
    """

    source: TrackSource
    artist: str
    title: str
    url: str
    seconds: int | None


@dataclass(frozen=True, slots=True)
class Gaps:
    """What a search could not find out, beside the songs that it found."""

    # Services that gave no answer, or only part of it.
    unanswered: set[TrackSource] = field(default_factory=set)
    unregistered: list[Unregistered] = field(default_factory=list)

    def reply(self) -> dict:
        """The fields of a tool reply. A search that missed nothing adds no field."""
        told: dict = {}
        if self.unanswered:
            told["unanswered"] = sorted(self.unanswered)
        if self.unregistered:
            told["unregistered"] = [asdict(song) for song in self.unregistered]
        return told


@dataclass(frozen=True, slots=True)
class Judged:
    """What masc-radio-recording says about some rows: the one that is the same recording, if any is."""

    row: dict | None
    tier: str | None


def _whole_seconds(value: object) -> int:
    """A length for masc-radio-recording, which reads 0 as one nobody measured."""
    return int(round(value)) if type(value) in (int, float) and math.isfinite(value) else 0


def _reference(track: dict, source: str, seconds: int, *, channel: str | None = None, isrc: str | None = None) -> dict:
    return {
        "source": source,
        "artist": str(track.get("artist") or ""),
        "title": str(track.get("title") or ""),
        "channel": channel,
        "duration_s": seconds,
        "isrc": isrc,
    }


def _candidate(row: dict, row_id: str) -> dict:
    return {
        "id": row_id,
        "artist": str(row.get("artist") or ""),
        "title": str(row.get("title") or ""),
        "raw_title": str(row.get("raw_title") or "") or None,
        "channel": str(row.get("channel") or "") or None,
        "duration_s": _whole_seconds(row.get("seconds")),
        "isrc": normalize_isrc(row.get("isrc")),
        "playable": True,
    }


async def _judge(
    decider: RecordingDecider | None,
    reference: dict,
    rows: list[dict],
    *,
    key: str = "id",
    excluded_ids: Collection[str] = (),
    preferred_isrc: str | None = None,
) -> Judged | None:
    """The row that masc-radio-recording calls the reference's recording. None means that it did not answer."""
    batch: dict[str, dict] = {}
    for row in rows:
        row_id = row.get(key)
        if isinstance(row_id, str) and row_id:
            batch.setdefault(row_id, row)
    if not batch:
        return Judged(None, None)
    answer = await decider.select(
        reference,
        [_candidate(row, row_id) for row_id, row in batch.items()],
        excluded_ids=[row_id for row_id in batch if row_id in excluded_ids],
        preferred_isrc=preferred_isrc,
    ) if decider is not None else None
    if answer is None:
        return None
    winner = answer["winner"]
    if winner is None:
        return Judged(None, None)
    if winner["id"] in excluded_ids:
        return None
    chosen = batch.get(winner["id"])
    return Judged(chosen, winner["tier"]) if chosen is not None else None


def _parse_year(value: object) -> int | None:
    if type(value) is int and 1900 <= value <= 2100:
        return value
    if isinstance(value, str):
        m = _YEAR_RE.match(value.strip())
        if m:
            y = int(m.group(1))
            if 1900 <= y <= 2100:
                return y
    return None


def _normalize_origin(value: str | None) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip().rstrip("/")
    if not cleaned:
        return None
    parsed = urllib.parse.urlsplit(cleaned)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return None
    return f"{parsed.scheme}://{parsed.netloc}"


@dataclass(frozen=True, slots=True)
class Upload:
    """What YouTube says of a video. `credit` holds the artist and the song when YouTube names both."""

    title: str
    uploader: str
    credit: tuple[str, str] | None
    album: str
    release_year: int | None


@dataclass(frozen=True, slots=True)
class Videos:
    """Song rows of YouTube videos, and how many videos are left out because nobody read their titles."""

    rows: list[dict]
    unread: int = 0


def _read_upload(item: dict) -> Upload | None:
    """An upload from yt-dlp's description of a video. None if it says nothing."""
    title = str(item.get("title") or "").strip()
    track, artist, artists = item.get("track"), item.get("artist"), item.get("artists")
    if not (isinstance(artist, str) and artist.strip()):
        artist = ", ".join(a.strip() for a in artists if isinstance(a, str) and a.strip()) if isinstance(artists, list) else ""
    credit = (artist.strip(), track.strip()) if isinstance(track, str) and track.strip() and artist else None
    if not title and credit is None:
        return None
    album = item.get("album")
    return Upload(
        title=title,
        uploader=str(item.get("channel") or item.get("uploader") or "").strip(),
        credit=credit,
        album=album.strip() if isinstance(album, str) else "",
        release_year=_parse_year(item.get("release_year") or item.get("release_date")),
    )


def _youtube_row(vid: str, upload: Upload, credit: tuple[str, str], seconds: int | None) -> dict | None:
    """A song row for an upload. None if a name is not one short line. Nobody measured a length of None."""
    artist, title = credit
    try:
        return {
            "id": vid,
            "artist": plain(artist or "Unknown Artist", 120),
            "title": plain(title, 180),
            "seconds": seconds,
            "channel": plain(upload.uploader, 120) if upload.uploader else "",
            "album": plain(upload.album, 180) if upload.album else "",
            "release_year": upload.release_year,
            "raw_title": upload.title,
            "youtube_explicit_credit": upload.credit is not None,
        }
    except ValueError:
        return None


_LEGACY_UNMEASURED_SECONDS = 210
_MAX_PAGE_SECONDS = 86_400 * 365


def _page_seconds(value: object) -> int | None:
    """The length that yt-dlp gives for a page. A live stream has none."""
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        return None
    try:
        raw = float(value)
    except ValueError:
        return None
    if not math.isfinite(raw) or raw <= 0 or raw > _MAX_PAGE_SECONDS:
        return None
    seconds = round(raw)
    return seconds if 0 < seconds <= _MAX_PAGE_SECONDS else None


def _playable_seconds(value: object) -> int | None:
    """A page's length if a song can be that long."""
    seconds = _page_seconds(value)
    return seconds if seconds is not None and MIN_TRACK_SECONDS <= seconds <= MAX_TRACK_SECONDS else None


def _probe_duration_sync(ffprobe: str | None, path: Path) -> int | None:
    if not ffprobe:
        return None
    try:
        proc = subprocess.run(
            [
                ffprobe, "-v", "error", "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1", "--", str(path),
            ],
            capture_output=True, text=True, timeout=6, check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            val = float(proc.stdout.strip())
            if math.isfinite(val):
                sec = int(round(val))
                if 1 <= sec <= 14400:
                    return sec
    except (OSError, subprocess.SubprocessError, ValueError, OverflowError):
        pass
    return None


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse all 3xx redirects so Authorization headers and SSRF pivots can never leak."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_NO_REDIRECT_OPENER = urllib.request.build_opener(_NoRedirectHandler())


def _safe_country(country: str | None) -> str:
    if isinstance(country, str):
        c = country.strip().upper()
        if len(c) == 2 and c.isascii() and c.isalpha():
            return c
    return "US"


ITUNES_NO_SONG_STORE = {"KR"}


def _itunes_storefronts(country: str | None) -> tuple[str, ...]:
    cc = _safe_country(country)
    if cc == "US" or cc in ITUNES_NO_SONG_STORE:
        return ("US",)
    return (cc, "US")


def _apple_storefronts(country: str | None) -> tuple[str, ...]:
    cc = _safe_country(country).lower()
    return tuple(dict.fromkeys((cc, "kr", "us")))


def _measured_seconds(millis: object) -> int | None:
    """None when the service gave no usable length."""
    if type(millis) in (int, float) and math.isfinite(millis) and millis > 0:
        return max(30, min(int(round(float(millis) / 1000.0)), 1200))
    return None


# An oEmbed service answers these for a page that does not exist, or that is private.
OEMBED_NO_PAGE = frozenset({400, 401, 404})
# YouTube answers 403 for a private video. From Spotify or SoundCloud it can mean that they refuse this host.
YOUTUBE_NO_PAGE = OEMBED_NO_PAGE | {403}
# What a 404 from the services with a catalog says, written as an answer that lists no song.
NO_APPLE_SONG = {"results": {}, "data": []}
NO_SPOTIFY_TRACK = {"tracks": {"items": []}}


def _http_get_json_sync(url: str, *, timeout: float = 6.0, no_page: Collection[int] = ()) -> dict | list | None:
    """None if the service did not answer. Empty if it answered one of the `no_page` statuses."""
    if not isinstance(url, str) or not url.startswith("https://"):
        return None
    req = urllib.request.Request(
        url,
        headers={"User-Agent": USER_AGENT},
    )
    try:
        with _NO_REDIRECT_OPENER.open(req, timeout=timeout) as resp:
            if getattr(resp, "status", 200) != 200:
                return None
            raw = resp.read(MAX_HTTP_BYTES + 1)
            if len(raw) > MAX_HTTP_BYTES:
                return None
            return json.loads(raw.decode("utf-8", errors="replace"))
    except urllib.error.HTTPError as exc:
        return {} if exc.code in no_page else None
    except (OSError, HTTPException, ValueError):
        return None


def _listed(answer: object, *path: str) -> list | None:
    """The list that an answer has under these names. None if it has something else there, which is no answer."""
    for name in path:
        answer = answer.get(name) if isinstance(answer, dict) else None
    return answer if isinstance(answer, list) else None


def youtube_metadata(vid: str) -> dict | None:
    """How YouTube describes a video. Empty if it shows no such video, None if it did not answer."""
    if not VIDEO_RE.fullmatch(vid):
        return {}
    query = urllib.parse.urlencode({"url": f"https://www.youtube.com/watch?v={vid}", "format": "json"})
    data = _http_get_json_sync(f"https://www.youtube.com/oembed?{query}", timeout=5.0, no_page=YOUTUBE_NO_PAGE)
    return data if isinstance(data, dict) else None


class AutomaticFiles:
    """Per-request file evidence. SQLite stays on its owning thread."""

    def __init__(self, music_dir: Path | None, vault: Callable[[], MediaVault]):
        self.music_dir = music_dir
        self.vault = vault
        self.pending: dict[tuple[str, str | None, str | None], None] = {}
        self._checked: dict[tuple[str, str | None, str | None], bool] = {}

    def reset(self) -> None:
        self.pending.clear()
        self._checked.clear()

    def ready(self, track: dict, pin: str | None) -> bool:
        key = (track["id"], track.get("local_path"), pin)
        if key not in self._checked:
            self.pending[key] = None
        return self._checked.get(key, False)

    async def verify(self) -> set[str]:
        missing = set()
        for key in self.pending:
            tid, path, pin = key
            vault = self.vault() if tid.startswith("vault:") else None
            self._checked[key] = await _audio_available(tid, path, pin, self.music_dir, vault)
            if not self._checked[key]:
                missing.add(tid)
        self.pending.clear()
        return missing


async def _audio_available(tid: str, path: str | None, pin: str | None, music_dir: Path | None,
                           vault: MediaVault | None) -> bool:
    if tid.startswith("vault:"):
        asset = tid.removeprefix("vault:")
        return bool(vault and await vault.file_path_async(asset) and vault.audio_ready(asset))
    if not music_dir or not path or not LOCAL_TRACK_ID_RE.fullmatch(tid):
        return False
    master = LocalMaster(pin) if pin else None
    return bool(await asyncio.to_thread(read_local_track_slice_safe, music_dir, path, master=master))


class TrackSearcher:
    def __init__(
        self,
        store: RadioStore,
        *,
        music_dir: Path | None = None,
        yt_dlp: str | None = None,
        ffprobe: str | None = None,
        allow_youtube: bool = True,
        allow_live_network: bool | None = None,
        spotify_toml: Path | None = None,
        apple_token_file: Path | None = None,
        apple_origin: str | None = None,
        recording_decider: RecordingDecider | None = None,
        recording_bin: str | None = None,
    ):
        self.store = store
        self.music_dir = music_dir.resolve() if music_dir and music_dir.exists() else None
        self.yt_dlp = (yt_dlp or shutil.which("yt-dlp")) if allow_youtube else None
        self.ffprobe = ffprobe or shutil.which("ffprobe")
        self.allow_youtube = allow_youtube
        self.allow_live_network = allow_youtube if allow_live_network is None else bool(allow_live_network)
        self.spotify_toml = Path(spotify_toml) if spotify_toml else None
        self.apple_token_file = Path(apple_token_file) if apple_token_file else None
        self.apple_origin = _normalize_origin(apple_origin)
        self._yt_cache: dict[str, tuple[float, list[dict]]] = {}
        self._spotify_cache: dict[str, tuple[float, list[dict]]] = {}
        self._apple_cache: dict[str, tuple[float, list[dict]]] = {}
        self._discover_cache: dict[str, tuple[float, list[dict]]] = {}
        self._spotify_token: tuple[str, float] | None = None
        self._spotify_cooldown_until: float = 0.0
        self._spotify_stamp_seen: tuple[int, ...] | None = None
        self._spotify_gen: int = 0
        self._spotify_lock = threading.Lock()
        self._apple_token_cache: tuple[tuple[int, ...] | None, str | None] = (None, None)
        self._apple_lock = threading.Lock()
        self._inflight_bundles: dict[str, asyncio.Task[list[dict]]] = {}
        self._bg_tasks: set[asyncio.Task[object]] = set()
        self._storefront_apple_cache: OrderedDict[tuple[str, str, str], tuple[float, dict | None]] = OrderedDict()
        self._storefront_apple_inflight: dict[tuple[str, str, str], asyncio.Future[dict | None]] = {}
        if recording_decider is not None:
            self._recording_decider: RecordingDecider | None = recording_decider
        else:
            bin_path = recording_bin or shutil.which("masc-radio-recording")
            self._recording_decider = RecordingDecider(bin_path) if bin_path else None
            if bin_path is None and self.allow_live_network:
                LOG.error("masc-radio-recording is not installed, so no recording is linked with another service "
                          "and no YouTube title is read.")

    def _prune_cache(self, cache: dict[str, tuple[float, _Cached]], ttl: float, now: float):
        expired = [k for k, (ts, _) in cache.items() if now - ts > ttl]
        for k in expired:
            cache.pop(k, None)
        while len(cache) > MAX_CACHE_ENTRIES:
            oldest = min(cache.items(), key=lambda kv: kv[1][0])[0]
            cache.pop(oldest, None)

    def _scan_local_files_sync(self) -> list[dict]:
        """Pure filesystem + ffprobe scan run inside worker thread (no SQLite calls)."""
        if self.music_dir is None or not self.music_dir.is_dir():
            return []
        root = self.music_dir
        results: list[dict] = []
        unmeasured: list[Path] = []
        for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
            # Prune symlinked directories
            safe_dirs = []
            for d in dirnames:
                p = Path(dirpath) / d
                try:
                    if not p.is_symlink():
                        safe_dirs.append(d)
                except OSError:
                    pass
            dirnames[:] = safe_dirs
            for fname in filenames:
                fpath = Path(dirpath) / fname
                if fpath.suffix.lower() not in LOCAL_TRACK_MIME:
                    continue
                try:
                    linfo = fpath.lstat()
                    if stat.S_ISLNK(linfo.st_mode) or not stat.S_ISREG(linfo.st_mode):
                        continue
                    resolved = fpath.resolve(strict=True)
                    if not resolved.is_relative_to(root):
                        continue
                except OSError:
                    continue
                rel = resolved.relative_to(root)
                stem = resolved.stem
                if " - " in stem:
                    artist, title = stem.split(" - ", 1)
                elif len(rel.parts) >= 2:
                    artist, title = rel.parts[-2], stem
                else:
                    artist, title = "Local Library", stem
                sec = _probe_duration_sync(self.ffprobe, resolved)
                if sec is None:
                    unmeasured.append(rel)
                    continue
                tid = "local:" + identity("radio-local-track-v1", str(rel))
                results.append({
                    "track_id": tid,
                    "artist": artist.strip() or "Local Library",
                    "title": title.strip() or stem,
                    "seconds": sec,
                    "local_path": str(resolved),
                    "tags": ["local"],
                })
        if unmeasured:
            LOG.warning("%d local files are not registered, because %s. The first is %s.", len(unmeasured),
                        "ffprobe did not read their length" if self.ffprobe else "ffprobe is not on PATH",
                        unmeasured[0])
        return results

    def _commit_local_entries(self, entries: list[dict]) -> int:
        count = 0
        with self.store.transaction():
            for e in entries:
                try:
                    self.store.upsert_track(
                        track_id=e["track_id"],
                        source=TrackSource.LOCAL,
                        artist=e["artist"],
                        title=e["title"],
                        seconds=e["seconds"],
                        local_path=e["local_path"],
                        tags=e["tags"],
                        added_by="local-scan",
                    )
                    count += 1
                except ValueError as exc:
                    LOG.debug("Skipping local track %s: %s", e["local_path"], exc)
        return count

    def scan_local_music(self) -> int:
        return self._commit_local_entries(self._scan_local_files_sync())

    async def scan_local_music_async(self) -> int:
        entries = await asyncio.to_thread(self._scan_local_files_sync)
        return self._commit_local_entries(entries)

    async def _credits(self, uploads: list[Upload]) -> list[tuple[str, str] | None]:
        """The artist and the song of each upload. None means that masc-radio-recording did not read its title."""
        unread = [(upload.title, upload.uploader) for upload in uploads if upload.credit is None]
        read = await self._recording_decider.split(unread) if unread and self._recording_decider is not None else None
        if unread and read is None:
            LOG.warning("masc-radio-recording did not answer, so %d YouTube uploads are left out.", len(unread))
        answers = iter([None] * len(unread) if read is None else read)
        return [upload.credit or next(answers) for upload in uploads]

    async def _fetch_youtube_candidates(self, query: str, count: int, *, mixed: bool = False) -> Videos | None:
        """One bounded yt-dlp lookup. None if it brought no answer. Cancellation must also reap the child."""
        if not self.yt_dlp:
            return Videos([])
        fetch_n = max(4, min(count * 2, 12))
        cmd = [
            self.yt_dlp,
            "--ignore-config",
            "--no-playlist",
            "--dump-json",
            "--flat-playlist",
            "--no-warnings",
            "--",
            f"ytsearch{fetch_n}:{query}",
        ]
        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd, stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
            )
            try:
                output, _ = await asyncio.wait_for(proc.communicate(), timeout=YOUTUBE_QUERY_TIMEOUT)
            finally:
                if proc.returncode is None:
                    try:
                        proc.kill()
                    except ProcessLookupError:
                        pass
                    await proc.communicate()
        except TimeoutError:
            LOG.warning("yt-dlp search exceeded %ss", YOUTUBE_QUERY_TIMEOUT)
            return None
        except (OSError, subprocess.SubprocessError) as exc:
            LOG.warning("yt-dlp search failed: %s", exc)
            return None
        if proc.returncode != 0:
            LOG.warning("yt-dlp search exited with status %s", proc.returncode)
            return None
        found: list[tuple[str, Upload, int]] = []
        seen: set[str] = set()
        for line in output.decode("utf-8", errors="replace").splitlines():
            try:
                item = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(item, dict):
                continue
            vid = video_id(item.get("id") or item.get("url") or "")
            seconds = _playable_seconds(item.get("duration"))
            upload = _read_upload(item)
            if not vid or vid in seen or seconds is None or upload is None:
                continue
            seen.add(vid)
            found.append((vid, upload, seconds))
        credits = await self._credits([upload for _, upload, _ in found])
        rows = [_youtube_row(vid, upload, credit, seconds)
                for (vid, upload, seconds), credit in zip(found, credits) if credit is not None]
        candidates = [row for row in rows if row is not None]
        # Cache the bounded provider batch. Mixed queries rank after checking
        # the current channel's queue, which may change while we await a reply.
        return Videos(candidates[:fetch_n if mixed else count], credits.count(None))

    def _commit_youtube_candidates(self, candidates: list[dict], actor: str | None) -> list[dict]:
        tracks: list[dict] = []
        with self.store.transaction():
            for cand in candidates:
                try:
                    tr = self.store.upsert_track(
                        track_id=cand["id"],
                        source=TrackSource.YOUTUBE,
                        artist=cand["artist"],
                        title=cand["title"],
                        seconds=cand["seconds"],
                        channel=cand.get("channel") or "",
                        album=cand.get("album") or "",
                        release_year=cand.get("release_year"),
                        youtube_explicit_credit=cand.get("youtube_explicit_credit") is True,
                        tags=["youtube", "search"],
                        added_by=actor,
                    )
                    if tr:
                        tracks.append(tr)
                except ValueError:
                    continue
        return tracks

    def _read_page_sync(self, url: str) -> dict:
        """What yt-dlp says of one page. Empty without yt-dlp, or if it could not read the page."""
        if not self.yt_dlp:
            return {}
        try:
            proc = subprocess.run(
                [
                    self.yt_dlp, "--ignore-config", "--no-playlist",
                    "--dump-json", "--skip-download", "--no-warnings",
                    "--", url,
                ],
                capture_output=True, text=True, timeout=10, check=False,
            )
            item = json.loads(proc.stdout.splitlines()[0]) if proc.returncode == 0 and proc.stdout.strip() else None
        except (OSError, subprocess.SubprocessError, ValueError):
            return {}
        return item if isinstance(item, dict) else {}

    def _youtube_uploads_sync(self, vid: str, *, measure: bool) -> tuple[list[Upload], int | None] | None:
        """One video as yt-dlp and as YouTube describe it, in that order, and its length.

        None if YouTube did not answer.
        """
        data = youtube_metadata(vid)
        if data is None:
            return None
        if not isinstance(data.get("title"), str) or not data["title"].strip():
            return [], None
        described = Upload(data["title"].strip(), str(data.get("author_name") or "").strip(), None, "", None)
        if not measure:
            return [described], None
        item = self._read_page_sync(f"https://www.youtube.com/watch?v={vid}")
        read = _read_upload(item)
        return [described] if read is None else [read, described], _page_seconds(item.get("duration"))

    async def _look_up_youtube(self, vid: str, *, measure: bool) -> Videos | None:
        """The song row of one video, from the first description whose names fit. None if YouTube did not answer."""
        described = await asyncio.to_thread(self._youtube_uploads_sync, vid, measure=measure)
        if described is None:
            return None
        uploads, seconds = described
        for upload in uploads:
            credit, = await self._credits([upload])
            if credit is None:
                return Videos([], unread=1)
            row = _youtube_row(vid, upload, credit, seconds)
            if row is not None:
                return Videos([row])
        return Videos([])

    def _spotify_stamp(self) -> tuple[int, ...] | None:
        if self.spotify_toml is None:
            return None
        try:
            st = self.spotify_toml.lstat()
            return (st.st_ino, st.st_mode, st.st_uid, st.st_nlink, st.st_mtime_ns, st.st_ctime_ns, st.st_size)
        except OSError:
            return None

    def _load_spotify_credentials(self) -> tuple[str, str] | None:
        if self.spotify_toml is None:
            return None
        try:
            return load_spotify_toml(self.spotify_toml)
        except FileNotFoundError:
            return None
        except (OSError, ValueError) as exc:
            LOG.warning("Could not read spotify.toml safely: %s", type(exc).__name__)
            return None

    def has_spotify_credentials(self) -> bool:
        return self._load_spotify_credentials() is not None

    def invalidate_spotify_token(self) -> None:
        with self._spotify_lock:
            self._spotify_gen += 1
            self._spotify_token = None
            self._spotify_cooldown_until = 0.0
            self._spotify_stamp_seen = None

    def _spotify_access_token_sync(self) -> str | None:
        now = time.time()
        with self._spotify_lock:
            stamp = self._spotify_stamp()
            if stamp != self._spotify_stamp_seen:
                self._spotify_stamp_seen = stamp
                self._spotify_gen += 1
                self._spotify_token = None
                self._spotify_cooldown_until = 0.0
            if stamp is None:
                return None
            if self._spotify_token is not None and now < self._spotify_token[1]:
                return self._spotify_token[0]
            if now < self._spotify_cooldown_until:
                return None
            gen = self._spotify_gen
        creds = self._load_spotify_credentials()
        if creds is None:
            with self._spotify_lock:
                if self._spotify_gen == gen and self._spotify_token is None:
                    self._spotify_cooldown_until = now + 60.0
            return None
        cid, sec = creds
        auth = base64.b64encode(f"{cid}:{sec}".encode("utf-8")).decode("ascii")
        req = urllib.request.Request(
            "https://accounts.spotify.com/api/token",
            data=b"grant_type=client_credentials",
            headers={
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": "MASC-Radio/1.0",
            },
            method="POST",
        )
        req.add_unredirected_header("Authorization", f"Basic {auth}")
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=6.0) as resp:
                if getattr(resp, "status", 200) != 200:
                    with self._spotify_lock:
                        if self._spotify_gen == gen and self._spotify_token is None:
                            self._spotify_cooldown_until = now + 60.0
                    return None
                raw = resp.read(65536)
                parsed = json.loads(raw.decode("utf-8", errors="replace"))
        except (OSError, urllib.error.URLError, json.JSONDecodeError, ValueError):
            with self._spotify_lock:
                if self._spotify_gen == gen and self._spotify_token is None:
                    self._spotify_cooldown_until = now + 60.0
            return None
        tok = parsed.get("access_token") if isinstance(parsed, dict) else None
        exp = parsed.get("expires_in", 3600) if isinstance(parsed, dict) else 3600
        if not isinstance(tok, str) or not tok:
            with self._spotify_lock:
                if self._spotify_gen == gen and self._spotify_token is None:
                    self._spotify_cooldown_until = now + 60.0
            return None
        if type(exp) not in (int, float) or not math.isfinite(exp):
            exp = 3600
        ttl = max(60.0, min(float(exp) - 30.0, 3500.0))
        with self._spotify_lock:
            if self._spotify_gen == gen:
                self._spotify_token = (tok, now + ttl)
                return tok
            if self._spotify_token is not None and now < self._spotify_token[1]:
                return self._spotify_token[0]
        return None

    def _apple_token_stamp(self) -> tuple[int, ...] | None:
        if self.apple_token_file is None:
            return None
        try:
            st = self.apple_token_file.lstat()
            pst = self.apple_token_file.parent.lstat()
            return (
                st.st_ino, st.st_mode, st.st_uid, st.st_nlink, st.st_mtime_ns, st.st_ctime_ns, st.st_size,
                pst.st_ino, pst.st_mode, pst.st_uid,
            )
        except OSError:
            return None

    def _apple_access_token_sync(self) -> str | None:
        if self.apple_token_file is None:
            return None
        stamp = self._apple_token_stamp()
        if stamp is None:
            with self._apple_lock:
                self._apple_token_cache = (None, None)
            return None
        with self._apple_lock:
            cached_stamp, cached_tok = self._apple_token_cache
            if stamp == cached_stamp:
                return cached_tok
        tok: str | None = None
        try:
            raw = read_private_file(self.apple_token_file, max_bytes=8192, secret=True).decode("ascii").strip()
            if JWT_RE.fullmatch(raw):
                tok = raw
        except FileNotFoundError:
            tok = None
        except (OSError, UnicodeDecodeError, ValueError) as exc:
            LOG.warning("Could not read Apple Music token file safely: %s", type(exc).__name__)
            tok = None
        with self._apple_lock:
            self._apple_token_cache = (stamp, tok)
        return tok

    def has_apple_credentials(self) -> bool:
        return bool(self.apple_origin and self._apple_access_token_sync())

    def _apple_get_json_sync(self, url: str) -> dict | None:
        if not isinstance(url, str) or not url.startswith("https://api.music.apple.com/"):
            return None
        tok = self._apple_access_token_sync()
        origin = self.apple_origin
        if not tok or not origin:
            return None
        req = urllib.request.Request(
            url,
            headers={"User-Agent": USER_AGENT},
        )
        req.add_unredirected_header("Authorization", f"Bearer {tok}")
        req.add_unredirected_header("Origin", origin)
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=6.0) as resp:
                if getattr(resp, "status", 200) != 200:
                    return None
                raw = resp.read(MAX_HTTP_BYTES + 1)
                if len(raw) > MAX_HTTP_BYTES:
                    return None
                data = json.loads(raw.decode("utf-8", errors="replace"))
                return data if isinstance(data, dict) else None
        except urllib.error.HTTPError as exc:
            if exc.code == 401:
                with self._apple_lock:
                    if self._apple_token_cache[1] == tok:
                        self._apple_token_cache = (None, None)
            # A 404 says that this storefront does not have the song.
            return NO_APPLE_SONG if exc.code == 404 else None
        except (OSError, HTTPException, ValueError):
            return None

    @staticmethod
    def _parse_apple_song_item(item: object, cc: str) -> dict | None:
        if not isinstance(item, dict):
            return None
        sid = str(item.get("id") or "")
        if not APPLE_SONG_RE.fullmatch(sid):
            return None
        attrs = item.get("attributes")
        if not isinstance(attrs, dict):
            return None
        artist = attrs.get("artistName")
        title = attrs.get("name")
        if not (isinstance(artist, str) and isinstance(title, str)):
            return None
        sec = _measured_seconds(attrs.get("durationInMillis"))
        if sec is None:
            return None
        raw_album = attrs.get("albumName")
        raw_url = attrs.get("url")
        if isinstance(raw_url, str) and raw_url.startswith("https://music.apple.com/"):
            clean_url = raw_url
        else:
            clean_url = f"https://music.apple.com/{cc}/song/{sid}"
        try:
            clean_artist = plain(artist, 120)
            clean_title = plain(title, 180)
            clean_album = plain(raw_album, 180) if isinstance(raw_album, str) and raw_album.strip() else ""
        except ValueError:
            return None
        return {
            "id": f"apple:{sid}",
            "apple_song": sid,
            "source": TrackSource.APPLE_MUSIC.value,
            "artist": clean_artist,
            "title": clean_title,
            "seconds": sec,
            "album": clean_album,
            "release_year": _parse_year(attrs.get("releaseDate")),
            "isrc": normalize_isrc(attrs.get("isrc")),
            "url": clean_url,
        }

    def _search_apple_catalog_sync(self, query: str, limit: int, country: str) -> list[dict] | None:
        """What Apple Music sells in this country. None if it did not answer."""
        if not self.has_apple_credentials():
            return None
        cc = _safe_country(country).lower()
        params = urllib.parse.urlencode({"types": "songs", "limit": max(1, min(limit, 12)), "term": query})
        data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/search?{params}")
        results = data.get("results") if data is not None else None
        # Apple Music leaves out its songs when it finds none.
        songs = [] if isinstance(results, dict) and "songs" not in results else _listed(results, "songs", "data")
        if songs is None:
            return None
        return [parsed for item in songs if (parsed := self._parse_apple_song_item(item, cc)) is not None]

    def _lookup_apple_song_sync(self, aid: str, country: str = "KR") -> dict | None:
        """Empty if Apple Music has no such song, None if it did not answer."""
        if not self.has_apple_credentials() or not APPLE_SONG_RE.fullmatch(aid):
            return None
        answered = True
        for cc in _apple_storefronts(country):
            data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/songs/{aid}")
            songs = _listed(data, "data")
            if songs is None:
                answered = False
                continue
            for item in songs:
                parsed = self._parse_apple_song_item(item, cc)
                if parsed is not None and parsed["apple_song"] == aid:
                    return parsed
        return {} if answered else None

    def _lookup_apple_by_isrc_checked_sync(
        self, isrc: str, country: str = "KR", *, exact_storefront: bool = False
    ) -> list[dict] | None:
        clean_isrc = normalize_isrc(isrc)
        if not clean_isrc or not self.has_apple_credentials():
            return []
        answered = True
        storefronts = (_safe_country(country).lower(),) if exact_storefront else _apple_storefronts(country)
        for cc in storefronts:
            params = urllib.parse.urlencode({"filter[isrc]": clean_isrc})
            data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/songs?{params}")
            songs = _listed(data, "data")
            if songs is None:
                answered = False
                continue
            out = [
                parsed
                for item in songs
                if (parsed := self._parse_apple_song_item(item, cc)) is not None
                and parsed["isrc"] == clean_isrc
            ]
            if out:
                return out
        return [] if answered else None

    def _lookup_apple_by_isrc_sync(
        self, isrc: str, country: str = "KR", *, exact_storefront: bool = False
    ) -> list[dict]:
        return self._lookup_apple_by_isrc_checked_sync(isrc, country, exact_storefront=exact_storefront) or []

    def _search_apple_music_sync(
        self, query: str, limit: int, country: str, unanswered: set[TrackSource]
    ) -> list[dict]:
        """The songs of the first store that has any. A store that did not answer may have had the one
        that was meant, so `unanswered` names the service even when another store had songs."""
        if self.has_apple_credentials():
            silent = False
            for cc in _apple_storefronts(country):
                songs = self._search_apple_catalog_sync(query, limit, cc)
                if songs is None:
                    silent = True
                    unanswered.add(TrackSource.APPLE_MUSIC)
                elif songs:
                    return songs
            if not silent:
                return []
        # iTunes can lack a song that Apple Music has here, so it does not answer for a silent store.
        return self._discover_itunes_sync(query, limit, country, unanswered)

    @staticmethod
    def _parse_spotify_track_item(item: object) -> dict | None:
        if not isinstance(item, dict):
            return None
        suri = spotify_track_uri(item.get("uri", ""))
        if not suri:
            return None
        raw_title = item.get("name")
        if not isinstance(raw_title, str) or not raw_title.strip():
            return None
        artists = item.get("artists") or []
        artist_names = [a.get("name", "").strip() for a in artists if isinstance(a, dict) and isinstance(a.get("name"), str)]
        raw_artist = ", ".join(a for a in artist_names if a) or "Spotify Artist"
        sec = _measured_seconds(item.get("duration_ms"))
        if sec is None:
            return None
        album_obj = item.get("album") if isinstance(item.get("album"), dict) else {}
        raw_album = album_obj.get("name")
        ext_ids = item.get("external_ids") if isinstance(item.get("external_ids"), dict) else {}
        try:
            clean_artist = plain(raw_artist, 120)
            clean_title = plain(raw_title, 180)
            clean_album = plain(raw_album, 180) if isinstance(raw_album, str) and raw_album.strip() else ""
        except ValueError:
            return None
        return {
            "id": suri,
            "source": TrackSource.SPOTIFY.value,
            "artist": clean_artist,
            "title": clean_title,
            "seconds": sec,
            "album": clean_album,
            "release_year": _parse_year(album_obj.get("release_date")),
            "isrc": normalize_isrc(ext_ids.get("isrc")),
            "url": f"https://open.spotify.com/track/{suri.split(':')[-1]}",
        }

    def _spotify_get_json_sync(self, url: str) -> dict | None:
        """None if Spotify did not answer."""
        if not isinstance(url, str) or not url.startswith("https://api.spotify.com/"):
            return None
        tok = self._spotify_access_token_sync()
        if not tok:
            LOG.warning("Spotify gave no access token")
            return None
        req = urllib.request.Request(
            url,
            headers={"User-Agent": "MASC-Radio/1.0"},
        )
        req.add_unredirected_header("Authorization", f"Bearer {tok}")
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=6.0) as resp:
                if getattr(resp, "status", 200) != 200:
                    return None
                raw = resp.read(MAX_HTTP_BYTES + 1)
                if len(raw) > MAX_HTTP_BYTES:
                    return None
                data = json.loads(raw.decode("utf-8", errors="replace"))
                return data if isinstance(data, dict) else None
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return NO_SPOTIFY_TRACK
            if exc.code == 401:
                with self._spotify_lock:
                    if self._spotify_token is not None and self._spotify_token[0] == tok:
                        self._spotify_token = None
            LOG.warning("Spotify refused a lookup (HTTP %d)", exc.code)
            return None
        except (OSError, urllib.error.URLError, json.JSONDecodeError, ValueError) as exc:
            LOG.warning("Spotify did not answer a lookup (%s)", type(exc).__name__)
            return None

    def _search_spotify_api_sync(self, query: str, limit: int, country: str = "US") -> list[dict] | None:
        if self._spotify_stamp() is None:
            return []  # A station without credentials does not ask Spotify.
        params = urllib.parse.urlencode({
            "q": query,
            "type": "track",
            "limit": max(1, min(limit, 12)),
            "market": _safe_country(country),
        })
        items = _listed(self._spotify_get_json_sync(f"https://api.spotify.com/v1/search?{params}"), "tracks", "items")
        if items is None:
            return None
        return [parsed for item in items if (parsed := self._parse_spotify_track_item(item)) is not None]

    def _verify_spotify_api_sync(self, suri: str) -> dict | None:
        """Empty if Spotify has no such track, None if it did not answer."""
        tid = suri.split(":")[-1]
        data = self._spotify_get_json_sync(f"https://api.spotify.com/v1/tracks/{tid}")
        return None if data is None else self._parse_spotify_track_item(data) or {}

    def _lookup_spotify_by_isrc_sync(self, isrc: str, country: str = "KR") -> list[dict] | None:
        clean_isrc = normalize_isrc(isrc)
        if not clean_isrc:
            return []
        params = urllib.parse.urlencode({
            "q": f"isrc:{clean_isrc}",
            "type": "track",
            "limit": 3,
            "market": _safe_country(country),
        })
        items = _listed(self._spotify_get_json_sync(f"https://api.spotify.com/v1/search?{params}"), "tracks", "items")
        if items is None:
            return None
        return [
            parsed
            for item in items
            if (parsed := self._parse_spotify_track_item(item)) is not None
            and parsed["isrc"] == clean_isrc
        ]

    def _verify_spotify_oembed_sync(self, suri: str) -> dict | None:
        """Empty if Spotify has no such track, None if it did not answer."""
        tid = suri.split(":")[-1]
        track_url = f"https://open.spotify.com/track/{tid}"
        url = "https://open.spotify.com/oembed?" + urllib.parse.urlencode({"url": track_url})
        data = _http_get_json_sync(url, timeout=6.0, no_page=OEMBED_NO_PAGE)
        if not isinstance(data, dict):
            return None
        if not isinstance(data.get("title"), str):
            return {}
        # The title is the song's name. Spotify does not say who plays it, or how long it is.
        try:
            clean_artist = plain(str(data.get("author_name") or "").strip() or "Spotify", 120)
            clean_title = plain(data["title"].strip()[:180], 180)
        except ValueError:
            return {}
        return {
            "id": suri,
            "artist": clean_artist,
            "title": clean_title,
            "seconds": None,
            "album": "",
            "release_year": None,
            "isrc": None,
            "url": track_url,
        }

    def _verify_apple_lookup_sync(self, aid: str, country: str = "US") -> dict | None:
        """Empty if Apple has no such song, None if it did not answer."""
        catalog = self._lookup_apple_song_sync(aid, country) if self.has_apple_credentials() else {}
        if catalog:
            return catalog
        answered = catalog is not None
        for cc in _itunes_storefronts(country):
            url = "https://itunes.apple.com/lookup?" + urllib.parse.urlencode({
                "id": aid, "entity": "song", "country": cc,
            })
            songs = _listed(_http_get_json_sync(url, timeout=6.0), "results")
            if songs is None:
                answered = False
                continue
            for item in songs:
                if not isinstance(item, dict):
                    continue
                if item.get("wrapperType") != "track" or str(item.get("trackId")) != aid:
                    continue
                artist = item.get("artistName")
                title = item.get("trackName")
                millis = item.get("trackTimeMillis")
                if not (isinstance(artist, str) and isinstance(title, str)):
                    continue
                raw_album = item.get("collectionName")
                try:
                    clean_artist = plain(artist, 120)
                    clean_title = plain(title, 180)
                    clean_album = plain(raw_album, 180) if isinstance(raw_album, str) and raw_album.strip() else ""
                except ValueError:
                    continue
                if (sec := _measured_seconds(millis)) is None:
                    continue
                return {
                    "id": f"apple:{aid}",
                    "apple_song": aid,
                    "artist": clean_artist,
                    "title": clean_title,
                    "seconds": sec,
                    "album": clean_album,
                    "release_year": _parse_year(item.get("releaseDate")),
                    "isrc": None,
                    "url": f"https://music.apple.com/{cc.lower()}/song/{aid}",
                }
        return {} if answered else None

    def _verify_soundcloud_oembed_sync(self, sc_url: str, *, measure: bool) -> dict | None:
        """Empty if SoundCloud has no such track, None if it did not answer."""
        url = "https://soundcloud.com/oembed?" + urllib.parse.urlencode({"format": "json", "url": sc_url})
        data = _http_get_json_sync(url, timeout=6.0, no_page=OEMBED_NO_PAGE)
        if not isinstance(data, dict):
            return None
        html = data.get("html")
        if not isinstance(data.get("title"), str) or not isinstance(html, str) or (
                "/tracks/" not in html and "tracks%2F" not in html and "tracks%2f" not in html):
            return {}
        # SoundCloud writes "<title> by <account>".
        author = str(data.get("author_name") or "").strip()
        try:
            clean_artist = plain(author or "SoundCloud", 120)
            clean_title = plain(data["title"].strip().removesuffix(f" by {author}"), 180)
        except ValueError:
            return {}
        return {
            "artist": clean_artist,
            "title": clean_title,
            "seconds": _page_seconds(self._read_page_sync(sc_url).get("duration")) if measure else None,
            "url": sc_url,
        }

    def _commit_spotify_candidates(self, candidates: list[dict], actor: str | None) -> list[dict]:
        out: list[dict] = []
        with self.store.transaction():
            for cand in candidates:
                try:
                    saved = self.store.upsert_track(
                        track_id=cand["id"],
                        source=TrackSource.SPOTIFY,
                        artist=cand["artist"],
                        title=cand["title"],
                        seconds=int(cand["seconds"]),
                        url=cand["url"],
                        isrc=cand.get("isrc"),
                        album=cand.get("album") or "",
                        release_year=cand.get("release_year"),
                        tags=["spotify"],
                        added_by=actor,
                    )
                    if saved:
                        out.append(saved)
                except ValueError:
                    continue
        return out

    def _commit_apple_candidates(
        self, candidates: list[dict], actor: str | None, *, country: str = "US"
    ) -> list[dict]:
        out: list[dict] = []
        safe_cc_lower = _safe_country(country).lower()
        with self.store.transaction():
            for cand in candidates:
                sid = cand.get("apple_song") or (cand.get("id", "").removeprefix("apple:") if isinstance(cand.get("id"), str) else None)
                if not sid:
                    continue
                try:
                    saved = self.store.upsert_track(
                        track_id=f"apple:{sid}",
                        source=TrackSource.APPLE_MUSIC,
                        artist=cand["artist"],
                        title=cand["title"],
                        seconds=int(cand["seconds"]),
                        url=cand.get("url") or f"https://music.apple.com/{safe_cc_lower}/song/{sid}",
                        isrc=cand.get("isrc"),
                        album=cand.get("album") or "",
                        release_year=cand.get("release_year"),
                        tags=["apple-music"],
                        added_by=actor,
                    )
                    if saved:
                        out.append(saved)
                except ValueError:
                    continue
        return out

    def has_recording_decider(self) -> bool:
        return self._recording_decider is not None and self._recording_decider.running

    def start_recording_decider(self) -> None:
        if self._recording_decider is not None:
            self._recording_decider.start()

    async def cancel_background_tasks(self) -> None:
        tasks = list(self._bg_tasks)
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        if self._recording_decider is not None:
            await self._recording_decider.close()

    def _put_storefront_apple_cache(self, key: tuple[str, str, str], value: dict | None, now: float) -> None:
        if key in self._storefront_apple_cache:
            self._storefront_apple_cache.move_to_end(key)
        self._storefront_apple_cache[key] = (now, dict(value) if value is not None else None)
        while len(self._storefront_apple_cache) > STOREFRONT_APPLE_CACHE_MAX:
            self._storefront_apple_cache.popitem(last=False)

    async def resolve_apple_song_for_storefront_async(
        self,
        track: dict,
        *,
        country: str,
        isrc_hint: str | None = None,
        exclude_song_id: str | None = None,
    ) -> dict | None:
        """Resolve an Apple Music song ID for one exact storefront without mutating SQLite."""
        if not isinstance(track, dict) or not self.allow_live_network or not self.has_apple_credentials():
            return None
        safe_cc = _safe_country(country)
        safe_cc_lower = safe_cc.lower()
        excl = exclude_song_id if (isinstance(exclude_song_id, str) and APPLE_SONG_RE.fullmatch(exclude_song_id)) else None
        tid = str(track.get("id") or "")
        cache_key = (tid, safe_cc, excl or "")
        use_cache = bool(tid)
        if use_cache:
            now = time.monotonic()
            cached = self._storefront_apple_cache.get(cache_key)
            if cached is not None:
                ts, val = cached
                ttl = STOREFRONT_APPLE_HIT_TTL if val is not None else STOREFRONT_APPLE_MISS_TTL
                if now - ts < ttl:
                    self._storefront_apple_cache.move_to_end(cache_key)
                    return dict(val) if val is not None else None
                self._storefront_apple_cache.pop(cache_key, None)
            inflight = self._storefront_apple_inflight.get(cache_key)
            if inflight is not None:
                res = await asyncio.shield(inflight)
                return dict(res) if res is not None else None
            fut: asyncio.Future[dict | None] = asyncio.get_running_loop().create_future()
            self._storefront_apple_inflight[cache_key] = fut
        else:
            fut = None

        try:
            result, cacheable = await self._resolve_apple_storefront_impl(
                track,
                safe_cc=safe_cc,
                safe_cc_lower=safe_cc_lower,
                isrc_hint=isrc_hint,
                excl=excl,
            )
            if use_cache and cacheable:
                self._put_storefront_apple_cache(cache_key, result, time.monotonic())
            if fut is not None and not fut.done():
                fut.set_result(dict(result) if result is not None else None)
            return dict(result) if result is not None else None
        except asyncio.CancelledError:
            if fut is not None and not fut.done():
                fut.cancel()
            raise
        except Exception:
            LOG.debug("Storefront Apple resolution failed for %s (%s)", tid, safe_cc, exc_info=True)
            if fut is not None and not fut.done():
                fut.set_result(None)
            return None
        finally:
            if use_cache and self._storefront_apple_inflight.get(cache_key) is fut:
                self._storefront_apple_inflight.pop(cache_key, None)

    async def _resolve_apple_storefront_impl(
        self,
        track: dict,
        *,
        safe_cc: str,
        safe_cc_lower: str,
        isrc_hint: str | None,
        excl: str | None,
    ) -> tuple[dict | None, bool]:
        seconds = _whole_seconds(track.get("seconds"))
        saw_network_error = False
        isrc = normalize_isrc(track.get("isrc")) or normalize_isrc(isrc_hint)
        if track.get("source") == TrackSource.APPLE_MUSIC and not isrc:
            aid = str(track.get("apple_song") or str(track.get("id") or "").removeprefix("apple:"))
            if APPLE_SONG_RE.fullmatch(aid):
                meta = await asyncio.to_thread(self._lookup_apple_song_sync, aid, "US")
                saw_network_error = meta is None
                if meta:
                    isrc = normalize_isrc(meta.get("isrc"))
                    seconds = seconds or _whole_seconds(meta.get("seconds"))

        def _pack(row: dict) -> dict:
            return {"apple_song": row["apple_song"], "seconds": row.get("seconds"), "storefront": safe_cc_lower}

        # Only masc-radio-recording says which recording is the same song. Without its
        # answer nothing is chosen, and the miss is not cached.
        decider = self._recording_decider
        src_raw = track.get("source")
        reference = _reference(
            track,
            src_raw.value if isinstance(src_raw, TrackSource) else str(src_raw or "youtube"),
            seconds,
            channel=str(track.get("channel") or "").strip() or None,
            isrc=isrc,
        )
        excluded_ids = (excl,) if excl else ()

        # Step 1: Direct ISRC resolution in exact storefront.
        if isrc:
            rows = await asyncio.to_thread(self._lookup_apple_by_isrc_checked_sync, isrc, safe_cc, exact_storefront=True)
            if rows is None:
                saw_network_error = True
            else:
                # The code names a catalogue song, whatever plays it here. The title of a video
                # linked to that song can read like a cover's ("Cover Me").
                song = {**reference, "source": TrackSource.APPLE_MUSIC.value, "channel": None}
                sold = await _judge(decider, song, rows, key="apple_song", excluded_ids=excluded_ids)
                if sold is None:
                    return None, False
                if sold.row is not None:
                    return _pack(sold.row), True
                # This storefront answered that it does not sell this code. The
                # same recording is often sold there under another one, so the
                # code only breaks ties below; title, artist, edition and
                # length still decide.
                reference = {**reference, "isrc": None}

        plan = await decider.plan(reference) if decider is not None else None
        if plan is None:
            return None, False
        if "rejected" in plan:
            return None, not saw_network_error
        us_bridge_query = plan["plan"]["us_bridge_query"]

        # Step 2: Exact storefront search in safe_cc.
        pool: list[dict] = []
        for q_term in plan["plan"]["queries"]:
            rows = await asyncio.to_thread(self._search_apple_catalog_sync, q_term, 5, safe_cc)
            if rows is None:
                saw_network_error = True
                continue
            pool += rows
            same = await _judge(
                decider, reference, rows, key="apple_song", excluded_ids=excluded_ids, preferred_isrc=isrc)
            if same is None:
                return None, False
            if same.row is not None and same.tier in _FIRST_TIERS:
                return _pack(same.row), True
        same = await _judge(decider, reference, pool, key="apple_song", excluded_ids=excluded_ids, preferred_isrc=isrc)
        if same is None:
            return None, False
        if same.row is not None:
            return _pack(same.row), True

        # Step 3: US -> safe_cc ISRC bridge when safe_cc != US.
        if safe_cc != "US" and us_bridge_query:
            us_rows = await asyncio.to_thread(self._search_apple_catalog_sync, us_bridge_query, 5, "US")
            if us_rows is None:
                return None, False
            us_hit = await _judge(decider, reference, us_rows, key="apple_song", preferred_isrc=isrc)
            if us_hit is None:
                return None, False
            us_isrc = normalize_isrc(us_hit.row.get("isrc")) if us_hit.row is not None else None
            if us_isrc:
                by_isrc = await asyncio.to_thread(
                    self._lookup_apple_by_isrc_checked_sync, us_isrc, safe_cc, exact_storefront=True
                )
                if by_isrc is None:
                    return None, False
                sold = await _judge(
                    decider, {**reference, "isrc": us_isrc}, by_isrc, key="apple_song", excluded_ids=excluded_ids)
                if sold is None:
                    return None, False
                if sold.row is not None:
                    return _pack(sold.row), True

        return None, not saw_network_error

    async def resolve_track_bundle_async(
        self,
        track_id: str,
        *,
        country: str = "KR",
        actor: str | None = None,
        force: bool = False,
        unavailable_youtube: frozenset[str] = frozenset(),
    ) -> list[dict]:
        """Resolve canonical multi-provider siblings for one track with in-flight deduplication."""
        if not isinstance(track_id, str) or not track_id:
            return []
        existing_task = self._inflight_bundles.get(track_id)
        if existing_task is not None and not existing_task.done():
            return await asyncio.shield(existing_task)

        task = asyncio.create_task(
            self._resolve_track_bundle_impl(
                track_id,
                country=_safe_country(country),
                actor=actor,
                force=force,
                unavailable_youtube=unavailable_youtube,
            )
        )
        self._inflight_bundles[track_id] = task
        self._bg_tasks.add(task)

        def _cleanup(done: asyncio.Task[list[dict]]) -> None:
            self._bg_tasks.discard(done)
            if self._inflight_bundles.get(track_id) is done:
                self._inflight_bundles.pop(track_id, None)

        task.add_done_callback(_cleanup)
        return await asyncio.shield(task)

    async def _resolve_track_bundle_impl(
        self,
        track_id: str,
        *,
        country: str,
        actor: str | None,
        force: bool,
        unavailable_youtube: frozenset[str],
    ) -> list[dict]:
        track = self.store.get_track(track_id)
        if track is None:
            return []
        if not force and self.store.is_resolution_fresh(
            track_id,
            ok_ttl=RESOLUTION_OK_TTL,
            retry_ttl=RESOLUTION_RETRY_TTL,
            single_source_ttl=RESOLUTION_SINGLE_SOURCE_TTL,
        ):
            return self.store.linked_recordings(track_id) or [track]

        src = track["source"]
        if src in (TrackSource.LOCAL, TrackSource.VAULT, TrackSource.SOUNDCLOUD):
            self.store.record_resolution(track_id, "single_source")
            return [track]

        if not self.allow_live_network:
            return self.store.linked_recordings(track_id) or [track]

        existing_siblings = self.store.linked_recordings(track_id)
        bundle_ids: list[str] = [track_id]
        seen_sources: set[str] = {src}
        isrc = normalize_isrc(track.get("isrc"))
        for sib in existing_siblings:
            if sib["id"] not in bundle_ids:
                bundle_ids.append(sib["id"])
            seen_sources.add(sib["source"])
            if not isrc:
                isrc = normalize_isrc(sib.get("isrc"))

        had_error = False

        if src in (TrackSource.APPLE_MUSIC, TrackSource.SPOTIFY):
            # Enrich missing ISRC on the seed track first.
            if not isrc:
                try:
                    if src == TrackSource.APPLE_MUSIC and self.has_apple_credentials():
                        aid = track_id.removeprefix("apple:")
                        meta = await asyncio.to_thread(self._lookup_apple_song_sync, aid, country)
                        had_error = meta is None
                        if meta:
                            isrc = normalize_isrc(meta.get("isrc"))
                            self._commit_apple_candidates([meta], actor)
                            track = self.store.get_track(track_id) or track
                    elif src == TrackSource.SPOTIFY and self.has_spotify_credentials():
                        meta = await asyncio.to_thread(self._verify_spotify_api_sync, track_id)
                        had_error = meta is None
                        if meta:
                            isrc = normalize_isrc(meta.get("isrc"))
                            self._commit_spotify_candidates([meta], actor)
                            track = self.store.get_track(track_id) or track
                except Exception as exc:
                    LOG.debug("Seed ISRC lookup failed for %s: %s", track_id, exc)
                    had_error = True

            decider = self._recording_decider
            reference = _reference(track, src, track["seconds"], isrc=isrc)
            # Without the program nothing is linked, so nothing is looked up either.
            plan = await decider.plan(reference) if decider is not None else None
            if plan is None:
                had_error = True
            elif "rejected" not in plan:
                if isrc:
                    async def _find_other_apple():
                        if TrackSource.APPLE_MUSIC in seen_sources or not self.has_apple_credentials():
                            return []
                        return await asyncio.to_thread(self._lookup_apple_by_isrc_checked_sync, isrc, country)

                    async def _find_other_spotify():
                        if TrackSource.SPOTIFY in seen_sources or not self.has_spotify_credentials():
                            return []
                        return await asyncio.to_thread(self._lookup_spotify_by_isrc_sync, isrc, country)

                    apple_res, spotify_res = await asyncio.gather(
                        _find_other_apple(), _find_other_spotify(), return_exceptions=True
                    )
                    for res in (apple_res, spotify_res):
                        if isinstance(res, BaseException) and not isinstance(res, Exception):
                            raise res
                    for source, rows, commit in (
                        (TrackSource.APPLE_MUSIC, apple_res, self._commit_apple_candidates),
                        (TrackSource.SPOTIFY, spotify_res, self._commit_spotify_candidates),
                    ):
                        if isinstance(rows, Exception):
                            LOG.warning(
                                "Unexpected %s ISRC sibling lookup error for %s (%s): %s",
                                source.value, track_id, type(rows).__name__, rows, exc_info=rows,
                            )
                            had_error = True
                            continue
                        same = await _judge(decider, reference, rows) if isinstance(rows, list) else None
                        if same is None:
                            had_error = True
                        elif same.row is not None and (saved := commit([same.row], actor)):
                            bundle_ids.append(saved[0]["id"])
                            seen_sources.add(source)

                if TrackSource.YOUTUBE not in seen_sources and self.allow_youtube and self.yt_dlp:
                    try:
                        yt_query = f"{track['artist']} {track['title']} Topic"
                        videos = await self._fetch_youtube_candidates(yt_query, 5, mixed=True)
                        # The best video so far can lose to one that nobody read.
                        same = None if videos is None or videos.unread else await _judge(
                            decider, reference, videos.rows, excluded_ids=unavailable_youtube)
                        if same is None:
                            had_error = True
                        elif same.row is not None and same.tier in _FIRST_TIERS:
                            saved = self._commit_youtube_candidates([same.row], actor)
                            if saved:
                                bundle_ids.append(saved[0]["id"])
                                seen_sources.add(TrackSource.YOUTUBE)
                    except Exception as exc:
                        LOG.debug("YouTube sibling lookup failed for %s: %s", track_id, exc)
                        had_error = True

        elif src == TrackSource.YOUTUBE:
            reference = _reference(
                track, src, track["seconds"], channel=str(track.get("channel") or "").strip() or None, isrc=isrc)
            decider = self._recording_decider
            plan = await decider.plan(reference) if decider is not None else None
            if decider is None or plan is None:
                apple_match, spotify_match, had_error = None, None, True
            elif "rejected" in plan:
                self.store.record_resolution(track_id, "single_source")
                return [track]
            else:
                apple_match, spotify_match, had_error = await self._find_catalog_siblings(
                    decider, plan["plan"], reference, country=country, seen_sources=frozenset(seen_sources)
                )

            if apple_match:
                isrc = isrc or normalize_isrc(apple_match.get("isrc"))
                saved = self._commit_apple_candidates([apple_match], actor)
                if saved:
                    bundle_ids.append(saved[0]["id"])
                    seen_sources.add(TrackSource.APPLE_MUSIC)
            if spotify_match:
                isrc = isrc or normalize_isrc(spotify_match.get("isrc"))
                saved = self._commit_spotify_candidates([spotify_match], actor)
                if saved:
                    bundle_ids.append(saved[0]["id"])
                    seen_sources.add(TrackSource.SPOTIFY)

        unique_ids = list(dict.fromkeys(bundle_ids))
        if len(unique_ids) >= 2:
            recording_key = f"isrc:{isrc}" if isrc else f"track:{track_id}"
            self.store.link_recordings(recording_key, unique_ids, isrc=isrc)
        # A lookup that failed anywhere is not over, whatever it found.
        status = "error" if had_error else "resolved" if len(unique_ids) >= 2 else "single_source"
        for tid in unique_ids:
            self.store.record_resolution(tid, status)
        return self.store.linked_recordings(track_id) or [track]

    async def _find_catalog_siblings(
        self,
        decider: RecordingDecider,
        plan: dict,
        reference: dict,
        *,
        country: str,
        seen_sources: frozenset[str],
    ) -> tuple[dict | None, dict | None, bool]:
        """The Apple Music and Spotify recordings of a measured YouTube track.

        Only masc-radio-recording says which one is the same song. The first
        question it does not answer ends the search and leaves both open, since a
        recording found so far can lose to one it has not judged. The last value
        says that a lookup failed or the program gave no answer, so the track is
        tried again after RESOLUTION_RETRY_TTL.
        """
        unanswered = (None, None, True)
        isrc = reference["isrc"]
        want_apple = TrackSource.APPLE_MUSIC not in seen_sources and self.has_apple_credentials()
        want_spotify = TrackSource.SPOTIFY not in seen_sources and self.has_spotify_credentials()
        seen_queries = {" ".join(q.casefold().split()) for q in plan["queries"] if q.strip()}
        had_error = False

        def _seed(match: dict, source: TrackSource) -> dict:
            """A catalogue match as the reference, as long as the video.

            Its code only breaks ties: the search by code already ran, and this
            one must admit the reissues that the program keeps as a pair below.
            """
            return _reference(match, source.value, reference["duration_s"])

        apple_match: dict | None = None
        spotify_match: dict | None = None
        apple_pool: list[dict] = []
        spotify_pool: list[dict] = []
        for q_term in plan["queries"]:
            want_apple_q = want_apple and apple_match is None
            want_spotify_q = want_spotify and spotify_match is None
            if not want_apple_q and not want_spotify_q:
                break
            apple_res, spotify_res = await asyncio.gather(
                asyncio.to_thread(self._search_apple_catalog_sync, q_term, 5, country)
                if want_apple_q else asyncio.sleep(0, result=None),
                asyncio.to_thread(self._search_spotify_api_sync, q_term, 5, country)
                if want_spotify_q else asyncio.sleep(0, result=None),
                return_exceptions=True,
            )
            for res in (apple_res, spotify_res):
                if isinstance(res, BaseException) and not isinstance(res, Exception):
                    raise res
            # None is a service that could not be reached, not one without the song.
            if isinstance(apple_res, Exception):
                LOG.warning(
                    "Unexpected Apple Music catalog sibling search error for %r (%s): %s",
                    q_term, type(apple_res).__name__, apple_res, exc_info=apple_res,
                )
                had_error = True
            elif want_apple_q and apple_res is None:
                had_error = True
            elif isinstance(apple_res, list):
                apple_pool += apple_res
                same = await _judge(decider, reference, apple_res, preferred_isrc=isrc)
                if same is None:
                    return unanswered
                if same.tier in _FIRST_TIERS:
                    apple_match = same.row
            if isinstance(spotify_res, Exception):
                LOG.warning(
                    "Unexpected Spotify catalog sibling search error for %r (%s): %s",
                    q_term, type(spotify_res).__name__, spotify_res, exc_info=spotify_res,
                )
                had_error = True
            elif want_spotify_q and spotify_res is None:
                had_error = True
            elif isinstance(spotify_res, list):
                spotify_pool += spotify_res
                same = await _judge(
                    decider, reference, spotify_res,
                    preferred_isrc=normalize_isrc(apple_match.get("isrc")) if apple_match else isrc)
                if same is None:
                    return unanswered
                if same.tier in _FIRST_TIERS:
                    spotify_match = same.row

        if apple_match is None:
            same = await _judge(decider, reference, apple_pool, preferred_isrc=isrc)
            if same is None:
                return unanswered
            apple_match = same.row
        if spotify_match is None:
            same = await _judge(
                decider, reference, spotify_pool,
                preferred_isrc=normalize_isrc(apple_match.get("isrc")) if apple_match else isrc)
            if same is None:
                return unanswered
            spotify_match = same.row

        if apple_match and not spotify_match and want_spotify:
            if apple_match.get("isrc"):
                try:
                    by_isrc = await asyncio.to_thread(self._lookup_spotify_by_isrc_sync, apple_match["isrc"], country)
                except Exception as exc:
                    LOG.warning(
                        "Unexpected Spotify ISRC sibling lookup error for %s (%s): %s",
                        apple_match["isrc"], type(exc).__name__, exc, exc_info=True,
                    )
                    by_isrc = None
                had_error = had_error or by_isrc is None
                same = await _judge(decider, {**reference, "isrc": apple_match["isrc"]}, by_isrc or [])
                if same is None:
                    return unanswered
                spotify_match = same.row
            if not spotify_match:
                clean_sp_q = f"{apple_match['artist']} {apple_match['title']}".strip()
                clean_sp_key = " ".join(clean_sp_q.casefold().split())
                if clean_sp_q and clean_sp_key not in seen_queries:
                    seen_queries.add(clean_sp_key)
                    try:
                        by_clean = await asyncio.to_thread(self._search_spotify_api_sync, clean_sp_q, 5, country)
                    except Exception as exc:
                        LOG.warning(
                            "Unexpected Spotify catalog sibling search error for %r (%s): %s",
                            clean_sp_q, type(exc).__name__, exc, exc_info=True,
                        )
                        by_clean = None
                    had_error = had_error or by_clean is None
                    same = await _judge(
                        decider, _seed(apple_match, TrackSource.APPLE_MUSIC), by_clean or [],
                        preferred_isrc=apple_match.get("isrc"))
                    if same is None:
                        return unanswered
                    spotify_match = same.row
        elif spotify_match and not apple_match and want_apple:
            if spotify_match.get("isrc"):
                try:
                    by_isrc = await asyncio.to_thread(
                        self._lookup_apple_by_isrc_checked_sync, spotify_match["isrc"], country, exact_storefront=True
                    )
                except Exception as exc:
                    LOG.warning(
                        "Unexpected Apple Music ISRC sibling lookup error for %s (%s): %s",
                        spotify_match["isrc"], type(exc).__name__, exc, exc_info=True,
                    )
                    by_isrc = None
                had_error = had_error or by_isrc is None
                same = await _judge(decider, {**reference, "isrc": spotify_match["isrc"]}, by_isrc or [])
                if same is None:
                    return unanswered
                apple_match = same.row
            if not apple_match:
                clean_ap_q = f"{spotify_match['artist']} {spotify_match['title']}".strip()
                clean_ap_key = " ".join(clean_ap_q.casefold().split())
                if clean_ap_q and clean_ap_key not in seen_queries:
                    seen_queries.add(clean_ap_key)
                    try:
                        by_clean = await asyncio.to_thread(
                            self._search_apple_catalog_sync, clean_ap_q, 5, country
                        )
                    except Exception as exc:
                        LOG.warning(
                            "Unexpected Apple Music catalog sibling search error for %r (%s): %s",
                            clean_ap_q, type(exc).__name__, exc, exc_info=True,
                        )
                        by_clean = None
                    had_error = had_error or by_clean is None
                    same = await _judge(
                        decider, _seed(spotify_match, TrackSource.SPOTIFY), by_clean or [],
                        preferred_isrc=spotify_match.get("isrc"))
                    if same is None:
                        return unanswered
                    apple_match = same.row

        us_q = plan["us_bridge_query"]
        if apple_match is None and want_apple and _safe_country(country) != "US" and us_q:
            try:
                us_rows = await asyncio.to_thread(self._search_apple_catalog_sync, us_q, 5, "US")
            except Exception as exc:
                LOG.warning(
                    "Unexpected Apple Music US bridge search error for %r (%s): %s",
                    us_q, type(exc).__name__, exc, exc_info=True,
                )
                us_rows = None
            had_error = had_error or us_rows is None
            us_hit = await _judge(decider, reference, us_rows or [], preferred_isrc=isrc)
            if us_hit is None:
                return unanswered
            if us_hit.row is not None and us_hit.row.get("isrc"):
                try:
                    by_isrc = await asyncio.to_thread(
                        self._lookup_apple_by_isrc_checked_sync, us_hit.row["isrc"], country, exact_storefront=True
                    )
                except Exception as exc:
                    LOG.warning(
                        "Unexpected Apple Music US bridge ISRC lookup error for %s (%s): %s",
                        us_hit.row["isrc"], type(exc).__name__, exc, exc_info=True,
                    )
                    by_isrc = None
                had_error = had_error or by_isrc is None
                same = await _judge(decider, {**reference, "isrc": us_hit.row["isrc"]}, by_isrc or [])
                if same is None:
                    return unanswered
                apple_match = same.row

        if apple_match and spotify_match:
            # Each service answered on its own. Two codes can still name two recordings.
            pair = await decider.pair(
                reference["duration_s"],
                _candidate(apple_match, apple_match["id"]), _candidate(spotify_match, spotify_match["id"]))
            if pair is None:
                return unanswered
            if pair is Pair.FIRST:
                spotify_match = None
            elif pair is Pair.SECOND:
                apple_match = None
        return apple_match, spotify_match, had_error

    async def _mixed_catalog(
        self, rows: list[dict], label: str, shortlist: int, vault: MediaVault | None,
        excluded: set[str] | None = None,
        preferred: set[str] | None = None,
    ) -> list[dict]:
        """Verify station audio before truncating. Keep vault DB reads on their owning thread."""
        await asyncio.to_thread(rows.sort, key=lambda row: (
            bool(excluded and row["id"] in excluded), _suggestion_rank(label, row),
            preferred is not None and row["id"] not in preferred,
        ))
        kept = []
        for row in rows:
            if len(kept) >= shortlist and not _matches_label(label, row):
                break
            if row["source"] in (TrackSource.LOCAL, TrackSource.VAULT):
                if not await _audio_available(row["id"], row.get("local_path"), None, self.music_dir, vault):
                    continue
            kept.append(row)
            if len(kept) == 40:
                break
        return kept

    def _refresh_track_seconds(
        self, existing: dict, seconds: int | None, actor: str | None, *, url: str = ""
    ) -> dict:
        if seconds is None or seconds == existing["seconds"]:
            return existing
        with self.store.transaction():
            updated = self.store.upsert_track(
                track_id=existing["id"],
                source=TrackSource(existing["source"]),
                artist=existing["artist"],
                title=existing["title"],
                seconds=seconds,
                channel=existing.get("channel") or "",
                url=existing.get("url") or url,
                local_path=existing.get("local_path"),
                tags=existing.get("tags") or [],
                added_by=existing.get("added_by") or actor,
                isrc=existing.get("isrc"),
                album=existing.get("album") or "",
                release_year=existing.get("release_year"),
            )
        return updated or existing

    async def search(
        self,
        query: str,
        *,
        source: str = "all",
        limit: int = 8,
        actor: str | None = None,
        channel: str = "main",
        allow_live_youtube: bool = True,
        vault: MediaVault | None = None,
        country: str = "US",
        rotation: Callable[[dict[str, dict]], set[str] | None] | None = None,
        prefer_auto: Callable[[list[dict]], set[str] | None] | None = None,
        check_files: Callable[[list[dict], list[dict]], Awaitable[set[str]]] | None = None,
        comparison: ComparisonPool | None = None,
        gaps: Gaps | None = None,
    ) -> list[dict]:
        lim = max(1, min(int(limit), 20))
        q = query.strip()
        if not q:
            return []
        gaps = gaps or Gaps()
        unanswered = gaps.unanswered

        previews: dict[str, dict] = {}
        daily = rotation(previews) if rotation else None
        recently = daily if daily is not None else self.store.recently_played_track_ids(channel=channel)

        def annotate(items):
            # A provider may just have registered a new edition of today's song.
            used = rotation(previews) if rotation else None
            if used is None:
                used = self.store.recently_played_track_ids(channel) if daily is not None else recently
            return [{**tr, "recently_played": tr["id"] in used} for tr in items]

        # Direct YouTube URL / video ID lookup
        direct_vid = video_id(q)
        is_explicit_yt_url = bool(direct_vid) and not VIDEO_RE.fullmatch(q)
        if direct_vid and source in ("all", "youtube"):
            existing = self.store.get_track(direct_vid)
            if existing:
                if existing["seconds"] == _LEGACY_UNMEASURED_SECONDS and allow_live_youtube and self.allow_youtube and self.yt_dlp:
                    item = await asyncio.to_thread(self._read_page_sync, f"https://www.youtube.com/watch?v={direct_vid}")
                    existing = self._refresh_track_seconds(existing, _playable_seconds(item.get("duration")), actor)
                return annotate([existing])
            if allow_live_youtube and self.allow_youtube:
                found = await self._look_up_youtube(direct_vid, measure=True)
                if found is None or found.unread:
                    unanswered.add(TrackSource.YOUTUBE)
                elif found.rows:
                    row, = found.rows
                    if _playable_seconds(row["seconds"]) is not None:
                        return annotate(self._commit_youtube_candidates([row], actor))
                    gaps.unregistered.append(Unregistered(
                        TrackSource.YOUTUBE, row["artist"], row["title"],
                        f"https://www.youtube.com/watch?v={direct_vid}", row["seconds"]))
                    return []
            if is_explicit_yt_url:
                return []

        # Direct Spotify URI / URL lookup (prefer Web API when creds exist, else oEmbed)
        direct_sp = spotify_track_uri(q)
        if direct_sp and source in ("all", "spotify"):
            existing = self.store.get_track(direct_sp)
            if existing:
                if existing["seconds"] == _LEGACY_UNMEASURED_SECONDS and self.allow_live_network and self.has_spotify_credentials():
                    meta = await asyncio.to_thread(self._verify_spotify_api_sync, direct_sp)
                    if meta:
                        committed = self._commit_spotify_candidates([meta], actor)
                        if committed:
                            return annotate(committed)
                return annotate([existing])
            if self.allow_live_network:
                meta = None
                if self.has_spotify_credentials():
                    meta = await asyncio.to_thread(self._verify_spotify_api_sync, direct_sp)
                    if meta is None:
                        unanswered.add(TrackSource.SPOTIFY)
                if not meta:
                    meta = await asyncio.to_thread(self._verify_spotify_oembed_sync, direct_sp)
                if meta is None:
                    unanswered.add(TrackSource.SPOTIFY)
                elif meta and meta["seconds"] is None:
                    gaps.unregistered.append(Unregistered(
                        TrackSource.SPOTIFY, meta["artist"], meta["title"], meta["url"], None))
                elif meta:
                    committed = self._commit_spotify_candidates([meta], actor)
                    return annotate(committed)
            return []

        # Direct Apple Music URL / apple:<id> lookup (verifies live via public zero-auth iTunes Lookup!)
        direct_apple = apple_song_id(q) or (
            q.removeprefix("apple:") if q.startswith("apple:") and APPLE_SONG_RE.fullmatch(q.removeprefix("apple:")) else None
        )
        if direct_apple and source in ("all", "apple_music"):
            existing = self.store.get_track(f"apple:{direct_apple}")
            if existing:
                if existing["seconds"] == _LEGACY_UNMEASURED_SECONDS and self.allow_live_network:
                    meta = await asyncio.to_thread(self._verify_apple_lookup_sync, direct_apple, _safe_country(country))
                    if meta:
                        committed = self._commit_apple_candidates([meta], actor)
                        if committed:
                            return annotate(committed)
                return annotate([existing])
            if self.allow_live_network:
                meta = await asyncio.to_thread(self._verify_apple_lookup_sync, direct_apple, _safe_country(country))
                if meta is None:
                    unanswered.add(TrackSource.APPLE_MUSIC)
                elif meta:
                    committed = self._commit_apple_candidates([meta], actor)
                    return annotate(committed)
            return []

        # Direct SoundCloud URL lookup (verifies live via public zero-auth SoundCloud oEmbed!)
        direct_sc = soundcloud_track_url(q)
        if direct_sc and source in ("all", "soundcloud"):
            sc_id = f"sc:{identity('radio-sc-v1', direct_sc)[:32]}"
            existing = self.store.get_track(sc_id)
            if existing:
                if existing["seconds"] == _LEGACY_UNMEASURED_SECONDS and self.allow_live_network and self.yt_dlp:
                    item = await asyncio.to_thread(self._read_page_sync, direct_sc)
                    existing = self._refresh_track_seconds(
                        existing, _playable_seconds(item.get("duration")), actor, url=direct_sc,
                    )
                return annotate([existing])
            if self.allow_live_network:
                meta = await asyncio.to_thread(self._verify_soundcloud_oembed_sync, direct_sc, measure=True)
                if meta is None:
                    unanswered.add(TrackSource.SOUNDCLOUD)
                elif meta and _playable_seconds(meta["seconds"]) is None:
                    gaps.unregistered.append(Unregistered(
                        TrackSource.SOUNDCLOUD, meta["artist"], meta["title"], meta["url"], meta["seconds"]))
                elif meta:
                    with self.store.transaction():
                        saved = self.store.upsert_track(
                            track_id=sc_id,
                            source=TrackSource.SOUNDCLOUD,
                            artist=meta["artist"],
                            title=meta["title"],
                            seconds=meta["seconds"],
                            url=meta["url"],
                            tags=["soundcloud"],
                            added_by=actor,
                        )
                    if saved:
                        return annotate([saved])
            return []

        # 1. Local catalog matches (shared station catalog across all sources)
        discovered: dict[str, dict] = {}
        src_filter = None if source in ("all", "catalog") else source
        unplayed_by_src: dict[str, int] = {}
        norm_q = _query_label(q)

        # Only expand the normal shortlist for full labels. Unrelated matches
        # further down the catalog must not suppress a provider lookup.
        shortlist = min(lim * 2, 40)
        mixed = source == "all"
        if mixed:
            matches = self.store.matching_tracks(q)
            # Only the first sort excludes these rows. A pinned file can
            # become available before the recording grants are checked again.
            first_missing = await check_files(matches, []) if check_files else set()
            available = [row for row in matches if row["id"] not in first_missing]
            # A playable recording can already be below the catalog cutoff.
            # Resolve grants here, before the sort moves to a different thread.
            preferred = prefer_auto(matches) if prefer_auto else None
            catalog = await self._mixed_catalog(
                available, norm_q, shortlist, vault, recently if preferred is not None else daily, preferred,
            )
        elif daily is not None:
            matches = self.store.matching_tracks(q, source=src_filter)
            matches.sort(key=lambda row: row["id"] in recently)
            catalog = matches[:shortlist]
        else:
            catalog = self.store.list_tracks(query=q, source=src_filter, limit=shortlist)
        full_query = mixed and (
            any(sep in norm_q for sep in _SEPARATORS) or any(_matches_label(norm_q, t) for t in catalog)
        )
        for tr in catalog:
            if tr["id"] not in recently and (not full_query or _matches_label(norm_q, tr)):
                unplayed_by_src[tr["source"]] = unplayed_by_src.get(tr["source"], 0) + 1

        now = time.time()
        safe_cc = _safe_country(country)

        # 2. Fetch live providers concurrently so source="all" truly mixes Spotify + Apple Music + YouTube
        # even when the catalog already contains >= lim rows from a single source (e.g. YouTube)!
        want_spotify = self.allow_live_network and (
            (source == "spotify" and unplayed_by_src.get("spotify", 0) < lim)
            or (source == "all" and unplayed_by_src.get("spotify", 0) == 0)
        )
        want_apple = self.allow_live_network and (
            (source == "apple_music" and unplayed_by_src.get("apple_music", 0) < lim)
            or (source == "all" and unplayed_by_src.get("apple_music", 0) == 0)
        )
        want_yt = allow_live_youtube and self.allow_youtube and bool(self.yt_dlp) and (
            (source == "youtube" and unplayed_by_src.get("youtube", 0) < lim)
            or (source == "all" and unplayed_by_src.get("youtube", 0) == 0)
        )

        async def _fetch_sp() -> list[dict]:
            sp_key = f"sp:{safe_cc}:{norm_q}:{lim}"
            self._prune_cache(self._spotify_cache, YOUTUBE_CACHE_TTL, now)
            cached_sp = self._spotify_cache.get(sp_key)
            if cached_sp and now - cached_sp[0] <= YOUTUBE_CACHE_TTL:
                return [dict(c) for c in cached_sp[1]]
            cands = await asyncio.to_thread(self._search_spotify_api_sync, q, lim, safe_cc)
            if cands is None:
                unanswered.add(TrackSource.SPOTIFY)
                return []
            if cands:
                self._spotify_cache[sp_key] = (now, [dict(c) for c in cands])
            return cands

        async def _fetch_ap() -> list[dict]:
            ap_key = f"ap:{safe_cc}:{norm_q}:{lim}"
            self._prune_cache(self._apple_cache, YOUTUBE_CACHE_TTL, now)
            cached_ap = self._apple_cache.get(ap_key)
            if cached_ap and now - cached_ap[0] <= YOUTUBE_CACHE_TTL:
                return [dict(c) for c in cached_ap[1]]
            cands = await asyncio.to_thread(self._search_apple_music_sync, q, lim, safe_cc, unanswered)
            if cands and TrackSource.APPLE_MUSIC not in unanswered:
                self._apple_cache[ap_key] = (now, [dict(c) for c in cands])
            return cands

        async def _fetch_yt() -> list[dict]:
            cache_key = f"{source}:{norm_q}:{lim}"
            self._prune_cache(self._yt_cache, YOUTUBE_CACHE_TTL, now)
            cached = self._yt_cache.get(cache_key)
            if cached and now - cached[0] <= YOUTUBE_CACHE_TTL:
                return [dict(c) for c in cached[1]]
            videos = await self._fetch_youtube_candidates(q, lim, mixed=mixed)
            if videos is None or videos.unread:
                unanswered.add(TrackSource.YOUTUBE)
            elif videos.rows:
                self._yt_cache[cache_key] = (now, [dict(c) for c in videos.rows])
            return videos.rows if videos is not None else []

        fetch_plan: list[tuple[str, object]] = []
        if want_spotify:
            fetch_plan.append(("spotify", _fetch_sp()))
        if want_apple:
            fetch_plan.append(("apple_music", _fetch_ap()))
        if want_yt:
            fetch_plan.append(("youtube", _fetch_yt()))

        pending_uploads: dict[str, dict] = {}
        if fetch_plan:
            fetched = await asyncio.gather(*(coro for _, coro in fetch_plan))
            for (kind, _), cands in zip(fetch_plan, fetched):
                if not cands:
                    continue
                if mixed and kind == "youtube":
                    # Ranking needs the whole batch, but refreshing an unseen
                    # upload could invalidate a script on a different channel.
                    pending_uploads = {cand["id"]: cand for cand in cands}
                    previews = self.store.preview_uploads(pending_uploads)
                    discovered.update(previews)
                    continue
                if kind == "spotify":
                    committed = self._commit_spotify_candidates(cands, actor)
                elif kind == "apple_music":
                    committed = self._commit_apple_candidates(cands, actor)
                else:
                    committed = self._commit_youtube_candidates(cands, actor)
                for tr in committed:
                    # A provider can refresh a partial catalog match in this same search.
                    discovered[tr["id"]] = tr
            recently = self.store.recently_played_track_ids(channel)

        # Even an offline sort can yield while a file or grant changes.
        # Check every linked recording before deciding whether to reopen the cutoff.
        missing = set()
        if mixed and check_files:
            missing = await check_files(matches, [*catalog, *discovered.values()])
        if mixed and (fetch_plan or check_files):
            current = prefer_auto(matches) if prefer_auto else None
            if current != preferred or first_missing - missing:
                preferred = current
                used = rotation(previews) if rotation else None
                excluded = recently if preferred is not None and used is None else used
                available = [row for row in matches if row["id"] not in missing]
                catalog = await self._mixed_catalog(available, norm_q, shortlist, vault, excluded, preferred)
                if check_files:
                    missing.update(await check_files(matches, [*catalog, *discovered.values()]))
        by_id = {tr["id"]: tr for tr in catalog}
        by_id.update(discovered)

        # Group by source and round-robin interleave unplayed first, then recently_played,
        # so source="all" always delivers genuine multi-source variety instead of one provider monopolizing!
        if mixed and check_files:
            # Refill from the unexamined catalog. Rejected IDs stay out.
            seen = set(by_id)
            while True:
                rows = list(by_id.values())
                lost = by_id.keys() & missing
                if not lost:
                    # The file can still exist after the station withdraws its
                    # grant. Check the preference that earned this page a place.
                    current = prefer_auto(rows) if preferred and prefer_auto else None
                    if current is None or (preferred & by_id.keys()) <= current:
                        break
                for tid in lost:
                    del by_id[tid]
                seen.update(missing)
                remaining = [row for row in matches if row["id"] not in seen]
                if not remaining:
                    break
                used = rotation(previews) if rotation else None
                preferred = prefer_auto(remaining) if prefer_auto else None
                excluded = recently if preferred is not None and used is None else used
                more = await self._mixed_catalog(remaining, norm_q, shortlist, vault, excluded, preferred)
                if not more:
                    # The last read yielded even if it found nothing. Verify
                    # survivors once more without retrying the exhausted rows.
                    seen.update(row["id"] for row in remaining)
                else:
                    by_id.update((row["id"], row) for row in more)
                    seen.update(by_id)
                missing = await check_files(matches, list(by_id.values()))
            # Another channel can reserve an upload during the last disk read.
            # Project the metadata upsert will retain, with no wait before commit.
            if pending_uploads:
                previews = self.store.preview_uploads(pending_uploads)
                by_id.update(previews)
            recently = self.store.recently_played_track_ids(channel)
        annotated = annotate(by_id.values())
        if source == "all":
            if comparison is not None:
                # Keep service matches for late grants. Probe further files
                # only if a shortlisted file disappears during the other lookup.
                retained = {t["id"]: t for t in annotated if t["id"] not in pending_uploads}
                for match in matches:
                    if (match["id"] not in pending_uploads
                            and match["source"] not in (TrackSource.LOCAL, TrackSource.VAULT)):
                        retained.setdefault(match["id"], match)
                comparison.candidates = retained
                comparison.file_tail = (
                    row for row in available
                    if row["source"] in (TrackSource.LOCAL, TrackSource.VAULT) and row["id"] not in retained
                )

            # Both station policy and recording declarations can change during discovery.
            preferred = prefer_auto(annotated) if prefer_auto else None
            selected = _ranked(norm_q, annotated, preferred)[:lim]
            if not pending_uploads:
                return selected
            uploads = [pending_uploads[t["id"]] for t in selected if t["id"] in pending_uploads]
            if not uploads and preferred is None:
                return selected
            saved = {t["id"]: t for t in self._commit_youtube_candidates(uploads, actor)} if uploads else {}

            if comparison is not None:
                comparison.uploads.update(saved)
                comparison.candidates.update(saved)

            # Only returned uploads can change catalog grants. Keep each saved
            # upload on the page and refill the other slots from the catalog.
            # A preview that was not saved must neither grant nor revoke a source.
            used = rotation({}) if rotation else None
            pool = []
            candidates = annotated if preferred is not None else selected
            for tr in candidates:
                tid = tr["id"]
                if tid in pending_uploads and tid not in saved:
                    continue
                played = tid in used if used is not None else tr["recently_played"]
                pool.append({**saved.get(tid, tr), "recently_played": played})
            if preferred is not None and prefer_auto is not None:
                if saved and len(catalog) < len(matches):
                    # Saving an upload can grant an alternate to a service-only
                    # recording outside both shortlists, even without a config change.
                    hidden = [t for t in matches if t["id"] not in by_id and t["source"] in (
                        TrackSource.SPOTIFY, TrackSource.APPLE_MUSIC, TrackSource.SOUNDCLOUD,
                    )]
                    eligible = prefer_auto(hidden) if hidden else None
                    if eligible:
                        played_ids = recently if used is None else used
                        pool.extend({**t, "recently_played": t["id"] in played_ids}
                                    for t in hidden if t["id"] in eligible)
                return _page(_ranked(norm_q, pool, prefer_auto(pool)), lim, set(saved))

            # Two returned uploads can acquire matching credits together.
            if used is not None and any(t["recently_played"] != (t["id"] in used) for t in selected):
                page = {t["id"]: t for t in pool}
                return _ranked(norm_q, [page[tid] for tid in by_id if tid in page], None)
            return pool

        annotated.sort(key=lambda tr: (bool(tr["recently_played"]),))
        return annotated[:lim]

    def _discover_itunes_sync(
        self, query: str, limit: int, country: str, unanswered: set[TrackSource]
    ) -> list[dict]:
        """The songs of the first store that has any. `unanswered` is told of a silent one, as above."""
        for cc in _itunes_storefronts(country):
            params = urllib.parse.urlencode({
                "term": query,
                "media": "music",
                "entity": "song",
                "country": cc,
                "limit": max(1, min(limit, 12)),
            })
            songs = _listed(_http_get_json_sync(f"https://itunes.apple.com/search?{params}", timeout=5.0), "results")
            if songs is None:
                unanswered.add(TrackSource.APPLE_MUSIC)
                continue
            out: list[dict] = []
            for item in songs:
                if not isinstance(item, dict):
                    continue
                artist = item.get("artistName")
                title = item.get("trackName")
                millis = item.get("trackTimeMillis")
                if not (isinstance(artist, str) and isinstance(title, str)):
                    continue
                try:
                    clean_artist = plain(artist, 120)
                    clean_title = plain(title, 180)
                except ValueError:
                    continue
                if (sec := _measured_seconds(millis)) is None:
                    continue
                raw_tid = item.get("trackId")
                apple_sid = str(raw_tid) if isinstance(raw_tid, int) and not isinstance(raw_tid, bool) and APPLE_SONG_RE.fullmatch(str(raw_tid)) else None
                raw_album = item.get("collectionName")
                clean_album = plain(raw_album, 180) if isinstance(raw_album, str) and raw_album.strip() else ""
                out.append({
                    "id": None,
                    "video": None,
                    "apple_song": apple_sid,
                    "source": "itunes",
                    "provider": "itunes",
                    "artist": clean_artist,
                    "title": clean_title,
                    "seconds": sec,
                    "album": clean_album,
                    "release_year": _parse_year(item.get("releaseDate")),
                    "channel": "",
                    "url": f"https://music.apple.com/{cc.lower()}/song/{apple_sid}" if apple_sid else "",
                    "store": "Apple Music" if apple_sid else "iTunes",
                    "ref": f"{clean_artist} - {clean_title}",
                })
            if out:
                return out
        return []

    async def discover_public(
        self, query: str, *, limit: int = 8, country: str = "US", gaps: Gaps | None = None
    ) -> list[dict]:
        """Public web discovery endpoint: never mutates catalog, never spawns yt-dlp, never leaks private fields.

        Only a complete answer is kept for the next listener.
        """
        q = query.strip()
        if not q:
            return []
        unanswered = (gaps or Gaps()).unanswered
        lim = max(1, min(int(limit), 12))
        now = time.time()
        safe_cc = _safe_country(country)
        self._prune_cache(self._discover_cache, DISCOVER_CACHE_TTL, now)

        direct_vid = video_id(q)
        is_explicit_yt_url = bool(direct_vid) and not VIDEO_RE.fullmatch(q)
        if direct_vid:
            existing = self.store.get_track(direct_vid)
            if existing:
                proj = public_track({**existing, "provider": "catalog", "store": "Catalog", "ref": existing["id"]})
                return [proj] if proj else []
            vid_key = f"vid:{direct_vid}"
            cached_v = self._discover_cache.get(vid_key)
            if cached_v and now - cached_v[0] <= DISCOVER_CACHE_TTL:
                if cached_v[1] or is_explicit_yt_url:
                    return [dict(item) for item in cached_v[1]]
            elif not self.allow_live_network:
                if is_explicit_yt_url:
                    return []
            else:
                found = await self._look_up_youtube(direct_vid, measure=False)
                if found is None or found.unread:
                    unanswered.add(TrackSource.YOUTUBE)
                    if is_explicit_yt_url:
                        return []
                elif found.rows:
                    meta, = found.rows
                    proj = public_track({
                        "id": meta["id"],
                        "video": meta["id"],
                        "source": TrackSource.YOUTUBE.value,
                        "provider": "youtube",
                        "artist": meta["artist"],
                        "title": meta["title"],
                        "seconds": meta["seconds"],
                        "channel": meta["channel"],
                        "url": f"https://www.youtube.com/watch?v={meta['id']}",
                        "store": "YouTube",
                        "ref": meta["id"],
                    })
                    out_v = [proj] if proj else []
                    self._discover_cache[vid_key] = (now, [dict(item) for item in out_v])
                    if out_v or is_explicit_yt_url:
                        return out_v
                else:
                    self._discover_cache[vid_key] = (now, [])
                    if is_explicit_yt_url:
                        return []

        direct_sp = spotify_track_uri(q)
        if direct_sp:
            existing = self.store.get_track(direct_sp)
            if existing:
                proj = public_track({**existing, "provider": "catalog", "store": "Spotify", "ref": existing["id"]})
                return [proj] if proj else []
            sp_key = f"spurl:{direct_sp}"
            cached_sp = self._discover_cache.get(sp_key)
            if cached_sp and now - cached_sp[0] <= DISCOVER_CACHE_TTL:
                return [dict(item) for item in cached_sp[1]]
            if not self.allow_live_network:
                return []
            meta = await asyncio.to_thread(self._verify_spotify_oembed_sync, direct_sp)
            if meta is None:
                unanswered.add(TrackSource.SPOTIFY)
                return []
            out_sp: list[dict] = []
            if meta:
                proj = public_track({
                    "id": meta["id"],
                    "source": TrackSource.SPOTIFY.value,
                    "provider": "spotify",
                    "artist": meta["artist"],
                    "title": meta["title"],
                    "seconds": meta["seconds"],
                    "url": meta["url"],
                    "store": "Spotify",
                    "ref": meta["id"],
                })
                if proj:
                    out_sp.append(proj)
            self._discover_cache[sp_key] = (now, [dict(item) for item in out_sp])
            return out_sp

        direct_ap = apple_song_id(q)
        if direct_ap:
            existing = self.store.get_track(f"apple:{direct_ap}")
            if existing:
                proj = public_track({**existing, "provider": "catalog", "store": "Apple Music", "ref": existing["id"]})
                return [proj] if proj else []
            ap_key = f"apurl:{safe_cc}:{direct_ap}"
            cached_ap = self._discover_cache.get(ap_key)
            if cached_ap and now - cached_ap[0] <= DISCOVER_CACHE_TTL:
                return [dict(item) for item in cached_ap[1]]
            if not self.allow_live_network:
                return []
            meta = await asyncio.to_thread(self._verify_apple_lookup_sync, direct_ap, safe_cc)
            if meta is None:
                unanswered.add(TrackSource.APPLE_MUSIC)
                return []
            out_ap: list[dict] = []
            if meta:
                proj = public_track({
                    "id": meta["id"],
                    "apple_song": direct_ap,
                    "source": TrackSource.APPLE_MUSIC.value,
                    "provider": "apple_music",
                    "artist": meta["artist"],
                    "title": meta["title"],
                    "seconds": meta["seconds"],
                    "url": meta["url"],
                    "store": "Apple Music",
                    "ref": meta["url"],
                })
                if proj:
                    out_ap.append(proj)
            self._discover_cache[ap_key] = (now, [dict(item) for item in out_ap])
            return out_ap

        direct_sc = soundcloud_track_url(q)
        if direct_sc:
            sc_id = f"sc:{identity('radio-sc-v1', direct_sc)[:32]}"
            existing = self.store.get_track(sc_id)
            if existing:
                proj = public_track({**existing, "provider": "catalog", "store": "SoundCloud", "ref": existing["id"]})
                return [proj] if proj else []
            sc_key = f"scurl:{sc_id}"
            cached_sc = self._discover_cache.get(sc_key)
            if cached_sc and now - cached_sc[0] <= DISCOVER_CACHE_TTL:
                return [dict(item) for item in cached_sc[1]]
            if not self.allow_live_network:
                return []
            meta = await asyncio.to_thread(self._verify_soundcloud_oembed_sync, direct_sc, measure=False)
            if meta is None:
                unanswered.add(TrackSource.SOUNDCLOUD)
                return []
            out_sc: list[dict] = []
            if meta:
                proj = public_track({
                    "id": sc_id,
                    "source": TrackSource.SOUNDCLOUD.value,
                    "provider": "soundcloud",
                    "artist": meta["artist"],
                    "title": meta["title"],
                    "seconds": meta["seconds"],
                    "url": meta["url"],
                    "store": "SoundCloud",
                    "ref": meta["url"],
                })
                if proj:
                    out_sc.append(proj)
            self._discover_cache[sc_key] = (now, [dict(item) for item in out_sc])
            return out_sc

        cache_key = f"{safe_cc}:{normalize_text(q)}:{lim}"
        cached = self._discover_cache.get(cache_key)
        if cached and now - cached[0] <= DISCOVER_CACHE_TTL:
            return [dict(item) for item in cached[1]]

        results: list[dict] = []
        seen_keys: set[str] = set()
        for tr in self.store.list_tracks(query=q, limit=lim):
            k = normalize_text(f"{tr['artist']} {tr['title']}")
            if k not in seen_keys:
                seen_keys.add(k)
                proj = public_track({**tr, "provider": "catalog", "store": "Catalog", "ref": tr["id"]})
                if proj:
                    results.append(proj)

        if len(results) < lim and self.allow_live_network:
            itunes = await asyncio.to_thread(
                self._discover_itunes_sync, q, lim - len(results), safe_cc, unanswered)
            for item in itunes:
                k = normalize_text(f"{item['artist']} {item['title']}")
                if k not in seen_keys:
                    seen_keys.add(k)
                    proj = public_track(item)
                    if proj:
                        results.append(proj)

        if not unanswered:
            self._discover_cache[cache_key] = (now, [dict(item) for item in results[:lim]])
        return results[:lim]
