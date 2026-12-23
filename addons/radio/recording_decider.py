"""One masc-radio-recording process, asked one JSON line at a time.

Built on addons/radio/stdio_decider.StdioLineProcess: one lifecycle task owns
spawning, greeting verification, and retirement of the child process, and one
asyncio.Lock serializes NDJSON exchanges on stdin/stdout. Missing/non-runnable
binaries or mismatched greetings are refused permanently without retry loops.
"""
from __future__ import annotations

import asyncio
from collections.abc import Callable
from enum import StrEnum
import json
import logging
from typing import TypeVar

from stdio_decider import ExchangeFailure, StdioLineProcess

LOG = logging.getLogger("radio.recording")
AnswerT = TypeVar("AnswerT")

REFERENCE_KEYS: tuple[str, ...] = ("source", "artist", "title", "channel", "duration_s", "isrc")
CANDIDATE_KEYS: tuple[str, ...] = (
    "id", "artist", "title", "raw_title", "channel", "duration_s", "isrc", "playable",
)
UPLOAD_KEYS: tuple[str, ...] = ("title", "uploader")
_PLAN_KEYS: frozenset[str] = frozenset({
    "effective_artist", "effective_title", "channel_alias", "swapped_credit", "queries", "us_bridge_query",
})
_MATCH_KEYS: frozenset[str] = frozenset({
    "id", "tier", "rank", "duration_delta_s", "artist_evidence", "title_evidence", "isrc",
})


class Op(StrEnum):
    PLAN = "plan"
    SELECT = "select"
    PAIR = "pair"
    SPLIT = "split"


class Source(StrEnum):
    APPLE_MUSIC = "apple_music"
    SPOTIFY = "spotify"
    YOUTUBE = "youtube"
    SOUNDCLOUD = "soundcloud"
    LOCAL = "local"
    VAULT = "vault"


class Tier(StrEnum):
    TIER_ISRC = "tier_isrc"
    TIER_1 = "tier_1"
    TIER_SWAPPED = "tier_swapped"
    TIER_2 = "tier_2"


class ArtistEvidence(StrEnum):
    PRIMARY_ARTIST = "primary_artist"
    CROSS_SCRIPT_CHANNEL_ALIAS = "cross_script_channel_alias"
    SWAPPED_YOUTUBE_CREDIT = "swapped_youtube_credit"


class TitleEvidence(StrEnum):
    ISRC_VERIFIED = "isrc_verified"
    EXACT_NORMALIZED = "exact_normalized"
    CORE_TITLE = "core_title"
    BILINGUAL_INNER = "bilingual_inner"
    EXTENDED_TAIL_EXACT = "extended_tail_exact"
    EXTENDED_TAIL_EDITION_CORE = "extended_tail_edition_core"


class Rejection(StrEnum):
    DERIVATIVE_ONLY_REFERENCE = "derivative_only_reference"
    UNMEASURED_REFERENCE_DURATION = "unmeasured_reference_duration"
    EXCLUDED_CANDIDATE = "excluded_candidate"
    NOT_PLAYABLE = "not_playable"
    UNMEASURED_CANDIDATE_DURATION = "unmeasured_candidate_duration"
    ISRC_MISMATCH = "isrc_mismatch"
    DURATION_EXCEEDED = "duration_exceeded"
    EDITION_INCOMPATIBLE = "edition_incompatible"
    ARTIST_MISMATCH = "artist_mismatch"
    TITLE_MISMATCH = "title_mismatch"


class Pair(StrEnum):
    """Which of two services' recordings stay for one track."""

    BOTH = "both"
    FIRST = "first"
    SECOND = "second"


_TIER_VALUES = frozenset(m.value for m in Tier)
_ARTIST_EVIDENCE_VALUES = frozenset(m.value for m in ArtistEvidence)
_TITLE_EVIDENCE_VALUES = frozenset(m.value for m in TitleEvidence)
_REJECTION_VALUES = frozenset(m.value for m in Rejection)


def names() -> dict[str, list[str]]:
    return {
        "op": [m.value for m in Op],
        "reference": list(REFERENCE_KEYS),
        "candidate": list(CANDIDATE_KEYS),
        "upload": list(UPLOAD_KEYS),
        "source": [m.value for m in Source],
        "tier": [m.value for m in Tier],
        "artist_evidence": [m.value for m in ArtistEvidence],
        "title_evidence": [m.value for m in TitleEvidence],
        "rejection": [m.value for m in Rejection],
        "pair": [m.value for m in Pair],
    }


