"""Per-channel multimedia visual/video stage and hybrid scripted/ad-lib cue director."""

from __future__ import annotations

import json
import math
import os
import re
import sqlite3
import time

from inputs import Refusal, fields, require_bool, require_str
from models import APPLE_SONG_RE, apple_song_id, identity, slug, spotify_track_uri, video_id

CUE_MODES = ("video", "image_audio", "talk_show", "audio", "interlude", "ad_lib", "scripted")
MAX_SPEAKERS = 8
MAX_CUE_SECONDS = 7200


def init_stage_schema(db: sqlite3.Connection) -> None:
    db.executescript("""
        CREATE TABLE IF NOT EXISTS stage_cues (
            cue_id TEXT PRIMARY KEY,
            channel_id TEXT NOT NULL,
            mode TEXT NOT NULL,
            title TEXT NOT NULL,
            subtitle TEXT,
            actor TEXT NOT NULL,
            audio_asset TEXT,
            visual_asset TEXT,
            video_url TEXT,
            apple_music TEXT,
            spotify_uri TEXT,
            show_video INTEGER NOT NULL DEFAULT 0,
            interrupt INTEGER NOT NULL DEFAULT 0,
            script TEXT,
            speakers TEXT NOT NULL,
            chyron TEXT NOT NULL,
            started REAL NOT NULL,
            until REAL NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS stage_cues_channel_time
            ON stage_cues(channel_id, started DESC, created_at DESC);
    """)


