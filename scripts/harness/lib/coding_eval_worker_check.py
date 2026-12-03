"""Observe the worker's requested post-edit check independently of the grader."""

import argparse
import hashlib
import json
import shlex
from pathlib import Path, PurePosixPath

import coding_eval_sandbox as sandbox


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def trace_stream(traces):
    paths = list(traces.glob("*.jsonl"))
    if len(paths) != 1:
        raise ValueError("expected a single worker trace")
    rows = [json.loads(line) for line in paths[0].read_text(encoding="utf-8").splitlines()]
    if not rows or rows[0]["record_type"] != "run_started":
        raise ValueError("missing worker start")
    session, worker = rows[0]["session_id"], rows[0]["worker_run_id"]
    calls = []
    active = None
    used = set()
    for seq, row in enumerate(rows, 1):
        if (row["trace_version"] != 4 or row["seq"] != seq or row["session_id"] != session
                or row["worker_run_id"] != worker or not session or not worker):
            raise ValueError("unsupported, incomplete or mixed worker trace")
        if ((row["record_type"] == "run_started" and seq != 1)
                or (row["record_type"] == "run_finished" and seq != len(rows))):
            raise ValueError("incomplete or mixed worker trace")
        if row["record_type"] == "tool_execution_started":
            if active is not None or row["tool_use_id"] in used:
                raise ValueError("overlapping or duplicate tool calls")
            active = row
            used.add(row["tool_use_id"])
        elif row["record_type"] == "tool_execution_finished":
            if (active is None or row["tool_use_id"] != active["tool_use_id"]
                    or row["tool_name"] != active["tool_name"]):
                raise ValueError("unpaired tool result")
            calls.append((active, row))
            active = None
    return rows, calls, active


def witness_file(run, operation, start, seq):
    key = json.dumps([operation, start["session_id"], start["worker_run_id"], seq])
    return run / "worker-workspaces" / (hashlib.sha256(key.encode()).hexdigest() + ".json")


def observe(workspace, traces, run):
    rows, calls, active = trace_stream(traces)
    if active is not None or not calls or rows[-1]["record_type"] == "run_finished":
        return
    operation = read(run / "msg-submit.json")["operation_id"]
    seq = calls[-1][1]["seq"]
    receipt = witness_file(run, operation, rows[0], seq)
    if receipt.is_file():
        return
    observation = {}
    sandbox.copy_tree(workspace, None, observation=observation)
    again, latest, active = trace_stream(traces)
    if (active is None and latest and latest[-1][1]["seq"] == seq
            and again[0] == rows[0] and again[-1]["record_type"] != "run_finished"):
        receipt.parent.mkdir(exist_ok=True)
        sandbox.write_receipt(receipt, {"operation_id": operation, "worker_run_id": rows[0]["worker_run_id"],
                                       "session_id": rows[0]["session_id"], "last_tool_seq": seq,
                                       "version": sandbox.workspace_version(observation)})


def is_declared_check(args, declared):
    """Only a direct invocation supplies the declared program's own exit."""
    if not isinstance(args, dict) or args.get("run_in_background", False) is not False:
        return False
    program, script = declared
    direct = [[exe, path] for exe in (program, "/bin/" + program, "/usr/bin/" + program)
              for path in (script, "./" + script)]
    if "argv" in args:
        return "command" not in args and args["argv"] in direct
    if args.get("shell") not in (None, "bash", "sh", "/bin/bash", "/bin/sh"):
        return False
    return args.get("command") in (shlex.join(words) for words in direct)


def exit_at_workspace(row, keeper):
    if type(row.get("tool_error")) is not bool:
        return None
    try:
        body = json.loads(row["tool_result"])
    except (TypeError, ValueError):
        return None
    if not isinstance(body, dict) or body.get("typed") is not True:
        return None
    loc, status = body.get("execution_location"), body.get("status")
    if not isinstance(loc, dict) or not isinstance(status, dict):
        return None
    root = loc.get("playground_root")
    if (not isinstance(root, str) or not PurePosixPath(root).is_absolute()
            or PurePosixPath(root).name != keeper or loc.get("scope") != "playground_subpath"
            or loc.get("relative_cwd") != "workspace" or loc.get("cwd") != root + "/workspace"):
        return None
    code = status.get("code")
    if (status.get("kind") != "exit" or type(code) is not int or not 0 <= code <= 255
            or body.get("ok") is not (code == 0) or (code == 0 and row["tool_error"])):
        return None
    return code