def names_line() -> str:
    return json.dumps({"names": names()}, separators=(",", ":"), allow_nan=False)


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    for _, value in pairs:
        if isinstance(value, str):
            value.encode("utf-8")
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("repeated key")
    return obj


def _invalid_number(value: str) -> None:
    raise ValueError(value)


def _parse_json_object(line: str) -> dict[str, object] | None:
    if not isinstance(line, str) or not line.strip():
        return None
    try:
        parsed = json.loads(line, object_pairs_hook=_unique, parse_constant=_invalid_number)
    except (ValueError, UnicodeEncodeError, RecursionError):
        return None
    return parsed if isinstance(parsed, dict) else None


def same_names(line: str) -> bool:
    parsed = _parse_json_object(line)
    if parsed is None or set(parsed) != {"names"}:
        return False
    return parsed["names"] == names()


def _is_int(value: object) -> bool:
    return type(value) is int


def _is_opt_str(value: object) -> bool:
    return value is None or isinstance(value, str)


def _decode_match(obj: object) -> dict | None:
    if not isinstance(obj, dict) or set(obj) != _MATCH_KEYS:
        return None
    if not isinstance(obj["id"], str):
        return None
    if not isinstance(obj["tier"], str) or obj["tier"] not in _TIER_VALUES:
        return None
    if not _is_int(obj["rank"]):
        return None
    if not _is_int(obj["duration_delta_s"]):
        return None
    if not isinstance(obj["artist_evidence"], str) or obj["artist_evidence"] not in _ARTIST_EVIDENCE_VALUES:
        return None
    if not isinstance(obj["title_evidence"], str) or obj["title_evidence"] not in _TITLE_EVIDENCE_VALUES:
        return None
    if not _is_opt_str(obj["isrc"]):
        return None
    return dict(obj)


def decode_plan_response(line: str) -> dict | None:
    parsed = _parse_json_object(line)
    if parsed is None:
        return None
    if set(parsed) == {"rejected"}:
        reason = parsed["rejected"]
        if isinstance(reason, str) and reason in _REJECTION_VALUES:
            return {"rejected": reason}
        return None
    if set(parsed) == {"error"}:
        LOG.warning("masc-radio-recording refused plan request.")
        return None
    if set(parsed) != {"plan"}:
        return None
    plan = parsed["plan"]
    if not isinstance(plan, dict) or set(plan) != _PLAN_KEYS:
        return None
    if not (isinstance(plan["effective_artist"], str) and isinstance(plan["effective_title"], str)):
        return None
    if not (_is_opt_str(plan["channel_alias"]) and _is_opt_str(plan["us_bridge_query"])):
        return None
    swapped = plan["swapped_credit"]
    if swapped is not None:
        if not (isinstance(swapped, list) and len(swapped) == 2 and all(isinstance(x, str) for x in swapped)):
            return None
    queries = plan["queries"]
    if not (isinstance(queries, list) and all(isinstance(q, str) for q in queries)):
        return None
    return {"plan": {
        "effective_artist": plan["effective_artist"],
        "effective_title": plan["effective_title"],
        "channel_alias": plan["channel_alias"],
        "swapped_credit": list(swapped) if swapped is not None else None,
        "queries": list(queries),
        "us_bridge_query": plan["us_bridge_query"],
    }}


def decode_select_response(line: str) -> dict | None:
    parsed = _parse_json_object(line)
    if parsed is None:
        return None
    if set(parsed) == {"error"}:
        LOG.warning("masc-radio-recording refused select request.")
        return None
    if set(parsed) != {"winner", "evaluations"}:
        return None
    raw_winner = parsed["winner"]
    winner = None if raw_winner is None else _decode_match(raw_winner)
    if raw_winner is not None and winner is None:
        return None
    raw_evals = parsed["evaluations"]
    if not isinstance(raw_evals, list):
        return None
    evaluations: list[dict] = []
    for item in raw_evals:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str):
            return None
        keys = set(item)
        if keys == {"id", "accepted"}:
            accepted = _decode_match(item["accepted"])
            if accepted is None:
                return None
            evaluations.append({"id": item["id"], "accepted": accepted})
        elif keys == {"id", "rejected"}:
            reason = item["rejected"]
            if not (isinstance(reason, str) and reason in _REJECTION_VALUES):
                return None
            evaluations.append({"id": item["id"], "rejected": reason})
        else:
            return None
    return {"winner": winner, "evaluations": evaluations}


def decode_pair_response(line: str) -> Pair | None:
    parsed = _parse_json_object(line)
    if parsed is None:
        return None
    if set(parsed) == {"error"}:
        LOG.warning("masc-radio-recording refused pair request.")
        return None
    if set(parsed) != {"pair"}:
        return None
    return next((choice for choice in Pair if choice.value == parsed["pair"]), None)


