"""Real stdio package boundary; no HTTP, secret store, or Keeper is exercised."""
import json
from pathlib import Path
import sys
import tempfile
import shutil
import unittest
from stdio_fixture import run_stdio

ADDONS = Path(__file__).resolve().parents[1]
PACKAGE = ADDONS / "webhook"
CONTEXT = {"instance_id": "fixture", "incarnation": "fixture"}


class WebhookPackage(unittest.TestCase):
    def run_worker(self, requests):
        # Use the documented standalone package layout, not repository imports.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for source in (PACKAGE / "server.py", ADDONS / "protocol.py"):
                shutil.copyfile(source, root / source.name)
            reply = run_stdio([sys.executable, str(root / "server.py")], cwd=root,
                              input="\n".join(json.dumps(r) for r in requests) + "\n")
        return [json.loads(line) for line in reply.stdout.splitlines()]

    def test_host_owned_ports_and_unbound_send(self):
        replies = self.run_worker([
            {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                "name": "send", "arguments": {"context": CONTEXT, "request_id": "same-request",
                "action": {"destination": "https://untrusted.example", "keeper": "other", "secret": "synthetic-only"}}}},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                "name": "lane_observe", "arguments": {"context": CONTEXT, "binding": {"sources": []}, "sources": []}}}])
        self.assertEqual([tool["name"] for tool in replies[0]["result"]["tools"]], ["lane_observe", "send"])
        action = replies[1]["result"]["structuredContent"]
        self.assertEqual(action["status"], "failed_before_effect")
        self.assertEqual(action["output"]["rows"], [])
        self.assertNotIn("synthetic-only", json.dumps(action))
        observation = replies[2]["result"]["structuredContent"]
        self.assertEqual(observation["rows"], [])
        self.assertFalse(observation["coverage"][0]["complete"])

    def test_worker_cannot_accept_external_ingress(self):
        reply, = self.run_worker([{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "lane_observe", "arguments": {"context": CONTEXT, "binding": {"sources": []},
            "sources": [{"payload": {"actor": "operator"}}]}}}])
        self.assertIn("error", reply)


if __name__ == "__main__":
    unittest.main()
