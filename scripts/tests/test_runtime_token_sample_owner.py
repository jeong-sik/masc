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
                response = json.dumps({
                    "id": "fixture-completion", "object": "chat.completion", "created": 1,
                    "model": request["model"], "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                                                        "total_tokens": 2},
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "ready"},
                                 "finish_reason": "stop"}],
                }).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(response)))
                self.end_headers()
                self.wfile.write(response)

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
                   "MASC_HTTPS_PORT": "0", "MASC_OTEL_ENABLED": "0"}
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
            one = launch(sample, subprocess.PIPE)
            try:
                self.assertTrue(first.wait(timeout=60))
                self.assertNotEqual(session_path.read_text().strip(), cookie)
                two = launch(sample, subprocess.PIPE)
                until(waiting)
                self.assertEqual(starts, [False])
            finally:
                release.set()
            manifests = []
            for process in (one, two):
                output, _ = process.communicate(timeout=60)
                self.assertEqual(process.returncode, 0)
                rows = [json.loads(line) for line in output.splitlines()]
                self.assertEqual(rows[-1]["status"], "completed")
                self.assertEqual(rows[0]["admission_owner"], "workspace_server")
                manifests.append(rows[0])
            self.assertEqual(starts, [False, True])
            self.assertEqual(manifests[0]["runtime_instance_id"], manifests[1]["runtime_instance_id"])
            self.assertNotEqual(manifests[0]["run_id"], manifests[1]["run_id"])


if __name__ == "__main__":
    unittest.main()
