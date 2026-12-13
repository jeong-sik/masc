"""Content-addressed multimedia vault & auto-generator for the MASC Radio Broadcast Station.

Handles BOTH existing media (images, video, audio, YouTube, Apple Music, Spotify)
and auto-generated media (broadcast scene cards/images, ffmpeg motion videos,
procedural/generated station music) with strict SHA-256 verification and safe file serving.
"""

from __future__ import annotations

import asyncio
from collections import OrderedDict
import hashlib
import html
import json
import math
import os
from pathlib import Path
import re
import shutil
import sqlite3
import stat
import subprocess
import tempfile
import threading
import time

from inputs import Refusal, fields, require_str
from models import apple_song_id, directory, identity, slug, spotify_track_uri, video_id

ASSET_KINDS = ("image", "video", "audio", "youtube", "apple_music", "spotify")
ORIGINS = ("existing", "generated")
MAX_LOCAL_BYTES = 128 * 1024 * 1024  # 128 MiB ceiling per verified station asset
CHUNK_BYTES = 256 * 1024
VERIFIED_CACHE_MAX = 256
MAX_AUDIO_GEN_SECONDS = 60.0
MAX_VIDEO_GEN_SECONDS = 30.0
GEN_SUBPROCESS_TIMEOUT = 25
GEN_SEMAPHORE_WAIT_SECONDS = 5.0
XML_CTRL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]")
MIME_BY_EXT = {
    ".png": ("image", "image/png"),
    ".jpg": ("image", "image/jpeg"),
    ".jpeg": ("image", "image/jpeg"),
    ".webp": ("image", "image/webp"),
    ".svg": ("image", "image/svg+xml"),
    ".mp4": ("video", "video/mp4"),
    ".webm": ("video", "video/webm"),
    ".mov": ("video", "video/quicktime"),
    ".mp3": ("audio", "audio/mpeg"),
    ".wav": ("audio", "audio/wav"),
    ".flac": ("audio", "audio/flac"),
    ".m4a": ("audio", "audio/mp4"),
}
HEX64_RE = re.compile(r"[0-9a-f]{64}")

PALETTES = {
    "amber": ("#140f0a", "#2b1c10", "#f59e0b", "#fef3c7"),
    "crimson": ("#14090c", "#2e1118", "#f43f5e", "#ffe4e6"),
    "indigo": ("#090d1a", "#161f3d", "#818cf8", "#e0e7ff"),
    "slate": ("#0b1116", "#18242e", "#38bdf8", "#e0f2fe"),
    "emerald": ("#07140f", "#102e23", "#34d399", "#d1fae5"),
    "violet": ("#120a1c", "#25143b", "#c084fc", "#f3e8ff"),
}


def init_vault_schema(db: sqlite3.Connection) -> None:
    db.executescript("""
        CREATE TABLE IF NOT EXISTS media_assets (
            asset_id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            origin TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT,
            channel_id TEXT,
            creator TEXT NOT NULL,
            mime TEXT NOT NULL,
            filename TEXT,
            external_ref TEXT,
            bytes INTEGER NOT NULL DEFAULT 0,
            duration REAL,
            prompt TEXT,
            tags TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS assets_by_kind_time ON media_assets(kind, created_at DESC);
    """)


def _svg_safe_text(raw: str, limit: int) -> str:
    return html.escape(XML_CTRL_RE.sub("", raw)[:limit])


def render_broadcast_svg(title: str, *, subtitle: str = "", channel: str = "LIVE",
                         mood: str = "amber", badge: str = "ON AIR") -> bytes:
    """Pure-Python broadcast graphic card generator (1280x720 16:9 SVG, zero external deps)."""
    bg0, bg1, accent, ink = PALETTES.get(mood, PALETTES["amber"])
    t_esc = _svg_safe_text(title, 70)
    s_esc = _svg_safe_text(subtitle, 100)
    c_esc = _svg_safe_text(channel, 40)
    b_esc = _svg_safe_text(badge, 20)
    digest = hashlib.sha256(f"{title}|{subtitle}|{channel}|{mood}".encode("utf-8")).digest()
    bars = []
    for i in range(28):
        val = digest[i % len(digest)]
        height = 24 + (val % 110)
        x = 96 + i * 39
        y = 560 - height
        opacity = f"{0.25 + (val / 255.0) * 0.55:.2f}"
        bars.append(f'<rect x="{x}" y="{y}" width="20" height="{height}" rx="10" fill="{accent}" opacity="{opacity}"/>')
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1280 720" width="1280" height="720">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{bg0}"/>
      <stop offset="100%" stop-color="{bg1}"/>
    </linearGradient>
    <radialGradient id="glow" cx="78%" cy="24%" r="52%">
      <stop offset="0%" stop-color="{accent}" stop-opacity="0.28"/>
      <stop offset="100%" stop-color="{accent}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1280" height="720" fill="url(#bg)"/>
  <rect width="1280" height="720" fill="url(#glow)"/>
  <rect x="72" y="64" width="160" height="44" rx="22" fill="{accent}" opacity="0.18" stroke="{accent}" stroke-width="2"/>
  <circle cx="102" cy="86" r="7" fill="{accent}"/>
  <text x="122" y="93" fill="{ink}" font-family="system-ui,-apple-system,sans-serif" font-size="20" font-weight="700" letter-spacing="2">{b_esc}</text>
  <text x="256" y="93" fill="{ink}" opacity="0.72" font-family="system-ui,-apple-system,sans-serif" font-size="22" font-weight="600">{c_esc}</text>
  <text x="72" y="250" fill="{ink}" font-family="system-ui,-apple-system,sans-serif" font-size="56" font-weight="800">{t_esc}</text>
  <text x="72" y="314" fill="{ink}" opacity="0.78" font-family="system-ui,-apple-system,sans-serif" font-size="28" font-weight="400">{s_esc}</text>
  <g>{"".join(bars)}</g>
  <line x1="72" y1="600" x2="1208" y2="600" stroke="{accent}" stroke-opacity="0.35" stroke-width="2"/>
  <text x="72" y="648" fill="{ink}" opacity="0.6" font-family="monospace" font-size="18">MASC BROADCAST ENGINE · MULTIMEDIA STAGE</text>
