"""Every reply of the trpg-table worker fits the frame its package declares,
whatever the table holds: a write the replies could not hold is refused
before anything is written, an answer the host delivers is kept as it is or
as the shorter lines that stand for it, and the campaign being played can
always end (addons/trpg-table/server.py, flow.py).

The worker runs in this process at a narrow max_reply_bytes, so a table
reaches the frame in a few writes."""
from __future__ import annotations

import dataclasses
import errno
import json
import os
from pathlib import Path
import random
import shutil
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))
from campaign_folders import Campaigns  # noqa: E402
import designs  # noqa: E402
from frames import Frames, Page  # noqa: E402
import table as campaign_log  # noqa: E402
from test_trpg_table_worker import DESIGN  # noqa: E402
import endings  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Lines, Prompts  # noqa: E402
from records import Log, LogError  # noqa: E402
from rules import Abilities, Member  # noqa: E402
import screen  # noqa: E402
import server  # noqa: E402
import replies  # noqa: E402
from trpg_table_scenes import written  # noqa: E402
import watch  # noqa: E402

CONTEXT = {"instance_id": "trpg-table-1", "incarnation": "trpg-table-1"}
SCORES = [{"ability": ability, "score": score}
          for ability, score in {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}.items()]
GOAL = "감옥에서 빠져나간다"
KEEPER, OPERATOR = "brin", "me"
# The widest reader of trpg_table: a Keeper not at the table, under the longest name a seat takes.
STRANGER = "k" * server.SEAT_MOST
LIMIT = 30000
# The most steps the operator takes to end a campaign: answer the seat's question, then end.
ROADS_OUT = 3


def opening(*members: tuple[str, bool]) -> dict[str, object]:
    return {"kind": "open", "premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko",
            "party": [{"seat": seat, "name": seat, "operator": operator, "abilities": SCORES}
                      for seat, operator in members]}


def scene(narration: str = "지하 감옥") -> dict[str, object]:
    return {"status": "answered", "output": written(narration), "slot": "local.narrator"}


def chose(ask_id: str, choice: str) -> dict[str, object]:
    return {"status": "answered", "responder": {"name": "operator"}, "answered_at": 3.0,
            "answers": [{"question_id": f"{ask_id}-choice", "response": {"kind": "chose", "choice_ids": [choice]}}]}


def declared(ask_id: str, intent: str, option: str) -> dict[str, object]:
    return {"status": "answered", "responder": {"name": "operator"}, "answered_at": 3.0,
            "answers": [{"question_id": f"{ask_id}intent", "response": {"kind": "wrote", "text": intent}},
                        {"question_id": f"{ask_id}option", "response": {"kind": "chose", "choice_ids": [option]}}]}


def wire_result(worker, params, *, rpc_id=replies.WIDEST_ID):
    frame = server.call(worker, params, replies.Frame(rpc_id, worker.max_reply_bytes))
    assert frame is not None and frame.endswith(b"\n")
    assert len(frame) <= worker.max_reply_bytes
    answer = json.loads(frame)
    assert answer["id"] == rpc_id
    return answer["result"]


