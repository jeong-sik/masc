"""Exercise concurrent compute jobs, forced-command transport, and Lane tools."""

from __future__ import annotations

import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, redirect_stderr, suppress
import hmac
from http.server import BaseHTTPRequestHandler, HTTPServer
from importlib.util import module_from_spec, spec_from_file_location
import io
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
from types import SimpleNamespace
import unittest
from unittest import mock
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/firecracker"))
sys.path.insert(0, str(ROOT / "addons/compute"))
sys.path.insert(0, str(ROOT / "addons"))

from boot_plan import Refusal  # noqa: E402
import compute_guest  # noqa: E402
from compute_guest import (  # noqa: E402
    Cancellation, Cancelled, GuestHandshakeTimeout, GuestTransportError, Profile, WorkspaceSyncFailed,
    run_on_guest,
)
import compute_workspaces  # noqa: E402
from compute_workspaces import Writeback  # noqa: E402
from compute_jobs import Jobs  # noqa: E402
from compute_rpc import Server, dispatch, frame, operator_dispatch, packet, serving  # noqa: E402
import fc_process  # noqa: E402
import workspace_ssh  # noqa: E402
from completion import Route, watch  # noqa: E402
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
        self.release_gates: dict[str, Event] = {}
        self.attempts: dict[str, int] = {}

    def boot(self, job, _profile, _caller):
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
        if job in self.release_gates:
            self.release_gates[job].wait()
        with self.changed:
            self.released[job] = preserve_work


