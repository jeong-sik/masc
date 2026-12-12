"""Drive the shipped worker over its MCP stdio port."""
import hashlib
import json
from pathlib import Path
import sys
import unittest

from stdio_fixture import run_stdio


WORKER = Path(__file__).resolve().parents[1] / "shared-folders" / "server.py"
CONTEXT = {"instance_id": "test", "incarnation": "test"}
OBSERVE = ("lane_observe", {"context": CONTEXT, "binding": {"sources": []}, "sources": []})


def act(key):
    return ("lane_act", {"context": CONTEXT, "request_id": key, "action": {
        "kind": "inspect", "source": "studio", "name": "original.bin"}})


def exchange(steps):
    lines = [json.dumps({"jsonrpc": "2.0", "id": index, "method": "tools/call",
                         "params": {"name": name, "arguments": args}})
             for index, (name, args) in enumerate(steps)]
    proc = run_stdio([sys.executable, "-B", str(WORKER)], input="\n".join(lines) + "\n")
    return [json.loads(line)["result"]["structuredContent"] for line in proc.stdout.splitlines()]


class SharedFolders(unittest.TestCase):
    def test_an_action_queued_during_read_cannot_replace_the_terminal_observation(self):
        for result in [{"status": "not_allowed"}, {"status": "ok", "bytes": 3,
                        "sha256": hashlib.sha256(b"abc").hexdigest(), "content_base64": "YWJj"}]:
            with self.subTest(status=result["status"]):
                first, delivered, second, idle, final, third = exchange([
                    act("a"), ("lane_host_result", {"request_id": "a", "result": result}),
                    act("b"), ("lane_host_requests", {}), OBSERVE, act("c")])
                self.assertEqual(first["result"], {"queued": True})
                self.assertTrue(delivered["accepted"])
                self.assertEqual(second["status"], "failed_before_effect")
                self.assertEqual(second["output"]["rows"][0]["fields"]["request_id"], "a")
                self.assertEqual(idle["requests"], [])
                self.assertEqual(final["rows"][0]["subject_id"], "a")
                self.assertEqual(final["rows"][0]["fields"]["request_id"], "a")
                self.assertEqual(final["rows"][0]["fields"]["status"], result["status"])
                self.assertNotIn("content_base64", json.dumps(final))
                self.assertEqual(third["result"], {"queued": True})
                self.assertEqual(third["output"]["rows"][0]["fields"]["request_id"], "c")
