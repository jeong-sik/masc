"""Ask a local model which song fits the chapter just read (RFC #60115 §4).

The model sees the book, the chapter's text and the candidates as `s0`, `s1`, …
with artist, title and tags. It never sees a track ID. One function judges
every reply: only a number from the list it was sent becomes a pick. The
model's reason is kept for the operator and never broadcast (§4.4).

The request turns off Ollama's context shift. With it on, Ollama keeps the
first few tokens and the end of a prompt longer than the window, and the
model answers without the instruction or most of the chapter. With it off,
such a prompt is refused, so an answer always read the whole prompt.
"""
from __future__ import annotations

import asyncio
from collections.abc import Collection, Iterable, Sequence
from dataclasses import dataclass
from enum import StrEnum
import json
import time
from typing import Final, Literal

from models import ReadingSongModel
from reading_clock import song_credits
from readings import Book

# Ollama's options for the pick (RFC §4.3): a steady answer, not a creative one.
TEMPERATURE = 0.2
# Tags past the first few repeat what the title already says.
CANDIDATE_TAGS = 5
# The reason is only recorded. Keep a runaway answer from filling the record.
WHY_MAX_CHARS = 200
# A reply is one short JSON object inside Ollama's envelope.
MAX_REPLY_BYTES = 1 << 20
HTTP_OK = 200


class Miss(StrEnum):
    """Why the model's reply gave no song (RFC §4.6 `model_outcome`, other than `picked`)."""
    OUT_OF_LIST = "out_of_list"
    BAD_JSON = "bad_json"
    # The server answered 4xx: a prompt longer than the window, a model it does
    # not have, or an option the model does not take. `status` tells which.
    REFUSED = "refused"
    TIMEOUT = "timeout"
    # No connection, or the server answered 5xx.
    UNAVAILABLE = "unavailable"


PICKED: Final = "picked"


@dataclass(frozen=True, slots=True)
class Candidate:
    label: str
    track_id: str
    artist: str
    title: str
    tags: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class Picked:
    song: Candidate
    why: str | None
    # Ollama's prompt_eval_count, when the reply carried one.
    prompt_tokens: int | None
    latency_ms: int


@dataclass(frozen=True, slots=True)
class Missed:
    miss: Miss
    why: str | None
    prompt_tokens: int | None
    # The HTTP status of a reply that was not 200.
    status: int | None
    latency_ms: int


type Answer = Picked | Missed


def outcome(answer: Answer) -> Literal["picked"] | Miss:
    """The `model_outcome` the record keeps for this answer."""
    return PICKED if isinstance(answer, Picked) else answer.miss


def _tags(track: dict) -> tuple[str, ...]:
    try:
        raw = json.loads(track.get("tags_json") or "[]")
    except (ValueError, RecursionError):
        return ()
    if not isinstance(raw, list):
        return ()
    return tuple(t.strip() for t in raw if isinstance(t, str) and t.strip())[:CANDIDATE_TAGS]


def candidates(tracks: Iterable[dict], excluded: Collection[str]) -> tuple[Candidate, ...]:
    """The songs the station could introduce, numbered in the order given.

    A song is left out when it is excluded or its names cannot be spoken in the
    station's introduction, the same test the station applies before recording it.
    """
    result: list[Candidate] = []
    for track in tracks:
        if track["id"] in excluded or song_credits(track) is None:
            continue
        result.append(Candidate(f"s{len(result)}", track["id"], track["artist"], track["title"], _tags(track)))
    return tuple(result)


def chapter_text(book: Book, index: int) -> str:
    """The text of the chapter at `index`, one piece per line."""
    return "\n".join(p.text for p in book.chapter_pieces(index))