class StopWhenIdle(Event):
    def wait(self, timeout=None):
        self.set()
        return True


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

    def call(self, owner, operation, arguments):
        return dispatch(self.jobs, "test-worker", OWNERS, {
            "worker": "test-worker", "keeper": owner, "operation": operation, "arguments": arguments,
        })

    def tool(self, name, arguments, *, files=None, owner="keeper-a"):
        return LANE.answer(self, {"name": "lane_call", "arguments": {
            "caller": {"kind": "keeper", "name": owner}, "tool": name, "arguments": arguments,
            "files": files or {},
        }}, wake_keepers={"keeper-a"})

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
            self.assertEqual(jobs.completions(OWNERS)["completions"]["keeper-a"]["job_id"], large_id)
            jobs.acknowledge("keeper-a", large_id)
            until(lambda: small_id in after.entered)
            after.completed[small_id] = True
            small_receipt = until(lambda: jobs.completions(OWNERS)["completions"].get("keeper-a"))
            self.assertEqual((small_receipt["job_id"], small_receipt["outcome"]), (small_id, "succeeded"))
            self.assertEqual(set(after.booted), {small_id})

    def test_discovery_distinguishes_missing_access_from_a_wrong_worker(self):
        caller = "keeper-c"
        result = LANE.answer(self, {"name": "lane_call", "arguments": {
            "caller": {"kind": "keeper", "name": caller}, "tool": "compute_profiles", "arguments": {},
        }}, wake_keepers={caller})
        self.assertFalse(result["isError"])
        unavailable = {"access": "not_granted", "profiles": []}
        self.assertEqual(result["structuredContent"], unavailable)
        self.assertEqual(json.loads(result["content"][0]["text"]), unavailable)
        with self.assertRaises(Refusal):
            self.call(caller, "profiles", {"owner": "keeper-a"})
        for owner in ("keeper-a", caller):
            with self.assertRaises(Refusal):
                dispatch(self.jobs, "different-worker", OWNERS, {
                    "worker": "test-worker", "keeper": owner, "operation": "profiles", "arguments": {},
                })
        for malformed in ("", None, "two words"):
            with self.assertRaises(Refusal):
                self.call(malformed, "profiles", {})
        with self.assertRaises(Refusal):
            self.tool("compute_submit", {"request_id": "ungranted", "profile": "small",
                                         "argv": ["hello"]}, owner=caller)
        self.assertFalse(self.backend.booted)
        self.assertEqual(self.jobs.queue_slots(), self.jobs.max_queued)
        approved = self.tool("compute_profiles", {})["structuredContent"]
        self.assertEqual(approved["access"], "granted")
        self.assertEqual(approved["profiles"][0]["name"], "small")
        self.assertTrue(approved["wake_on_finish"])
        self.assertEqual(approved["capacity"]["available_cpus"], 2)

    def test_authorized_lane_tool_stages_only_host_granted_artifacts(self):
        arguments = {"request_id": "stage", "profile": "small", "argv": ["hello"], "inputs": [
            {"path": "in.txt", "artifact": "authorized"},
        ]}
        with self.assertRaises(LANE.InvalidInput):
            self.tool("compute_submit", arguments)
        files = {"authorized": {"mime_type": "text/plain", "data": "YQ=="}}
        response = self.tool("compute_submit", arguments, files=files)
        job = response["structuredContent"]["job_id"]
        until(lambda: job in self.backend.entered)
        self.assertEqual(self.backend.entered[job]["inputs"], [{"path": "in.txt", "data": "YQ=="}])
        self.backend.completed[job] = True
        self.phase(job, "finished")
        result = self.tool("compute_result_file", {"job_id": job, "name": "files/report"})
        self.assertEqual(base64.b64decode(result["content"][1]["resource"]["blob"]), b"hello")
        result = self.tool("compute_result_file", {"job_id": job, "name": "report"})
        self.assertEqual(result["structuredContent"]["name"], "files/report")

    def test_keeper_group_runs_in_waves_and_wakes_once_after_the_last_release(self):
        request = {"request_id": "measure", "jobs": [
            {"name": name, "profile": "small", "argv": [name],
             "inputs": [{"path": "in", "artifact": "sample"}]} for name in ("a", "b", "c")
        ]}
        files = {"sample": {"mime_type": "text/plain", "data": "YQ=="}}
        with self.assertRaises(LANE.InvalidInput):
            self.tool("compute_group_submit", request)
        self.assertFalse(self.jobs.list_jobs(None)["jobs"])
        with ThreadPoolExecutor(max_workers=2) as pool:
            submissions = [pool.submit(self.tool, "compute_group_submit", request, files=files) for _ in range(2)]
            first, second = [task.result()["structuredContent"] for task in submissions]
        self.assertTrue(first["wake_on_finish"])
        self.assertEqual(first["group_id"], second["group_id"])
        group = {"group_id": first["group_id"]}
        a, b, c = [member["job_id"] for member in first["jobs"]]
        until(lambda: len(self.backend.entered) == 2)
        self.assertEqual(set(self.backend.booted), {a, b})
        self.assertEqual(self.backend.entered[a]["inputs"], [{"path": "in", "data": "YQ=="}])
        capacity = self.tool("compute_profiles", {})["structuredContent"]["capacity"]
        self.assertEqual((capacity["available_cpus"], capacity["available_memory_mib"], capacity["queue_slots"]),
                         (0, 0, self.jobs.max_queued - 1))
        for name in ("compute_group_status", "compute_group_cancel"):
            with self.assertRaises(Refusal):
                self.tool(name, group, owner="keeper-b")
        self.backend.completed[b] = True
        until(lambda: c in self.backend.entered)
        self.assertIn(b, self.backend.released)
        self.assertFalse(self.jobs.completions(OWNERS)["completions"])
        with self.assertRaises(Refusal):
            self.call("keeper-a", "group_acknowledge", group)
        with self.assertRaises(Refusal):
            self.call("keeper-a", "acknowledge", {"job_id": b})
        self.backend.completed[a] = self.backend.completed[c] = True
        until(lambda: self.tool("compute_group_status", group)["structuredContent"]["finished"])
        self.assertEqual(set(self.backend.released), {a, b, c})
        result = self.tool("compute_result_file", {"job_id": c, "name": "report"})
        self.assertEqual(base64.b64decode(result["content"][1]["resource"]["blob"]), b"c")
        self.assertEqual(self.jobs.completions(OWNERS)["completions"], {
            "keeper-a": {**group, "request_id": "measure", "outcome": "succeeded"},
        })
        with self.assertRaises(Refusal):
            self.call("keeper-b", "group_acknowledge", group)
        self.call("keeper-a", "group_acknowledge", group)
        self.assertFalse(self.jobs.completions(OWNERS)["completions"])
        settled = self.tool("compute_group_submit", request, files=files)["structuredContent"]
        self.assertTrue(settled["completion_retained"])
        self.assertEqual(len(self.jobs.list_jobs(None)["jobs"]), 3)

    def test_group_admission_is_atomic_and_cancellation_survives_restart(self):
        first = {"name": "first", "profile": "small", "argv": ["sample"]}
        second = {**first, "name": "second"}
        request = {"request_id": "compare", "jobs": [first, second]}
        settings = self.jobs.settings()
        limited = self.jobs.save_settings(settings["revision"], {**settings["settings"], "max_queued": 1})
        with self.assertRaises(Refusal):
            self.tool("compute_group_submit", request)
        self.jobs.save_settings(limited["revision"], settings["settings"])
        for invalid in (first, {**second, "profile": "missing"}):
            with self.assertRaises(Refusal):
                self.tool("compute_group_submit", {**request, "jobs": [first, invalid]})
        self.assertFalse(self.jobs.list_jobs(None)["jobs"])
        unrelated = self.submit("other", owner="keeper-b")
        until(lambda: unrelated in self.backend.entered)
        receipt = self.tool("compute_group_submit", request)["structuredContent"]
        group = {"group_id": receipt["group_id"]}
        a, b = [item["job_id"] for item in receipt["jobs"]]
        until(lambda: a in self.backend.entered)
        with self.assertRaises(Refusal):
            self.tool("compute_group_submit", {**request, "jobs": [second]})
        with self.assertRaises(Refusal):
            self.submit("compare")
        self.tool("compute_group_cancel", group)
        self.phase(a, "finished")
        self.assertNotIn(b, self.backend.booted)
        self.assertIn(a, self.backend.released)
        self.assertNotIn(unrelated, self.backend.released)
        self.backend.completed[unrelated] = True
        self.phase(unrelated, "finished", owner="keeper-b")
        self.jobs.close()
        self.backend = Fixture()
        self.jobs = Jobs(self.state, self.backend, {"small": PROFILE}, 2, 1024, 16)
        replay = self.tool("compute_group_submit", request)["structuredContent"]
        self.assertEqual(replay["group_id"], group["group_id"])
        self.assertTrue(replay["finished"])
        self.assertEqual([row["outcome"] for row in replay["jobs"]], ["cancelled", "cancelled"])
        self.assertEqual(self.jobs.completions(OWNERS)["completions"]["keeper-a"]["outcome"], "cancelled")
        self.assertFalse(self.backend.booted)

    def test_unconfirmed_release_keeps_capacity_and_does_not_block_other_completions(self):
        request = {"request_id": "trial", "jobs": [
            {"name": "part", "profile": "small", "argv": ["part"]},
        ]}
        group = self.tool("compute_group_submit", request)["structuredContent"]
        job = group["jobs"][0]["job_id"]
        until(lambda: job in self.backend.entered)
        release = self.backend.release_gates[job] = Event()
        self.addCleanup(release.set)
        self.backend.refuse_release_once.add(job)
        self.backend.completed[job] = True
        until(lambda: self.jobs.status("keeper-a", job)["cleanup_error"])
        self.assertEqual(self.tool("compute_profiles", {})["structuredContent"]["capacity"]["available_cpus"], 1)
        self.assertFalse(self.jobs.completions(OWNERS)["completions"])
        single = self.submit("separate")
        self.backend.completed[single] = True
        self.phase(single, "finished")
        self.assertEqual(self.jobs.completions(OWNERS)["completions"]["keeper-a"]["job_id"], single)
        self.jobs.acknowledge("keeper-a", single)
        release.set()
        self.phase(job, "finished")
        self.assertEqual(self.jobs.completions(OWNERS)["completions"]["keeper-a"]["group_id"], group["group_id"])

    def test_group_preserves_each_result_and_reports_the_most_serious_outcome(self):
        execute = self.backend.execute

        def mixed(job, guest, profile, request, cancellation):
            if request["argv"] == ["lost-receipt"]:
                raise GuestTransportError("fixture connection interrupted")
            if request["argv"] == ["exit-nonzero"]:
                return {"ok": False, "output_failures": []}, {}
            return execute(job, guest, profile, request, cancellation)

        cases = [
            (["ok", "cancel"], ["succeeded", "cancelled"], "cancelled"),
            (["ok", "cancel", "exit-nonzero"], ["succeeded", "cancelled", "failed"], "failed"),
            (["ok", "cancel", "exit-nonzero", "lost-receipt"],
             ["succeeded", "cancelled", "failed", "outcome_unknown"], "outcome_unknown"),
        ]
        with mock.patch.object(self.backend, "execute", mixed):
            for commands, outcomes, expected in cases:
                with self.subTest(expected=expected):
                    reply = self.tool("compute_group_submit", {"request_id": expected, "jobs": [
                        {"name": cmd, "profile": "small", "argv": [cmd]} for cmd in commands
                    ]})["structuredContent"]
                    group = {"group_id": reply["group_id"]}
                    self.backend.completed[reply["jobs"][0]["job_id"]] = True
                    self.tool("compute_cancel", {"job_id": reply["jobs"][1]["job_id"]})
                    until(lambda: self.tool("compute_group_status", group)["structuredContent"]["finished"])
                    final = self.tool("compute_group_status", group)["structuredContent"]
                    self.assertEqual([job["outcome"] for job in final["jobs"]], outcomes)
                    self.assertEqual(final["outcome"], expected)
                    completion = self.jobs.completions(OWNERS)["completions"]["keeper-a"]
                    self.assertEqual((completion["group_id"], completion["outcome"]), (group["group_id"], expected))
                    self.call("keeper-a", "group_acknowledge", group)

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
                denied = send("compute-request", "jobs", {}, marker="masc-compute-v2")
                self.assertFalse(json.loads(denied.stdout)["ok"])
                wrong_key = send("compute-request", "jobs", {}, marker="masc-compute-operator-v2")
                self.assertNotEqual(wrong_key.returncode, 0)
                stub = self.state / "stub"
                stub.touch()
                client = LANE.Forward(host="localhost", user="compute", port=22, identity=stub,
                                      known_hosts=stub, worker_id="test-worker", operator=True)
                for code in (wrong_key.returncode, 255):
                    failed = subprocess.CompletedProcess(client.argv, code, stdout=b"", stderr=b"private-host-detail")
                    with mock.patch.object(subprocess, "run", return_value=failed):
                        unavailable = LANE.operator_reply(client, {"tool": "cancel", "arguments": {"job_id": job}})
                    payload = unavailable["structuredContent"]
                    self.assertEqual(payload["status"], "outcome_unknown")
                    self.assertEqual(payload["result"]["ssh"], {"command": client.argv[-1], "exit_status": code})
                    self.assertNotIn(failed.stderr.decode(), json.dumps(unavailable))
                self.assertFalse(self.jobs.status("keeper-b", job)["cancel_requested"])

                def admin(operation, args=None):
                    return json.loads(send("compute-operator", operation, args or {},
                                           marker="masc-compute-operator-v2").stdout)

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
                denied = send("compute-request", "completions", arguments, marker="masc-compute-v2")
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
                env = {**os.environ, "SSH_ORIGINAL_COMMAND": "masc-compute-v2"}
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

    def test_group_notification_retries_the_batch_and_requires_the_matching_retained_event(self):
        group = self.tool("compute_group_submit", {"request_id": "notify", "jobs": [
            {"name": name, "profile": "small", "argv": ["private", name]} for name in ("a", "b")
        ]})["structuredContent"]
        for member in group["jobs"]:
            self.backend.completed[member["job_id"]] = True
            self.phase(member["job_id"], "finished")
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
                expected = webhook_event_id("compute-ready", "builder", "compute-" + group["group_id"])
                self.send_response(202)
                self.end_headers()
                self.wfile.write(json.dumps({
                    "state": "already_retained", "event_id": expected if len(requests) > 1 else "other",
                }).encode())

        class Operator:
            def __init__(self):
                self.calls = 0

            def call(self, _owner, operation, args):
                self.calls += 1
                if self.calls <= 2:
                    raise LANE.InvalidInput("batch read refused")
                return operator_dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "operation": operation, "arguments": args,
                })

        with HTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                route = Route("keeper-a", server.server_port, "compute-ready", "builder", keyfile)
                operator = Operator()
                class ObserveRecovery(Event):
                    def wait(self, timeout=None):
                        if operator.calls >= 3:
                            self.set()
                        return self.is_set()

                with self.assertLogs(level="WARNING") as warnings:
                    watch(self, [route], ObserveRecovery(), operator=operator)
                self.assertEqual(len(requests), 1)
                # One outage warning, then one separate webhook retention failure.
                self.assertEqual(len(warnings.records), 2)
                self.assertEqual(self.jobs.completions(OWNERS)["completions"]["keeper-a"]["group_id"],
                                 group["group_id"])
                watch(self, [route], StopWhenIdle(), operator=operator)
                self.assertFalse(self.jobs.completions(OWNERS)["completions"])
                self.assertEqual(json.loads(requests[0])["payload"], {
                    "kind": "compute_group_finished", "group_id": group["group_id"],
                    "request_id": "notify", "outcome": "succeeded",
                })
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

        class Operator:
            def call(self, _owner, operation, args):
                calls.append((operation, args))
                return operator_dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "operation": operation, "arguments": args,
                })

        class KeeperConnection:
            def call(self, owner, operation, args):
                calls.append((operation, args))
                return dispatch(outer.jobs, "test-worker", OWNERS, {
                    "worker": "test-worker", "keeper": owner, "operation": operation, "arguments": args,
                })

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
                    watch(KeeperConnection(), routes, StopWhenIdle(), operator=Operator())
                self.assertEqual(deliveries, [("keeper-b", jobs["keeper-b"])])
                self.assertEqual(calls, [sweep, ("acknowledge", {"job_id": jobs["keeper-b"]}), sweep])
                pending = self.jobs.completions(OWNERS)["completions"]
                self.assertNotIn("keeper-b", pending)
                self.assertEqual(pending["keeper-a"]["job_id"], jobs["keeper-a"])

                self.jobs.acknowledge("keeper-a", jobs["keeper-a"])
                calls.clear()
                watch(KeeperConnection(), routes, StopWhenIdle(), operator=Operator())
                self.assertEqual(calls, [sweep])
            finally:
                server.shutdown()
                thread.join()


