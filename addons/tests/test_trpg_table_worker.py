"""The trpg-table worker over stdio, as the Lane host runs it: MCP tools in,
structured content out, the log on a state directory that outlives the
worker (addons/trpg-table/server.py)."""
from __future__ import annotations

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import tomllib
import unittest
import urllib.error
import urllib.request

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
SERVER = PACKAGE / "server.py"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))
from themes import THEMES  # noqa: E402
from trpg_table_scenes import DOOR, EPILOGUE, LOCK, written  # noqa: E402

TOOLS = {"lane_observe", "lane_act", "lane_host_requests", "lane_host_result", "lane_call", "lane_tool_effects",
         "trpg_design", "trpg_design_note", "trpg_open", "trpg_resolve", "trpg_table", "trpg_turn"}
EXPORTED = ("trpg_design", "trpg_design_note", "trpg_open", "trpg_resolve", "trpg_table", "trpg_turn")
# Why the host calls the worker's answer a refusal: nothing was written, and the same call is refused again.
REFUSED = {"io.github.jeong-sik/masc.lane.failure": {"class": "workflow_rejection", "effect": "proven_pre_effect"}}
CABLED = {"action_id": "resolve", "refs": [], "subject_key": "trpg-party", "source_event_id": "pb-1",
          "patch_id": "preset-trpg-table", "cable_id": "party-idle-to-gm"}
CONTEXT = {"instance_id": "trpg-table-1", "incarnation": "trpg-table-1"}
SCORES = [{"ability": ability, "score": score}
          for ability, score in {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}.items()]
OPEN = {"kind": "open", "premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko",
        "party": [{"seat": "brin", "name": "브린", "operator": False, "abilities": SCORES},
                  {"seat": "me", "name": "나", "operator": True, "abilities": SCORES}]}
SCENE = written("축축한 지하 감옥", "잠긴 철문")
# A proposal a scenario designer may make with the basic ruleset.
DESIGN = {"premise": "안개 낀 항구", "goal": "등대를 다시 켠다", "reason": "지난 판은 세 라운드에 끝났다", "ruleset": "basic",
          "difficulty": {"tracks": {"goal": 4, "danger": 5, "idle": 1}, "dc": {"low": 10, "high": 15},
                         "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
                         "scene_hp": {"low": -4, "high": -1}}}
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
# A test that hangs on a read is killed after this long.
DEADLINE_SECONDS = 20


def narrated(output: object) -> dict[str, object]:
    """A narration the host answered."""
    return {"status": "answered", "output": output, "slot": SLOT}


def declared(ask_id: str, intent: str, option: str) -> dict[str, object]:
    return {"status": "answered", "responder": {"name": "operator"}, "answered_at": 3.0,
            "answers": [{"question_id": f"{ask_id}intent", "response": {"kind": "wrote", "text": intent}},
                        {"question_id": f"{ask_id}option", "response": {"kind": "chose", "choice_ids": [option]}}]}


class Worker:
    def __init__(self, state: Path, server: Path = SERVER):
        self.process = subprocess.Popen([sys.executable, str(server), "--state-dir", str(state), "--screen-port", "0"],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        text=True, env={**os.environ, "PYTHONPATH": str(PACKAGE.parent)})
        self.watchdog = threading.Timer(DEADLINE_SECONDS, self.process.kill)
        # A worker that dies on start must not hold the suite for the deadline.
        self.watchdog.daemon = True
        self.watchdog.start()
        self.next_id = 0
        try:
            self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "test", "version": "1"}})
        except BaseException:
            self.close()
            raise

    def close(self) -> None:
        self.watchdog.cancel()
        # Restart cases can close once before unittest runs its cleanup.
        # Drain and close both output pipes while waiting for the worker.
        if self.process.stdout is not None and self.process.stdout.closed:
            return
        try:
            self.process.communicate(timeout=DEADLINE_SECONDS)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.communicate()
            raise

    def rpc(self, method: str, params: dict) -> dict:
        self.next_id += 1
        assert self.process.stdin and self.process.stdout
        # Escaped, as the host sends it: a lone surrogate in a test travels as its escape.
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.next_id, "method": method,
                                             "params": params}) + "\n")
        self.process.stdin.flush()
        response = json.loads(self.process.stdout.readline())
        assert response["id"] == self.next_id, response
        return response

    def call(self, name: str, arguments: dict) -> dict:
        return self.rpc("tools/call", {"name": name, "arguments": arguments})["result"]

    def ok(self, name: str, arguments: dict) -> dict:
        result = self.call(name, arguments)
        assert result["isError"] is False, result
        return result["structuredContent"]

    def refused(self, name: str, arguments: dict) -> str:
        result = self.call(name, arguments)
        assert result["isError"] is False, result
        assert result["structuredContent"]["status"] == "failed_before_effect", result
        return result["structuredContent"]["result"]["reason"]

    def observe(self, binding: dict | None = None, sources: list | None = None) -> dict:
        return self.ok("lane_observe", {"context": CONTEXT, "binding": binding or {"sources": []},
                                        "sources": sources or []})

    def act(self, request_id: str, action: dict) -> dict:
        return self.ok("lane_act", {"context": CONTEXT, "request_id": request_id, "action": action})

    def requests(self) -> list[dict]:
        return self.ok("lane_host_requests", {})["requests"]

    def deliver(self, request_id: str, result: dict) -> bool:
        return self.ok("lane_host_result", {"request_id": request_id, "result": result})["accepted"]

    def act_error(self, arguments: dict) -> dict:
        return self.call("lane_act", arguments)

    def keeper(self, name: str, tool: str, arguments: dict) -> dict:
        """A Keeper's call to a tool the table exports, as the host sends it."""
        return self.call("lane_call", {"tool": tool, "arguments": arguments, "caller": {"kind": "keeper", "name": name}})

    @staticmethod
    def lanes(output: dict) -> dict[str, list]:
        table: dict[str, list] = {}
        for row in output["rows"]:
            assert set(row) == {"id", "lane_id", "kind", "title", "observed_at", "subject_id", "clock", "actor",
                                "fields", "evidence", "related_ids"}
            table.setdefault(row["lane_id"], []).append(row)
        return table


