"""Exercise masc-cost through its public executable and the on-disk wire formats."""

import json
import os
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


START = "2026-12-02T12:00:00Z"
END = "2026-12-02T12:01:00Z"


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value), encoding="utf-8")


def settled(trace, task="task-001", **changes):
    return dict({
        "source": "auto_trajectory", "agent": "worker", "task_id": task,
        "model": "fixture", "timestamp": START, "usage_projection": "resolved_delta",
        "trace_id": trace, "keeper_turn_id": 1, "agent_core_turn_ordinal": 0,
        "usage_missing": False, "input_tokens": 3, "output_tokens": 2, "cost_usd": 0.25,
    }, **changes)


def exercise(binary, base):
    root = base / ".masc"
    criterion = {"revision": "rev-1", "title": "Deliver a result",
                 "measure": {"kind": "done_when", "condition": "The result is accepted"},
                 "procedure": "Compare the approved result"}
    goal = {"id": "g", "criterion_revision": criterion["revision"],
            "title": criterion["title"], "measure": criterion["measure"],
            "procedure": criterion["procedure"], "priority": 3, "phase": "completed",
            "due_date": None, "last_review_note": None, "last_review_at": None,
            "created_at": START, "updated_at": END}
    verdict = {"outcome": "proven", "reason": None, "request_id": "req-1",
               "criterion": criterion, "verification_run_id": "run-1",
               "authority": {"kind": "system_llm_agent", "actor": "verifier"},
               "evidence": "Observed", "recorded_at": START}
    proof = {"state": "human_confirmed", "verdict": verdict,
             "operator_id": "operator", "confirmed_at": END}
    goals = {"version": 1, "updated_at": END, "goals": [goal],
             "pending_events": []}
    proofs = {"version": 1, "updated_at": END, "records": [
        {"goal_id": "g", "completion": proof, "submitted_evidence": [], "updated_at": END}]}
    links = {"version": 1, "last_updated": END, "links": [
        {"goal_id": "g", "task_ids": ["task-001", "shared"]},
        {"goal_id": "another", "task_ids": ["shared"]}]}
    write_json(root / "goals.json", goals)
    write_json(root / "goal_verifications.json", proofs)
    linkfile = root / "tasks" / "goal_task_links.json"
    write_json(linkfile, links)
    day = root / "costs" / "2026-12" / "02.jsonl"

    def run(*args, ok=True):
        result = subprocess.run([binary, "--json", "--base-path", str(base), *args],
                                cwd=base, text=True, capture_output=True)
        if ok:
            assert result.returncode == 0, result.stderr
            return json.loads(result.stdout)
        assert result.returncode != 0, result.stdout
        return result.stderr

    def report():
        return run("--goal", "g")

    def rows(*entries):
        day.parent.mkdir(parents=True, exist_ok=True)
        day.write_text("".join(json.dumps(row) + "\n" for row in entries), encoding="utf-8")

    def usage():
        return report()["current_linked_task_usage"]["settled_inferences"]

    empty = report()
    # No flag: the local workspace wins over a different, valid default.
    (root / "config").mkdir(exist_ok=True)
    with TemporaryDirectory() as tmp:
        xdg = Path(tmp)
        other = xdg / "other"
        (other / ".masc" / "config").mkdir(parents=True)
        (xdg / "masc").mkdir()
        (xdg / "masc" / "default-base-path").write_text(str(other.resolve()) + "\n", encoding="utf-8")
        implicit = subprocess.run([binary, "--json", "--goal", "g"], cwd=base,
                                  env=dict(os.environ, XDG_CONFIG_HOME=tmp),
                                  text=True, capture_output=True)
        assert implicit.returncode == 0, implicit.stderr
        assert json.loads(implicit.stdout)["verification_run_id"] == "run-1"
    assert empty["verification_run_id"] == "run-1"
    assert empty["creation_to_confirmation_seconds"] == 60
    assert empty["proven_at"] == START
    assert empty["creation_to_proof_seconds"] == 0
    assert empty["proof_to_confirmation_seconds"] == 60
    assert usage()["input_tokens_subtotal"] is None
    assert usage()["positive_ledger_cost_usd_subtotal"] is None
    rows(settled("zero", input_tokens=0, output_tokens=0, cost_usd=0))
    zero = usage()
    assert zero["input_tokens_subtotal"] == zero["output_tokens_subtotal"] == 0
    assert zero["positive_ledger_cost_usd_subtotal"] is None

    rows(settled("ok"), settled("ok", usage_projection="raw_observation", usage_scope="per_request"),
         settled("ok", usage_projection="resolved_attempt_delta", routing_run_id="attempt",
                 lane_attempt_index=0, runtime_id="fixture-runtime", reading_index=0,
                 timestamp=END),
         settled("conflict", "unrelated"), settled("conflict"),
         settled("shared", "shared"), settled("goalless", None),
         settled("manual", source="manual_cli", trace_id=None,
                 keeper_turn_id=None, agent_core_turn_ordinal=None),
         settled("late", timestamp="2026-12-02T12:01:01Z"),
         {"timestamp": "2026-12-02T11:59:59Z"},
         settled("missing", usage_missing=True, input_tokens=None, output_tokens=None, cost_usd=None),
         settled("bad", input_tokens=-1, cost_usd=0))
    observed = report()["current_linked_task_usage"]
    assert (observed["exclusive_task_ids"], observed["shared_task_ids_excluded"]) == (1, 1)
    assert observed["settled_inferences"] == {
        "unique_settled_readings": 4, "conflicting_inference_keys": 1,
        "task_ids_with_measured_tokens": 1, "readings_with_tokens": 2,
        "input_tokens_subtotal": 6, "output_tokens_subtotal": 4,
        "readings_with_positive_cost": 2, "positive_ledger_cost_usd_subtotal": 0.5,
    }
    rows(settled("padded", " task-001"))
    assert report()["current_linked_task_usage"]["status"] == "unavailable"
    day.write_text("broken\n", encoding="utf-8")
    assert report()["creation_to_confirmation_seconds"] == 60
    assert report()["current_linked_task_usage"]["status"] == "unavailable"
    rows(settled("healthy"))
    links["links"][0]["task_ids"] = [" task-001"]
    write_json(linkfile, links)
    assert report()["current_linked_task_usage"]["status"] == "unavailable"
    run("--goal", "g", "--period", "daily", ok=False)
    run("--log", "--goal", "g", ok=False)
    assert run("--period", "all", "--task", "task-001")["total_entries"] == 1

    goal["created_at"] = END
    verdict["recorded_at"] = END
    write_json(root / "goals.json", goals)
    write_json(root / "goal_verifications.json", proofs)
    same_instant = report()
    assert same_instant["creation_to_confirmation_seconds"] == 0
    assert same_instant["creation_to_proof_seconds"] == same_instant["proof_to_confirmation_seconds"] == 0
    goal["created_at"] = "2026-12-02T12:01:01Z"
    write_json(root / "goals.json", goals)
    reversed_start = report()
    assert reversed_start["creation_to_confirmation_seconds"] is None
    assert reversed_start["creation_to_proof_seconds"] is None
    assert reversed_start["proof_to_confirmation_seconds"] == 0
    goal["created_at"], proof["confirmed_at"] = START, START
    write_json(root / "goals.json", goals)
    write_json(root / "goal_verifications.json", proofs)
    reversed_end = report()
    assert reversed_end["creation_to_confirmation_seconds"] is None
    assert reversed_end["creation_to_proof_seconds"] == 60
    assert reversed_end["proof_to_confirmation_seconds"] is None
    goal["created_at"], goal["criterion_revision"] = START, "rev-2"
    write_json(root / "goals.json", goals)
    assert "current" in run("--goal", "g", ok=False)
    goal["phase"] = "executing"
    write_json(root / "goals.json", goals)
    assert "completed phase" in run("--goal", "g", ok=False)


if __name__ == "__main__":
    exe = Path(sys.argv[1]).resolve()
    with TemporaryDirectory() as directory:
        exercise(exe, Path(directory))
