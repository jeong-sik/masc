"""The local model names a song for the chapter just read (RFC #60115 §4.3, §4.6).

Only a number from the list the model was sent becomes a pick. A broken
reply, a refused request, a slow server and an unreachable one each have their
own outcome, and none of them becomes a pick.
"""
from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from aiohttp import web  # noqa: E402
from aiohttp.test_utils import TestServer  # noqa: E402

from models import ReadingSongModel, SegmentKind, StationConfig, TrackSource  # noqa: E402
from reading_song_model import (  # noqa: E402
    MAX_REPLY_BYTES, Answer, Candidate, Miss, Missed, Picked, ask, candidates, judge, prompt, request_body,
)
from store import RadioStore  # noqa: E402

DRY_RUN = ADDONS_DIR.parent / "scripts" / "radio-reading-song-dry-run.py"

KEYS = {
    "reading_song_model": "qwen3:8b",
    "reading_song_url": "http://127.0.0.1:11434",
    "reading_song_timeout_seconds": 240,
    "reading_song_context_tokens": 16384,
}
CONTEXT = 16384
SONGS = (
    Candidate("s0", "t-rain", "장범준", "소리 없는 비가 내린다", ("ballad",)),
    Candidate("s1", "t-perfect", "Lou Reed", "Perfect Day", ("rock", "1972")),
)


def station(**keys) -> StationConfig:
    return StationConfig._parse_station_doc({"station": {"name": "Test", **keys}})


def envelope(answer: object, *, tokens: int | None = 11564) -> bytes:
    body: dict = {"model": "qwen3:8b", "response": answer if isinstance(answer, str) else json.dumps(answer),
                  "done": True}
    if tokens is not None:
        body["prompt_eval_count"] = tokens
    return json.dumps(body).encode()


class ConfigTests(unittest.TestCase):
    def test_without_a_model_the_station_asks_no_one_and_keeps_its_identity(self):
        cfg = station()
        self.assertIsNone(cfg.reading_song)
        self.assertNotIn("reading_song", cfg._revision_fields())

    def test_the_four_keys_name_the_model_and_change_the_identity(self):
        cfg = station(**KEYS)
        self.assertEqual(cfg.reading_song, ReadingSongModel("qwen3:8b", "http://127.0.0.1:11434", 240, 16384))
        self.assertNotEqual(cfg.revision, station().revision)

    def test_a_partial_set_is_refused_rather_than_filled_in(self):
        for missing in KEYS:
            keys = {k: v for k, v in KEYS.items() if k != missing}
            with self.subTest(missing=missing), self.assertRaisesRegex(ValueError, missing):
                station(**keys)

    def test_the_server_address_is_a_bare_http_server(self):
        for url in ("ftp://127.0.0.1:11434", "http://127.0.0.1:11434/api/generate",
                    "http://user:secret@127.0.0.1:11434", "http://127.0.0.1:11434?x=1", "127.0.0.1:11434", 11434):
            with self.subTest(url=url), self.assertRaises(ValueError):
                station(**{**KEYS, "reading_song_url": url})
        # A port typo would otherwise read as a server that never answers.
        for url in ("http://127.0.0.1:99999", "http://127.0.0.1:abc", "http://127.0.0.1:0", "http://exa mple:1"):
            with self.subTest(url=url), self.assertRaisesRegex(ValueError, "reading_song_url"):
                station(**{**KEYS, "reading_song_url": url})
        with self.assertRaisesRegex(ValueError, "reading_song_model"):
            station(**{**KEYS, "reading_song_model": "qwen3\n8b"})
        self.assertEqual(station(**{**KEYS, "reading_song_url": "http://127.0.0.1:11434/"}).reading_song.url,
                         "http://127.0.0.1:11434")