class OverStdio(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.worker = Worker(self.state)
        self.addCleanup(self.worker.close)

    def test_only_rpc_requests_reach_the_table(self):
        stdin, stdout = self.worker.process.stdin, self.worker.process.stdout
        assert stdin and stdout
        # Even binding the worker to the wrong context is an effect.
        params = {"name": "lane_act", "arguments": {
            "context": {**CONTEXT, "incarnation": "wrong"}, "request_id": "open", "action": OPEN}}
        for version in ({}, {"jsonrpc": "1.0"}):
            stdin.write(json.dumps({**version, "id": "wrong", "method": "tools/call", "params": params}) + "\n")
            stdin.flush()
            answer = json.loads(stdout.readline())
            self.assertEqual(answer["id"], "wrong")
            self.assertEqual(answer["error"]["code"], -32600)
        # Neither a notification nor a late response may reach dispatch or send a reply.
        stdin.write(json.dumps({"jsonrpc": "2.0", "method": "tools/call", "params": params}) + "\n")
        stdin.write(json.dumps({"jsonrpc": "2.0", "id": "late", "result": {}}) + "\n")
        self.assertEqual(self.worker.requests(), [])
        self.assertEqual(self.worker.act("open", OPEN)["status"], "confirmed")

    def test_invalid_answer_times_leave_the_same_question_pending(self):
        ask_id = self.scene()
        pending = self.worker.requests()
        valid = declared(ask_id, "열쇠를 찾는다", "2")
        stdin, stdout = self.worker.process.stdin, self.worker.process.stdout
        assert stdin and stdout
        for time in ("1e999", "1" + "0" * 399):
            result = {**valid, "answered_at": "time-token"}
            params = {"name": "lane_host_result", "arguments": {"request_id": ask_id, "result": result}}
            request = {"jsonrpc": "2.0", "id": "answer", "method": "tools/call", "params": params}
            stdin.write(json.dumps(request).replace('"time-token"', time) + "\n")
            stdin.flush()
            reply = json.loads(stdout.readline())
            self.assertTrue(reply["result"]["isError"])
            self.assertEqual(self.worker.requests(), pending)
        self.assertTrue(self.worker.deliver(ask_id, valid))
        self.assertEqual(self.worker.requests(), [])

    def test_nonrepresentable_log_time_is_a_read_error(self):
        self.assertEqual(self.worker.act("open", OPEN)["status"], "confirmed")
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        kept = path.read_bytes()
        entry = json.loads(kept)
        entry["events"][0]["at"] = 10 ** 399
        path.write_text(json.dumps(entry) + "\n", encoding="utf-8")
        rejected = self.worker.call("lane_host_requests", {})
        self.assertTrue(rejected["isError"])
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})
        path.write_bytes(kept)
        self.assertEqual(len(self.worker.requests()), 1)

    def test_the_tools_and_an_empty_table(self):
        listed = self.worker.rpc("tools/list", {})["result"]["tools"]
        self.assertEqual({tool["name"] for tool in listed}, TOOLS)
        observe = next(tool for tool in listed if tool["name"] == "lane_observe")
        self.assertEqual(set(observe["outputSchema"]["properties"]), {"rows", "coverage"})
        act = next(tool for tool in listed if tool["name"] == "lane_act")
        alternatives = act["inputSchema"]["properties"]["action"]["oneOf"]
        self.assertEqual([alternative["properties"].get("kind", {}).get("const") for alternative in alternatives],
                         ["open", "declare", "resolve", "sit", "then", "end", "export", None])
        self.assertEqual(alternatives[-1]["properties"]["action_id"], {"type": "string", "const": "resolve"})
        self.assertEqual([choice["const"] for choice in alternatives[0]["properties"]["theme"]["oneOf"]], list(THEMES))
        opened = next(tool for tool in listed if tool["name"] == "trpg_open")
        # An open goes one of two ways, directly or from a design, so only the language is required of both
        # and the worker refuses a call that gives neither way or both (designer RFC §4.4).
        self.assertEqual((opened["inputSchema"]["properties"]["theme"]["enum"], opened["inputSchema"]["required"]),
                         (list(THEMES), ["language"]))
        self.assertEqual((alternatives[0]["required"], "design" in alternatives[0]["properties"]),
                         (["kind", "language", "party"], True))
        # The host keeps these schemas from the worker's start, and a campaign is played by its own ruleset
        # and its own scenes, so no schema names an ability, a score's range or how many choices a scene
        # offers: the table checks them.
        turn = next(tool for tool in listed if tool["name"] == "trpg_turn")
        for option in (turn["inputSchema"]["properties"]["option"], alternatives[1]["properties"]["option"]):
            self.assertEqual((option["type"], option["minimum"], "maximum" in option), ("integer", 1, False))
        for scores in (alternatives[0]["properties"]["party"]["items"]["properties"]["abilities"],
                       alternatives[3]["properties"]["abilities"]):
            self.assertEqual(scores["items"]["properties"]["score"], {"type": "integer"})
            self.assertEqual(scores["items"]["required"], ["ability", "score"])
        # Every tool a Keeper calls is closed, and each is one the manifest exports.
        manifest = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))
        self.assertEqual(manifest["world"]["tools"], {"invocation": "host_context", "export": list(EXPORTED)})
        for name in EXPORTED:
            exported = next(tool for tool in listed if tool["name"] == name)
            self.assertEqual(exported["inputSchema"]["additionalProperties"], False, name)
        self.assertEqual({tool["name"] for tool in listed if tool["name"].startswith("trpg_")}, set(EXPORTED))
        effects = next(tool for tool in listed if tool["name"] == "lane_tool_effects")
        self.assertEqual(effects["inputSchema"]["x-io.github.jeong-sik/masc.observation-effects"], {"version": 1})
        self.assertEqual(self.worker.call("lane_tool_effects", {})["structuredContent"],
                         {"tools": {"trpg_open": "may_change", "trpg_resolve": "may_change", "trpg_table": "reads_only",
                                    "trpg_turn": "may_change", "trpg_design": "may_change",
                                    "trpg_design_note": "may_change"}})
        # An empty table has no rows of its own; the worker still says where its screen is.
        observed = self.worker.observe()
        self.assertEqual((observed["coverage"], list(self.worker.lanes(observed))), ([], ["trpg/screen"]))
        screen = observed["rows"][0]["fields"]
        self.assertEqual(screen["state"], "serving")
        self.assertRegex(screen["text"], r"^http://127\.0\.0\.1:\d+/$")
        with urllib.request.urlopen(screen["text"] + "api/frames?after=0&limit=1", timeout=DEADLINE_SECONDS) as answer:
            self.assertEqual(json.loads(answer.read())["total"], 0)
        self.assertEqual(self.worker.requests(), [])
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})

    def test_the_manifest_says_the_names_the_worker_has(self):
        """The host reads the manifest before the worker runs, so it says the
        worker's lanes, fields and action again."""
        manifest = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))
        tools = {tool["name"]: tool["inputSchema"] for tool in self.worker.rpc("tools/list", {})["result"]["tools"]}
        self.assertIn(manifest["world"]["actions"]["tool"], tools)
        self.assertEqual(tools["lane_observe"]["properties"]["binding"],
                         json.loads(manifest["interface"]["binding_schema"]))
        self.scene()
        self.worker.act("d-1", {"kind": "declare", "seat": "brin", "option": 1, "intent": "문을 찬다"})
        # A proposal and a note for the next campaign show the two design rows.
        proposal = self.worker.keeper("trpg-designer", "trpg_design", DESIGN)["structuredContent"]["proposal"]
        self.worker.keeper("trpg-gm", "trpg_design_note", {"proposal": proposal, "note": "위험 칸이 너무 짧다"})
        lanes = self.worker.lanes(self.worker.observe())
        # Every lane rings an output but the one that says where the screen is.
        self.assertEqual({lane for output in manifest["world"]["outputs"].values() for lane in output["lanes"]},
                         set(lanes) - {"trpg/screen"})
        shown = json.loads(manifest["interface"]["presentation"])
        for reading in shown["readings"]:
            with self.subTest(reading=reading["label"]):
                field, = reading["path"]
                self.assertTrue(all(field in row["fields"] for row in lanes[reading["lane_id"]]))
        button, = shown["actions"]
        row, = lanes[button["lane_id"]]
        pressed = {**button["fixed"], **{name: row["fields"][field] for name, (field,) in button["from_row"].items()}}
        self.assertEqual(self.worker.act("r-1", pressed)["result"], {"round": 1, "closed": True})

    def test_a_round_over_stdio(self):
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-0",
                                                          "action": {"kind": "declare", "seat": "brin", "option": 1, "intent": "문을 찬다"}}),
                         "no campaign is open at this table")
        opened = self.worker.act("open-1", OPEN)
        self.assertEqual(opened["status"], "confirmed")
        # after the open the table shows its characters and its status, and where its screen is
        self.assertEqual((opened["result"]["round"], len(self.worker.lanes(opened["output"]))), (1, 4))
        narration, = self.worker.requests()
        self.assertEqual((narration["kind"], narration["output"]), ("exact_output", "narrate"))
        self.assertIn("game master", narration["system"])
        # The numbers of the prompt are filled in before the host sees it.
        self.assertNotIn("{{", narration["system"])
        self.assertTrue(self.worker.deliver(narration["request_id"], narrated(SCENE)))
        question, = self.worker.requests()
        self.assertEqual(question["kind"], "ask")
        declared = self.worker.act("d-1", {"kind": "declare", "seat": "brin", "option": 1, "intent": "문을 찬다"})
        check = declared["result"]["check"]
        (die,) = check["dice"]
        self.assertEqual((declared["result"]["seat"], check["modifier"], check["dc"], check["total"]),
                         ("brin", 2, 12, die + 2))
        self.assertEqual(check["success"], die + 2 >= 12)
        # The worker refreshes its screen after it answers: once a later request is answered, the frames
        # hold every line of the log, and the newest shows the die it logged.
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})
        url = self.worker.lanes(opened["output"])["trpg/screen"][0]["fields"]["text"]
        with urllib.request.urlopen(url + "api/frames?after=0&limit=100", timeout=DEADLINE_SECONDS) as answer:
            page = json.loads(answer.read())
        written = (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").read_text(encoding="utf-8").splitlines()
        self.assertEqual((page["total"], len(page["frames"])), (len(written), len(written)))
        self.assertEqual([(shown["seat"], shown["value"]) for shown in page["frames"][-1]["dice"]], [("brin", die)])
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-2",
                                                          "action": {"kind": "declare", "seat": "brin", "option": 1, "intent": "다시"}}),
                         "brin already declared this round")
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-3",
                                                          "action": {"kind": "declare", "seat": "brin", "option": 3,
                                                                     "intent": "문을 찬다"}}),
                         "scene 1 offers choices 1 to 2, not 3")
        ask_id = question["request_id"]
        self.assertTrue(self.worker.deliver(ask_id, {
            "status": "answered", "responder": {"name": "operator"}, "answered_at": 5.0,
            "answers": [{"question_id": f"{ask_id}intent", "response": {"kind": "wrote", "text": "열쇠를 찾는다"}},
                        {"question_id": f"{ask_id}option", "response": {"kind": "chose", "choice_ids": ["2"]}}]}))
        resolution, = self.worker.requests()
        self.assertTrue(resolution["request_id"].endswith("-2-1"))
        self.assertFalse(self.worker.deliver(ask_id, {"status": "answered"}))
        observed = self.worker.observe()
        lanes = self.worker.lanes(observed)
        self.assertEqual(sorted(lanes), ["trpg/campaigns", "trpg/characters", "trpg/declarations", "trpg/scene",
                                         "trpg/screen", "trpg/table"])
        identifiers = [row["id"] for row in observed["rows"]]
        self.assertEqual(len(identifiers), len(set(identifiers)))
        # The screen is one row that says where it is; the screen itself is not in the rows.
        self.assertEqual([row["fields"]["state"] for row in lanes["trpg/screen"]], ["serving"])
        status = lanes["trpg/table"][0]["fields"]
        # Every seat has declared round 1 and its resolution is asked for.
        self.assertEqual((status["round"], status["waiting_for"], status["ended"], status["narration_pending"]),
                         (1, [], None, True))
        self.assertEqual([(r["kind"], r["fields"]["round"]) for r in lanes["trpg/scene"]], [("value", 1)])
        self.assertEqual([(r["kind"], r["fields"]["seat"]) for r in lanes["trpg/declarations"]],
                         [("event", "brin"), ("event", "me")])
        self.assertEqual({r["fields"]["seat"]: r["title"] for r in lanes["trpg/characters"]}, {"brin": "브린", "me": "나"})

    def test_a_restarted_worker_carries_on(self):
        self.worker.act("open-1", OPEN)
        before = self.worker.requests()
        exported = self.worker.act("export-1", {"kind": "export"})
        log = base64.b64decode(exported["output"]["artifacts"][0]["data_base64"]).decode("utf-8")
        # One line holds every event of one write.
        self.assertEqual([[event["kind"] for event in json.loads(line)["events"]] for line in log.split("\n") if line],
                         [["campaign_opened", "narration_requested"]])
        self.worker.close()
        again = Worker(self.state)
        self.addCleanup(again.close)
        self.assertEqual(again.requests(), before)

    def test_export_after_a_torn_write_contains_only_the_recovered_rounds(self):
        self.worker.act("open-1", OPEN)
        self.worker.close()
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        committed = path.read_bytes()
        interrupted = committed + b'{"events":[{"kind":"scene_narrated","narration":"\xec\xa0'
        path.write_bytes(interrupted)
        again = Worker(self.state)
        self.addCleanup(again.close)
        exported = again.act("export-after-restart", {"kind": "export"})
        artifact, = exported["output"]["artifacts"]
        self.assertEqual(base64.b64decode(artifact["data_base64"]), committed)
        self.assertEqual(exported["result"]["bytes"], len(committed))
        self.assertEqual(exported["result"]["sha256"], hashlib.sha256(committed).hexdigest())
        self.assertEqual(path.read_bytes(), interrupted)

    def test_an_export_of_a_campaign_whose_log_is_gone_is_refused(self):
        self.worker.act("open-1", OPEN)
        self.worker.act("end-1", {"kind": "end"})
        self.worker.act("open-2", OPEN)
        # The worker has read campaign 1 to its end and keeps its tally: it does not read that folder
        # again, so the log gone since is found as the export reads it.
        self.worker.observe()
        (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").unlink()
        refused = self.worker.act("export-1", {"kind": "export", "campaign": 1})
        self.assertEqual(refused["status"], "failed_before_effect")
        self.assertRegex(refused["result"]["reason"], r"^the log .*/campaigns/1/log\.jsonl is gone$")
        self.assertNotIn("artifacts", refused["output"])

    def test_what_the_worker_refuses(self):
        error = self.worker.act_error({"context": CONTEXT, "action": OPEN})
        self.assertEqual((error["isError"], error["structuredContent"]["status"]), (False, "failed_before_effect"))
        self.assertIsNone(error["structuredContent"]["result"]["request_id"])
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "open-1",
                                                          "action": {**OPEN, "premise": " "}}),
                         "a campaign opens with a premise")
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "open-1",
                                                          "action": {"kind": "retire"}}),
                         "'retire' is not an action of this table")
        # The scores of a party member are the ruleset's abilities, each once and in its range.
        brin = OPEN["party"][0]
        for abilities, problem in (
                (SCORES[:-1], "brin: the scores name con, dex, int, str, wis; basic scores str, dex, con, int, wis, cha"),
                ([*SCORES, SCORES[0]], "brin.abilities names str twice"),
                ([*SCORES[:-1], {"ability": "cha", "score": 19}], "brin: cha is outside basic's scores 3..18"),
                ([*SCORES[:-1], {"ability": "cha"}], "brin.abilities[]: missing fields: score")):
            with self.subTest(problem=problem):
                party = [{**brin, "abilities": abilities}]
                self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "open-1",
                                                                  "action": {**OPEN, "party": party}}), problem)
        # The fields of an action are the ones its schema names for its kind.
        for action, problem in (({"kind": "resolve", "seat": "brin"}, "no such fields: seat"),
                                ({"kind": "declare", "seat": "brin"}, "missing fields: intent, option"),
                                ({"kind": "declare", "seat": "brin", "intent": "문을 찬다", "dice": 20},
                                 "missing fields: option; no such fields: dice")):
            with self.subTest(action=action):
                self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "a-1",
                                                                  "action": action}),
                                 f"{action['kind']}: {problem}")
        bound = self.worker.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []},
                                                  "sources": [{"source_id": "x"}]})
        self.assertEqual((bound["isError"], bound["content"][0]["text"]), (True, "this table binds no sources"))
        unknown = self.worker.call("lane_nothing", {})
        self.assertTrue(unknown["isError"])
        self.assertEqual(self.worker.rpc("no/such/method", {})["error"]["code"], -32601)

    def scene(self) -> str:
        """Open the campaign, narrate the first scene, and name its question."""
        opened = self.worker.act("open-1", OPEN)
        narration, = self.worker.requests()
        assert self.worker.deliver(narration["request_id"], narrated(SCENE))
        return f"ask-{opened['result']['campaign']}-1"

    def opened_by_a_keeper(self) -> None:
        """A game master opens the campaign and the first scene is narrated."""
        self.seen("trpg-gm", "trpg_open", {"premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko"})
        narration, = self.worker.requests()
        assert self.worker.deliver(narration["request_id"], narrated(SCENE))

    def seen(self, name: str, tool: str, arguments: dict) -> dict:
        """What a Keeper's call answered, which must not be an error."""
        reply = self.worker.keeper(name, tool, arguments)
        assert reply["isError"] is False, reply
        return reply["structuredContent"]

    def test_tracks_that_fill_decide_the_end_and_the_epilogue_ends_the_campaign(self):
        """Rounds nobody rolls in raise the danger until it fills. Every write
        after that is measured as if the operator ended the campaign, which
        once the end is decided ends it as decided."""
        self.worker.act("open-1", {**OPEN, "party": OPEN["party"][:1]})
        for round_no in range(1, 11):
            narration, = self.worker.requests()
            self.assertTrue(self.worker.deliver(narration["request_id"], narrated(SCENE)))
            self.assertEqual(self.worker.act(f"r-{round_no}", {"kind": "resolve", "round": round_no})["result"],
                             {"round": round_no, "closed": True})
        epilogue, = self.worker.requests()
        self.assertEqual(sorted(epilogue["schema"]["required"]), ["epilogue", "narration"])
        decided = self.seen("trpg-gm", "trpg_table", {})
        self.assertEqual((decided["decided"], decided["ended"], decided["tracks"]["danger"]["value"]),
                         ("goal_missed", None, 10))
        self.assertEqual(self.worker.keeper("brin", "trpg_turn", {"round": 11, "option": 1, "intent": "문을 찬다"})
                         ["structuredContent"]["message"],
                         "the campaign is decided as goal missed: only its epilogue is left")
        self.assertTrue(self.worker.deliver(epilogue["request_id"], narrated(EPILOGUE)))
        self.assertEqual(self.seen("trpg-gm", "trpg_table", {})["ended"], {"ending": "goal_missed"})
        self.assertEqual(self.worker.requests(), [])

    def test_the_operator_ends_a_campaign_and_a_keeper_opens_the_next(self):
        self.opened_by_a_keeper()
        first = self.seen("trpg-gm", "trpg_table", {})
        self.assertEqual(self.worker.act("e-1", {"kind": "end"})["result"]["ended"],
                         {"ending": "stopped_by_operator"})
        refused = self.worker.keeper("trpg-kiri", "trpg_turn", {"round": 1, "option": 1, "intent": "문을 찬다"})
        self.assertEqual(refused["structuredContent"]["message"], "campaign 1 ended as stopped by operator")
        # The same open as the first is a new request: the campaign number is in its id.
        again = self.seen("trpg-gm", "trpg_open", {"premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko"})
        self.assertNotEqual(again["campaign"], first["campaign"])
        self.assertEqual((again["round"], again["ended"], again["then"]), (0, None, "stop"))
        self.assertTrue((self.state / "trpg-table" / "campaigns" / "2" / "log.jsonl").is_file())
        # Export returns the campaign opened last unless the operator names another that was opened.
        for named, campaign in ((None, 2), (1, 1), (2, 2)):
            with self.subTest(named=named):
                action = {"kind": "export"} if named is None else {"kind": "export", "campaign": named}
                exported = self.worker.act(f"x-{named}", action)["output"]["artifacts"][0]["data_base64"]
                self.assertEqual(base64.b64decode(exported), (self.state / "trpg-table" / "campaigns" / str(campaign)
                                                              / "log.jsonl").read_bytes())
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "x-3",
                                                          "action": {"kind": "export", "campaign": 3}}),
                         "no campaign 3 was opened at this table")

    def test_then_is_stop_unless_it_is_one_of_its_names(self):
        for then in ("later", ["next"]):
            with self.subTest(then=then):
                refused = self.worker.keeper("trpg-gm", "trpg_open", {"premise": "p", "goal": GOAL, "language": "ko",
                                                                      "then": then})
                self.assertEqual(refused["isError"], True)
        self.assertEqual(self.seen("trpg-gm", "trpg_open", {"premise": "p", "goal": GOAL, "language": "ko",
                                                            "then": "next"})["then"], "next")

    def test_keepers_play_without_naming_a_seat_or_reading_a_lane(self):
        empty = self.seen("kiri", "trpg_table", {})
        design = empty.pop("design")
        self.assertEqual(empty, {"campaign": None, "seat": "kiri", "at_the_table": False, "seats_open": False,
                                 "your_turn": False, "campaigns": [], "opens_next": False})
        self.assertEqual({key: design[key] for key in ("next", "designs_next", "waiting", "proposals", "notes")},
                         {"next": 1, "designs_next": False, "waiting": False, "proposals": [], "notes": []})
        opened = self.seen("trpg-gm", "trpg_open", {"premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko",
                                                     "theme": "dungeon"})
        self.assertEqual((opened["seats_open"], opened["party"], opened["narration_pending"], opened["theme"]),
                         (True, [], True, "dungeon"))
        narration, = self.worker.requests()
        assert self.worker.deliver(narration["request_id"], narrated(SCENE))
        # The operator has no seat at a table a Keeper opened, so nobody is asked.
        self.assertEqual(self.worker.requests(), [])
        read = self.worker.keeper("trpg-kiri", "trpg_table", {})
        # A Keeper reads the text of a tool result and nothing else of it. The table is that
        # text: with only a summary there, two production players saw no scene and did not act.
        self.assertEqual((read["isError"], json.loads(read["content"][0]["text"]) == read["structuredContent"]),
                         (False, True))
        seen = read["structuredContent"]
        self.assertEqual((seen["your_turn"], seen["at_the_table"], seen["round"]), (True, False, 1))
        # The scene offers its choices by number, each with what it rolls and puts at stake, and the
        # tracks say how near the goal and the danger stand.
        self.assertEqual(seen["scene"]["options"][1], {"option": 2, **LOCK})
        self.assertEqual(seen["scene"]["options"][0], {"option": 1, **DOOR, "item": None})
        self.assertEqual((seen["tracks"], seen["last_result"], seen["decided"]),
                         ({"goal": {"value": 0, "length": 10}, "danger": {"value": 0, "length": 10}}, None, None))
        # The table tells the Keeper the rules it plays by, in the campaign's language: the abilities a
        # declaration names by id, and the dice a check rolls. No tool schema lists them.
        ruleset = seen["ruleset"]
        self.assertEqual((ruleset["name"], ruleset["title"], ruleset["dice"]), ("basic", "기본", {"count": 1, "sides": 20}))
        self.assertEqual(ruleset["abilities"][:2], [{"id": "str", "name": "힘"}, {"id": "dex", "name": "민첩"}])
        self.assertEqual([ability["id"] for ability in ruleset["abilities"]], ["str", "dex", "con", "int", "wis", "cha"])
        turned = self.seen("trpg-kiri", "trpg_turn", {"round": 1, "option": 2, "intent": "자물쇠를 뜯어본다"})
        you, (declaration,) = turned["you"], turned["declarations"]
        self.assertEqual((turned["at_the_table"], you["seat"], you["declared"], turned["your_turn"]),
                         (True, "trpg-kiri", True, False))
        self.assertEqual(turned["party"], [you])
        modifier = (you["abilities"]["dex"] - 10) // 2
        check = declaration["check"]
        (die,) = check["dice"]
        self.assertEqual((declaration["option"], check["total"], check["success"], check["dc"]),
                         (2, die + modifier, die + modifier >= LOCK["dc"], LOCK["dc"]))
        # The table the host observes has one row for the seat that sat down, as the Keeper's reply has.
        observed = self.worker.observe()
        identifiers = [row["id"] for row in observed["rows"]]
        self.assertEqual(len(identifiers), len(set(identifiers)))
        self.assertEqual([row["subject_id"].rsplit("/", 1)[-1] for row in
                          self.worker.lanes(observed)["trpg/characters"]], ["trpg-kiri"])
        self.assertEqual([member["seat"] for member in self.seen("trpg-kiri", "trpg_table", {})["party"]], ["trpg-kiri"])
        again = self.worker.keeper("trpg-kiri", "trpg_turn", {"round": 1, "option": 2, "intent": "다시 찬다"})
        self.assertEqual((again["isError"], again["structuredContent"], again["_meta"]),
                         (True, {"code": "refused", "message": "trpg-kiri already declared this round"}, REFUSED))
        # A refusal is read the same way: its reason is the text.
        self.assertEqual(again["content"][0]["text"], "trpg-kiri already declared this round")
        # The game master closes the round, and the table that was dealt is dealt again after a restart.
        resolved = self.seen("trpg-gm", "trpg_resolve", {"round": 1})
        self.assertEqual((resolved["round_closed"], resolved["narration_pending"]), (True, True))
        # The closed round is counted: a failed choice cost the seat its hit points.
        counted = self.seen("trpg-kiri", "trpg_table", {})
        lost = -int(LOCK["hp_delta"]) if not check["success"] else 0
        self.assertEqual((counted["you"]["hp"], counted["last_result"]["lost"]),
                         (you["hp"] - lost, [{"seat": "trpg-kiri", "hp": lost}] if lost else []))
        self.worker.close()
        again = Worker(self.state)
        self.addCleanup(again.close)
        self.assertTrue(again.requests()[0]["request_id"].endswith("-2-1"))
        self.assertEqual(again.keeper("trpg-kiri", "trpg_table", {})["structuredContent"]["you"], counted["you"])
        closed = again.keeper("brin", "trpg_turn", {"round": 1, "option": 1, "intent": "문을 찬다"})
        self.assertEqual((closed["isError"], closed["structuredContent"]["message"]),
                         (True, "round 1 is closed: declare in the next scene"))

    def test_a_late_keeper_cannot_declare_or_close_the_next_scene(self):
        self.opened_by_a_keeper()
        viewed = self.seen("kiri", "trpg_table", {})["round"]
        self.worker.act("next", {"kind": "resolve", "round": viewed})
        pending, = self.worker.requests()
        self.assertTrue(self.worker.deliver(pending["request_id"], narrated(SCENE)))
        for caller, tool, args in (
                ("kiri", "trpg_turn", {"round": viewed, "option": 1, "intent": "문을 찬다"}),
                ("gm", "trpg_resolve", {"round": viewed})):
            stale = self.worker.keeper(caller, tool, args)
            self.assertEqual(stale["structuredContent"]["message"], "the table is at round 2, not 1")
        current = self.seen("kiri", "trpg_table", {})
        self.assertEqual((current["party"], current["round_closed"], self.worker.requests()), ([], False, []))
        self.seen("kiri", "trpg_turn", {"round": current["round"], "option": 1, "intent": "살핀다"})
        self.assertTrue(self.seen("gm", "trpg_resolve", {"round": current["round"]})["narration_pending"])

    def test_the_theme_comes_from_the_package_s_list(self):
        refused = f"the theme is one of {', '.join(THEMES)}"
        for tool, arguments in (("trpg_open", {"premise": "두 도적", "goal": GOAL, "language": "ko", "theme": "garden"}),
                                ("trpg_open", {"premise": "두 도적", "goal": GOAL, "language": "ko", "theme": 7})):
            with self.subTest(arguments=arguments):
                reply = self.worker.keeper("trpg-gm", tool, arguments)
                self.assertTrue(reply["isError"], reply)
                self.assertIn("theme", reply["structuredContent"]["message"])
        self.assertEqual(self.worker.keeper("trpg-gm", "trpg_open", {"premise": "두 도적", "goal": GOAL, "language": "ko",
                                                                   "theme": "garden"})["structuredContent"]["message"], refused)
        # The operator names it the same way.
        self.assertEqual(self.worker.refused("lane_act", {
            "context": CONTEXT, "request_id": "open-x", "action": {
                "kind": "open", "premise": "premise", "goal": GOAL, "language": "ko", "party": [], "theme": "garden"}}), refused)
        opened = self.worker.act("open-1", {"kind": "open", "premise": "두 도적이 감옥에서 깨어난다", "goal": GOAL, "language": "ko",
                                           "party": [], "theme": "space"})
        self.assertEqual(opened["status"], "confirmed")
        self.assertEqual(self.seen("trpg-gm", "trpg_table", {})["theme"], "space")

    def test_what_a_keeper_is_refused(self):
        self.opened_by_a_keeper()
        for tool, arguments, message in (
                ("trpg_table", {"seat": "kiri"}, "trpg_table arguments: no such fields: seat"),
                ("trpg_turn", {"round": 1, "intent": "문을 찬다"},
                 "trpg_turn arguments: missing fields: option"),
                ("trpg_turn", {"round": 1, "option": 3, "intent": "문을 찬다"}, "scene 1 offers choices 1 to 2, not 3"),
                ("trpg_turn", {"round": 1, "option": "1", "intent": "문을 찬다"}, "option must be an integer"),
                ("trpg_open", {"premise": "또 하나의 캠페인", "goal": GOAL, "language": "ko"}, "campaign 1 is being played: one campaign at a time"),
                ("trpg_resolve", {}, "trpg_resolve arguments: missing fields: round"),
                ("trpg_resolve", {"round": True}, "round must be an integer"),
                ("trpg_retire", {}, "'trpg_retire' is not a tool of this table")):
            with self.subTest(tool=tool, arguments=arguments):
                reply = self.worker.keeper("kiri", tool, arguments)
                self.assertEqual((reply["isError"], reply["structuredContent"], reply["_meta"]),
                                 (True, {"code": "refused", "message": message}, REFUSED))
        # Only a Keeper has a seat. Another caller is refused before anything is read.
        for caller in ({"kind": "anonymous"}, {"kind": "operator"}, {"kind": "host_actor", "name": "brin"}):
            with self.subTest(caller=caller):
                reply = self.worker.call("lane_call", {"tool": "trpg_table", "arguments": {}, "caller": caller})
                self.assertEqual((reply["isError"], reply["structuredContent"]["message"], reply["_meta"]),
                                 (True, "a Keeper identity is required", REFUSED))

    def test_a_caller_that_is_not_named_as_a_keeper_is_refused_and_the_worker_lives(self):
        for caller in ("\ud800", "BRIN", "brin ", "a" * 129, "", "브린", "brin\n"):
            with self.subTest(caller=caller):
                reply = self.worker.keeper(caller, "trpg_table", {})
                self.assertEqual((reply["isError"], reply["structuredContent"], reply["_meta"]),
                                 (True, {"code": "refused", "message": "the caller is not named as a Keeper is"}, REFUSED))
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})
        # The table binds no source, so a verified webhook delivery is not for it.
        reply = self.worker.call("lane_call", {"tool": "trpg_table", "arguments": {},
                                              "caller": {"kind": "keeper", "name": "brin"}, "webhook_event_id": "wh-1"})
        self.assertEqual(reply["structuredContent"]["message"], "this table binds no sources")

    def test_the_operator_takes_a_seat_at_a_table_a_keeper_opened(self):
        self.opened_by_a_keeper()
        seated = self.worker.act("sit-1", {"kind": "sit", "seat": "me", "name": "나", "abilities": SCORES})
        self.assertEqual(seated["result"], {"seat": "me", "joined": True})
        question, = self.worker.requests()
        self.assertEqual(question["kind"], "ask")
        self.assertEqual(self.worker.lanes(self.worker.observe())["trpg/characters"][0]["title"], "나")
        ask_id = question["request_id"]
        assert self.worker.deliver(ask_id, {
            "status": "answered", "responder": {"name": "operator"}, "answered_at": 5.0,
            "answers": [{"question_id": f"{ask_id}intent", "response": {"kind": "wrote", "text": "열쇠를 찾는다"}},
                        {"question_id": f"{ask_id}option", "response": {"kind": "chose", "choice_ids": ["2"]}}]})
        # The operator's declaration closes nothing at this table: the round closes when it is told to.
        self.assertEqual(self.worker.requests(), [])
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "r-0",
                                                          "action": {"kind": "resolve", "round": 2}}),
                         "the table is at round 1, not 2")
        self.assertEqual(self.worker.act("r-1", {"kind": "resolve", "round": 1})["result"], {"round": 1, "closed": True})
        self.assertTrue(self.worker.requests()[0]["request_id"].endswith("-2-1"))
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "sit-2",
                                                          "action": {"kind": "sit", "seat": "guest", "name": "손님",
                                                                     "abilities": SCORES}}),
                         "the operator takes one seat at most")

    def test_a_cable_into_the_table_closes_the_round_and_does_nothing_else(self):
        self.opened_by_a_keeper()
        self.seen("trpg-kiri", "trpg_turn", {"round": 1, "option": 2, "intent": "자물쇠를 뜯어본다"})
        # The body of in.act:<action_id> is the host's: an id and pointers, never words.
        closed = self.worker.act("patchbay:0123456789abcdef", CABLED)
        self.assertEqual(closed["result"], {"round": 1, "closed": True})
        self.assertTrue(self.worker.requests()[0]["request_id"].endswith("-2-1"))
        for broken in ({**CABLED, "action_id": "open"}, {"action_id": "resolve"}, {**CABLED, "premise": "말"}):
            with self.subTest(broken=broken):
                self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "patchbay:next",
                                                                  "action": broken}),
                                 "a cable into this table can only close the round: in.act:resolve")

    def narrow(self, max_reply_bytes: int) -> Path:
        """The worker of a copy of this package whose replies must fit [max_reply_bytes]."""
        copy = self.state / "narrow"
        shutil.copytree(PACKAGE, copy, ignore=shutil.ignore_patterns("__pycache__"))
        manifest = copy / "lane.toml"
        source = manifest.read_text(encoding="utf-8")
        old = tomllib.loads(source)["resources"]["max_reply_bytes"]
        source = source.replace(f"max_reply_bytes = {old}", f"max_reply_bytes = {max_reply_bytes}")
        self.assertEqual(tomllib.loads(source)["resources"]["max_reply_bytes"], max_reply_bytes)
        manifest.write_text(source, encoding="utf-8")
        return copy / "server.py"

    def test_protocol_errors_and_tool_lists_fit_the_wire_with_an_escaped_id(self):
        limit = 1000
        worker = Worker(self.state, self.narrow(limit))
        self.addCleanup(worker.close)
        stdin, stdout = worker.process.stdin, worker.process.stdout
        assert stdin and stdout
        for method, params, code in [("tools/list", {}, -32603), ("tools/call", [], -32602)]:
            # The full error does not fit. The same code with an empty message fits exactly.
            error = {"jsonrpc": "2.0", "id": '한"\\', "error": {"code": code, "message": ""}}
            rpc_id = error["id"] + "x" * (limit - len((json.dumps(error, ensure_ascii=False) + "\n").encode()))
            stdin.write(json.dumps({"jsonrpc": "2.0", "id": rpc_id, "method": method, "params": params}) + "\n")
            stdin.flush()
            line = stdout.readline()
            self.assertEqual(len(line.encode()), limit)
            self.assertEqual(json.loads(line), {**error, "id": rpc_id})
        self.assertEqual(worker.rpc("ping", {})["result"], {})

    def test_a_declaration_with_text_the_log_cannot_keep_is_refused_and_the_worker_lives(self):
        ask_id = self.scene()
        # The round does not close on this declaration: kiri and the operator still owe one.
        refused = self.worker.call("lane_act", {"context": CONTEXT, "request_id": "d-1", "action": {
            "kind": "declare", "seat": "brin", "option": 1, "intent": "문을 \ud800 찬다"}})["structuredContent"]
        self.assertEqual(refused["status"], "failed_before_effect")
        self.assertIn("text the log cannot keep", refused["result"]["reason"])
        self.assertNotIn("trpg/declarations", self.worker.lanes(self.worker.observe()))
        self.assertEqual([r["request_id"] for r in self.worker.requests()], [ask_id])
        declared = self.worker.act("d-2", {"kind": "declare", "seat": "brin", "option": 1, "intent": "문을 찬다"})
        self.assertEqual(declared["status"], "confirmed")

    def test_a_narration_with_text_the_log_cannot_keep_goes_to_the_operator_once(self):
        self.worker.act("open-1", OPEN)
        narration, = self.worker.requests()
        bad = narrated({**SCENE, "narration": "축축한 \ud800 감옥"})
        self.assertEqual(self.worker.deliver(narration["request_id"], bad), True)
        # Before, every delivery of the same result failed again and the host brought it for ever.
        self.assertFalse(self.worker.deliver(narration["request_id"], bad))
        decision, = self.worker.requests()
        self.assertEqual(decision["kind"], "ask")
        self.assertIn("text the log cannot keep", decision["questions"][0]["prompt"])

    def test_a_log_that_cannot_be_read_is_an_error_reply_and_the_worker_lives(self):
        self.worker.act("open-1", OPEN)
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        path.write_text(path.read_text(encoding="utf-8") + '{"kind": "future_event"}\n', encoding="utf-8")
        for name, arguments in (("lane_observe", {"context": CONTEXT, "binding": {"sources": []}, "sources": []}),
                                ("lane_host_requests", {})):
            reply = self.worker.call(name, arguments)
            self.assertEqual(reply["isError"], True)
            self.assertTrue(reply["content"][0]["text"].startswith("the table's log cannot be read: line 2 of "),
                            reply["content"][0]["text"])
        refused = self.worker.call("lane_act", {"context": CONTEXT, "request_id": "d-1", "action": {
            "kind": "declare", "seat": "brin", "option": 1, "intent": "문을 찬다"}})["structuredContent"]
        self.assertEqual((refused["status"], refused["output"]), ("failed_before_effect", None))
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})

    def test_a_log_that_cannot_be_opened_is_an_error_reply_and_the_worker_and_its_screen_answer_on(self):
        self.worker.act("open-1", OPEN)
        address = self.worker.lanes(self.worker.observe())["trpg/screen"][0]["fields"]["text"]
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        kept = path.with_name("kept.jsonl")
        path.rename(kept)
        # Opening a folder fails with an OSError for whoever runs the test, as a log without permissions does.
        path.mkdir()
        reply = self.worker.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []}, "sources": []})
        self.assertEqual(reply["isError"], True)
        self.assertIn(str(path), reply["content"][0]["text"])
        # The worker read the log for its screen after that answer, and answers on.
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})
        with self.assertRaises(urllib.error.HTTPError) as refused:
            urllib.request.urlopen(address + "api/frames?after=0&limit=1", timeout=DEADLINE_SECONDS)
        with refused.exception as answer:
            self.assertEqual((answer.code, str(path) in json.loads(answer.read())["problem"]), (500, True))
        path.rmdir()
        kept.rename(path)
        self.assertIn("trpg/characters", self.worker.lanes(self.worker.observe()))
        with urllib.request.urlopen(address + "api/frames?after=0&limit=100", timeout=DEADLINE_SECONDS) as answer:
            self.assertEqual(json.loads(answer.read())["total"], len(path.read_text(encoding="utf-8").splitlines()))

    def test_a_worker_started_on_a_log_it_cannot_open_answers(self):
        with tempfile.TemporaryDirectory() as other:
            (Path(other) / "trpg-table" / "campaigns" / "1" / "log.jsonl").mkdir(parents=True)
            # The worker answers initialize as it starts; one that read its screen's log first and died would not.
            worker = Worker(Path(other))
            try:
                reply = worker.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []}, "sources": []})
                self.assertEqual(reply["isError"], True)
                self.assertEqual(worker.rpc("ping", {})["result"], {})
            finally:
                worker.close()

    def test_a_reply_too_large_for_the_frame_is_refused_before_anything_is_written(self):
        # The opening reply takes about 2100 bytes, and the refusal, with the screen's row, about 620.
        narrow = Worker(self.state, self.narrow(1000))
        self.addCleanup(narrow.close)
        refused = narrow.call("lane_act", {"context": CONTEXT, "request_id": "open-1", "action": OPEN})["structuredContent"]
        self.assertEqual((refused["status"], refused["result"]["reason"]),
                         ("failed_before_effect", "the table's rows would exceed max_reply_bytes; nothing was written"))
        self.assertFalse((self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").exists())

    def test_no_write_leaves_trpg_table_too_large_to_read(self):
        # Each campaign's premise is on trpg_table twice, as text and as structuredContent, for as long as
        # the campaign is among the last ones shown: opens are refused before the answer outgrows the frame.
        narrow = Worker(self.state, self.narrow(20000))
        self.addCleanup(narrow.close)
        refused = 0
        for campaign in range(6):
            opened = narrow.keeper("trpg-gm", "trpg_open", {"premise": f"{campaign} " + "가" * 1500, "goal": GOAL,
                                                            "language": "ko"})
            read = narrow.keeper("trpg-kiri", "trpg_table", {})
            self.assertEqual(read["isError"], False, read)
            if opened["isError"]:
                self.assertRegex(opened["structuredContent"]["message"],
                                 "would exceed max_reply_bytes( once the campaign ends)?; nothing was written$")
                refused += 1
                break
            self.assertEqual(narrow.act(f"end-{campaign}", {"kind": "end"})["status"], "confirmed")
        self.assertEqual(refused, 1)

    def test_a_scene_the_replies_cannot_hold_is_refused_and_the_campaign_still_ends(self):
        # A scene of 12000 characters would leave trpg_table near 76000 bytes. The answer goes the way a
        # refused narration goes, and the operator ends the campaign through the question it asks.
        narrow = Worker(self.state, self.narrow(60000))
        self.addCleanup(narrow.close)
        self.assertEqual(narrow.act("open-1", OPEN)["status"], "confirmed")
        narration, = narrow.requests()
        self.assertTrue(narrow.deliver(narration["request_id"], narrated({**SCENE, "narration": "가" * 12000})))
        decision, = narrow.requests()
        self.assertEqual(decision["questions"][0]["prompt"], "trpg_table would exceed max_reply_bytes")
        self.assertEqual(narrow.keeper("trpg-kiri", "trpg_table", {})["isError"], False)
        self.assertTrue(narrow.deliver(decision["request_id"], {
            "status": "answered", "responder": {"name": "operator"}, "answered_at": 5.0,
            "answers": [{"question_id": f"{decision['request_id']}-choice",
                         "response": {"kind": "chose", "choice_ids": ["end"]}}]}))
        read = narrow.keeper("trpg-kiri", "trpg_table", {})
        self.assertEqual((read["isError"], read["structuredContent"]["ended"]),
                         (False, {"ending": "stopped_by_operator"}))

    def test_the_operator_ends_a_campaign_left_as_large_as_a_write_may_leave_it(self):
        # An open is measured with the end that may follow it, so the largest premise the table takes
        # still ends, and leaves a table the host and every Keeper read. Each try starts on its own
        # state: an accepted open would move the bound for the next. The table ended is the one the
        # search last took, not one opened again: an open measures the time it is written at, whose
        # text may be longer a moment later.
        server = self.narrow(30000)

        def opened(premise: int) -> Worker | None:
            worker = Worker(Path(tempfile.mkdtemp(dir=self.state)), server)
            if not worker.keeper("trpg-gm", "trpg_open", {"premise": "가" * premise, "goal": GOAL,
                                                           "language": "ko"})["isError"]:
                return worker
            worker.close()
            return None

        low, high, largest = 1, 30000, opened(1)
        assert largest is not None
        while low + 1 < high:
            middle = (low + high) // 2
            worker = opened(middle)
            if worker is None:
                high = middle
            else:
                largest.close()
                largest, low = worker, middle
        self.addCleanup(largest.close)
        self.assertGreater(low, 1000)
        self.assertEqual(largest.act("end", {"kind": "end"})["status"], "confirmed")
        # The widest reader: a Keeper not at the table, under the longest name a seat takes.
        self.assertEqual(largest.keeper("k" * 128, "trpg_table", {})["isError"], False)
        self.assertEqual(largest.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []},
                                                       "sources": []})["isError"], False)

if __name__ == "__main__":
    unittest.main()
