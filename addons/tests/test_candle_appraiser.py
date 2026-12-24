"""Real MCP subprocess and durable restart boundaries; model answers are scripted."""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

from stdio_fixture import run_stdio
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import exact_worker
from lane_worker_wire import WIDEST_HOST_ID
from protocol import encode_output, reply

ADDONS = Path(__file__).resolve().parents[1]
SERVER = ADDONS / "candle-appraiser" / "server.py"


def request(request_id="grade-1", *, stage="grade", task_id=None):
    original = {"request_id": request_id,
            "identity": {"goal_id": "goal-1", "request_id": "payout-1", "verification_run_id": "proof-1"},
            "stage": stage, "input": {"goal": {"title": "원래 목표"}},
            "schema": {"type": "object", "properties": {"grade": {"enum": ["A"]}},
                       "required": ["grade"], "additionalProperties": False},
            "prompt": "Judge only the captured goal."}
    if stage == "relation":
        original["task_id"] = task_id
    return original


def call(name, arguments):
    return {"method": "tools/call", "params": {"name": name, "arguments": arguments}}


def admitted(arguments, caller=None):
    return call("lane_call", {"tool": "candle_appraise", "arguments": arguments,
                              "caller": caller or {"kind": "operator"}})


def submit(original, caller=None):
    return admitted({"kind": "submit", "request": original}, caller)


def read(request_id):
    return admitted({"kind": "read", "request_id": request_id})


def observe():
    # The host sends context only to packages declaring an action tool.
    # Candle is a derive-only package, even though its exported tools use
    # the separate host-admitted caller envelope.
    return call("lane_observe", {"binding": {"sources": []}, "sources": []})


def listing():
    return call("lane_host_requests", {})


def deliver(request_id, result):
    return call("lane_host_result", {"request_id": request_id, "result": result})


