"""One masc-radio-recording process, asked one JSON line at a time.

Mirrors addons/radio/clock_decider.py: one lifecycle task owns spawning,
greeting verification, and retirement of the child process. One asyncio.Lock
serializes NDJSON exchanges on stdin/stdout because lines carry no request IDs.
An interrupted or timed-out exchange retires its child before another call can
reuse the pipe. Missing/non-runnable binaries or mismatched greetings are
refused permanently without retry loops.
"""
from __future__ import annotations

import asyncio
import contextlib
from enum import StrEnum
import errno
import json
import logging

LOG = logging.getLogger("radio.recording")

REFERENCE_KEYS: tuple[str, ...] = ("source", "artist", "title", "channel", "duration_s", "isrc")
CANDIDATE_KEYS: tuple[str, ...] = ("id", "artist", "title", "duration_s", "isrc", "playable")
_PLAN_KEYS: frozenset[str] = frozenset({
    "effective_artist", "effective_title", "channel_alias", "swapped_credit", "queries", "us_bridge_query",
})
_MATCH_KEYS: frozenset[str] = frozenset({
    "id", "tier", "rank", "duration_delta_s", "artist_evidence", "title_evidence", "isrc",
})


class Op(StrEnum):
    PLAN = "plan"
    SELECT = "select"


class Source(StrEnum):
    APPLE_MUSIC = "apple_music"
    SPOTIFY = "spotify"
    YOUTUBE = "youtube"
    SOUNDCLOUD = "soundcloud"
    LOCAL = "local"
    VAULT = "vault"


class Edition(StrEnum):
    LIVE = "live"
    UNPLUGGED = "unplugged"
    COVER = "cover"
    KARAOKE = "karaoke"
    REMIX = "remix"
    ACOUSTIC = "acoustic"
    INSTRUMENTAL = "instrumental"
    TEMPO_SHIFTED = "tempo_shifted"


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


_TIER_VALUES = frozenset(m.value for m in Tier)
_ARTIST_EVIDENCE_VALUES = frozenset(m.value for m in ArtistEvidence)
_TITLE_EVIDENCE_VALUES = frozenset(m.value for m in TitleEvidence)
_REJECTION_VALUES = frozenset(m.value for m in Rejection)


def names() -> dict[str, list[str]]:
    return {
        "op": [m.value for m in Op],
        "reference": list(REFERENCE_KEYS),
        "candidate": list(CANDIDATE_KEYS),
        "source": [m.value for m in Source],
        "edition": [m.value for m in Edition],
        "tier": [m.value for m in Tier],
        "artist_evidence": [m.value for m in ArtistEvidence],
        "title_evidence": [m.value for m in TitleEvidence],
        "rejection": [m.value for m in Rejection],
    }


def names_line() -> str:
    return json.dumps({"names": names()}, separators=(",", ":"))


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    for _, value in pairs:
        if isinstance(value, str):
            value.encode("utf-8")
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("repeated key")
    return obj


def _parse_json_object(line: str) -> dict[str, object] | None:
    if not isinstance(line, str) or not line.strip():
        return None
    try:
        parsed = json.loads(line, object_pairs_hook=_unique)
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
        "duration_s": candidate["duration_s"],
        "isrc": candidate.get("isrc"),
        "playable": bool(candidate["playable"]),
    }


