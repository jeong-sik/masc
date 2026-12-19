"""Feature tests cross the same MCP subprocess boundary as the Add-on host."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from stdio_fixture import run_stdio
import sys
import tempfile
import unittest


ADDONS = Path(__file__).resolve().parents[1]
ROW_FIELDS = {"id", "lane_id", "kind", "title", "observed_at", "subject_id", "clock",
              "actor", "fields", "evidence", "related_ids"}


def digest(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


def reference(name: str, content: str = "fixture") -> dict:
    return {"uri": f"artifact://test/{name}", "sha256": digest(content)}


def source(observations: list[dict], *, source_id: str = "browser", incarnation: str = "session-1",
           complete: bool = True, detail: str | None = None) -> dict:
    return {"source_id": source_id, "incarnation": incarnation, "cursor": "offset:42",
            "complete": complete, "detail": detail, "observations": observations}


class ProtocolCase(unittest.TestCase):
    def call(self, package: str, binding: dict, sources: list[dict], *, cwd=None, expected_summary=None):
        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                "protocolVersion": "2025-06-18", "clientInfo": {"name": "test", "version": "1"},
                "capabilities": {}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                "name": "lane_observe", "arguments": {"binding": binding, "sources": sources}}}]
        proc = run_stdio([sys.executable, str(ADDONS / package / "server.py")],
                              input="".join(json.dumps(r) + "\n" for r in requests),
                              text=True, capture_output=True, check=True, timeout=10, cwd=cwd)
        self.assertEqual(proc.stderr, "")
        responses = [json.loads(line) for line in proc.stdout.splitlines()]
        self.assertEqual([r["id"] for r in responses], [1, 2, 3])
        tool = responses[1]["result"]["tools"][0]
        self.assertEqual(tool["name"], "lane_observe")
        self.assertEqual(set(tool["outputSchema"]["properties"]), {"rows", "coverage"})
        result = responses[2]["result"]
        if result["isError"]:
            return result
        output = result["structuredContent"]
        self.assertEqual(result["content"][0]["type"], "text")
        if expected_summary is None:
            self.assertEqual(output, json.loads(result["content"][0]["text"]))
        else:
            summary = expected_summary(output) if callable(expected_summary) else expected_summary
            self.assertEqual(result["content"][0]["text"], summary)
        self.assertEqual(set(output), {"rows", "coverage"})
        for row in output["rows"]:
            self.assertEqual(set(row), ROW_FIELDS)
            self.assertIn(row["kind"], {"event", "value", "relation"})
        return output


class MsxLayer(ProtocolCase):
    def test_optional_incarnation_follows_machine_without_merging_clocks(self):
        captures = [{"id": "capture", "kind": "capture", "observed_at": 1002,
                     "actor": None, "evidence": [], "machine_id": "workspace-msx",
                     "incarnation": run, "frame": frame, "screen": reference(run), "input_cursor": None,
                     "input_ledger": None}
                    for run, frame in (("history-A", 50), ("history-B", 0))]
        for binding in ({"machine_id": "workspace-msx"},
                        {"machine_id": "workspace-msx", "incarnation": None}):
            output = self.call("msx-observer", binding,
                [source([capture], incarnation=capture["incarnation"]) for capture in captures])
            self.assertTrue(all(row["fields"]["matches_binding"] for row in output["rows"]))
            self.assertNotEqual(output["rows"][0]["clock"]["domain"], output["rows"][1]["clock"]["domain"])
            self.assertEqual([row["clock"]["value"] for row in output["rows"]], ["50", "0"])

    def test_snapshots_preserve_machine_state_and_incarnation_clock(self):
        with tempfile.TemporaryDirectory() as path:
            screenshot = Path(path) / "frame.png"
            screenshot.write_bytes(b"captured pixels")
            before = screenshot.read_bytes()
            screen_ref = {"uri": screenshot.as_uri(), "sha256": hashlib.sha256(before).hexdigest()}
            captures = [{"id": "capture-1", "kind": "capture", "observed_at": 1002,
                         "actor": None, "evidence": [reference("capture-1")],
                         "machine_id": "game", "incarnation": run, "frame": frame,
                         "screen": screen_ref, "input_cursor": "input:4", "input_ledger": None}
                        for run, frame in (("load-1", 12345), ("load-2", 0))]
            sources = [source([capture], source_id="msx", incarnation=capture["incarnation"])
                       for capture in captures]
            output = self.call("msx-observer", {"machine_id": "game", "incarnation": "load-2"},
                               sources, cwd=path)
            self.assertEqual(screenshot.read_bytes(), before)
            self.assertEqual(sorted(p.name for p in Path(path).iterdir()), ["frame.png"])
            self.assertEqual([r["clock"]["value"] for r in output["rows"]], ["12345", "0"])
            self.assertEqual([r["clock"]["domain"] for r in output["rows"]],
                             ["msx/game/load-1/frame", "msx/game/load-2/frame"])
            self.assertEqual([r["fields"]["matches_binding"] for r in output["rows"]], [False, True])
            self.assertNotEqual(output["rows"][0]["id"], output["rows"][1]["id"])
            self.assertTrue(all(r["actor"] is None for r in output["rows"]))

    def test_input_history_reference_is_retained_without_inventing_inputs(self):
        input_bytes = ''.join(json.dumps({"who": "Alice", "key": "space", "edge": edge,
                                         "frame": frame}) + '\n'
                              for edge, frame in [("down", 10), ("up", 11)])
        capture = {"id": "capture-inputs", "kind": "capture", "observed_at": 1002,
                   "actor": None, "evidence": [], "machine_id": "game",
                   "incarnation": "machine-A", "frame": 20, "screen": reference("screen"),
                   "input_cursor": "2", "input_ledger": {"format": "msx-input-jsonl-sequence",
                   "entry_count": 2, "evidence": {"uri": "lane-sequence:" + digest(input_bytes), "sha256": digest(input_bytes)}}}
        binding = {"machine_id": "game"}
        result = self.call("msx-observer", binding, [source([capture])])
        row, = result["rows"]
        self.assertEqual(row["lane_id"], "msx/frame")
        self.assertIsNone(row["actor"])
        self.assertEqual(row["fields"]["input_ledger"], capture["input_ledger"])
        self.assertIn(capture["input_ledger"]["evidence"], row["evidence"])
        absent = {**capture, "input_ledger": None}
        empty = {**capture, "input_cursor": "0", "input_ledger": {
                 "format": "msx-input-jsonl-sequence", "entry_count": 0, "evidence": {"uri": "lane-sequence:" + digest("empty-node"), "sha256": digest("empty-node")}}}
        for observation in [absent, empty]:
            output = self.call("msx-observer", binding, [source([observation])])
            self.assertEqual(output["rows"][0]["fields"]["input_ledger"], observation["input_ledger"])
        for change in [{"entry_count": -1}, {"entry_count": True}, {"entry_count": 3},
                       {"format": "unknown"}, {"evidence": None},
                       {"evidence": reference("not-host-owned")}]:
            invalid = {**capture, "input_ledger": {**capture["input_ledger"], **change}}
            self.assertTrue(self.call("msx-observer", binding, [source([invalid])])["isError"])
        missing = {key: value for key, value in capture.items() if key != "input_ledger"}
        self.assertTrue(self.call("msx-observer", binding, [source([missing])])["isError"])

    def test_foreign_records_are_visible_as_coverage_not_fabricated_frames(self):
        output = self.call("msx-observer", {"machine_id": "game", "incarnation": "load-1"},
                           [source([{"kind": "keeper", "turn": 15}], complete=False,
                                   detail="snapshot unavailable")])
        self.assertEqual(output["rows"], [])
        self.assertFalse(output["coverage"][0]["complete"])
        self.assertIn("keeper", output["coverage"][0]["detail"])


if __name__ == "__main__":
    unittest.main()
