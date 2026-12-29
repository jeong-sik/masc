"""Exercise concurrent compute jobs, forced-command transport, and Lane tools."""

from __future__ import annotations

import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import hmac
from http.server import BaseHTTPRequestHandler, HTTPServer
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import socket
import sqlite3
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Condition, Event, Thread
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/firecracker"))
sys.path.insert(0, str(ROOT / "addons/compute"))
sys.path.insert(0, str(ROOT / "addons"))

from boot_plan import Refusal  # noqa: E402
from compute_guest import Cancellation, Cancelled, GuestTransportError, Profile, run_on_guest  # noqa: E402
from compute_jobs import Jobs  # noqa: E402
from compute_rpc import Server, dispatch, frame, operator_dispatch, packet  # noqa: E402
from completion import Route, deliver_one, watch  # noqa: E402
from protocol import webhook_event_id  # noqa: E402

SPEC = spec_from_file_location("compute_lane", ROOT / "addons/compute/worker.py")
assert SPEC is not None and SPEC.loader is not None
LANE = module_from_spec(SPEC)
SPEC.loader.exec_module(LANE)
PROFILE = Profile("sample:1", 1, 512, "64m", 30)
OWNERS = frozenset({"keeper-a", "keeper-b"})


def until(predicate, seconds=8):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(0.02)
    raise AssertionError("condition did not settle")


class Fixture:
    def __init__(self):
        self.changed = Condition()
        self.booted = {}
        self.entered = {}
        self.completed = {}
        self.released = {}
        self.refuse_release_once: set[str] = set()
        self.attempts: dict[str, int] = {}

    def boot(self, job, _profile):
        guest = {"id": "vm-" + job, "generation": job, "vsock": "fixture"}
        with self.changed:
            self.booted[job] = guest
        return guest

    def execute(self, job, _guest, _profile, request, cancellation: Cancellation):
        with self.changed:
            self.entered[job] = request
        while not self.completed.get(job):
            if cancellation.event.wait(0.01):
                cancellation.check()
        return {"ok": True, "output_failures": []}, {"files/report": request["argv"][0].encode()}

    def release(self, job, _guest, *, preserve_work):
        with self.changed:
            self.attempts[job] = self.attempts.get(job, 0) + 1
            if job in self.refuse_release_once:
                self.refuse_release_once.remove(job)
                raise Refusal("fixture refuses the first release")
            self.released[job] = preserve_work


