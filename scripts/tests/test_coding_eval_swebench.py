#!/usr/bin/env python3
"""Public coding-eval boundary tests. All instances, operations and patches are fixtures."""

import argparse
from contextlib import redirect_stdout
from email.message import Message
from io import BytesIO, StringIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import MagicMock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/harness/lib"))
import coding_eval_inputs as inputs
import coding_eval_swebench as bench
import coding_eval_swebench_grade as grading
import coding_eval_usage as usage


REVISION = "a" * 40
OPERATION = "op_fixture"


def response_row(keeper, operation, ordinal, incoming, outgoing):
    return dict(agent=keeper, operation_id=operation, source="auto_trajectory", usage_projection="raw_observation",
                usage_scope="per_request", usage_missing=False, trace_id="trace", keeper_turn_id=1,
                routing_run_id="route", runtime_id="fixture.runtime", lane_attempt_index=0,
                agent_core_turn_ordinal=ordinal, input_tokens=incoming, output_tokens=outgoing,
                spend_observation=dict(kind="agent_core_response", ordinal=ordinal, response_id="",
                                       usage=dict(input_tokens=incoming, output_tokens=outgoing)))


def public_row(index):
    return dict(instance_id=f"sample__math-{index + 1}", repo="sample/math", base_commit="b" * 40,
                problem_statement=f"Preserve the units for sum {index + 1}.",
                patch="grading-only-answer", test_patch="grading-only-test", hints_text="grading-only-hint")


def fixture_case(index, total=1):
    row = public_row(index)
    return dict(schema=bench.SCHEMA, dataset=bench.DATASET, revision=REVISION, split="test",
                row_index=index, dataset_rows=total, timeout_sec=60, **{k: row[k] for k in bench.WORKER_FIELDS})


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(inputs.encode(value) + b"\n")