class CandidateTests(unittest.TestCase):
    def test_excluded_and_unspeakable_songs_are_left_out_and_the_rest_numbered_in_order(self):
        tracks = [
            {"id": "a", "artist": "Artist A", "title": "Song A", "tags_json": json.dumps([f"t{i}" for i in range(9)])},
            {"id": "b", "artist": "Artist B", "title": "Song B", "tags_json": "[]"},
            {"id": "c", "artist": "Artist C", "title": "https://example.com/x", "tags_json": "[]"},
            {"id": "d", "artist": "Artist D", "title": "Song D", "tags_json": "not json"},
        ]
        result = candidates(tracks, {"b"})
        self.assertEqual([(c.label, c.track_id) for c in result], [("s0", "a"), ("s1", "d")])
        self.assertEqual(result[0].tags, ("t0", "t1", "t2", "t3", "t4"))
        self.assertEqual(result[1].tags, ())

    def test_the_prompt_numbers_songs_and_never_names_a_track_id(self):
        text = prompt("운수 좋은 날", "현진건", "새침하게 흐린 품이 눈이 올 듯하더니", SONGS)
        self.assertIn("s1 | Lou Reed | Perfect Day | rock, 1972", text)
        self.assertIn("현진건 「운수 좋은 날」", text)
        self.assertNotIn("t-perfect", text)

    def test_the_request_asks_for_one_json_answer_from_the_whole_prompt(self):
        # Without shift off, Ollama cuts a prompt longer than num_ctx to its first tokens and its end.
        body = request_body(ReadingSongModel("qwen3:8b", "http://h", 240, CONTEXT), "p")
        self.assertEqual(body, {"model": "qwen3:8b", "prompt": "p", "stream": False, "format": "json",
                                "think": False, "shift": False, "options": {"temperature": 0.2, "num_ctx": CONTEXT}})


class JudgeTests(unittest.TestCase):
    def test_a_number_from_the_list_is_the_pick_and_its_reason_is_kept(self):
        answer = judge(envelope({"pick": " s1 ", "why": "  달빛과\n밤의 분위기  "}), SONGS, 82000)
        self.assertEqual(answer, Picked(SONGS[1], "달빛과 밤의 분위기", 11564, 82000))

    def test_a_reason_is_cut_and_an_empty_one_dropped(self):
        long_why = judge(envelope({"pick": "s0", "why": "가" * 500}), SONGS, 1)
        blank_why = judge(envelope({"pick": "s0", "why": "  "}), SONGS, 1)
        assert isinstance(long_why, Picked) and isinstance(blank_why, Picked)
        self.assertEqual((len(long_why.why or ""), blank_why.why), (200, None))

    def test_a_number_outside_the_list_is_not_a_pick(self):
        for pick in ("s2", "t-perfect", "Perfect Day", ""):
            with self.subTest(pick=pick):
                answer = judge(envelope({"pick": pick, "why": "x"}), SONGS, 1)
                self.assertEqual(answer, Missed(Miss.OUT_OF_LIST, "x", 11564, None, 1))

    def test_a_reply_that_is_not_the_asked_json_is_bad_json(self):
        cases = {
            "envelope": b"<html>",
            "envelope list": b"[]",
            "no response": json.dumps({"prompt_eval_count": 10}).encode(),
            "response": envelope('{"pick": "s0"'),
            "response list": envelope([]),
            "pick number": envelope({"pick": 0}),
        }
        for name, reply in cases.items():
            with self.subTest(name):
                answer = judge(reply, SONGS, 1)
                self.assertIsInstance(answer, Missed)
                assert isinstance(answer, Missed)
                self.assertEqual(answer.miss, Miss.BAD_JSON)


type Handler = Callable[[web.Request], Awaitable[web.Response]]


async def serve(case: unittest.IsolatedAsyncioTestCase, handler: Handler) -> str:
    """A stand-in model server on a free local port."""
    app = web.Application()
    app.router.add_post("/api/generate", handler)
    server = TestServer(app, host="127.0.0.1")
    await server.start_server()
    case.addAsyncCleanup(server.close)
    return str(server.make_url("")).rstrip("/")


