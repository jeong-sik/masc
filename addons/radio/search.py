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
from collections.abc import Iterator
from dataclasses import dataclass, field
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
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

from audio_files import LOCAL_TRACK_ID_RE, LOCAL_TRACK_MIME, read_local_track_slice_safe
from listening import LocalMaster
from media_vault import MediaVault
from recording_decider import RecordingDecider, Tier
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
CROSS_SERVICE_MAX_DELTA_SECONDS = 5
YOUTUBE_CATALOG_MAX_DELTA_SECONDS = 15
ISRC_MAX_DELTA_SECONDS = 15
YOUTUBE_EXTENDED_TAIL_MAX_DELTA_SECONDS = 45
RESOLUTION_OK_TTL = 86400.0
RESOLUTION_SINGLE_SOURCE_TTL = 3600.0
RESOLUTION_RETRY_TTL = 900.0
STOREFRONT_APPLE_CACHE_MAX = 256
STOREFRONT_APPLE_HIT_TTL = 3600.0
STOREFRONT_APPLE_MISS_TTL = 900.0
JWT_RE = re.compile(r"[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")

_EDITION_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("live", re.compile(r"(?i)(?:\blive\b|\bunplugged\b|라이브)")),
    ("cover", re.compile(r"(?i)(?:\bcover\b|커버)")),
    ("karaoke", re.compile(r"(?i)(?:\bkaraoke\b|\bmr\s*(?:[\)\]\}/\-–—,]|\b(?:ver|version|track|only|inst|instrumental)\b|제거|버전|반주|포함|$)|노래방)")),
    ("remix", re.compile(r"(?i)(?:\bremix\b|리믹스)")),
    ("acoustic", re.compile(r"(?i)(?:\bacoustic\b|어쿠스틱)")),
    ("instrumental", re.compile(r"(?i)(?:\binstrumental\b|\binst\.?\b|반주)")),
    ("sped_up", re.compile(r"(?i)(?:\bsped\s+up\b|\bnightcore\b|\bslowed\b)")),
)
_DERIVATIVE_ONLY_EDITIONS = frozenset({"cover", "karaoke", "sped_up"})
_LIVE_ACOUSTIC_EDITIONS = frozenset({"live", "acoustic"})
_NOISE_BRACKET_RE = re.compile(
    r"(?i)[\(\[\{]\s*(?:"
    r"official(?:\s+(?:music\s+)?video|\s+audio|\s+lyric(?:\s+video)?|\s+visualizer|\s+m/?v)?"
    r"|m/?v|audio|lyrics?|lyric\s+video|visualizer|hd|hq|4k"
    r"|(?:feat|ft)\.?\s+[^\)\]\}]+"
    r"|(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?"
    r"|(?:theme\s+)?from\s+[^\)\]\}]+"
    r"|original(?:\s+12[\"”']?|\s+album|\s+single)?\s+(?:mix|version)"
    r"|(?:album|single|radio)\s+version(?:\s*/\s*(?:mono|stereo))?"
    r"|mtv\s+unplugged(?:\s+in\s+[^\)\]\}]*)?"
    r"|mixed"
    r")\s*[\)\]\}]"
)
_ARTIST_BRACKET_PAIRS: dict[str, str] = {"(": ")", "[": "]", "{": "}"}
_ARTIST_SINGLE_NOISE_WORDS = frozenset({"official", "oficial", "vevo"})
_ARTIST_OFFICIAL_SUFFIX_WORDS = frozenset({"channel", "music", "youtube"})
_CJK_HANGUL_RE = re.compile(r"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]")
_FEAT_PREFIX_RE = re.compile(r"(?i)^(?:feat|ft)\.?\s")
_FEAT_ARTIST_RE = re.compile(r"(?i)\b(?:feat|ft)\.?\s+([^\)\]\}\(\[\{]+)")
_NON_NOISE_STANDALONE_TITLE_RE = re.compile(r"(?i)^(?:(?:theme\s+)?from|(?:feat|ft)\.?)\s+")
_OUTER_QUOTE_PAIRS: tuple[tuple[str, str], ...] = (
    ('"', '"'),
    ("\u201c", "\u201d"),
    ("'", "'"),
    ("\u300c", "\u300d"),
    ("\u300e", "\u300f"),
)
_DASH_QUALIFIER_RE = re.compile(
    r"(?i)(^|\S)\s+[-–—]\s+(?:"
    r"(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?"
    r"|(?:theme\s+)?from\s+.+"
    r"|original(?:\s+12[\"”']?|\s+album|\s+single)?\s+(?:mix|version)"
    r"|(?:album|single|radio)\s+version(?:\s*/\s*(?:mono|stereo))?"
    r"|mtv\s+unplugged(?:\s+in\s+.+)?"
    r")$"
)
_LIVE_DASH_TAIL_RE = re.compile(
    r"(?i)(^|\S)\s+[-–—]\s+(?:live(?:\s+acoustic)?|acoustic|unplugged|mtv\s+unplugged)(?:\s+(?:at|in)\s+.+)?$"
)
_FEAT_TAIL_RE = re.compile(r"(?i)(^|\S)\s+(?:feat|ft)\.?\s+.+$")
_ARTIST_SEP_RE = re.compile(r"(?i)(?:[,&/]|\b(?:feat|ft)\b\.?)")
_NON_WORD_RE = re.compile(r"[^\w\s]+", re.UNICODE)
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


def _edition_markers(text: str) -> frozenset[str]:
    if not text:
        return frozenset()
    return frozenset(name for name, pat in _EDITION_PATTERNS if pat.search(text))


def _is_unplugged_equivalent(markers: frozenset[str]) -> bool:
    return "live" in markers and markers <= _LIVE_ACOUSTIC_EDITIONS


def _editions_compatible(ref_text: str, cand_text: str) -> bool:
    mr, mc = _edition_markers(ref_text), _edition_markers(cand_text)
    return mr == mc or (_is_unplugged_equivalent(mr) and _is_unplugged_equivalent(mc))


def _norm_key(text: str) -> str:
    if not isinstance(text, str):
        return ""
    normalized = unicodedata.normalize("NFKC", text).casefold()
    stripped = _NON_WORD_RE.sub(" ", normalized)
    return " ".join(stripped.split())


def _strip_title_noise(text: str) -> str:
    cleaned = _NOISE_BRACKET_RE.sub(" ", text or "")
    cleaned = _DASH_QUALIFIER_RE.sub(r"\1", cleaned)
    cleaned = _FEAT_TAIL_RE.sub(r"\1", cleaned)
    return _norm_key(cleaned)


def _find_trailing_bracket_start(text: str) -> int:
    end = len(text)
    while end > 0 and text[end - 1].isspace():
        end -= 1
    if end == 0 or text[end - 1] not in ")]}":
        return -1
    for i in range(end - 2, -1, -1):
        ch = text[i]
        if ch in ")]}":
            return -1
        if ch in "([{":
            return i
    return -1


def _strip_trailing_bracket(text: str) -> str:
    start = _find_trailing_bracket_start(text)
    return text[:start].strip() if start >= 0 else text.strip()


def _split_artist_tokens(text: str) -> list[str]:
    out: list[str] = []
    for chunk in _ARTIST_SEP_RE.split(text or ""):
        words = chunk.split()
        if not words:
            continue
        buf: list[str] = []
        for idx, word in enumerate(words):
            if buf and idx + 1 < len(words) and word.casefold() == "x":
                out.append(" ".join(buf))
                buf = []
                continue
            buf.append(word)
        if buf:
            out.append(" ".join(buf))
    return out


def _core_title_key(text: str, *, strip_live_tags: bool = False) -> str:
    cleaned = _NOISE_BRACKET_RE.sub(" ", text or "")
    cleaned = _DASH_QUALIFIER_RE.sub(r"\1", cleaned)
    cleaned = _FEAT_TAIL_RE.sub(r"\1", cleaned).strip()
    if strip_live_tags:
        cleaned = _LIVE_DASH_TAIL_RE.sub(r"\1", cleaned).strip()
    while True:
        start = _find_trailing_bracket_start(cleaned)
        if start < 0:
            break
        markers = _edition_markers(cleaned[start:])
        if markers and not (strip_live_tags and markers <= _LIVE_ACOUSTIC_EDITIONS):
            break
        cleaned = cleaned[:start].strip()
    return _norm_key(cleaned)


def _prev_word_token(text: str, end: int) -> tuple[str, int, int] | None:
    """Return (lowercased_token, start, new_end) walking strictly left in O(len)."""
    i = end
    while i > 0 and text[i - 1].isspace():
        i -= 1
    if i == 0:
        return None
    tok_end = i
    while i > 0 and (text[i - 1].isalnum() or text[i - 1] == "_"):
        i -= 1
    if i == tok_end:
        return None
    return text[i:tok_end].casefold(), i, tok_end


def _clean_artist_label(text: str) -> str:
    raw = (text or "").strip()
    end = len(raw)
    while end > 0:
        while end > 0 and raw[end - 1].isspace():
            end -= 1
        tok = _prev_word_token(raw, end)
        if tok is None:
            break
        word, w_start, _ = tok
        if word in _ARTIST_SINGLE_NOISE_WORDS:
            end = w_start
            continue
        if word == "topic":
            j = w_start
            while j > 0 and raw[j - 1].isspace():
                j -= 1
            if j > 0 and raw[j - 1] == "-":
                end = j - 1
                continue
        if word in _ARTIST_OFFICIAL_SUFFIX_WORDS:
            prev = _prev_word_token(raw, w_start)
            if prev is not None and prev[0] in ("official", "oficial"):
                end = prev[1]
                continue
            if word == "channel" and prev is not None and prev[0] == "artist":
                prev2 = _prev_word_token(raw, prev[1])
                if prev2 is not None and prev2[0] in ("official", "oficial"):
                    end = prev2[1]
                    continue
        break
    return raw[:end].strip()


