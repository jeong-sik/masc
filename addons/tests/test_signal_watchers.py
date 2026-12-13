"""End-to-end tests for addons/signal-triggers/watchers.py and hub.py.

Tests all 5 developer/OS signal watchers (git_watch, stdin_pipe, http_poll,
process_watch, power_battery) plus the unified multi-route hub.py orchestrator
against real local signed HTTP webhook receivers and real git/HTTP/UDP I/O.
"""
from __future__ import annotations

import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

ADDONS = Path(__file__).resolve().parents[1]
PACKAGE = ADDONS / "signal-triggers"
sys.path.insert(0, str(PACKAGE))

from bridge import send_udp  # noqa: E402
from detectors import scan_directory_snapshot, encode_osc_packet  # noqa: E402
from hub import (  # noqa: E402
    ALL_SIGNAL_KINDS,
    HubRouteSpec,
    main as hub_main,
    parse_hub_config_text,
    resolve_route_secrets,
    run_hub_routes,
)
from watchers import (  # noqa: E402
    GitRepoState,
    HttpPollState,
    PowerState,
    ProcessEntry,
    _SafeHttpRedirectHandler,
    diff_git_state,
    diff_http_state,
    diff_power_state,
    diff_process_sets,
    parse_linux_power_supply,
    parse_macos_pmset_batt,
    parse_ps_output,
    probe_git_repo,
    probe_http_endpoint,
    run_git_watcher,
    run_http_poll_watcher,
    run_power_battery_watcher,
    run_process_watcher,
    run_stdin_pattern_watcher,
    validate_http_poll_url,
)