class AskTests(unittest.IsolatedAsyncioTestCase):
    async def serve(self, handler: Handler) -> str:
        return await serve(self, handler)

    def model(self, url: str) -> ReadingSongModel:
        return ReadingSongModel("qwen3:8b", url, 240, CONTEXT)

    async def test_the_server_reply_is_judged(self):
        seen: list[dict] = []

        async def handler(request: web.Request) -> web.Response:
            seen.append(await request.json())
            return web.Response(body=envelope({"pick": "s0", "why": "비"}), content_type="application/json")

        url = await self.serve(handler)
        answer = await ask(self.model(url), "the prompt", SONGS, timeout=5)
        assert isinstance(answer, Picked)
        self.assertEqual((answer.song, answer.why), (SONGS[0], "비"))
        self.assertEqual(seen, [request_body(self.model(url), "the prompt")])

    async def test_a_slow_server_times_out(self):
        async def handler(_request: web.Request) -> web.Response:
            await asyncio.sleep(5)
            return web.Response(body=envelope({"pick": "s0"}))

        url = await self.serve(handler)
        answer = await ask(self.model(url), "p", SONGS, timeout=0.2)
        assert isinstance(answer, Missed)
        self.assertEqual(answer.miss, Miss.TIMEOUT)
        self.assertLess(answer.latency_ms, 4000)

    async def status(self, code: int, body: bytes = b"{}") -> Missed:
        async def handler(_request: web.Request) -> web.Response:
            return web.Response(status=code, body=body)

        answer = await ask(self.model(await self.serve(handler)), "p", SONGS, timeout=5)
        assert isinstance(answer, Missed)
        return answer

    async def test_a_refusal_keeps_its_status_and_a_server_error_is_unavailable(self):
        # Ollama answers 400 to a prompt longer than the window once shift is off, and 404 to a model it lacks.
        for code, miss in ((400, Miss.REFUSED), (404, Miss.REFUSED), (500, Miss.UNAVAILABLE),
                           (503, Miss.UNAVAILABLE), (302, Miss.UNAVAILABLE)):
            with self.subTest(code=code):
                answer = await self.status(code, envelope({"pick": "s0"}))
                self.assertEqual((answer.miss, answer.status), (miss, code))

    async def test_a_closed_port_is_unavailable(self):
        answer = await ask(self.model("http://127.0.0.1:1"), "p", SONGS, timeout=5)
        assert isinstance(answer, Missed)
        self.assertEqual((answer.miss, answer.status), (Miss.UNAVAILABLE, None))

    async def test_a_reply_larger_than_any_answer_is_bad_json(self):
        answer = await self.status(200, b" " * (MAX_REPLY_BYTES + 1) + envelope({"pick": "s0"}))
        self.assertEqual((answer.miss, answer.status), (Miss.BAD_JSON, None))


def load_dry_run():
    spec = importlib.util.spec_from_file_location("radio_reading_song_dry_run", DRY_RUN)
    assert spec is not None and spec.loader is not None
    script = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(script)
    return script


def private(path: Path, data: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data)


def listed_songs(text: str) -> list[tuple[str, str]]:
    """(number, title) of every candidate in a prompt, in the order sent."""
    rows = text.split("[후보: 번호 | 가수 | 제목 | 태그]\n", 1)[1].splitlines()
    return [(cells[0], cells[2]) for cells in (row.split(" | ") for row in rows if row)]


def a_place(label: str) -> Callable[[str], str]:
    """A stand-in model that names the same place in every list."""
    return lambda _text: label


def a_song(*titles: str) -> Callable[[str], str]:
    """A stand-in model that names the first of `titles` it is offered."""
    def pick(text: str) -> str:
        offered = dict((title, label) for label, title in listed_songs(text))
        return next(offered[t] for t in titles if t in offered)
    return pick


