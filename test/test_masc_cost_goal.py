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
    assert zero["cost_usd_subtotal"] is None
    rows(settled("free", cost_usd=0, cost_usd_source="reported_zero",
                 cost_status_reason="agent_core_reported_cost"),
         settled("contradiction", cost_usd=12, cost_usd_source="computed",
                 cost_status_reason="agent_core_cost_unreported"))
    free = usage()
    assert free["cost_usd_subtotal"] == 0 and free["readings_with_reported_cost"] == 1
    assert free["positive_ledger_cost_usd_subtotal"] is None
    general = run("--period", "all", "--task", "task-001")
    assert general["total_cost_usd_known"] == 0 and general["missing_cost_entries"] == 1
    assert general["cost_complete"] is False and general["tokens_complete"] is True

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
        "readings_with_reported_cost": 2, "cost_usd_subtotal": 0.5,
    }
    rows(settled("cross"), settled("cross", "outside", agent="different"),
         settled("good", cost_usd=0.125), settled("raw", usage_projection="raw_observation",
                 usage_scope="per_request", cost_usd=10))
    for scope in [("--agent", "worker"), ("--task", "task-001")]:
        general = run("--period", "all", *scope)
        assert general["total_entries"] == 1 and general["conflicting_inference_keys"] == 1
        assert general["total_cost_usd_known"] == 0.125 and not general["cost_complete"]
        assert general["total_tokens_known"] == 5 and not general["tokens_complete"]
    rows(settled("charge", input_tokens=-1, usage_trust="untrusted", cost_usd=3),
         settled("no-usage", usage_missing=True, input_tokens=None, output_tokens=None, cost_usd=None))
    gaps = run("--period", "all")
    assert gaps["total_tokens_known"] is None and gaps["total_cost_usd_known"] == 3
    assert gaps["incomplete_token_entries"] == 2 and gaps["usage_missing_entries"] == 1
    assert gaps["by_agent"][0]["cost_usd_known"] == 3
    assert gaps["by_agent"][0]["tokens_known"] is None
    rows(settled("untrusted", usage_trust="untrusted", cost_usd=0.5),
         settled("anomaly", usage_anomaly=True, cost_usd=0.25),
         settled("uncertain-free", usage_trust="untrusted", input_tokens=0,
                 output_tokens=0, cost_usd=0, cost_status_reason="no_billable_tokens"))
    trust = usage()
    assert trust["readings_with_tokens"] == 0 and trust["input_tokens_subtotal"] is None
    assert trust["readings_with_reported_cost"] == 2 and trust["cost_usd_subtotal"] == 0.75
    trust_report = run("--period", "all")
    assert trust_report["total_tokens_known"] is None
    assert trust_report["total_cost_usd_known"] == 0.75 and not trust_report["cost_complete"]
    rows(settled("first", cost_usd=1e308), settled("second", cost_usd=1e308))
    run("--period", "all", ok=False)
    rows(settled("big", input_tokens=(1 << 62) - 1, output_tokens=1))
    run("--period", "all", ok=False)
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

    rows(settled("historical", "legacy", source="manual_cli", trace_id=None,
                 keeper_turn_id=None, agent_core_turn_ordinal=None,
                 input_tokens=0, output_tokens=0, cost_usd=0))
    old = run("--period", "all", "--task", "legacy")
    assert old["total_cost_usd_known"] is None and old["total_tokens_known"] is None
    unknown = run("--period", "all", "--agent", "unobserved")
    assert unknown["total_entries"] == 0 and unknown["total_cost_usd_known"] is None
    assert not unknown["tokens_complete"] and not unknown["cost_complete"]

    log = ("--log", "--agent", "manual", "--model", "fixture")
    run("--period", "not-a-window", ok=False)
    run(*log, ok=False)
    run(*log, "4", "--cost", "1", ok=False)
    run(*log, "--period", "all", "--tokens", "4", ok=False)
    run("--report", *log, "--tokens", "4", ok=False)
    run(*log, "--cost", "nan", ok=False)
    run(*log, "--tokens", "-1", ok=False)
    unpriced = run(*log, "--task", "omitted", "--tokens", "8")
    assert unpriced["logged"] and unpriced["cost_usd"] is None
    assert unpriced["input_tokens"] == 8 and unpriced["output_tokens"] is None
    receipt = run(*log, "--task", "explicit", "--cost", "0", "--input-tokens", "0",
                  "--output-tokens", "0")
    assert receipt["cost_usd"] == receipt["input_tokens"] == receipt["output_tokens"] == 0
    explicit = run("--period", "all", "--task", "explicit")
    assert explicit["total_cost_usd_known"] == 0 and explicit["cost_complete"]
    assert explicit["total_tokens_known"] == 0 and explicit["tokens_complete"]
    omitted = run("--period", "all", "--task", "omitted")
    assert omitted["total_cost_usd_known"] is None and not omitted["cost_complete"]
    assert omitted["total_tokens_known"] == 8 and not omitted["tokens_complete"]
    manual = run("--agent", "manual", "--period", "monthly")
    assert abs(manual["until_unix"] - manual["since_unix"] - 30 * 86400) < 0.001
    assert manual["total_entries"] == 2 and manual["missing_cost_entries"] == 1
    assert manual["total_cost_usd_known"] == 0 and not manual["cost_complete"]
    assert manual["by_agent"][0]["incomplete_token_entries"] == 1


if __name__ == "__main__":
    exe = Path(sys.argv[1]).resolve()
    with TemporaryDirectory() as directory:
        exercise(exe, Path(directory))
