"""Track catalog and canonical recording persistence methods for RadioStore."""

from __future__ import annotations

import json
import logging
import sqlite3
import time
from collections.abc import Callable, Iterable, Iterator
from pathlib import Path
from typing import overload

from models import (
    APPLE_SONG_RE,
    KEY_RE,
    Recording,
    RecordingAccess,
    TrackSource,
    apple_song_id,
    handle,
    identity,
    normalize_isrc,
    normalize_text,
    plain,
    read_private_file,
    soundcloud_track_url,
    spotify_track_uri,
    token,
    video_id,
)
from store_schema import MAX_SEED_BYTES
from store_session import StoreSession

LOG = logging.getLogger("radio.store")


class TracksStoreMixin(StoreSession):
    # ---- Tracks (Shared Verified Catalog) ----

    @overload
    def _row_to_track(self, row: sqlite3.Row) -> dict: ...

    @overload
    def _row_to_track(self, row: None) -> None: ...

    def _row_to_track(self, row: sqlite3.Row | None) -> dict | None:
        if row is None:
            return None
        d = dict(row)
        # Older catalogs cached unverified matches. Never promote them to a recording grant.
        d.pop("fallback_video", None)
        d.pop("youtube_credit_names", None)
        try:
            d["tags"] = json.loads(d.pop("tags_json") or "[]")
        except json.JSONDecodeError:
            d["tags"] = []
        d["video"] = d["id"] if d["source"] == TrackSource.YOUTUBE else None
        return d

    def upsert_track(
        self,
        *,
        track_id: str,
        source: TrackSource,
        artist: str,
        title: str,
        seconds: int,
        channel: str = "",
        url: str = "",
        local_path: str | None = None,
        tags: list[str] | None = None,
        added_by: str | None = None,
        isrc: str | None = None,
        album: str = "",
        release_year: int | None = None,
        youtube_explicit_credit: bool = False,
        now: float | None = None,
    ) -> dict:
        if not isinstance(source, TrackSource):
            source = TrackSource(source)
        if source == TrackSource.YOUTUBE:
            vid = video_id(track_id)
            if not vid:
                raise ValueError("YouTube track requires a valid 11-character video ID")
            clean_id = vid
            clean_url = f"https://www.youtube.com/watch?v={vid}"
            clean_local = None
        elif source == TrackSource.SPOTIFY:
            uri = spotify_track_uri(track_id)
            if not uri:
                raise ValueError("Spotify track requires a valid spotify:track URI")
            clean_id = uri
            clean_url = f"https://open.spotify.com/track/{uri.split(':')[-1]}"
            clean_local = None
        elif source == TrackSource.APPLE_MUSIC:
            aid = apple_song_id(track_id) or (
                track_id.removeprefix("apple:") if isinstance(track_id, str) and APPLE_SONG_RE.fullmatch(track_id.removeprefix("apple:")) else None
            )
            if not aid:
                raise ValueError("Apple Music track requires a valid song ID or music.apple.com URL")
            clean_id = f"apple:{aid}"
            clean_url = f"https://music.apple.com/us/song/{aid}"
            clean_local = None
        elif source == TrackSource.SOUNDCLOUD:
            sc_url = soundcloud_track_url(url or track_id)
            if not sc_url:
                raise ValueError("SoundCloud track requires a valid https://soundcloud.com/<user>/<track> URL")
            clean_id = f"sc:{identity('radio-sc-v1', sc_url)[:32]}"
            clean_url = sc_url
            clean_local = None
        elif source == TrackSource.VAULT:
            asset_id = track_id.removeprefix("vault:") if isinstance(track_id, str) else ""
            if not KEY_RE.fullmatch(asset_id):
                raise ValueError("Vault track requires a valid vault:<sha256> ID")
            clean_id = f"vault:{asset_id}"
            clean_url = ""
            clean_local = None
        else:
            if not isinstance(track_id, str) or not track_id.startswith("local:") or not local_path or "\x00" in local_path:
                raise ValueError("Local track requires a local: ID and valid path")
            token(track_id.split(":", 1)[1])
            clean_id = track_id
            clean_url = ""
            clean_local = local_path

        clean_artist = plain(artist, 120)
        clean_title = plain(title, 180)
        if type(seconds) is not int or not (1 <= seconds <= 14400):
            raise ValueError("Track duration must be between 1 and 14400 seconds")
        clean_channel = plain(channel, 120) if channel else ""
        clean_tags = [plain(t, 40) for t in (tags or []) if isinstance(t, str) and t.strip()][:16]
        clean_added_by = handle(added_by) if added_by else None
        clean_isrc = normalize_isrc(isrc)
        clean_album = plain(album, 180) if isinstance(album, str) and album.strip() else ""
        clean_year = release_year if (type(release_year) is int and 1900 <= release_year <= 2100) else None
        ts = time.time() if now is None else now

        with self.transaction():
            self.db.execute(
                """
                INSERT INTO tracks(
                    id, source, artist, title, seconds, channel, url,
                    local_path, tags_json, added_by, added_at, isrc, album, release_year,
                    youtube_credit_names
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                    CASE WHEN ? THEN json_array(?, ?) ELSE '' END)
                ON CONFLICT(id) DO UPDATE SET
                    artist = excluded.artist,
                    title = excluded.title,
                    seconds = CASE WHEN excluded.seconds > 0 THEN excluded.seconds ELSE tracks.seconds END,
                    channel = CASE WHEN excluded.channel != '' THEN excluded.channel ELSE tracks.channel END,
                    url = CASE WHEN excluded.url != '' THEN excluded.url ELSE tracks.url END,
                    local_path = COALESCE(excluded.local_path, tracks.local_path),
                    tags_json = CASE WHEN excluded.tags_json != '[]' THEN excluded.tags_json ELSE tracks.tags_json END,
                    isrc = COALESCE(excluded.isrc, tracks.isrc),
                    album = CASE WHEN excluded.album != '' THEN excluded.album ELSE tracks.album END,
                    release_year = COALESCE(excluded.release_year, tracks.release_year),
                    youtube_credit_names = CASE
                        WHEN excluded.youtube_credit_names != '' THEN excluded.youtube_credit_names
                        WHEN excluded.artist = tracks.artist AND excluded.title = tracks.title
                            THEN tracks.youtube_credit_names
                        ELSE ''
                    END
                -- Queued and playing segments resolve the catalog by ID. Keep
                -- their recording stable until every channel has released it.
                WHERE NOT EXISTS (
                    SELECT 1 FROM segments
                    WHERE track_id = excluded.id AND status IN ('queued', 'playing')
                )
                """,
                (
                    clean_id, source.value, clean_artist, clean_title, seconds,
                    clean_channel, clean_url, clean_local,
                    json.dumps(clean_tags, ensure_ascii=False), clean_added_by, ts,
                    clean_isrc, clean_album, clean_year,
                    int(source == TrackSource.YOUTUBE and youtube_explicit_credit), clean_artist, clean_title,
                ),
            )
        return self.get_track(clean_id)

    def get_track(self, track_id: str) -> dict | None:
        if not isinstance(track_id, str):
            return None
        row = self.db.execute("SELECT * FROM tracks WHERE id = ?", (track_id,)).fetchone()
        return self._row_to_track(row)

    def preview_uploads(self, uploads: dict[str, dict]) -> dict[str, dict]:
        """Rank uploads with the metadata upsert_track can actually commit."""
        choices = {tid: {**t, "source": TrackSource.YOUTUBE} for tid, t in uploads.items()}
        rows = self.db.execute(
            """SELECT t.*, EXISTS (
                     SELECT 1 FROM segments WHERE track_id=t.id AND status IN ('queued', 'playing')
                   ) AS in_use
               FROM tracks t WHERE t.id IN (SELECT value FROM json_each(?))""",
            (json.dumps(list(uploads)),),
        )
        for row in rows:
            tid = row["id"]
            if row["in_use"]:
                # The queue on any channel pins the full version of this track.
                choices[tid] = {k: row[k] for k in ("id", "source", "artist", "title", "seconds", "channel")}
            elif not choices[tid].get("channel"):
                choices[tid]["channel"] = row["channel"]
        return choices

    def _track_rows(self, ids: list[str]) -> dict[str, sqlite3.Row]:
        if not ids:
            return {}
        rows = self.db.execute(
            "SELECT * FROM tracks WHERE id IN (SELECT value FROM json_each(?))", (json.dumps(ids),),
        )
        return {row["id"]: row for row in rows}

    def tracks_by_id(self, ids: list[str]) -> dict[str, dict]:
        return {key: self._row_to_track(row) for key, row in self._track_rows(ids).items()}

    def _recording_sets(self, tracks: list[dict], groups: tuple[Recording, ...]):
        """Resolve each declaration once, at catalog length even during a clipped slot."""
        wanted = {t["id"]: t.get("seconds") for t in tracks}
        relevant = [g for g in groups if not wanted.keys().isdisjoint(g.tracks)]
        catalog = self.tracks_by_id([tid for g in relevant for tid in g.tracks])
        for group in relevant:
            lengths = {}
            for tid in group.tracks:
                if member := catalog.get(tid):
                    lengths.setdefault(member["seconds"], []).append((member, group.local_sha256.get(tid)))
            for seconds, takes in lengths.items():
                ids = [t["id"] for t, _ in takes if wanted.get(t["id"]) == seconds]
                if ids:
                    yield ids, takes

    def other_recordings(
        self, track: dict, access: RecordingAccess, *, segment_id: str | None = None,
    ) -> Iterator[tuple[dict, str | None]]:
        """Explicit [[recordings]] overrides, then server-resolved recording_links siblings."""
        others = [(other, pin) for _, takes in self._recording_sets([track], access.alternatives)
                  for other, pin in takes
                  if other["id"] != track["id"] and other["id"] not in access.unavailable_youtube_embeds]
        covered = {other["source"] for other, _ in others}
        covered.add(track["source"])
        if access.same_recording_seconds is not None:
            for other in self.linked_recordings(track["id"]):
                src = other["source"]
                if (other["id"] == track["id"] or src in covered
                        or src in (TrackSource.LOCAL, TrackSource.VAULT)
                        or other["id"] in access.unavailable_youtube_embeds):
                    continue
                others.append((other, None))
                covered.add(src)
        yield from others

    def link_recordings(
        self,
        recording_key: str,
        track_ids: Iterable[str],
        *,
        isrc: str | None = None,
        now: float | None = None,
    ) -> int:
        if not isinstance(recording_key, str) or not recording_key.strip():
            raise ValueError("recording_key must be a non-empty string")
        clean_key = recording_key.strip()[:160]
        clean_isrc = normalize_isrc(isrc)
        ts = time.time() if now is None else now
        unique_ids = list(dict.fromkeys(tid for tid in track_ids if isinstance(tid, str) and tid))
        if not unique_ids:
            return 0
        with self.transaction():
            existing = {
                row[0] for row in self.db.execute(
                    "SELECT id FROM tracks WHERE id IN (SELECT value FROM json_each(?))",
                    (json.dumps(unique_ids),),
                )
            }
            linked = 0
            for tid in unique_ids:
                if tid not in existing:
                    continue
                self.db.execute(
                    """
                    INSERT INTO recording_links(recording_key, track_id, isrc, resolved_at)
                    VALUES(?, ?, ?, ?)
                    ON CONFLICT(track_id) DO UPDATE SET
                        recording_key = excluded.recording_key,
                        isrc = COALESCE(excluded.isrc, recording_links.isrc),
                        resolved_at = excluded.resolved_at
                    """,
                    (clean_key, tid, clean_isrc, ts),
                )
                linked += 1
        return linked

    def linked_recordings(self, track_id: str) -> list[dict]:
        if not isinstance(track_id, str) or not track_id:
            return []
        row = self.db.execute(
            "SELECT recording_key FROM recording_links WHERE track_id = ?",
            (track_id,),
        ).fetchone()
        if row is None:
            return []
        key = row["recording_key"]
        rows = self.db.execute(
            """
            SELECT t.* FROM recording_links rl
            JOIN tracks t ON t.id = rl.track_id
            WHERE rl.recording_key = ?
            ORDER BY CASE t.source
                WHEN 'apple_music' THEN 0
                WHEN 'spotify' THEN 1
                WHEN 'youtube' THEN 2
                WHEN 'soundcloud' THEN 3
                WHEN 'vault' THEN 4
                ELSE 5
            END, t.id ASC
            """,
            (key,),
        ).fetchall()
        return [self._row_to_track(r) for r in rows]

    def recording_keys_by_track(self, track_ids: Iterable[str]) -> dict[str, str]:
        ids = list(dict.fromkeys(tid for tid in track_ids if isinstance(tid, str) and tid))
        if not ids:
            return {}
        rows = self.db.execute(
            "SELECT track_id, recording_key FROM recording_links WHERE track_id IN (SELECT value FROM json_each(?))",
            (json.dumps(ids),),
        ).fetchall()
        return {row["track_id"]: row["recording_key"] for row in rows}

    def linked_recordings_by_track(self, track_ids: Iterable[str]) -> dict[str, list[dict]]:
        keys = self.recording_keys_by_track(track_ids)
        if not keys:
            return {}
        unique_keys = sorted(set(keys.values()))
        rows = self.db.execute(
            """
            SELECT rl.recording_key, t.* FROM recording_links rl
            JOIN tracks t ON t.id = rl.track_id
            WHERE rl.recording_key IN (SELECT value FROM json_each(?))
            ORDER BY CASE t.source
                WHEN 'apple_music' THEN 0
                WHEN 'spotify' THEN 1
                WHEN 'youtube' THEN 2
                WHEN 'soundcloud' THEN 3
                WHEN 'vault' THEN 4
                ELSE 5
            END, t.id ASC
            """,
            (json.dumps(unique_keys),),
        ).fetchall()
        by_key: dict[str, list[dict]] = {}
        for row in rows:
            d = dict(row)
            rkey = d.pop("recording_key")
            d.pop("fallback_video", None)
            try:
                d["tags"] = json.loads(d.pop("tags_json") or "[]")
            except json.JSONDecodeError:
                d["tags"] = []
            d["video"] = d["id"] if d["source"] == TrackSource.YOUTUBE else None
            by_key.setdefault(rkey, []).append(d)
        return {tid: list(by_key.get(rkey, ())) for tid, rkey in keys.items()}

    def record_resolution(self, track_id: str, status: str, now: float | None = None) -> None:
        if not isinstance(track_id, str) or not track_id or not isinstance(status, str) or not status:
            return
        ts = time.time() if now is None else now
        with self.transaction():
            exists = self.db.execute("SELECT 1 FROM tracks WHERE id = ?", (track_id,)).fetchone()
            if exists is None:
                return
            self.db.execute(
                """
                INSERT INTO recording_resolutions(track_id, checked_at, status)
                VALUES(?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET
                    checked_at = excluded.checked_at,
                    status = excluded.status
                """,
                (track_id, ts, status[:32]),
            )

    def get_resolution(self, track_id: str) -> dict | None:
        if not isinstance(track_id, str) or not track_id:
            return None
        row = self.db.execute(
            "SELECT track_id, checked_at, status FROM recording_resolutions WHERE track_id = ?",
            (track_id,),
        ).fetchone()
        return dict(row) if row is not None else None

    def is_resolution_fresh(
        self,
        track_id: str,
        *,
        now: float | None = None,
        ok_ttl: float = 86400.0,
        retry_ttl: float = 900.0,
        single_source_ttl: float | None = None,
    ) -> bool:
        rec = self.get_resolution(track_id)
        if rec is None:
            return False
        ts = time.time() if now is None else now
        if rec["status"] == "resolved":
            ttl = ok_ttl
        elif rec["status"] == "single_source":
            ttl = single_source_ttl if single_source_ttl is not None else min(ok_ttl, 3600.0)
        else:
            ttl = retry_ttl
        return (ts - float(rec["checked_at"])) < ttl

    def auto_sources(self, tracks: list[dict], access: RecordingAccess, *,
                     file_ready: Callable[[dict, str | None], bool], ranking: bool = False) -> dict[str, list[str]]:
        """Original sources Automatic can try on a receiver with no connected service."""
        def eligible(t: dict, pin: str | None, *, direct: bool = False) -> bool:
            if t["source"] == TrackSource.YOUTUBE:
                return t["id"] not in access.unavailable_youtube_embeds
            if t["source"] not in (TrackSource.LOCAL, TrackSource.VAULT):
                return False
            # Mixed search probes direct files while filling the shortlist. Only
            # aliases need a separate check to rank a different provider's row.
            return (ranking and direct and pin is None) or file_ready(t, pin)

        pins = access.local_pins
        result = {t["id"]: [t["source"]] if eligible(t, pins.get(t["id"]), direct=True) else [] for t in tracks}
        if access.alternatives:
            # Mixed search can preview an upload at a different length. Its old
            # catalog row cannot safely back another result if the upload is saved.
            # Uncommitted uploads never confer a new recording grant.
            lengths = {t["id"]: t.get("seconds") for t in tracks}
            for ids, takes in self._recording_sets(tracks, access.alternatives):
                sources = dict.fromkeys(
                    t["source"] for t, pin in takes
                    if lengths.get(t["id"], t["seconds"]) == t["seconds"] and eligible(t, pin)
                )
                for tid in ids:
                    result[tid].extend(src for src in sources if src not in result[tid])
        if access.same_recording_seconds is not None and tracks:
            linked = self.linked_recordings_by_track([t["id"] for t in tracks])
            for t in tracks:
                for sib in linked.get(t["id"], ()):
                    if (sib["source"] == TrackSource.YOUTUBE
                            and sib["id"] not in access.unavailable_youtube_embeds
                            and TrackSource.YOUTUBE not in result[t["id"]]):
                        result[t["id"]].append(TrackSource.YOUTUBE)
        return result

    def list_tracks(self, *, query: str = "", source: str | None = None, limit: int = 40,
                    exclude: set[str] | None = None) -> list[dict]:
        lim = max(1, min(int(limit), 200))
        if normalize_text(query):
            matches = self.matching_tracks(query, source=source)
            return [t for t in matches if not exclude or t["id"] not in exclude][:lim]
        filters, params = [], []
        if source:
            filters.append("source=?")
            params.append(source)
        if exclude:
            filters.append("id NOT IN (SELECT value FROM json_each(?))")
            params.append(json.dumps(sorted(exclude)))
        where = " WHERE " + " AND ".join(filters) if filters else ""
        rows = self.db.execute(f"SELECT * FROM tracks{where} ORDER BY added_at DESC LIMIT ?", (*params, lim))
        return [self._row_to_track(row) for row in rows]

    def matching_tracks(self, query: str, *, source: str | None = None) -> list[dict]:
        """Return ranked rows so mixed searches can filter unavailable files before truncating."""
        needle = normalize_text(query)
        # When searching by query, scan full catalog so older seeded/local tracks stay searchable
        if source:
            rows = self.db.execute(
                "SELECT * FROM tracks WHERE source = ? ORDER BY added_at DESC",
                (source,),
            ).fetchall()
        else:
            rows = self.db.execute(
                "SELECT * FROM tracks ORDER BY added_at DESC",
            ).fetchall()
        tracks = [self._row_to_track(r) for r in rows]
        if not needle:
            return tracks
        raw_tokens = [normalize_text(tok) for tok in query.split() if normalize_text(tok)]
        fillers = {
            "the", "and", "for", "with", "from", "of", "in", "on", "to", "at", "by",
            "ost", "mv", "official", "audio", "video", "lyrics", "live", "version",
        }
        tokens = [
            tok for tok in raw_tokens
            if tok not in fillers and (len(tok) >= 2 or not tok.isascii())
        ] or raw_tokens
        min_hits = max(1, (len(tokens) + 1) // 2)
        # The whole query first, then every word, then the more words the better.
        scored: list[tuple[tuple[int, int], dict]] = []
        for tr in tracks:
            raw_hay = f"{tr['artist']} {tr['title']} {tr['channel']} {' '.join(tr['tags'])}"
            hay = normalize_text(raw_hay)
            hay_words = {normalize_text(w) for w in raw_hay.split() if normalize_text(w)}
            if needle in hay:
                scored.append(((2, 0), tr))
            elif tokens and all(
                (tok in hay_words) if (tok.isascii() and len(tok) <= 3) else (tok in hay)
                for tok in tokens
            ):
                scored.append(((1, 0), tr))
            elif tokens:
                hits = sum(
                    1 for tok in tokens
                    if ((tok in hay_words) if (tok.isascii() and len(tok) <= 3) else (tok in hay))
                )
                if hits >= min_hits:
                    scored.append(((0, hits), tr))
        scored.sort(key=lambda pair: (pair[0], pair[1]["added_at"]), reverse=True)
        return [tr for _, tr in scored]

    def count_tracks(self) -> int:
        row = self.db.execute("SELECT COUNT(*) AS c FROM tracks").fetchone()
        return int(row["c"]) if row else 0

    def seed_library_bytes(self, raw_bytes: bytes) -> int:
        raw = json.loads(raw_bytes)
        if not isinstance(raw, list):
            return 0
        imported = 0
        with self.transaction():
            for entry in raw:
                if not isinstance(entry, dict):
                    continue
                raw_source = entry.get("source")
                explicit_src = (
                    TrackSource(raw_source)
                    if isinstance(raw_source, str) and raw_source in {s.value for s in TrackSource}
                    else None
                )
                vid: str | None = None
                inferred_src: TrackSource | None = None
                if isinstance(entry.get("spotify_uri"), str) and entry["spotify_uri"].strip():
                    vid = entry["spotify_uri"].strip()
                    inferred_src = TrackSource.SPOTIFY
                elif isinstance(entry.get("apple_song"), str) and entry["apple_song"].strip():
                    raw_ap = entry["apple_song"].strip()
                    vid = f"apple:{raw_ap}" if APPLE_SONG_RE.fullmatch(raw_ap) else raw_ap
                    inferred_src = TrackSource.APPLE_MUSIC
                elif isinstance(entry.get("soundcloud_url"), str) and entry["soundcloud_url"].strip():
                    vid = entry["soundcloud_url"].strip()
                    inferred_src = TrackSource.SOUNDCLOUD
                else:
                    # Old exports can contain an unrelated video alongside
                    # a canonical song ID. Resolve the selected provider first.
                    for ref in (entry.get("id"), entry.get("url")):
                        if not isinstance(ref, str) or not (value := ref.strip()):
                            continue
                        if spotify_track_uri(value):
                            inferred_src = TrackSource.SPOTIFY
                        elif (apple_song_id(value) or value.startswith("apple:")
                              or (explicit_src == TrackSource.APPLE_MUSIC and APPLE_SONG_RE.fullmatch(value))):
                            inferred_src = TrackSource.APPLE_MUSIC
                        elif soundcloud_track_url(value):
                            inferred_src = TrackSource.SOUNDCLOUD
                        elif value.startswith("vault:"):
                            inferred_src = TrackSource.VAULT
                        elif video_id(value):
                            inferred_src = TrackSource.YOUTUBE
                        else:
                            continue
                        vid = value
                        break
                    if vid is None and explicit_src in (None, TrackSource.YOUTUBE):
                        vid = video_id(entry.get("video"))
                        inferred_src = TrackSource.YOUTUBE
                artist = entry.get("artist")
                title = entry.get("title")
                seconds = entry.get("seconds")
                if not (isinstance(vid, str) and isinstance(artist, str) and isinstance(title, str) and type(seconds) is int):
                    continue
                src = explicit_src or inferred_src or TrackSource.YOUTUBE
                if src == TrackSource.APPLE_MUSIC and APPLE_SONG_RE.fullmatch(vid):
                    vid = f"apple:{vid}"
                try:
                    self.upsert_track(
                        track_id=vid,
                        source=src,
                        artist=artist,
                        title=title,
                        seconds=seconds,
                        channel=entry.get("channel") or "",
                        url=entry.get("url") or "",
                        tags=entry.get("tags") if isinstance(entry.get("tags"), list) else [],
                        added_by="seed",
                    )
                    imported += 1
                except ValueError as exc:
                    LOG.debug("Skipping invalid seed track %r: %s", vid, exc)
        return imported

    def seed_library(self, path: Path) -> int:
        """Import a seed library.json without following symlinks."""
        if not path.exists():
            return 0
        return self.seed_library_bytes(read_private_file(path, max_bytes=MAX_SEED_BYTES, secret=False))