class DryRunTests(unittest.IsolatedAsyncioTestCase):
    """The dry run asks for every chapter twice against a copy of the station (RFC #60115 §6).

    One book reads in two chapters, A-B and C-D. Presenter songs 0, 1 and 4
    aired this week, and so did song 3, another upload of song 0. In the
    station's order the list is 0, 3, 1, 4. Song 2 aired half an hour ago and
    the one-hour repeat rule holds it back.
    """

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.data = self.root / "data"
        (self.data / "readings").mkdir(mode=0o700, parents=True)
        self.lengths: dict[str, float] = {}
        now = time.time()
        store = RadioStore(self.root / "state")
        for n, ago in enumerate((7200, 5400, 1800)):
            self.aired(store, f"songaaaaaa{n}", now - ago)
        self.aired(store, "songaaaaaa3", now - 6000, title="Song songaaaaaa0 (Official Video)")
        self.aired(store, "songaaaaaa4", now - 4500)
        store.save_reading_measurements({})
        book = {
            "id": "unsu", "title": "Unsu", "author": "Hyeon Jin-geon", "author_died": 1943,
            "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
            "intro": self.recording("unsu intro", 1), "resume": self.recording("unsu resume", 4),
            "pieces": [self.recording(f"piece {text}", 60) for text in "ABCD"],
            "chapters": [{"start": start, "opening": self.recording(f"chapter {n}", 4)}
                         for n, start in enumerate((0, 2), 1)],
        }
        store.save_reading_measurements(self.lengths)
        store.close()
        private(self.data / "readings.json", json.dumps({"version": 2, "books": [book]}).encode())
        private(self.root / "station.toml", b'[station]\nname = "Test"\nsong_cooldown_hours = 1\n')
        self.db = (self.root / "state" / "radio.sqlite3").read_bytes()

    def aired(self, store: RadioStore, track: str, at: float, *, title: str | None = None):
        store.upsert_track(track_id=track, source=TrackSource.YOUTUBE, artist="Kim", title=title or f"Song {track}",
                           seconds=200, now=at)
        seg = store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=200.0, speaker="host-a",
                                    speaker_name="host-a", title=track, track_id=track,
                                    programme_key="earlier", now=at)
        self.assertIsNotNone(store.start_segment(seg["id"], at))
        store.finish_segment(seg["id"], now=at + 200)

    def recording(self, text: str, seconds: float) -> dict:
        data = b"ID3" + text.encode()
        digest = hashlib.sha256(data).hexdigest()
        private(self.data / "readings" / f"{digest}.mp3", data)
        self.lengths[f"reading-{digest}.mp3"] = float(seconds)
        return {"sha256": digest, "seconds": seconds, "text": text}

    async def dry_run(self, pick: Callable[[str], str]) -> tuple[int, list[dict], list[str]]:
        prompts: list[str] = []

        async def handler(request: web.Request) -> web.Response:
            text = (await request.json())["prompt"]
            prompts.append(text)
            return web.Response(body=envelope({"pick": pick(text), "why": "비"}), content_type="application/json")

        script = load_dry_run()
        args = script.argparse.Namespace(
            readings=self.data / "readings.json", state_dir=self.root / "state",
            station_config=self.root / "station.toml", channel="main", book=None, model="qwen3:8b",
            url=await serve(self, handler), timeout_seconds=30, context_tokens=CONTEXT, ffmpeg=None,
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = await script.run(args)
        return code, [json.loads(line) for line in out.getvalue().splitlines()], prompts

    async def test_a_model_that_reads_the_songs_names_the_same_song_in_both_orders(self):
        code, lines, prompts = await self.dry_run(a_song("Song songaaaaaa0", "Song songaaaaaa1"))
        self.assertEqual(code, 0)
        self.assertEqual([(line["chapter"], line["candidates"], line["agreed"], line["listed"]["pick"]["label"],
                           line["turned"]["pick"]["label"], line["listed"]["pick"]["track_id"])
                          for line in lines[:-1]],
                         [(1, 4, True, "s0", "s2", "songaaaaaa0"), (2, 2, True, "s0", "s1", "songaaaaaa1")])
        self.assertEqual(lines[-1] | {"slowest_ms": None},
                         {"summary": True, "refused_books": 0, "chapters": 2, "questions": 4, "answered": 4,
                          "agreed": 2, "slowest_ms": None, "timeout_seconds": 30, "pass": True})
        self.assertEqual(len(prompts), 4)
        titles = [title for _label, title in listed_songs(prompts[0])]
        self.assertEqual(titles, ["Song songaaaaaa0", "Song songaaaaaa0 (Official Video)", "Song songaaaaaa1",
                                  "Song songaaaaaa4"])
        self.assertEqual(listed_songs(prompts[1]), [(f"s{n}", title) for n, title in enumerate(titles[2:] + titles[:2])])
        for text in prompts[:2]:
            self.assertIn("piece A\npiece B", text)
            self.assertNotIn("piece C", text)
        for text in prompts[2:]:
            self.assertIn("piece C\npiece D", text)
            # Once song 0 airs, the repeat rule holds back its other upload too.
            self.assertNotIn("Song songaaaaaa0", text)
        self.assertNotIn("Song songaaaaaa2", "".join(prompts))

    async def test_a_model_that_names_a_place_in_the_list_fails_although_every_number_is_listed(self):
        code, lines, _prompts = await self.dry_run(a_place("s0"))
        self.assertEqual(code, 1)
        self.assertEqual([(line["agreed"], line["listed"]["pick"]["track_id"], line["turned"]["pick"]["track_id"])
                          for line in lines[:-1]],
                         [(False, "songaaaaaa0", "songaaaaaa1"), (False, "songaaaaaa1", "songaaaaaa4")])
        self.assertEqual({k: lines[-1][k] for k in ("answered", "agreed", "pass")},
                         {"answered": 4, "agreed": 0, "pass": False})

    def test_every_song_gets_a_new_number_in_the_second_order(self):
        script = load_dry_run()
        for n in range(1, 8):
            tracks = [{"id": f"t{i}", "artist": "Kim", "title": f"Song {i}"} for i in range(n)]
            songs = candidates(tracks, set())
            other = script.turned(tracks, songs, set())
            with self.subTest(n=n):
                self.assertEqual(sorted(c.track_id for c in other), sorted(c.track_id for c in songs))
                self.assertEqual([c.label for c in other], [c.label for c in songs])
                moved = [a.track_id != b.track_id for a, b in zip(songs, other)]
                self.assertEqual(moved, [n > 1] * n)

    async def first_chapter(self, pick: Callable[[str], str]) -> dict:
        _code, lines, _prompts = await self.dry_run(pick)
        return lines[0]

    @staticmethod
    def by_first_song(first: str, other: str) -> Callable[[str], str]:
        """Names `first` in a list that starts with song 0 and `other` in any other list."""
        def pick(text: str) -> str:
            songs = listed_songs(text)
            return a_song(first if songs[0][1] == "Song songaaaaaa0" else other)(text)
        return pick

    async def test_another_upload_of_the_same_song_counts_as_the_same_song(self):
        line = await self.first_chapter(self.by_first_song("Song songaaaaaa0", "Song songaaaaaa0 (Official Video)"))
        self.assertEqual((line["agreed"], line["listed"]["pick"]["track_id"], line["turned"]["pick"]["track_id"]),
                         (True, "songaaaaaa0", "songaaaaaa3"))

    async def test_recordings_the_station_declares_equal_count_as_the_same_song_whatever_their_titles(self):
        private(self.root / "station.toml", b'[station]\nname = "Test"\nsong_cooldown_hours = 1\n\n'
                b'[[recordings]]\ntracks = ["songaaaaaa1", "songaaaaaa4"]\n')
        line = await self.first_chapter(self.by_first_song("Song songaaaaaa1", "Song songaaaaaa4"))
        self.assertEqual((line["agreed"], line["listed"]["pick"]["track_id"], line["turned"]["pick"]["track_id"]),
                         (True, "songaaaaaa1", "songaaaaaa4"))

    async def test_a_chapter_offered_one_song_never_agrees(self):
        private(self.root / "station.toml", b'[station]\nname = "Test"\nsong_cooldown_hours = 1\n'
                b'unavailable_youtube_embeds = ["songaaaaaa3", "songaaaaaa4"]\n')
        code, lines, _prompts = await self.dry_run(a_song("Song songaaaaaa0", "Song songaaaaaa1"))
        self.assertEqual([(line["candidates"], line["agreed"], line["turned"]["pick"]["track_id"])
                          for line in lines[:-1]], [(2, True, "songaaaaaa0"), (1, False, "songaaaaaa1")])
        self.assertEqual((code, lines[-1]["agreed"]), (0, 1))

    async def test_a_run_stops_when_its_list_runs_out(self):
        private(self.root / "station.toml", b'[station]\nname = "Test"\nsong_cooldown_hours = 1\n'
                b'unavailable_youtube_embeds = ["songaaaaaa1", "songaaaaaa4"]\n')
        with self.assertRaisesRegex(ValueError, "unsu chapter 2"):
            await self.dry_run(a_place("s0"))

    async def test_the_station_state_is_only_read(self):
        await self.dry_run(a_place("s0"))
        self.assertEqual((self.root / "state" / "radio.sqlite3").read_bytes(), self.db)
        # Loading the reading list installs its recordings into the store it was given.
        self.assertEqual(list((self.root / "state" / "audio").iterdir()), [])

    async def test_picks_outside_the_list_fail_the_bar(self):
        code, lines, _prompts = await self.dry_run(a_place("s9"))
        self.assertEqual(code, 1)
        self.assertEqual([(line["agreed"], line["listed"]["outcome"], line["turned"]["outcome"])
                          for line in lines[:-1]], [(False, "out_of_list", "out_of_list")] * 2)
        self.assertEqual({k: lines[-1][k] for k in ("answered", "agreed", "pass")},
                         {"answered": 4, "agreed": 0, "pass": False})


class BarTests(unittest.TestCase):
    """RFC #60115 §6: every question answered, at most one chapter not agreeing, no refused book."""

    PICKED = Picked(SONGS[0], None, None, 1)
    OTHER = Picked(SONGS[1], None, None, 1)

    def judged(self, odd: list[tuple[Answer, Answer]], *, chapters: int = 17, refused_books: int = 0) -> bool:
        script = load_dry_run()
        runs = [script.NotAgreed(listed, other) for listed, other in odd]
        runs += [script.Agreed(self.PICKED, self.PICKED)] * (chapters - len(odd))
        return script.summary(runs, refused_books, 240)["pass"]

    def test_one_chapter_without_agreement_passes_and_two_do_not(self):
        out_of_list = Missed(Miss.OUT_OF_LIST, None, None, None, 1)
        bad_json = Missed(Miss.BAD_JSON, None, None, None, 1)
        self.assertTrue(self.judged([]))
        for odd in ((self.PICKED, self.OTHER), (out_of_list, self.PICKED), (self.PICKED, bad_json)):
            with self.subTest(odd=odd):
                self.assertTrue(self.judged([odd]))
        self.assertFalse(self.judged([(self.PICKED, self.OTHER), (out_of_list, bad_json)]))

    def test_a_question_without_an_answer_fails_in_either_order(self):
        for miss in (Miss.TIMEOUT, Miss.UNAVAILABLE, Miss.REFUSED):
            unanswered = Missed(miss, None, None, None, 1)
            for odd in ((unanswered, self.PICKED), (self.PICKED, unanswered)):
                with self.subTest(miss=miss, odd=odd):
                    self.assertFalse(self.judged([odd]))

    def test_a_refused_book_an_empty_run_or_a_run_of_one_chapter_fails(self):
        self.assertFalse(self.judged([], refused_books=1))
        self.assertFalse(self.judged([], chapters=0))
        self.assertFalse(self.judged([], chapters=1))
        self.assertTrue(self.judged([], chapters=2))


if __name__ == "__main__":
    unittest.main()