class RecordingDecider:
    def __init__(
        self,
        program: str,
        *,
        greeting_timeout: float = 2.0,
        call_timeout: float = 0.5,
    ) -> None:
        self.program = program
        self.greeting_timeout = greeting_timeout
        self.call_timeout = call_timeout
        self._process: asyncio.subprocess.Process | None = None
        self._transition: asyncio.Task[None] | None = None
        self._closed = False
        self._lock = asyncio.Lock()
        self._refused: str | None = None

    @property
    def refused(self) -> str | None:
        return self._refused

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

    async def _ask(self, payload: dict[str, object], decode) -> dict | None:
        if self._closed or self._refused is not None:
            return None
        try:
            wire_line = json.dumps(payload, separators=(",", ":"))
        except (TypeError, ValueError):
            return None
        if not await self.start():
            return None
        loop = asyncio.get_running_loop()
        deadline = loop.time() + self.call_timeout
        try:
            async with asyncio.timeout_at(deadline):
                async with self._lock:
                    if self._closed or self._refused is not None:
                        return None
                    if loop.time() >= deadline:
                        return None
                    process = self._process
                    if process is None:
                        return None
                    try:
                        raw = await _exchange(process, wire_line)
                    except asyncio.CancelledError:
                        # No request IDs on the pipe: retire before another waiter can read a stale reply.
                        self._replace(process)
                        raise
                    except (OSError, ValueError):
                        raw = b""
                    if not raw.endswith(b"\n"):
                        LOG.warning("masc-radio-recording stopped answering. Starting it again.")
                        self._replace(process)
                        return None
                    if loop.time() >= deadline:
                        return None
                    try:
                        text = raw.decode("utf-8")
                    except UnicodeDecodeError:
                        LOG.warning("masc-radio-recording returned invalid UTF-8.")
                        return None
                    return decode(text)
        except TimeoutError:
            LOG.warning("Radio recording decider deadline expired while waiting for a reply.")
            return None

    def _ensure_start(self) -> asyncio.Task[None] | None:
        pending = self._transition
        if pending is not None and not pending.done():
            return pending
        if self._closed or self._refused is not None or self._process is not None:
            return None
        self._transition = asyncio.create_task(self._launch())
        return self._transition

    async def start(self) -> bool:
        """Join any in-progress start without letting one waiter cancel another."""
        if self._closed or self._refused is not None:
            return False
        pending = self._ensure_start()
        if pending is not None:
            await asyncio.shield(pending)
        return not self._closed and self._refused is None and self._process is not None

    def _replace(self, process: asyncio.subprocess.Process) -> None:
        self._process = None
        self._transition = asyncio.create_task(self._launch(previous=process))

    async def _launch(self, *, previous: asyncio.subprocess.Process | None = None) -> None:
        if previous is not None:
            await _end(previous)
        if self._closed:
            return
        try:
            process = await asyncio.create_subprocess_exec(
                self.program, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE
            )
        except OSError as exc:
            if exc.errno in (errno.ENOENT, errno.ENOTDIR, errno.EISDIR, errno.ENOEXEC, errno.EACCES, errno.EPERM):
                self._refused = "not_runnable"
            LOG.error("masc-radio-recording cannot run (%s).", type(exc).__name__)
            return
        self._process = process
        ready = False
        try:
            if self._closed:
                return
            assert process.stdout is not None
            try:
                async with asyncio.timeout(self.greeting_timeout):
                    first = await process.stdout.readline()
            except TimeoutError:
                LOG.warning("masc-radio-recording timed out naming its keys. A later question can retry.")
                return
            except OSError as exc:
                LOG.warning("masc-radio-recording greeting failed (%s). A later question can retry.", type(exc).__name__)
                return
            except ValueError:
                first = b""
            if self._closed:
                return
            if not first.endswith(b"\n"):
                LOG.error("masc-radio-recording did not supply a complete greeting.")
                self._refused = "not_runnable"
            else:
                try:
                    greeting = first.decode("utf-8")
                except UnicodeDecodeError:
                    LOG.error("masc-radio-recording greeting is not valid UTF-8.")
                    self._refused = "other_names"
                else:
                    if not same_names(greeting):
                        LOG.error("masc-radio-recording names other keys or values than this worker.")
                        self._refused = "other_names"
                    else:
                        ready = True
        finally:
            if not ready:
                self._process = None
                await _end(process)

    async def close(self) -> None:
        self._closed = True
        if self._process is not None:
            _kill(self._process)
        async with self._lock:
            if self._transition is not None:
                await asyncio.shield(self._transition)
            if self._process is not None:
                self._replace(self._process)
                assert self._transition is not None
                await asyncio.shield(self._transition)


async def _exchange(process: asyncio.subprocess.Process, line: str) -> bytes:
    assert process.stdin is not None and process.stdout is not None
    process.stdin.write((line + "\n").encode("utf-8"))
    await process.stdin.drain()
    return await process.stdout.readline()


def _kill(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        with contextlib.suppress(ProcessLookupError):
            process.kill()


async def _end(process: asyncio.subprocess.Process) -> None:
    _kill(process)
    try:
        await process.communicate()
    except OSError:
        await process.wait()