class StageDirector:
    """Manages active visual/video/chyron/hybrid stage cues per broadcast channel."""

    def __init__(self, db: sqlite3.Connection, *, clock=time.time, lookup_file_meta=None):
        self.db = db
        init_stage_schema(self.db)
        self.clock = clock
        self._lookup_file_meta = lookup_file_meta

    def _row_to_cue(self, row: sqlite3.Row, now: float | None = None) -> dict:
        out = {
            "id": row["cue_id"],
            "channel": row["channel_id"],
            "mode": row["mode"],
            "title": row["title"],
            "subtitle": row["subtitle"],
            "actor": row["actor"],
            "audio_asset": row["audio_asset"],
            "visual_asset": row["visual_asset"],
            "video_url": row["video_url"],
            "apple_music": row["apple_music"],
            "spotify_uri": row["spotify_uri"],
            "show_video": bool(row["show_video"]),
            "interrupt": bool(row["interrupt"]),
            "script": row["script"],
            "speakers": json.loads(row["speakers"]),
            "chyron": json.loads(row["chyron"]),
            "started": row["started"],
            "until": row["until"],
        }
        if now is not None:
            out["elapsed"] = round(max(0.0, float(now) - float(row["started"])), 2)
            out["remaining"] = round(max(0.0, float(row["until"]) - float(now)), 2)
        return out

    def cue(self, actor: str, args: dict, *, vault=None, mark_effect=None) -> dict:
        fields(
            args,
            ("channel", "mode", "title"),
            ("subtitle", "duration", "audio_asset", "visual_asset", "video_url",
             "apple_music", "spotify_uri", "show_video", "interrupt", "script",
             "speakers", "chyron", "request_id"),
        )
        cid = slug(require_str(args["channel"], "channel", max_len=64), "channel")
        mode = args["mode"]
        if mode not in CUE_MODES:
            raise Refusal("invalid_input", f"mode must be one of: {', '.join(CUE_MODES)}")
        title = require_str(args["title"], "title", max_len=140)
        subtitle = require_str(args["subtitle"], "subtitle", max_len=200) if args.get("subtitle") else None
        duration = args.get("duration", 180)
        if type(duration) not in (int, float) or not math.isfinite(float(duration)) or not 3 <= float(duration) <= MAX_CUE_SECONDS:
            raise Refusal("invalid_input", f"duration must be between 3 and {MAX_CUE_SECONDS} seconds")

        audio_asset = require_str(args["audio_asset"], "audio_asset", max_len=64) if args.get("audio_asset") else None
        visual_asset = require_str(args["visual_asset"], "visual_asset", max_len=64) if args.get("visual_asset") else None
        if vault is not None:
            if audio_asset is not None:
                vault.require(audio_asset, allowed_kinds=("audio", "video"))
            if visual_asset is not None:
                vault.require(visual_asset, allowed_kinds=("image", "video"))

        video_url = None
        if args.get("video_url"):
            raw_video = require_str(args["video_url"], "video_url", max_len=512)
            vid = video_id(raw_video)
            if not vid:
                raise Refusal("invalid_input", "video_url must be an official HTTPS YouTube URL or 11-char video ID")
            video_url = f"https://www.youtube.com/watch?v={vid}"

        apple_music = None
        if args.get("apple_music"):
            raw_apple = require_str(args["apple_music"], "apple_music", max_len=1024).strip()
            aid = apple_song_id(raw_apple) or (raw_apple if APPLE_SONG_RE.fullmatch(raw_apple) else None)
            if not aid:
                raise Refusal("invalid_input", "apple_music must be an official music.apple.com song URL or numeric song ID")
            apple_music = aid

        spotify_uri = None
        if args.get("spotify_uri"):
            suri = spotify_track_uri(require_str(args["spotify_uri"], "spotify_uri", max_len=128))
            if not suri:
                raise Refusal("invalid_input", "spotify_uri must match spotify:track:<22-char-id> or open.spotify.com URL")
            spotify_uri = suri

        show_video = require_bool(args["show_video"], "show_video") if "show_video" in args else (mode == "video" or bool(video_url))
        interrupt = require_bool(args["interrupt"], "interrupt") if "interrupt" in args else (mode == "ad_lib")
        script_text = require_str(args["script"], "script", max_len=4000) if args.get("script") else None

        raw_speakers = args.get("speakers", [])
        if not isinstance(raw_speakers, list) or len(raw_speakers) > MAX_SPEAKERS:
            raise Refusal("invalid_input", f"speakers must be a list of up to {MAX_SPEAKERS} entries")
        speakers = []
        for sp in raw_speakers:
            if isinstance(sp, str):
                speakers.append({"name": require_str(sp, "speaker", max_len=64), "role": "guest", "speaking": False})
            elif isinstance(sp, dict):
                fields(sp, ("name",), ("role", "speaking"))
                entry = {
                    "name": require_str(sp["name"], "speaker.name", max_len=64),
                    "role": require_str(sp.get("role", "guest"), "speaker.role", max_len=40),
                    "speaking": require_bool(sp.get("speaking", False), "speaker.speaking"),
                }
                speakers.append(entry)
            else:
                raise Refusal("invalid_input", "Each speaker must be a string or object")

        raw_chyron = args.get("chyron") or {}
        if not isinstance(raw_chyron, dict):
            raise Refusal("invalid_input", "chyron must be an object")
        fields(raw_chyron, (), ("headline", "ticker", "badge", "credit"))
        chyron = {k: require_str(v, f"chyron.{k}", max_len=200) for k, v in raw_chyron.items() if v is not None}

        now = float(self.clock())
        req_id = require_str(args["request_id"], "request_id", max_len=120) if args.get("request_id") else None
        cue_id = (
            identity("stage-cue", cid, actor, req_id)
            if req_id
            else identity("stage-cue", cid, actor, now, title, os.urandom(8).hex())
        )
        until = now + float(duration)
        with self.db:
            if req_id:
                existing = self.db.execute("SELECT * FROM stage_cues WHERE cue_id=?", (cue_id,)).fetchone()
                if existing is not None:
                    return {**self._row_to_cue(existing, now), "duplicate": True}
            if mark_effect is not None:
                mark_effect()
            if interrupt:
                self.db.execute(
                    "UPDATE stage_cues SET until=? WHERE channel_id=? AND started<=? AND until>?",
                    (now, cid, now, now),
                )
            self.db.execute(
                """INSERT INTO stage_cues
                   (cue_id, channel_id, mode, title, subtitle, actor, audio_asset, visual_asset,
                    video_url, apple_music, spotify_uri, show_video, interrupt, script, speakers,
                    chyron, started, until, created_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (cue_id, cid, mode, title, subtitle, actor, audio_asset, visual_asset,
                 video_url, apple_music, spotify_uri, 1 if show_video else 0, 1 if interrupt else 0,
                 script_text, json.dumps(speakers, ensure_ascii=False),
                 json.dumps(chyron, ensure_ascii=False), now, until, now),
            )
            saved = self.db.execute("SELECT * FROM stage_cues WHERE cue_id=?", (cue_id,)).fetchone()
        return {**self._row_to_cue(saved, now), "duplicate": False}

    def active_cue(self, channel_id: str, now: float | None = None) -> dict | None:
        ts = float(self.clock()) if now is None else float(now)
        row = self.db.execute(
            """SELECT * FROM stage_cues
               WHERE channel_id=? AND started<=? AND until>?
               ORDER BY started DESC, created_at DESC, rowid DESC LIMIT 1""",
            (channel_id, ts, ts),
        ).fetchone()
        return self._row_to_cue(row, ts) if row is not None else None

    def has_audio(self, channel_id: str, now: float) -> bool:
        cue = self.active_cue(channel_id, now=now)
        if not cue:
            return False
        if (cue["audio_asset"] or cue["apple_music"] or cue["spotify_uri"]
                or (cue["video_url"] and cue["show_video"])):
            return True
        # The player uses a standalone vault video's own sound until a
        # competing segment is selected. A still image can sit over a break.
        return self.visual_has_audio(cue["visual_asset"])

    def visual_has_audio(self, asset_id: str | None) -> bool:
        if not asset_id or self._lookup_file_meta is None:
            return False
        meta = self._lookup_file_meta(asset_id)
        return meta is not None and meta[1].startswith("video/")

    def count_active(self, now: float | None = None) -> int:
        ts = float(self.clock()) if now is None else float(now)
        row = self.db.execute(
            "SELECT count(DISTINCT channel_id) FROM stage_cues WHERE started<=? AND until>?",
            (ts, ts),
        ).fetchone()
        return int(row[0]) if row else 0

    def active_asset_ids(self, enabled_channels: set[str], now: float | None = None) -> set[str]:
        if not enabled_channels:
            return set()
        ts = float(self.clock()) if now is None else float(now)
        rows = self.db.execute(
            """SELECT channel_id, audio_asset, visual_asset FROM stage_cues
               WHERE started<=? AND until>?
               ORDER BY started DESC, created_at DESC, rowid DESC""",
            (ts, ts),
        ).fetchall()
        seen_channels: set[str] = set()
        out: set[str] = set()
        for r in rows:
            cid = r["channel_id"]
            if cid not in enabled_channels or cid in seen_channels:
                continue
            seen_channels.add(cid)
            if r["audio_asset"]:
                out.add(str(r["audio_asset"]))
            if r["visual_asset"]:
                out.add(str(r["visual_asset"]))
        return out

    def clear_channel(self, channel_id: str, now: float | None = None) -> int:
        cid = slug(channel_id, "channel")
        ts = float(self.clock()) if now is None else float(now)
        with self.db:
            cur = self.db.execute(
                "UPDATE stage_cues SET until=? WHERE channel_id=? AND until>?",
                (ts, cid, ts),
            )
            return int(cur.rowcount)
