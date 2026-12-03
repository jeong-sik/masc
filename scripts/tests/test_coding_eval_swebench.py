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
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/harness/lib"))
import coding_eval_inputs as inputs
import coding_eval_swebench as bench


REVISION = "a" * 40
OPERATION = "op_fixture"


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
        driver = r'''
source "$1/scripts/harness_coding_eval.sh" --benchmark swebench-verified --models configured:fixture \
  --cases "$2/cases" --out "$2/out"
trap - EXIT
TARGET_DIR="$2/runtime"
CONFIG_DIR="$TARGET_DIR/config"
EXPERIMENT_DIGEST="$3"
fixture_root="$2"
fixture_clock_ns=1000000000
POLL_INTERVAL_SEC=20
assert_experiment_inputs() { :; }
stop_keeper_best_effort() { :; }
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


if __name__ == "__main__":
    unittest.main()
