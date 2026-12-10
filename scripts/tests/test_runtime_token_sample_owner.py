"""Exercise the installed CLI and its workspace server against a loopback provider."""

import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
import unittest
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


ROOT = Path(__file__).resolve().parents[2]
BINARY = Path(os.environ.get("MASC_SAMPLE_TEST_BINARY", ROOT / "_build/default/bin/main_eio.exe")).resolve()


def until(ready, *, timeout=60):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if ready():
            return
        time.sleep(0.1)
    raise AssertionError("the expected workspace observation did not arrive")


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=12)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


@unittest.skipUnless(BINARY.is_file(), "set MASC_SAMPLE_TEST_BINARY to a built masc executable")
class WorkspaceSampling(unittest.TestCase):
    def test_two_cli_processes_share_the_servers_declared_slot(self):
        first = threading.Event()
        release = threading.Event()
        refuse = threading.Event()
        lock = threading.Lock()
        starts = []

        class Provider(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                if self.path != "/v1/chat/completions":
                    self.send_error(404)
                    return
                request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                with lock:
                    starts.append(release.is_set())
                    first.set()
                if not release.wait(timeout=75):
                    self.send_error(503)
                    return
                if refuse.is_set():
                    status = 400
                    payload = {"error": {"message": "controlled input refusal", "type": "invalid_request_error"}}
                else:
                    status = 200
                    payload = {
                        "id": "fixture-completion", "object": "chat.completion", "created": 1,
                        "model": request["model"], "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                                                            "total_tokens": 2},
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": "ready"},
                                     "finish_reason": "stop"}],
                    }
                response = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(response)))
                self.end_headers()
                try:
                    self.wfile.write(response)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # The interrupted workspace may already have closed this connection.

        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as cleanup:
            provider = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Provider))
            threading.Thread(target=provider.serve_forever, daemon=True).start()
            cleanup.callback(provider.shutdown)
            home = Path(tmp) / "home"
            home.mkdir()
            base = Path(tmp) / "workspace"
            config = base / ".masc/config"
            config.mkdir(parents=True)
            template = (ROOT / "test/fixtures/item-http/runtime.toml").read_text()
            config_text = template.replace("http://127.0.0.1:9/v1", f"http://127.0.0.1:{provider.server_port}/v1")
            config_text += "\n[transport]\nhttps_port = 0\n"  # no TLS listener on the shipped port
            (config / "runtime.toml").write_text(config_text)
            scenario = Path(tmp) / "scenario.json"
            scenario.write_text(json.dumps({"system_prompt": "Use the fixture.", "prompts": ["reply ready"]}))
            with socket.socket() as free:
                free.bind(("127.0.0.1", 0))
                port = free.getsockname()[1]
            origin = f"http://127.0.0.1:{port}"
            env = {"HOME": str(home), "PATH": os.defpath, "TMPDIR": str(home),
                   "MASC_CONFIG_DIR": str(config), "MASC_BASE_PATH": str(base),
                   "MASC_CONFIG_BOOTSTRAP": "skip", "MASC_KEEPER_AUTONOMOUS_ENABLED": "0",
                   "MASC_OTEL_ENABLED": "0"}
            common = ["--port", str(port), "--base-path", str(base)]
            def launch(arguments, output):
                process = subprocess.Popen([str(BINARY), *arguments], cwd=base, env=env, stdout=output,
                                           stderr=subprocess.DEVNULL, text=True)
                if process.stdout is not None:
                    cleanup.callback(process.stdout.close)
                cleanup.callback(stop, process)
                return process
            server = launch(["start", "--host", "127.0.0.1", *common], subprocess.DEVNULL)
            def ready():
                self.assertIsNone(server.poll(), "workspace exited during startup")
                try:
                    with urlopen(origin + "/health/ready", timeout=2) as answer:
                        return answer.status == 200
                except HTTPError as error:
                    error.close()
                    return False
                except (TimeoutError, URLError):
                    return False
            # Match the live coding harness's allowance for starting a fresh server.
            until(ready, timeout=180)
            subprocess.run([str(BINARY), "login", *common, "--json"], cwd=base, env=env,
                           capture_output=True, check=True, timeout=30)
            cookie = (base / ".masc/auth/local-operator.session").read_text().strip()
            session_headers = {"Cookie": "__Host-masc_session=" + cookie, "Origin": origin}
            with urlopen(Request(origin + "/auth/session", headers=session_headers), timeout=5) as answer:
                csrf = json.load(answer)["csrf_token"]
            stale = {"scenario_source": scenario.read_text(), "runtime_ids": ["deepseek.smoke"],
                     "source_path": str(config / "runtime.toml"), "source_revision": "0" * 64}
            request = Request(origin + "/api/v1/runtime/token-sample", data=json.dumps(stale).encode(),
                              headers={**session_headers, "x-masc-csrf-token": csrf, "Content-Type": "application/json"})
            with self.assertRaises(HTTPError) as rejected:
                urlopen(request, timeout=5)
            with rejected.exception as answer:
                self.assertEqual(answer.status, 409)
            self.assertEqual(starts, [])
            # Keep the revoked cookie on disk so the first CLI must refresh
            # its operator session before making any provider request.
            logout = Request(origin + "/auth/logout", data=b"",
                             headers={**session_headers, "x-masc-csrf-token": csrf})
            with urlopen(logout, timeout=5) as answer:
                self.assertEqual(answer.status, 204)
            session_path = base / ".masc/auth/local-operator.session"
            self.assertEqual(session_path.read_text().strip(), cookie)
            def waiting():
                current_cookie = session_path.read_text().strip()
                inventory = Request(origin + "/api/v1/providers",
                                    headers={"Cookie": "__Host-masc_session=" + current_cookie, "Origin": origin})
                with urlopen(inventory, timeout=5) as answer:
                    providers = json.load(answer)["providers"]
                for row in providers:
                    snapshot = (row.get("provider_admission") or {}).get("snapshot") or {}
                    if snapshot.get("active") == 1 and snapshot.get("queue_length") == 1:
                        return True
                return False
            sample = ["runtime-token-sample", *common, "--scenario", str(scenario), "--runtime", "deepseek.smoke"]
            request_id = "019b0000-0000-7000-8000-000000000001"
            def cli(args, exit_code):
                result = subprocess.run([str(BINARY), *args], cwd=base, env=env, capture_output=True,
                                        text=True, timeout=30)
                self.assertEqual(result.returncode, exit_code, result.stderr)
                return result.stdout

            def status(id):
                return json.loads(cli(["runtime-token-sample-status", *common, id], 0))

            def duplicate(id):
                return json.loads(cli([*sample, "--request-id", id], 3))

            receipt_dir = base / ".masc/runtime-sample-receipts"
            record = receipt_dir / f"{request_id}.jsonl"
            cli(["runtime-token-sample-status", *common, request_id], 1)
            self.assertFalse(record.exists())
            one = launch([*sample, "--request-id", request_id], subprocess.PIPE)
            try:
                self.assertTrue(first.wait(timeout=60))
                self.assertNotEqual(session_path.read_text().strip(), cookie)
                admission = status(request_id)
                self.assertEqual(set(admission), {"kind", "request_id", "input_sha256", "state"})
                self.assertEqual(admission["kind"], "sample_receipt")
                self.assertEqual(admission["request_id"], request_id)
                self.assertRegex(admission["input_sha256"], r"^[0-9a-f]{64}$")
                self.assertEqual(admission["state"], "unsettled")
                self.assertEqual(duplicate(request_id), admission)
                # A changed prompt under the same ID must not join the provider queue.
                original = scenario.read_text()
                scenario.write_text(json.dumps({"system_prompt": "different", "prompts": ["another"]}))
                try:
                    cli([*sample, "--request-id", request_id], 1)
                finally:
                    scenario.write_text(original)
                self.assertEqual(status(request_id), admission)
                two = launch(sample, subprocess.PIPE)
                until(waiting)
                self.assertEqual(starts, [False])
            finally:
                release.set()
            def logged_attempts(run_id, event):
                found = []
                for path in (base / ".masc/logs").glob("system_log_*.jsonl"):
                    with path.open() as log:
                        for line in log:
                            if line.endswith("\n"):
                                details = json.loads(line).get("details")
                                if (isinstance(details, dict) and details.get("sample_run_id") == run_id
                                        and details.get("event") == event):
                                    found.append(details)
                return found

            def check_turn(rows, result_status, logged_outcome):
                start, = (row for row in rows if row.get("status") == "started")
                result, = (row for row in rows if row.get("status") == result_status)
                self.assertIsInstance(start["observation_id"], str)
                self.assertEqual(result["observation_id"], start["observation_id"])
                self.assertEqual(result["transport_attempt_count"], 1)
                self.assertEqual(result["native_http"], {"dispatched": 1, "response_headers_received": 1})
                for event in ("runtime_sample_transport_started", "runtime_execution_terminal"):
                    until(lambda: logged_attempts(start["run_id"], event))
                    record, = logged_attempts(start["run_id"], event)
                    self.assertEqual((record["observation_id"], record["sample_index"], record["sample_turn"],
                                      record["runtime_id"], record["attempt_index"]),
                                     (start["observation_id"], start["sample_index"], start["turn"],
                                      start["runtime_id"], 0))
                    if event == "runtime_execution_terminal":
                        self.assertEqual(record["native_http"], result["native_http"])
                        self.assertEqual(record["outcome"], logged_outcome)
                return start["observation_id"]

            manifests = []
            observations = set()
            for process in (one, two):
                output, _ = process.communicate(timeout=60)
                self.assertEqual(process.returncode, 0)
                rows = [json.loads(line) for line in output.splitlines()]
                self.assertEqual(rows[-1]["status"], "completed")
                self.assertEqual(rows[0]["admission_owner"], "workspace_server")
                manifests.append(rows[0])
                observations.add(check_turn(rows, "response", "success"))
            self.assertEqual(len(observations), 2)
            self.assertEqual(starts, [False, True])
            self.assertEqual(manifests[0]["runtime_instance_id"], manifests[1]["runtime_instance_id"])
            self.assertEqual(manifests[0]["run_id"], request_id)
            self.assertNotEqual(manifests[0]["run_id"], manifests[1]["run_id"])
            completed = {**admission, "state": "succeeded"}
            self.assertEqual(status(request_id), completed)
            self.assertEqual(duplicate(request_id), completed)
            self.assertEqual([json.loads(line) for line in record.read_text().splitlines()], [admission, completed])
            self.assertEqual(record.stat().st_mode & 0o777, 0o600)
            self.assertEqual(starts, [False, True])

            # Lose both the stream and the server while a provider request is in flight.
            lost_id = "019b0000-0000-7000-8000-000000000002"
            first.clear()
            release.clear()
            interrupted = launch([*sample, "--request-id", lost_id], subprocess.DEVNULL)
            try:
                self.assertTrue(first.wait(timeout=60))
                until(lambda: logged_attempts(lost_id, "runtime_sample_transport_started"))
                server.kill()
                server.wait(timeout=30)
                self.assertNotEqual(interrupted.wait(timeout=30), 0)
                # Even an explicitly keyed submission with a free workspace lease
                # must not fall back to a standalone provider call.
                cli([*sample, "--request-id", lost_id], 1)
            finally:
                release.set()
            server = launch(["start", "--host", "127.0.0.1", *common], subprocess.DEVNULL)
            until(ready, timeout=180)
            self.assertEqual(status(request_id), completed)
            self.assertEqual(duplicate(request_id), completed)
            lost = status(lost_id)
            self.assertEqual(lost, {**admission, "request_id": lost_id})
            self.assertEqual(duplicate(lost_id), lost)
            self.assertEqual(starts, [False, True, False])

            refuse.set()
            refused_id = "019b0000-0000-7000-8000-000000000003"
            rows = [json.loads(line) for line in cli([*sample, "--request-id", refused_id], 1).splitlines()]
            check_turn(rows, "failed", "failure")
            self.assertEqual(status(refused_id)["state"], "failed")
            self.assertEqual(starts, [False, True, False, True])


if __name__ == "__main__":
    unittest.main()