def check_receipt(run, operation_id, worker, witnesses, start, finish, keeper):
    code = exit_at_workspace(finish, keeper)
    if code is None or not witnesses:
        return {"state": "unreported"}
    candidate = read(run / "verify-receipt.json")["inputs"].get("worker_workspace", {})
    version = candidate.get("version")
    if (not isinstance(version, str) or candidate.get("protected_unchanged") is not True
            or candidate.get("changed") is not True):
        return {"state": "unreported"}
    for seq in reversed(witnesses):
        path = witness_file(run, operation_id, worker, seq)
        expected = {"operation_id": operation_id, "session_id": worker["session_id"],
                    "worker_run_id": worker["worker_run_id"], "last_tool_seq": seq, "version": version}
        if path.is_file() and read(path) == expected:
            return {"state": "ran", "exit_code": code, "tool_use_id": start["tool_use_id"],
                    "workspace_version": version}
    return {"state": "unreported"}


def classify(case, traces, run, keeper):
    cmd = case.get("worker_check")
    if cmd is None:
        return {"state": "not_required"}
    if (not isinstance(cmd, list) or len(cmd) != 2 or not all(isinstance(w, str) and w for w in cmd)
            or cmd[1] not in case.get("test_files", ["check.sh"])):
        raise ValueError("invalid case check declaration")
    operation = read(run / "operation-final.json")
    admission = read(run / "msg-submit.json")
    rows, calls, active = trace_stream(traces)
    capture_file = run / "worker-turn.json"
    capture = read(capture_file if capture_file.is_file() else run / "last-prompt.json")
    if (active is not None or rows[-1]["record_type"] != "run_finished"
            or not operation.get("operation_id") or operation["operation_id"] != admission["operation_id"]
            or not operation.get("outcome_ref") or capture["turn_ref"] != operation["outcome_ref"]
            or capture["trace_id"] != rows[0]["session_id"] or capture["keeper"] != keeper
            or keeper != "coding-eval-" + run.name or traces.parent.name != keeper):
        raise ValueError("trace does not prove the complete admitted operation")
    decision = {"state": "not_run"}
    witnesses = []
    for start, finish in calls:
        tool = start["tool_name"]
        if tool in ("Read", "keeper_tool_search", "keeper_memory_search", "keeper_memory_write"):
            witnesses.append(finish["seq"])
            continue
        if tool in ("Edit", "Write"):
            # A later edit can invalidate an earlier invocation. File tools
            # alone cannot run the worker's check.
            if decision["state"] != "not_run":
                decision = {"state": "unreported"}
        elif tool == "Execute" and is_declared_check(start["tool_input"], cmd):
            decision = check_receipt(run, operation["operation_id"], rows[0], witnesses, start, finish, keeper)
        else:
            # A command with its own shell logic or another effectful tool may
            # have run a check or changed the candidate. Its result is unknown.
            decision = {"state": "unreported"}
        witnesses = [finish["seq"]]
    return decision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("observe", "score"))
    for key in ("case", "workspace", "traces", "run"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--keeper", required=True)
    args = parser.parse_args()
    case = read(args.case / "case.json")
    if args.action == "observe":
        if "worker_check" in case:
            try:
                observe(args.workspace, args.traces, args.run)
            except (OSError, ValueError, KeyError, TypeError, sandbox.InputRefused):
                pass  # The next poll may have a complete, quiescent trace.
        return
    try:
        verdict = classify(case, args.traces, args.run, args.keeper)
    except (OSError, ValueError, KeyError, TypeError, sandbox.InputRefused) as exc:
        verdict = {"state": "unreported", "reason": str(exc)}
    print(json.dumps(verdict, separators=(",", ":")))


if __name__ == "__main__":
    main()
