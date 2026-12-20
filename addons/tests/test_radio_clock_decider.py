"""The worker's side of masc-radio-decide: the line it writes and how it treats the process."""

import asyncio
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from clock_decider import Decider
from clock_model import (Action, Air, Head, Occurrence, Panel, Refusal, Regime, Request, Slot, Unanswered, World, answer,
                         names_line, same_names)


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
        path.write_text(f"#!{sys.executable}\nimport sys, time\nNAMES = {names_line()!r}\n{body}\n")
        path.chmod(0o700)
        return str(path)

    ANSWERS = ("print(NAMES, flush=True)\n"
               "for line in sys.stdin:\n"
               "    print('{\"action\":\"song\"}', flush=True)")

    BY_STATE = ("import json\nprint(NAMES, flush=True)\n"
                "for line in sys.stdin:\n"
                "    action = 'song' if json.loads(line)['served'] == 0 else 'silence'\n"
                "    print(json.dumps({'action':action}), flush=True)")

    async def paused_question(self):
        decider = Decider(self.program(self.BY_STATE))
        self.addAsyncCleanup(decider.close)
        await decider.start()
        sent = asyncio.Event()
        resume = asyncio.Event()

        async def pause_after_write(process, line):
            process.stdin.write((line + "\n").encode())
            await process.stdin.drain()
            sent.set()
            await resume.wait()
            return await process.stdout.readline()

        with patch("clock_decider._exchange", pause_after_write):
            first = asyncio.create_task(decider.ask(Request(0, world()), TIMEOUT))
            await asyncio.wait_for(sent.wait(), TIMEOUT)
        return decider, first, resume

    async def test_a_question_can_expire_before_the_observer_task_first_runs(self):
        decider = Decider(self.program(self.BY_STATE))
        self.addAsyncCleanup(decider.close)
        await decider.start()
        loop = asyncio.get_running_loop()
        # Advance the monotonic clock between submission and the first scheduler turn.
        with patch.object(loop, "time", return_value=loop.time() - TIMEOUT):
            question = decider.ask(Request(0, world()), 0.1)
        with patch("clock_decider._exchange", return_value=b'{"action":"song"}\n') as write:
            self.assertIs(await question, Unanswered.LATE)
            write.assert_not_awaited()
        self.assertIs(await decider.ask(Request(1, world()), TIMEOUT), Action.SILENCE)

    async def test_cancelled_writer_cannot_donate_its_answer_to_another_channel(self):
        decider, first, _ = await self.paused_question()
        first.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await first
        await decider.start()
        self.assertIs(await decider.ask(Request(1, world()), TIMEOUT), Action.SILENCE)

    async def test_a_channel_can_expire_in_the_queue_without_interrupting_the_writer(self):
        decider, first, resume = await self.paused_question()
        try:
            late = await asyncio.wait_for(decider.ask(Request(1, world()), 0.01), TIMEOUT)
            self.assertIs(late, Unanswered.LATE)
        finally:
            resume.set()
        self.assertIs(await first, Action.SONG)
        self.assertIs(await decider.ask(Request(1, world()), TIMEOUT), Action.SILENCE)

    async def test_a_truncated_reply_does_not_count_as_a_complete_record(self):
        body = "print(NAMES, flush=True)\nsys.stdin.readline()\nsys.stdout.write('{\"action\":\"song\"}')"
        decider = Decider(self.program(body))
        self.addAsyncCleanup(decider.close)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)

    async def test_concurrent_starts_share_one_handshake(self):
        decider = Decider(self.program(self.ANSWERS))
        spawn = asyncio.create_subprocess_exec
        children = []

        async def launch(*args, **kwargs):
            child = await spawn(*args, **kwargs)
            children.append(child)
            return child

        try:
            with patch("clock_decider.asyncio.create_subprocess_exec", launch):
                await asyncio.gather(decider.start(), decider.start())
            self.assertEqual(len(children), 1)
            self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        finally:
            await decider.close()
            for child in children:
                if child.returncode is None:
                    child.kill()
                    await child.communicate()

    async def test_close_cannot_publish_an_in_flight_start_or_launch_another(self):
        decider = Decider(self.program(self.ANSWERS))
        spawn = asyncio.create_subprocess_exec
        launched = asyncio.Event()
        release = asyncio.Event()

        async def launch(*args, **kwargs):
            child = await spawn(*args, **kwargs)
            launched.set()
            await release.wait()
            return child

        self.addAsyncCleanup(decider.close)
        with patch("clock_decider.asyncio.create_subprocess_exec", launch):
            start = asyncio.create_task(decider.start())
            await asyncio.wait_for(launched.wait(), TIMEOUT)
            close = asyncio.create_task(decider.close())
            release.set()
            await asyncio.wait_for(asyncio.gather(close, start), TIMEOUT)
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)

    async def test_greeting_has_its_own_budget_on_first_start_and_replacement(self):
        # The child deliberately exits without replying, but must be allowed to finish greeting.
        program = self.program("time.sleep(0.05)\nprint(NAMES, flush=True)\nsys.stdin.readline()")
        decider = Decider(program)
        self.addAsyncCleanup(decider.close)
        self.assertIs(await decider.ask(Request(0, world()), 0.01), Unanswered.STARTING)
        await decider.start()
        self.assertIn(await decider.ask(Request(1, world()), 0.01), (Unanswered.EXITED, Unanswered.LATE))
        await decider.start()
        self.assertIs(await decider.ask(Request(2, world()), TIMEOUT), Unanswered.EXITED)

    async def test_read_fault_does_not_poison_replacement_or_close(self):
        decider = Decider(self.program(self.ANSWERS))
        self.addAsyncCleanup(decider.close)
        await decider.start()
        first = decider._process
        first.stdout.set_exception(OSError("read fault"))
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
        await decider.start()
        self.assertIsNotNone(first.returncode)
        self.assertIs(await decider.ask(Request(1, world()), TIMEOUT), Action.SONG)
        await decider.close()

    async def test_a_silent_handshake_can_be_retried(self):
        path = self.program("sys.stdin.read()")
        decider = Decider(path)
        self.addAsyncCleanup(decider.close)
        with patch.object(decider, "greeting_timeout", 0.01):
            await asyncio.wait_for(decider.start(), TIMEOUT)
        # The next launch of the same command supplies a complete greeting.
        Path(path).write_bytes(Path(self.program(self.ANSWERS)).read_bytes())
        await asyncio.wait_for(decider.start(), TIMEOUT)
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Action.SONG)

    async def test_retiring_an_oversized_reply_drains_the_stopped_child(self):
        flood = self.program("print(NAMES, flush=True)\nsys.stdin.readline()\n"
                             "while True:\n    sys.stdout.write(NAMES)")
        decider = Decider(flood)
        self.addAsyncCleanup(decider.close)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
        await asyncio.wait_for(decider.close(), TIMEOUT)

    async def test_a_truncated_greeting_does_not_open_the_pipe(self):
        decider = Decider(self.program("sys.stdout.write(NAMES)"))
        self.addAsyncCleanup(decider.close)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.NOT_RUNNABLE)

    async def test_the_answer_comes_back_after_the_names(self):
        decider = Decider(self.program(self.ANSWERS))
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        await decider.close()

    async def test_a_late_answer_is_missing_and_the_program_starts_again(self):
        late = self.program("print(NAMES, flush=True)\nfor line in sys.stdin:\n    time.sleep(5)")
        decider = Decider(late)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), 0.1), Unanswered.LATE)
        self.assertIs(await decider.ask(Request(0, world()), 0.1), Unanswered.STARTING)
        await decider.close()

    async def test_a_program_that_exits_after_naming_starts_again(self):
        once = self.program("print(NAMES, flush=True)\nsys.stdin.readline()")
        decider = Decider(once)
        await decider.start()
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
        self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        await decider.close()

    async def test_other_names_are_never_asked(self):
        other = self.program("print(NAMES.replace('listener', 'listeners'), flush=True)\nsys.stdin.read()")
        decider = Decider(other)
        await decider.start()
        for _ in range(2):
            self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.OTHER_NAMES)

    async def test_a_program_that_cannot_run_or_names_nothing_is_never_asked(self):
        for program in (str(self.dir / "missing"), self.program("pass")):
            with self.subTest(program=program):
                decider = Decider(program)
                await decider.start()
                self.assertIs(await decider.ask(Request(0, world()), TIMEOUT), Unanswered.NOT_RUNNABLE)


if __name__ == "__main__":
    unittest.main()