class _MultiRouteSignedReceiver:
    """Real local ThreadingHTTPServer verifying per-path X-MASC-Signature HMACs."""

    def __init__(self, secrets_by_path: dict[str, str]) -> None:
        self.secrets_by_path = secrets_by_path
        self.received: list[tuple[str, dict]] = []
        self._lock = threading.Lock()
        receiver = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                secret = receiver.secrets_by_path.get(self.path)
                if secret is None:
                    self.send_response(404)
                    self.end_headers()
                    return
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length)
                expected = "sha256=" + hmac.new(secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
                got = self.headers.get("X-MASC-Signature", "")
                if not hmac.compare_digest(expected, got):
                    self.send_response(401)
                    self.end_headers()
                    self.wfile.write(b'{"error":"bad_signature"}')
                    return
                envelope = json.loads(body.decode("utf-8"))
                with receiver._lock:
                    receiver.received.append((self.path, envelope["payload"]))
                self.send_response(202)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"state":"retained"}')

            def log_message(self, _fmt: str, *_args: object) -> None:
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self._thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self._thread.start()

    def url(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def snapshot(self) -> list[tuple[str, dict]]:
        with self._lock:
            return list(self.received)

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self._thread.join(timeout=2.0)


def _free_udp_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


class SignalWatchersTest(unittest.TestCase):
    def test_all_22_signal_kinds_declared(self) -> None:
        self.assertEqual(len(ALL_SIGNAL_KINDS), 22)

    def test_git_watch_detects_real_commit_branch_and_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            env = {
                "PATH": subprocess.os.environ.get("PATH", ""),
                "GIT_AUTHOR_NAME": "MASC Test",
                "GIT_AUTHOR_EMAIL": "masc@example.com",
                "GIT_COMMITTER_NAME": "MASC Test",
                "GIT_COMMITTER_EMAIL": "masc@example.com",
            }
            subprocess.run(["git", "init", "-b", "main", str(repo)], check=True, capture_output=True, env=env)
            (repo / "README.md").write_text("v1\n", encoding="utf-8")
            subprocess.run(["git", "-C", str(repo), "add", "README.md"], check=True, capture_output=True, env=env)
            subprocess.run(["git", "-C", str(repo), "commit", "-m", "init"], check=True, capture_output=True, env=env)

            s1 = probe_git_repo(repo)
            self.assertEqual(s1.branch, "main")
            self.assertIsNotNone(s1.head)

            emitted: list[dict] = []
            stop = threading.Event()
            baseline = threading.Event()

            def observe(path: Path) -> GitRepoState:
                state = probe_git_repo(path)
                baseline.set()
                return state

            t = threading.Thread(
                target=lambda: run_git_watcher(repo_path=repo, emit=emitted.append, stop=stop, interval_sec=0.05, probe=observe),
                daemon=True,
            )
            t.start()
            try:
                self.assertTrue(baseline.wait(timeout=5), "Git watcher did not read the baseline")
                subprocess.run(["git", "-C", str(repo), "checkout", "-b", "feat/demo"], check=True, capture_output=True, env=env)
                (repo / "README.md").write_text("v2\n", encoding="utf-8")
                subprocess.run(["git", "-C", str(repo), "commit", "-am", "second"], check=True, capture_output=True, env=env)
                subprocess.run(["git", "-C", str(repo), "tag", "v0.1.0"], check=True, capture_output=True, env=env)

                deadline = time.monotonic() + 3.0
                while time.monotonic() < deadline:
                    kinds = {e["event"] for e in emitted}
                    if {"branch_changed", "commit_changed", "tags_changed"}.issubset(kinds):
                        break
                    time.sleep(0.05)
            finally:
                stop.set()
                t.join(timeout=2.0)

            kinds = {e["event"] for e in emitted}
            self.assertIn("branch_changed", kinds)
            self.assertIn("commit_changed", kinds)
            self.assertIn("tags_changed", kinds)
            tag_ev = next(e for e in emitted if e["event"] == "tags_changed")
            self.assertEqual(tag_ev["added"], ["v0.1.0"])
            self.assertEqual(tag_ev["trigger_kind"], "git_watch")
            self.assertIsInstance(tag_ev["observed_at"], float)

        # Pure diff check as well.
        evs = diff_git_state(
            GitRepoState(head="aaa", branch="main", tags=frozenset({"v1"})),
            GitRepoState(head="bbb", branch="dev", tags=frozenset({"v2"})),
        )
        self.assertEqual([e["event"] for e in evs], ["branch_changed", "commit_changed", "tags_changed"])

    def test_hub_preserves_matched_lines_and_propagates_delivery_rejection(self) -> None:
        route = HubRouteSpec("logs", "stdin_pipe", "http://localhost/hook", "masc_v1", "TEST_KEY", "event")
        lines = [f"event {i}" for i in range(75)]
        delivered: list[str] = []

        class Receiver:
            def __init__(self, status: int):
                self.status = status

            def emit(self, payload: dict) -> tuple[int, str]:
                delivered.append(payload["line"])
                return self.status, ""

        def run(status: int) -> int:
            stream = io.StringIO("\n".join(lines))
            with patch.object(sys, "stdin", stream), patch.object(sys, "stderr", io.StringIO()):
                return run_hub_routes(
                    [route], env={"TEST_KEY": "test"}, stop=threading.Event(),
                    sender_factory=lambda *_: Receiver(status),
                )

        self.assertEqual(run(202), 0)
        self.assertEqual(delivered, lines)
        delivered.clear()
        self.assertEqual(run(503), 1)
        self.assertEqual(delivered, lines[:1])

    def test_one_failed_worker_stops_a_live_peer(self) -> None:
        # A long-running sibling must observe shutdown even if no signal is sent.
        stop = threading.Event()
        peer_stopped = threading.Event()

        def live_peer(*, stop: threading.Event, **_kwargs) -> None:
            if stop.wait(timeout=2):
                peer_stopped.set()

        with tempfile.TemporaryDirectory() as tmp, patch("hub._bridge.run_cron_pulse_watcher", live_peer):
            routes = [
                HubRouteSpec("live", "cron_pulse", "http://localhost/hook", "masc_v1", "KEY", "5"),
                HubRouteSpec("git", "git_watch", "http://localhost/hook", "masc_v1", "KEY", str(Path(tmp) / "missing")),
            ]
            self.assertEqual(run_hub_routes(routes, env={"KEY": "test"}, stop=stop), 1)
        self.assertTrue(peer_stopped.is_set())

    def test_audio_exit_is_a_failure_unless_shutdown_was_requested(self) -> None:
        route = HubRouteSpec("audio", "audio_freq", "http://localhost/hook", "masc_v1", "KEY", "1000")
        for request_stop, expected_code in ((False, 1), (True, 0)):
            stop = threading.Event()

            def audio(*, stop: threading.Event, **_kwargs) -> None:
                if request_stop:
                    stop.set()

            with self.subTest(request_stop=request_stop), patch("hub._bridge.run_audio_frequency_watcher", audio):
                self.assertEqual(run_hub_routes([route], env={"KEY": "test"}, stop=stop), expected_code)

    def test_stdin_stop_between_records_in_same_read(self) -> None:
        read_fd, write_fd = os.pipe()
        stop = threading.Event()
        received: list[str] = []

        def receive(row: dict) -> None:
            received.append(row["line"])
            stop.set()

        with os.fdopen(write_fd, "wb") as out:
            out.write(b"first\nsecond\nthird")
        with os.fdopen(read_fd, "r") as stream:
            run_stdin_pattern_watcher(stream=stream, emit=receive, stop=stop)
        self.assertEqual(received, ["first"])

    def test_manifest_preserves_regex_and_accepts_only_typed_options(self) -> None:
        route = dict(id="logs", kind="stdin_pipe", url="http://localhost/hook", secret_env="KEY", arg=" ERROR ")
        self.assertEqual(parse_hub_config_text(json.dumps([route]))[0].arg, " ERROR ")
        for key in ("allow_remote_bind", "allow_unauthenticated_local"):
            for bad in ("false", 1, None):
                with self.subTest(field=key, value=bad), self.assertRaises(ValueError):
                    parse_hub_config_text(json.dumps([{**route, key: bad}]))
        for bad in ({"kind": "unknown"}, {"intervaL_sec": 2}, {"id": "logs\n"}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse_hub_config_text(json.dumps([{**route, **bad}]))

    def test_regular_file_keeps_valid_rows_after_bad_bytes_and_split_utf8(self) -> None:
        # Force CRLF and the first multibyte character across read boundaries.
        samples = [
            b"INFO\nERROR \xff\r\nERROR next\n",
            b"x" * 32 + b"\r",
            b"\n" + "한".encode()[:1],
            "한".encode()[1:] + b"\n" + b"y" * 200 + b"\nERROR \xe2\x82",
        ]
        rows: list[dict] = []
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "worker.log"
            path.write_bytes(b"".join(samples))
            chunks = iter(len(chunk) for chunk in samples)
            read = os.read
            with path.open(encoding="utf-8", errors="strict") as stream, patch(
                "watchers.os.read", side_effect=lambda fd, n: read(fd, next(chunks, n))
            ):
                run_stdin_pattern_watcher(stream=stream, emit=rows.append, stop=threading.Event(), max_line_chars=32)
        self.assertEqual([row["line"] for row in rows],
                         ["INFO", "ERROR �", "ERROR next", "x" * 32, "한", "y" * 32, "ERROR �"])
        self.assertEqual([row["line_number"] for row in rows], [1, 2, 3, 4, 5, 6, 7])
        self.assertEqual([row["truncated"] for row in rows], [False, False, False, False, False, True, False])

    def test_redirect_releases_response_without_reading_an_unused_body(self) -> None:
        request = Request("http://fixture.local/status")
        request.timeout = 1
        handler = _SafeHttpRedirectHandler()
        handler.parent = Mock()
        closed = []

        class UnusedBody(io.BytesIO):
            def read(self, *_args):
                raise AssertionError("a redirect body must never be drained")

            def close(self) -> None:
                closed.append(True)
                super().close()

        def follow(req, **_kwargs):
            self.assertTrue(closed)
            self.assertEqual(req.full_url, "http://fixture.local/current")
            self.assertEqual(req.get_method(), "GET")
            return "ok"

        handler.parent.open.side_effect = follow
        for code in (301, 302, 303, 307, 308):
            with self.subTest(code=code), patch("watchers.socket.getaddrinfo", return_value=[]):
                closed.clear()
                body = UnusedBody()
                redirect = getattr(handler, f"http_error_{code}")
                self.assertEqual(redirect(request, body, code, "Found", {"location": "/current"}), "ok")
                self.assertTrue(body.closed)
        handler.parent.open.reset_mock()
        refused = UnusedBody()
        with self.assertRaises(URLError):
            handler.http_error_307(request, refused, 307, "Rejected", {"location": "invalid:bad"})
        self.assertTrue(refused.closed)
        handler.parent.open.assert_not_called()

    def test_stdin_pipe_regex_and_bounded_line_length(self) -> None:
        huge_line = "ERROR: " + ("x" * 200) + "\n"
        sample = io.StringIO(f"INFO boot\nWARN retry\n{huge_line}FATAL crash\n")
        emitted: list[dict] = []
        run_stdin_pattern_watcher(
            stream=sample,
            emit=emitted.append,
            stop=threading.Event(),
            pattern=r"ERROR|FATAL",
            max_line_chars=32,
        )
        self.assertEqual(len(emitted), 2)
        self.assertEqual(emitted[0]["line_number"], 3)
        self.assertTrue(emitted[0]["truncated"])
        self.assertEqual(len(emitted[0]["line"]), 32)
        self.assertEqual(emitted[1]["line_number"], 4)
        self.assertEqual(emitted[1]["line"], "FATAL crash")
        self.assertFalse(emitted[1]["truncated"])
        self.assertEqual(emitted[0]["trigger_kind"], "stdin_pipe")
        self.assertIsInstance(emitted[0]["observed_at"], float)

    def test_stdin_pipe_real_pipe_unblocks_on_stop_and_survives_invalid_utf8(self) -> None:
        r_fd, w_fd = os.pipe()
        emitted: list[dict] = []
        stop = threading.Event()
        r_stream = os.fdopen(r_fd, "r", encoding="utf-8", errors="replace")
        t = threading.Thread(
            target=lambda: run_stdin_pattern_watcher(
                stream=r_stream,
                emit=emitted.append,
                stop=stop,
                pattern="ERROR",
                max_line_chars=64,
            ),
            daemon=True,
        )
        t.start()
        try:
            # Send invalid UTF-8 bytes followed by a matching token, keep write end open.
            os.write(w_fd, b"\xff\xfeERROR invalid utf8 survived\n")
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline and not emitted:
                time.sleep(0.02)
            self.assertEqual(len(emitted), 1)
            self.assertIn("ERROR invalid utf8 survived", emitted[0]["line"])

            # Stop while pipe is still open and idle: must exit quickly (< 1.5s).
            t0 = time.monotonic()
            stop.set()
            t.join(timeout=1.5)
            elapsed = time.monotonic() - t0
            self.assertFalse(t.is_alive(), "stdin_pipe watcher hung on idle pipe after stop.set()")
            self.assertLess(elapsed, 1.5)
        finally:
            stop.set()
            try:
                os.close(w_fd)
            except OSError:
                pass
            r_stream.close()
            t.join(timeout=1.0)

    def test_http_poll_real_endpoint_status_and_content_transitions(self) -> None:
        state = {"status": 200, "body": b'{"version":1}'}

        class TargetHandler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                self.send_response(state["status"])
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(state["body"])

            def log_message(self, _fmt: str, *_args: object) -> None:
                pass

        srv = ThreadingHTTPServer(("127.0.0.1", 0), TargetHandler)
        srv_t = threading.Thread(target=srv.serve_forever, daemon=True)
        srv_t.start()
        target_url = f"http://127.0.0.1:{srv.server_address[1]}/health"
        emitted: list[dict] = []
        stop = threading.Event()
        changes = iter([{}, {"body": b'{"version":2}'}, {"status": 503}, {"status": 200}])

        def probe(url: str) -> HttpPollState:
            change = next(changes, None)
            if change is None:
                stop.set()
            else:
                state.update(change)
            return probe_http_endpoint(url)

        try:
            run_http_poll_watcher(url=target_url, emit=emitted.append, stop=stop, interval_sec=0.05, probe=probe)
            prefix = b"x" * 300_000
            state["body"] = prefix + b"1"
            old = probe_http_endpoint(target_url)
            state["body"] = prefix + b"2"
            new = probe_http_endpoint(target_url)
            self.assertEqual(new.body_sha256, hashlib.sha256(state["body"]).hexdigest())
            self.assertEqual(new.body_bytes, len(state["body"]))
            self.assertEqual(diff_http_state(target_url, old, new)[0]["event"], "content_changed")
        finally:
            stop.set()
            srv.shutdown()
            srv.server_close()
            srv_t.join(timeout=2.0)

        ev_types = [e["event"] for e in emitted]
        self.assertIn("content_changed", ev_types)
        self.assertIn("status_changed", ev_types)
        self.assertTrue(any(e.get("status") == 503 and e.get("ok") is False for e in emitted))
        self.assertTrue(any(e.get("status") == 200 and e.get("previous_status") == 503 for e in emitted))

        # URL validation rejects embedded credentials, fragments, CRLF/NUL, and non-http schemes.
        with self.assertRaises(ValueError):
            validate_http_poll_url("file:///etc/passwd")
        with self.assertRaises(ValueError):
            validate_http_poll_url("https://user:pass@example.com/")
        with self.assertRaises(ValueError):
            validate_http_poll_url("https://example.com/#frag")
        with self.assertRaises(ValueError):
            validate_http_poll_url("https://example.com/\r\nX-Evil: 1")
        with self.assertRaises(ValueError):
            probe_http_endpoint("http://127.0.0.1:1/ok", auth_token="bad\r\ntoken")

        # Redirect handler strips Authorization cross-origin, blocks HTTPS->HTTP auth downgrade,
        # and blocks public->loopback/metadata SSRF redirects (including shorthand/decimal/hex & DNS).
        handler = _SafeHttpRedirectHandler()
        pub_req = Request("https://public.example.com/feed", headers={"Authorization": "Bearer secret"})
        pub_no_auth_req = Request("http://public.example.com/feed")
        for ssrf_url in (
            "http://127.0.0.1:8935/admin",
            "http://127.1:8935/admin",
            "http://2130706433:8935/admin",
            "http://0x7f000001:8935/admin",
            "http://2852039166/latest/meta-data/",
            "http://169.254.169.254/latest/meta-data/",
        ):
            with self.assertRaises(URLError):
                handler.redirect_request(pub_no_auth_req, None, 302, "Found", {}, ssrf_url)
        with patch(
            "watchers.socket.getaddrinfo",
            return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("169.254.169.254", 80))],
        ):
            with self.assertRaises(URLError):
                handler.redirect_request(pub_no_auth_req, None, 302, "Found", {}, "http://meta-alias.example.com/")
        with self.assertRaises(URLError) as downgrade_err:
            handler.redirect_request(pub_req, None, 302, "Found", {}, "http://public.example.com/downgraded")
        self.assertIn("HTTPS-to-HTTP", str(downgrade_err.exception))

        seen_auth: list[str | None] = []

        class DestHandler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                seen_auth.append(self.headers.get("Authorization"))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"dest-ok")

            def log_message(self, _fmt: str, *_args: object) -> None:
                pass

        dest_srv = ThreadingHTTPServer(("127.0.0.1", 0), DestHandler)
        dest_port = dest_srv.server_address[1]
        dest_t = threading.Thread(target=dest_srv.serve_forever, daemon=True)
        dest_t.start()

        class SrcRedirectHandler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                self.send_response(302)
                self.send_header("Location", f"http://127.0.0.1:{dest_port}/dest")
                self.end_headers()

            def log_message(self, _fmt: str, *_args: object) -> None:
                pass

        src_srv = ThreadingHTTPServer(("127.0.0.1", 0), SrcRedirectHandler)
        src_port = src_srv.server_address[1]
        src_t = threading.Thread(target=src_srv.serve_forever, daemon=True)
        src_t.start()
        try:
            st = probe_http_endpoint(f"http://127.0.0.1:{src_port}/src", auth_token="top-secret-token")
            self.assertTrue(st.ok)
            self.assertEqual(seen_auth, [None], "Authorization header must be stripped on cross-origin redirect")
        finally:
            src_srv.shutdown()
            src_srv.server_close()
            src_t.join(timeout=2.0)
            dest_srv.shutdown()
            dest_srv.server_close()
            dest_t.join(timeout=2.0)

        p0 = probe_http_endpoint("http://127.0.0.1:1/unreachable", timeout=0.2)
        self.assertFalse(p0.ok)
        self.assertEqual(diff_http_state("http://x", p0, HttpPollState(True, 200, "abc", 3, None, None, None))[0]["event"], "status_changed")

    def test_process_watch_self_exclusion_and_no_arg_leak(self) -> None:
        ps_text = "\n".join([
            " 101 /usr/bin/python3 addons/signal-triggers/hub.py --process-watch dune",
            " 202 /usr/local/bin/dune build --secret=TOPSECRET",
            " 303 /bin/sleep 10",
            " 404 -zsh",
        ])
        matched = parse_ps_output(ps_text, "dune", exclude_pids=frozenset({999}))
        self.assertEqual(list(matched.keys()), [202])
        self.assertEqual(matched[202], ProcessEntry(pid=202, comm="dune"))
        zsh_matched = parse_ps_output(ps_text, "zsh")
        self.assertEqual(zsh_matched[404], ProcessEntry(pid=404, comm="zsh"))

        # Transitions emit start & exit without leaking CLI arguments, and recover from initial probe error.
        calls = {"n": 0}
        seq = [
            {},
            {202: ProcessEntry(pid=202, comm="dune")},
            {},
        ]
        emitted: list[dict] = []
        stop = threading.Event()

        def fake_probe(_target: str) -> dict[int, ProcessEntry]:
            idx = calls["n"]
            calls["n"] += 1
            if idx == 0:
                raise RuntimeError("transient initial ps error")
            pos = idx - 1
            if pos >= len(seq):
                stop.set()
                return {}
            return seq[pos]

        run_process_watcher(target_filter="dune", emit=emitted.append, stop=stop, interval_sec=0.05, probe=fake_probe)
        self.assertEqual([e["event"] for e in emitted], ["process_started", "process_exited"])
        self.assertEqual(emitted[0]["trigger_kind"], "process_watch")
        self.assertIsInstance(emitted[0]["observed_at"], float)
        self.assertTrue(emitted[1]["all_exited"])
        self.assertNotIn("TOPSECRET", json.dumps(emitted))
        self.assertEqual(diff_process_sets("dune", {}, {}), [])

    def test_power_battery_parsers_and_hysteresis(self) -> None:
        mac_ac = parse_macos_pmset_batt(
            "Now drawing from 'AC Power'\n -InternalBattery-0 (id=123)\t88%; charging; 0:42 remaining\n"
        )
        self.assertEqual(mac_ac, PowerState(source="ac", percent=88, charging_status="charging"))

        mac_batt = parse_macos_pmset_batt(
            "Now drawing from 'Battery Power'\n -InternalBattery-0 (id=123)\t18%; discharging; 1:10 remaining\n"
        )
        self.assertEqual(mac_batt, PowerState(source="battery", percent=18, charging_status="discharging"))

        mac_not_charging = parse_macos_pmset_batt(
            "Now drawing from 'AC Power'\n -InternalBattery-0 (id=123)\t80%; AC attached; not charging present: true\n"
        )
        self.assertEqual(mac_not_charging, PowerState(source="ac", percent=80, charging_status="not_charging"))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "power_supply"
            root.mkdir()
            (root / "AC").mkdir()
            (root / "AC" / "type").write_text("Mains\n", encoding="utf-8")
            (root / "AC" / "online").write_text("0\n", encoding="utf-8")
            (root / "BAT0").mkdir()
            (root / "BAT0" / "type").write_text("Battery\n", encoding="utf-8")
            (root / "BAT0" / "capacity").write_text("15\n", encoding="utf-8")
            (root / "BAT0" / "status").write_text("Discharging\n", encoding="utf-8")
            # Peripheral Bluetooth mouse battery with scope=Device must be ignored.
            (root / "hidpp_mouse").mkdir()
            (root / "hidpp_mouse" / "type").write_text("Battery\n", encoding="utf-8")
            (root / "hidpp_mouse" / "scope").write_text("Device\n", encoding="utf-8")
            (root / "hidpp_mouse" / "capacity").write_text("99\n", encoding="utf-8")
            (root / "hidpp_mouse" / "status").write_text("Full\n", encoding="utf-8")
            # Symlink pointing outside root must be ignored.
            outside = Path(tmp) / "outside_bat"
            outside.mkdir()
            (outside / "type").write_text("Battery\n", encoding="utf-8")
            (outside / "capacity").write_text("1\n", encoding="utf-8")
            os.symlink(outside, root / "ESCAPED")
            linux_state = parse_linux_power_supply(root)
            self.assertEqual(linux_state, PowerState(source="battery", percent=15, charging_status="discharging"))
            usb = root / "usb"
            usb.mkdir()
            (usb / "type").write_text("USB_C\n")
            (usb / "online").write_text("1\n")
            (usb / "scope").write_text("Device\n")
            self.assertEqual(parse_linux_power_supply(root).source, "battery")
            (usb / "scope").write_text("System\n")
            self.assertEqual(parse_linux_power_supply(root).source, "ac")

        # AC -> transient unknown (must not flap) -> Battery @ 18% triggers both power_source_changed and battery_low once;
        # staying at 17% does NOT spam battery_low; recovering to 26% resets hysteresis.
        seq = iter([
            PowerState("ac", 90, "charging"),
            PowerState("unknown", None, None),
            PowerState("ac", 90, "charging"),
            PowerState("battery", 18, "discharging"),
            PowerState("battery", 17, "discharging"),
            PowerState("battery", 26, "discharging"),
            PowerState("battery", 19, "discharging"),
        ])
        emitted: list[dict] = []
        stop = threading.Event()

        def fake_probe() -> PowerState:
            try:
                return next(seq)
            except StopIteration:
                stop.set()
                return PowerState("battery", 19, "discharging")

        run_power_battery_watcher(emit=emitted.append, stop=stop, low_threshold=20, interval_sec=0.05, probe=fake_probe)
        self.assertEqual([e["event"] for e in emitted], ["power_source_changed", "battery_low", "battery_low"])
        self.assertEqual(emitted[0]["trigger_kind"], "power_battery")
        self.assertIsInstance(emitted[0]["observed_at"], float)
        _, still_alerted = diff_power_state(PowerState("battery", 18, "discharging"), PowerState("battery", 18, "discharging"), low_threshold=20, low_alerted=True)
        self.assertTrue(still_alerted)

    def test_hub_config_rejects_plaintext_secret_and_runs_multi_route_concurrently(self) -> None:
        # Plaintext secrets in config JSON are strictly forbidden.
        with self.assertRaises(ValueError):
            parse_hub_config_text(json.dumps({
                "routes": [{
                    "id": "bad",
                    "kind": "udp",
                    "url": "http://127.0.0.1:8935/api/v1/lane-webhooks/s/bad",
                    "secret": "hardcoded-nope",
                    "secret_env": "MASC_SECRET_BAD",
                }]
            }))

        udp_port = _free_udp_port()
        receiver = _MultiRouteSignedReceiver({
            "/api/v1/lane-webhooks/hub/udp-in": "secret-alpha-111",
            "/api/v1/lane-webhooks/hub/http-in": "secret-beta-222",
        })
        poll_state = {"body": b"v1"}
        sent_baseline = threading.Event()

        class PollTarget(BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                self.send_response(200)
                self.end_headers()
                self.wfile.write(poll_state["body"])
                sent_baseline.set()

            def log_message(self, _fmt: str, *_args: object) -> None:
                pass

        poll_srv = ThreadingHTTPServer(("127.0.0.1", 0), PollTarget)
        poll_t = threading.Thread(target=poll_srv.serve_forever, daemon=True)
        poll_t.start()

        cfg = {
            "routes": [
                {
                    "id": "udp-in",
                    "kind": "udp",
                    "url": receiver.url("/api/v1/lane-webhooks/hub/udp-in"),
                    "protocol": "masc_v1",
                    "secret_env": "TEST_SECRET_UDP",
                    "arg": f"127.0.0.1:{udp_port}",
                },
                {
                    "id": "http-in",
                    "kind": "http_poll",
                    "url": receiver.url("/api/v1/lane-webhooks/hub/http-in"),
                    "protocol": "masc_v1",
                    "secret_env": "TEST_SECRET_HTTP",
                    "arg": f"http://127.0.0.1:{poll_srv.server_address[1]}/feed",
                    "interval_sec": 0.05,
                },
            ]
        }
        routes = parse_hub_config_text(json.dumps(cfg))
        env = {"TEST_SECRET_UDP": "secret-alpha-111", "TEST_SECRET_HTTP": "secret-beta-222"}
        self.assertEqual(len(resolve_route_secrets(routes, env)), 2)

        stop = threading.Event()
        hub_t = threading.Thread(target=lambda: run_hub_routes(routes, env=env, stop=stop), daemon=True)
        hub_t.start()
        try:
            self.assertTrue(sent_baseline.wait(timeout=3), "HTTP baseline missing")
            send_udp(f"127.0.0.1:{udp_port}", b'{"ping":"multi-route"}')
            poll_state["body"] = b"v2-updated"

            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                paths = {p for p, _ in receiver.snapshot()}
                if len(paths) == 2:
                    break
                time.sleep(0.05)
        finally:
            stop.set()
            hub_t.join(timeout=3.0)
            receiver.close()
            poll_srv.shutdown()
            poll_srv.server_close()
            poll_t.join(timeout=2.0)

        got = receiver.snapshot()
        by_path = {p: payload for p, payload in got}
        self.assertIn("/api/v1/lane-webhooks/hub/udp-in", by_path)
        self.assertIn("/api/v1/lane-webhooks/hub/http-in", by_path)
        self.assertEqual(by_path["/api/v1/lane-webhooks/hub/http-in"]["event"], "content_changed")

        # CLI --dry-run validates config file cleanly.
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tf:
            json.dump(cfg, tf)
            cfg_path = tf.name
        try:
            prev_udp = subprocess.os.environ.get("TEST_SECRET_UDP")
            prev_http = subprocess.os.environ.get("TEST_SECRET_HTTP")
            subprocess.os.environ["TEST_SECRET_UDP"] = "secret-alpha-111"
            subprocess.os.environ["TEST_SECRET_HTTP"] = "secret-beta-222"
            try:
                rc = hub_main(["--config", cfg_path, "--dry-run"])
                self.assertEqual(rc, 0)
            finally:
                if prev_udp is None:
                    subprocess.os.environ.pop("TEST_SECRET_UDP", None)
                else:
                    subprocess.os.environ["TEST_SECRET_UDP"] = prev_udp
                if prev_http is None:
                    subprocess.os.environ.pop("TEST_SECRET_HTTP", None)
                else:
                    subprocess.os.environ["TEST_SECRET_HTTP"] = prev_http
        finally:
            Path(cfg_path).unlink(missing_ok=True)

    def test_hub_osc_fs_watch_call_poke_502_and_worker_crash_exit_code(self) -> None:
        osc_port = _free_udp_port()
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind(("127.0.0.1", 0))
            call_port = int(s.getsockname()[1])

        receiver = _MultiRouteSignedReceiver({
            "/api/v1/lane-webhooks/hub/osc-in": "secret-osc-111",
            "/api/v1/lane-webhooks/hub/fs-in": "secret-fs-222",
        })
        with tempfile.TemporaryDirectory() as tmp:
            watch_dir = Path(tmp)
            cfg = {
                "routes": [
                    {
                        "id": "osc-in",
                        "kind": "osc",
                        "url": receiver.url("/api/v1/lane-webhooks/hub/osc-in"),
                        "protocol": "masc_v1",
                        "secret_env": "TEST_SECRET_OSC",
                        "arg": f"127.0.0.1:{osc_port}",
                    },
                    {
                        "id": "call-in",
                        "kind": "call_poke",
                        # Deliberately points to 404 route so upstream delivery fails -> caller gets HTTP 502.
                        "url": receiver.url("/api/v1/lane-webhooks/hub/missing-404"),
                        "protocol": "masc_v1",
                        "secret_env": "TEST_SECRET_CALL",
                        "inbound_token_env": "TEST_CALL_TOKEN",
                        "arg": f"127.0.0.1:{call_port}",
                    },
                    {
                        "id": "fs-in",
                        "kind": "fs_watch",
                        "url": receiver.url("/api/v1/lane-webhooks/hub/fs-in"),
                        "protocol": "masc_v1",
                        "secret_env": "TEST_SECRET_FS",
                        "arg": str(watch_dir),
                    },
                ]
            }
            routes = parse_hub_config_text(json.dumps(cfg))
            env = {
                "TEST_SECRET_OSC": "secret-osc-111",
                "TEST_SECRET_FS": "secret-fs-222",
                "TEST_SECRET_CALL": "secret-call-333",
                "TEST_CALL_TOKEN": "tok-call-999",
            }
            stop = threading.Event()
            rc_box: list[int] = []
            hub_t = threading.Thread(target=lambda: rc_box.append(run_hub_routes(routes, env=env, stop=stop)), daemon=True)
            # The filesystem route starts last, after both listeners bind.
            scanned = threading.Event()

            def observe_directory(directory, pattern):
                snapshot = scan_directory_snapshot(directory, pattern)
                scanned.set()
                return snapshot

            try:
                with patch("bridge.scan_directory_snapshot", observe_directory):
                    hub_t.start()
                    self.assertTrue(scanned.wait(timeout=3), "filesystem baseline missing")
                send_udp(f"127.0.0.1:{osc_port}", encode_osc_packet("/masc/wake", 440, "go"))
                (watch_dir / "note.txt").write_text("hello fs\n", encoding="utf-8")

                # call_poke must return HTTP 502 when upstream MASC rejects/fails delivery.
                req = Request(
                    f"http://127.0.0.1:{call_port}/call",
                    data=b"CallSid=CA1",
                    headers={"Authorization": "Bearer tok-call-999", "Content-Type": "application/x-www-form-urlencoded"},
                    method="POST",
                )
                with self.assertRaises(HTTPError) as ctx:
                    urlopen(req, timeout=2.0)
                try:
                    self.assertEqual(ctx.exception.code, 502)
                finally:
                    ctx.exception.close()

                deadline = time.monotonic() + 3.0
                while time.monotonic() < deadline:
                    paths = {p for p, _ in receiver.snapshot()}
                    if {"/api/v1/lane-webhooks/hub/osc-in", "/api/v1/lane-webhooks/hub/fs-in"}.issubset(paths):
                        break
                    time.sleep(0.05)
            finally:
                stop.set()
                hub_t.join(timeout=3.0)
                receiver.close()

            paths = {p for p, _ in receiver.snapshot()}
            self.assertIn("/api/v1/lane-webhooks/hub/osc-in", paths)
            self.assertIn("/api/v1/lane-webhooks/hub/fs-in", paths)
            self.assertEqual(rc_box, [0])

        # Worker crash must return non-zero exit code (1) instead of silently exiting 0.
        bad_git_route = [
            HubRouteSpec(
                id="bad-git",
                kind="git_watch",
                url="http://127.0.0.1:8935/api/v1/lane-webhooks/s/bad-git",
                protocol="masc_v1",
                secret_env="TEST_SECRET_BAD",
                arg="/nonexistent-masc-git-repo-path-404",
                interval_sec=0.05,
            )
        ]
        crash_rc = run_hub_routes(bad_git_route, env={"TEST_SECRET_BAD": "sec"}, stop=threading.Event())
        self.assertEqual(crash_rc, 1)

        # Config eagerly rejects malformed mqtt broker, non-http sse URL, and >16 port_knock ports.
        for bad_route in (
            {"id": "m", "kind": "mqtt", "url": "http://127.0.0.1:8935/h", "secret_env": "S", "arg": "not-a-host-port"},
            {"id": "s", "kind": "sse", "url": "http://127.0.0.1:8935/h", "secret_env": "S", "arg": "file:///etc/passwd"},
            {
                "id": "k",
                "kind": "port_knock",
                "url": "http://127.0.0.1:8935/h",
                "secret_env": "S",
                "arg": "127.0.0.1:" + ",".join(str(7000 + i) for i in range(17)),
            },
        ):
            with self.assertRaises(ValueError):
                parse_hub_config_text(json.dumps({"routes": [bad_route]}))

        # CLI rejects invalid --interval-sec, --stdin-pattern, --http-poll, --secret-env, --battery-below up front.
        for bad_argv in (
            ["--url", "http://127.0.0.1:8935/hook", "--git-watch", ".", "--interval-sec", "nan", "--dry-run"],
            ["--url", "http://127.0.0.1:8935/hook", "--stdin-pattern=[", "--dry-run"],
            ["--url", "http://127.0.0.1:8935/hook", "--http-poll", "file:///etc/passwd", "--dry-run"],
            ["--url", "http://127.0.0.1:8935/hook", "--power-watch", "--battery-below", "0", "--dry-run"],
            ["--url", "http://127.0.0.1:8935/hook", "--git-watch", ".", "--secret-env", "123BAD", "--dry-run"],
        ):
            with self.assertRaises(SystemExit) as sys_exit:
                hub_main(bad_argv)
            self.assertNotEqual(sys_exit.exception.code, 0)


if __name__ == "__main__":
    unittest.main()
