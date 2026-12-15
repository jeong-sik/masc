"""The worker exchanges connection state, never browser media."""

import concurrent.futures
from http.client import HTTPConnection
import json
from pathlib import Path
import subprocess
import sys
import tomllib
import unittest

CAM = Path(__file__).resolve().parents[1] / "camera"
sys.path.insert(0, str(CAM))
from preview import Preview, Conflict  # noqa: E402
from local import listen  # noqa: E402


class LocalPreview(unittest.TestCase):
    def setUp(self):
        self.now = 901.
        self.camera = Preview(9999, lambda: self.now)

    def command(self, event, **data):
        return self.camera.event({"event": event, **data})

    def consent(self):
        state = self.camera.snapshot()
        return {"epoch": state["epoch"], "revision": state["revision"]}

    def test_a_request_expires_without_a_permission_or_device(self):
        asked = self.camera.ask("request_preview")
        self.assertEqual(asked["result"], {"state": "requested"})
        consent = self.consent()
        self.now += 119
        self.assertEqual(self.camera.ask("request_preview"), asked)
        self.now += 1
        self.assertEqual(self.camera.snapshot()["state"], "expired")
        with self.assertRaises(Conflict):
            self.command("start", **consent)
        self.assertIsNone(self.camera.owner)

    def test_cancel_decline_and_new_worker_invalidate_a_stale_click(self):
        for cause in ("disconnect", "decline", "restart"):
            self.camera.ask("request_preview")
            consent = self.consent()
            if cause == "restart":
                self.camera = Preview(9999)
                self.camera.revision = consent["revision"]
            elif cause == "disconnect":
                self.assertEqual(self.camera.ask("disconnect")["result"]["state"], "cancelled")
            else:
                self.assertEqual(self.command("decline", **consent)["state"], "declined")
            with self.assertRaises(Conflict):
                self.command("start", **consent)

    def test_only_one_preview_can_claim_the_same_request(self):
        consent = self.consent()

        def attempt(_):
            try:
                return self.command("start", **consent)["lease"]
            except Conflict:
                return None
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as threads:
            leases = list(filter(None, threads.map(attempt, range(16))))
        self.assertEqual(len(leases), 1)
        self.assertEqual(self.camera.snapshot()["state"], "opening")
        self.assertNotIn("lease", self.camera.snapshot())
        self.assertEqual(self.command("playing", lease=leases[0])["state"], "live")
        state = self.camera.observe()
        self.assertNotIn(leases[0], str(state))
        self.assertEqual(self.camera.ask("request_preview")["output"], state)
        for _ in range(4):
            self.now += 10
            self.command("keep", lease=leases[0])
            self.assertEqual(self.camera.observe(), state)

    def test_disconnection_waits_for_the_tab_and_never_confirms_a_late_grant(self):
        lease = self.command("start", **self.consent())["lease"]
        self.assertEqual(self.camera.ask("disconnect")["result"], {"state": "stopping"})
        self.assertEqual(self.command("playing", lease=lease)["state"], "stopping")
        self.assertEqual(self.command("stopped", lease=lease)["state"], "stopped")
        other = self.command("start", **self.consent())["lease"]
        with self.assertRaises(Conflict):
            self.command("playing", lease=lease)
        self.command("playing", lease=other)
        self.camera.ask("disconnect")
        self.now += 15
        self.assertEqual(self.camera.snapshot()["state"], "unconfirmed")
        with self.assertRaises(Conflict):
            self.command("keep", lease=other)

    def test_no_device_metadata_or_camera_payload(self):
        owner = self.command("start", **self.consent())["lease"]
        for key in ["frame", "audio", "deviceId", "label", "user"]:
            with self.assertRaises(ValueError):
                self.command("playing", lease=owner, **{key: "data"})
        self.assertEqual(self.camera.snapshot()["state"], "opening")
        self.command("denied", lease=owner)
        self.assertEqual(self.camera.snapshot()["state"], "denied")