</svg>
"""
    return svg.encode("utf-8")


class MediaVault:
    """Stores, verifies, and generates station images, videos, audio, and external references."""

    def __init__(
        self,
        db: sqlite3.Connection,
        root: Path,
        *,
        ffmpeg: str | None = None,
        image_gen: Path | None = None,
        video_gen: Path | None = None,
        music_gen: Path | None = None,
        allowed_roots: tuple[Path, ...] = (),
        clock=time.time,
    ):
        self.db = db
        init_vault_schema(self.db)
        self.root = directory(root)
        self.ffmpeg = ffmpeg or shutil.which("ffmpeg")
        self.image_gen = Path(image_gen) if image_gen else None
        self.video_gen = Path(video_gen) if video_gen else None
        self.music_gen = Path(music_gen) if music_gen else None
        self.allowed_roots = tuple(Path(r).resolve() for r in allowed_roots if r is not None and Path(r).exists())
        self.clock = clock
        self._gen_sem = asyncio.Semaphore(2)
        self._cache_lock = threading.Lock()
        self._verified_cache: OrderedDict[str, tuple[int, int, int, int]] = OrderedDict()

    def _row_to_asset(self, row: sqlite3.Row) -> dict:
        data = {
            "asset_id": row["asset_id"],
            "kind": row["kind"],
            "origin": row["origin"],
            "title": row["title"],
            "artist": row["artist"],
            "channel": row["channel_id"],
            "creator": row["creator"],
            "mime": row["mime"],
            "bytes": row["bytes"],
            "duration": row["duration"],
            "prompt": row["prompt"],
            "tags": json.loads(row["tags"]),
            "created_at": row["created_at"],
        }
        if row["filename"]:
            data["media_path"] = f"/media/{row['asset_id']}"
        if row["external_ref"]:
            data["external_ref"] = row["external_ref"]
        return data

    def _store_bytes(self, raw: bytes, ext: str) -> tuple[str, str, int]:
        if not 0 < len(raw) <= MAX_LOCAL_BYTES:
            raise Refusal("invalid_media", "Media payload is empty or exceeds maximum asset size")
        digest = hashlib.sha256(raw).hexdigest()
        filename = digest + ext
        dest = self.root / filename
        need_write = True
        if dest.is_symlink():
            raise Refusal("invalid_media", "Refusing to use symlink in vault")
        if dest.exists():
            try:
                info = dest.lstat()
                if (stat.S_ISREG(info.st_mode)
                        and info.st_uid == os.geteuid()
                        and info.st_nlink == 1
                        and not (info.st_mode & 0o077)
                        and info.st_size == len(raw)
                        and hashlib.sha256(dest.read_bytes()).hexdigest() == digest):
                    need_write = False
            except OSError:
                need_write = True
        if need_write:
            fd, tmp_name = tempfile.mkstemp(prefix=".vault-", dir=self.root)
            tmp_path = Path(tmp_name)
            try:
                with os.fdopen(fd, "wb") as stream:
                    os.fchmod(stream.fileno(), 0o600)
                    stream.write(raw)
                    stream.flush()
                    os.fsync(stream.fileno())
                os.replace(tmp_path, dest)
            except BaseException:
                tmp_path.unlink(missing_ok=True)
                raise
        return digest, filename, len(raw)

    def _record(
        self, *, asset_id: str, kind: str, origin: str, title: str, artist: str | None,
        channel_id: str | None, creator: str, mime: str, filename: str | None,
        external_ref: str | None, size: int, duration: float | None,
        prompt: str | None, tags: list[str],
    ) -> dict:
        now = float(self.clock())
        with self.db:
            self.db.execute(
                """INSERT INTO media_assets
                   (asset_id, kind, origin, title, artist, channel_id, creator, mime,
                    filename, external_ref, bytes, duration, prompt, tags, created_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT(asset_id) DO UPDATE SET
                     title=excluded.title,
                     artist=COALESCE(excluded.artist, media_assets.artist),
                     channel_id=COALESCE(excluded.channel_id, media_assets.channel_id),
                     creator=CASE WHEN excluded.creator='operator' THEN 'operator' ELSE media_assets.creator END,
                     tags=excluded.tags
                   WHERE media_assets.creator != 'operator' OR excluded.creator = 'operator'""",
                (asset_id, kind, origin, title, artist, channel_id, creator, mime,
                 filename, external_ref, size, duration, prompt, json.dumps(tags, ensure_ascii=False), now),
            )
            row = self.db.execute("SELECT * FROM media_assets WHERE asset_id=?", (asset_id,)).fetchone()
        return self._row_to_asset(row)

    def _read_existing_file_sync(self, path: Path, *, allow_any_path: bool) -> bytes:
        if not path.is_absolute():
            raise Refusal("invalid_input", "file_path must be an absolute path")
        if path.is_symlink():
            raise Refusal("invalid_media", "Media file must not be a symlink")
        if not allow_any_path:
            if not self.allowed_roots:
                raise Refusal(
                    "path_forbidden",
                    "Local file registration by Keepers requires configured --media-dir or --music-dir",
                )
            try:
                resolved = path.resolve(strict=True)
            except OSError as exc:
                raise Refusal("unreadable_media", "Cannot resolve the specified media file") from exc
            matched_root = next((r for r in self.allowed_roots if resolved.is_relative_to(r)), None)
            if matched_root is None:
                raise Refusal("path_forbidden", "Media file must reside inside an allowed station media directory")
            rel = resolved.relative_to(matched_root)
            if not rel.parts:
                raise Refusal("invalid_media", "Media path must point to a file")
            # Walk relative segments from matched_root with O_NOFOLLOW to prevent symlink escapes
            try:
                cur_fd = os.open(matched_root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            except OSError as exc:
                raise Refusal("unreadable_media", "Cannot open allowed media root") from exc
            try:
                for part in rel.parts[:-1]:
                    nxt_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)
                    os.close(cur_fd)
                    cur_fd = nxt_fd
                fd = os.open(rel.parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=cur_fd)
            except OSError as exc:
                raise Refusal("invalid_media", "Media file path must not traverse symlinks") from exc
            finally:
                os.close(cur_fd)
        else:
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            except OSError as exc:
                raise Refusal("unreadable_media", "Cannot open the specified media file") from exc
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode)
                    or info.st_size <= 0
                    or info.st_size > MAX_LOCAL_BYTES):
                raise Refusal("invalid_media", "Media file must be a regular non-empty file within size limits")
            raw = stream.read(MAX_LOCAL_BYTES + 1)
        if len(raw) > MAX_LOCAL_BYTES:
            raise Refusal("invalid_media", "Media file exceeds maximum allowed size")
        return raw

    def register_existing(self, actor: str, args: dict, *, allow_any_path: bool = False) -> dict:
        """Register an existing local image/video/audio file or official YouTube/Apple/Spotify link."""
        parsed = self._parse_register_args(args)
        if parsed["file_path"] is not None:
            raw = self._read_existing_file_sync(parsed["file_path"], allow_any_path=allow_any_path)
            asset_id, filename, size = self._store_bytes(raw, parsed["ext"])
            return self._record(
                asset_id=asset_id, kind=parsed["kind"], origin="existing", title=parsed["title"],
                artist=parsed["artist"], channel_id=parsed["channel"], creator=actor,
                mime=parsed["mime"], filename=filename, external_ref=None, size=size,
                duration=parsed["duration"], prompt=None, tags=parsed["tags"],
            )
        return self._record(
            asset_id=parsed["asset_id"], kind=parsed["kind"], origin="existing", title=parsed["title"],
            artist=parsed["artist"], channel_id=parsed["channel"], creator=actor,
            mime=parsed["mime"], filename=None, external_ref=parsed["canonical_ref"], size=0,
            duration=parsed["duration"], prompt=None, tags=parsed["tags"],
        )

    async def register_existing_async(
        self, actor: str, args: dict, *, allow_any_path: bool = False, mark_effect=None
    ) -> dict:
        """Async wrapper running file reads & SHA-256 writes off the event loop."""
        parsed = self._parse_register_args(args)
        if parsed["file_path"] is not None:
            raw = await asyncio.to_thread(
                self._read_existing_file_sync, parsed["file_path"], allow_any_path=allow_any_path
            )
            if mark_effect is not None:
                mark_effect()
            asset_id, filename, size = await asyncio.to_thread(self._store_bytes, raw, parsed["ext"])
            return self._record(
                asset_id=asset_id, kind=parsed["kind"], origin="existing", title=parsed["title"],
                artist=parsed["artist"], channel_id=parsed["channel"], creator=actor,
                mime=parsed["mime"], filename=filename, external_ref=None, size=size,
                duration=parsed["duration"], prompt=None, tags=parsed["tags"],
            )
        if mark_effect is not None:
            mark_effect()
        return self._record(
            asset_id=parsed["asset_id"], kind=parsed["kind"], origin="existing", title=parsed["title"],
            artist=parsed["artist"], channel_id=parsed["channel"], creator=actor,
            mime=parsed["mime"], filename=None, external_ref=parsed["canonical_ref"], size=0,
            duration=parsed["duration"], prompt=None, tags=parsed["tags"],
        )

    def _parse_register_args(self, args: dict) -> dict:
        fields(args, ("title",), ("file_path", "url", "artist", "channel", "duration", "tags"))
        has_file = bool(args.get("file_path"))
        has_url = bool(args.get("url"))
        if has_file == has_url:
            raise Refusal("invalid_input", "Supply exactly one of file_path or url")
        title = require_str(args["title"], "title", max_len=140)
        artist = require_str(args["artist"], "artist", max_len=100) if args.get("artist") else None
        channel = slug(require_str(args["channel"], "channel", max_len=64), "channel") if args.get("channel") else None
        raw_tags = args.get("tags", [])
        if not isinstance(raw_tags, list) or len(raw_tags) > 12:
            raise Refusal("invalid_input", "tags must be a list of up to 12 strings")
        tags = [require_str(t, "tag", max_len=32) for t in raw_tags]
        duration = args.get("duration")
        if duration is not None:
            if type(duration) not in (int, float) or not math.isfinite(float(duration)) or not 0 < float(duration) <= 14400:
                raise Refusal("invalid_input", "duration must be positive seconds up to 14400")
            duration = float(duration)

        if has_file:
            path = Path(require_str(args["file_path"], "file_path", max_len=1024))
            ext = path.suffix.lower()
            if ext not in MIME_BY_EXT:
                raise Refusal("unsupported_media", f"Unsupported media file type: {ext or 'none'}")
            kind, mime = MIME_BY_EXT[ext]
            return {
                "file_path": path, "ext": ext, "kind": kind, "mime": mime,
                "title": title, "artist": artist, "channel": channel,
                "duration": duration, "tags": tags, "asset_id": None, "canonical_ref": None,
            }

        url = require_str(args["url"], "url", max_len=1024)
        if vid := video_id(url):
            kind, mime, canonical_ref = "youtube", "video/youtube", f"https://www.youtube.com/watch?v={vid}"
        elif aid := apple_song_id(url):
            kind, mime, canonical_ref = "apple_music", "audio/apple-music", f"https://music.apple.com/us/song/{aid}"
        elif suri := spotify_track_uri(url):
            kind, mime, canonical_ref = "spotify", "audio/spotify", suri
        else:
            raise Refusal("invalid_input", "url must be an official YouTube, Apple Music, or Spotify track/video link")
        asset_id = identity("external-media", kind, canonical_ref)
        return {
            "file_path": None, "ext": None, "kind": kind, "mime": mime,
            "title": title, "artist": artist, "channel": channel,
            "duration": duration, "tags": tags, "asset_id": asset_id, "canonical_ref": canonical_ref,
        }

    def _run_external_gen(self, binary: Path, payload: dict, expected_exts: tuple[str, ...]) -> tuple[bytes, str]:
        self._validate_generator_bin(binary)
        with tempfile.TemporaryDirectory(dir=self.root, prefix=".gen-") as tmp:
            out_dir = Path(tmp)
            try:
                proc = subprocess.run(
                    [str(binary), "--output-dir", str(out_dir)],
                    input=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=GEN_SUBPROCESS_TIMEOUT, check=False,
                )
            except (OSError, subprocess.SubprocessError) as exc:
                raise Refusal("generator_failed", "Configured media generator failed to run") from exc
            if proc.returncode != 0:
                raise Refusal("generator_failed", "Configured media generator exited with an error")
            candidates = [
                p for p in sorted(out_dir.iterdir())
                if p.is_file() and not p.is_symlink() and p.suffix.lower() in expected_exts
            ]
            if not candidates:
                raise Refusal("generator_empty", "Media generator produced no supported output file")
            chosen = candidates[0]
            try:
                fd = os.open(chosen, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            except OSError as exc:
                raise Refusal("generator_failed", "Failed reading generated media output") from exc
            with os.fdopen(fd, "rb") as stream:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_size <= 0 or info.st_size > MAX_LOCAL_BYTES:
                    raise Refusal("invalid_media", "Generated media output is empty or exceeds size limits")
                raw = stream.read(MAX_LOCAL_BYTES + 1)
            if len(raw) > MAX_LOCAL_BYTES:
                raise Refusal("invalid_media", "Generated media output exceeds size limits")
            return raw, chosen.suffix.lower()

    def _prepare_generate(self, args: dict) -> dict:
        fields(
            args,
            ("kind", "title", "prompt"),
            ("subtitle", "channel", "mood", "duration", "source_image", "source_audio", "tags"),
        )
        kind = args["kind"]
        if kind not in ("image", "video", "audio"):
            raise Refusal("invalid_input", "kind must be 'image', 'video', or 'audio'")
        title = require_str(args["title"], "title", max_len=140)
        prompt = require_str(args["prompt"], "prompt", max_len=1000)
        subtitle = require_str(args["subtitle"], "subtitle", max_len=160) if args.get("subtitle") else prompt[:90]
        channel = slug(require_str(args["channel"], "channel", max_len=64), "channel") if args.get("channel") else "main"
        mood = require_str(args.get("mood", "amber"), "mood", max_len=24)
        raw_tags = args.get("tags", [])
        if not isinstance(raw_tags, list) or len(raw_tags) > 12:
            raise Refusal("invalid_input", "tags must be a list of up to 12 strings")
        tags = [require_str(t, "tag", max_len=32) for t in raw_tags]
        raw_dur = args.get("duration")
        dur: float | None = None
        if raw_dur is not None:
            if type(raw_dur) not in (int, float) or not math.isfinite(float(raw_dur)):
                raise Refusal("invalid_input", "duration must be a finite number")
            dur = float(raw_dur)

        if kind == "image":
            if self.image_gen is not None:
                self._validate_generator_bin(self.image_gen)
        elif kind == "audio":
            dur = dur if dur is not None else 12.0
            if not 2.0 <= dur <= MAX_AUDIO_GEN_SECONDS:
                raise Refusal("invalid_input", f"Generated audio duration must be between 2 and {int(MAX_AUDIO_GEN_SECONDS)} seconds")
            if self.music_gen is not None:
                self._validate_generator_bin(self.music_gen)
            elif not self.ffmpeg:
                raise Refusal("ffmpeg_unavailable", "FFmpeg is required for built-in audio generation")
        elif kind == "video":
            dur = dur if dur is not None else 6.0
            if not 2.0 <= dur <= MAX_VIDEO_GEN_SECONDS:
                raise Refusal("invalid_input", f"Generated video duration must be between 2 and {int(MAX_VIDEO_GEN_SECONDS)} seconds")
            if self.video_gen is not None:
                self._validate_generator_bin(self.video_gen)
            elif not self.ffmpeg:
                raise Refusal("ffmpeg_unavailable", "FFmpeg is required for built-in video generation")

        img_path = None
        aud_path = None
        if kind == "video":
            if args.get("source_image"):
                img_asset = self.require(require_str(args["source_image"], "source_image", max_len=64), allowed_kinds=("image",))
                if self.video_gen is None and img_asset["mime"] not in ("image/png", "image/jpeg", "image/webp"):
                    raise Refusal(
                        "unsupported_source_image",
                        f"Built-in video synthesis requires PNG, JPEG, or WebP source_image (got {img_asset['mime']})",
                    )
                img_path = self.file_path(img_asset["asset_id"])
                if self.video_gen is None and img_path is None:
                    raise Refusal("missing_source_asset", "source_image file is missing or unreadable in vault")
            if args.get("source_audio"):
                aud_asset = self.require(require_str(args["source_audio"], "source_audio", max_len=64), allowed_kinds=("audio",))
                aud_path = self.file_path(aud_asset["asset_id"])
                if self.video_gen is None and aud_path is None:
                    raise Refusal("missing_source_asset", "source_audio file is missing or unreadable in vault")

        return {
            "kind": kind, "title": title, "prompt": prompt, "subtitle": subtitle,
            "channel": channel, "mood": mood, "tags": tags, "dur": dur,
            "source_image": args.get("source_image"), "source_audio": args.get("source_audio"),
            "img_path": img_path, "aud_path": aud_path,
        }

    def _validate_generator_bin(self, binary: Path) -> None:
        if not binary.is_absolute():
            raise Refusal("generator_invalid", "Configured media generator must be an absolute path")
        if binary.is_symlink():
            raise Refusal("generator_invalid", "Configured media generator must not be a symlink")
        try:
            dir_fd = os.open(binary.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError as exc:
            raise Refusal("generator_invalid", "Configured media generator parent directory is invalid") from exc
        try:
            pinfo = os.fstat(dir_fd)
            if not stat.S_ISDIR(pinfo.st_mode) or pinfo.st_uid != os.geteuid() or (pinfo.st_mode & 0o022):
                raise Refusal(
                    "generator_invalid",
                    "Configured media generator parent directory must be owner-controlled",
                )
            fd = os.open(binary.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        except Refusal:
            raise
        except OSError as exc:
            raise Refusal("generator_invalid", "Configured media generator must be an executable regular file") from exc
        finally:
            os.close(dir_fd)
        try:
            info = os.fstat(fd)
        finally:
            os.close(fd)
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or (info.st_mode & 0o022)
                or not os.access(binary, os.X_OK)):
            raise Refusal(
                "generator_invalid",
                "Configured media generator must be an owner-controlled executable regular file",
            )

    def _synthesize_and_store_sync(self, plan: dict) -> tuple[str, str, int, str]:
        kind = plan["kind"]
        title = plan["title"]
        prompt = plan["prompt"]
        subtitle = plan["subtitle"]
        channel = plan["channel"]
        mood = plan["mood"]
        dur = plan["dur"]

        if kind == "image":
            if self.image_gen is not None:
                raw, ext = self._run_external_gen(
                    self.image_gen, {"title": title, "prompt": prompt, "mood": mood, "channel": channel},
                    (".png", ".jpg", ".jpeg", ".webp", ".svg"),
                )
            else:
                raw = render_broadcast_svg(title, subtitle=subtitle, channel=channel, mood=mood)
                ext = ".svg"
        elif kind == "audio":
            assert dur is not None
            if self.music_gen is not None:
                raw, ext = self._run_external_gen(
                    self.music_gen, {"title": title, "prompt": prompt, "mood": mood, "duration": dur},
                    (".mp3", ".wav"),
                )
            else:
                if not self.ffmpeg:
                    raise Refusal("ffmpeg_unavailable", "FFmpeg is required for built-in audio generation")
                base_hz = 220 + (hashlib.sha256(prompt.encode()).digest()[0] % 8) * 20
                expr = (
                    f"0.16*sin(2*PI*{base_hz}*t)+0.11*sin(2*PI*{base_hz*1.25:.2f}*t)"
                    f"+0.09*sin(2*PI*{base_hz*1.5:.2f}*t)*(0.7+0.3*sin(2*PI*0.35*t))"
                )
                with tempfile.TemporaryDirectory(dir=self.root, prefix=".aud-") as tmp:
                    out = Path(tmp) / "music.mp3"
                    cmd = [
                        self.ffmpeg, "-v", "error", "-nostdin", "-y",
                        "-f", "lavfi", "-i", f"aevalsrc={expr}:s=44100:d={dur:.2f}",
                        "-af", f"afade=t=in:st=0:d=0.6,afade=t=out:st={max(0.2, dur - 0.8):.2f}:d=0.8",
                        "-ac", "2", "-ar", "44100", "-c:a", "libmp3lame", "-b:a", "128k",
                        "-write_xing", "0", str(out),
                    ]
                    try:
                        proc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=GEN_SUBPROCESS_TIMEOUT, check=False)
                    except (OSError, subprocess.SubprocessError) as exc:
                        raise Refusal("audio_generation_failed", "Failed to render station audio") from exc
                    if proc.returncode != 0 or not out.is_file():
                        raise Refusal("audio_generation_failed", "Failed to render station audio")
                    raw, ext = out.read_bytes(), ".mp3"
        else:
            assert dur is not None
            if self.video_gen is not None:
                raw, ext = self._run_external_gen(
                    self.video_gen,
                    {"title": title, "prompt": prompt, "mood": mood, "duration": dur,
                     "source_image": plan["source_image"], "source_audio": plan["source_audio"]},
                    (".mp4", ".webm"),
                )
            else:
                if not self.ffmpeg:
                    raise Refusal("ffmpeg_unavailable", "FFmpeg is required for built-in video generation")
                bg0, _bg1, _accent, _ink = PALETTES.get(mood, PALETTES["amber"])
                color_hex = bg0.replace("#", "0x")
                with tempfile.TemporaryDirectory(dir=self.root, prefix=".vid-") as tmp:
                    out = Path(tmp) / "clip.mp4"
                    cmd = [self.ffmpeg, "-v", "error", "-nostdin", "-y"]
                    if plan["img_path"] is not None:
                        cmd += ["-loop", "1", "-t", f"{dur:.2f}", "-i", str(plan["img_path"])]
                        vf = "scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,format=yuv420p"
                    else:
                        cmd += ["-f", "lavfi", "-i", f"color=c={color_hex}:s=640x360:r=24:d={dur:.2f}"]
                        vf = "format=yuv420p"
                    if plan["aud_path"] is not None:
                        cmd += ["-i", str(plan["aud_path"]), "-shortest"]
                    else:
                        cmd += ["-f", "lavfi", "-i", f"sine=frequency=220:sample_rate=44100:duration={dur:.2f}"]
                    cmd += [
                        "-vf", vf,
                        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                        "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart",
                        str(out),
                    ]
                    try:
                        proc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=GEN_SUBPROCESS_TIMEOUT, check=False)
                    except (OSError, subprocess.SubprocessError) as exc:
                        raise Refusal("video_generation_failed", "Failed to render station video") from exc
                    if proc.returncode != 0 or not out.is_file():
                        raise Refusal("video_generation_failed", "Failed to render station video")
                    raw, ext = out.read_bytes(), ".mp4"
        _, mime = MIME_BY_EXT[ext]
        asset_id, filename, size = self._store_bytes(raw, ext)
        return asset_id, filename, size, mime

    def generate(self, actor: str, args: dict) -> dict:
        """Auto-generate a verified broadcast image, video, or music clip into the vault."""
        plan = self._prepare_generate(args)
        asset_id, filename, size, mime = self._synthesize_and_store_sync(plan)
        default_tags = (
            ["generated", plan["mood"]] if plan["kind"] == "image"
            else ["generated", "music" if plan["kind"] == "audio" else "video", plan["mood"]]
        )
        return self._record(
            asset_id=asset_id, kind=plan["kind"], origin="generated", title=plan["title"],
            artist=actor, channel_id=plan["channel"], creator=actor, mime=mime,
            filename=filename, external_ref=None, size=size, duration=plan["dur"],
            prompt=plan["prompt"], tags=plan["tags"] or default_tags,
        )

    async def generate_async(self, actor: str, args: dict, *, mark_effect=None) -> dict:
        """Async wrapper running FFmpeg/external generator subprocesses off the event loop."""
        plan = self._prepare_generate(args)
        try:
            await asyncio.wait_for(self._gen_sem.acquire(), timeout=GEN_SEMAPHORE_WAIT_SECONDS)
        except TimeoutError as exc:
            raise Refusal("generator_busy", "Media generator is busy; try again shortly") from exc
        try:
            if mark_effect is not None:
                mark_effect()
            asset_id, filename, size, mime = await asyncio.to_thread(self._synthesize_and_store_sync, plan)
        finally:
            self._gen_sem.release()
        default_tags = (
            ["generated", plan["mood"]] if plan["kind"] == "image"
            else ["generated", "music" if plan["kind"] == "audio" else "video", plan["mood"]]
        )
        return self._record(
            asset_id=asset_id, kind=plan["kind"], origin="generated", title=plan["title"],
            artist=actor, channel_id=plan["channel"], creator=actor, mime=mime,
            filename=filename, external_ref=None, size=size, duration=plan["dur"],
            prompt=plan["prompt"], tags=plan["tags"] or default_tags,
        )

    def require(self, asset_id: str, *, allowed_kinds: tuple[str, ...] | None = None) -> dict:
        row = self.db.execute("SELECT * FROM media_assets WHERE asset_id=?", (asset_id,)).fetchone()
        if row is None:
            raise Refusal("unknown_asset", f"No media asset '{asset_id}' in vault")
        if allowed_kinds and row["kind"] not in allowed_kinds:
            raise Refusal("invalid_asset_kind", f"Asset '{asset_id}' is {row['kind']}, expected {', '.join(allowed_kinds)}")
        return self._row_to_asset(row)

    def verify_file_path(self, filename: str, expected_bytes: int, asset_id: str) -> Path | None:
        """Verify vault file permissions/inode/SHA-256 off-loop (no SQLite access) and return Path."""
        opened = self._open_vault_fd(filename, expected_bytes)
        if opened is None:
            with self._cache_lock:
                self._verified_cache.pop(asset_id, None)
            return None
        fd, stamp = opened
        try:
            with os.fdopen(fd, "rb") as stream:
                if not self._verify_stream_and_cache(stream, stamp, expected_bytes, asset_id):
                    return None
        except OSError:
            with self._cache_lock:
                self._verified_cache.pop(asset_id, None)
            return None
        return self.root / filename

    def file_path(self, asset_id: str) -> Path | None:
        meta = self.lookup_file_meta(asset_id)
        if meta is None:
            return None
        filename, _mime, expected_bytes = meta
        return self.verify_file_path(filename, expected_bytes, asset_id)

    async def file_path_async(self, asset_id: str) -> Path | None:
        """Query SQLite on the caller thread, then verify SHA-256 off-loop."""
        meta = self.lookup_file_meta(asset_id)
        if meta is None:
            return None
        filename, _mime, expected_bytes = meta
        return await asyncio.to_thread(self.verify_file_path, filename, expected_bytes, asset_id)

    def audio_ready(self, asset_id: str) -> bool:
        """Confirm that the verified file is still present without hashing on the clock."""
        meta = self.lookup_file_meta(asset_id)
        if meta is None or not meta[1].startswith("audio/"):
            return False
        opened = self._open_vault_fd(meta[0], meta[2])
        if opened is None:
            return False
        fd, stamp = opened
        os.close(fd)
        with self._cache_lock:
            return self._verified_cache.get(asset_id) == stamp

    def lookup_file_meta(self, asset_id: str) -> tuple[str, str, int] | None:
        if not isinstance(asset_id, str) or not HEX64_RE.fullmatch(asset_id):
            return None
        row = self.db.execute("SELECT filename, mime, bytes FROM media_assets WHERE asset_id=?", (asset_id,)).fetchone()
        if row is None or not row["filename"]:
            return None
        return str(row["filename"]), str(row["mime"]), int(row["bytes"])

    def _open_vault_fd(self, filename: str, expected_bytes: int) -> tuple[int, tuple[int, int, int, int]] | None:
        try:
            dir_fd = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError:
            return None
        try:
            fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        except OSError:
            return None
        finally:
            os.close(dir_fd)
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode)
                    or info.st_uid != os.geteuid()
                    or info.st_nlink != 1
                    or info.st_mode & 0o077
                    or info.st_size != expected_bytes):
                os.close(fd)
                return None
            return fd, (info.st_ino, info.st_mtime_ns, info.st_ctime_ns, info.st_size)
        except OSError:
            os.close(fd)
            return None

    def _verify_stream_and_cache(
        self,
        stream,
        stamp: tuple[int, int, int, int],
        expected_bytes: int,
        expected_hash: str,
    ) -> bool:
        with self._cache_lock:
            cached = self._verified_cache.get(expected_hash)
            if cached == stamp:
                self._verified_cache.move_to_end(expected_hash)
                return True
        h = hashlib.sha256()
        total = 0
        while True:
            chunk = stream.read(CHUNK_BYTES)
            if not chunk:
                break
            total += len(chunk)
            if total > expected_bytes:
                with self._cache_lock:
                    self._verified_cache.pop(expected_hash, None)
                return False
            h.update(chunk)
        if total != expected_bytes or h.hexdigest() != expected_hash:
            with self._cache_lock:
                self._verified_cache.pop(expected_hash, None)
            return False
        with self._cache_lock:
            self._verified_cache[expected_hash] = stamp
            self._verified_cache.move_to_end(expected_hash)
            while len(self._verified_cache) > VERIFIED_CACHE_MAX:
                self._verified_cache.popitem(last=False)
        return True

    def verify_and_read_slice(
        self,
        filename: str,
        expected_bytes: int,
        expected_hash: str,
        start: int,
        end: int,
    ) -> bytes | None:
        """Stream-verify SHA-256 (thread-safe cache by ino+mtime+ctime+size) and return only bytes [start..end]."""
        opened = self._open_vault_fd(filename, expected_bytes)
        if opened is None:
            with self._cache_lock:
                self._verified_cache.pop(expected_hash, None)
            return None
        fd, stamp = opened
        try:
            with os.fdopen(fd, "rb") as stream:
                if not self._verify_stream_and_cache(stream, stamp, expected_bytes, expected_hash):
                    return None
                length = max(0, end - start + 1)
                stream.seek(start)
                return stream.read(length)
        except OSError:
            with self._cache_lock:
                self._verified_cache.pop(expected_hash, None)
            return None

    def read_verified_file(self, filename: str, mime: str, expected_bytes: int, expected_hash: str) -> tuple[bytes, str] | None:
        if expected_bytes <= 0:
            return None
        data = self.verify_and_read_slice(filename, expected_bytes, expected_hash, 0, expected_bytes - 1)
        if data is None or len(data) != expected_bytes:
            return None
        return data, mime

    def read_verified(self, asset_id: str) -> tuple[bytes, str] | None:
        meta = self.lookup_file_meta(asset_id)
        if meta is None:
            return None
        filename, mime, expected_bytes = meta
        return self.read_verified_file(filename, mime, expected_bytes, asset_id)

    def search(
        self, *, kind: str | None = None, origin: str | None = None,
        channel: str | None = None, query: str | None = None, limit: int = 30,
    ) -> list[dict]:
        clauses, params = [], []
        if kind is not None:
            if kind not in ASSET_KINDS:
                raise Refusal("invalid_input", f"Unknown kind: {kind}")
            clauses.append("kind=?")
            params.append(kind)
        if origin is not None:
            if origin not in ORIGINS:
                raise Refusal("invalid_input", f"Unknown origin: {origin}")
            clauses.append("origin=?")
            params.append(origin)
        if channel is not None:
            clauses.append("channel_id=?")
            params.append(slug(channel, "channel"))
        if query:
            like = f"%{query.strip()}%"
            clauses.append("(title LIKE ? OR IFNULL(artist,'') LIKE ? OR tags LIKE ?)")
            params.extend((like, like, like))
        where = " WHERE " + " AND ".join(clauses) if clauses else ""
        lim = max(1, min(int(limit), 100))
        rows = self.db.execute(
            f"SELECT * FROM media_assets{where} ORDER BY created_at DESC LIMIT ?", (*params, lim)
        ).fetchall()
        return [self._row_to_asset(r) for r in rows]

    def summary(self) -> dict:
        rows = self.db.execute("SELECT kind, origin, count(*) AS n FROM media_assets GROUP BY kind, origin").fetchall()
        counts = {f"{r['origin']}_{r['kind']}": r["n"] for r in rows}
        return {"total": sum(counts.values()), "counts": counts}
