"""The worker exchanges connection state, never browser media."""

import concurrent.futures
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
from pathlib import Path
import queue
import secrets
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import unittest

CAM = Path(__file__).resolve().parents[1] / "camera"
sys.path.insert(0, str(CAM))
sys.path.append(str(CAM.parent))
from preview import Preview, Conflict  # noqa: E402
from local import listen  # noqa: E402
import changes  # noqa: E402
from protocol import stable_id  # noqa: E402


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
        click = {"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate",
                 "Sec-Fetch-Dest": "document", "Sec-Fetch-User": "?1"}
        request("/", 200, **click)
        request("/state", 403, **click)
        request("/", 403, **{**click, "Sec-Fetch-Dest": "iframe"})
        snap = json.loads(request("/state", 200))
        body = json.dumps({"event": "start", "revision": snap["revision"], "epoch": snap["epoch"]})
        request("/event", 403, body)
        request("/event", 403, body, Origin="https://other.invalid")
        request("/event", 413, "x" * 257, Origin=origin)
        request("/event", 400, '{"event":"frame"}', Origin=origin)
        request("/event", 200, body, Origin=origin)
        request("/event", 409, body, Origin=origin)
        self.assertNotIn("lease", json.loads(request("/state", 200)))


class Changes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "lane-webhooks" / "sample" / "report" / "signing"
        self.path.parent.mkdir(parents=True, mode=0o700)
        self.path.parent.parent.chmod(0o700)
        self.key = secrets.token_hex(32).encode()
        self.path.write_bytes(self.key)
        self.path.chmod(0o600)

    def test_identifiers_match_the_hosts_webhook_components(self):
        for install, name in (("camera_2", "changes.v1"), ("camera", "Changes"),
                              ("Camera-Studio", "active-1"), ("camera", "input_1")):
            key = self.path.parents[2] / install / name / "signing"
            port = changes.ConnectionPort(key, 9000)
            self.assertEqual((port.installation, port.binding), (install, name))
        for install, name in (("..", "change"), ("a", ".."), ("camera", "a?b"),
                              ("camera#two", "status"), ("camera.two", "status"), ("ca m", "port")):
            with self.assertRaises(ValueError):
                changes.ConnectionPort(self.path.parents[2] / install / name / "signing", 9000)
        with self.assertRaises(ValueError):
            changes.ConnectionPort(Path("/lane-webhooks/signing"), 9000)

    def test_only_a_private_file_for_the_selected_port(self):
        port = changes.ConnectionPort(self.path, 9000)
        self.path.chmod(0o644)
        with self.assertRaises(ValueError):
            port.send({"epoch": "fake", "revision": 1, "state": "stopped"})
        self.path.unlink()
        self.path.symlink_to(self.path.parent)
        with self.assertRaises(OSError):
            port.send({"epoch": "fake", "revision": 1, "state": "stopped"})

    def test_local_signed_state_is_not_an_observation_poll(self):
        seen = queue.Queue()
        key = self.key
        class Host(BaseHTTPRequestHandler):
            first = True

            def log_message(self, *args):
                pass

            def do_POST(self):
                raw = self.rfile.read(int(self.headers["Content-Length"]))
                valid = self.headers["X-MASC-Signature"] == "sha256=" + hmac.digest(key, raw, "sha256").hex()
                seen.put((self.path, valid, raw))
                did = json.loads(raw)["delivery_id"]
                event_id = "webhook:" + stable_id("lane-webhook-event-v1", "sample", "report", did)
                self.send_response(202)
                self.end_headers()
                if Host.first:
                    Host.first = False
                    event_id = "different-receipt"
                self.wfile.write(json.dumps({"state": "already_retained", "event_id": event_id}).encode())

        http = ThreadingHTTPServer(("127.0.0.1", 0), Host)
        self.addCleanup(http.server_close)
        self.addCleanup(http.shutdown)
        threading.Thread(target=http.serve_forever, daemon=True).start()
        port = changes.ConnectionPort(self.path, http.server_port)
        p = Preview(19473)
        thread = threading.Thread(target=changes.publish, args=(p, port), kwargs={"retry": 0.03}, daemon=True)
        self.addCleanup(thread.join, 5)
        self.addCleanup(p.close)
        thread.start()

        def receive(state, revision):
            path, valid, raw = seen.get(timeout=5)
            self.assertTrue(valid)
            self.assertEqual(path, "/api/v1/lane-webhooks/sample/report")
            decoded = json.loads(raw)
            self.assertEqual(set(decoded), {"delivery_id", "payload"})
            self.assertEqual(decoded["payload"], {"state": state, "revision": revision})
            self.assertNotIn(p.epoch.encode(), raw)
            return raw
        self.assertEqual(receive("idle", 0), receive("idle", 0))
        p.ask("request_preview")
        receive("requested", 1)
        p.event({"event": "decline", "epoch": p.epoch, "revision": 1})
        receive("declined", 2)
        lease = p.event({"event": "start", "epoch": p.epoch, "revision": 2})["lease"]
        receive("opening", 3)
        p.event({"event": "playing", "lease": lease})
        self.assertNotIn(lease.encode(), receive("live", 4))
        p.event({"event": "keep", "lease": lease})
        p.ask("disconnect")
        receive("stopping", 5)
        p.event({"event": "stopped", "lease": lease})
        receive("stopped", 6)
        with p.lock:
            p.ask("request_preview")
            p.deadline = time.monotonic() + 0.3
        receive("requested", 7)
        receive("expired", 8)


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
        submit(tool, request_id="stop", action={"action_id": "disconnect", "revision": 1})
        submit("lane_observe", binding={"sources": ["a"]}, sources=[])
        submit(tool, request_id="late", action={"action_id": "request_preview", "revision": 1})
        submit(tool, request_id="missing", action={"action_id": "request_preview"})
        submit(tool, request_id="invalid", action={"action_id": "request_preview", "revision": False})
        submit(tool, request_id="current", action={"action_id": "request_preview", "revision": 2})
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
        branches = replies[1]["tools"][1]["inputSchema"]["properties"]["action"]["oneOf"]
        for row in json.loads(manifest["interface"]["presentation"])["actions"]:
            self.assertEqual(row["from_row"], {"revision": ["revision"]})
            supplied = set(row["fixed"]) | set(row["from_row"])
            self.assertEqual(sum(supplied <= set(s["properties"]) for s in branches), 1)
        data = [r.get("structuredContent") for r in replies]
        self.assertEqual(data[2]["rows"][0]["fields"]["state"], "idle")
        self.assertEqual(data[3]["result"]["state"], "requested")
        self.assertEqual(data[3]["output"], data[4])
        self.assertEqual(data[5]["status"], "failed_before_effect")
        self.assertTrue(replies[6]["isError"])
        self.assertEqual(data[7]["result"]["state"], "cancelled")
        self.assertTrue(replies[8]["isError"])
        for rejected in data[9:12]:
            self.assertEqual(rejected["status"], "failed_before_effect")
            self.assertEqual(rejected["output"], data[7]["output"])
        self.assertEqual(data[12]["result"]["state"], "requested")


if __name__ == "__main__":
    unittest.main()
