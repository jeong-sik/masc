"""One lane_observe call over the same MCP subprocess boundary as the Add-on host.

Not a test file: scripts/ci/addon-tests-each-file.sh runs test_*.py, and a
file with no test would fail it. test_lane_addon_composition imports it."""

from __future__ import annotations

import json
from pathlib import Path
from stdio_fixture import run_stdio
import sys
import unittest


ADDONS = Path(__file__).resolve().parents[1]
ROW_FIELDS = {"id", "lane_id", "kind", "title", "observed_at", "subject_id", "clock",
              "actor", "fields", "evidence", "related_ids"}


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


if __name__ == "__main__":
    unittest.main()
