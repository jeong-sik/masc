"""Dynamic multi-source track search & verification for the Radio Lane Add-on.

Provides live search so hosts are never trapped inside a static track list:
1. Local verified catalog (SQLite `tracks`, shared across channels)
2. Local music directory scan (`music_dir`, safe non-escaping files)
3. Live YouTube search via `yt-dlp` (subprocess in worker thread, SQLite commits on main loop)
4. Live public listener discovery via iTunes Search + YouTube oEmbed (strictly sanitized)
"""

from __future__ import annotations

import asyncio
import json
import logging
import math
import os
from pathlib import Path
import shutil
import stat
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request

from models import (
    APPLE_SONG_RE,
    VIDEO_RE,
    TrackSource,
    apple_song_id,
    identity,
    normalize_text,
    plain,
    public_track,
    spotify_track_uri,
    video_id,
)
from store import RadioStore

LOG = logging.getLogger("radio.search")

AUDIO_EXTS = {".mp3", ".m4a", ".flac", ".wav", ".ogg", ".opus", ".aac"}
MIN_TRACK_SECONDS = 45
MAX_TRACK_SECONDS = 900
YOUTUBE_CACHE_TTL = 600.0
DISCOVER_CACHE_TTL = 300.0
MAX_CACHE_ENTRIES = 128
MAX_HTTP_BYTES = 512 * 1024


def _is_official_channel(uploader: str) -> tuple[bool, bool]:
    low = uploader.casefold()
    is_topic = low.endswith(" - topic") or "vevo" in low
    is_official = "official" in low or "records" in low or "music" in low or "soundtrack" in low
    return is_topic, is_official


def _yt_rank_key(cand: dict, query_norm: str) -> tuple:
    is_verified = bool(cand.get("channel_is_verified"))
    is_topic, is_official = _is_official_channel(cand.get("channel") or "")
    title_norm = normalize_text(f"{cand.get('artist', '')} {cand.get('title', '')}")
    matches_query = bool(query_norm) and query_norm in title_norm
    dur = int(cand.get("seconds") or 240)
    # Prefer verified official/topic music tracks of typical song length (~4 min)
    return (
        not is_verified,
        not is_topic,
        not is_official,
        not matches_query,
        abs(dur - 240),
    )


def _split_artist_title(raw_title: str, uploader: str) -> tuple[str, str]:
    cleaned_uploader = uploader.replace(" - Topic", "").strip()
    for sep in (" - ", " – ", " — ", " | "):
        if sep in raw_title:
            left, right = raw_title.split(sep, 1)
            if left.strip() and right.strip():
                return left.strip()[:120], right.strip()[:180]
    return (cleaned_uploader or "Unknown Artist")[:120], raw_title.strip()[:180]


def _probe_duration_sync(ffprobe: str | None, path: Path) -> int:
    if not ffprobe:
        return 180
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
    return 180


def _http_get_json_sync(url: str, *, timeout: float = 6.0) -> dict | list | None:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if getattr(resp, "status", 200) != 200:
                return None
            raw = resp.read(MAX_HTTP_BYTES + 1)
            if len(raw) > MAX_HTTP_BYTES:
                return None
            return json.loads(raw.decode("utf-8", errors="replace"))
    except (OSError, urllib.error.URLError, json.JSONDecodeError, ValueError):
        return None


