"""The game master and a scenario designer agree the next campaign through
the table's tools, over the worker's stdio as the host drives it
(designer RFC §3, §4, §5)."""
from __future__ import annotations

from collections.abc import Callable
import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import tomllib
from types import ModuleType
import unittest

from test_trpg_table_worker import CONTEXT, DESIGN, GOAL, PACKAGE, SCENE, Worker, narrated

GM, DESIGNER = "trpg-gm", "trpg-designer"
OPENED = {"premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko", "then": "design"}
# What the package's own lane.toml lets a reply hold.
MOST = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))["resources"]["max_reply_bytes"]


def package_server() -> ModuleType:
    """The worker's module, under a name no other add-on's server.py takes."""
    spec = importlib.util.spec_from_file_location("trpg_table_server", PACKAGE / "server.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


server = package_server()


class Agreed(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.worker = self.started(self.state)

    def started(self, state: Path, server: Path | None = None) -> Worker:
        worker = Worker(state) if server is None else Worker(state, server)
        self.addCleanup(worker.close)
        return worker

    def seen(self, name: str, tool: str, arguments: dict, worker: Worker | None = None) -> dict:
        reply = (worker or self.worker).keeper(name, tool, arguments)
        assert reply["isError"] is False, reply
        return reply["structuredContent"]

    def refused(self, name: str, tool: str, arguments: dict) -> str:
        reply = self.worker.keeper(name, tool, arguments)
        assert reply["isError"] is True, reply
        return reply["structuredContent"]["message"]

    def design(self) -> dict:
        return self.seen(GM, "trpg_table", {})["design"]

    def rows(self) -> dict[str, list]:
        return self.worker.lanes(self.worker.observe())

    def played_and_ended(self) -> None:
        """Campaign 1 opens asking for a design next, its first scene is told,
        and the operator ends it."""
        self.seen(GM, "trpg_open", OPENED)
        narration, = self.worker.requests()
        assert self.worker.deliver(narration["request_id"], narrated(SCENE))
        assert self.worker.act("end-1", {"kind": "end"})["status"] == "confirmed"

    def test_the_game_master_notes_a_proposal_and_opens_the_next_campaign_from_the_one_after(self):
        self.played_and_ended()
        design = self.design()
        self.assertEqual((design["next"], design["designs_next"], design["waiting"], design["proposals"]),
                         (2, True, True, []))
        self.assertEqual(self.seen(GM, "trpg_table", {})["opens_next"], True)
        self.assertEqual({lane for lane in self.rows() if lane.startswith("trpg/design")}, set())

        first = self.seen(DESIGNER, "trpg_design", DESIGN)
        self.assertEqual(first, {"proposal": "2-1", "campaign": 2})
        self.assertEqual(self.design()["waiting"], False)
        row, = self.rows()["trpg/design"]
        self.assertEqual((row["fields"]["proposal"], row["fields"]["by"], row["fields"]["difficulty"]),
                         ("2-1", DESIGNER, DESIGN["difficulty"]))

        self.seen(GM, "trpg_design_note", {"proposal": "2-1", "note": "위험 칸이 목표 칸보다 길어 지난 판과 같다"})
        self.assertEqual(self.design()["waiting"], True)
        note, = self.rows()["trpg/design-notes"]
        self.assertEqual((note["fields"]["proposal"], note["fields"]["notes"]), ("2-1", 1))
        # The game master's note leaves the proposal row as it was, so it does not wake the game master.
        self.assertEqual(self.rows()["trpg/design"], [row])

        shorter = {**DESIGN, "difficulty": {**DESIGN["difficulty"], "tracks": {"goal": 4, "danger": 4, "idle": 1}}}
        self.assertEqual(self.seen(DESIGNER, "trpg_design", shorter)["proposal"], "2-2")
        design = self.design()
        self.assertEqual(([p["proposal"] for p in design["proposals"]], [n["proposal"] for n in design["notes"]],
                          design["waiting"]), (["2-2", "2-1"], ["2-1"], False))

        opened = self.seen(GM, "trpg_open", {"design": "2-2", "language": "ko", "then": "design"})
        self.assertEqual((opened["premise"], opened["goal"], opened["ruleset"]["name"]),
                         (DESIGN["premise"], DESIGN["goal"], "basic"))
        self.assertEqual(opened["tracks"], {"goal": {"value": 0, "length": 4}, "danger": {"value": 0, "length": 4}})
        line = json.loads((self.state / "trpg-table" / "campaigns" / "2" / "log.jsonl").read_text().splitlines()[0])
        self.assertEqual([event["kind"] for event in line["events"]][:3],
                         ["campaign_opened", "design_applied", "narration_requested"])
        self.assertEqual(line["events"][1]["proposal"], "2-2")
        # The scene is asked for within the design's narrowed difficulty.
        narration, = self.worker.requests()
        dc = narration["schema"]["properties"]["options"]["items"]["properties"]["dc"]
        self.assertEqual((dc["minimum"], dc["maximum"]),
                         (DESIGN["difficulty"]["dc"]["low"], DESIGN["difficulty"]["dc"]["high"]))
        # Campaign 2's tally names the proposal its ruleset is narrowed by; campaign 1 opened directly.
        self.assertEqual([(c["number"], c["design"]) for c in self.seen(GM, "trpg_table", {})["campaigns"]],
                         [(2, "2-2"), (1, None)])
        self.assertEqual({row["fields"]["number"]: row["fields"]["design"] for row in self.rows()["trpg/campaigns"]},
                         {2: "2-2", 1: None})
        # The next number is 3 now: campaign 2's proposals and notes leave the rows.
        self.assertEqual(self.design()["next"], 3)
        self.assertEqual({lane for lane in self.rows() if lane.startswith("trpg/design")}, set())

    def test_a_proposal_or_note_out_of_place_is_refused_naming_why(self):
        self.played_and_ended()
        wide = {**DESIGN, "difficulty": {**DESIGN["difficulty"], "scene_hp": {"low": -11, "high": 0}}}
        for tool, arguments, message in (
            ("trpg_design", wide, "difficulty.scene_hp -11..0 reaches past basic's -10..0"),
            ("trpg_design", {**DESIGN, "goal": "첫째 줄\n둘째 줄"}, "goal is one line of text"),
            ("trpg_design", {**DESIGN, "ruleset": "gone"}, "ruleset"),
            # Left out, the next campaign would be played by the default rules whatever the last one was.
            ("trpg_design", {key: value for key, value in DESIGN.items() if key != "ruleset"}, "ruleset"),
            ("trpg_design", {**DESIGN, "difficulty": {**DESIGN["difficulty"], "extra": 1}}, "difficulty fields"),
            ("trpg_design_note", {"proposal": "2-1", "note": "짚을 곳"}, "proposal 2-1 is not in the design log"),
            ("trpg_design_note", {"proposal": "two", "note": "짚을 곳"}, "such as 4-2"),
            # Read as a number, an id this long would stop the worker in int().
            ("trpg_design_note", {"proposal": "1" * 4301 + "-1", "note": "짚을 곳"}, "9 digits at most"),
            ("trpg_open", {"design": "1" * 4301 + "-1", "language": "ko"}, "9 digits at most"),
            ("trpg_open", {"design": "2-1", "premise": "p", "language": "ko"}, "takes no premise"),
            ("trpg_open", {"premise": "p", "language": "ko"}, "needs goal"),
            ("trpg_open", {"design": "2-1", "language": "ko"}, "design 2-1 is not in the design log"),
        ):
            with self.subTest(tool=tool, message=message):
                self.assertIn(message, self.refused(DESIGNER if tool == "trpg_design" else GM, tool, arguments))
        self.assertFalse((self.state / "trpg-table" / "designs" / "log.jsonl").exists())
        self.seen(DESIGNER, "trpg_design", DESIGN)
        self.seen(DESIGNER, "trpg_design", DESIGN)
        # A note on 2-1 after 2-2 would read as one before it, and the game master could not tell who spoke last.
        self.assertIn("proposal 2-2 followed 2-1; a note goes to the latest proposal",
                      self.refused(GM, "trpg_design_note", {"proposal": "2-1", "note": "짚을 곳"}))
        self.seen(GM, "trpg_open", {"design": "2-1", "language": "ko"})
        # 2-1 is for campaign 2, which is open now: a note goes to proposals for campaign 3.
        self.assertIn("notes go to proposals for campaign 3",
                      self.refused(GM, "trpg_design_note", {"proposal": "2-1", "note": "짚을 곳"}))

    def test_a_proposal_made_while_a_campaign_is_played_is_for_the_one_after(self):
        self.seen(GM, "trpg_open", OPENED)
        self.assertEqual(self.seen(DESIGNER, "trpg_design", DESIGN)["proposal"], "2-1")
        design = self.design()
        self.assertEqual((design["next"], design["designs_next"], design["waiting"]), (2, False, False))
        self.assertIn("one campaign at a time", self.refused(GM, "trpg_open", {"design": "2-1", "language": "ko"}))

    def test_the_operator_opens_from_a_design_too(self):
        self.played_and_ended()
        self.seen(DESIGNER, "trpg_design", DESIGN)
        both = self.worker.call("lane_act", {"context": CONTEXT, "request_id": "open-2", "action": {
            "kind": "open", "design": "2-1", "goal": GOAL, "language": "ko", "party": []}})["structuredContent"]
        self.assertEqual(both["status"], "failed_before_effect")
        self.assertIn("takes no goal", both["result"]["reason"])
        opened = self.worker.call("lane_act", {"context": CONTEXT, "request_id": "open-2", "action": {
            "kind": "open", "design": "2-1", "language": "ko", "party": []}})["structuredContent"]
        self.assertEqual(opened["status"], "confirmed")
        self.assertEqual(self.seen(GM, "trpg_table", {})["goal"], DESIGN["goal"])
        # The open's own reply is of campaign 3, the next to open now, which has no proposal yet.
        self.assertEqual([row["lane_id"] for row in opened["output"]["rows"] if row["lane_id"].startswith("trpg/design")],
                         [])

    def test_a_campaign_that_opens_the_next_directly_asks_for_no_design(self):
        self.seen(GM, "trpg_open", {**OPENED, "then": "next"})
        narration, = self.worker.requests()
        self.assertTrue(self.worker.deliver(narration["request_id"], narrated(SCENE)))
        self.assertEqual(self.worker.act("end-1", {"kind": "end"})["status"], "confirmed")
        design = self.design()
        self.assertEqual((design["next"], design["designs_next"], design["waiting"]), (2, False, False))
        self.assertEqual(self.seen(GM, "trpg_table", {})["opens_next"], True)

    def test_a_design_log_that_cannot_be_read_stops_the_designs_and_the_campaigns_go_on(self):
        self.broken_design_log_stops_only_the_designs(
            lambda log: log.write_text('{"kind": "design_rejected"}\n', encoding="utf-8"), "design_rejected")

    def test_a_design_log_the_system_cannot_open_stops_the_designs_as_a_bad_line_does(self):
        # A folder where the file goes: reading it fails in the system, not in a line.
        self.broken_design_log_stops_only_the_designs(lambda log: log.mkdir(), "Errno")

    def broken_design_log_stops_only_the_designs(self, broken: Callable[[Path], object], said: str) -> None:
        self.seen(GM, "trpg_open", OPENED)
        designs = self.state / "trpg-table" / "designs"
        designs.mkdir(parents=True)
        broken(designs / "log.jsonl")
        design = self.design()
        self.assertIn(said, design["unreadable"])
        self.assertEqual(self.worker.observe()["rows"][0]["lane_id"], "trpg/table")
        narration, = self.worker.requests()
        self.assertTrue(self.worker.deliver(narration["request_id"], narrated(SCENE)))
        refused = self.worker.keeper(DESIGNER, "trpg_design", DESIGN)
        self.assertEqual(refused["isError"], True)
        self.assertIn("the design log cannot be read", refused["structuredContent"]["message"])
        self.assertIn(said, refused["structuredContent"]["message"])
        self.assertEqual(refused["structuredContent"]["message"].count("the design log cannot be read"), 1)
        # The campaign ended asking for a design it cannot read: the next one waits, as with none.
        self.assertEqual(self.worker.act("end-1", {"kind": "end"})["status"], "confirmed")
        design = self.design()
        self.assertEqual((design["designs_next"], design["waiting"], design["proposals"]), (True, True, []))
        # The operator's Open from a design says why, as the game master's tool does.
        opened = self.worker.act("open-2", {"kind": "open", "design": "2-1", "language": "ko", "party": []})
        self.assertEqual(opened["status"], "failed_before_effect")
        self.assertRegex(opened["result"]["reason"], f"^the design log cannot be read: .*{said}")

    def test_a_proposal_the_replies_cannot_hold_is_refused_and_nothing_is_written(self):
        narrow = self.state / "narrow"
        shutil.copytree(PACKAGE, narrow, ignore=shutil.ignore_patterns("__pycache__", ".ruff_cache"))
        manifest = narrow / "lane.toml"
        manifest.write_text(manifest.read_text(encoding="utf-8").replace(
            "max_reply_bytes = 4194304", "max_reply_bytes = 30000"), encoding="utf-8")
        state = self.state / "narrow-state"
        worker = self.started(state, narrow / "server.py")
        self.seen(GM, "trpg_open", OPENED, worker)
        refused = worker.keeper(DESIGNER, "trpg_design", {**DESIGN, "goal": "가" * 6000})
        self.assertEqual(refused["isError"], True)
        self.assertRegex(refused["structuredContent"]["message"],
                         "would exceed max_reply_bytes( once the campaign ends)?; nothing was written$")
        self.assertFalse((state / "trpg-table" / "designs" / "log.jsonl").exists())
        self.assertEqual(self.seen(DESIGNER, "trpg_design", DESIGN, worker)["proposal"], "2-1")
        self.assertEqual(worker.act("end-1", {"kind": "end"})["status"], "confirmed")



class Measured(unittest.TestCase):
    """What the worker measures a design write with, read in process: the
    stdio worker cannot be asked what it measured."""

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        stdio = Worker(self.state)
        self.addCleanup(stdio.close)
        self.stdio = stdio
        opened = stdio.keeper(GM, "trpg_open", OPENED)
        assert opened["isError"] is False, opened
        narration, = stdio.requests()
        assert stdio.deliver(narration["request_id"], narrated(SCENE))

    def worker(self, most: int):  # -> server.Worker, a type of the module loaded above
        prompts = server.Prompts(server.template_of((PACKAGE / "prompts" / "narrate.md").read_text(encoding="utf-8")),
                                 server.draws.prompt_of((PACKAGE / "prompts" / "draw.md").read_text(encoding="utf-8")))
        return server.Worker(server.Campaigns(self.state), prompts, most, dict)

    def proposed(self) -> object:
        made = self.worker(MOST).flow.propose(DESIGNER, 1.0, DESIGN["premise"], DESIGN["goal"], DESIGN["ruleset"],
                                              server.difficulty_of(DESIGN["difficulty"], "difficulty"), DESIGN["reason"])
        return server.design_step(self.worker(MOST).flow.read_designs(), made)

    def test_a_proposal_is_measured_with_each_end_after_it(self):
        designs = self.proposed()
        # The least max_reply_bytes the replies hold the design log in as written leaves no room for the end.
        snapshot = self.worker(MOST).flow.snapshot()
        low, high = 1, MOST
        while low < high:
            middle = (low + high) // 2
            low, high = (low, middle) if self.worker(middle).overflow(snapshot, designs, ()) is None else (middle + 1, high)
        self.assertRegex(self.worker(low).room((), designs) or "", "would exceed max_reply_bytes once the campaign ends$")
        self.assertIsNone(self.worker(MOST).room((), designs))

    def test_a_write_is_measured_with_the_design_slot_the_table_serves_after_it(self):
        before = self.worker(MOST)
        table = before.flow.table()
        ended = (server.e.Ended(server.ending(table, server.ESCAPES[0]), table.at),)
        projected = server.TableView(before.flow.snapshot().after(ended), before.flow.designs_now())
        measured = projected.keeper(GM)["design"]
        self.assertEqual(self.stdio.act("end-1", {"kind": "end"})["status"], "confirmed")
        after = self.worker(MOST)
        served = server.TableView(after.flow.snapshot(), after.flow.designs_now()).keeper(GM)["design"]
        self.assertEqual((measured, served["designs_next"], served["waiting"]), (served, True, True))


if __name__ == "__main__":
    unittest.main()
