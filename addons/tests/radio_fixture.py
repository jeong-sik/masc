"""A three-channel station, a voice engine that records its calls, and times on the station clock."""

from __future__ import annotations

import asyncio
from contextlib import contextmanager
from datetime import datetime
import hashlib
import json
import os
import secrets
import shutil
import subprocess
from pathlib import Path
import sys
import time
from unittest.mock import AsyncMock, patch
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
ADDONS = TESTS_DIR.parent
RADIO_DIR = ADDONS / "radio"
for p in (TESTS_DIR, ADDONS, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from voice import SpeechTiming, VoiceSynthesizer


LOCAL_MASTER = "local:" + "a" * 64
APPLE_SONG = "apple:112244"
RECORDINGS = (
    f'\n[[recordings]]\ntracks = ["{APPLE_SONG}", "{LOCAL_MASTER}", "ABCDEFGHIJK"]\n'
    f'[recordings.local_sha256]\n"{LOCAL_MASTER}" = "{hashlib.sha256(b"local-audio").hexdigest()}"\n'
)


def seed_request(store, *, listener_name, query_text, channel="main", note="", track_id=None,
                 now=None, submission_id=None):
    """Prepare an existing letter for a playout test, without posting a signal."""
    from models import RequestStatus, identity

    stamp = time.time() if now is None else now
    request = (secrets.token_hex(32) if submission_id is None
               else identity("radio-request-submission-v1", submission_id))
    store.db.execute(
        """INSERT INTO listener_requests(
            id, channel, listener_name, query_text, note, track_id, status, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
        (request, channel, listener_name, query_text, note, track_id, RequestStatus.PENDING.value, stamp, stamp),
    )
    row = store.get_listener_request(request)
    if row is None:
        raise AssertionError("Seeded listener request missing")
    return row


async def submit_request(air, *, channel, listener_name, query_text):
    """Exercise a real submission and read its committed request for delivery tests."""
    status, reply, ready = await air.audience.submit(
        {"channel": channel, "listener": listener_name, "query": query_text}, air.wired_outputs,
    )
    if status != 201 or not ready:
        raise AssertionError("Expected a new listener request with a signal")
    air.store.notify_signal_listeners()
    row = air.store.get_listener_request(reply["request_id"])
    if row is None:
        raise AssertionError("Submitted listener request missing")
    return row


def _observed_edition(key, raw):
    """Give saved RSS to the installed reader, without a network request."""
    from fed_program import read_bulletin

    return read_bulletin(["masc-addon-worker", "radio-news", "--observe", key], raw, timeout=10)[key]


def observed_preview(raw, title, url, feed_id):
    """Exercise the installed reader with supplied bytes and no publisher network."""
    from fed_program import read_bulletin
    from news_wire import _preview_frame

    return read_bulletin(["masc-addon-worker", "radio-news", "--observe-article", feed_id],
                         _preview_frame(url, title) + raw, timeout=10)


def article_summary(raw, title, url, feed_id):
    from news_wire import _preview

    return _preview(observed_preview(raw, title, url, feed_id)).summary


async def read_summary(item):
    from news_wire import read_preview

    return (await read_preview(item, program="masc-addon-worker")).summary


@contextmanager
def publisher_page(*, return_value=None, side_effect=None):
    if return_value is None and side_effect is None:
        side_effect = AssertionError("Unexpected publisher request")
    fetch = AsyncMock(return_value=return_value, side_effect=side_effect)

    async def observe(program, key, url, title):
        raw = await fetch(url)
        return await asyncio.to_thread(observed_preview, raw, title, url, key)

    with patch("news_wire._fetch_preview", new=observe):
        yield fetch


def parse_feed(key, raw, now, *, include_inactive=False):
    from news_wire import _edition

    items = _edition(key, _observed_edition(key, raw))
    return [row for row in items if include_inactive or row["published_at"] <= now < row["expires_at"]]


async def refresh_news(air, home, fetch):
    """Control fetch completion order independently for each station refresh."""
    import news_wire

    async def one(key):
        try:
            raw = await fetch(key)
        except (OSError, ValueError, TimeoutError):
            return key, None
        return key, await asyncio.to_thread(_observed_edition, key, raw)

    async def read(program, requested):
        return dict(await asyncio.gather(*(one(key) for key in requested)))

    await news_wire.refresh_news(air, home, read=read)


def attach_station_host(test, worker):
    """Give the real host exchange the clock of this test's playout engine."""
    from worker import StationHost

    class ScheduledHost(StationHost):
        async def _exchange(self, frame):
            return await super()._exchange([
                "at", worker.air.clock(), str(worker.config.station_path), worker.max_reply_bytes, frame,
            ])

    host = ScheduledHost("radio-store-driver", worker.store.state_dir, worker.config.data_dir, worker.max_reply_bytes)
    host._arguments = ("--station-host", str(worker.store.state_dir))
    worker.station_host = host
    test.addAsyncCleanup(host.close)


@contextmanager
def discovery_replies(replies):
    """Put a scripted transport behind the actual reader, recording every requested address."""
    import web

    asked = []
    create = web._discovery_reader

    def reader(_program, state):
        child = create("radio-store-driver", state)
        child._arguments = ("--discover", str(state))
        exchange = child.request_until

        async def request(line, deadline):
            observation = await exchange(json.dumps([replies, line]), deadline)
            if not isinstance(observation, bytes):
                raise AssertionError(f"Discovery fixture failed: {observation}")
            frame, outgoing = json.loads(observation)
            asked.extend(outgoing)
            return (json.dumps(frame) + "\n").encode()

        child.request_until = request
        return child

    with patch.object(web, "_discovery_reader", reader):
        yield asked


def publication_companion(folder: Path) -> str:
    """Exercise the planner of this build. Mutating a test copy must never touch PATH."""
    program = shutil.which("masc-addon-worker")
    if program is None:
        raise RuntimeError("The station publisher tests need this build's masc-addon-worker on PATH")
    copy = folder / "fixture-addon-worker"
    if not copy.exists():
        shutil.copyfile(program, copy)
        copy.chmod(0o700)
    return str(copy)


def station_plan(station: str, *, program: str | Path = "masc-addon-worker", policy: str | None = None, **fields) -> dict:
    request = {"action": "wiring", "installation": "radio", "station": station,
               "policy": (RADIO_DIR / "patchbay.toml").read_text() if policy is None else policy,
               **fields}
    result = subprocess.run([program, "radio-patchbay", "--plan"],
                            input=json.dumps(request), capture_output=True, text=True, timeout=10)
    if result.returncode:
        raise ValueError(result.stderr)
    return json.loads(result.stdout)


MULTI_CHANNEL_TOML = """
[station]
name = "Test Network FM"
motto = "Two signals, one engine"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"
pre_break_seconds = 120
idle_spot_delay_seconds = 10
max_consecutive_spots = 2

[participants]
hosts = ["host-a", "host-b"]
panelists = ["host-b", "guest-c"]

[participants.credits]
host-a = "Host Alpha"
host-b = "Host Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Channel One"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "All-Day Main"
  host = "host-a"
  concept = "Eclectic music"
  panelists = ["host-b", "guest-c"]

[[channels]]
id = "cinema"
name = "Cinema Wave"
frequency = "FM 98.5"

  [[channels.shows]]
  start_hour = 16
  end_hour = 18
  title = "Afternoon Cinema"
  host = "host-b"
  concept = "Film scores"
  panelists = ["guest-c"]
"""


class FakeVoice(VoiceSynthesizer):
    def __init__(self, audio_dir: Path, *, on_before_finish=None):
        super().__init__(audio_dir)
        self.ffmpeg = "test-encoder"
        self.calls: list[tuple[str, str]] = []
        self.timings: list[SpeechTiming] = []
        self.on_before_finish = on_before_finish

    async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko", eligible=None,
                         timing: SpeechTiming = SpeechTiming.NORMAL) -> tuple[str | None, float]:
        if eligible is not None and not eligible():
            return None, 0.0
        self.calls.append((speaker, words))
        self.timings.append(timing)
        fname = f"fake_{len(self.calls)}_{os.urandom(4).hex()}.mp3"
        p = self.audio_dir / fname
        p.write_bytes(b"ID3FAKEAUDIO")
        os.chmod(p, 0o600)
        if self.on_before_finish is not None:
            self.on_before_finish()
        return fname, 6.0


def _kst_ts(hour: int, minute: int = 10) -> float:
    return datetime(2026, 6, 15, hour, minute, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