def decode_split_response(line: str) -> list[tuple[str, str]] | None:
    parsed = _parse_json_object(line)
    if parsed is None:
        return None
    if set(parsed) == {"error"}:
        LOG.warning("masc-radio-recording refused split request.")
        return None
    splits = parsed["splits"] if set(parsed) == {"splits"} else None
    if not isinstance(splits, list):
        return None
    credits: list[tuple[str, str]] = []
    for split in splits:
        if not isinstance(split, dict) or set(split) != {"artist", "title"}:
            return None
        artist, title = split["artist"], split["title"]
        if not (isinstance(artist, str) and isinstance(title, str)):
            return None
        credits.append((artist, title))
    return credits


def _reference_wire(reference: dict) -> dict[str, object]:
    return {
        "source": reference["source"],
        "artist": reference["artist"],
        "title": reference["title"],
        "channel": reference.get("channel"),
        "duration_s": reference["duration_s"],
        "isrc": reference.get("isrc"),
    }


def _candidate_wire(candidate: dict) -> dict[str, object]:
    return {
        "id": candidate["id"],
        "artist": candidate["artist"],
        "title": candidate["title"],
        "raw_title": candidate.get("raw_title"),
        "channel": candidate.get("channel"),
        "duration_s": candidate["duration_s"],
        "isrc": candidate.get("isrc"),
        "playable": bool(candidate["playable"]),
    }


class RecordingDecider(StdioLineProcess[str]):
    def __init__(
        self,
        program: str,
        *,
        greeting_timeout: float = 2.0,
        call_timeout: float = 5.0,  # A busy computer can be late. Every caller waits seconds for the web too.
    ) -> None:
        super().__init__(
            program,
            name="masc-radio-recording",
            logger=LOG,
            greeting_timeout=greeting_timeout,
            same_names=same_names,
            not_runnable="not_runnable",
            other_names="other_names",
        )
        self.call_timeout = call_timeout

    async def plan(self, reference: dict) -> dict | None:
        payload = {"op": Op.PLAN.value, "reference": _reference_wire(reference)}
        return await self._ask(payload, decode_plan_response)

    async def select(
        self,
        reference: dict,
        candidates: list[dict],
        *,
        excluded_ids: list[str] | tuple[str, ...] = (),
        preferred_isrc: str | None = None,
    ) -> dict | None:
        payload = {
            "op": Op.SELECT.value,
            "reference": _reference_wire(reference),
            "excluded_ids": list(excluded_ids),
            "preferred_isrc": preferred_isrc,
            "candidates": [_candidate_wire(c) for c in candidates],
        }
        return await self._ask(payload, decode_select_response)

    async def pair(self, duration_s: int, first: dict, second: dict) -> Pair | None:
        payload = {
            "op": Op.PAIR.value,
            "duration_s": duration_s,
            "first": _candidate_wire(first),
            "second": _candidate_wire(second),
        }
        return await self._ask(payload, decode_pair_response)

    async def split(self, uploads: list[tuple[str, str]]) -> list[tuple[str, str]] | None:
        """The artist and the song of each upload, which is given as its title and its uploader."""
        payload = {
            "op": Op.SPLIT.value,
            "uploads": [{"title": title, "uploader": uploader} for title, uploader in uploads],
        }
        credits = await self._ask(payload, decode_split_response)
        return credits if credits is not None and len(credits) == len(uploads) else None

    async def _ask(self, payload: dict[str, object], decode: Callable[[str], AnswerT | None]) -> AnswerT | None:
        if self._closed or self._refused is not None:
            return None
        try:
            wire_line = json.dumps(payload, separators=(",", ":"), allow_nan=False)
        except (TypeError, ValueError):
            return None
        loop = asyncio.get_running_loop()
        # Anchor one total deadline that covers any pending startup/replacement plus
        # the serialized pipe exchange under the lock (eliminating start->lock TOCTOU).
        needs_start = (
            self._process is None
            or (self._transition is not None and not self._transition.done())
        )
        budget = self.call_timeout + (self.greeting_timeout if needs_start else 0.0)
        deadline = loop.time() + budget
        reply = await self.request_until(wire_line, deadline)
        if isinstance(reply, ExchangeFailure):
            return None
        try:
            text = reply.decode("utf-8")
        except UnicodeDecodeError:
            LOG.warning("masc-radio-recording returned invalid UTF-8.")
            return None
        return decode(text)