def _split_artist_brackets(text: str) -> tuple[str, list[str]]:
    raw = (text or "").strip()
    base_parts: list[str] = []
    aliases: list[str] = []
    no_closer: set[str] = set()
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        closer = _ARTIST_BRACKET_PAIRS.get(ch)
        if closer is not None and closer not in no_closer:
            end = raw.find(closer, i + 1)
            if end != -1:
                alias = _clean_artist_label(raw[i + 1 : end])
                if alias:
                    aliases.append(alias)
                base_parts.append(" ")
                i = end + 1
                continue
            no_closer.add(closer)
        base_parts.append(ch)
        i += 1
    return "".join(base_parts), aliases


def _artist_aliases(text: str) -> list[str]:
    _, aliases = _split_artist_brackets(text)
    return aliases


def _is_pure_title_noise(text: str) -> bool:
    s = (text or "").strip()
    if not s:
        return False
    if _NON_NOISE_STANDALONE_TITLE_RE.match(s.lstrip("([{").strip()):
        return False
    return _strip_title_noise(f"({s})") == "" or _strip_title_noise(f" - {s}") == ""


def _extract_feat_artist(text: str) -> str:
    match = _FEAT_ARTIST_RE.search(text or "")
    if not match:
        return ""
    return _clean_artist_label(match.group(1))


def _unwrap_leading_quoted_title(text: str) -> str:
    raw = (text or "").strip()
    if not raw:
        return ""
    for opener, closer in _OUTER_QUOTE_PAIRS:
        if raw.startswith(opener):
            search_from = len(opener)
            end_idx = -1
            while True:
                cand_end = raw.find(closer, search_from)
                if cand_end == -1:
                    break
                after = cand_end + len(closer)
                if after == len(raw) or raw[after].isspace() or raw[after] in "([{,.;:!?":
                    end_idx = cand_end
                    break
                search_from = after
            if end_idx > len(opener):
                inner = raw[len(opener) : end_idx].strip()
                tail = raw[end_idx + len(closer) :].strip()
                if inner:
                    return f"{inner} {tail}".strip()
            break
    return raw


def _match_leading_prefix_end(text: str, prefix: str, prefix_cf: str) -> int | None:
    plen = len(prefix)
    if plen == 0:
        return None
    if plen <= len(text) and prefix.isascii() and text[:plen].isascii():
        return plen if text[:plen].lower() == prefix_cf else None
    if plen <= len(text) and len(prefix_cf) == plen and text[:plen].casefold() == prefix_cf:
        return plen
    match = re.match(re.escape(prefix), text, re.IGNORECASE)
    return match.end() if match else None


def _consume_leading_prefix_sep(text: str, pos: int) -> str | None:
    n = len(text)
    if pos >= n:
        return None
    j = pos
    while j < n and text[j].isspace():
        j += 1
    if j < n and text[j] in ":/":
        j += 1
        while j < n and text[j].isspace():
            j += 1
        return text[j:] if j < n else None
    if j > pos and j < n and text[j] in "-\u2013\u2014":
        k = j + 1
        while k < n and text[k].isspace():
            k += 1
        if k > j + 1 and k < n:
            return text[k:]
    if j > pos and j < n and (text[j] in "\"'\u201c\u300c\u300e" or text[j] not in "([{"):
        return text[j:]
    if j == pos and j < n and text[j] in "\"\u201c\u300c\u300e":
        return text[j:]
    return None


def _strip_leading_artist(artist: str, title: str) -> str:
    raw_title = (title or "").strip()
    if not raw_title:
        return ""
    prefixes: list[str] = []
    seen_prefix_keys: set[str] = set()
    without_brackets, aliases = _split_artist_brackets(artist or "")
    base = _clean_artist_label(without_brackets)
    full = _clean_artist_label(artist or "")
    for cand in (full, base, *aliases):
        cleaned_cand = cand.strip()
        if cleaned_cand:
            key = _norm_key(cleaned_cand)
            if key and key not in seen_prefix_keys:
                seen_prefix_keys.add(key)
                prefixes.append(cleaned_cand)
        for chunk in _split_artist_tokens(cleaned_cand):
            part = _clean_artist_label(chunk)
            pkey = _norm_key(part)
            if len(pkey) >= 2 and pkey not in seen_prefix_keys:
                seen_prefix_keys.add(pkey)
                prefixes.append(part)
    if not prefixes:
        return raw_title
    raw_noise_key = _strip_title_noise(raw_title)
    if raw_noise_key and raw_noise_key in seen_prefix_keys:
        return raw_title
    prefixes.sort(key=len, reverse=True)
    prefix_entries = [(p, p.casefold()) for p in prefixes]
    cur = raw_title
    stripped_any = False
    max_steps = min(max(1, len(prefix_entries)), 12)
    for _ in range(max_steps):
        matched_rest: str | None = None
        for prefix, prefix_cf in prefix_entries:
            end = _match_leading_prefix_end(cur, prefix, prefix_cf)
            if end is None:
                continue
            rest = _consume_leading_prefix_sep(cur, end)
            if rest:
                matched_rest = rest
                break
        if matched_rest is None:
            break
        cur = matched_rest.strip()
        stripped_any = True
        if not cur:
            return raw_title
    if not stripped_any:
        return raw_title
    unwrapped = _unwrap_leading_quoted_title(cur)
    cleaned = " ".join(_NOISE_BRACKET_RE.sub(" ", unwrapped).split())
    if cleaned and _norm_key(cleaned):
        return cleaned
    return raw_title


def _extract_bilingual_inner_title(text: str) -> str | None:
    if not isinstance(text, str):
        return None
    cleaned = text.strip()
    pos = 0
    while True:
        open_idx = cleaned.find("(", pos)
        if open_idx <= 0:
            return None
        outer = cleaned[:open_idx].strip()
        if not outer or not outer.isascii():
            return None
        depth = 0
        close_idx = -1
        for i in range(open_idx, len(cleaned)):
            ch = cleaned[i]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    close_idx = i
                    break
        if close_idx == -1:
            return None
        inner_raw = cleaned[open_idx + 1 : close_idx].strip()
        pos = close_idx + 1
        if not inner_raw or _FEAT_PREFIX_RE.match(inner_raw):
            continue
        if not _CJK_HANGUL_RE.search(inner_raw) or _edition_markers(inner_raw):
            continue
        inner = _strip_trailing_balanced_parens(inner_raw)
        inner = _NOISE_BRACKET_RE.sub(" ", inner)
        inner = _FEAT_TAIL_RE.sub(r"\1", inner).strip()
        while True:
            nxt = _strip_trailing_bracket(inner)
            if nxt == inner:
                nxt = _strip_trailing_balanced_parens(inner)
            if nxt == inner:
                break
            inner = nxt
        inner = " ".join(inner.split())
        if inner and _CJK_HANGUL_RE.search(inner):
            return inner


def _strip_trailing_balanced_parens(text: str) -> str:
    cleaned = text.strip()
    while cleaned.endswith(")"):
        depth = 0
        open_idx = -1
        for i in range(len(cleaned) - 1, -1, -1):
            ch = cleaned[i]
            if ch == ")":
                depth += 1
            elif ch == "(":
                depth -= 1
                if depth == 0:
                    open_idx = i
                    break
        if open_idx <= 0:
            break
        cleaned = cleaned[:open_idx].strip()
    return cleaned


def _clean_fallback_title(text: str) -> str:
    cleaned = _DASH_QUALIFIER_RE.sub(r"\1", _NOISE_BRACKET_RE.sub(" ", text or "")).strip()
    while True:
        nxt = _strip_trailing_bracket(cleaned)
        if nxt == cleaned:
            nxt = _strip_trailing_balanced_parens(cleaned)
        if nxt == cleaned:
            break
        cleaned = nxt
    return " ".join(cleaned.split())


def _artist_parts(text: str) -> set[str]:
    without_brackets, aliases = _split_artist_brackets(text)
    parts: set[str] = set()
    for cand in (_clean_artist_label(without_brackets), *aliases):
        for chunk in _split_artist_tokens(cand):
            norm = _norm_key(_clean_artist_label(chunk))
            if norm:
                parts.add(norm)
    return parts


def _artist_matches(ref: str, cand: str) -> bool:
    nr, nc = _norm_key(_clean_artist_label(ref)), _norm_key(_clean_artist_label(cand))
    if not nr or not nc:
        return False
    if nr == nc:
        return True
    pr, pc = _artist_parts(ref), _artist_parts(cand)
    if not pr or not pc:
        return False
    return bool(pr & pc)


def _is_cross_script_alias(primary: str, alias: str) -> bool:
    p_norm = _norm_key(primary)
    a_norm = _norm_key(alias)
    if not p_norm or not a_norm or p_norm == a_norm:
        return False
    p_cjk = bool(_CJK_HANGUL_RE.search(p_norm))
    a_cjk = bool(_CJK_HANGUL_RE.search(a_norm))
    p_ascii = p_norm.isascii()
    a_ascii = a_norm.isascii()
    return (p_cjk and a_ascii) or (a_cjk and p_ascii)


def _title_matches(ref: str, cand: str) -> bool:
    nr, nc = _strip_title_noise(ref), _strip_title_noise(cand)
    return bool(nr and nc and nr == nc)


def _duration_close(sec_a: int | None, sec_b: int | None, *, max_delta: int = CROSS_SERVICE_MAX_DELTA_SECONDS) -> bool:
    if type(sec_a) is not int or type(sec_b) is not int or sec_a <= 0 or sec_b <= 0:
        return False
    return abs(sec_a - sec_b) <= max_delta


def _matches_cross_service(
    ref_artist: str,
    ref_title: str,
    ref_sec: int | None,
    cand_artist: str,
    cand_title: str,
    cand_sec: int | None,
    *,
    ref_raw_title: str = "",
    cand_raw_title: str = "",
    max_delta: int = CROSS_SERVICE_MAX_DELTA_SECONDS,
) -> bool:
    if not _duration_close(ref_sec, cand_sec, max_delta=max_delta):
        return False
    if not _editions_compatible(f"{ref_title} {ref_raw_title}", f"{cand_title} {cand_raw_title}"):
        return False
    return _artist_matches(ref_artist, cand_artist) and _title_matches(ref_title, cand_title)