class TrackSearcher:
    def __init__(
        self,
        store: RadioStore,
        *,
        music_dir: Path | None = None,
        yt_dlp: str | None = None,
        ffprobe: str | None = None,
        allow_youtube: bool = True,
    ):
        self.store = store
        self.music_dir = music_dir.resolve() if music_dir and music_dir.exists() else None
        self.yt_dlp = (yt_dlp or shutil.which("yt-dlp")) if allow_youtube else None
        self.ffprobe = ffprobe or shutil.which("ffprobe")
        self.allow_youtube = allow_youtube
        self._yt_cache: dict[str, tuple[float, list[dict]]] = {}
        self._discover_cache: dict[str, tuple[float, list[dict]]] = {}

    def _prune_cache(self, cache: dict[str, tuple[float, list[dict]]], ttl: float, now: float):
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
                if fpath.suffix.lower() not in AUDIO_EXTS:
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
                tid = "local:" + identity("radio-local-track-v1", str(rel))
                results.append({
                    "track_id": tid,
                    "artist": artist.strip() or "Local Library",
                    "title": title.strip() or stem,
                    "seconds": sec,
                    "local_path": str(resolved),
                    "tags": ["local"],
                })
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

    def _fetch_youtube_candidates_sync(self, query: str, count: int) -> list[dict]:
        """Pure subprocess yt-dlp lookup run in worker thread (never touches SQLite)."""
        if not self.yt_dlp:
            return []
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
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=12, check=False)
        except (OSError, subprocess.SubprocessError) as exc:
            LOG.warning("yt-dlp search failed: %s", exc)
            return []
        if proc.returncode != 0:
            return []
        candidates: list[dict] = []
        seen: set[str] = set()
        for line in proc.stdout.splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                item = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(item, dict):
                continue
            vid = video_id(item.get("id") or item.get("url") or "")
            if not vid or vid in seen:
                continue
            raw_dur = item.get("duration")
            if raw_dur is None:
                continue
            try:
                val = float(raw_dur)
                if not math.isfinite(val):
                    continue
                sec = int(round(val))
            except (TypeError, ValueError, OverflowError):
                continue
            if not (MIN_TRACK_SECONDS <= sec <= MAX_TRACK_SECONDS):
                continue
            raw_title = str(item.get("title") or "").strip()
            uploader = str(item.get("channel") or item.get("uploader") or "").strip()
            if not raw_title:
                continue
            artist, title = _split_artist_title(raw_title, uploader)
            try:
                clean_artist = plain(artist, 120)
                clean_title = plain(title, 180)
                clean_uploader = plain(uploader, 120) if uploader else ""
            except ValueError:
                continue
            seen.add(vid)
            candidates.append({
                "id": vid,
                "artist": clean_artist,
                "title": clean_title,
                "seconds": sec,
                "channel": clean_uploader,
                "channel_is_verified": bool(item.get("channel_is_verified")),
            })
        query_norm = normalize_text(query)
        candidates.sort(key=lambda c: _yt_rank_key(c, query_norm))
        return candidates[:count]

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
                        tags=["youtube", "search"],
                        added_by=actor,
                    )
                    if tr:
                        tracks.append(tr)
                except ValueError:
                    continue
        return tracks

    def _verify_youtube_oembed_sync(self, vid: str) -> dict | None:
        url = f"https://www.youtube.com/oembed?url={urllib.parse.quote(f'https://www.youtube.com/watch?v={vid}', safe='')}&format=json"
        data = _http_get_json_sync(url, timeout=5.0)
        if not isinstance(data, dict):
            return None
        raw_title = data.get("title")
        author = data.get("author_name") or ""
        if not isinstance(raw_title, str) or not raw_title.strip():
            return None
        artist, title = _split_artist_title(raw_title, str(author))
        try:
            clean_artist = plain(artist, 120)
            clean_title = plain(title, 180)
            clean_author = plain(str(author), 120) if author else ""
        except ValueError:
            return None
        return {
            "id": vid,
            "artist": clean_artist,
            "title": clean_title,
            "seconds": 210,
            "channel": clean_author,
        }

    def _verify_youtube_url_sync(self, vid: str) -> dict | None:
        meta = self._verify_youtube_oembed_sync(vid)
        if meta is None:
            return None
        if self.yt_dlp:
            try:
                proc = subprocess.run(
                    [
                        self.yt_dlp, "--ignore-config", "--no-playlist",
                        "--dump-json", "--skip-download", "--no-warnings",
                        "--", f"https://www.youtube.com/watch?v={vid}",
                    ],
                    capture_output=True, text=True, timeout=10, check=False,
                )
                if proc.returncode == 0 and proc.stdout.strip():
                    parsed = json.loads(proc.stdout.splitlines()[0])
                    if isinstance(parsed, dict) and parsed.get("duration") is not None:
                        val = float(parsed["duration"])
                        if math.isfinite(val):
                            d = int(round(val))
                            if MIN_TRACK_SECONDS <= d <= MAX_TRACK_SECONDS:
                                meta["seconds"] = d
            except (OSError, subprocess.SubprocessError, ValueError, OverflowError, json.JSONDecodeError):
                pass
        return meta

    async def search(
        self,
        query: str,
        *,
        source: str = "all",
        limit: int = 8,
        actor: str | None = None,
        channel: str = "main",
        allow_live_youtube: bool = True,
    ) -> list[dict]:
        lim = max(1, min(int(limit), 20))
        q = query.strip()
        if not q:
            return []

        recently = self.store.recently_played_track_ids(channel=channel)

        # Direct YouTube URL / video ID lookup
        direct_vid = video_id(q)
        is_explicit_yt_url = bool(direct_vid) and not VIDEO_RE.fullmatch(q)
        if direct_vid and source in ("all", "youtube"):
            existing = self.store.get_track(direct_vid)
            if existing:
                return [{**existing, "recently_played": existing["id"] in recently}]
            if allow_live_youtube:
                meta = await asyncio.to_thread(self._verify_youtube_url_sync, direct_vid)
                if meta:
                    committed = self._commit_youtube_candidates([meta], actor)
                    return [{**tr, "recently_played": tr["id"] in recently} for tr in committed]
            if is_explicit_yt_url:
                return []

        # Direct Spotify URI / URL lookup
        direct_sp = spotify_track_uri(q)
        if direct_sp and source in ("all", "spotify"):
            existing = self.store.get_track(direct_sp)
            if existing:
                return [{**existing, "recently_played": existing["id"] in recently}]
            return []

        # Direct Apple Music URL / apple:<id> lookup
        direct_apple = apple_song_id(q) or (
            q.removeprefix("apple:") if q.startswith("apple:") and APPLE_SONG_RE.fullmatch(q.removeprefix("apple:")) else None
        )
        if direct_apple and source in ("all", "apple_music"):
            existing = self.store.get_track(f"apple:{direct_apple}")
            if existing:
                return [{**existing, "recently_played": existing["id"] in recently}]
            return []

        # 1. Local catalog matches (shared station catalog)
        results: list[dict] = []
        seen_ids: set[str] = set()
        src_filter = None if source in ("all", "catalog") else source
        for tr in self.store.list_tracks(query=q, source=src_filter, limit=lim):
            if tr["id"] not in seen_ids:
                seen_ids.add(tr["id"])
                results.append(dict(tr))

        # 2. Live Apple Music / iTunes catalog search when explicitly requested
        if source == "apple_music" and len(results) < lim:
            itunes_hits = await asyncio.to_thread(self._discover_itunes_sync, q, lim - len(results), "US")
            with self.store.transaction():
                for item in itunes_hits:
                    sid = item.get("apple_song")
                    if not sid:
                        continue
                    try:
                        saved = self.store.upsert_track(
                            track_id=f"apple:{sid}",
                            source=TrackSource.APPLE_MUSIC,
                            artist=item["artist"],
                            title=item["title"],
                            seconds=int(item["seconds"]),
                            url=item.get("url") or f"https://music.apple.com/us/song/{sid}",
                            tags=["apple-music"],
                            added_by=actor,
                        )
                    except ValueError:
                        continue
                    if saved and saved["id"] not in seen_ids:
                        seen_ids.add(saved["id"])
                        results.append(dict(saved))

        # 3. Live YouTube search when requested and catalog doesn't fill limit
        if allow_live_youtube and source in ("all", "youtube") and len(results) < lim and self.yt_dlp:
            cache_key = f"{normalize_text(q)}:{lim}"
            now = time.time()
            self._prune_cache(self._yt_cache, YOUTUBE_CACHE_TTL, now)
            cached = self._yt_cache.get(cache_key)
            if cached and now - cached[0] <= YOUTUBE_CACHE_TTL:
                yt_candidates = [dict(c) for c in cached[1]]
            else:
                yt_candidates = await asyncio.to_thread(self._fetch_youtube_candidates_sync, q, lim)
                if yt_candidates:
                    self._yt_cache[cache_key] = (now, [dict(c) for c in yt_candidates])
            committed = self._commit_youtube_candidates(yt_candidates, actor)
            for tr in committed:
                if tr["id"] not in seen_ids:
                    seen_ids.add(tr["id"])
                    results.append(dict(tr))

        # Mark per-channel recently_played and sort unplayed first
        out = [{**tr, "recently_played": tr["id"] in recently} for tr in results]
        out.sort(key=lambda tr: (bool(tr["recently_played"]),))
        return out[:lim]

    def _discover_itunes_sync(self, query: str, limit: int, country: str) -> list[dict]:
        params = urllib.parse.urlencode({
            "term": query,
            "media": "music",
            "entity": "song",
            "country": country[:2].upper() if country else "US",
            "limit": max(1, min(limit, 12)),
        })
        data = _http_get_json_sync(f"https://itunes.apple.com/search?{params}", timeout=5.0)
        if not isinstance(data, dict):
            return []
        out: list[dict] = []
        for item in data.get("results", []):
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
            sec = int(round(int(millis) / 1000.0)) if isinstance(millis, (int, float)) and millis > 0 else 210
            raw_tid = item.get("trackId")
            apple_sid = str(raw_tid) if isinstance(raw_tid, int) and APPLE_SONG_RE.fullmatch(str(raw_tid)) else None
            out.append({
                "id": None,
                "video": None,
                "apple_song": apple_sid,
                "source": "itunes",
                "provider": "itunes",
                "artist": clean_artist,
                "title": clean_title,
                "seconds": max(30, min(sec, 1200)),
                "channel": "",
                "url": f"https://music.apple.com/us/song/{apple_sid}" if apple_sid else "",
                "store": "Apple Music" if apple_sid else "iTunes",
                "ref": f"{clean_artist} - {clean_title}",
            })
        return out

    async def discover_public(self, query: str, *, limit: int = 8, country: str = "US") -> list[dict]:
        """Public web discovery endpoint: never mutates catalog, never spawns yt-dlp, never leaks private fields."""
        q = query.strip()
        if not q:
            return []
        lim = max(1, min(int(limit), 12))
        now = time.time()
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
            else:
                meta = await asyncio.to_thread(self._verify_youtube_oembed_sync, direct_vid)
                if meta:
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

        cache_key = f"{country.upper()}:{normalize_text(q)}:{lim}"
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

        if len(results) < lim:
            itunes = await asyncio.to_thread(self._discover_itunes_sync, q, lim - len(results), country)
            for item in itunes:
                k = normalize_text(f"{item['artist']} {item['title']}")
                if k not in seen_keys:
                    seen_keys.add(k)
                    proj = public_track(item)
                    if proj:
                        results.append(proj)

        self._discover_cache[cache_key] = (now, [dict(item) for item in results[:lim]])
        return results[:lim]