class PublicCodingBoundary(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cases = self.root / "cases"
        self.out = self.root / "out"
        self.plan = self.out / "swebench-plan.json"

    def freeze(self, count, repeats=1):
        selected = [fixture_case(idx, count) for idx in range(count)]
        for case in selected:
            save(self.cases / case["instance_id"] / "swebench.json", case)
        args = argparse.Namespace(cases=self.cases, case_ids="", models="configured:fixture",
                                  repeats=repeats, out=self.plan)
        with patch.object(bench, "published_cases", return_value=selected):
            bench.plan(args)
        settings = dict(memory_mode="off", swebench_plan=inputs.file_identity(self.plan, self.plan.name))
        digest = inputs.digest_bytes(inputs.encode(settings))
        save(self.out / "experiment.json", dict(experiment_digest=digest, inputs=settings))
        return digest, selected

    def test_publisher_projection_and_frozen_request(self):
        row = public_row(0)
        reply = BytesIO(inputs.encode(dict(partial=False, num_rows_total=1, rows=[
            dict(row_idx=0, row=row, truncated_cells=["test_patch"])])))
        reply.headers = Message()
        reply.headers["x-revision"] = REVISION
        args = argparse.Namespace(cases=self.cases, revision=REVISION, row=0, timeout_sec=60)
        with patch.object(bench, "urlopen", return_value=reply), redirect_stdout(StringIO()):
            bench.prepare(args)
        directory = self.cases / row["instance_id"]
        case = bench.load_case(directory)
        self.assertEqual(case, fixture_case(0))
        plan_args = argparse.Namespace(cases=self.cases, case_ids=case["instance_id"], models="configured:fixture",
                                      repeats=1, out=self.plan)
        with patch.object(bench, "published_cases", return_value=[case]):
            bench.plan(plan_args)
        request = bench.worker_request(bench.load_case(directory, self.plan))
        self.assertIn(row["problem_statement"], request["prompt"])
        self.assertIn(row["base_commit"], request["prompt"])
        self.assertNotIn("grading-only", json.dumps([case, request]))
        self.assertEqual(request["test_files"], [])
        self.assertIsNone(request["worker_check"])
        save(directory / "swebench.json", {**case, "problem_statement": "edited after preparation"})
        with self.assertRaises(ValueError):
            bench.load_case(directory, self.plan)
        with patch.object(bench, "published_cases", return_value=[case]), self.assertRaises(ValueError):
            bench.plan(plan_args)

    def test_viewer_at_another_revision_uses_the_pinned_rows(self):
        reply = BytesIO(b"untrusted response")
        reply.headers = Message()
        reply.headers["x-revision"] = "c" * 40
        with patch.object(bench, "urlopen", return_value=reply), \
                patch.object(bench, "pinned_worker_table", return_value=[public_row(0)]) as pinned:
            self.assertEqual(bench.published_cases(REVISION, 0, [60]), [fixture_case(0)])
            pinned.assert_called_once_with(REVISION)

    def test_checkout_contains_only_the_requested_commit(self):
        origin = self.root / "origin"
        origin.mkdir()
        git = ["git", "-C", str(origin), "-c", "core.hooksPath=/dev/null",
               "-c", "commit.gpgSign=false", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid"]
        subprocess.run(git + ["init", "--quiet", "--template="], check=True)
        number = origin / "number"
        for val in ("one", "two"):
            number.write_text(val)
            subprocess.run(git + ["add", "number"], check=True)
            subprocess.run(git + ["commit", "--quiet", "-m", val], check=True)
        base, later = (subprocess.check_output(git + ["rev-parse", ref], text=True).strip()
                       for ref in ("HEAD~1", "HEAD"))
        case = {**fixture_case(0), "base_commit": base}
        workspace = self.root / "playground/workspace"
        bench.checkout(case, workspace, source=origin.as_uri())
        self.assertEqual((workspace / "number").read_text(), "one")
        private_git = ["git", "-C", str(workspace)]
        self.assertEqual(subprocess.check_output(private_git + ["rev-parse", "HEAD"], text=True).strip(), base)
        self.assertNotEqual(subprocess.run(private_git + ["cat-file", "-e", later], capture_output=True).returncode, 0)
        (workspace / "number").write_text("preserve prior work")
        with self.assertRaises(OSError):
            bench.checkout(case, workspace, source=origin.as_uri())
        self.assertEqual((workspace / "number").read_text(), "preserve prior work")

    def test_complete_cohorts_bind_patch_bytes_and_keeper_settlement(self):
        digest, cases = self.freeze(4, repeats=2)
        prediction = "diff --git a/units b/units\r\n+µm\r\n"
        for repeat in (1, 2):
            for idx, case in enumerate(cases):
                identity = dict(provider="configured", model="fixture", case_id=case["instance_id"],
                                run_index=repeat, memory_mode="off", experiment_digest=digest)
                run_id = "run-" + inputs.digest_bytes(inputs.encode(identity))
                run = self.out / "runs" / run_id
                episode = dict.fromkeys(bench.RECEIPT_FIELDS)
                episode.update(identity, run_id=run_id, status="timeout" if idx == 3 else "ok",
                               operation_id=OPERATION, duration_ms=2, started_at=1, recorded_at=1.002, tool_calls=[])
                playground = self.root / "playgrounds" / run_id
                playground.mkdir(parents=True)
                save(run / "msg-request.json", dict(name="coding-eval-" + run_id, message=case["problem_statement"]))
                save(run / "msg-submit.json", dict(operation_id=OPERATION))
                if idx != 3:
                    save(run / "operation-final.json", dict(operation_id=OPERATION, state="Succeeded"))
                if idx == 0:
                    (playground / "prediction.patch").write_bytes(prediction.encode())
                elif idx == 1:
                    (playground / "prediction.patch").touch()
                elif idx == 2:
                    (playground / "prediction.patch").symlink_to(run / "msg-submit.json")
                if repeat == 2 and idx == 3:
                    with self.assertRaises(FileNotFoundError):
                        bench.export(self.out)
                    self.assertFalse((self.out / "swebench-predictions/index.json").exists())
                bench.finish(run, playground, {**episode, "passed": True})
                receipt = bench.read_json(run / "evidence.json")
                self.assertNotIn("passed", receipt)
                self.assertIsNone(receipt["cost_usd"])
                self.assertIsNone(receipt["official_verdict"])
                if repeat == 1 and idx == 0:
                    first_run = run
        with redirect_stdout(StringIO()):
            bench.export(self.out)
            bench.export(self.out)
        directory = self.out / "swebench-predictions"
        index = bench.read_json(directory / "index.json")
        self.assertEqual(len(index["cohorts"]), 2)
        for cohort in index["cohorts"]:
            self.assertEqual(cohort["submissions"], dict(submitted=1, empty_patch=1, patch_unavailable=1, episode_failed=1))
            payload = (directory / cohort["file"]).read_bytes()
            self.assertEqual(cohort["sha256"], inputs.digest_bytes(payload))
            rows = [json.loads(line) for line in payload.splitlines()]
            self.assertEqual([row["instance_id"] for row in rows], index["instance_ids"])
            self.assertEqual([row["model_patch"] for row in rows], [prediction, "", "", ""])
            self.assertEqual(rows[0].keys(), {"instance_id", "model_name_or_path", "model_patch"})
        save(first_run / "operation-final.json", dict(operation_id="foreign", state="Succeeded"))
        with self.assertRaises(ValueError):
            bench.export(self.out)

    def test_normal_runner_retains_failed_and_settled_episodes(self):
        digest, (case,) = self.freeze(1, repeats=3)
        save(self.root / "returned.json", response_row("", OPERATION, 0, 11, 7))
        driver = r'''
source "$1/scripts/harness_coding_eval.sh" --benchmark swebench-verified --models configured:fixture \
  --cases "$2/cases" --out "$2/out"
trap - EXIT
TARGET_DIR="$2/runtime"
CONFIG_DIR="$TARGET_DIR/config"
mkdir -p "$CONFIG_DIR" && : > "$CONFIG_DIR/runtime.toml"
EXPERIMENT_DIGEST="$3"
fixture_root="$2"
fixture_clock_ns=1000000000
POLL_INTERVAL_SEC=20
assert_experiment_inputs() { :; }
request_keeper_shutdown() { :; }
coding_keeper_up() { [[ "$fixture_state" != unavailable ]]; }
coding_eval_clock() { printf '%s %s\n' "$fixture_clock_ns" "$((fixture_clock_ns / 1000000000))"; }
sleep() {
  [[ "$1" == 20 && "$fixture_clock_ns" -lt 147000000000 ]] || return 1
  fixture_clock_ns=$((fixture_clock_ns + 20000000000))
}
curl() { :; }
python3() {
  if [[ "$1" == "$SWEBENCH_TOOL" && "$2" == checkout ]]; then
    mkdir -p "$4"
    # A slow host checkout can exceed the 60-second solver allowance.
    fixture_clock_ns=$((fixture_clock_ns + 61000000000))
  else
    command python3 "$@"
  fi
}
call_mcp_tool() {
  local payload
  case "$2" in
    masc_keeper_msg)
      printf '%s' "$3" > "$fixture_root/$fixture_state-request.json"
      if [[ "$fixture_state" == expires ]]; then
        mkdir -p "$TARGET_DIR/.masc/costs/2026-12"
        jq -c --arg name "$keeper_name" '.agent = $name' "$fixture_root/returned.json" >> "$TARGET_DIR/.masc/costs/2026-12/01.jsonl"
      fi
      # The wire call itself has a 30-second timeout. An acknowledgment at
      # 25 seconds leaves the full solving window on an admitted operation.
      fixture_clock_ns=$((fixture_clock_ns + 25000000000))
      payload='{"operation_id":"op_fixture"}' ;;
    masc_keeper_delegate_status)
      jq -e '.operation_id == "op_fixture"' <<< "$3" > /dev/null || return 1
      printf '%s %s\n' "$fixture_state" "$fixture_clock_ns" >> "$fixture_root/polls"
      if [[ "$fixture_state" == admitted && "$fixture_clock_ns" -eq 127000000000 ]]; then
        printf 'fixture patch\n' > "${workspace%/*}/prediction.patch"
        payload='{"operation_id":"op_fixture","state":"Succeeded"}'
      else
        payload='{"operation_id":"op_fixture","state":"Running"}'
      fi ;;
    *) return 1 ;;
  esac
  LAST_TOOL_RAW="$(jq -cn --arg body "$payload" '{result:{content:[{type:"text",text:$body}]}}')"
}
fixture_report() {
  [[ "$1" == docker-workspace ]] || return 1
  printf '%s/.masc/playground/docker/%s/workspace\n' "$2" "$3"
}
CLI_EXE=fixture_report
case_dir="$(selected_case_dirs)"
request="$(python3 "$SWEBENCH_TOOL" worker-request "$case_dir" --plan "$OUT_DIR/swebench-plan.json")"
fixture_state=unavailable
run_one configured fixture "$case_dir" 1 "$request"
run_one configured fixture "$case_dir" 1 "$request"
fixture_state=admitted
run_one configured fixture "$case_dir" 2 "$request"
fixture_clock_ns=1000000000
fixture_state=expires
run_one configured fixture "$case_dir" 3 "$request"
'''
        subprocess.run(["bash", "-c", driver, "fixture", str(ROOT), str(self.root), digest],
                       capture_output=True, text=True, check=True, timeout=30)
        with redirect_stdout(StringIO()):
            bench.export(self.out)
        rows = [bench.read_json(file) for file in (self.out / "runs").glob("*/evidence.json")]
        receipts = {row["run_index"]: row for row in rows}
        row = receipts[1]
        self.assertEqual(row["case_id"], case["instance_id"])
        self.assertEqual(row["submission"]["state"], "episode_failed")
        self.assertIsNone(row["operation_id"])
        self.assertIsNone(row["request"])
        settled = receipts[2]
        self.assertEqual(settled["status"], "ok")
        self.assertEqual(settled["duration_ms"], 126000)
        self.assertEqual(settled["submission"]["model_patch"], "fixture patch\n")
        self.assertEqual(settled["operation_id"], OPERATION)
        expired = receipts[3]
        self.assertEqual((expired["status"], expired["operation_id"], expired["duration_ms"]),
                         ("timeout", OPERATION, 146000))
        self.assertEqual(expired["submission"]["state"], "episode_failed")
        self.assertEqual(expired["observed_response_usage"],
                         dict(operation_id=OPERATION, responses=1, input_tokens=11, output_tokens=7))
        self.assertIsNone(expired["input_tokens"])
        self.assertIsNone(expired["cost_usd"])
        self.assertNotIn("observed_response_usage", row)
        expected_polls = [f"{state} {seconds}000000000" for state in ("admitted", "expires")
                          for seconds in (87, 107, 127)]
        self.assertEqual((self.root / "polls").read_text().splitlines(), expected_polls)
        received = self.root / "admitted-request.json"
        self.assertEqual(settled["request"], inputs.file_identity(received, "msg-request.json"))
        self.assertIn(case["problem_statement"], bench.read_json(received)["message"])
        profile = self.root / "runtime/config/keepers" / ("coding-eval-" + settled["run_id"] + ".toml")
        with profile.open("rb") as stream:
            keeper = tomllib.load(stream)["keeper"]
        self.assertEqual(keeper["network_mode"], "none")
        self.assertEqual(keeper["tools"]["attached_allow"], [])

    def test_response_log_rotation_replay_and_conflicting_identity(self):
        root = self.root / "costs"
        old = root / "2026-11/30.jsonl"
        row = response_row("keeper", OPERATION, 0, 11, 7)
        save(old, {"unrelated": True})
        mark = usage.cursor(root)
        with old.open("ab") as stream:
            stream.write(inputs.encode(row) + b"\n")
        old.rename(old.with_name("30.001.jsonl"))
        new = root / "2026-12/01.jsonl"
        new.parent.mkdir()
        rows = [row, {**row, "operation_id": "someone-else"}, {**row, "agent": "someone-else"},
                {**row, "usage_projection": "resolved_attempt_delta"}, {**row, "usage_scope": "conversation_cumulative"},
                {**row, "usage_missing": True}, {**row, "operation_id": None},
                response_row("keeper", OPERATION, 1, 0, 2)]
        with new.open("wb") as stream:
            for item in rows:
                stream.write(inputs.encode(item) + b"\n")
            stream.write(b'{"unfinished":')
        partial = usage.response_subtotal(usage.appended_rows(root, mark), "keeper", OPERATION)
        self.assertEqual(partial, dict(operation_id=OPERATION, responses=2, input_tokens=11, output_tokens=9))
        with self.assertRaisesRegex(ValueError, "conflicting usage"):
            usage.response_subtotal([row, response_row("keeper", OPERATION, 0, 12, 7)], "keeper", OPERATION)
        self.assertIsNone(usage.response_subtotal(rows[1:-1], "keeper", OPERATION))

    def export_grading_fixture(self, *, missing_price=True, interrupted=False):
        digest, cases = self.freeze(3)
        for i, case in enumerate(cases):
            identity = dict(provider="configured", model="fixture", case_id=case["instance_id"], run_index=1,
                            memory_mode="off", experiment_digest=digest)
            run_id = "run-" + inputs.digest_bytes(inputs.encode(identity))
            run, playground = self.out / "runs" / run_id, self.root / "playgrounds" / run_id
            playground.mkdir(parents=True)
            op = f"op_fixture_{i}"
            save(run / "msg-request.json", dict(name="coding-eval-" + run_id, message=case["problem_statement"]))
            save(run / "msg-submit.json", dict(operation_id=op))
            save(run / "operation-final.json", dict(operation_id=op, state="Failed" if i == 2 else "Succeeded"))
            if i != 2:
                (playground / "prediction.patch").write_text(f"fixture change {i}\n")
            row = dict.fromkeys(bench.RECEIPT_FIELDS)
            row.update(identity, run_id=run_id, status="provider_error" if i == 2 else "ok", operation_id=op,
                       duration_ms=(i + 1) * 10, started_at=1, recorded_at=2,
                       usage_scope="settled_keeper_turn", input_tokens=(5, 7, 11)[i], output_tokens=(2, 3, 4)[i],
                       cost_usd=(0, None if missing_price else 0, 1 if missing_price else 0)[i], tool_calls=[])
            if interrupted and i == 2:
                row.update(status="timeout", input_tokens=None, output_tokens=None, cost_usd=None, usage_scope=None,
                           observed_response_usage=dict(operation_id=op, responses=2, input_tokens=11, output_tokens=4))
                (run / "operation-final.json").unlink()
            bench.finish(run, playground, row)
        with redirect_stdout(StringIO()):
            bench.export(self.out)
        return next((self.out / "swebench-predictions").glob("*.jsonl"))

    def fixture_grader(self, *, solve=True, fail_first=False):
        attempts = []

        def data(binding, path):
            path.write_bytes(inputs.encode(binding["instance_ids"]))
            return inputs.file_identity(path, path.name)

        def evaluator(checkout, attempt, selected, predictions, run_id, ids, workers, lock_fd):
            attempts.append(attempt)
            records = [json.loads(line) for line in predictions.read_bytes().splitlines()]
            self.assertEqual([record["instance_id"] for record in records], ids)
            self.assertEqual(json.loads(selected.read_text()), ids)
            logs = attempt / "logs/evaluation" / run_id
            self.assertFalse(logs.exists())
            save(logs / "run.json", dict(dataset=str(selected), split="test", task_repo=None))
            groups = dict(submitted=ids, completed=ids[:2], incomplete=[], empty_patch=ids[2:],
                          resolved=ids[:1] if solve else [], unresolved=ids[1:2] if solve else ids[:2],
                          error=[], infra_failure=[], ambiguous_failure=[])
            official = dict(schema_version=2, total_instances=len(ids))
            for key, values in groups.items():
                official[key + "_ids"] = values
                if key != "incomplete":
                    official[key + "_instances"] = len(values)
            save(logs / "results.json", official)
            if fail_first and len(attempts) == 1:
                raise subprocess.CalledProcessError(1, "fixture-grader")

        return attempts, patch.object(grading, "pinned_dataset", data), patch.object(grading, "run_official", evaluator)

    def test_grading_bundle_and_all_episode_cost_per_resolution(self):
        predictions = self.export_grading_fixture()
        destination = self.root / "grading"
        attempts, data, run = self.fixture_grader(fail_first=True)
        with data, run:
            with self.assertRaises(subprocess.CalledProcessError):
                grading.grade(predictions, self.root, destination, 1)
            self.assertFalse((destination / "bundle").exists())
            receipt = grading.grade(predictions, self.root, destination, 1)
            self.assertEqual(grading.grade(predictions, self.root, destination, 1), receipt)
            with self.assertRaises(ValueError):
                grading.grade(predictions, self.root, destination, 2)
        self.assertEqual(len(set(attempts)), 2)
        result = grading.report(self.out, receipt.parent)
        self.assertEqual((result["planned"], result["outcomes"]["resolved"], result["outcomes"]["empty_patch"]),
                         (3, 1, 1))
        self.assertEqual(result["resolved_fraction"], 1 / 3)
        self.assertEqual(result["metrics"]["duration_ms"]["per_resolved"], 60)
        self.assertEqual(result["metrics"]["input_tokens"]["per_resolved"], 23)
        self.assertEqual(result["metrics"]["output_tokens"]["per_resolved"], 9)
        self.assertEqual(result["metrics"]["cost_usd"],
                         dict(measured_episodes=2, known_subtotal=1, total=None, per_resolved=None))
        (receipt.parent / "results.json").write_text("{}")
        with self.assertRaises(ValueError):
            grading.report(self.out, receipt.parent)

    def test_grader_retains_partial_spend_without_pricing_an_incomplete_episode(self):
        predictions = self.export_grading_fixture(interrupted=True)
        _, data, run = self.fixture_grader()
        with data, run:
            bundle = grading.grade(predictions, self.root, self.root / "grading", 1).parent
        result = grading.report(self.out, bundle)
        expected = dict(measured_episodes=2, partial_episodes=1, partial_responses=2, total=None, per_resolved=None)
        self.assertEqual(result["metrics"]["input_tokens"], dict(expected, known_subtotal=23, partial_subtotal=11))
        self.assertEqual(result["metrics"]["output_tokens"], dict(expected, known_subtotal=9, partial_subtotal=4))
        self.assertIsNone(result["metrics"]["cost_usd"]["total"])
        path = next(f for f in (self.out / "runs").glob("*/evidence.json")
                    if "observed_response_usage" in bench.read_json(f))
        row = bench.read_json(path)
        wrong = {**row["observed_response_usage"], "operation_id": "another-op"}
        save(path, {**row, "observed_response_usage": wrong})
        with self.assertRaisesRegex(ValueError, "operation identity"):
            grading.report(self.out, bundle)

    def test_zero_resolutions_and_prediction_or_outcome_mismatch(self):
        predictions = self.export_grading_fixture(missing_price=False)
        attempts, data, run = self.fixture_grader(solve=False)
        with data, run:
            bundle = grading.grade(predictions, self.root, self.root / "grading", 1).parent
        result = grading.report(self.out, bundle)
        self.assertEqual(result["resolved_fraction"], 0)
        self.assertEqual(result["metrics"]["cost_usd"]["total"], 0)
        self.assertTrue(all(m["per_resolved"] is None for m in result["metrics"].values()))
        upstream = bench.read_json(bundle / "results.json")
        ids = result["cohort"]["instance_ids"]
        upstream.update(resolved_instances=1, resolved_ids=[ids[2]])
        with self.assertRaises(ValueError):
            grading.official_outcomes(upstream, ids, {ids[2]})
        predictions.write_bytes(predictions.read_bytes().replace(b"fixture change", b"other change"))
        with self.assertRaises(ValueError):
            grading.grade(predictions, self.root, self.root / "grading", 1)
        self.assertEqual(len(attempts), 1)

    def test_grading_cannot_join_changed_episode_measurements(self):
        predictions = self.export_grading_fixture()
        _, data, run = self.fixture_grader()
        with data, run:
            bundle = grading.grade(predictions, self.root, self.root / "grading", 1).parent
        evidence = next((self.out / "runs").glob("*/evidence.json"))
        observed = bench.read_json(evidence)
        save(evidence, {**observed, "duration_ms": observed["duration_ms"] + 1})
        with self.assertRaisesRegex(ValueError, "Keeper episode evidence differs"):
            grading.report(self.out, bundle)

    def test_settled_usage_requires_the_matching_terminal_operation(self):
        predictions = self.export_grading_fixture()
        _, data, run = self.fixture_grader()
        with data, run:
            bundle = grading.grade(predictions, self.root, self.root / "grading", 1).parent
        failed = next(path for path in (self.out / "runs").glob("*/evidence.json")
                      if bench.read_json(path)["status"] == "provider_error")
        save(failed.parent / "operation-final.json", dict(operation_id="other-operation", state="Failed"))
        with self.assertRaisesRegex(ValueError, "matching Keeper admission and terminal settlement"):
            grading.report(self.out, bundle)

    def test_export_adds_grading_evidence_to_an_older_index_without_rewriting_it(self):
        predictions = self.export_grading_fixture()
        companion = bench.cohort_evidence_path(predictions)
        index_path = predictions.parent / "index.json"
        original = {path: path.read_bytes() for path in (index_path, predictions, companion)}
        companion.unlink()
        with self.assertRaisesRegex(ValueError, "rerun export"):
            grading.cohort_binding(predictions)
        with redirect_stdout(StringIO()):
            bench.export(self.out)
        for path, content in original.items():
            self.assertEqual(path.read_bytes(), content)
        self.assertEqual(grading.cohort_binding(predictions)[0]["episode_evidence_sha256"],
                         bench.read_json(companion)["episode_evidence_sha256"])

    def test_dataset_projection_uses_the_requested_revision_and_order(self):
        library = MagicMock()
        hub = MagicMock()
        snapshot = self.root / "snapshots" / REVISION
        snapshot.mkdir(parents=True)
        (snapshot / "README.md").write_text("fixture split metadata")
        hub.snapshot_download.return_value = str(snapshot)
        table = library.load_dataset.return_value
        table.__len__.return_value = 3
        table.__getitem__.return_value = ["one", "two", "three"]
        table.select.return_value.to_parquet.side_effect = lambda p: Path(p).write_bytes(b"fixture")
        binding = dict(instance_ids=["three", "one"], split="test", revision=REVISION)
        path = self.root / "selected.parquet"
        with patch.dict(sys.modules, {"datasets": library, "huggingface_hub": hub}):
            self.assertEqual(grading.pinned_dataset(binding, path), inputs.file_identity(path, path.name))
            hub.snapshot_download.assert_called_once_with(repo_id=bench.DATASET, repo_type="dataset", revision=REVISION)
            library.load_dataset.assert_called_once_with(str(snapshot.resolve()), name="default",
                                                        split="test", verification_mode="basic_checks")
            hub.snapshot_download.return_value = str(snapshot.parent / ("f" * 40))
            with self.assertRaises(ValueError):
                bench.load_pinned_table(REVISION)
            self.assertEqual(library.load_dataset.call_count, 1)
        table.select.assert_called_once_with([2, 0])

    def test_grader_process_imports_the_archived_commit_and_receives_the_selection(self):
        origin = self.root / "upstream"
        package = origin / "swebench"
        harness = package / "harness"
        harness.mkdir(parents=True)
        marker = package / "__init__.py"
        marker.write_text("source = 'pinned'\n")
        (harness / "__init__.py").write_text("")
        (harness / "run_evaluation.py").write_text(
            "import json, pathlib, sys, swebench\n"
            "pathlib.Path('invoked.json').write_text(json.dumps([swebench.source, *sys.argv[1:]]))\n")
        git = ["git", "-C", str(origin), "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
               "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid"]
        subprocess.run(git + ["init", "--quiet", "--template="], check=True)
        subprocess.run(git + ["add", "swebench"], check=True)
        subprocess.run(git + ["commit", "--quiet", "-m", "fixture grader"], check=True)
        commit = subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip()
        marker.write_text("source = 'modified working tree'\n")
        attempt = self.root / "grade attempt"
        attempt.mkdir()
        ids = ["sample__math-1", "sample__math-3"]
        data, predictions = attempt / "selected.parquet", attempt / "predictions.jsonl"
        with patch.object(grading, "GRADER_COMMIT", commit), (attempt / "lock").open("a+b") as lock:
            grading.run_official(origin, attempt, data, predictions, "fixture-run", ids, 1, lock.fileno())
        self.assertEqual(bench.read_json(attempt / "invoked.json"),
                         ["pinned", "--dataset_name", str(data), "--split", "test", "--predictions_path",
                          str(predictions), "--instance_ids", *ids, "--run_id", "fixture-run", "--max_workers", "1"])


if __name__ == "__main__":
    unittest.main()