def _extract_youtube_meta(item: dict) -> tuple[str, str, str, int | None, str] | None:
    raw_title = str(item.get("title") or "").strip()
    uploader = str(item.get("channel") or item.get("uploader") or "").strip()
    track_field = item.get("track")
    artist_field = item.get("artist")
    artists_field = item.get("artists")
    if isinstance(track_field, str) and track_field.strip():
        title = track_field.strip()
        if isinstance(artist_field, str) and artist_field.strip():
            artist = artist_field.strip()
        elif isinstance(artists_field, list):
            names = [a.strip() for a in artists_field if isinstance(a, str) and a.strip()]
            artist = ", ".join(names) if names else (uploader.replace(" - Topic", "").strip() or "Unknown Artist")
        else:
            artist = uploader.replace(" - Topic", "").strip() or "Unknown Artist"
    elif raw_title:
        artist, title = _split_artist_title(raw_title, uploader)
    else:
        return None
    raw_album = item.get("album")
    album = raw_album.strip() if isinstance(raw_album, str) and raw_album.strip() else ""
    year = _parse_year(item.get("release_year") or item.get("release_date"))
    try:
        clean_artist = plain(artist, 120)
        clean_title = plain(title, 180)
        clean_album = plain(album, 180) if album else ""
        clean_uploader = plain(uploader, 120) if uploader else ""
    except ValueError:
        return None
    return clean_artist, clean_title, clean_album, year, clean_uploader


def _split_artist_title(raw_title: str, uploader: str) -> tuple[str, str]:
    cleaned_uploader = uploader.replace(" - Topic", "").strip()
    for sep in _SEPARATORS:
        if sep in raw_title:
            left, right = raw_title.split(sep, 1)
            left_s, right_s = left.strip(), right.strip()
            if left_s and right_s:
                if _is_pure_title_noise(right_s) and _strip_title_noise(left_s):
                    uploader_artist = _clean_artist_label(cleaned_uploader)
                    if _norm_key(uploader_artist) in ("unknown artist", "spotify", "soundcloud"):
                        uploader_artist = ""
                    feat_artist = _extract_feat_artist(left_s)
                    if uploader_artist or feat_artist:
                        recovered_title = _unwrap_leading_quoted_title(left_s)
                        recovered_artist = feat_artist or uploader_artist or "Unknown Artist"
                        return recovered_artist[:120], recovered_title[:180]
                return left_s[:120], right_s[:180]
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


def _safe_millis_to_seconds(millis: object, default: int = 210) -> int:
    seconds = _measured_seconds(millis)
    return default if seconds is None else seconds


def _measured_seconds(millis: object) -> int | None:
    """None when the service gave no usable length."""
    if type(millis) in (int, float) and math.isfinite(millis) and millis > 0:
        return max(30, min(int(round(float(millis) / 1000.0)), 1200))
    return None


def _http_get_json_sync(url: str, *, timeout: float = 6.0) -> dict | list | None:
    if not isinstance(url, str) or not url.startswith("https://"):
        return None
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"},
    )
    try:
        with _NO_REDIRECT_OPENER.open(req, timeout=timeout) as resp:
            if getattr(resp, "status", 200) != 200:
                return None
            raw = resp.read(MAX_HTTP_BYTES + 1)
            if len(raw) > MAX_HTTP_BYTES:
                return None
            return json.loads(raw.decode("utf-8", errors="replace"))
    except (OSError, HTTPException, ValueError):
        return None