class LocalControls(unittest.TestCase):
    def test_only_local_ui_protocol_and_origin(self):
        server = listen(0)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        host = f"127.0.0.1:{server.server_port}"
        origin = f"http://{host}"

        def request(path, expected, body=None, **headers):
            conn = HTTPConnection(host, timeout=4)
            self.addCleanup(conn.close)
            conn.request("POST" if body else "GET", path, body,
                         {"Content-Type": "application/json", **headers})
            value = conn.getresponse()
            self.assertEqual(value.status, expected)
            self.assertEqual(value.getheader("Cache-Control"), "no-store")
            self.assertIn("microphone=()", value.getheader("Permissions-Policy"))
            self.assertIn("frame-ancestors 'none'", value.getheader("Content-Security-Policy"))
            return value.read()
        for path in ["/", "/camera.js", "/camera.css"]:
            request(path, 200)
        request("/server.py", 404)
        request("/state", 403, Host="other.invalid")
        request("/state", 403, **{"Sec-Fetch-Site": "cross-site"})
        snap = json.loads(request("/state", 200))
        body = json.dumps({"event": "start", "revision": snap["revision"], "epoch": snap["epoch"]})
        request("/event", 403, body)
        request("/event", 403, body, Origin="https://other.invalid")
        request("/event", 413, "x" * 257, Origin=origin)
        request("/event", 400, '{"event":"frame"}', Origin=origin)
        request("/event", 200, body, Origin=origin)
        request("/event", 409, body, Origin=origin)
        self.assertNotIn("lease", json.loads(request("/state", 200)))


class Ports(unittest.TestCase):
    def test_mcp_status_and_patchbay_action_envelope(self):
        manifest = tomllib.loads((CAM / "lane.toml").read_text())
        self.assertEqual(manifest["world"]["outputs"]["connection"]["lanes"], ["camera/status"])
        self.assertEqual(json.loads(manifest["interface"]["binding_schema"])["required"], ["sources"])
        tool = manifest["world"]["actions"]["tool"]
        context = {"instance_id": "test", "incarnation": "test"}
        action = {"action_id": tool, "subject_key": "slot", "source_event_id": "cue",
                  "refs": [{"id": "origin", "kind": "addon_output", "revision_digest": "version"}],
                  "cable_id": "cable", "patch_id": "patch"}
        requests = [("initialize", {}), ("tools/list", {})]

        def submit(name, **fields):
            args = {"context": context, **fields}
            requests.append(("tools/call", {"name": name, "arguments": args}))

        submit("lane_observe", binding={"sources": []}, sources=[])
        submit(tool, request_id="ask", action=action)
        submit("lane_observe", binding={"sources": []}, sources=[])
        submit(tool, request_id="bad", action={**action, "image": "unexpected"})
        submit(tool, request_id="other", action=action, context={"instance_id": "a", "incarnation": "b"})
        submit(tool, request_id="stop", action={"action_id": "disconnect"})
        submit("lane_observe", binding={"sources": ["a"]}, sources=[])
        lines = [json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
                 for i, (method, params) in enumerate(requests)]
        proc = subprocess.run([sys.executable, "-B", "server.py", "--port", "0"],
                              cwd=CAM, text=True, capture_output=True, timeout=12, check=True,
                              input="\n".join(lines) + "\n")
        for private in ("origin", "unexpected", "lease", "epoch", "slot", "deviceId"):
            self.assertNotIn(private, proc.stdout)
        replies = [json.loads(line)["result"] for line in proc.stdout.splitlines()]
        self.assertEqual([t["name"] for t in replies[1]["tools"]], ["lane_observe", tool])
        self.assertEqual(replies[0]["serverInfo"]["version"], manifest["revision"])
        data = [r.get("structuredContent") for r in replies]
        self.assertEqual(data[2]["rows"][0]["fields"]["state"], "idle")
        self.assertEqual(data[3]["result"]["state"], "requested")
        self.assertEqual(data[3]["output"], data[4])
        self.assertEqual(data[5]["status"], "failed_before_effect")
        self.assertTrue(replies[6]["isError"])
        self.assertEqual(data[7]["result"]["state"], "cancelled")
        self.assertTrue(replies[8]["isError"])


if __name__ == "__main__":
    unittest.main()
