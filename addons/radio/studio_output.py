"""Operator grants for private programme output, independent of listener playback."""

from __future__ import annotations

import tomllib
from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum
from functools import lru_cache
from pathlib import Path
from types import MappingProxyType

from media_vault import HEX64_RE
from models import read_private_file, slug

PROFILE = "studio-output.toml"


class Disabled(StrEnum):
    OFF = "off"
    INVALID = "invalid"
    NO_ENCODER = "no_encoder"


@dataclass(frozen=True, slots=True)
class Picture:
    width: int
    height: int
    fps: int
    peak_kbps: int

    @property
    def dimensions(self) -> str:
        return f"{self.width}x{self.height}"


STUDIO = Picture(960, 540, 12, 2200)
HD = Picture(1280, 720, 24, 3600)
FULL_HD = Picture(1920, 1080, 30, 6000)


@dataclass(frozen=True, slots=True)
class Permission:
    approved: frozenset[str]
    picture: Picture
    audio_channels: int
    panel_replies: frozenset[tuple[str, str]] = frozenset()

    def format(self) -> dict[str, int]:
        return {"width": self.picture.width, "height": self.picture.height,
                "fps": self.picture.fps, "channels": self.audio_channels}


@dataclass(frozen=True, slots=True)
class Permit:
    encoder: str
    audio_dir: Path
    channel: Permission


@lru_cache(maxsize=1)
def _parse(raw: bytes) -> Mapping[str, Permission]:
    # Always re-read the authoritative file and permissions. Only parsing
    # identical bytes is shared across channels, frames and segment reads.
    spec = tomllib.loads(raw.decode("utf-8"))
    if spec.keys() != {"channels"} or not isinstance(spec["channels"], dict):
        raise ValueError("Expected channel table")
    grants = {}
    for name, row in spec["channels"].items():
        slug(name, "channel")
        if not isinstance(row, dict) or row.keys() - {"approved_sha256", "profile", "audio", "approved_panel_replies"}:
            raise ValueError("Invalid output fields")
        # Panel permission covers one answer in one channel. The same
        # bytes associated with a different turn need a separate grant.
        replies = row.get("approved_panel_replies", {})
        if not isinstance(replies, dict) or not all(
            HEX64_RE.fullmatch(segment) and isinstance(pin, str) and HEX64_RE.fullmatch(pin)
            for segment, pin in replies.items()
        ):
            raise ValueError("Expected reply segment IDs mapped to file digests")
        pins = row.get("approved_sha256")
        if not isinstance(pins, list) or not (pins or replies) or not all(
            isinstance(pin, str) and HEX64_RE.fullmatch(pin) for pin in pins
        ) or len(set(pins)) != len(pins):
            raise ValueError("Expected distinct file digests")
        match row.get("profile", "studio"):
            case "studio":
                picture = STUDIO
            case "hd":
                picture = HD
            case "full-hd":
                picture = FULL_HD
            case _:
                raise ValueError("Unknown output profile")
        match row.get("audio", "mono"):
            case "mono":
                channels = 1
            case "stereo":
                channels = 2
            case _:
                raise ValueError("Unknown channel layout")
        grants[name] = Permission(frozenset(pins), picture, channels, frozenset(replies.items()))
    return MappingProxyType(grants)


@dataclass(frozen=True, slots=True)
class Output:
    directory: Path | None
    audio_dir: Path
    encoder: str | None

    def permission(self, channel: str) -> Permit | Disabled:
        if self.directory is None:
            return Disabled.OFF
        try:
            raw = read_private_file(self.directory / PROFILE, secret=True)
            grant = _parse(raw).get(channel)
        except FileNotFoundError:
            return Disabled.OFF
        except (OSError, ValueError, RecursionError):
            return Disabled.INVALID
        if grant is None:
            return Disabled.OFF
        if not self.encoder:
            return Disabled.NO_ENCODER
        return Permit(self.encoder, self.audio_dir, grant)
