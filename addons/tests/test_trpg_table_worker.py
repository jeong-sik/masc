"""The trpg-table worker over stdio, as the Lane host runs it: MCP tools in,
structured content out, the log on a state directory that outlives the
worker (addons/trpg-table/server.py)."""
from __future__ import annotations

import base64
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

SERVER = Path(__file__).resolve().parents[1] / "trpg-table" / "server.py"
TOOLS = {"lane_observe", "lane_act", "lane_host_requests", "lane_host_result"}
CONTEXT = {"instance_id": "trpg-table-1", "incarnation": "trpg-table-1"}
SCORES = {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}
OPEN = {"kind": "open", "premise": "두 도적이 감옥에서 깨어난다", "language": "ko",
        "party": [{"seat": "brin", "name": "브린", "operator": False, "abilities": SCORES},
                  {"seat": "me", "name": "나", "operator": True, "abilities": SCORES}]}
SCENE = {"narration": "축축한 지하 감옥", "situation": "잠긴 철문", "dc": 12, "prompt": "무엇을 합니까",
         "effects": [], "ended": False}
# A test that hangs on a read is killed after this long.
DEADLINE_SECONDS = 20


class Worker:
    def __init__(self, state: Path):
        self.process = subprocess.Popen([sys.executable, str(SERVER), "--state", str(state)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        text=True)
        self.watchdog = threading.Timer(DEADLINE_SECONDS, self.process.kill)
        # A worker that dies on start must not hold the suite for the deadline.
        self.watchdog.daemon = True
        self.watchdog.start()
        self.next_id = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "test", "version": "1"}})

    def close(self) -> None:
        self.watchdog.cancel()
        assert self.process.stdin
        self.process.stdin.close()
        self.process.wait(timeout=DEADLINE_SECONDS)

    def rpc(self, method: str, params: dict) -> dict:
        self.next_id += 1
        assert self.process.stdin and self.process.stdout
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.next_id, "method": method,
                                             "params": params}, ensure_ascii=False) + "\n")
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

    def test_the_tools_and_an_empty_table(self):
        listed = self.worker.rpc("tools/list", {})["result"]["tools"]
        self.assertEqual({tool["name"] for tool in listed}, TOOLS)
        observe = next(tool for tool in listed if tool["name"] == "lane_observe")
        self.assertEqual(set(observe["outputSchema"]["properties"]), {"rows", "coverage"})
        act = next(tool for tool in listed if tool["name"] == "lane_act")
        kinds = [alternative["properties"]["kind"]["const"] for alternative in act["inputSchema"]["properties"]
                 ["action"]["oneOf"]]
        self.assertEqual(kinds, ["open", "declare", "export"])
        self.assertEqual(self.worker.observe(), {"rows": [], "coverage": []})
        self.assertEqual(self.worker.requests(), [])
        self.assertEqual(self.worker.rpc("ping", {})["result"], {})

    def test_a_round_over_stdio(self):
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-0",
                                                          "action": {"kind": "declare", "seat": "brin", "intent": "문을 찬다",
                                                                     "ability": "str"}}),
                         "no campaign is open at this table")
        opened = self.worker.act("open-1", OPEN)
        self.assertEqual(opened["status"], "confirmed")
        self.assertEqual((opened["result"]["round"], len(self.worker.lanes(opened["output"]))), (1, 1))
        narration, = self.worker.requests()
        self.assertEqual((narration["kind"], narration["output"]), ("exact_output", "narrate"))
        self.assertIn("game master", narration["system"])
        self.assertTrue(self.worker.deliver(narration["request_id"], {"status": "answered", "output": SCENE}))
        question, = self.worker.requests()
        self.assertEqual(question["kind"], "ask")
        declared = self.worker.act("d-1", {"kind": "declare", "seat": "brin", "intent": "문을 찬다", "ability": "str"})
        check = declared["result"]["check"]
        self.assertEqual((declared["result"]["seat"], check["modifier"], check["dc"], check["total"]),
                         ("brin", 2, 12, check["die"] + 2))
        self.assertEqual(check["success"], check["die"] + 2 >= 12)
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-2",
                                                          "action": {"kind": "declare", "seat": "brin", "intent": "다시",
                                                                     "ability": "str"}}),
                         "brin already declared this round")
        self.assertEqual(self.worker.refused("lane_act", {"context": CONTEXT, "request_id": "d-3",
                                                          "action": {"kind": "declare", "seat": "brin", "intent": "문을 찬다",
                                                                     "ability": "luck"}}),
                         "ability must be one of str, dex, con, int, wis, cha")
        ask_id = question["request_id"]
        self.assertTrue(self.worker.deliver(ask_id, {
            "status": "answered", "responder": {"name": "operator"}, "answered_at": 5.0,
            "answers": [{"question_id": f"{ask_id}intent", "response": {"kind": "wrote", "text": "열쇠를 찾는다"}},
                        {"question_id": f"{ask_id}ability", "response": {"kind": "chose", "choice_ids": ["int"]}}]}))
        resolution, = self.worker.requests()
        self.assertTrue(resolution["request_id"].endswith("-2-1"))
        self.assertFalse(self.worker.deliver(ask_id, {"status": "answered"}))
        lanes = self.worker.lanes(self.worker.observe())
        self.assertEqual(sorted(lanes), ["trpg/characters", "trpg/declarations", "trpg/scene"])
        self.assertEqual([(r["kind"], r["fields"]["round"]) for r in lanes["trpg/scene"]], [("value", 1)])
        self.assertEqual([(r["kind"], r["fields"]["seat"]) for r in lanes["trpg/declarations"]],
                         [("event", "brin"), ("event", "me")])
        self.assertEqual({r["fields"]["seat"]: r["title"] for r in lanes["trpg/characters"]}, {"brin": "브린", "me": "나"})

    def test_a_restarted_worker_carries_on(self):
        self.worker.act("open-1", OPEN)
        before = self.worker.requests()
        exported = self.worker.act("export-1", {"kind": "export"})
        log = base64.b64decode(exported["output"]["artifacts"][0]["data_base64"]).decode("utf-8")
        self.assertEqual([json.loads(line)["kind"] for line in log.split("\n") if line], ["campaign_opened", "narration_requested"])
        self.worker.close()
        again = Worker(self.state)
        self.addCleanup(again.close)
        self.assertEqual(again.requests(), before)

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
        bound = self.worker.call("lane_observe", {"context": CONTEXT, "binding": {"sources": []},
                                                  "sources": [{"source_id": "x"}]})
        self.assertEqual((bound["isError"], bound["content"][0]["text"]), (True, "this table binds no sources"))
        unknown = self.worker.call("lane_nothing", {})
        self.assertTrue(unknown["isError"])
        self.assertEqual(self.worker.rpc("no/such/method", {})["error"]["code"], -32601)


if __name__ == "__main__":
    unittest.main()