def prompt(title: str, author: str, chapter: str, songs: Sequence[Candidate]) -> str:
    lines = "\n".join(f"{c.label} | {c.artist} | {c.title} | {', '.join(c.tags)}" for c in songs)
    return (
        "라디오 낭독 프로그램입니다. 방금 아래 장을 읽었습니다. "
        "이 장의 장면·분위기·계절·감정과 가장 잘 어울리는 노래 한 곡을 후보에서 고르세요.\n"
        '답은 JSON 하나만: {"pick": "<후보 번호>", "why": "<이 장과 어울리는 이유, 한국어 한 문장, 40자 이내>"}\n\n'
        f"[책] {author} 「{title}」\n"
        f"[이번 장]\n{chapter}\n\n"
        f"[후보: 번호 | 가수 | 제목 | 태그]\n{lines}\n"
    )


def request_body(model: ReadingSongModel, text: str) -> dict:
    return {
        "model": model.model, "prompt": text, "stream": False, "format": "json", "think": False,
        "shift": False, "options": {"temperature": TEMPERATURE, "num_ctx": model.context_tokens},
    }


def judge(reply: bytes, songs: Sequence[Candidate], latency_ms: int) -> Answer:
    """The one judgement of a 200 reply. Only a number from `songs` becomes a pick."""
    try:
        envelope = json.loads(reply)
    except (ValueError, RecursionError):
        return Missed(Miss.BAD_JSON, None, None, None, latency_ms)
    if not isinstance(envelope, dict):
        return Missed(Miss.BAD_JSON, None, None, None, latency_ms)
    count = envelope.get("prompt_eval_count")
    tokens = count if type(count) is int and count >= 0 else None
    try:
        answer = json.loads(envelope["response"])
    except (KeyError, TypeError, ValueError, RecursionError):
        return Missed(Miss.BAD_JSON, None, tokens, None, latency_ms)
    if not isinstance(answer, dict) or not isinstance(answer.get("pick"), str):
        return Missed(Miss.BAD_JSON, None, tokens, None, latency_ms)
    why = answer.get("why")
    why = (" ".join(why.split())[:WHY_MAX_CHARS] or None) if isinstance(why, str) else None
    song = next((c for c in songs if c.label == answer["pick"].strip()), None)
    if song is None:
        return Missed(Miss.OUT_OF_LIST, why, tokens, None, latency_ms)
    return Picked(song, why, tokens, latency_ms)


async def _post(url: str, body: dict) -> tuple[int, bytes | None]:
    """The reply's status and body. The body is None when it is larger than any answer asked for."""
    import aiohttp

    # The caller's deadline bounds the whole exchange.
    timeout = aiohttp.ClientTimeout(total=None)
    async with aiohttp.ClientSession(timeout=timeout, trust_env=False) as client:
        async with client.post(f"{url}/api/generate", json=body, allow_redirects=False) as resp:
            if resp.status != HTTP_OK:
                return resp.status, b""
            raw = bytearray()
            async for part in resp.content.iter_chunked(16384):
                raw.extend(part)
                if len(raw) > MAX_REPLY_BYTES:
                    return resp.status, None
            return resp.status, bytes(raw)


async def ask(model: ReadingSongModel, text: str, songs: Sequence[Candidate], *, timeout: float) -> Answer:
    """Ask once. Waits at most `timeout` seconds; nothing here retries."""
    import aiohttp

    started = time.monotonic()

    def elapsed() -> int:
        return round((time.monotonic() - started) * 1000)

    try:
        async with asyncio.timeout(timeout):
            status, reply = await _post(model.url, request_body(model, text))
    except TimeoutError:
        return Missed(Miss.TIMEOUT, None, None, None, elapsed())
    except (aiohttp.ClientError, OSError):
        return Missed(Miss.UNAVAILABLE, None, None, None, elapsed())
    if status == HTTP_OK:
        if reply is None:
            return Missed(Miss.BAD_JSON, None, None, None, elapsed())
        return judge(reply, songs, elapsed())
    # A redirect is not followed: the address names the model server itself.
    miss = Miss.REFUSED if 400 <= status < 500 else Miss.UNAVAILABLE
    return Missed(miss, None, None, status, elapsed())