class Table:
    """One worker in this process, called as the host calls it."""

    def __init__(self, state: Path, limit: int = LIMIT):
        self.state, self.limit = state, limit
        prompts = server.Prompts(server.template_of((PACKAGE / "prompts" / "narrate.md").read_text(encoding="utf-8")),
                                 server.draws.prompt_of((PACKAGE / "prompts" / "draw.md").read_text(encoding="utf-8")))
        self.worker = server.Worker(Campaigns(state), prompts, limit, self.screen)

    @staticmethod
    def screen() -> dict[str, object]:
        return watch.row(watch.LANE, "screen", "Screen", 1.0, {"state": "serving", "text": "http://127.0.0.1:19474/"})

    def call(self, name: str, arguments: object) -> dict:
        return wire_result(self.worker, {"name": name, "arguments": arguments})

    def size(self, result: dict) -> int:
        return len(replies.reply(replies.WIDEST_ID, result))

    def act(self, request_id: str, action: dict) -> dict:
        return self.call("lane_act", {"context": CONTEXT, "request_id": request_id, "action": action})[
            "structuredContent"]

    def keeper(self, seat: str, tool: str, arguments: dict) -> dict:
        return self.call("lane_call", {"tool": tool, "arguments": arguments, "caller": {"kind": "keeper", "name": seat}})

    def requests(self) -> list[dict]:
        listed = self.call("lane_host_requests", {})
        assert listed["isError"] is False, listed
        return listed["structuredContent"]["requests"]

    def deliver(self, request_id: str, result: dict) -> dict:
        return self.call("lane_host_result", {"request_id": request_id, "result": result})

    def table(self) -> dict:
        return self.keeper(STRANGER, "trpg_table", {})["structuredContent"]

    def unreadable(self) -> list[str]:
        """The replies that are errors or outgrow the frame: the rows, the
        host's requests, and trpg_table for every seat and the widest stranger."""
        found = []
        observed = self.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []}, "sources": []})
        listed = self.call("lane_host_requests", {})
        replies = {"lane_observe": observed, "lane_host_requests": listed}
        read = self.keeper(STRANGER, "trpg_table", {})
        replies["trpg_table"] = read
        if not read["isError"]:
            for member in read["structuredContent"].get("party") or []:
                replies[f"trpg_table:{member['seat']}"] = self.keeper(member["seat"], "trpg_table", {})
        for name, reply in replies.items():
            if reply["isError"]:
                found.append(f"{name} is an error: {reply['content'][0]['text'][:200]}")
            elif self.size(reply) > self.limit:
                found.append(f"{name} takes {self.size(reply)} bytes")
        return found


