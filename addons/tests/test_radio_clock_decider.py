"""The worker's side of masc-radio-decide: the line it writes and how it treats the process."""

import asyncio
import errno
from pathlib import Path
import select
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from clock_decider import Decider
from clock_model import (Action, Air, Head, Occurrence, Panel, Refusal, Regime, Request, Slot, SongEnding, SongQuestion,
                         Unanswered, World, answer, names_line, same_names, song_ending)


TIMEOUT = 5


def world(**changes) -> World:
    values = dict(regime=Regime.LIVE, occurrence=None, slot=Slot.HOSTED, head=Head.NONE, turn=False,
                  panel=Panel.NONE, air=Air.NOTHING, left=600, opening=None, song=180, news=None, report=None,
                  part=None, ambience=False, listener=False)
    values.update(changes)
    return World(**values)


class ClockModelTests(unittest.TestCase):
    def test_a_request_writes_every_key_once(self):
        line = Request(4, world(occurrence=Occurrence(5, True))).line()
        self.assertEqual(line, '{"served":4,"world":{"regime":"live","occurrence":{"slot":5,"paid":true},'
                               '"slot":"hosted","head":"none","turn":false,"panel":"none","air":"nothing",'
                               '"left":600,"opening":null,"song":180,"news":null,"report":null,"part":null,'
                               '"ambience":false,"listener":false}}')

    def test_negative_seconds_are_not_a_world(self):
        for changes in ({"left": -1}, {"song": -1}, {"occurrence": None, "part": -3}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                world(**changes)
        with self.assertRaises(ValueError):
            Request(-1, world())

    def test_an_answer_is_an_action_or_a_refusal(self):
        self.assertIs(answer('{"action":"song"}'), Action.SONG)
        self.assertEqual(answer('{"error":"request has no served"}'), Refusal("request has no served"))
        for line in ('{"action":"report","action":"song"}', '{"action":"dance"}', '{"action":"song","error":"x"}', "[]", "song", ""):
            with self.subTest(line=line):
                self.assertIsInstance(answer(line), Refusal)

    def test_the_end_of_a_song_is_two_instants_or_a_refusal(self):
        self.assertEqual(SongQuestion(1000, 0, 10, 180, 60, 9000, None, (1100,)).line(),
                         '{"song":{"now":1000,"served":0,"intro":10,"length":180,"least":60,"day":9000,'
                         '"closing":null,"booked":[1100]}}')
        self.assertEqual(song_ending('{"plan":{"ends_at":1100,"clip":null}}'), SongEnding(1100, None))
        self.assertEqual(song_ending('{"plan":{"ends_at":1050,"clip":1050}}'), SongEnding(1050, 1050))
        for line in ('{"plan":{"ends_at":1100}}', '{"plan":{"ends_at":true,"clip":null}}', '{"plan":{"ends_at":1.5,"clip":null}}',
                     '{"plan":{"ends_at":1,"clip":null,"at":2}}', '{"action":"song"}', '{"error":"song has no now"}'):
            with self.subTest(line=line):
                self.assertIsInstance(song_ending(line), Refusal)

    def test_the_names_line_is_read_whole(self):
        self.assertTrue(same_names(names_line()))
        self.assertFalse(same_names(names_line().replace('"listener"', '"listeners"')))
        self.assertFalse(same_names("not json"))


class DeciderProcessTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.dir = Path(work.name)

    def program(self, body: str) -> str:
        path = self.dir / f"decide-{len(list(self.dir.iterdir()))}"
        path.write_text(f"#!{sys.executable}\nimport json, os, sys, time\nNAMES = {names_line()!r}\n{body}\n")
        path.chmod(0o700)
        return str(path)

    def decider(self, body: str, **options) -> Decider:
        decider = Decider(self.program(body), **options)
        self.addAsyncCleanup(decider.close)
        return decider

    async def settle(self, decider: Decider):
        """The program or the reason there is none, once it has finished starting."""
        async with asyncio.timeout(TIMEOUT):
            while (state := decider.ready()) is Unanswered.STARTING:
                await asyncio.sleep(0.005)
        return state

    ANSWERS = ("print(NAMES, flush=True)\n"
               "for line in sys.stdin:\n"
               "    print('{\"action\":\"song\"}', flush=True)")

    BY_STATE = ("print(NAMES, flush=True)\n"
                "for line in sys.stdin:\n"
                "    action = 'song' if json.loads(line)['served'] == 0 else 'silence'\n"
                "    print(json.dumps({'action':action}), flush=True)")

    async def test_each_answer_belongs_to_the_question_before_it(self):
        decider = self.decider(self.BY_STATE)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        first = await self.settle(decider)
        self.assertEqual([decider.ask(Request(served, world()), TIMEOUT) for served in (0, 1, 0)],
                         [Action.SONG, Action.SILENCE, Action.SONG])
        self.assertIs(decider.ready(), first)

    async def test_nothing_else_in_the_station_runs_between_a_question_and_its_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n    time.sleep(0.05)\n"
                               "    print('{\"action\":\"song\"}', flush=True)")
        await self.settle(decider)
        ran = []
        asyncio.get_running_loop().call_soon(ran.append, "other work")
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        self.assertEqual(ran, [])
        await asyncio.sleep(0)
        self.assertEqual(ran, ["other work"])

    async def test_a_question_never_waits_for_a_program_that_is_starting(self):
        decider = self.decider("sys.stdin.read()")
        began = time.monotonic()
        for _ in range(20):
            self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        self.assertLess(time.monotonic() - began, TIMEOUT)

    async def test_a_late_answer_is_missing_and_never_answers_the_next_question(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "print(NAMES, flush=True)\n"
                "for line in sys.stdin:\n    again or time.sleep(0.3)\n"
                "    print(json.dumps({'action': 'silence' if again else 'song'}), flush=True)")
        decider = self.decider(body)
        first = await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask(Request(0, world()), 0.1), Unanswered.LATE)
        self.assertGreaterEqual(time.monotonic() - began, 0.1)
        self.assertIs(decider.ask(Request(0, world()), 0.1), Unanswered.STARTING)
        self.assertIsNot(await self.settle(decider), first)
        # The first program's `song` would arrive here if its pipe were still in use.
        await asyncio.sleep(0.3)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SILENCE)
        self.assertIsNotNone(first.process.returncode)

    async def test_the_budget_covers_a_reply_that_arrives_in_pieces(self):
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\n"
                               "for part in '{\"action\":\"song\"}':\n    print(part, end='', flush=True)\n"
                               "    time.sleep(0.05)\nprint(flush=True)\nsys.stdin.read()")
        await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask(Request(0, world()), 0.2), Unanswered.LATE)
        # The 17 pieces alone take 0.85 seconds.
        self.assertLess(time.monotonic() - began, 0.85)

    async def test_an_incomplete_reply_is_missing_and_the_program_starts_again(self):
        for name, body in {
            "exits": "sys.stdin.readline()",
            "exits inside its reply": "sys.stdin.readline()\nsys.stdout.write('{\"action\":\"song\"}')",
            "never ends its line": "sys.stdin.readline()\nwhile True:\n    sys.stdout.write(NAMES)",
        }.items():
            with self.subTest(name):
                decider = self.decider("print(NAMES, flush=True)\n" + body)
                first = await self.settle(decider)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
                self.assertIsNot(await self.settle(decider), first)

    async def test_two_lines_for_one_question_are_not_an_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                               "    sys.stdout.write('{\"action\":\"song\"}\\n{\"action\":\"queue\"}\\n')\n"
                               "    sys.stdout.flush()")
        await self.settle(decider)
        self.assertIsInstance(decider.ask(Request(0, world()), TIMEOUT), Refusal)

    async def test_a_line_nobody_asked_for_never_answers_the_next_question(self):
        say = "print('{\"action\":\"%s\"}', flush=True)\n"
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\n" + say % "song"
                               + "while not os.path.exists(__file__ + '.go'):\n    time.sleep(0.005)\n"
                               + say % "queue" + "sys.stdin.read()")
        first = await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        Path(decider.program + ".go").touch()
        await asyncio.to_thread(select.select, [first.link], [], [], TIMEOUT)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
        self.assertIsNot(await self.settle(decider), first)

    async def test_a_silent_program_is_replaced_after_its_greeting_time(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "again and print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                "    print('{\"action\":\"song\"}', flush=True)")
        decider = self.decider(body, greeting_timeout=1.0)
        self.assertIs(decider.ready(), Unanswered.STARTING)
        async with asyncio.timeout(TIMEOUT):
            while not Path(decider.program + ".once").exists():
                await asyncio.sleep(0.005)
        await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)

    async def test_a_program_that_cannot_serve_is_never_started_again(self):
        other = "print(NAMES.replace('listener', 'listeners'), flush=True)\nsys.stdin.read()"
        for name, program, reason in (
            ("missing", str(self.dir / "missing"), Unanswered.NOT_RUNNABLE),
            ("says nothing", self.program("pass"), Unanswered.NOT_RUNNABLE),
            ("stops inside its names", self.program("sys.stdout.write(NAMES)"), Unanswered.NOT_RUNNABLE),
            ("other names", self.program(other), Unanswered.OTHER_NAMES),
        ):
            with self.subTest(name):
                decider = Decider(program)
                self.addAsyncCleanup(decider.close)
                self.assertIs(await self.settle(decider), reason)
                with patch("clock_decider.subprocess.Popen") as launch:
                    self.assertIs(decider.ask(Request(0, world()), TIMEOUT), reason)
                launch.assert_not_called()

    async def test_a_start_that_fails_for_now_is_tried_again(self):
        decider = self.decider(self.ANSWERS)
        with patch("clock_decider.subprocess.Popen", side_effect=OSError(errno.EAGAIN, "busy")):
            self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)

    async def test_closing_stops_the_program_and_no_later_question_starts_one(self):
        for starting in (True, False):
            with self.subTest(starting=starting):
                decider = Decider(self.program(self.ANSWERS))
                child = decider.ready() if starting else await self.settle(decider)
                process = decider._state.child.process if starting else child.process
                await asyncio.wait_for(decider.close(), TIMEOUT)
                self.assertIsNotNone(process.returncode)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)


if __name__ == "__main__":
    unittest.main()