class ComputeJobsTest(unittest.TestCase):
    def setUp(self):
        self.state = Path(self.enterContext(TemporaryDirectory()))
        self.backend = Fixture()
        self.jobs = Jobs(self.state, self.backend, {"small": PROFILE}, 2, 1024, 16)
        self.addCleanup(lambda: self.jobs.close())

    def submit(self, name, owner="keeper-a"):
        return self.jobs.submit(owner, {"request_id": name, "profile": "small", "argv": [name]})["job_id"]

    def phase(self, job, phase, owner="keeper-a"):
        return until(lambda: (view if (view := self.jobs.status(owner, job))["phase"] == phase else None))

    def test_parallel_jobs_queue_idempotency_isolation_and_retained_files(self):
        self.assertFalse(self.backend.booted)
        a, b, c = (self.submit(name) for name in ("a", "b", "c"))
        until(lambda: len(self.backend.entered) == 2)
        self.assertEqual({a, b}, set(self.backend.entered))
        self.assertEqual(self.jobs.status("keeper-a", c)["phase"], "queued")
        self.assertEqual(self.submit("a"), a)
        with self.assertRaises(Refusal):
            self.jobs.submit("keeper-a", {"request_id": "a", "profile": "small", "argv": ["changed"]})
        with self.assertRaises(Refusal):
            self.jobs.status("keeper-b", a)
        self.backend.completed[b] = True
        self.phase(b, "finished")
        until(lambda: c in self.backend.entered)
        self.assertEqual(self.jobs.status("keeper-a", a)["phase"], "running")
        self.assertEqual(self.jobs.file("keeper-a", b, "files/report")["data"], "Yg==")
        self.backend.completed[c] = True
        self.backend.completed[a] = True
        self.phase(c, "finished")
        self.phase(a, "finished")
        self.assertEqual(self.backend.released, {a: False, b: False, c: False})

    def test_cancel_releases_only_owned_guest_and_retries_unconfirmed_release(self):
        a, b = self.submit("a"), self.submit("b")
        until(lambda: len(self.backend.entered) == 2)
        with self.assertRaises(Refusal):
            self.jobs.cancel("keeper-b", a)
        self.backend.refuse_release_once.add(a)
        self.jobs.cancel("keeper-a", a)
        state = self.phase(a, "finished")
        self.assertEqual(state["outcome"], "cancelled")
        self.assertTrue(state["work_retained"])
        self.assertEqual(self.backend.attempts[a], 2)
        self.assertNotIn(b, self.backend.released)
        self.backend.completed[b] = True
        self.phase(b, "finished")

    def fail_next_phase_write(self, phase):
        failed = Event()

        def fail_once(next_phase):
            if next_phase == phase and not failed.is_set():
                failed.set()
                return 1
            return 0

        with self.jobs.write():
            self.jobs.db.create_function("fail_phase_write", 1, fail_once)
            self.jobs.db.execute("""
                CREATE TEMP TRIGGER fail_phase BEFORE UPDATE OF phase ON jobs
                WHEN fail_phase_write(NEW.phase)
                BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END
            """)
        return failed

    def test_scheduler_recovers_after_a_failed_assignment_write(self):
        failed = self.fail_next_phase_write("running")
        queued = self.submit("before-recovery")
        self.assertTrue(failed.wait(4))
        later = self.submit("during-recovery")
        for job in (queued, later):
            self.backend.completed[job] = True
            self.assertEqual(self.phase(job, "finished")["outcome"], "succeeded")

    def test_release_is_not_repeated_when_saving_its_status_fails(self):
        failed = self.fail_next_phase_write("finished")
        job = self.submit("release-status")
        self.backend.completed[job] = True
        self.assertTrue(failed.wait(4))
        self.assertEqual(self.phase(job, "finished")["outcome"], "succeeded")
        self.assertEqual(self.backend.attempts[job], 1)

    def test_restart_does_not_replay_an_unsettled_execution(self):
        job = self.submit("before-restart")
        until(lambda: job in self.backend.entered)
        self.jobs.close()
        self.assertEqual(self.backend.released, {job: True})
        with closing(sqlite3.connect(self.state / "jobs.sqlite3")) as db:
            settled = db.execute("SELECT phase, outcome FROM jobs WHERE id=?", (job,)).fetchone()
        self.assertEqual(settled, ("finished", "outcome_unknown"))

        # Persist the observable state of an interrupted process that
        # did not have time to write a terminal receipt.
        with closing(sqlite3.connect(self.state / "jobs.sqlite3")) as db, db:
            db.execute("UPDATE jobs SET phase='running',outcome=NULL,result=NULL WHERE id=?", (job,))
        self.backend = Fixture()
        self.jobs = Jobs(self.state, self.backend, {"small": PROFILE}, 2, 1024, 16)
        state = self.phase(job, "finished")
        self.assertEqual(state["outcome"], "outcome_unknown")
        self.assertEqual(self.backend.released, {job: True})
        self.assertFalse(self.backend.booted)

    def test_restart_settles_queued_jobs_that_exceed_new_capacity(self):
        state = self.state / "lower-limits"
        state.mkdir()
        before = Fixture()
        profiles = {"small": PROFILE, "large": Profile("sample:1", 2, 1024, "64m", 30)}
        large_request = {"request_id": "too-large", "profile": "large", "argv": ["large"]}
        with closing(Jobs(state, before, profiles, 2, 1024, 16)) as jobs:
            running = jobs.submit("keeper-b", {**large_request, "request_id": "running"})["job_id"]
            until(lambda: running in before.entered)
            large = jobs.submit("keeper-a", large_request)
            small = jobs.submit("keeper-a", {"request_id": "fits", "profile": "small", "argv": ["small"]})
            self.assertEqual((large["phase"], small["phase"]), ("queued", "queued"))

        after = Fixture()
        with closing(Jobs(state, after, {"small": PROFILE}, 1, 512, 16)) as jobs:
            large_id, small_id = large["job_id"], small["job_id"]
            refused = jobs.status("keeper-a", large_id)
            self.assertEqual((refused["phase"], refused["outcome"], refused["guest"]),
                             ("finished", "failed", None))
            self.assertEqual(jobs.submit("keeper-a", large_request), refused)
            self.assertEqual(jobs.completion("keeper-a")["completion"]["job_id"], large_id)
            jobs.acknowledge("keeper-a", large_id)
            until(lambda: small_id in after.entered)
            after.completed[small_id] = True
            small_receipt = until(lambda: jobs.completion("keeper-a")["completion"])
            self.assertEqual((small_receipt["job_id"], small_receipt["outcome"]), (small_id, "succeeded"))
            self.assertEqual(set(after.booted), {small_id})

    def test_authorized_lane_tool_stages_only_host_granted_artifacts(self):
        outer = self

        class Client:
            def call(self, owner, operation, args):
                return dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "keeper": owner, "operation": operation, "arguments": args,
                })

        context = {
            "caller": {"kind": "keeper", "name": "keeper-a"}, "tool": "compute_submit",
            "arguments": {"request_id": "stage", "profile": "small", "argv": ["hello"], "inputs": [
                {"path": "in.txt", "artifact": "authorized"},
            ]},
        }
        client = Client()
        with self.assertRaises(LANE.InvalidInput):
            LANE.answer(client, {"name": "lane_call", "arguments": context})
        context["files"] = {"authorized": {"mime_type": "text/plain", "data": "YQ=="}}
        response = LANE.answer(client, {"name": "lane_call", "arguments": context})
        job = response["structuredContent"]["job_id"]
        until(lambda: job in self.backend.entered)
        self.assertEqual(self.backend.entered[job]["inputs"], [{"path": "in.txt", "data": "YQ=="}])
        self.backend.completed[job] = True
        self.phase(job, "finished")
        context = {"caller": context["caller"], "tool": "compute_result_file",
                   "arguments": {"job_id": job, "name": "files/report"}}
        result = LANE.answer(client, {"name": "lane_call", "arguments": context})
        self.assertEqual(base64.b64decode(result["content"][1]["resource"]["blob"]), b"hello")
        context["arguments"]["name"] = "report"
        result = LANE.answer(client, {"name": "lane_call", "arguments": context})
        self.assertEqual(result["structuredContent"]["name"], "files/report")

    def test_operator_can_inspect_cancel_and_configure_with_its_own_forced_command(self):
        job = self.submit("owner-b", owner="keeper-b")
        self.phase(job, "running", owner="keeper-b")

        def send(action, operation, arguments, *, marker):
            request = {"worker": "test-worker", "operation": operation, "arguments": arguments}
            if action == "compute-request":
                request["keeper"] = "keeper-a"
            return subprocess.run(
                [sys.executable, str(ROOT / "tools/firecracker"), action, str(self.state)],
                env={**os.environ, "SSH_ORIGINAL_COMMAND": marker}, input=packet(request),
                capture_output=True, timeout=10, check=False,
            )

        with (Server(self.state / "compute.sock", self.jobs, "test-worker", OWNERS) as keeper,
              Server(self.state / "operator.sock", self.jobs, "test-worker", OWNERS, operator=True) as operator,
              ThreadPoolExecutor() as pool):
            futures = [pool.submit(server.serve_forever) for server in (keeper, operator)]
            try:
                denied = send("compute-request", "jobs", {}, marker="masc-compute-v1")
                self.assertFalse(json.loads(denied.stdout)["ok"])
                wrong_key = send("compute-request", "jobs", {}, marker="masc-compute-operator-v1")
                self.assertNotEqual(wrong_key.returncode, 0)

                def admin(operation, args=None):
                    return json.loads(send("compute-operator", operation, args or {},
                                           marker="masc-compute-operator-v1").stdout)

                listed = admin("jobs")["result"]["jobs"]
                self.assertEqual([(item["owner"], item["job_id"]) for item in listed], [("keeper-b", job)])
                self.assertTrue(admin("cancel", {"job_id": job})["result"]["cancel_requested"])
                self.assertEqual(self.phase(job, "finished", owner="keeper-b")["outcome"], "cancelled")
                former_job = self.submit("removed-owner", owner="former-keeper")
                self.backend.completed[former_job] = True
                self.phase(former_job, "finished", owner="former-keeper")
                arguments = {"keepers": ["keeper-a", "keeper-b", "former-keeper"]}
                batch = admin("completions", arguments)["result"]["completions"]
                self.assertEqual(batch, {
                    "keeper-b": {"job_id": job, "request_id": "owner-b", "outcome": "cancelled"},
                })
                denied = send("compute-request", "completions", arguments, marker="masc-compute-v1")
                self.assertFalse(json.loads(denied.stdout)["ok"])
                config = admin("settings")["result"]
                patch = {**config["settings"], "max_cpus": 1, "max_queued": 4}
                saved = admin("save_settings", {"revision": config["revision"], "settings": patch})
                self.assertEqual(saved["result"]["settings"], patch)
                self.assertFalse(admin("save_settings", {
                    "revision": config["revision"], "settings": config["settings"],
                })["ok"])
                self.assertFalse(admin("save_settings", {
                    "revision": saved["result"]["revision"], "settings": {**patch, "max_cpus": 9},
                })["ok"])
            finally:
                for server in (keeper, operator):
                    server.shutdown()
                for future in futures:
                    future.result(timeout=5)

        self.jobs.close()
        self.jobs = Jobs(self.state, self.backend, {"small": PROFILE}, 2, 1024, 16)
        self.assertEqual(self.jobs.settings()["settings"], patch)
        self.assertEqual(self.jobs.max_cpus, 1)

        class OperatorConnection:
            def call(_self, _keeper, operation, arguments):
                return operator_dispatch(self.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "operation": operation, "arguments": arguments,
                })

        a = self.submit("operator-download")
        self.backend.completed[a] = True
        self.phase(a, "finished")
        reply = LANE.operator_reply(OperatorConnection(), {"tool": "file", "arguments": {"job_id": a, "name": "files/report"}})
        self.assertEqual(base64.b64decode(reply["structuredContent"]["result"]["data"]), b"operator-download")
        self.assertFalse(reply["content"], "do not duplicate a binary result on the MCP wire")

    def test_linux_forced_command_only_accepts_its_protocol(self):
        path = self.state / "compute.sock"
        with Server(path, self.jobs, "test-worker", OWNERS) as server, ThreadPoolExecutor() as pool:
            serving = pool.submit(server.serve_forever)
            try:
                request = packet({"worker": "test-worker", "keeper": "keeper-a",
                                  "operation": "profiles", "arguments": {}})
                command = [sys.executable, str(ROOT / "tools/firecracker"),
                           "compute-request", str(self.state)]
                env = {**os.environ, "SSH_ORIGINAL_COMMAND": "masc-compute-v1"}
                result = subprocess.run(command, input=request, capture_output=True,
                                        timeout=10, env=env, check=True)
                self.assertEqual(json.loads(result.stdout)["result"]["profiles"][0]["name"], "small")
                denied = subprocess.run(command, input=request, capture_output=True, timeout=10,
                                        env={**env, "SSH_ORIGINAL_COMMAND": "other"}, check=False)
                self.assertNotEqual(denied.returncode, 0)
                self.assertFalse(denied.stdout)
            finally:
                server.shutdown()
                serving.result(timeout=5)
        self.assertFalse(self.backend.booted)

    def test_completion_is_acknowledged_only_for_the_matching_retained_event(self):
        job = self.submit("notify")
        self.backend.completed[job] = True
        self.phase(job, "finished")
        keyfile = self.state / "signing"
        keyfile.write_bytes(b"fixture-key")
        keyfile.chmod(0o600)
        requests = []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                outer.assertEqual(self.headers["X-MASC-Signature"],
                                  "sha256=" + hmac.digest(b"fixture-key", body, "sha256").hex())
                requests.append(body)
                expected = webhook_event_id("compute-ready", "builder", "compute-" + job)
                self.send_response(202)
                self.end_headers()
                self.wfile.write(json.dumps({
                    "state": "already_retained", "event_id": expected if len(requests) > 1 else "other",
                }).encode())

        class Client:
            def call(self, owner, operation, args):
                return dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "keeper": owner, "operation": operation, "arguments": args,
                })

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                route = Route("keeper-a", server.server_port, "compute-ready", "builder", keyfile)
                with self.assertRaises(LANE.InvalidInput):
                    deliver_one(Client(), route)
                self.assertEqual(self.jobs.completion("keeper-a")["completion"]["job_id"], job)
                self.assertTrue(deliver_one(Client(), route))
                self.assertFalse(deliver_one(Client(), route))
                self.assertEqual(requests[0], requests[1])
            finally:
                server.shutdown()
                thread.join()

    def test_watch_batches_idle_reads_and_delivers_each_owner_independently(self):
        jobs = {owner: self.submit("notify", owner=owner) for owner in sorted(OWNERS)}
        for owner, job in jobs.items():
            self.backend.completed[job] = True
            self.phase(job, "finished", owner=owner)
        keyfile = self.state / "signing"
        keyfile.write_bytes(b"fixture-key")
        keyfile.chmod(0o600)
        calls = []
        deliveries = []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                data = json.loads(body)
                binding = self.path.rsplit("/", 1)[-1]
                deliveries.append((binding, data["payload"]["job_id"]))
                self.send_response(202)
                self.end_headers()
                self.wfile.write(json.dumps({
                    "state": "retained",
                    "event_id": webhook_event_id("compute-ready", binding, data["delivery_id"]),
                }).encode())

        def read_completions(keepers):
            arguments = {"keepers": keepers}
            calls.append(("completions", arguments))
            reply = operator_dispatch(self.jobs, "test-worker", OWNERS, {
                "worker": "test-worker", "operation": "completions", "arguments": arguments,
            })
            return reply["completions"]

        class KeeperConnection:
            def call(self, owner, operation, args):
                calls.append((operation, args))
                return dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "keeper": owner, "operation": operation, "arguments": args,
                })

        class StopWhenIdle(Event):
            def wait(self, timeout=None):
                self.set()
                return True

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                routes = [
                    Route("keeper-a", server.server_port, "compute-ready", "keeper-a", self.state / "absent"),
                    Route("keeper-b", server.server_port, "compute-ready", "keeper-b", keyfile),
                ]
                sweep = ("completions", {"keepers": ["keeper-a", "keeper-b"]})
                with self.assertLogs(level="WARNING"):
                    watch(KeeperConnection(), routes, StopWhenIdle(), read_completions=read_completions)
                self.assertEqual(deliveries, [("keeper-b", jobs["keeper-b"])])
                self.assertEqual(calls, [sweep, ("acknowledge", {"job_id": jobs["keeper-b"]}), sweep])
                self.assertIsNone(self.jobs.completion("keeper-b")["completion"])
                self.assertEqual(self.jobs.completion("keeper-a")["completion"]["job_id"], jobs["keeper-a"])

                self.jobs.acknowledge("keeper-a", jobs["keeper-a"])
                calls.clear()
                watch(KeeperConnection(), routes, StopWhenIdle(), read_completions=read_completions)
                self.assertEqual(calls, [sweep])
            finally:
                server.shutdown()
                thread.join()

    def test_batch_read_distinguishes_refusal_from_uncertain_response(self):
        keyfile = self.state / "identity"
        keyfile.touch()
        client = LANE.Forward(host="localhost", user="compute", port=22, identity=keyfile,
                              known_hosts=keyfile, worker_id="test-worker", operator=True)
        refused = subprocess.CompletedProcess(client.argv, 0, b'{"ok":false,"error":"unsupported here"}\n')
        uncertain = subprocess.CompletedProcess(client.argv, 0, b'{"ok":false,"uncertain":true}\n')
        with patch.object(subprocess, "run", side_effect=[refused, uncertain]):
            self.assertIsNone(client.read_completions(["keeper-a"]))
            with self.assertRaises(LANE.UncertainReply):
                client.read_completions(["keeper-a"])