class AppendReceipts(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        self.table = Table(self.root)
        self.action = opening((KEEPER, False), (OPERATOR, True))

    def start(self, expected):
        args = {"context": CONTEXT, "request_id": "open-1", "action": self.action}
        answer = self.table.call("lane_act", args)
        self.assertFalse(answer["isError"])
        content = answer["structuredContent"]
        self.assertEqual((answer["content"][0]["text"], content["status"]), (expected, expected))
        if expected != "confirmed":
            self.assertEqual(content["result"]["request_id"], "open-1")
        return content

    def failed_sync(self, directory):
        sync = os.fsync
        wrote = False

        def fail(fd):
            nonlocal wrote
            if stat.S_ISREG(os.fstat(fd).st_mode):
                wrote = True
                if not directory:
                    raise OSError(errno.EIO, "failed to sync file")
            elif wrote:
                raise OSError(errno.EIO, "failed to sync parent")
            return sync(fd)

        with patch("os.fsync", fail):
            receipt = self.start("outcome_unknown")
        self.assertTrue(wrote)
        log = self.table.worker.flow.campaigns.log(1)
        self.assertEqual(len(log.path.read_bytes().splitlines()), 1)
        reopened = Table(self.root)
        self.assertIsNotNone(reopened.worker.flow.table())
        self.assertEqual(receipt["output"], reopened.worker.observation())

    def test_file_sync_after_the_complete_line(self):
        self.failed_sync(directory=False)

    def test_directory_sync_after_the_complete_line(self):
        self.failed_sync(directory=True)

    def test_a_second_read_failure_preserves_the_unknown_receipt(self):
        sync = os.fsync

        def fail(fd):
            if stat.S_ISREG(os.fstat(fd).st_mode):
                raise OSError(errno.EIO, "file sync")
            return sync(fd)

        with patch("os.fsync", fail), patch.object(self.table.worker, "observation",
                                                 side_effect=OSError(errno.EIO, "reread")):
            receipt = self.start("outcome_unknown")
        self.assertIsNotNone(Table(self.root).worker.flow.table())
        self.assertIsNone(receipt["output"])
        self.assertIn("file sync", receipt["result"]["reason"])

    def test_long_action_id_or_storage_error_preserves_receipt_and_actual_rows(self):
        for request_id, reason in (("a" * LIMIT, "write"), ("open-1", "한" * LIMIT)):
            with tempfile.TemporaryDirectory() as root:
                table = Table(Path(root))
                args = {"context": CONTEXT, "request_id": request_id, "action": self.action}
                with patch("os.write", side_effect=OSError(errno.EIO, reason)):
                    reply = table.call("lane_act", args)
                self.assertFalse(reply["isError"])
                self.assertLessEqual(table.size(reply), LIMIT)
                receipt = reply["structuredContent"]
                self.assertEqual(receipt["status"], "outcome_unknown")
                self.assertEqual(receipt["output"], table.worker.observation())

    def test_action_id_must_be_encodable_before_the_campaign_uses_it(self):
        answer = self.table.act("\ud800", self.action)
        self.assertEqual(answer["status"], "failed_before_effect")
        self.assertEqual(list(self.root.rglob("log.jsonl")), [])
        self.start("confirmed")

    def test_escaped_rpc_id_counts_before_writing(self):
        rpc_id = "\n" * ((LIMIT - 500) // 2)
        args = {"context": CONTEXT, "request_id": "open-1", "action": self.action}
        reply = wire_result(self.table.worker, {"name": "lane_act", "arguments": args}, rpc_id=rpc_id)
        self.assertEqual(list(self.root.rglob("log.jsonl")), [])
        self.assertLessEqual(len(replies.reply(rpc_id, reply)), LIMIT)
        self.assertTrue(reply["isError"] or reply["structuredContent"]["status"] == "failed_before_effect")

    def test_zero_progress_stops_and_an_explicit_new_attempt_can_write(self):
        with patch("os.write", side_effect=[0, OSError(errno.EIO, "repeated write")]) as write:
            self.start("outcome_unknown")
            write.assert_called_once()
        self.assertIsNone(Table(self.root).worker.flow.table())
        self.start("confirmed")
        self.assertEqual(len(Table(self.root).worker.flow.campaigns.log(1).lines()), 1)

    def test_unconfirmed_log_cannot_dispatch_or_advance_until_synced(self):
        sync = os.fsync
        for target in ("file", "directory"):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as tmp:
                table = Table(Path(tmp))
                attempted = False

                def fail(fd):
                    nonlocal attempted
                    file = stat.S_ISREG(os.fstat(fd).st_mode)
                    attempted |= file
                    if attempted and file == (target == "file"):
                        raise OSError(errno.EIO, "still unavailable")
                    return sync(fd)

                with patch("os.fsync", fail):
                    self.assertEqual(table.act("open", self.action)["status"], "outcome_unknown")
                    for view in (table, Table(Path(tmp))):
                        self.assertIsNotNone(view.worker.flow.table())  # the visible line remains inspectable
                        self.assertTrue(view.call("lane_host_requests", {})["isError"])
                        later = view.act("next", {"kind": "then", "then": "next"})
                        self.assertEqual(later["status"], "failed_before_effect")
                self.assertEqual(len(table.worker.flow.campaigns.log(1).lines()), 1)
                self.assertEqual(len(table.requests()), 1)
                self.assertEqual(table.act("again", {"kind": "then", "then": "next"})["status"], "confirmed")
                self.assertEqual(len(table.worker.flow.campaigns.log(1).lines()), 2)

    def test_recovered_table_syncs_the_entry_chain_once_before_dispatch(self):
        self.start("confirmed")
        table = Table(self.root)
        folder = table.worker.flow.campaigns.log(1).path.parent
        sync = os.fsync
        verified = []

        def observe(fd):
            verified.append(os.fstat(fd))
            return sync(fd)

        with patch("os.fsync", observe):
            requests = table.requests()
            first = list(verified)
            self.assertEqual(requests, table.requests())
            self.assertEqual(verified, first)
        for path in (folder / "log.jsonl", folder, folder.parent, folder.parent.parent, self.root):
            self.assertTrue(any(os.path.samestat(path.stat(), seen) for seen in verified), path)

    def test_host_delivery_waits_for_the_answer_already_visible_in_the_log(self):
        self.start("confirmed")
        request, = self.table.requests()
        request_id = request["request_id"]
        with patch("os.fsync", side_effect=OSError(errno.EIO, "cannot sync")):
            self.assertTrue(self.table.deliver(request_id, scene())["isError"])
            reopened = Table(self.root)
            self.assertTrue(reopened.deliver(request_id, scene())["isError"])
        self.assertEqual(len(reopened.worker.flow.campaigns.log(1).lines()), 2)
        self.assertNotIn(request_id, [item["request_id"] for item in reopened.requests()])

    def test_an_identical_last_line_does_not_validate_another_log(self):
        log = Log(self.root, lambda v: {"n": v}, lambda v: v["n"])
        log.append([1, 2])
        self.assertEqual(log.read(), [1, 2])
        other = self.root / "other"
        other.write_bytes(b'{"n":3}\n{"n":2}\n')
        other.replace(log.path)
        self.assertEqual(log.read(), [3, 2])

    def test_a_design_depends_on_the_synced_number_of_the_next_campaign(self):
        sync = os.fsync
        path = self.table.worker.flow.campaigns.log(1).path

        def fail(fd):
            if path.exists() and os.path.samestat(path.stat(), os.fstat(fd)):
                raise OSError(errno.EIO, "campaign sync failed")
            return sync(fd)

        with patch("os.fsync", fail):
            self.start("outcome_unknown")
            for view in (self.table, Table(self.root)):
                reply = view.keeper("gm", "trpg_design", DESIGN)
                self.assertTrue(reply["isError"])
                self.assertEqual(reply["_meta"][replies.FAILURE]["effect"], "proven_pre_effect")
                self.assertFalse(view.worker.flow.campaigns.designs.path.exists())
        proposed = self.table.keeper("gm", "trpg_design", DESIGN)
        self.assertFalse(proposed["isError"])
        self.assertEqual(proposed["structuredContent"]["proposal"], "2-1")

    def test_refresh_decodes_at_most_the_lines_added_by_the_worker(self):
        with patch.object(campaign_log, "step_of_json", wraps=campaign_log.step_of_json) as step, \
                patch.object(designs, "design_of_json", wraps=designs.design_of_json) as design:
            table = Table(self.root)
            campaigns = table.worker.flow.campaigns
            frames = Frames(campaigns, "shared")
            frames.refresh()
            for n, action in enumerate([self.action, {"kind": "then", "then": "next"},
                                        {"kind": "then", "then": "stop"}]):
                self.assertEqual(table.act(str(n), action)["status"], "confirmed")
                reply = table.keeper("gm", "trpg_design", {**DESIGN, "goal": str(n)})
                self.assertFalse(reply["isError"])
                step.reset_mock()
                design.reset_mock()
                frames.refresh()
                frames.refresh()
                self.assertLessEqual(step.call_count, 1)
                self.assertLessEqual(design.call_count, 1)
                page = frames.page(0, n + 1)
                assert isinstance(page, Page)
                self.assertEqual(page.total, n + 1)

    def test_read_failure_before_any_write_is_a_refusal(self):
        with patch.object(self.table.worker.flow, "holds", side_effect=OSError(errno.EIO, "read")):
            self.start("failed_before_effect")
        self.assertEqual(list(self.root.rglob("log.jsonl")), [])


class ToolReplyLimits(unittest.TestCase):
    def setUp(self):
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.root = Path(state.name)
        self.table = Table(self.root)

    def call(self, name, args, rpc_id):
        response = wire_result(self.table.worker, {"name": name, "arguments": args}, rpc_id=rpc_id)
        self.assertLessEqual(len(replies.reply(rpc_id, response)), self.table.limit)
        return response

    def keeper(self, tool, payload, rpc_id):
        return self.call("lane_call", {"tool": tool, "arguments": payload,
                                      "caller": {"kind": "keeper", "name": "gm"}}, rpc_id)

    def fitting_id(self, response):
        # Quotes, a line feed and non-ASCII all have different wire lengths.
        prefix = 'a"\n한'
        return prefix + "x" * (self.table.limit - len(replies.reply(prefix, response)))

    def test_exact_capacity_for_all_ways_the_campaign_can_end(self):
        table = self.table
        self.assertEqual(table.act("open", opening((KEEPER, False)))["status"], "confirmed")
        narration, = table.requests()
        self.assertFalse(table.deliver(narration["request_id"], scene())["isError"])
        worker = table.worker
        current = worker.flow.table()
        self.assertIsNotNone(current)
        designs = worker.flow.designs_now()
        sizes = []
        # Serialize the present and all possible single-line ends independently
        # of the admission check. The wire carries text and structured data.
        ends = {server.ending(current, escape) for escape in endings.ESCAPES}
        # A wide timestamp near zero can still subtract to a short duration.
        # A large negative time makes both numbers occupy their full width.
        times = (0.0, -sys.float_info.min, -sys.float_info.max, sys.float_info.max)
        for lines in [(), *((e.Ended(end, at),) for end in ends for at in times)]:
            after, rows, added = worker.served(lines, designs, dict(watch.WIDEST_ROW))
            sizes.append(table.size(replies.act_result(server.confirmed(lines, rows))))
            for caller in (STRANGER, KEEPER):
                view = {**server.exports.view(after, caller), **added}
                sizes.append(table.size(replies.keeper_reply(view)))
            for request in worker.flow.listing_of(after):
                sizes.append(table.size(replies.listing_result([request])))
        limit = max(sizes)
        self.assertIsNone(Table(self.root, limit).worker.holds(()))
        self.assertIsNotNone(Table(self.root, limit - 1).worker.holds(()))
        self.assertEqual(worker.flow.table(), current)

    def test_design_and_note_are_measured_with_the_actual_id(self):
        for tool, payload, view in [
            ("trpg_design", DESIGN, {"proposal": "1-1", "campaign": 1}),
            ("trpg_design_note", {"proposal": "1-1", "note": "a note"}, {"proposal": "1-1", "noted": True}),
        ]:
            rpc_id = self.fitting_id(replies.keeper_reply(view))
            log = self.table.worker.flow.campaigns.designs.path
            before = log.read_bytes() if log.exists() else None
            too_big = self.keeper(tool, payload, rpc_id + "x")
            self.assertTrue(too_big["isError"])
            self.assertEqual(log.read_bytes() if log.exists() else None, before)
            kept = self.keeper(tool, payload, rpc_id)
            self.assertFalse(kept["isError"], kept)
            self.assertEqual(kept["structuredContent"], view)

    def test_an_id_that_cannot_fit_even_an_error_never_dispatches(self):
        action = {"context": CONTEXT, "request_id": "one", "action": opening()}
        frame = replies.Frame("한" * LIMIT, self.table.limit)
        response = server.call(self.table.worker, {"name": "lane_act", "arguments": action}, frame)
        self.assertIsNone(response)
        self.assertIsNone(self.table.worker.flow.table())

    def test_too_wide_keeper_call_leaves_no_campaign(self):
        response = self.keeper("trpg_open", {"premise": "story", "goal": GOAL, "language": "ko"},
                               self.fitting_id(replies.keeper_reply({"state": "empty"})))
        self.assertTrue(response["isError"])
        self.assertIsNone(self.table.worker.flow.table())

    def test_host_delivery_waits_for_an_acknowledgement_that_fits(self):
        self.table.act("open", opening((KEEPER, False), (OPERATOR, True)))
        request, = self.table.requests()
        rpc_id = self.fitting_id(replies.tool_result({"accepted": True}, "consumed"))
        args = {"request_id": request["request_id"], "result": scene()}
        too_big = self.call("lane_host_result", args, rpc_id + "x")
        self.assertTrue(too_big["isError"])
        self.assertEqual(self.table.requests(), [request])
        kept = self.call("lane_host_result", args, rpc_id)
        self.assertEqual(kept["structuredContent"], {"accepted": True})
        self.assertNotIn(request, self.table.requests())

    def test_host_listing_keeps_the_first_request_that_fits_with_this_id(self):
        self.table.act("open", {**opening(), "pictures": True})
        narration, = self.table.requests()
        self.table.deliver(narration["request_id"], scene())
        # Advance while the first picture is still outstanding.
        self.table.act("resolve", {"kind": "resolve"})
        first, second = self.table.requests()
        both = replies.tool_result({"requests": [first, second]}, "2 host requests")
        rpc_id = self.fitting_id(both)
        smaller = self.call("lane_host_requests", {}, rpc_id + "x")
        self.assertEqual(smaller["structuredContent"]["requests"], [first])
        complete = self.call("lane_host_requests", {}, rpc_id)
        self.assertEqual(complete, both)

    def test_unknown_keeper_write_preserves_effect_metadata_when_detail_is_too_large(self):
        with patch("os.write", side_effect=OSError(errno.EIO, "x" * LIMIT)):
            reply = self.keeper("trpg_design", DESIGN, 1)
        self.assertTrue(reply["isError"])
        self.assertEqual(reply["_meta"][replies.FAILURE]["effect"], "effect_outcome_unknown")


class Room(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def fresh(self, limit: int = LIMIT) -> Table:
        return Table(Path(tempfile.mkdtemp(dir=self.root)), limit)

    def assertReadable(self, table: Table) -> None:
        self.assertEqual(table.unreadable(), [])

    def assertEnds(self, table: Table) -> None:
        """The campaign being played ends from here, on a copy of the state."""
        copy = Path(tempfile.mkdtemp(dir=self.root))
        shutil.copytree(table.state, copy, dirs_exist_ok=True)
        other = Table(copy, table.limit)
        self.assertIsNone(other.table()["ended"])
        # The operator ends through the decision it is asked, or once no question is open. A seat
        # asked what it does answers first, as the host does when the question is withdrawn.
        for _ in range(ROADS_OUT):
            if other.table()["ended"] is not None:
                break
            listed = {asked["request_id"].split("-")[0]: asked["request_id"] for asked in other.requests()}
            if "decision" in listed:
                answered = other.deliver(listed["decision"], chose(listed["decision"], "end"))
            elif "ask" in listed:
                answered = other.deliver(listed["ask"], {"status": "withdrawn", "reason": "the operator left"})
            else:
                self.assertEqual(other.act("end", {"kind": "end"})["status"], "confirmed")
                continue
            self.assertEqual((answered["isError"], answered["structuredContent"]["accepted"]), (False, True))
        self.assertIsNotNone(other.table()["ended"])
        self.assertReadable(other)

    # -- the ends ---------------------------------------------------------------

    def test_an_end_is_one_of_a_closed_set_and_a_broken_one_holds_no_words(self):
        self.assertEqual([field.name for field in dataclasses.fields(endings.Broken)], ["cause"])
        self.assertEqual(set(endings.ESCAPES),
                         {endings.StoppedByOperator(), *(endings.Broken(cause) for cause in endings.Cause)})
        with self.assertRaises(LogError):
            endings.ending_of_json({"ending": "broken", "cause": "decision_unanswered", "detail": "why"}, (), "ended")

    def test_every_cause_is_worded_in_every_language(self):
        for language, words in screen.WORDS.items():
            self.assertEqual(set(words.causes), set(endings.Cause), language)

    def test_an_answer_no_lines_of_which_fit_ends_the_campaign_on_the_end_alone(self):
        # Replies that hold nothing but a lone end: the answer and the lines that stand for it are
        # refused, and the end is written on its own, as the answer ended it or broken for its kind.
        party = (Member("me", "나", True, Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))),)

        def asked(flow: Flow, kind: str) -> str:
            return next(str(r["request_id"]) for r in flow.listing() if r["kind"] == kind)

        def narration(flow: Flow) -> tuple[str, dict]:
            return asked(flow, "exact_output"), scene()

        def seat(flow: Flow) -> tuple[str, dict]:
            assert flow.deliver(asked(flow, "exact_output"), scene(), 2.0)
            ask_id = asked(flow, "ask")
            return ask_id, declared(ask_id, "문을 찬다", "1")

        def stalled(flow: Flow) -> str:
            assert flow.deliver(asked(flow, "exact_output"), {"status": "invalid_output"}, 2.0)
            return asked(flow, "ask")

        def withdrawn(flow: Flow) -> tuple[str, dict]:
            return stalled(flow), {"status": "withdrawn", "reason": "gone"}

        def ended_by_the_operator(flow: Flow) -> tuple[str, dict]:
            ask_id = stalled(flow)
            return ask_id, chose(ask_id, "end")

        for reach, end in ((narration, endings.Broken(endings.Cause.NARRATION_ANSWER_UNKEEPABLE)),
                           (seat, endings.Broken(endings.Cause.OPERATOR_ANSWER_UNKEEPABLE)),
                           (withdrawn, endings.Broken(endings.Cause.DECISION_UNANSWERED)),
                           (ended_by_the_operator, endings.StoppedByOperator())):
            with self.subTest(reach=reach.__name__):
                room = [True]

                def holds(lines: Lines) -> str | None:
                    return None if room[0] or [type(line) for line in lines] == [e.Ended] else "no room"

                state = Path(tempfile.mkdtemp(dir=self.root))
                flow = Flow(Campaigns(state), Prompts("x", "y"), lambda _request: True, holds)
                outcome = flow.open("r", "두 도적", GOAL, endings.Then.STOP, "ko", party, 1.0)
                assert isinstance(outcome, tuple), outcome
                flow.write(outcome)
                request_id, result = reach(flow)
                room[0] = False
                self.assertTrue(flow.deliver(request_id, result, 5.0))
                last = (state / "trpg-table" / "campaigns" / "1" / "log.jsonl").read_text(encoding="utf-8")
                self.assertEqual([event["kind"] for event in json.loads(last.splitlines()[-1])["events"]], ["ended"])
                table = flow.table()
                assert table is not None
                self.assertEqual(table.ended, end)

    def test_a_decision_the_host_ends_with_long_words_ends_broken_and_the_next_campaign_opens(self):
        # The host's words were the broken end's detail, on every tally of it after: 36000 bytes here.
        table = self.fresh()
        self.assertEqual(table.act("open", opening((KEEPER, False)))["status"], "confirmed")
        narration, = table.requests()
        self.assertEqual(table.deliver(narration["request_id"], {"status": "invalid_output"})["isError"], False)
        decision, = table.requests()
        self.assertEqual(table.deliver(decision["request_id"], {"status": "withdrawn", "reason": "가" * 12000})[
            "isError"], False)
        self.assertEqual(table.table()["ended"], {"ending": "broken", "cause": "decision_unanswered"})
        self.assertReadable(table)
        self.assertEqual(table.act("open-2", opening((KEEPER, False)))["status"], "confirmed")

    def test_a_narration_refused_with_long_host_words_still_asks_the_operator(self):
        table = self.fresh()
        self.assertEqual(table.act("open", opening((KEEPER, False)))["status"], "confirmed")
        narration, = table.requests()
        self.assertEqual(table.deliver(narration["request_id"], {"status": "invalid_output", "detail": "가" * 12000})[
            "isError"], False)
        decision, = table.requests()
        self.assertTrue(decision["request_id"].startswith("decision-"))
        self.assertReadable(table)
        self.assertEnds(table)

    def test_a_keeper_turn_that_would_leave_the_replies_past_the_frame_is_refused_with_nothing_written(self):
        # The intent closes the round, and the next narration request, which holds it, cannot fit: the
        # lines end the campaign broken. They were written unmeasured and the reply said nothing was.
        table = self.fresh()
        self.assertEqual(table.act("open", opening((KEEPER, False)))["status"], "confirmed")
        narration, = table.requests()
        self.assertEqual(table.deliver(narration["request_id"], scene())["isError"], False)
        log = table.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        before = log.read_bytes()
        turned = table.keeper(KEEPER, "trpg_turn", {"round": 1, "option": 1, "intent": "가" * 12000})
        self.assertEqual(turned["isError"], True, turned)
        self.assertRegex(turned["structuredContent"]["message"], "would exceed max_reply_bytes.*; nothing was written$")
        self.assertEqual(log.read_bytes(), before)
        self.assertIsNone(table.table()["ended"])
        self.assertReadable(table)
        self.assertEnds(table)

    def largest_scene(self, members: tuple[tuple[str, bool], ...]) -> Table:
        """A table whose scene is the longest the replies take, by halving."""

        def narrated(length: int) -> Table | None:
            table = self.fresh()
            assert table.act("open", opening(*members))["status"] == "confirmed"
            narration, = table.requests()
            assert table.deliver(narration["request_id"], scene("가" * length))["isError"] is False
            return table if table.table()["scene"] is not None else None

        low, high = 1, LIMIT
        largest = narrated(low)
        assert largest is not None
        while low + 1 < high:
            middle = (low + high) // 2
            table = narrated(middle)
            if table is None:
                high = middle
            else:
                largest, low = table, middle
        self.assertGreater(low, 1000)
        return largest

    def test_a_seat_held_back_for_an_answer_too_long_leaves_every_reply_readable(self):
        # The held-back declaration stood in for the answer unmeasured: at the largest scene it took
        # trpg_table past the frame.
        table = self.largest_scene(((OPERATOR, True),))
        ask, = table.requests()
        self.assertTrue(ask["request_id"].startswith("ask-"))
        self.assertEqual(table.deliver(ask["request_id"], declared(ask["request_id"], "가" * 12000, "1"))["isError"],
                         False)
        self.assertReadable(table)
        # Held back, the round closes and the next request holds the scene: past the largest scene the
        # replies take, so the answer ends the campaign on that line alone.
        self.assertEqual(table.table()["ended"], {"ending": "broken", "cause": "operator_answer_unkeepable"})
        self.assertEqual(table.act("open-2", opening((OPERATOR, True)))["status"], "confirmed")

    def test_a_scene_at_the_largest_the_replies_take_still_ends(self):
        table = self.largest_scene(((KEEPER, False), (OPERATOR, True)))
        self.assertReadable(table)
        self.assertEnds(table)

    def test_a_campaign_with_long_words_never_keeps_the_campaigns_after_it_from_opening(self):
        # Campaign 1 is as long as lets a short campaign 2 open after it. Its words stayed on every
        # reply while it was among the last campaigns shown, so campaign 3 was refused for ever.
        def opened(premise: int) -> Table | None:
            table = self.fresh()
            first = table.keeper("trpg-gm", "trpg_open", {"premise": "가" * premise, "goal": GOAL, "language": "ko"})
            if first["isError"]:
                return None
            assert table.act("end-1", {"kind": "end"})["status"] == "confirmed"
            second = table.keeper("trpg-gm", "trpg_open", {"premise": "짧다", "goal": GOAL, "language": "ko"})
            return None if second["isError"] else table

        low, high = 1, LIMIT
        largest = opened(low)
        assert largest is not None
        while low + 1 < high:
            middle = (low + high) // 2
            table = opened(middle)
            if table is None:
                high = middle
            else:
                largest, low = table, middle
        self.assertGreater(low, 1000)
        for campaign in range(2, 2 + 6):
            self.assertEqual(largest.act(f"end-{campaign}", {"kind": "end"})["status"], "confirmed", campaign)
            opened_next = largest.keeper("trpg-gm", "trpg_open", {"premise": "짧다", "goal": GOAL, "language": "ko"})
            self.assertEqual(opened_next["isError"], False, (campaign, opened_next["content"][0]["text"][:200]))
            self.assertReadable(largest)

    def test_an_export_of_a_log_gone_since_the_folders_were_read_is_refused_not_sent_empty(self):
        # A log removed between the read of the folders and the read of the log: nothing is sent.
        table = self.fresh()
        with self.assertRaisesRegex(LogError, r"^the log .* is gone$"):
            table.worker.exported("export-1", table.state / "trpg-table" / "campaigns" / "1" / "log.jsonl")

    # -- a walk -------------------------------------------------------------------

    def test_a_walk_of_long_and_short_writes_leaves_every_reply_readable_and_the_campaign_able_to_end(self):
        lengths = (1, 40, 400, 3000, 9000)
        for seed in range(3):
            with self.subTest(seed=seed):
                rng = random.Random(seed)
                table = self.fresh()

                def words() -> str:
                    return "가" * rng.choice(lengths)

                for step in range(60):
                    read = table.table()
                    listed = table.requests()
                    playing = read.get("campaign") is not None and read.get("ended") is None
                    move = rng.randrange(4)
                    if not playing:
                        table.keeper("trpg-gm", "trpg_open", {"premise": words(), "goal": GOAL, "language": "ko"})
                    elif listed and move < 3:
                        asked = rng.choice(listed)
                        rid = asked["request_id"]
                        if asked["kind"] != "ask":
                            result = rng.choice([scene(words()), {"status": "invalid_output", "detail": words()},
                                                 {"status": "withdrawn", "reason": words()}])
                        elif rid.startswith("decision-"):
                            result = rng.choice([chose(rid, "retry"), chose(rid, "end"),
                                                 {"status": "withdrawn", "reason": words()}])
                        else:
                            result = declared(rid, words(), str(rng.randint(1, 2)))
                        delivered = table.deliver(rid, result)
                        self.assertEqual(delivered["isError"], False, (step, delivered))
                        self.assertEqual(delivered["structuredContent"]["accepted"], True, step)
                    elif move < 2:
                        table.keeper(rng.choice(["brin", "kiri"]), "trpg_turn",
                                     {"round": read["round"], "option": rng.randint(1, 2), "intent": words()})
                    elif move < 3:
                        table.act(f"sit-{step}", {"kind": "sit", "seat": OPERATOR, "name": words()[:80],
                                                  "abilities": SCORES})
                    else:
                        table.act(f"end-{step}", {"kind": "end"})
                    self.assertEqual(table.unreadable(), [], step)
                    if table.table().get("campaign") is not None and table.table().get("ended") is None:
                        self.assertEnds(table)


if __name__ == "__main__":
    unittest.main()