def youtube_metadata(vid: str) -> dict | None:
    if not VIDEO_RE.fullmatch(vid):
        return None
    query = urllib.parse.urlencode({"url": f"https://www.youtube.com/watch?v={vid}", "format": "json"})
    data = _http_get_json_sync(f"https://www.youtube.com/oembed?{query}", timeout=5.0)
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
        self._unmeasured_ids: set[str] = set()
        self._inflight_bundles: dict[str, asyncio.Task[list[dict]]] = {}
        self._bg_tasks: set[asyncio.Task[object]] = set()
        self._storefront_apple_cache: OrderedDict[tuple[str, str, str], tuple[float, dict | None]] = OrderedDict()
        self._storefront_apple_inflight: dict[tuple[str, str, str], asyncio.Future[dict | None]] = {}
        if recording_decider is not None:
            self._recording_decider: RecordingDecider | None = recording_decider
        else:
            bin_path = recording_bin or shutil.which("masc-radio-recording")
            self._recording_decider = RecordingDecider(bin_path) if bin_path else None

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

    async def _fetch_youtube_candidates(self, query: str, count: int, *, mixed: bool = False) -> list[dict]:
        """One bounded yt-dlp lookup. Cancellation must also reap the child."""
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
            return []
        except (OSError, subprocess.SubprocessError) as exc:
            LOG.warning("yt-dlp search failed: %s", exc)
            return []
        if proc.returncode != 0:
            return []
        candidates: list[dict] = []
        seen: set[str] = set()
        for line in output.decode("utf-8", errors="replace").splitlines():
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
            parsed_meta = _extract_youtube_meta(item)
            if parsed_meta is None:
                continue
            clean_artist, clean_title, clean_album, release_year, clean_uploader = parsed_meta
            raw_title = str(item.get("title") or "").strip()
            seen.add(vid)
            candidates.append({
                "id": vid,
                "artist": clean_artist,
                "title": clean_title,
                "seconds": sec,
                "channel": clean_uploader,
                "album": clean_album,
                "release_year": release_year,
                "raw_title": raw_title,
                "duration_measured": True,
            })
        # Cache the bounded provider batch. Mixed queries rank after checking
        # the current channel's queue, which may change while we await a reply.
        return candidates[:fetch_n if mixed else count]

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
                        tags=["youtube", "search"],
                        added_by=actor,
                    )
                    if tr:
                        if cand.get("duration_measured") is False:
                            self._unmeasured_ids.add(tr["id"])
                        else:
                            self._unmeasured_ids.discard(tr["id"])
                        tracks.append(tr)
                except ValueError:
                    continue
        return tracks

    def _verify_youtube_oembed_sync(self, vid: str) -> dict | None:
        data = youtube_metadata(vid)
        if data is None:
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
            "album": "",
            "release_year": None,
            "raw_title": raw_title.strip(),
            "duration_measured": False,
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
                    if isinstance(parsed, dict):
                        extracted = _extract_youtube_meta(parsed)
                        if extracted is not None:
                            clean_artist, clean_title, clean_album, release_year, clean_uploader = extracted
                            meta["artist"] = clean_artist
                            meta["title"] = clean_title
                            if clean_album:
                                meta["album"] = clean_album
                            if release_year is not None:
                                meta["release_year"] = release_year
                            if clean_uploader:
                                meta["channel"] = clean_uploader
                        raw_t = parsed.get("title")
                        if isinstance(raw_t, str) and raw_t.strip():
                            meta["raw_title"] = raw_t.strip()
                        if parsed.get("duration") is not None:
                            val = float(parsed["duration"])
                            if math.isfinite(val):
                                d = int(round(val))
                                if MIN_TRACK_SECONDS <= d <= MAX_TRACK_SECONDS:
                                    meta["seconds"] = d
                                    meta["duration_measured"] = True
            except (OSError, subprocess.SubprocessError, ValueError, OverflowError, json.JSONDecodeError):
                pass
        return meta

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
            headers={"User-Agent": "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"},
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
            return None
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
            "duration_measured": True,
        }

    def _search_apple_catalog_sync(
        self, query: str, limit: int, country: str = "KR", *, exact_storefront: bool = False
    ) -> list[dict] | None:
        if not self.has_apple_credentials():
            return None
        saw_ok = False
        lim = max(1, min(limit, 12))
        storefronts = (_safe_country(country).lower(),) if exact_storefront else _apple_storefronts(country)
        for cc in storefronts:
            params = urllib.parse.urlencode({"types": "songs", "limit": lim, "term": query})
            data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/search?{params}")
            if data is None:
                continue
            saw_ok = True
            songs = ((data.get("results") or {}).get("songs") or {}).get("data") or []
            out = [parsed for item in songs if (parsed := self._parse_apple_song_item(item, cc)) is not None]
            if out:
                return out
        return [] if saw_ok else None

    def _lookup_apple_song_sync(self, aid: str, country: str = "KR") -> dict | None:
        if not self.has_apple_credentials() or not APPLE_SONG_RE.fullmatch(aid):
            return None
        for cc in _apple_storefronts(country):
            data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/songs/{aid}")
            if data is None:
                continue
            for item in data.get("data") or []:
                parsed = self._parse_apple_song_item(item, cc)
                if parsed is not None and parsed["apple_song"] == aid:
                    return parsed
        return None

    def _lookup_apple_by_isrc_checked_sync(
        self, isrc: str, country: str = "KR", *, exact_storefront: bool = False
    ) -> list[dict] | None:
        clean_isrc = normalize_isrc(isrc)
        if not clean_isrc or not self.has_apple_credentials():
            return []
        saw_ok = False
        storefronts = (_safe_country(country).lower(),) if exact_storefront else _apple_storefronts(country)
        for cc in storefronts:
            params = urllib.parse.urlencode({"filter[isrc]": clean_isrc})
            data = self._apple_get_json_sync(f"https://api.music.apple.com/v1/catalog/{cc}/songs?{params}")
            if data is None:
                continue
            saw_ok = True
            out = [
                parsed
                for item in data.get("data") or []
                if (parsed := self._parse_apple_song_item(item, cc)) is not None
                and parsed["isrc"] == clean_isrc
            ]
            if out:
                return out
        return [] if saw_ok else None

    def _lookup_apple_by_isrc_sync(
        self, isrc: str, country: str = "KR", *, exact_storefront: bool = False
    ) -> list[dict]:
        return self._lookup_apple_by_isrc_checked_sync(isrc, country, exact_storefront=exact_storefront) or []

    def _search_apple_music_sync(self, query: str, limit: int, country: str = "KR") -> list[dict]:
        if self.has_apple_credentials():
            catalog = self._search_apple_catalog_sync(query, limit, country)
            if catalog is not None:
                return catalog
        return self._discover_itunes_sync(query, limit, country)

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
        measured = _measured_seconds(item.get("duration_ms"))
        sec = 210 if measured is None else measured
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
            "duration_measured": measured is not None,
        }

    def _spotify_get_json_sync(self, url: str) -> dict | None:
        if not isinstance(url, str) or not url.startswith("https://api.spotify.com/"):
            return None
        tok = self._spotify_access_token_sync()
        if not tok:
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
            if exc.code == 401:
                with self._spotify_lock:
                    if self._spotify_token is not None and self._spotify_token[0] == tok:
                        self._spotify_token = None
            return None
        except (OSError, urllib.error.URLError, json.JSONDecodeError, ValueError):
            return None

    def _search_spotify_api_sync(self, query: str, limit: int, country: str = "US") -> list[dict]:
        params = urllib.parse.urlencode({
            "q": query,
            "type": "track",
            "limit": max(1, min(limit, 12)),
            "market": _safe_country(country),
        })
        data = self._spotify_get_json_sync(f"https://api.spotify.com/v1/search?{params}")
        if not data:
            return []
        items = (data.get("tracks") or {}).get("items") or []
        return [parsed for item in items if (parsed := self._parse_spotify_track_item(item)) is not None]

    def _verify_spotify_api_sync(self, suri: str) -> dict | None:
        tid = suri.split(":")[-1]
        data = self._spotify_get_json_sync(f"https://api.spotify.com/v1/tracks/{tid}")
        return self._parse_spotify_track_item(data) if data else None

    def _lookup_spotify_by_isrc_sync(self, isrc: str, country: str = "KR") -> list[dict]:
        clean_isrc = normalize_isrc(isrc)
        if not clean_isrc:
            return []
        params = urllib.parse.urlencode({
            "q": f"isrc:{clean_isrc}",
            "type": "track",
            "limit": 3,
            "market": _safe_country(country),
        })
        data = self._spotify_get_json_sync(f"https://api.spotify.com/v1/search?{params}")
        if not data:
            return []
        items = (data.get("tracks") or {}).get("items") or []
        return [
            parsed
            for item in items
            if (parsed := self._parse_spotify_track_item(item)) is not None
            and parsed["isrc"] == clean_isrc
        ]

    def _verify_spotify_oembed_sync(self, suri: str) -> dict | None:
        tid = suri.split(":")[-1]
        track_url = f"https://open.spotify.com/track/{tid}"
        url = "https://open.spotify.com/oembed?" + urllib.parse.urlencode({"url": track_url})
        data = _http_get_json_sync(url, timeout=6.0)
        if not isinstance(data, dict) or not isinstance(data.get("title"), str):
            return None
        raw_title = data["title"].strip()
        if not raw_title:
            return None
        # Spotify oEmbed title is typically "<Track>" or "<Track> - <Artist>"
        artist = str(data.get("author_name") or "").strip()
        if artist:
            title = raw_title
        else:
            artist, title = _split_artist_title(raw_title, "Spotify")
        try:
            clean_artist = plain(artist, 120)
            clean_title = plain(title, 180)
        except ValueError:
            return None
        return {
            "id": suri,
            "artist": clean_artist,
            "title": clean_title,
            "seconds": 210,
            "album": "",
            "release_year": None,
            "isrc": None,
            "url": track_url,
            "duration_measured": False,
        }

    def _verify_apple_lookup_sync(self, aid: str, country: str = "US") -> dict | None:
        if self.has_apple_credentials():
            catalog = self._lookup_apple_song_sync(aid, country)
            if catalog is not None:
                return catalog
        for cc in _itunes_storefronts(country):
            url = "https://itunes.apple.com/lookup?" + urllib.parse.urlencode({
                "id": aid, "entity": "song", "country": cc,
            })
            data = _http_get_json_sync(url, timeout=6.0)
            if not isinstance(data, dict):
                continue
            for item in data.get("results", []):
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
                    "duration_measured": True,
                }
        return None

    def _verify_soundcloud_oembed_sync(self, sc_url: str) -> dict | None:
        url = "https://soundcloud.com/oembed?" + urllib.parse.urlencode({"format": "json", "url": sc_url})
        data = _http_get_json_sync(url, timeout=6.0)
        if not isinstance(data, dict) or not isinstance(data.get("title"), str):
            return None
        html = data.get("html")
        if not isinstance(html, str) or ("/tracks/" not in html and "tracks%2F" not in html and "tracks%2f" not in html):
            return None
        raw_title = data["title"].strip()
        author = str(data.get("author_name") or "").strip()
        if " by " in raw_title and author and raw_title.endswith(f" by {author}"):
            title = raw_title[: -len(f" by {author}")].strip() or raw_title
            artist = author
        elif author:
            artist, title = author, raw_title
        else:
            artist, title = _split_artist_title(raw_title, "SoundCloud")
        try:
            clean_artist = plain(artist, 120)
            clean_title = plain(title, 180)
        except ValueError:
            return None
        return {
            "artist": clean_artist,
            "title": clean_title,
            "seconds": 210,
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
                        if cand.get("duration_measured") is False:
                            self._unmeasured_ids.add(saved["id"])
                        else:
                            self._unmeasured_ids.discard(saved["id"])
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
                        if cand.get("duration_measured") is False:
                            self._unmeasured_ids.add(saved["id"])
                        else:
                            self._unmeasured_ids.discard(saved["id"])
                        out.append(saved)
                except ValueError:
                    continue
        return out

    def has_recording_decider(self) -> bool:
        return self._recording_decider is not None and self._recording_decider.refused is None

    async def cancel_background_tasks(self) -> None:
        tasks = list(self._bg_tasks)
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        if self._recording_decider is not None:
            await self._recording_decider.close()

    def _is_measured(self, track: dict) -> bool:
        return track["id"] not in self._unmeasured_ids and type(track.get("seconds")) is int and track["seconds"] > 0

    @staticmethod
    def _match_tier_rank(
        ref_artist: str,
        ref_title: str,
        ref_sec: int,
        cand_artist: str,
        cand_title: str,
        cand_sec: int | None,
        *,
        ref_raw_title: str = "",
        cand_raw_title: str = "",
    ) -> tuple[int, int] | None:
        if not _duration_close(ref_sec, cand_sec, max_delta=YOUTUBE_EXTENDED_TAIL_MAX_DELTA_SECONDS):
            return None
        ref_full = f"{ref_title} {ref_raw_title}"
        cand_full = f"{cand_title} {cand_raw_title}"
        if not _editions_compatible(ref_full, cand_full):
            return None
        if not _artist_matches(ref_artist, cand_artist):
            return None
        delta = abs(int(cand_sec) - int(ref_sec))
        exact_title = _title_matches(ref_title, cand_title)
        if delta <= YOUTUBE_CATALOG_MAX_DELTA_SECONDS and exact_title:
            return (1, 0)
        ref_core = _core_title_key(ref_title)
        if delta <= CROSS_SERVICE_MAX_DELTA_SECONDS:
            if ref_core and ref_core == _core_title_key(cand_title):
                return (1, 1)
            ref_inner = _extract_bilingual_inner_title(ref_title) or _extract_bilingual_inner_title(ref_raw_title)
            cand_inner = _extract_bilingual_inner_title(cand_title) or _extract_bilingual_inner_title(cand_raw_title)
            if (ref_inner and _title_matches(ref_inner, cand_title)) or (
                cand_inner and _title_matches(ref_title, cand_inner)
            ):
                return (1, 1)
        if delta <= YOUTUBE_EXTENDED_TAIL_MAX_DELTA_SECONDS:
            if exact_title:
                return (2, 0)
            if _edition_markers(ref_full):
                ref_live_core = _core_title_key(ref_title, strip_live_tags=True)
                if ref_live_core and ref_live_core == _core_title_key(cand_title, strip_live_tags=True):
                    return (2, 1)
        return None

    @staticmethod
    def _pick_youtube_match(
        ref_artist: str,
        ref_title: str,
        ref_sec: int,
        candidates: list[dict],
        unavailable_youtube: frozenset[str],
    ) -> dict | None:
        tier1: list[tuple[int, int, int, dict]] = []
        tier2: list[tuple[int, int, int, dict]] = []
        for cand in candidates:
            if cand["id"] in unavailable_youtube or cand.get("duration_measured") is False:
                continue
            tier_info = TrackSearcher._match_tier_rank(
                ref_artist, ref_title, ref_sec,
                cand["artist"], cand["title"], cand.get("seconds"),
                cand_raw_title=cand.get("raw_title", ""),
            )
            if tier_info is None:
                continue
            tier, title_rank = tier_info
            channel_norm = _norm_key(cand.get("channel") or "")
            artist_norm = _norm_key(ref_artist)
            channel_rank = 0 if channel_norm == _norm_key(f"{ref_artist} topic") else (1 if channel_norm == artist_norm else 2)
            delta = abs(int(cand["seconds"]) - int(ref_sec))
            entry = (title_rank, channel_rank, delta, cand)
            (tier1 if tier == 1 else tier2).append(entry)
        matched = tier1 or tier2
        if not matched:
            return None
        matched.sort(key=lambda item: (item[0], item[1], item[2]))
        return matched[0][3]

    @staticmethod
    def _pick_catalog_match(
        ref_artist: str,
        ref_title: str,
        ref_sec: int,
        candidates: list[dict],
        *,
        ref_raw_title: str = "",
        ref_isrc: str | None = None,
        preferred_isrc: str | None = None,
        alt_artist: str = "",
        tiers: tuple[int, ...] = (1, 2),
    ) -> dict | None:
        norm_ref_isrc = normalize_isrc(ref_isrc)
        norm_pref_isrc = normalize_isrc(preferred_isrc)
        isrc_hits: list[tuple[int, int, dict]] = []
        tier1: list[tuple[int, int, int, dict]] = []
        tier2: list[tuple[int, int, int, dict]] = []
        for idx, cand in enumerate(candidates):
            if cand.get("duration_measured") is False:
                continue
            cand_isrc = normalize_isrc(cand.get("isrc"))
            if norm_ref_isrc and cand_isrc and cand_isrc != norm_ref_isrc:
                continue
            if norm_ref_isrc and cand_isrc == norm_ref_isrc:
                if _duration_close(ref_sec, cand.get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS):
                    delta = abs(int(cand["seconds"]) - int(ref_sec))
                    isrc_hits.append((delta, idx, cand))
                continue
            if norm_pref_isrc and cand_isrc == norm_pref_isrc and _duration_close(
                ref_sec, cand.get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS
            ):
                delta = abs(int(cand["seconds"]) - int(ref_sec))
                isrc_hits.append((delta, idx, cand))
                continue
            tier_info = TrackSearcher._match_tier_rank(
                ref_artist, ref_title, ref_sec,
                cand["artist"], cand["title"], cand.get("seconds"),
                ref_raw_title=ref_raw_title,
            )
            if tier_info is None and alt_artist and _is_cross_script_alias(ref_artist, alt_artist):
                alt_tier_info = TrackSearcher._match_tier_rank(
                    alt_artist, ref_title, ref_sec,
                    cand["artist"], cand["title"], cand.get("seconds"),
                    ref_raw_title=ref_raw_title,
                )
                if alt_tier_info is not None and alt_tier_info[0] == 1:
                    tier_info = (2, alt_tier_info[1])
            if tier_info is None:
                continue
            tier, title_rank = tier_info
            if tier not in tiers:
                continue
            has_isrc = 0 if cand_isrc else 1
            delta = abs(int(cand["seconds"]) - int(ref_sec))
            entry = (title_rank, has_isrc, delta, cand)
            (tier1 if tier == 1 else tier2).append(entry)
        if isrc_hits and 1 in tiers:
            isrc_hits.sort(key=lambda item: (item[0], item[1]))
            return isrc_hits[0][2]
        matched = tier1 or tier2
        if not matched:
            return None
        matched.sort(key=lambda item: (item[0], item[1], item[2]))
        return matched[0][3]

    @staticmethod
    def _pick_swapped_catalog_match(
        swapped_artist: str,
        swapped_title: str,
        ref_sec: int,
        candidates: list[dict],
        *,
        ref_raw_title: str = "",
        ref_isrc: str | None = None,
    ) -> dict | None:
        if not swapped_artist or not swapped_title:
            return None
        if _norm_key(swapped_artist) == _norm_key(swapped_title):
            return None
        norm_ref_isrc = normalize_isrc(ref_isrc)
        best: list[tuple[int, int, dict]] = []
        ref_full = f"{swapped_title} {ref_raw_title}"
        for cand in candidates:
            if cand.get("duration_measured") is False:
                continue
            cand_sec = cand.get("seconds")
            cand_isrc = normalize_isrc(cand.get("isrc"))
            if norm_ref_isrc and cand_isrc and cand_isrc != norm_ref_isrc:
                continue
            if norm_ref_isrc and cand_isrc == norm_ref_isrc and not _duration_close(
                ref_sec, cand_sec, max_delta=ISRC_MAX_DELTA_SECONDS
            ):
                continue
            if not _duration_close(ref_sec, cand_sec, max_delta=YOUTUBE_CATALOG_MAX_DELTA_SECONDS):
                continue
            if not _editions_compatible(ref_full, cand["title"]):
                continue
            if not _artist_matches(swapped_artist, cand["artist"]):
                continue
            if not _title_matches(swapped_title, cand["title"]):
                continue
            has_isrc = 0 if cand.get("isrc") else 1
            delta = abs(int(cand_sec) - int(ref_sec))
            best.append((has_isrc, delta, cand))
        if not best:
            return None
        best.sort(key=lambda item: (item[0], item[1]))
        return best[0][2]

    @staticmethod
    def _plan_catalog_search(track: dict) -> dict | None:
        raw_title = str(track.get("title") or "").strip()
        artist_q = str(track.get("artist") or "").strip()
        if not artist_q or not raw_title:
            return None
        if _edition_markers(raw_title) & _DERIVATIVE_ONLY_EDITIONS:
            return None
        is_youtube = track.get("source") == TrackSource.YOUTUBE
        channel_label = str(track.get("channel") or "").strip()
        is_topic = is_youtube and channel_label.endswith(" - Topic")
        raw_channel_artist = _clean_artist_label(channel_label) if (is_youtube and channel_label and not is_topic) else ""
        channel_artist = (
            raw_channel_artist
            if (raw_channel_artist and _norm_key(raw_channel_artist) not in ("unknown artist", "spotify", "soundcloud"))
            else ""
        )
        if is_topic:
            artist_q = _clean_artist_label(channel_label)
        if is_youtube and not is_topic and _is_pure_title_noise(raw_title) and _strip_title_noise(artist_q):
            feat_artist = _extract_feat_artist(artist_q)
            if channel_artist or feat_artist:
                repaired_title = _unwrap_leading_quoted_title(artist_q)
                if _edition_markers(repaired_title) & _DERIVATIVE_ONLY_EDITIONS:
                    return None
                raw_title = repaired_title
                artist_q = feat_artist or channel_artist
        channel_alias = (
            channel_artist
            if (channel_artist and _is_cross_script_alias(artist_q, channel_artist))
            else ""
        )
        effective_title = _strip_leading_artist(artist_q, raw_title)
        artist_without_brackets, aliases = _split_artist_brackets(artist_q)
        clean_artist_base = _clean_artist_label(artist_without_brackets) or _clean_artist_label(artist_q)
        alias_or_artist = aliases[0] if aliases else clean_artist_base or artist_q
        swapped_artist = _clean_artist_label(_NOISE_BRACKET_RE.sub(" ", raw_title)) if (is_youtube and not is_topic) else ""
        swapped_title = _clean_artist_label(artist_q) if (is_youtube and not is_topic) else ""
        query = f"{artist_q} {raw_title}".strip()
        clean_title = _clean_fallback_title(effective_title)
        inner_title = _extract_bilingual_inner_title(raw_title) or _extract_bilingual_inner_title(effective_title)
        raw_fallbacks: list[str] = []
        if clean_title:
            raw_fallbacks.append(f"{alias_or_artist} {clean_title}".strip())
        if inner_title:
            raw_fallbacks.append(f"{alias_or_artist} {inner_title}".strip())
        if effective_title and effective_title != raw_title:
            raw_fallbacks.append(f"{alias_or_artist} {effective_title}".strip())
        if channel_alias:
            raw_fallbacks.append(f"{channel_alias} {clean_title or effective_title or raw_title}".strip())
        parts = _split_artist_tokens(clean_artist_base)
        if len(parts) >= 2:
            base_t = clean_title or effective_title or raw_title
            raw_fallbacks.append(f"{parts[-1]} {base_t}".strip())
            raw_fallbacks.append(f"{parts[0]} {base_t}".strip())
        if (is_youtube and not is_topic and swapped_artist and swapped_title
                and _norm_key(swapped_artist) != _norm_key(swapped_title)):
            raw_fallbacks.append(f"{swapped_artist} {swapped_title}".strip())
        seen_queries = {" ".join(query.casefold().split())}
        fallback_queries: list[str] = []
        for fq in raw_fallbacks:
            key = " ".join(fq.casefold().split())
            if key and key not in seen_queries:
                seen_queries.add(key)
                fallback_queries.append(fq)
            if len(fallback_queries) >= 4:
                break
        us_bridge_query = f"{alias_or_artist} {clean_title or effective_title or raw_title}".strip()
        return {
            "is_topic": is_topic,
            "artist_q": artist_q,
            "raw_title": raw_title,
            "effective_title": effective_title,
            "channel_alias": channel_alias,
            "swapped_artist": swapped_artist,
            "swapped_title": swapped_title,
            "queries": [query, *fallback_queries],
            "us_bridge_query": us_bridge_query,
        }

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
        if track.get("id") in self._unmeasured_ids:
            return None, True
        raw_sec = track.get("seconds")
        ref_sec: int | None = (
            int(round(float(raw_sec)))
            if type(raw_sec) in (int, float) and math.isfinite(raw_sec) and raw_sec > 0
            else None
        )
        saw_network_error = False
        isrc = normalize_isrc(track.get("isrc")) or normalize_isrc(isrc_hint)
        if track.get("source") == TrackSource.APPLE_MUSIC and not isrc:
            aid = str(track.get("apple_song") or str(track.get("id") or "").removeprefix("apple:"))
            if APPLE_SONG_RE.fullmatch(aid):
                meta = await asyncio.to_thread(self._lookup_apple_song_sync, aid, "US")
                if meta:
                    isrc = normalize_isrc(meta.get("isrc"))
                    if ref_sec is None and type(meta.get("seconds")) is int and meta["seconds"] > 0:
                        ref_sec = meta["seconds"]

        def _isrc_pick(rows: list[dict], expected_isrc: str) -> dict | None:
            for cand in rows:
                sid = cand.get("apple_song")
                if not isinstance(sid, str) or not APPLE_SONG_RE.fullmatch(sid) or sid == excl:
                    continue
                if normalize_isrc(cand.get("isrc")) != expected_isrc:
                    continue
                if ref_sec is not None and not _duration_close(
                    ref_sec, cand.get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS
                ):
                    continue
                return {"apple_song": sid, "seconds": cand.get("seconds"), "storefront": safe_cc_lower}
            return None

        # Step 1: Direct ISRC resolution in exact storefront.
        required_isrc = isrc
        if isrc:
            rows = await asyncio.to_thread(self._lookup_apple_by_isrc_checked_sync, isrc, safe_cc, exact_storefront=True)
            if rows is None:
                saw_network_error = True
            else:
                hit = _isrc_pick(rows, isrc)
                if hit is not None:
                    return hit, True
                # This storefront answered that it does not sell this code. The
                # same recording is often sold there under another one, so the
                # code only breaks ties below; title, artist, edition and
                # length still decide.
                required_isrc = None

        if ref_sec is None:
            return None, not saw_network_error

        src_raw = track.get("source")
        src_val = src_raw.value if isinstance(src_raw, TrackSource) else str(src_raw or "youtube")
        ref_payload = {
            "source": src_val,
            "artist": str(track.get("artist") or ""),
            "title": str(track.get("title") or ""),
            "channel": str(track.get("channel") or "").strip() or None,
            "duration_s": ref_sec,
            "isrc": required_isrc,
        }

        def _cand_payload(cand: dict) -> dict:
            sec = cand.get("seconds")
            return {
                "id": str(cand["apple_song"]),
                "artist": str(cand.get("artist") or ""),
                "title": str(cand.get("title") or ""),
                "duration_s": int(round(float(sec))) if type(sec) in (int, float) and math.isfinite(sec) else 0,
                "isrc": normalize_isrc(cand.get("isrc")),
                "playable": cand.get("duration_measured") is not False,
            }

        def _pack(cand: dict | None) -> dict | None:
            if cand is None:
                return None
            sid = cand.get("apple_song")
            if not isinstance(sid, str) or not APPLE_SONG_RE.fullmatch(sid) or sid == excl:
                return None
            return {"apple_song": sid, "seconds": cand.get("seconds"), "storefront": safe_cc_lower}

        py_plan = self._plan_catalog_search(track)

        def _py_select_primary(
            candidates: list[dict],
            *,
            preferred_isrc: str | None = None,
            tiers: tuple[int, ...] = (1, 2),
        ) -> dict | None:
            if py_plan is None:
                return None
            found = self._pick_catalog_match(
                py_plan["artist_q"], py_plan["raw_title"], ref_sec, candidates,
                ref_raw_title=py_plan["raw_title"], ref_isrc=required_isrc, preferred_isrc=preferred_isrc,
                alt_artist=py_plan["channel_alias"], tiers=tiers,
            )
            if found is None and py_plan["effective_title"] and py_plan["effective_title"] != py_plan["raw_title"]:
                found = self._pick_catalog_match(
                    py_plan["artist_q"], py_plan["effective_title"], ref_sec, candidates,
                    ref_raw_title=py_plan["raw_title"], ref_isrc=required_isrc, preferred_isrc=preferred_isrc,
                    alt_artist=py_plan["channel_alias"], tiers=tiers,
                )
            return found

        def _py_select_any(candidates: list[dict]) -> dict | None:
            if py_plan is None:
                return None
            # Match Rocq tier order: Tier_isrc < Tier_1 < Tier_swapped < Tier_2.
            found = _py_select_primary(candidates, preferred_isrc=isrc, tiers=(1,))
            if (found is None and not py_plan["is_topic"]
                    and py_plan["swapped_artist"] and py_plan["swapped_title"]):
                found = self._pick_swapped_catalog_match(
                    py_plan["swapped_artist"], py_plan["swapped_title"], ref_sec, candidates,
                    ref_raw_title=py_plan["raw_title"], ref_isrc=required_isrc,
                )
            if found is None:
                found = _py_select_primary(candidates, preferred_isrc=isrc, tiers=(2,))
            return found

        # Decide query plan via RecordingDecider when available; fall back cleanly on None.
        decider = self._recording_decider
        decider_active = False
        queries: list[str]
        us_bridge_query: str | None
        if decider is not None:
            plan_resp = await decider.plan(ref_payload)
            if plan_resp is not None:
                if "rejected" in plan_resp:
                    return None, True
                plan_data = plan_resp["plan"]
                decider_active = True
                queries = plan_data["queries"]
                us_bridge_query = plan_data["us_bridge_query"]
            elif py_plan is None:
                return None, True
            else:
                queries = py_plan["queries"]
                us_bridge_query = py_plan["us_bridge_query"]
        else:
            if py_plan is None:
                return None, True
            queries = py_plan["queries"]
            us_bridge_query = py_plan["us_bridge_query"]

        # Step 2: Exact storefront search in safe_cc (filtering excl BEFORE selection).
        pool: list[dict] = []
        pool_by_id: dict[str, dict] = {}
        excluded_list = [excl] if excl else []
        for q_term in queries:
            rows = await asyncio.to_thread(self._search_apple_catalog_sync, q_term, 5, safe_cc, exact_storefront=True)
            if rows is None:
                saw_network_error = True
                continue
            eligible = [c for c in rows if c.get("apple_song") != excl]
            for c in eligible:
                sid = c.get("apple_song")
                if isinstance(sid, str) and sid not in pool_by_id:
                    pool_by_id[sid] = c
                    pool.append(c)
            if not eligible:
                continue
            if decider_active and decider is not None:
                sel = await decider.select(
                    ref_payload,
                    [_cand_payload(c) for c in eligible],
                    excluded_ids=excluded_list,
                    preferred_isrc=isrc,
                )
                if sel is not None:
                    winner = sel["winner"]
                    if winner is not None and winner["tier"] in (Tier.TIER_ISRC.value, Tier.TIER_1.value):
                        picked = _pack(next((c for c in eligible if c.get("apple_song") == winner["id"]), None))
                        if picked is not None:
                            return picked, True
                    continue
                decider_active = False
            found = _py_select_primary(eligible, preferred_isrc=isrc, tiers=(1,))
            if found is not None:
                picked = _pack(found)
                if picked is not None:
                    return picked, True

        if pool:
            if decider_active and decider is not None:
                sel = await decider.select(
                    ref_payload,
                    [_cand_payload(c) for c in pool],
                    excluded_ids=excluded_list,
                    preferred_isrc=isrc,
                )
                if sel is not None:
                    winner = sel["winner"]
                    if winner is not None:
                        picked = _pack(pool_by_id.get(winner["id"]))
                        if picked is not None:
                            return picked, True
                else:
                    decider_active = False
                    picked = _pack(_py_select_any(pool))
                    if picked is not None:
                        return picked, True
            else:
                picked = _pack(_py_select_any(pool))
                if picked is not None:
                    return picked, True

        # Step 3: US -> safe_cc ISRC bridge when safe_cc != US.
        if safe_cc != "US" and us_bridge_query:
            us_rows = await asyncio.to_thread(
                self._search_apple_catalog_sync, us_bridge_query, 5, "US", exact_storefront=True
            )
            if us_rows is None:
                saw_network_error = True
            elif us_rows:
                us_hit: dict | None = None
                if decider_active and decider is not None:
                    sel = await decider.select(
                        ref_payload,
                        [_cand_payload(c) for c in us_rows],
                        excluded_ids=[],
                        preferred_isrc=isrc,
                    )
                    if sel is not None:
                        winner = sel["winner"]
                        if winner is not None:
                            us_hit = next((c for c in us_rows if c.get("apple_song") == winner["id"]), None)
                    else:
                        us_hit = _py_select_any(us_rows)
                else:
                    us_hit = _py_select_any(us_rows)
                us_isrc = normalize_isrc(us_hit.get("isrc")) if us_hit else None
                if us_isrc:
                    by_isrc = await asyncio.to_thread(
                        self._lookup_apple_by_isrc_checked_sync, us_isrc, safe_cc, exact_storefront=True
                    )
                    if by_isrc is None:
                        saw_network_error = True
                    else:
                        hit = _isrc_pick(by_isrc, us_isrc)
                        if hit is not None:
                            return hit, True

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
                        if meta:
                            isrc = normalize_isrc(meta.get("isrc"))
                            self._commit_apple_candidates([meta], actor)
                            track = self.store.get_track(track_id) or track
                    elif src == TrackSource.SPOTIFY and self.has_spotify_credentials():
                        meta = await asyncio.to_thread(self._verify_spotify_api_sync, track_id)
                        if meta:
                            isrc = normalize_isrc(meta.get("isrc"))
                            self._commit_spotify_candidates([meta], actor)
                            track = self.store.get_track(track_id) or track
                except Exception as exc:
                    LOG.debug("Seed ISRC lookup failed for %s: %s", track_id, exc)
                    had_error = True

            if isrc:
                async def _find_other_apple():
                    if TrackSource.APPLE_MUSIC in seen_sources or not self.has_apple_credentials():
                        return []
                    return await asyncio.to_thread(self._lookup_apple_by_isrc_checked_sync, isrc, country)

                async def _find_other_spotify():
                    if TrackSource.SPOTIFY in seen_sources or not self.has_spotify_credentials():
                        return None
                    rows = await asyncio.to_thread(self._lookup_spotify_by_isrc_sync, isrc, country)
                    return rows[0] if rows else None

                apple_res, spotify_res = await asyncio.gather(
                    _find_other_apple(), _find_other_spotify(), return_exceptions=True
                )
                if isinstance(apple_res, Exception) or apple_res is None:
                    had_error = True
                elif apple_res and _duration_close(track.get("seconds"), apple_res[0].get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS):
                    saved = self._commit_apple_candidates([apple_res[0]], actor)
                    if saved:
                        bundle_ids.append(saved[0]["id"])
                        seen_sources.add(TrackSource.APPLE_MUSIC)
                if isinstance(spotify_res, Exception):
                    had_error = True
                elif spotify_res and _duration_close(track.get("seconds"), spotify_res.get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS):
                    saved = self._commit_spotify_candidates([spotify_res], actor)
                    if saved:
                        bundle_ids.append(saved[0]["id"])
                        seen_sources.add(TrackSource.SPOTIFY)

            if TrackSource.YOUTUBE not in seen_sources and self.allow_youtube and self.yt_dlp and self._is_measured(track):
                try:
                    yt_query = f"{track['artist']} {track['title']} Topic"
                    yt_cands = await self._fetch_youtube_candidates(yt_query, 5, mixed=True)
                    winner = self._pick_youtube_match(
                        track["artist"], track["title"], int(track["seconds"]), yt_cands, unavailable_youtube
                    )
                    if winner is not None:
                        saved = self._commit_youtube_candidates([winner], actor)
                        if saved:
                            bundle_ids.append(saved[0]["id"])
                            seen_sources.add(TrackSource.YOUTUBE)
                except Exception as exc:
                    LOG.debug("YouTube sibling lookup failed for %s: %s", track_id, exc)
                    had_error = True

        elif src == TrackSource.YOUTUBE:
            if not self._is_measured(track):
                self.store.record_resolution(track_id, "single_source")
                return [track]
            ref_payload = {
                "source": TrackSource.YOUTUBE.value,
                "artist": str(track.get("artist") or ""),
                "title": str(track.get("title") or ""),
                "channel": str(track.get("channel") or "").strip() or None,
                "duration_s": int(track["seconds"]),
                "isrc": isrc,
            }
            py_plan_loaded = False
            py_plan: dict | None = None

            def _get_py_plan() -> dict | None:
                nonlocal py_plan_loaded, py_plan
                if not py_plan_loaded:
                    py_plan = self._plan_catalog_search(track)
                    py_plan_loaded = True
                return py_plan

            decider = self._recording_decider
            decider_active = False
            queries: list[str]
            us_bridge_query: str | None
            if decider is not None:
                plan_resp = await decider.plan(ref_payload)
                if plan_resp is not None:
                    if "rejected" in plan_resp:
                        self.store.record_resolution(track_id, "single_source")
                        return [track]
                    plan_data = plan_resp["plan"]
                    decider_active = True
                    queries = plan_data["queries"]
                    us_bridge_query = plan_data["us_bridge_query"]
                else:
                    plan = _get_py_plan()
                    if plan is None:
                        self.store.record_resolution(track_id, "single_source")
                        return [track]
                    queries = plan["queries"]
                    us_bridge_query = plan["us_bridge_query"]
            else:
                plan = _get_py_plan()
                if plan is None:
                    self.store.record_resolution(track_id, "single_source")
                    return [track]
                queries = plan["queries"]
                us_bridge_query = plan["us_bridge_query"]

            seen_queries = {" ".join(q.casefold().split()) for q in queries if q.strip()}

            def _bundle_cand_payload(cand: dict) -> dict:
                sec = cand.get("seconds")
                return {
                    "id": str(cand["id"]),
                    "artist": str(cand.get("artist") or ""),
                    "title": str(cand.get("title") or ""),
                    "duration_s": int(round(float(sec))) if type(sec) in (int, float) and math.isfinite(sec) else 0,
                    "isrc": normalize_isrc(cand.get("isrc")),
                    "playable": cand.get("duration_measured") is not False,
                }

            def _match_primary(
                candidates: list[dict],
                *,
                preferred_isrc: str | None = None,
                tiers: tuple[int, ...] = (1, 2),
            ) -> dict | None:
                plan = _get_py_plan()
                if plan is None:
                    return None
                found = self._pick_catalog_match(
                    plan["artist_q"], plan["raw_title"], int(track["seconds"]), candidates,
                    ref_raw_title=plan["raw_title"], ref_isrc=isrc, preferred_isrc=preferred_isrc,
                    alt_artist=plan["channel_alias"], tiers=tiers,
                )
                if found is None and plan["effective_title"] and plan["effective_title"] != plan["raw_title"]:
                    found = self._pick_catalog_match(
                        plan["artist_q"], plan["effective_title"], int(track["seconds"]), candidates,
                        ref_raw_title=plan["raw_title"], ref_isrc=isrc, preferred_isrc=preferred_isrc,
                        alt_artist=plan["channel_alias"], tiers=tiers,
                    )
                return found

            def _py_select_any(candidates: list[dict], *, preferred_isrc: str | None = None) -> dict | None:
                # Match Rocq tier order: Tier_isrc < Tier_1 < Tier_swapped < Tier_2.
                found = _match_primary(candidates, preferred_isrc=preferred_isrc, tiers=(1,))
                if found is None:
                    plan = _get_py_plan()
                    if (plan is not None and not plan["is_topic"]
                            and plan["swapped_artist"] and plan["swapped_title"]):
                        found = self._pick_swapped_catalog_match(
                            plan["swapped_artist"], plan["swapped_title"],
                            int(track["seconds"]), candidates,
                            ref_raw_title=plan["raw_title"], ref_isrc=isrc,
                        )
                if found is None:
                    found = _match_primary(candidates, preferred_isrc=preferred_isrc, tiers=(2,))
                return found

            def _ingest_batch(rows: list[dict], pool: list[dict], by_id: dict[str, dict]) -> list[dict]:
                batch: list[dict] = []
                batch_ids: set[str] = set()
                for c in rows:
                    cid = c.get("id")
                    if not isinstance(cid, str) or not cid:
                        continue
                    if cid not in by_id:
                        by_id[cid] = c
                        pool.append(c)
                    if cid not in batch_ids:
                        batch_ids.add(cid)
                        batch.append(c)
                return batch

            async def _select_clean_match(seed: dict, seed_source: TrackSource, rows: list[dict]) -> dict | None:
                nonlocal decider_active
                if decider_active and decider is not None:
                    clean_batch = _ingest_batch(rows, [], {})
                    if clean_batch:
                        # Pass seed ISRC as preferred_isrc (not hard ref isrc): exact ISRC lookup already ran,
                        # and clean search must admit same-recording reissues for the <=5s conflict guard below.
                        seed_ref = {
                            "source": seed_source.value,
                            "artist": str(seed.get("artist") or ""),
                            "title": str(seed.get("title") or ""),
                            "channel": None,
                            "duration_s": int(track["seconds"]),
                            "isrc": None,
                        }
                        sel = await decider.select(
                            seed_ref,
                            [_bundle_cand_payload(c) for c in clean_batch],
                            excluded_ids=[],
                            preferred_isrc=normalize_isrc(seed.get("isrc")),
                        )
                        if sel is not None:
                            winner = sel["winner"]
                            if winner is None:
                                return None
                            return {c["id"]: c for c in clean_batch}.get(winner["id"])
                        decider_active = False
                return self._pick_catalog_match(
                    seed["artist"], seed["title"], int(track["seconds"]), rows
                )

            async def _search_apple(q_term: str):
                if TrackSource.APPLE_MUSIC in seen_sources or not self.has_apple_credentials():
                    return None
                return await asyncio.to_thread(
                    self._search_apple_catalog_sync, q_term, 5, country, exact_storefront=True
                )

            async def _search_spotify(q_term: str):
                if TrackSource.SPOTIFY in seen_sources or not self.has_spotify_credentials():
                    return None
                return await asyncio.to_thread(self._search_spotify_api_sync, q_term, 5, country)

            apple_match: dict | None = None
            spotify_match: dict | None = None
            apple_pool: list[dict] = []
            apple_by_id: dict[str, dict] = {}
            spotify_pool: list[dict] = []
            spotify_by_id: dict[str, dict] = {}
            for q_term in queries:
                want_apple_q = apple_match is None and TrackSource.APPLE_MUSIC not in seen_sources and self.has_apple_credentials()
                want_spotify_q = spotify_match is None and TrackSource.SPOTIFY not in seen_sources and self.has_spotify_credentials()
                if not want_apple_q and not want_spotify_q:
                    break
                apple_res, spotify_res = await asyncio.gather(
                    _search_apple(q_term) if want_apple_q else asyncio.sleep(0, result=None),
                    _search_spotify(q_term) if want_spotify_q else asyncio.sleep(0, result=None),
                    return_exceptions=True,
                )
                if isinstance(apple_res, Exception):
                    had_error = True
                elif isinstance(apple_res, list) and apple_match is None:
                    apple_batch = _ingest_batch(apple_res, apple_pool, apple_by_id)
                    if decider_active and decider is not None:
                        if apple_batch:
                            sel = await decider.select(
                                ref_payload,
                                [_bundle_cand_payload(c) for c in apple_batch],
                                excluded_ids=[],
                                preferred_isrc=isrc,
                            )
                            if sel is not None:
                                winner = sel["winner"]
                                if winner is not None and winner["tier"] in (Tier.TIER_ISRC.value, Tier.TIER_1.value):
                                    picked = apple_by_id.get(winner["id"])
                                    if picked is not None:
                                        apple_match = picked
                            else:
                                decider_active = False
                                apple_match = _match_primary(apple_res, preferred_isrc=isrc, tiers=(1,))
                    else:
                        apple_match = _match_primary(apple_res, preferred_isrc=isrc, tiers=(1,))
                if isinstance(spotify_res, Exception):
                    had_error = True
                elif isinstance(spotify_res, list) and spotify_match is None:
                    spotify_batch = _ingest_batch(spotify_res, spotify_pool, spotify_by_id)
                    preferred = normalize_isrc(apple_match.get("isrc")) if apple_match else isrc
                    if decider_active and decider is not None:
                        if spotify_batch:
                            sel = await decider.select(
                                ref_payload,
                                [_bundle_cand_payload(c) for c in spotify_batch],
                                excluded_ids=[],
                                preferred_isrc=preferred,
                            )
                            if sel is not None:
                                winner = sel["winner"]
                                if winner is not None and winner["tier"] in (Tier.TIER_ISRC.value, Tier.TIER_1.value):
                                    picked = spotify_by_id.get(winner["id"])
                                    if picked is not None:
                                        spotify_match = picked
                            else:
                                decider_active = False
                                spotify_match = _match_primary(spotify_res, preferred_isrc=preferred, tiers=(1,))
                    else:
                        spotify_match = _match_primary(spotify_res, preferred_isrc=preferred, tiers=(1,))

            if apple_match is None and apple_pool:
                if decider_active and decider is not None:
                    sel = await decider.select(
                        ref_payload,
                        [_bundle_cand_payload(c) for c in apple_pool],
                        excluded_ids=[],
                        preferred_isrc=isrc,
                    )
                    if sel is not None:
                        winner = sel["winner"]
                        if winner is not None:
                            apple_match = apple_by_id.get(winner["id"])
                    else:
                        decider_active = False
                        apple_match = _py_select_any(apple_pool, preferred_isrc=isrc)
                else:
                    apple_match = _py_select_any(apple_pool, preferred_isrc=isrc)

            if spotify_match is None and spotify_pool:
                preferred_sp = normalize_isrc(apple_match.get("isrc")) if apple_match else isrc
                if decider_active and decider is not None:
                    sel = await decider.select(
                        ref_payload,
                        [_bundle_cand_payload(c) for c in spotify_pool],
                        excluded_ids=[],
                        preferred_isrc=preferred_sp,
                    )
                    if sel is not None:
                        winner = sel["winner"]
                        if winner is not None:
                            spotify_match = spotify_by_id.get(winner["id"])
                    else:
                        decider_active = False
                        spotify_match = _py_select_any(spotify_pool, preferred_isrc=preferred_sp)
                else:
                    spotify_match = _py_select_any(spotify_pool, preferred_isrc=preferred_sp)

            if apple_match and not spotify_match and TrackSource.SPOTIFY not in seen_sources and self.has_spotify_credentials():
                if apple_match.get("isrc"):
                    try:
                        by_isrc = await asyncio.to_thread(self._lookup_spotify_by_isrc_sync, apple_match["isrc"], country)
                        if by_isrc and _duration_close(track["seconds"], by_isrc[0].get("seconds"), max_delta=YOUTUBE_CATALOG_MAX_DELTA_SECONDS):
                            spotify_match = by_isrc[0]
                    except Exception:
                        had_error = True
                if not spotify_match:
                    clean_sp_q = f"{apple_match['artist']} {apple_match['title']}".strip()
                    clean_sp_key = " ".join(clean_sp_q.casefold().split())
                    if clean_sp_q and clean_sp_key not in seen_queries:
                        seen_queries.add(clean_sp_key)
                        try:
                            by_clean = await asyncio.to_thread(self._search_spotify_api_sync, clean_sp_q, 5, country)
                            if isinstance(by_clean, list) and by_clean:
                                spotify_match = await _select_clean_match(
                                    apple_match, TrackSource.APPLE_MUSIC, by_clean
                                )
                        except Exception:
                            had_error = True
            elif spotify_match and not apple_match and TrackSource.APPLE_MUSIC not in seen_sources and self.has_apple_credentials():
                if spotify_match.get("isrc"):
                    try:
                        by_isrc = await asyncio.to_thread(
                            self._lookup_apple_by_isrc_checked_sync, spotify_match["isrc"], country, exact_storefront=True
                        )
                        if by_isrc is None:
                            had_error = True
                        elif by_isrc and _duration_close(track["seconds"], by_isrc[0].get("seconds"), max_delta=YOUTUBE_CATALOG_MAX_DELTA_SECONDS):
                            apple_match = by_isrc[0]
                    except Exception:
                        had_error = True
                if not apple_match:
                    clean_ap_q = f"{spotify_match['artist']} {spotify_match['title']}".strip()
                    clean_ap_key = " ".join(clean_ap_q.casefold().split())
                    if clean_ap_q and clean_ap_key not in seen_queries:
                        seen_queries.add(clean_ap_key)
                        try:
                            by_clean = await asyncio.to_thread(
                                self._search_apple_catalog_sync, clean_ap_q, 5, country, exact_storefront=True
                            )
                            if isinstance(by_clean, list) and by_clean:
                                apple_match = await _select_clean_match(
                                    spotify_match, TrackSource.SPOTIFY, by_clean
                                )
                        except Exception:
                            had_error = True

            if (apple_match is None
                    and _safe_country(country) != "US"
                    and TrackSource.APPLE_MUSIC not in seen_sources
                    and self.has_apple_credentials()):
                us_q = us_bridge_query if decider_active else (
                    plan["us_bridge_query"] if (plan := _get_py_plan()) is not None else None
                )
                if us_q:
                    try:
                        us_rows = await asyncio.to_thread(
                            self._search_apple_catalog_sync, us_q, 5, "US", exact_storefront=True
                        )
                        us_hit: dict | None = None
                        if isinstance(us_rows, list) and us_rows:
                            if decider_active and decider is not None:
                                us_batch = _ingest_batch(us_rows, [], {})
                                if us_batch:
                                    sel = await decider.select(
                                        ref_payload,
                                        [_bundle_cand_payload(c) for c in us_batch],
                                        excluded_ids=[],
                                        preferred_isrc=isrc,
                                    )
                                    if sel is not None:
                                        winner = sel["winner"]
                                        if winner is not None:
                                            us_hit = {c["id"]: c for c in us_batch}.get(winner["id"])
                                    else:
                                        decider_active = False
                                        us_hit = _py_select_any(us_rows, preferred_isrc=isrc)
                            else:
                                us_hit = _py_select_any(us_rows, preferred_isrc=isrc)
                        if us_hit and us_hit.get("isrc"):
                            by_isrc = await asyncio.to_thread(
                                self._lookup_apple_by_isrc_checked_sync, us_hit["isrc"], country, exact_storefront=True
                            )
                            if by_isrc is None:
                                had_error = True
                            else:
                                for cand in by_isrc:
                                    if _duration_close(
                                        track["seconds"], cand.get("seconds"), max_delta=ISRC_MAX_DELTA_SECONDS
                                    ):
                                        apple_match = cand
                                        break
                    except Exception:
                        had_error = True

            if (apple_match and spotify_match
                    and apple_match.get("isrc") and spotify_match.get("isrc")
                    and apple_match["isrc"] != spotify_match["isrc"]):
                compatible_reissue = (
                    _duration_close(
                        apple_match.get("seconds"),
                        spotify_match.get("seconds"),
                        max_delta=CROSS_SERVICE_MAX_DELTA_SECONDS,
                    )
                    and _editions_compatible(apple_match["title"], spotify_match["title"])
                )
                if not compatible_reissue:
                    if abs(int(spotify_match["seconds"]) - int(track["seconds"])) < abs(int(apple_match["seconds"]) - int(track["seconds"])):
                        apple_match = None
                    else:
                        spotify_match = None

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
            for tid in unique_ids:
                self.store.record_resolution(tid, "resolved")
        else:
            self.store.record_resolution(track_id, "error" if had_error else "single_source")
        return self.store.linked_recordings(track_id) or [track]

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
    ) -> list[dict]:
        lim = max(1, min(int(limit), 20))
        q = query.strip()
        if not q:
            return []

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
                return annotate([existing])
            if allow_live_youtube and self.allow_youtube:
                meta = await asyncio.to_thread(self._verify_youtube_url_sync, direct_vid)
                if meta:
                    committed = self._commit_youtube_candidates([meta], actor)
                    return annotate(committed)
            if is_explicit_yt_url:
                return []

        # Direct Spotify URI / URL lookup (prefer Web API when creds exist, else oEmbed)
        direct_sp = spotify_track_uri(q)
        if direct_sp and source in ("all", "spotify"):
            existing = self.store.get_track(direct_sp)
            if existing:
                return annotate([existing])
            if self.allow_live_network:
                meta = None
                if self.has_spotify_credentials():
                    meta = await asyncio.to_thread(self._verify_spotify_api_sync, direct_sp)
                if meta is None:
                    meta = await asyncio.to_thread(self._verify_spotify_oembed_sync, direct_sp)
                if meta:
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
                return annotate([existing])
            if self.allow_live_network:
                meta = await asyncio.to_thread(self._verify_apple_lookup_sync, direct_apple, _safe_country(country))
                if meta:
                    committed = self._commit_apple_candidates([meta], actor)
                    return annotate(committed)
            return []

        # Direct SoundCloud URL lookup (verifies live via public zero-auth SoundCloud oEmbed!)
        direct_sc = soundcloud_track_url(q)
        if direct_sc and source in ("all", "soundcloud"):
            sc_id = f"sc:{identity('radio-sc-v1', direct_sc)[:32]}"
            existing = self.store.get_track(sc_id)
            if existing:
                return annotate([existing])
            if self.allow_live_network:
                meta = await asyncio.to_thread(self._verify_soundcloud_oembed_sync, direct_sc)
                if meta:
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
            if cands:
                self._spotify_cache[sp_key] = (now, [dict(c) for c in cands])
            return cands

        async def _fetch_ap() -> list[dict]:
            ap_key = f"ap:{safe_cc}:{norm_q}:{lim}"
            self._prune_cache(self._apple_cache, YOUTUBE_CACHE_TTL, now)
            cached_ap = self._apple_cache.get(ap_key)
            if cached_ap and now - cached_ap[0] <= YOUTUBE_CACHE_TTL:
                return [dict(c) for c in cached_ap[1]]
            cands = await asyncio.to_thread(self._search_apple_music_sync, q, lim, safe_cc)
            if cands:
                self._apple_cache[ap_key] = (now, [dict(c) for c in cands])
            return cands

        async def _fetch_yt() -> list[dict]:
            cache_key = f"{source}:{norm_q}:{lim}"
            self._prune_cache(self._yt_cache, YOUTUBE_CACHE_TTL, now)
            cached = self._yt_cache.get(cache_key)
            if cached and now - cached[0] <= YOUTUBE_CACHE_TTL:
                return [dict(c) for c in cached[1]]
            cands = await self._fetch_youtube_candidates(q, lim, mixed=mixed)
            if cands:
                self._yt_cache[cache_key] = (now, [dict(c) for c in cands])
            return cands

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

    def _discover_itunes_sync(self, query: str, limit: int, country: str) -> list[dict]:
        for cc in _itunes_storefronts(country):
            params = urllib.parse.urlencode({
                "term": query,
                "media": "music",
                "entity": "song",
                "country": cc,
                "limit": max(1, min(limit, 12)),
            })
            data = _http_get_json_sync(f"https://itunes.apple.com/search?{params}", timeout=5.0)
            if not isinstance(data, dict):
                continue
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
                    "duration_measured": True,
                })
            if out:
                return out
        return []

    async def discover_public(self, query: str, *, limit: int = 8, country: str = "US") -> list[dict]:
        """Public web discovery endpoint: never mutates catalog, never spawns yt-dlp, never leaks private fields."""
        q = query.strip()
        if not q:
            return []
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
            meta = await asyncio.to_thread(self._verify_soundcloud_oembed_sync, direct_sc)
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
            itunes = await asyncio.to_thread(self._discover_itunes_sync, q, lim - len(results), safe_cc)
            for item in itunes:
                k = normalize_text(f"{item['artist']} {item['title']}")
                if k not in seen_keys:
                    seen_keys.add(k)
                    proj = public_track(item)
                    if proj:
                        results.append(proj)

        self._discover_cache[cache_key] = (now, [dict(item) for item in results[:lim]])
        return results[:lim]