class WorkspaceFixture(Fixture):
    identity = "a" * 40 + "/clean"
    silence_sec = 30

    def __init__(self, socket_path):
        super().__init__()
        self.path = socket_path
        self.generations = []
        self.starting = Event()
        self.can_start = Event()
        self.flush_started = Event()
        self.flush_gate = Event()
        self.flush_gate.set()
        self.flush_error = False
        self.can_answer = Event()
        self.can_answer.set()
        # By generation: whether the guest was asked to save at its end.
        self.saves = {}

    def sync_guest(self, guest, *, caller, within):
        if within is None:
            while not self.can_answer.wait(0.01):
                caller.check()
            return
        self.flush_started.set()
        if not self.flush_gate.wait(timeout=8) or self.flush_error:
            raise GuestTransportError("workspace fixture flush failed")

    def start_guest(self, name, profile, _caller):
        self.starting.set()
        if not self.can_start.wait(timeout=8):
            raise Refusal("workspace fixture did not release boot")
        self.generations.append((name, profile.work_size))
        return {"generation": str(len(self.generations)), "vsock": self.path}

    def release_guest(self, name, guest, *, save):
        if guest is not None:
            self.saves[guest["generation"]] = save
        self.release(name, guest, preserve_work=True)


class WorkspaceTest(unittest.TestCase):
    def setUp(self):
        self.state = Path(self.enterContext(TemporaryDirectory()))
        self.backend = WorkspaceFixture(str(self.state / "vm"))
        profiles = {"small": PROFILE, "large": Profile("sample:1", 2, 1024, "64m", 30)}
        self.jobs = Jobs(self.state, self.backend, profiles, 2, 1024, 16)
        self.addCleanup(self.jobs.close)
        specs = workspace_ssh.declarations({
            name: {"profile": "small", "work_size": "2g", "idle_sec": 30}
            for name in ("alpha", "beta", "gamma", "delta")
        }, self.jobs.profiles)
        self.address = self.state / "workspace.sock"
        self.server = self.enterContext(workspace_ssh.Server(self.address, self.jobs, self.backend, specs))
        self.enterContext(serving(self.server, "test-workspaces"))
        self.addCleanup(self.backend.can_start.set)

    def capacity(self):
        free = self.jobs.available_profiles()["capacity"]
        return free["available_cpus"], free["available_memory_mib"]

    def request(self, keeper, action="run"):
        channel = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
        channel.settimeout(6)
        channel.connect(str(self.address))
        channel.sendall(f"{keeper} {action}\n".encode())
        return channel

    def borrow(self, channel):
        response, fds, _, _ = socket.recv_fds(channel, 1, 1)
        for fd in fds:
            os.close(fd)
        self.assertEqual((response, len(fds)), (b"+", 1))

    def guest(self):
        # Keep the real socket handoff and admission. Only guest launch
        # and its already-tested vsock handshake are outside this fixture.
        def grant(_path, _identity, _cancellation, callback, *, starting, within):
            with socket.socket() as conn:
                callback(conn, None)

        self.enterContext(mock.patch.object(workspace_ssh, "with_guest", grant))

    def report(self):
        return operator_dispatch(self.jobs, "test", OWNERS, {
            "worker": "test", "operation": "workspace_overview", "arguments": {"profile": "small"},
        })

    def waiting(self):
        return self.report()["capacity"]["workspace_queue"]["waiting"]

    def fill(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        second = self.request("beta")
        self.borrow(second)
        return first, second

    def test_waiters_share_a_boot_in_order_and_only_after_confirmed_release(self):
        first, second = self.fill()
        gate = self.backend.release_gates["alpha"] = Event()
        self.addCleanup(gate.set)
        earlier = self.request("gamma")
        until(lambda: self.waiting() == 1)
        later = self.request("delta")
        until(lambda: self.waiting() == 2)
        sibling = self.request("gamma")
        until(lambda: len(self.jobs.workspaces.waiting["gamma"].callers) == 2)
        first.close()
        until(lambda: "alpha" in self.backend.attempts)
        self.assertEqual(self.capacity(), (0, 0))
        self.assertEqual(self.waiting(), 2)
        self.assertEqual(self.backend.generations, [("alpha", "2g"), ("beta", "2g")])
        gate.set()
        self.borrow(earlier)
        self.borrow(sibling)
        self.assertTrue(self.backend.released["alpha"])
        self.assertEqual(self.waiting(), 1)
        self.assertEqual(self.report()["activity"]["3"]["users"], 2)
        self.assertNotIn("beta", self.backend.attempts)
        second.close()
        self.borrow(later)
        self.assertEqual(self.waiting(), 0)
        self.assertEqual(self.backend.generations, [(owner, "2g") for owner in ("alpha", "beta", "gamma", "delta")])

    def test_disconnect_frees_a_queue_slot_without_any_vm_change_and_stop_drops_waiters(self):
        first, _ = self.fill()
        config = self.jobs.settings()
        self.jobs.save_settings(config["revision"], {**config["settings"], "max_queued": 1})
        left = self.request("gamma")
        until(lambda: self.waiting() == 1)
        sibling = self.request("gamma")
        until(lambda: len(self.jobs.workspaces.waiting["gamma"].callers) == 2)
        left.close()
        until(lambda: len(self.jobs.workspaces.waiting["gamma"].callers) == 1)
        self.assertEqual(self.report()["capacity"]["workspace_queue"]["limit"], 1)
        self.assertEqual(self.jobs.available_profiles()["capacity"]["queue_slots"], 1)
        with self.assertLogs(level="WARNING"):
            self.assertEqual(self.request("delta").recv(1), b"")
        # Reusing a live VM still works with both the hardware and queue full.
        self.borrow(self.request("beta"))
        sibling.close()
        until(lambda: self.waiting() == 0)
        next_client = self.request("delta")
        until(lambda: self.waiting() == 1)
        first.close()
        self.borrow(next_client)
        blocked = self.request("gamma")
        until(lambda: self.waiting() == 1)
        self.jobs.stop_admission()
        self.assertEqual(blocked.recv(1), b"")
        self.assertEqual(self.waiting(), 0)
        self.assertNotIn(("gamma", "2g"), self.backend.generations)

    def test_only_a_command_opening_bridges_the_probe_and_gives_up_when_either_peer_leaves(self):
        for ending in ("probe", "ready", "cancelled", "worker cutoff"):
            with self.subTest(ending=ending):
                control, worker = socket.socketpair()
                source, sender = socket.socketpair()
                output, receiver = socket.socketpair()
                for endpoint in (control, worker, source, sender, output, receiver):
                    self.enterContext(endpoint)
                    endpoint.settimeout(3)
                if ending != "probe":
                    sender.sendall(b"+")
                finished = Event()

                def bridge():
                    with control:
                        workspace_ssh.handoff_probe(control, source.fileno(), output.fileno())
                    finished.set()

                handoff = Thread(target=bridge, daemon=True)
                handoff.start()
                if ending != "probe":
                    self.assertEqual(worker.recv(1), workspace_ssh.FIRST_RUN)
                    self.assertEqual(receiver.recv(1), b"+")
                    self.assertFalse(finished.is_set())
                    if ending == "ready":
                        sender.sendall(b"-")
                    elif ending == "cancelled":
                        receiver.close()
                    else:
                        worker.shutdown(socket.SHUT_WR)
                self.assertTrue(finished.wait(timeout=3))
                handoff.join()
                self.assertEqual(worker.recv(1), b"")

    def test_server_keeps_a_probed_guest_until_the_run_has_joined(self):
        self.guest()
        self.backend.can_start.set()
        self.server.specs = compute_workspaces.Workspace("small", "2g", 30)
        received = Event()
        heard = self.jobs.workspaces.heard

        def probe_finished(name):
            heard(name)
            received.set()

        with mock.patch.object(self.jobs.workspaces, "heard", probe_finished):
            master = self.request("alpha", "open")
            self.borrow(master)
            master.sendall(workspace_ssh.FIRST_RUN)
            self.assertTrue(received.wait(timeout=3))
        # The probe response has been read. If the server immediately
        # detached, it would have returned this guest to the idle pool.
        command = self.request("alpha")
        self.borrow(command)
        before = self.report()["activity"]["1"]
        self.assertEqual(before["users"], 2)
        self.assertIsNone(before["idle_for_sec"])
        master.sendall(b"-")
        self.assertEqual(master.recv(1), b"")
        until(lambda: self.report()["activity"]["1"]["users"] == 1)
        command.close()
        until(lambda: self.report()["capacity"]["idle"] == 1)
        self.assertEqual(self.backend.generations, [("alpha", "2g")])

    def test_a_stalled_pool_master_cannot_pin_the_probed_vm(self):
        self.guest()
        self.backend.can_start.set()
        self.server.specs = compute_workspaces.Workspace("small", "2g", 1)
        master = self.request("alpha", "open")
        self.borrow(master)
        # Simulate loss of the client after it asked to bridge the probe
        # but without a socket close. A live master must not pin the VM.
        master.sendall(workspace_ssh.FIRST_RUN)
        self.assertEqual(master.recv(1), b"")
        until(lambda: self.capacity() == (2, 1024))
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertEqual(self.waiting(), 0)

    def test_concurrent_reopens_share_the_returning_disk_even_with_a_full_queue(self):
        first, _ = self.fill()
        config = self.jobs.settings()
        self.jobs.save_settings(config["revision"], {**config["settings"], "max_queued": 1})
        gate = self.backend.release_gates["alpha"] = Event()
        self.addCleanup(gate.set)
        other = self.request("gamma")
        until(lambda: self.waiting() == 1)
        first.close()
        until(lambda: "alpha" in self.backend.attempts)
        reopened = [self.request("alpha") for _ in range(3)]
        until(lambda: len(self.jobs.workspaces.allocations["alpha"].callers) == len(reopened))
        self.assertEqual(self.waiting(), 1)
        other.close()
        until(lambda: self.waiting() == 0)
        gate.set()
        for channel in reopened:
            self.borrow(channel)
        self.assertEqual(self.waiting(), 0)
        self.assertEqual(self.backend.generations.count(("alpha", "2g")), 2)
        self.assertEqual(self.jobs.workspaces.allocations["alpha"].users, len(reopened))

    def test_returned_disk_cannot_lose_the_next_queue_place_to_wakeup_order(self):
        first, _ = self.fill()
        config = self.jobs.settings()
        self.jobs.save_settings(config["revision"], {**config["settings"], "max_queued": 1})
        gate = self.backend.release_gates["alpha"] = Event()
        self.addCleanup(gate.set)
        # Force alpha's returning client to get the lock before gamma,
        # which can use that returned slot but is still in the queue.
        changes = self.jobs.changed
        wait = changes.wait_connected
        pool = self.jobs.workspaces
        alpha_first = Event()
        let_gamma_start = Event()

        def wake_returnee_first(caller):
            ahead = pool.waiting.get("gamma")
            queued = ahead is not None and caller in ahead.callers
            if not queued and "alpha" not in pool.allocations and ahead is not None:
                alpha_first.set()
                changes.notify_all()
            wait(caller)
            if queued and "alpha" not in pool.allocations:
                changes.wait_for(let_gamma_start.is_set, timeout=8)

        self.enterContext(mock.patch.object(changes, "wait_connected", wake_returnee_first))
        earlier = self.request("gamma")
        until(lambda: self.waiting() == 1)
        first.close()
        until(lambda: "alpha" in self.backend.attempts)
        reopened = self.request("alpha")
        until(lambda: len(pool.allocations["alpha"].callers) == 1)
        gate.set()
        try:
            self.assertTrue(alpha_first.wait(timeout=3))
            # Gamma has a slot, alpha has the only queue place. A third
            # owner must not overtake alpha while gamma is still waking.
            self.assertEqual(self.waiting(), 1)
            with self.assertLogs(level="WARNING"):
                self.assertEqual(self.request("delta").recv(1), b"")
        finally:
            with changes:
                let_gamma_start.set()
                changes.notify_all()
        self.borrow(earlier)
        until(lambda: self.waiting() == 1)
        self.assertEqual(self.capacity(), (0, 0))
        earlier.close()
        self.borrow(reopened)
        self.assertEqual(self.waiting(), 0)
        self.assertEqual([name for name, _ in self.backend.generations],
                         ["alpha", "beta", "gamma", "alpha"])

    def test_smaller_request_can_use_spare_capacity_and_settings_changes_wake_the_queue(self):
        self.guest()
        self.backend.can_start.set()
        self.borrow(self.request("alpha"))
        assert isinstance(self.server.specs, dict)
        self.server.specs["gamma"] = compute_workspaces.Workspace("large", "2g", 30)
        larger = self.request("gamma")
        until(lambda: self.waiting() == 1)
        self.assertEqual(self.report()["capacity"]["available_cpus"], 1)
        smaller = self.request("delta")
        self.borrow(smaller)
        self.assertEqual(self.waiting(), 1)
        smaller.close()
        until(lambda: self.report()["capacity"]["idle"] == 1)
        config = self.jobs.settings()
        settings = config["settings"]
        settings["profiles"]["large"].update(cpus=1, memory_mib=512)
        self.jobs.save_settings(config["revision"], settings)
        self.borrow(larger)
        self.assertEqual(self.backend.released, {"delta": True})
        self.assertEqual(self.capacity(), (0, 0))

    def test_concurrent_workspace_channels_hold_one_slot_until_the_last_returns(self):
        self.guest()
        call = {"worker": "test", "operation": "workspace_activity", "arguments": {}}

        def activity():
            return operator_dispatch(self.jobs, "test", OWNERS, call)

        with self.assertRaises(Refusal):
            dispatch(self.jobs, "test", OWNERS, {**call, "keeper": "keeper-a"})
        with self.assertRaises(Refusal):
            dispatch(self.jobs, "test", OWNERS, {**call, "keeper": "keeper-a",
                                                 "operation": "workspace_overview", "arguments": {"profile": "small"}})
        with self.assertRaises(Refusal):
            operator_dispatch(self.jobs, "test", OWNERS, {**call, "arguments": {"keeper": "alpha"}})
        a = self.request("alpha")
        self.assertTrue(self.backend.starting.wait(3))
        self.assertEqual(activity(), {})
        starting = self.report()["capacity"]
        self.assertEqual((starting["starting"], starting["busy"], starting["available_cpus"]), (1, 0, 1))
        b = self.request("alpha")
        self.assertEqual(self.capacity(), (1, 512))
        self.backend.can_start.set()
        self.borrow(a)
        self.borrow(b)
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertEqual(activity(), {"1": {"users": 2, "idle_for_sec": None}})
        busy = self.report()["capacity"]
        self.assertEqual((busy["busy"], busy["reserved_memory_mib"], busy["available_memory_mib"]), (1, 512, 512))
        beta = self.request("beta")
        self.borrow(beta)
        self.assertEqual(self.capacity(), (0, 0))
        gamma = self.request("gamma")
        until(lambda: self.waiting() == 1)
        gate = self.backend.release_gates["alpha"] = Event()
        self.addCleanup(gate.set)
        self.backend.flush_gate.clear()
        self.addCleanup(self.backend.flush_gate.set)
        job = self.jobs.submit("alpha", {"request_id": "compare", "profile": "small", "argv": ["run"]})
        a.close()
        until(lambda: self.jobs.workspaces.allocations["alpha"].users == 1)
        self.assertEqual(activity()["1"]["users"], 1)
        self.assertEqual(self.jobs.status("alpha", job["job_id"])["phase"], "queued")
        self.assertFalse(self.backend.attempts)
        b.close()
        self.assertTrue(self.backend.flush_started.wait(3))
        self.assertNotIn("1", activity())
        pending = self.report()["capacity"]
        self.assertEqual((pending["queued_jobs"], pending["releasing"], pending["available_cpus"]), (1, 1, 0))
        self.assertNotIn("alpha", self.backend.attempts)
        self.assertEqual(self.capacity(), (0, 0))
        # A queued job keeps priority while the workspace waits for its turn.
        self.assertEqual(self.waiting(), 1)
        self.backend.flush_gate.set()
        until(lambda: "alpha" in self.backend.attempts)
        self.assertEqual(self.capacity(), (0, 0))
        self.assertFalse(self.backend.entered)
        gate.set()
        until(lambda: job["job_id"] in self.backend.entered)
        self.assertTrue(self.backend.released["alpha"])
        self.assertNotIn("beta", self.backend.attempts)
        self.assertEqual(self.waiting(), 1)
        self.backend.completed[job["job_id"]] = True
        self.borrow(gamma)
        self.assertEqual(self.waiting(), 0)
        beta.close()

    def test_warm_reuse_and_pressure_from_another_keeper_do_not_take_an_active_disk(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        first.close()
        until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
        idle = self.jobs.workspaces.activity()["1"]
        self.assertEqual(idle["users"], 0)
        self.assertGreaterEqual(idle["idle_for_sec"], 0)
        again = self.request("alpha")
        self.borrow(again)
        self.assertEqual(self.jobs.workspaces.activity()["1"], {"users": 1, "idle_for_sec": None})
        spare = self.request("beta")
        self.borrow(spare)
        self.assertEqual(len(self.backend.generations), 2)
        spare.close()
        until(lambda: self.jobs.workspaces.allocations["beta"].idle is not None)
        later = self.request("gamma")
        self.borrow(later)
        self.assertEqual(self.backend.released, {"beta": True})
        self.assertEqual(self.capacity(), (0, 0))

    def test_failed_flush_is_logged_and_returns_workspace_capacity(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        self.borrow(self.request("beta"))
        self.backend.flush_error = True
        with self.assertLogs(level="WARNING"):
            first.close()
            until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
            self.borrow(self.request("gamma"))
        self.assertTrue(self.backend.released["alpha"])
        self.assertNotIn("alpha", self.jobs.workspaces.allocations)

    def test_image_without_syncfs_never_accepts_a_write(self):
        self.guest()
        self.backend.can_start.set()
        with self.assertLogs(level="WARNING"), mock.patch.object(
                self.backend, "sync_guest", side_effect=Refusal("sync unavailable")):
            self.assertEqual(self.request("alpha").recv(1), b"")
        until(lambda: self.capacity() == (2, 1024))
        self.assertEqual(self.backend.released, {"alpha": True})

    def test_sync_error_stays_unconfirmed_even_if_the_vm_stop_is_retried(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        self.borrow(self.request("beta"))
        self.backend.refuse_release_once.add("alpha")
        with self.assertLogs(level="WARNING") as messages, mock.patch.object(
                self.backend, "sync_guest", side_effect=[WorkspaceSyncFailed("writeback I/O error"), None]) as sync:
            first.close()
            until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
            pending = self.request("gamma")
            until(lambda: self.report()["capacity"]["unconfirmed"] == 1)
            pending.close()
            until(lambda: self.waiting() == 0)
            self.assertEqual(self.capacity(), (0, 0))
            until(lambda: self.capacity() == (1, 512))
            until(lambda: any(getattr(log, "writeback", None) == Writeback.UNCONFIRMED for log in messages.records))
        self.assertEqual(self.backend.attempts["alpha"], 2)
        self.assertTrue(self.backend.released["alpha"])
        sync.assert_called_once()

    def test_stalled_agent_detaches_ssh_before_bounded_flush_and_returns_its_slot(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        first.close()
        until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
        gate = Event()
        self.addCleanup(gate.set)

        def stalled(*_args, **_kwargs):
            self.backend.flush_started.set()
            gate.wait(8)
            raise GuestHandshakeTimeout("agent never answered")

        with (self.assertLogs(level="WARNING"),
              mock.patch.object(workspace_ssh, "with_guest", side_effect=GuestTransportError("broke off")),
              mock.patch.object(self.backend, "sync_guest", side_effect=stalled) as sync):
            client = self.request("alpha")
            self.assertTrue(self.backend.flush_started.wait(3))
            self.assertEqual(client.recv(1), b"")
            self.assertEqual(self.capacity(), (1, 512))
            gate.set()
            until(lambda: self.capacity() == (2, 1024))
        sync.assert_called_once()
        # It did not manage the sync, so it is not asked for another save.
        self.assertEqual(self.backend.saves, {"1": False})

    def still_clock(self):
        """Its one item is the time in seconds, and only a test moves it."""
        clock = [int(time.monotonic()) + 1]
        self.enterContext(mock.patch.object(compute_workspaces, "time", SimpleNamespace(monotonic=lambda: clock[0])))
        return clock

    def silent_first_guest(self, *, client_stays):
        """Generation 1 says nothing, later ones answer. A client stays [client_stays] seconds.

        Returns how long each request had for the hello, and the clock that all this passes on."""
        clock = self.still_clock()
        answering = workspace_ssh.with_guest
        waits = []

        def greet(*args, within, **kwargs):
            if len(self.backend.generations) > 1:
                return answering(*args, within=within, **kwargs)
            waits.append(within)
            clock[0] += min(within, client_stays)
            if client_stays < within:
                raise Cancelled()
            raise GuestHandshakeTimeout("no hello")

        self.enterContext(mock.patch.object(workspace_ssh, "with_guest", greet))
        return waits, clock

    def warm_guest(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        # The server hands the channel over before it stops counting the wait.
        # A clock that [still_clock] moves ahead meanwhile would add to it.
        silence = self.jobs.workspaces.allocations["alpha"].silence
        until(lambda: silence.waiting == 0)
        return first

    def test_clients_that_leave_early_do_not_keep_a_silent_guest(self):
        self.warm_guest().close()
        allocations = self.jobs.workspaces.allocations
        until(lambda: allocations["alpha"].idle is not None)
        waits, clock = self.silent_first_guest(client_stays=12)
        with self.assertLogs(level="WARNING") as messages:
            for asked in (1, 2):
                client = self.request("alpha")
                until(lambda: len(waits) == asked)
                client.close()
                until(lambda: allocations["alpha"].idle is not None)
                # Nobody waits for it meanwhile, so this does not count.
                clock[0] += 1000
            self.assertEqual(self.backend.saves, {})
            # The next one waits for the rest, and then gets a fresh guest.
            self.borrow(self.request("alpha"))
            until(lambda: any(getattr(log, "writeback", None) == Writeback.UNCONFIRMED for log in messages.records))
        self.assertEqual(waits, [30, 18, 6])
        self.assertEqual(len(self.backend.generations), 2)
        # The silent one was not asked for anything more.
        self.assertFalse(self.backend.flush_started.is_set())
        self.assertEqual(self.backend.saves, {"1": False})

    def test_a_guest_that_answers_one_request_stays_for_the_other(self):
        self.warm_guest().close()
        allocations = self.jobs.workspaces.allocations
        until(lambda: allocations["alpha"].idle is not None)
        clock = self.still_clock()
        answering = workspace_ssh.with_guest
        awake, overdue = Event(), Event()
        self.addCleanup(awake.set)
        self.addCleanup(overdue.set)
        waits = []

        def greet(*args, within, **kwargs):
            waits.append(within)
            match len(waits):
                case 1:  # leaves before the hello
                    clock[0] += 24
                    raise Cancelled()
                case 2:
                    awake.wait(8)
                case 3:  # gets no hello in the time that was left when it came
                    overdue.wait(8)
                    clock[0] += within
                    raise GuestHandshakeTimeout("no hello")
            return answering(*args, within=within, **kwargs)

        self.enterContext(mock.patch.object(workspace_ssh, "with_guest", greet))
        # The server reports the one that left once the next one takes the guest.
        with self.assertLogs(level="WARNING") as messages:
            left = self.request("alpha")
            until(lambda: waits)
            left.close()
            until(lambda: allocations["alpha"].idle is not None)
            first = self.request("alpha")
            until(lambda: len(waits) == 2)
            second = self.request("alpha")
            until(lambda: len(waits) == 3)
            silence = allocations["alpha"].silence
            awake.set()
            self.borrow(first)
            until(lambda: silence.waiting == 1)
            overdue.set()
            self.borrow(second)
            until(lambda: messages.records)
        # Since the first one's hello, 6 of the 30 seconds have passed.
        self.assertEqual(waits, [30, 6, 6, 24])
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertFalse(self.backend.released)

    def test_a_guest_that_served_another_channel_meanwhile_is_asked_to_save(self):
        first = self.warm_guest()
        waits, _ = self.silent_first_guest(client_stays=60)
        with self.assertLogs(level="WARNING"):
            second = self.request("alpha")
            until(lambda: waits)
            until(lambda: self.jobs.workspaces.allocations["alpha"].phase == compute_workspaces.Phase.RELEASING)
            self.assertEqual(self.backend.saves, {})
            first.close()
            self.borrow(second)
        self.assertEqual(waits, [30])
        self.assertTrue(self.backend.flush_started.is_set())
        self.assertEqual(self.backend.saves, {"1": True})

    def test_a_guest_that_never_answers_is_given_up_when_its_client_leaves(self):
        self.guest()
        self.backend.can_start.set()
        self.backend.can_answer.clear()
        client = self.request("alpha")
        until(lambda: self.backend.generations)
        self.assertEqual(self.capacity(), (1, 512))
        with self.assertLogs(level="WARNING"):
            client.close()
            until(lambda: self.capacity() == (2, 1024))
        self.assertEqual(self.backend.saves, {"1": False})
        self.assertFalse(self.backend.flush_started.is_set())
        self.backend.can_answer.set()
        self.borrow(self.request("alpha"))
        self.assertEqual(len(self.backend.generations), 2)

    def booting(self, clients):
        """[clients] requests for one guest that has not answered yet."""
        self.guest()
        self.backend.can_start.set()
        self.backend.can_answer.clear()
        self.addCleanup(self.backend.can_answer.set)
        allocations = self.jobs.workspaces.allocations
        requests = []
        for _ in range(clients):
            requests.append(self.request("alpha"))
            until(lambda: "alpha" in allocations and len(allocations["alpha"].callers) == len(requests))
        until(lambda: self.backend.generations)
        return requests

    def test_a_boot_goes_on_for_another_client_that_waits_for_it(self):
        first, second = self.booting(2)
        starting = self.jobs.workspaces.allocations["alpha"]
        first.close()
        # The boot has looked at its clients since then.
        checked = Event()
        waiting = starting.callers[1]
        look = waiting.check
        with mock.patch.object(waiting, "check", side_effect=lambda: (look(), checked.set())):
            self.assertTrue(checked.wait(3))
        self.backend.can_answer.set()
        self.borrow(second)
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertFalse(self.backend.released)

    def test_nothing_boots_for_clients_that_left_while_they_waited(self):
        with self.assertLogs(level="WARNING"):
            for client in self.booting(2):
                client.close()
            until(lambda: self.capacity() == (2, 1024))
        # A request that comes after them is the next to boot.
        self.backend.can_answer.set()
        self.borrow(self.request("alpha"))
        self.assertEqual(len(self.backend.generations), 2)

    def test_stopping_the_service_ends_a_boot(self):
        client, = self.booting(1)
        with self.assertLogs(level="WARNING"):
            self.jobs.workspaces.close()
            self.assertEqual(client.recv(1), b"")
        until(lambda: "alpha" in self.backend.released)

    def test_the_forced_command_stops_waiting_once_ssh_is_gone(self):
        supervisor, worker = socket.socketpair()
        reader, answers = os.pipe()
        self.addCleanup(os.close, answers)
        with supervisor, worker:
            worker.sendall(b"+")
            workspace_ssh.await_handoff(supervisor, answers)
            self.assertEqual(supervisor.recv(1), b"+")
            os.close(reader)
            with self.assertRaises(Refusal):
                workspace_ssh.await_handoff(supervisor, answers)

    def test_an_unconfirmed_workspace_release_holds_capacity_and_prevents_a_second_boot(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        self.borrow(self.request("beta"))
        self.backend.refuse_release_once.add("alpha")
        with self.assertLogs(level="ERROR"):
            first.close()
            until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
            pending = self.request("gamma")
            until(lambda: self.report()["capacity"]["unconfirmed"] == 1)
        self.assertEqual(self.waiting(), 1)
        self.assertEqual(self.capacity(), (0, 0))
        self.assertEqual(self.request("alpha").recv(1), b"")
        self.borrow(pending)
        self.assertEqual(self.waiting(), 0)
        pending.close()
        self.borrow(self.request("alpha"))
        self.assertEqual(self.backend.attempts["alpha"], 2)

    def test_failed_replacement_refuses_ssh_and_leaves_room_when_a_large_job_cannot_fit(self):
        self.backend.can_start.set()
        self.backend.refuse_release_once.add("alpha")
        # A missing Unix socket is definitive. It must not block the client
        # behind the retry loop or start another guest on the same disk.
        with self.assertLogs(level="ERROR"):
            self.assertEqual(self.request("alpha").recv(1), b"")
        self.assertEqual(self.backend.attempts, {"alpha": 1})
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        job = self.jobs.submit("alpha", {"request_id": "large", "profile": "large", "argv": ["run"]})
        self.guest()
        beta = self.request("beta")
        self.borrow(beta)
        self.assertEqual(self.jobs.status("alpha", job["job_id"])["phase"], "queued")
        self.assertEqual(self.capacity(), (0, 0))
        until(lambda: self.capacity() == (1, 512))
        beta.close()
        until(lambda: job["job_id"] in self.backend.entered)
        self.backend.completed[job["job_id"]] = True

    def test_a_broken_agent_releases_the_failed_generation_without_retrying_a_request(self):
        self.backend.can_start.set()
        with self.assertLogs(level="WARNING"), mock.patch.object(
                workspace_ssh, "with_guest", side_effect=GuestTransportError("guest lost")):
            self.assertEqual(self.request("alpha").recv(1), b"")
            until(lambda: self.capacity() == (2, 1024))
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertTrue(self.backend.released["alpha"])

    def test_disconnected_client_does_not_retire_a_healthy_guest(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        with mock.patch.object(socket, "send_fds", side_effect=BrokenPipeError()):
            self.assertEqual(self.request("alpha").recv(1), b"")
        first.close()
        self.borrow(self.request("alpha"))
        self.assertEqual(self.backend.generations, [("alpha", "2g")])
        self.assertFalse(self.backend.released)

    def test_missing_warm_socket_is_replaced_before_handing_off_once(self):
        self.guest()
        self.backend.can_start.set()
        first = self.request("alpha")
        self.borrow(first)
        first.close()
        until(lambda: self.jobs.workspaces.allocations["alpha"].idle is not None)
        grant = workspace_ssh.with_guest
        attempts = []

        def connect(*args, **kwargs):
            attempts.append(args[0])
            if len(attempts) == 1:
                raise workspace_ssh.GuestUnavailable("old VM gone")
            return grant(*args, **kwargs)

        with self.assertLogs(level="WARNING"), mock.patch.object(workspace_ssh, "with_guest", connect):
            self.borrow(self.request("alpha"))
        self.assertEqual(self.backend.attempts, {"alpha": 1})
        self.assertEqual(len(self.backend.generations), 2)
        self.assertEqual(len(attempts), 2)

    def test_shutdown_stops_new_dispatch_before_open_channels_drain(self):
        self.guest()
        self.backend.can_start.set()
        channel = self.request("alpha")
        self.borrow(channel)
        current, queued = [
            self.jobs.submit("beta", {"request_id": key, "profile": "small", "argv": ["run"]})["job_id"]
            for key in ("current", "queued")
        ]
        until(lambda: current in self.backend.entered)
        self.jobs.stop_admission()
        until(lambda: current in self.backend.released)
        with self.assertRaises(Refusal):
            self.jobs.submit("beta", {"request_id": "late", "profile": "small", "argv": ["run"]})
        self.assertNotIn("alpha", self.backend.released)
        channel.close()
        until(lambda: "alpha" in self.backend.released)
        self.assertNotIn(queued, self.backend.entered)
        self.assertEqual(self.jobs.status("beta", queued)["phase"], "queued")

    def test_undeclared_workspace_and_wrong_ssh_command_never_start_a_machine(self):
        with self.assertLogs(level="WARNING"):
            self.assertEqual(self.request("other").recv(1), b"")
        with mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND="masc-compute-operator-v2"):
            with self.assertRaises(Refusal):
                workspace_ssh.forward(self.state, "alpha")
        self.assertFalse(self.backend.starting.is_set())

    def test_pool_binds_distinct_owners_and_preserves_fixed_key_scope(self):
        cfg = {"workspace_pool": {"profile": "small", "work_size": "2g", "idle_sec": 30}}
        with self.assertRaises(Refusal):
            workspace_ssh.policy({**cfg, "workspaces": {}}, self.jobs.profiles)
        specs = workspace_ssh.policy(cfg, self.jobs.profiles)
        pool = self.enterContext(workspace_ssh.Server(self.state / "pool.sock", self.jobs, self.backend, specs))
        self.enterContext(serving(pool, "test-pool"))
        self.guest()
        self.backend.can_start.set()
        with mock.patch.object(workspace_ssh, "relay", return_value=0) as relay:
            for name in ("new-one", "new-two"):
                with mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND=f"masc-workspace {name} run"):
                    with self.assertRaises(Refusal):
                        workspace_ssh.forward(self.state, "alpha")
                    self.assertEqual(workspace_ssh.forward_pool(self.state), 0)
                    self.assertEqual(relay.call_args.args[1], workspace_ssh.Command.RUN)
            with mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND="masc-workspace new-one probe"):
                self.assertEqual(workspace_ssh.forward_pool(self.state), 0)
                self.assertEqual(relay.call_args.args[1], workspace_ssh.Command.PROBE)
        self.assertEqual(self.backend.generations, [("new-one", "2g"), ("new-two", "2g")])
        self.assertEqual(self.capacity(), (0, 0))

    def test_terminal_distinguishes_deadline_from_clean_ssh_exit(self):
        def end(stderr):
            a, b = socket.socketpair()
            with a, b, mock.patch.object(workspace_ssh, "Thread"):
                for part in (stderr[:6], stderr[6:]):
                    a.sendall(struct.pack(">BI", 3, len(part)) + part)
                a.sendall(struct.pack(">BI", 4, 5) + bytes(5))
                return workspace_ssh.relay(b, workspace_ssh.Terminal("pilot", "a"*32), pool=True)

        def result(timed_out):
            status = dict(v=3, timed_out=timed_out, exit=None if timed_out else 0,
                          signal=9 if timed_out else None, shim_error=None)
            return b"\x1e" + json.dumps(dict(masc_exec_result=status)).encode() + b"\x1e"

        self.assertEqual(end(result(True)), 124)
        self.assertEqual(end(result(False)), 0)
        with self.assertRaises(GuestTransportError):
            end(result(True)[:-1])

    def test_terminal_pins_existing_boot_without_replacing_the_keeper_ticket(self):
        self.guest()
        spec = workspace_ssh.specification({"profile": "small", "work_size": "2g", "idle_sec": 30},
                                           self.jobs.profiles)
        path = self.state / "pool.sock"
        pool = self.enterContext(workspace_ssh.Server(path, self.jobs, self.backend, spec))
        self.enterContext(serving(pool, "test-terminal"))
        generation, previous, request = "a" * 32, "b" * 32, "c" * 32

        def channel(subject, target=path):
            client = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
            client.settimeout(5)
            client.connect(str(target))
            client.sendall(f"{subject}\n".encode())
            return client

        def refused(subject, target=path):
            with self.assertLogs(level="WARNING"):
                self.assertEqual(channel(subject, target).recv(1), b"")

        attach = f"alpha terminal {generation}"
        with mock.patch.object(self.backend, "start_guest",
                               return_value={"generation": generation, "vsock": self.backend.path}) as launch:
            refused(attach)
            launch.assert_not_called()
            keeper = channel(f"alpha run {request}")
            self.borrow(keeper)
            until(lambda: self.report()["activity"][generation]["last_ticket"] == request)
            refused(attach, self.address)
            refused(f"alpha terminal {previous}")
            refused(f"beta terminal {generation}")
            term = channel(attach)
            self.borrow(term)
            refused(attach)
            keeper.close()
            until(lambda: self.report()["activity"][generation]["users"] == 1)
            running = self.report()["activity"][generation]
            self.assertTrue(running["terminal"])
            self.assertIsNone(running["idle_for_sec"])
            self.assertEqual(running["last_ticket"], request)
            term.close()
            until(lambda: self.report()["capacity"]["idle"] == 1)
            next_term = channel(attach)
            self.borrow(next_term)
            next_term.close()
            until(lambda: self.report()["capacity"]["idle"] == 1)
            summary = self.report()
            self.assertFalse(summary["activity"][generation].get("terminal"))
            self.assertEqual(sum(h["requests"] for h in summary["history"]["hours"]), 1)
            self.jobs.workspaces.close()
            until(lambda: self.capacity() == (2, 1024))
            launch.assert_called_once()

    def test_pool_history_counts_overlapping_leases_once_and_tickets_only_after_handoff(self):
        self.guest()
        self.backend.can_start.set()
        spec = workspace_ssh.specification({"profile": "small", "work_size": "2g", "idle_sec": 30},
                                            self.jobs.profiles)
        pool = self.enterContext(workspace_ssh.Server(self.state / "pool.sock", self.jobs, self.backend, spec))
        self.enterContext(serving(pool, "test-pool"))
        self.address = self.state / "pool.sock"
        one, two = "a" * 32, "b" * 32
        with mock.patch("compute_workspaces.time") as clock:
            clock.monotonic.return_value = 50.0
            def open_request(ticket):
                channel = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
                channel.settimeout(5)
                channel.connect(str(self.address))
                channel.sendall(f"alpha run {ticket}\n".encode())
                self.borrow(channel)
                until(lambda: ticket in self.report()["activity"]["1"]["tickets"])
                return channel

            first = open_request(one)
            clock.monotonic.return_value = 55.0
            second = open_request(two)
            self.assertEqual(self.report()["activity"]["1"]["tickets"], [one, two])
            first.close()
            until(lambda: self.report()["activity"]["1"]["tickets"] == [two])
            clock.monotonic.return_value = 61.0
            second.close()
            until(lambda: self.report()["capacity"]["idle"] == 1)
            clock.monotonic.return_value = 65.0
            for _ in range(2):
                report = self.report()
                self.assertEqual(report["activity"]["1"]["last_ticket"], two)
                hours = report["history"]["hours"]
                totals = [sum(row[key] for row in hours) for key in ("boots", "requests", "busy_ms", "idle_ms")]
                self.assertEqual(totals, [1, 2, 11000, 4000])
            with mock.patch.object(workspace_ssh, "relay", return_value=0), \
                    mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND="masc-workspace alpha probe"):
                self.assertEqual(workspace_ssh.forward_pool(self.state), 0)
            until(lambda: self.report()["capacity"]["idle"] == 1)
            self.assertEqual(sum(h["probes"] for h in self.report()["history"]["hours"]), 1)
            self.assertEqual(self.report()["activity"]["1"]["last_ticket"], two)
            self.jobs.workspaces.close()
            until(lambda: self.capacity() == (2, 1024))

    def test_only_the_operators_request_turns_the_internet(self):
        self.guest()
        switched = mock.Mock()
        specs = workspace_ssh.policy(
            {"workspace_pool": {"profile": "small", "work_size": "2g", "idle_sec": 30}}, self.jobs.profiles)
        pool = self.enterContext(
            workspace_ssh.Server(self.state / "pool.sock", self.jobs, self.backend, specs, switched))
        self.enterContext(serving(pool, "test-pool"))
        self.backend.can_start.set()

        def request(command):
            with mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND=command):
                self.assertEqual(workspace_ssh.forward_pool(self.state), 0)

        request("masc-internet on")
        with mock.patch.object(workspace_ssh, "relay", return_value=0):
            for verb in ("open", "probe", "run"):
                with mock.patch.object(workspace_ssh.os, "read", return_value=b""):
                    request("masc-workspace internet " + verb)
        self.assertEqual(switched.switch.call_args_list, [mock.call(True)])
        request("masc-internet off")
        self.assertEqual(switched.switch.call_args_list, [mock.call(True), mock.call(False)])
        # A worker without the switch refuses the command. A change that failed has another answer.
        switched.switch.side_effect = OSError
        with (mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND="masc-internet on"),
              redirect_stderr(io.StringIO())):
            self.assertEqual(workspace_ssh.forward_pool(self.state), 1)

    def test_pool_accepts_only_the_server_channel_grammar(self):
        for text in ("", "echo ready && exec masc-exec-shim", "masc-workspace alpha shell",
                     "masc-workspace ../alpha run", "masc-workspace . open", "masc-workspace a  run",
                     "masc-workspace a run extra", "masc-workspace a run\n", "masc-workspace a;id probe",
                     "masc-workspace a probe " + "1" * 32, "masc-workspace a run " + "z" * 32,
                     "masc-workspace a run " + "a" * 32 + " extra",
                     "masc-workspace a terminal", "masc-workspace a terminal " + "z" * 32,
                     "masc-workspace .install terminal " + "a" * 32,
                     "masc-workspace a terminal " + "f" * 32 + " cmd",
                     "masc-internet", "masc-internet yes", "masc-internet on off", "masc-workspace internet on",
                     "masc-workspace " + "k" * 129 + " run"):
            with self.subTest(text=text), mock.patch.dict(os.environ, SSH_ORIGINAL_COMMAND=text):
                with self.assertRaises(Refusal):
                    workspace_ssh.forward_pool(self.state)
        self.assertFalse(self.backend.starting.is_set())


class WorkspaceRecoveryTest(unittest.TestCase):
    def test_preserve_busy_owner_and_reserve_only_actual_previous_guests_until_flushed(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        backend = WorkspaceFixture(str(state / "vm"))
        old = mock.Mock(wraps=backend, store=state, workspace="previous", silence_sec=backend.silence_sec)
        running = {"owner_alive": True, "id": "removed", "generation": "a", "status": {"state": "running"},
                   "configuration": {"resources": {"cpus": 1, "memoryInBytes": 384 * 1024 * 1024}}}
        stopped = {**running, "id": "stopped", "owner_alive": False, "generation": "b",
                   "status": {"state": "stopped"}}
        with mock.patch.object(workspace_ssh, "inspect_guests", return_value=[stopped, running]):
            with self.assertRaises(Refusal):
                workspace_ssh.prior_guests(old)
            self.assertFalse(backend.released)
            running["owner_alive"] = False
            prior = workspace_ssh.prior_guests(old)
        backend.flush_gate.clear()
        jobs = Jobs(state, backend, {"small": PROFILE}, 2, 1024, 16, prior=prior)
        self.addCleanup(jobs.close)
        self.addCleanup(backend.flush_gate.set)
        self.assertTrue(backend.flush_started.wait(3))
        until(lambda: jobs.free_resources() == (1, 640))
        self.assertTrue(backend.released["stopped"])
        old.sync_guest.assert_called_once_with(running, caller=mock.ANY, within=backend.silence_sec)
        job = jobs.submit("alpha", {"request_id": "independent", "profile": "small", "argv": ["run"]})
        until(lambda: job["job_id"] in backend.entered)
        self.assertNotIn("removed", backend.released)
        self.assertEqual(jobs.free_resources(), (0, 128))
        backend.flush_gate.set()
        until(lambda: jobs.free_resources() == (1, 512))
        old.release_guest.assert_any_call("removed", running, save=True)
        self.assertTrue(backend.released["removed"])
        backend.completed[job["job_id"]] = True


class GuestRelayTest(unittest.TestCase):
    identity = "a" * 40 + "/clean"

    def hello(self, connection, incoming):
        self.assertEqual(frame(incoming), b"CONNECT 1023\n")
        hello = json.dumps({
            "relay_version": 2, "source_identity": self.identity, "root_read_only": True,
            "no_new_privs": True, "uid": os.getuid(), "gid": os.getgid(),
        }).encode()
        connection.sendall(b"OK 1073741824\n" + struct.pack(">BI", 1, len(hello)) + hello)

    def receive_request(self, connection, incoming):
        self.hello(connection, incoming)
        self.assertEqual(incoming.read(1), b"R")
        length = struct.unpack(">Q", incoming.read(8))[0]
        return incoming.read(length)

    def test_warm_agent_retries_a_slow_hello_and_early_close_before_one_handoff(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(address)
            listener.listen()
            listener.settimeout(4)

            def relay():
                stalled, _ = listener.accept()
                with stalled, stalled.makefile("rb") as incoming:
                    stalled.settimeout(4)
                    self.assertEqual(frame(incoming), b"CONNECT 1023\n")
                    # Wait for the first hello deadline. No command arrived.
                    self.assertEqual(incoming.read(1), b"")
                early, _ = listener.accept()
                with early, early.makefile("rb") as incoming:
                    self.assertEqual(frame(incoming), b"CONNECT 1023\n")
                    early.sendall(b"OK 1073741824\n")
                live, _ = listener.accept()
                with live, live.makefile("rb") as incoming:
                    live.settimeout(4)
                    self.hello(live, incoming)
                    return incoming.read()

            future = pool.submit(relay)
            workspace_ssh.with_guest(address, self.identity, Cancellation(),
                                     lambda conn, _: conn.sendall(b"P"), starting=False, within=30)
            self.assertEqual(future.result(timeout=4), b"P")

    def greet_a_guest_still_booting(self, address, *, within):
        """The first connection finds no agent, and an hour passes before the next."""
        clock = [0]
        with (socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool,
              mock.patch.object(compute_guest, "time", SimpleNamespace(monotonic=lambda: clock[0]))):
            listener.bind(address)
            listener.listen()
            listener.settimeout(4)

            def relay():
                early, _ = listener.accept()
                clock[0] += 3600
                early.close()
                try:
                    live, _ = listener.accept()
                except TimeoutError:
                    return None
                with live, live.makefile("rb") as incoming:
                    self.hello(live, incoming)
                    return incoming.read()

            answered = pool.submit(relay)
            workspace_ssh.with_guest(address, self.identity, Cancellation(),
                                     lambda conn, _: conn.sendall(b"P"), within=within)
            return answered.result(timeout=6)

    def test_a_starting_guest_has_as_long_as_its_caller_gives_it(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        self.assertEqual(self.greet_a_guest_still_booting(str(state / "pool"), within=None), b"P")
        with self.assertRaises(GuestHandshakeTimeout):
            self.greet_a_guest_still_booting(str(state / "job"), within=30)

    def test_a_caller_that_leaves_ends_the_wait_for_a_silent_guest(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        left = []

        class Caller(Cancellation):
            def check(self):
                super().check()
                if left:
                    raise Cancelled()

        with (socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener,
              mock.patch.object(compute_guest, "_FIRST_HELLO_SECONDS", 60)):
            listener.bind(address)
            listener.listen()
            with ThreadPoolExecutor() as pool:
                waiting = pool.submit(workspace_ssh.with_guest, address, self.identity, Caller(),
                                      lambda *_: None, within=None)
                silent, _ = listener.accept()
                with silent:
                    left.append(True)
                    with self.assertRaises(Cancelled):
                        waiting.result(timeout=5)

    def test_only_a_job_vm_that_answered_is_asked_to_save(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        saves = {}

        class Booted(compute_guest.Firecracker):
            identity = self.identity

            def __init__(self):
                self.unheard = set()
                self.silence_sec = 1

            def start_guest(self, name, profile, caller, *, within=None):
                return {"id": name, "generation": name, "vsock": str(state / f"vm-{len(saves)}")}

            def release_guest(self, name, guest, *, save):
                saves[name] = save

        backend = Booted()
        jobs = Jobs(state, backend, {"small": PROFILE}, 2, 1024, 16)
        self.addCleanup(jobs.close)

        def submit():
            listener = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
            listener.bind(str(state / f"vm-{len(saves)}"))
            listener.listen()
            listener.settimeout(4)
            request = {"request_id": str(len(saves)), "profile": "small", "argv": ["run"]}
            return listener, jobs.submit("alpha", request)["job_id"]

        def finished(job):
            view = until(lambda: (view if (view := jobs.status("alpha", job))["phase"] == "finished" else None))
            # The disk stays, whether or not its VM could save.
            self.assertTrue(view["work_retained"])
            return view["outcome"], saves["compute-" + job]

        _, job = submit()
        self.assertEqual(finished(job), ("outcome_unknown", False))

        backend.silence_sec = 30
        listener, job = submit()
        silent, _ = listener.accept()
        with silent:
            jobs.cancel("alpha", job)
            self.assertEqual(finished(job), ("cancelled", False))

        listener, job = submit()
        answering, _ = listener.accept()
        with answering, answering.makefile("rb") as incoming:
            self.receive_request(answering, incoming)
        self.assertEqual(finished(job), ("outcome_unknown", True))

    def test_a_vm_that_falls_silent_is_asked_for_one_result_file_only(self):
        backend = compute_guest.Firecracker.__new__(compute_guest.Firecracker)
        vars(backend).update(identity=self.identity, unheard=set(), silence_sec=30)
        done = compute_guest.Run(b"", b"", {"exit": 0, "timed_out": False}, False, False)
        with mock.patch.object(compute_guest, "run_on_guest",
                               side_effect=[done, GuestHandshakeTimeout("no hello")]) as asked:
            result, _ = backend.execute("job", {"vsock": "unused"}, PROFILE,
                                        {"inputs": [], "argv": ["run"], "outputs": ["a", "b", "c"]}, Cancellation())
        self.assertEqual(result["output_failures"], ["a", "b", "c"])
        self.assertEqual(asked.call_count, 2)

    def test_a_save_whose_time_ran_out_between_two_answers_is_a_timeout(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = state / "relay"
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(str(address))
            listener.listen()
            listener.settimeout(4)
            with mock.patch.object(fc_process, "monotonic", side_effect=[0, 0, 5]):
                saving = pool.submit(fc_process.save_work_disk, address, 2)
                peer, _ = listener.accept()
                with peer:
                    peer.sendall(b"OK 1073741824\n")
                    # What its caller takes for a disk that was not saved.
                    with self.assertRaises(TimeoutError):
                        saving.result(timeout=5)

    def test_a_job_whose_vm_does_not_come_up_does_not_wait_for_the_jobs_own_limit(self):
        backend = compute_guest.Firecracker.__new__(compute_guest.Firecracker)
        unused = Path("/unused")
        vars(backend).update(
            workspace="fixture", shim=unused, shim_config=unused, empty_identity=unused, internet=None,
            silence_sec=1,
            launcher=[sys.executable, "-c", "import time; time.sleep(60)"])
        started = time.monotonic()
        with self.assertRaises(Refusal):
            backend.boot("job", Profile("sample:1", 1, 512, "64m", 600), Cancellation())
        self.assertLess(time.monotonic() - started, 30)

    def test_a_vm_that_ended_while_starting_is_reported_at_once(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(address)
        attempts = []

        class Watched(Cancellation):
            def check(self):
                attempts.append(1)
                super().check()

        with self.assertRaises(GuestTransportError) as ended:
            workspace_ssh.with_guest(address, self.identity, Watched(), lambda *_: None, within=None)
        # Not the error that has a warm guest replaced and asked again.
        self.assertNotIsInstance(ended.exception, workspace_ssh.GuestUnavailable)
        self.assertLessEqual(len(attempts), 2)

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
                             cancellation=Cancellation(), timeout=1, silence=30, stdin=b"file", within=30)
            future.result(timeout=4)
        self.assertEqual(len(received), 1)
        self.assertEqual(received[0][-4:], b"file")
        self.assertEqual(json.loads(received[0][:-4])["stdin_len"], 4)

    def test_a_command_may_report_its_end_after_its_own_limit(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        ended = {"v": 3, "exit": None, "signal": None, "shim_error": None, "timed_out": True}
        trailer = b"\x1e" + json.dumps({"masc_exec_result": ended}).encode() + b"\x1e"
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(address)
            listener.listen()
            listener.settimeout(4)
            command = pool.submit(run_on_guest, address, self.identity, "/masc-work", ["spin"],
                                  cancellation=Cancellation(), timeout=1, silence=30, within=30)
            connection, _ = listener.accept()
            with connection, connection.makefile("rb") as incoming:
                self.receive_request(connection, incoming)
                # The shim first lets a command that ignores its limit end.
                time.sleep(2.5)
                connection.sendall(struct.pack(">BI", 3, len(trailer)) + trailer
                                   + struct.pack(">BI", 4, 5) + bytes(5))
                self.assertTrue(command.result(timeout=10).trailer["timed_out"])

    def test_a_guest_that_never_finishes_its_answer_is_left_at_the_deadline(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        address = str(state / "relay")
        ended = Event()
        self.addCleanup(ended.set)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, ThreadPoolExecutor() as pool:
            listener.bind(address)
            listener.listen()
            listener.settimeout(4)
            command = pool.submit(run_on_guest, address, self.identity, "/masc-work", ["yes"],
                                  cancellation=Cancellation(), timeout=1, silence=1, within=30)
            connection, _ = listener.accept()
            with connection, connection.makefile("rb") as incoming:
                self.receive_request(connection, incoming)

                def keep_talking():
                    with suppress(OSError):
                        while not ended.wait(0.05):
                            connection.sendall(struct.pack(">BI", 2, 1) + b"y")

                talking = pool.submit(keep_talking)
                with self.assertRaises(GuestTransportError):
                    command.result(timeout=20)
                ended.set()
                talking.result(timeout=4)

    def test_a_guest_that_stops_answering_is_left_once_nobody_waits_for_it(self):
        state = Path(self.enterContext(TemporaryDirectory()))
        left = Event()

        # As for a VM that boots: nobody cancels it, and each look asks who still waits.
        class Waited(Cancellation):
            def check(self):
                if left.is_set():
                    raise Cancelled()

        # Nothing at all, half a frame, and output without the end that follows the save.
        for number, said in enumerate((b"", struct.pack(">BI", 3, 2), struct.pack(">BI", 3, 2) + b"ok")):
            left.clear()
            address = str(state / f"relay-{number}")
            with (self.subTest(said=said), socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener,
                  ThreadPoolExecutor() as pool):
                listener.bind(address)
                listener.listen()
                listener.settimeout(4)
                command = pool.submit(run_on_guest, address, self.identity, "/masc-work", ["sync"],
                                      cancellation=Waited(), timeout=600, silence=600, within=None)
                connection, _ = listener.accept()
                with connection, connection.makefile("rb") as incoming:
                    self.receive_request(connection, incoming)
                    connection.sendall(said)
                    left.set()
                    with self.assertRaises(Cancelled):
                        command.result(timeout=10)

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
                                  cancellation=cancellation, timeout=2, silence=30, within=30)
            self.assertTrue(started.wait(2))
            cancellation.cancel()
            with self.assertRaises(Cancelled):
                command.result(timeout=2)
            relay_result.result(timeout=2)


class PackageTest(unittest.TestCase):
    def test_the_packaged_installer_and_worker_start(self):
        # lib/embedded_config/dune packages them. A pull request that only
        # changes the worker does not compile, so a missing module shows here.
        folder = Path(self.enterContext(TemporaryDirectory()))
        installer, worker = folder / "installer.pyz", folder / "worker.pyz"
        subprocess.run([sys.executable, ROOT / "scripts/firecracker/package-workspace.py", installer], check=True)
        with ZipFile(installer) as packaged:
            worker.write_bytes(packaged.read("worker.pyz"))
        for program in (installer, worker):
            with self.subTest(program=program.name):
                subprocess.run([sys.executable, program, "--help"], cwd=folder, check=True,
                               capture_output=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