class CandleWorker(unittest.TestCase):
    def test_only_versioned_requests_can_create_work(self):
        with tempfile.TemporaryDirectory() as directory:
            submit_one = submit(request("unadmitted"))
            calls = [
                {"id": 1, **submit_one},
                {"jsonrpc": "1.0", "id": 2, **submit_one},
                {"jsonrpc": "2.0", "id": 3, "method": []},
                {"jsonrpc": "2.0", **submit_one},
                {"jsonrpc": "2.0", "id": 4, "result": {}},
                {"jsonrpc": "2.0", "id": 5, **listing()},
                {"jsonrpc": "2.0", "id": 6, "method": "ping"},
            ]
            completed = run_stdio([sys.executable, str(SERVER), "--state", directory],
                                  input="".join(json.dumps(call) + "\n" for call in calls))
            rows = [json.loads(line) for line in completed.stdout.splitlines()]
            self.assertEqual([row["id"] for row in rows], [1, 2, 3, 5, 6])
            self.assertEqual([row["error"]["code"] for row in rows[:3]], [-32600] * 3)
            self.assertEqual(rows[3]["result"]["structuredContent"]["requests"], [])
            self.assertEqual(rows[4]["result"], {})
            self.assertEqual(list((Path(directory) / "candle-appraiser").iterdir()), [])

    def framed(self, root, limit, messages):
        # Run the installed entry point with an isolated resource declaration.
        (root / "lane.toml").write_text(
            f'revision = "fixture"\n[resources]\nmax_reply_bytes = {limit}\n', encoding="utf-8")
        program = ("import sys; from pathlib import Path; sys.path.insert(0, sys.argv.pop(1)); "
                   "import server; server.serve(Path(sys.argv.pop(1)), server.CONTRACT)")
        completed = run_stdio([sys.executable, "-B", "-c", program, str(SERVER.parent),
                               str(root), "--state", str(root)],
                              input="".join(json.dumps(item) + "\n" for item in messages))
        lines = completed.stdout.encode("utf-8").splitlines(keepends=True)
        for line in lines:
            self.assertTrue(line.endswith(b"\n"))
            self.assertLessEqual(len(line), limit)
        return [json.loads(line) for line in lines]

    def test_result_must_fit_the_id_on_this_call_before_storage(self):
        intent = request("wire")
        call = submit(intent)
        pending = exact_worker.tool_result({"request_id": "wire", "state": "pending"})
        rpc_id = '"한\\' * 70
        capacity = len((encode_output(
            {"jsonrpc": "2.0", "id": rpc_id, "result": pending}) + "\n").encode("utf-8"))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            refused, visible = self.framed(root, capacity - 1, [
                {"jsonrpc": "2.0", "id": rpc_id, **call},
                {"jsonrpc": "2.0", "id": 2, **listing()},
            ])
            self.assertEqual(refused["id"], rpc_id)
            self.assertTrue(refused["result"]["isError"])
            self.assertEqual(visible["result"]["structuredContent"]["requests"], [])
            [admitted] = self.framed(root, capacity, [{"jsonrpc": "2.0", "id": rpc_id, **call}])
            self.assertEqual(admitted["result"], pending)

    def test_unreturnable_id_stops_without_executing_a_write(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            attempt = {"jsonrpc": "2.0", "id": "한" * 512, **submit(request())}
            self.assertEqual(self.framed(root, 512, [attempt]), [])
            [visible] = self.framed(root, 512, [{"jsonrpc": "2.0", "id": 2, **listing()}])
            self.assertEqual(visible["result"]["structuredContent"]["requests"], [])

    def test_error_frames_retain_the_rpc_id_and_allow_the_next_call(self):
        rpc_id = '"한' * 20
        compact = {"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32601, "message": ""}}
        capacity = len((encode_output(compact) + "\n").encode("utf-8"))
        with tempfile.TemporaryDirectory() as directory:
            replies = self.framed(Path(directory), capacity, [
                {"jsonrpc": "2.0", "id": rpc_id, "method": "unknown"},
                {"jsonrpc": "2.0", "id": rpc_id, "method": []},
                {"jsonrpc": "2.0", "id": rpc_id, **submit(request("too-narrow"))},
                {"jsonrpc": "2.0", "id": 3, "method": "ping"},
            ])
            self.assertEqual(replies, [compact, {**compact, "error": {"code": -32600, "message": ""}},
                                       {**compact, "error": {"code": -32603, "message": ""}},
                                       {"jsonrpc": "2.0", "id": 3, "result": {}}])
            self.assertEqual(list((Path(directory) / "candle-appraiser").iterdir()), [])

    def run_worker(self, state: Path, operations):
        rpc = [{"method": "initialize", "params": {"capabilities": {}}}, *operations]
        lines = [json.dumps({"jsonrpc": "2.0", "id": i, **entry}, ensure_ascii=False)
                 for i, entry in enumerate(rpc, 1)]
        completed = run_stdio([sys.executable, str(SERVER), "--state", str(state)],
                              input="\n".join(lines) + "\n", text=True, capture_output=True,
                              check=True, timeout=10)
        self.assertEqual(completed.stderr, "")
        replies = [json.loads(line) for line in completed.stdout.splitlines()]
        self.assertEqual([reply["id"] for reply in replies], list(range(1, len(rpc) + 1)))
        return [reply["result"] for reply in replies[1:]]

    def output(self, result):
        self.assertFalse(result.get("isError", False), result)
        return result["structuredContent"]

    def test_pending_and_original_result_survive_new_worker_incarnations(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            original = request()
            first = self.run_worker(state, [observe(), submit(original), listing()])
            self.assertEqual(self.output(first[0])["rows"][0]["fields"]["pending"], 0)
            self.assertEqual(self.output(first[1])["state"], "pending")
            exact = self.output(first[2])["requests"]
            self.assertEqual(exact, [{"kind": "exact_output", "request_id": "grade-1", "output": "grade",
                                      "schema": original["schema"],
                                      "messages": [{"role": "user", "text": original["prompt"]}]}])
            answer = {"status": "answered", "output": {"grade": "A"}, "slot": "original-slot",
                      "usage": {"input_tokens": 11, "output_tokens": 3}}
            second = self.run_worker(state, [observe(), listing(), deliver("grade-1", answer),
                                             read("grade-1"), listing()])
            self.assertEqual(self.output(second[0])["rows"][0]["fields"]["pending"], 1)
            self.assertEqual(self.output(second[1])["requests"], exact)
            self.assertEqual(self.output(second[2]), {"accepted": True})
            self.assertEqual(self.output(second[3]), {"request_id": "grade-1", "state": "finished", "result": answer})
            self.assertEqual(self.output(second[4]), {"requests": []})
            third = self.run_worker(state, [submit(original), deliver("grade-1", answer), listing()])
            self.assertEqual(self.output(third[0])["result"], answer)
            self.assertEqual(self.output(third[1]), {"accepted": True})
            self.assertEqual(self.output(third[2]), {"requests": []})

    def test_id_reuse_cannot_overwrite_input_or_terminal_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            original = request()
            changed = {**original, "prompt": "Different input"}
            answer = {"status": "answered", "output": {"grade": "A"}, "slot": "slot-1"}
            other = {**answer, "output": {"grade": "B"}}
            result = self.run_worker(state, [submit(original), submit(changed), listing(),
                                             deliver("grade-1", answer), deliver("grade-1", other), read("grade-1")])
            self.assertTrue(result[1]["isError"])
            self.assertEqual(self.output(result[2])["requests"][0]["messages"][0]["text"], original["prompt"])
            self.assertTrue(result[4]["isError"])
            self.assertEqual(self.output(result[5])["result"], answer)

    def test_terminal_replay_preserves_json_types_after_restart(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            def answer(values):
                return {"status": "answered", "slot": "slot-1",
                        "output": {"score": {"weights": values, "label": "A"}}}
            initial = answer([True, False, 1])
            self.run_worker(state, [submit(request()), deliver("grade-1", initial)])
            replay = {**initial, "output": {"score": {"label": "A", "weights": [True, False, 1.0]}}}
            bad = ([1, False, 1], [True, 0, 1], [True, False, True], [False, True, 1])
            replies = self.run_worker(state, [deliver("grade-1", replay),
                *(deliver("grade-1", answer(values)) for values in bad), read("grade-1")])
            self.assertEqual(self.output(replies[0]), {"accepted": True})
            for reply, values in zip(replies[1:-1], bad, strict=True):
                with self.subTest(values=values):
                    self.assertTrue(reply["isError"])
            stored = self.output(replies[-1])["result"]
            self.assertEqual(exact_worker.canonical(stored), exact_worker.canonical(initial))

    def test_equal_relation_titles_keep_distinct_task_intents_out_of_model_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            one = request("relation-a", stage="relation", task_id="task-a")
            two = request("relation-b", stage="relation", task_id="task-b")
            result = self.run_worker(Path(directory), [submit(one), submit(two), listing()])
            requests = self.output(result[2])["requests"]
            self.assertEqual({item["request_id"] for item in requests}, {"relation-a", "relation-b"})
            self.assertEqual(requests[0]["messages"], requests[1]["messages"])
            for item in requests:
                self.assertEqual(set(item), {"kind", "request_id", "output", "messages", "schema"})

    def test_output_limit_is_retained_without_another_appraisal(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            terminal = {"status": "output_limit_reached", "detail": "provider output limit"}
            self.run_worker(state, [submit(request()), deliver("grade-1", terminal)])
            result = self.run_worker(state, [submit(request()), listing(), read("grade-1")])
            self.assertEqual(self.output(result[0])["result"], terminal)
            self.assertEqual(self.output(result[1]), {"requests": []})
            self.assertEqual(self.output(result[2])["result"], terminal)

    def test_unknown_outcome_is_terminal_and_never_relisted_after_restart(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            unknown = {"status": "outcome_unknown"}
            self.run_worker(state, [submit(request()), deliver("grade-1", unknown)])
            result = self.run_worker(state, [submit(request()), listing(), read("grade-1")])
            self.assertEqual(self.output(result[0])["result"], unknown)
            self.assertEqual(self.output(result[1]), {"requests": []})
            self.assertEqual(self.output(result[2])["result"], unknown)

    def test_authority_and_invalid_result_do_not_create_or_finish_an_intent(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_worker(Path(directory), [submit(request(), {"kind": "keeper", "name": "worker"}),
                                                       listing(), submit(request()),
                                                       deliver("grade-1", {"status": "made-up"}), listing()])
            self.assertTrue(result[0]["isError"])
            self.assertEqual(self.output(result[1]), {"requests": []})
            self.assertTrue(result[3]["isError"])
            self.assertEqual(len(self.output(result[4])["requests"]), 1)

    def test_corrupt_record_refuses_reads_and_listing_instead_of_redispatch(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            self.run_worker(state, [submit(request())])
            record_path, = (state / "candle-appraiser").glob("*.json")
            record = json.loads(record_path.read_text())
            record["request"]["prompt"] = "tampered"
            record_path.write_text(json.dumps(record))
            result = self.run_worker(state, [read("grade-1"), listing(), submit(request())])
            self.assertTrue(all(item["isError"] for item in result))

    def test_persistence_uncertainty_cannot_publish_a_finished_result(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_worker", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            worker = exact_worker.Worker(Path(directory), 4194304, module.CONTRACT)
            worker.invoke({"kind": "submit", "request": request()}, {"kind": "operator"})
            original_fsync = os.fsync
            def failed_directory_sync(fd):
                if stat.S_ISDIR(os.fstat(fd).st_mode):
                    raise OSError("directory persistence unconfirmed")
                return original_fsync(fd)
            with patch.object(os, "fsync", side_effect=failed_directory_sync):
                with self.assertRaises(OSError):
                    worker.host_result({"request_id": "grade-1", "result": {"status": "outcome_unknown"}})
            with self.assertRaises(module.InvalidInput):
                worker.invoke({"kind": "read", "request_id": "grade-1"}, {"kind": "operator"})
            with self.assertRaises(module.InvalidInput):
                worker.host_requests({})

    def test_listing_at_the_widest_host_id_decides_admission(self):
        spec = importlib.util.spec_from_file_location("candle", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        item = request("edge")
        page = {"requests": [module.host_request(item)]}
        capacity = len(reply(WIDEST_HOST_ID, exact_worker.tool_result(page)))
        for limit in (capacity - 1, capacity):
            with self.subTest(limit=limit), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                [submitted] = self.framed(root, limit, [{"jsonrpc": "2.0", "id": 1, **submit(item)}])
                listing_reply, retained = self.framed(root, limit, [
                    {"jsonrpc": "2.0", "id": WIDEST_HOST_ID, **listing()},
                    {"jsonrpc": "2.0", "id": 3, **read("edge")},
                ])
                status = submitted["result"]["structuredContent"]
                self.assertEqual(status, retained["result"]["structuredContent"])
                expected = page if limit == capacity else {"requests": []}
                self.assertFalse(listing_reply["result"]["isError"])
                self.assertEqual(listing_reply["result"]["structuredContent"], expected)
                if limit == capacity:
                    self.assertEqual(status["state"], "pending")
                else:
                    self.assertEqual(status["result"], exact_worker.REQUEST_BODY_REFUSED)

    def test_a_frame_one_intent_fills_admits_the_next_and_lists_each_on_its_own_page(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_paged", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            worker = exact_worker.Worker(Path(directory), 4194304, module.CONTRACT)
            first, second = sorted((request("one"), request("two")), key=lambda x: x["request_id"])
            page = lambda *originals: {"requests": [worker.host_request(x) for x in originals]}
            # Both ids have one length, so this frame holds either intent alone and never both.
            worker.max_reply_bytes = len(reply(WIDEST_HOST_ID, exact_worker.tool_result(page(first))))
            self.assertFalse(worker.fits(page(first, second)))
            for original in (second, first):
                admitted = worker.invoke({"kind": "submit", "request": original}, {"kind": "operator"})
                self.assertEqual(admitted, {"request_id": original["request_id"], "state": "pending"})
            self.assertEqual(worker.host_requests({}), page(first))
            self.assertEqual(worker.host_requests({"after": first["request_id"]}), page(second))
            self.assertEqual(worker.host_requests({"after": second["request_id"]}), page())
            reopened = exact_worker.Worker(Path(directory), worker.max_reply_bytes, module.CONTRACT)
            self.assertEqual(reopened.host_requests({}), page(first))
            reopened.host_result({"request_id": first["request_id"], "result": {"status": "outcome_unknown"}})
            self.assertEqual(reopened.host_requests({}), page(second))

    def test_oversized_head_of_line_request_after_frame_shrink_refuses_and_unblocks_tail(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_shrink", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            large = request("a-large")
            large["prompt"] = "x" * 2000
            small = request("b-small")
            large_worker = exact_worker.Worker(state, 65536, module.CONTRACT)
            self.assertEqual(
                large_worker.invoke({"kind": "submit", "request": large}, {"kind": "operator"})["state"],
                "pending",
            )
            self.assertEqual(
                large_worker.invoke({"kind": "submit", "request": small}, {"kind": "operator"})["state"],
                "pending",
            )
            # Lower max_reply_bytes so b-small fits on a page but a-large cannot.
            small_page = {"requests": [module.host_request(small)]}
            tight_limit = len(reply(WIDEST_HOST_ID, exact_worker.tool_result(small_page))) + 64
            shrunk = exact_worker.Worker(state, tight_limit, module.CONTRACT)
            self.assertFalse(shrunk.fits({"requests": [module.host_request(large)]}))
            self.assertEqual(shrunk.host_requests({}), small_page)
            refused_status = shrunk.invoke({"kind": "read", "request_id": "a-large"}, {"kind": "operator"})
            self.assertEqual(
                refused_status,
                {"request_id": "a-large", "state": "finished", "result": exact_worker.REQUEST_BODY_REFUSED},
            )
            # Persisted across worker reopen.
            reopened = exact_worker.Worker(state, tight_limit, module.CONTRACT)
            self.assertEqual(reopened.host_requests({}), small_page)
            self.assertEqual(
                reopened.invoke({"kind": "read", "request_id": "a-large"}, {"kind": "operator"}),
                refused_status,
            )

    def test_oversized_rpc_id_skips_head_of_line_without_refusing_valid_request(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_rpc_id", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            head = request("a-head")
            head["prompt"] = "p" * 300
            tail = request("b-tail")
            head_page = {"requests": [module.host_request(head)]}
            tail_page = {"requests": [module.host_request(tail)]}
            # Exactly fits head at WIDEST_HOST_ID, so head is valid for max_reply_bytes
            # but overflows when paired with a longer string rpc_id.
            limit = len(reply(WIDEST_HOST_ID, exact_worker.tool_result(head_page)))
            worker = exact_worker.Worker(state, limit, module.CONTRACT)
            self.assertEqual(
                worker.invoke({"kind": "submit", "request": head}, {"kind": "operator"})["state"],
                "pending",
            )
            self.assertEqual(
                worker.invoke({"kind": "submit", "request": tail}, {"kind": "operator"})["state"],
                "pending",
            )
            long_rpc_id = "r" * 80
            framed = exact_worker.Frame(long_rpc_id, limit)
            self.assertEqual(worker.host_requests({}, frame=framed), tail_page)
            # Head remains pending for a normal-sized host RPC id.
            self.assertEqual(
                worker.invoke({"kind": "read", "request_id": "a-head"}, {"kind": "operator"})["state"],
                "pending",
            )
            self.assertEqual(worker.host_requests({}), head_page)

    def test_listing_packs_the_actual_id_with_exact_utf8_boundaries(self):
        spec = importlib.util.spec_from_file_location("candle", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        items = [request("a"), request("b"), request("c")]
        for index, item in enumerate(items):
            item["prompt"] += '"한\\\n' * (index + 1)
        expected = [module.host_request(item) for item in items]
        pair = exact_worker.tool_result({"requests": expected[:2]})
        for rpc_id in (1, '"한\\' * 17):
            capacity = len(reply(rpc_id, pair))
            for limit in (capacity - 1, capacity):
                with self.subTest(rpc_id=rpc_id, limit=limit), tempfile.TemporaryDirectory() as directory:
                    messages = [{"jsonrpc": "2.0", "id": n, **submit(item)}
                                for n, item in enumerate(reversed(items))]
                    messages.append({"jsonrpc": "2.0", "id": rpc_id, **listing()})
                    rows = self.framed(Path(directory), limit, messages)
                    count = 2 if limit == capacity else 1
                    self.assertEqual(rows[-1]["result"],
                                     exact_worker.tool_result({"requests": expected[:count]}))

    def test_refusal_must_be_readable_on_a_future_host_id(self):
        item = request("refusal")
        answer = exact_worker.tool_result({"request_id": item["request_id"], "state": "finished",
                                           "result": exact_worker.REQUEST_BODY_REFUSED})
        capacity = len(reply(WIDEST_HOST_ID, answer))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            [attempt] = self.framed(root, capacity - 1, [
                {"jsonrpc": "2.0", "id": 1, **submit(item)}])
            [readback] = self.framed(root, capacity, [
                {"jsonrpc": "2.0", "id": WIDEST_HOST_ID, **read(item["request_id"])}])
            self.assertEqual(readback["result"]["structuredContent"]["state"], "absent")
            self.assertTrue(attempt["result"]["isError"])
            [accepted] = self.framed(root, capacity, [
                {"jsonrpc": "2.0", "id": 1, **submit(item)}])
            self.assertEqual(accepted["result"], answer)

    def test_listing_after_an_arbitrary_cursor_tracks_new_and_finished_requests(self):
        spec = importlib.util.spec_from_file_location("candle", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            worker = exact_worker.Worker(Path(directory), 65536, module.CONTRACT)
            def add(key):
                worker.invoke({"kind": "submit", "request": request(key)}, {"kind": "operator"})
            def keys(after):
                return [row["request_id"] for row in worker.host_requests({"after": after})["requests"]]
            for key in ("한", "a", "c"):
                add(key)
            self.assertEqual(keys("b"), ["c", "한"])
            add("b")
            self.assertEqual(keys("a"), ["b", "c", "한"])
            worker.host_result({"request_id": "b", "result": {"status": "outcome_unknown"}})
            self.assertEqual(keys("a"), ["c", "한"])
            self.assertEqual(keys("한"), [])
            self.assertEqual(keys("b"), ["c", "한"])

    def test_missing_store_is_an_error_instead_of_absent_or_an_empty_listing(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_missing_store", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            worker = exact_worker.Worker(Path(directory), 4194304, module.CONTRACT)
            worker.store.directory.rmdir()
            with self.assertRaises(FileNotFoundError):
                worker.host_requests({})
            with self.assertRaises(FileNotFoundError):
                worker.invoke({"kind": "read", "request_id": "original"}, {"kind": "operator"})
            with self.assertRaises(FileNotFoundError):
                worker.invoke({"kind": "submit", "request": request()}, {"kind": "operator"})

    def test_replaced_store_cannot_authorize_new_work_for_old_ids(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_replaced_store", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            worker = exact_worker.Worker(Path(directory), 4194304, module.CONTRACT)
            worker.invoke({"kind": "submit", "request": request()}, {"kind": "operator"})
            worker.store.directory.rename(Path(directory) / "original-store")
            worker.store.directory.mkdir()
            for operation in (lambda: worker.host_requests({}),
                              lambda: worker.invoke({"kind": "read", "request_id": "grade-1"}, {"kind": "operator"}),
                              lambda: worker.invoke({"kind": "submit", "request": request()}, {"kind": "operator"})):
                with self.assertRaises(module.InvalidInput):
                    operation()

    def test_first_store_creation_syncs_its_installation_parent_before_admission(self):
        spec = importlib.util.spec_from_file_location("candle_appraiser_first_sync", SERVER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            parent = Path(directory).stat()
            original_fsync = os.fsync
            def fail_parent_sync(fd):
                info = os.fstat(fd)
                if (info.st_dev, info.st_ino) == (parent.st_dev, parent.st_ino):
                    raise OSError("state parent persistence unconfirmed")
                return original_fsync(fd)
            with patch.object(os, "fsync", side_effect=fail_parent_sync):
                with self.assertRaises(OSError):
                    exact_worker.Worker(Path(directory), 4194304, module.CONTRACT)
            self.assertEqual(list((Path(directory) / "candle-appraiser").iterdir()), [])


    def test_excessive_json_nesting_refuses_input_without_killing_the_worker(self):
        with tempfile.TemporaryDirectory() as directory:
            nested = "[" * 1500 + "0" + "]" * 1500
            malformed = ('{"jsonrpc":"2.0","id":1,"method":"tools/call",'
                         '"params":{"name":"lane_call","arguments":' + nested + '}}')
            ping = '{"jsonrpc":"2.0","id":2,"method":"ping"}'
            completed = run_stdio([sys.executable, str(SERVER), "--state", directory],
                                  input=malformed + "\n" + ping + "\n", text=True,
                                  capture_output=True, check=True, timeout=10)
            first, second = map(json.loads, completed.stdout.splitlines())
            # Python 3.12 can refuse this in its JSON parser; Python 3.14's
            # iterative parser reaches the invalid envelope instead. Both
            # must return an error and keep serving the next request.
            if "error" in first:
                self.assertEqual(first["error"]["code"], -32602)
            else:
                self.assertTrue(first["result"]["isError"])
            self.assertEqual(second["result"], {})
            self.assertEqual(list((Path(directory) / "candle-appraiser").iterdir()), [])

    def test_excessive_nesting_in_retained_state_is_an_error_not_a_worker_exit(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            self.run_worker(state, [submit(request())])
            record_path, = (state / "candle-appraiser").glob("*.json")
            record_path.write_text("[" * 1500 + "0" + "]" * 1500)
            results = self.run_worker(state, [read("grade-1"), listing()])
            self.assertTrue(all(item["isError"] for item in results))


if __name__ == "__main__":
    unittest.main()