class GuestRelayTest(unittest.TestCase):
    identity = "a" * 40 + "/clean"

    def receive_request(self, connection, incoming):
        self.assertEqual(frame(incoming), b"CONNECT 1023\n")
        hello = json.dumps({
            "relay_version": 2, "source_identity": self.identity, "root_read_only": True,
            "no_new_privs": True, "uid": os.getuid(), "gid": os.getgid(),
        }).encode()
        connection.sendall(b"OK 1073741824\n" + struct.pack(">BI", 1, len(hello)) + hello)
        self.assertEqual(incoming.read(1), b"R")
        length = struct.unpack(">Q", incoming.read(8))[0]
        return incoming.read(length)

    def test_command_frame_includes_stdin_and_a_partial_result_is_not_replayed(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        received = []
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(address)
            listener.listen()
            listener.settimeout(2)

            def relay():
                for partial in (b"", b"OK 1073741824\n"):
                    pending, _ = listener.accept()
                    with pending, pending.makefile("rb") as incoming:
                        self.assertEqual(frame(incoming), b"CONNECT 1023\n")
                        if partial:
                            pending.sendall(partial)
                connection, _ = listener.accept()
                with connection, connection.makefile("rb") as incoming:
                    received.append(self.receive_request(connection, incoming))
                    connection.sendall(struct.pack(">BI", 2, 2) + b"ok")
                # Never sends a terminal relay frame.

            future = pool.submit(relay)
            with self.assertRaises(GuestTransportError):
                run_on_guest(address, self.identity, "/masc-work/fixture", ["cat"],
                             cancellation=Cancellation(), timeout=1, stdin=b"file")
            future.result(timeout=4)
        self.assertEqual(len(received), 1)
        self.assertEqual(received[0][-4:], b"file")
        self.assertEqual(json.loads(received[0][:-4])["stdin_len"], 4)

    def test_guest_cancellation_interrupts_reading_the_command_result(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        cancellation = Cancellation()
        started = Event()
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(address)
            listener.listen()
            listener.settimeout(2)

            def relay():
                connection, _ = listener.accept()
                with connection, connection.makefile("rb") as incoming:
                    connection.settimeout(2)
                    self.receive_request(connection, incoming)
                    started.set()
                    self.assertEqual(incoming.read(1), b"")

            relay_result = pool.submit(relay)
            command = pool.submit(run_on_guest, address, self.identity, "/masc-work/fixture", ["cat"],
                                  cancellation=cancellation, timeout=2)
            self.assertTrue(started.wait(2))
            cancellation.cancel()
            with self.assertRaises(Cancelled):
                command.result(timeout=2)
            relay_result.result(timeout=2)


if __name__ == "__main__":
    unittest.main()
