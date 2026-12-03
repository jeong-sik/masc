"""Observe the worker's requested post-edit check independently of the grader."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shlex
import tempfile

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
        if row["seq"] != seq or row["session_id"] != session or row["worker_run_id"] != worker:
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
    with tempfile.TemporaryDirectory(prefix="masc-worker-check-") as temporary:
        observation = {}
        sandbox.copy_tree(workspace, Path(temporary) / "workspace", observation=observation)
    again, latest, active = trace_stream(traces)
    if (active is None and latest and latest[-1][1]["seq"] == seq
            and again[0] == rows[0] and again[-1]["record_type"] != "run_finished"):
        receipt.parent.mkdir(exist_ok=True)
        sandbox.write_receipt(receipt, {"operation_id": operation, "worker_run_id": rows[0]["worker_run_id"],
                                       "session_id": rows[0]["session_id"], "last_tool_seq": seq,
                                       "version": sandbox.workspace_version(observation)})


def simple_argv(args):
    if args.get("run_in_background") is True:
        return None
    if "argv" in args and "command" not in args:
        value = args["argv"]
        return value if isinstance(value, list) and all(isinstance(x, str) for x in value) else None
    value = args.get("command")
    if not isinstance(value, str) or "argv" in args:
        return None
    # Accept literal shell words. Expansion, redirection and compound commands
    # can still run a check, but their process status cannot identify its result.
    if any(char in value for char in ";|&<>$`*?[]{}()\\\n\r#~"):
        return None
    try:
        return shlex.split(value)
    except ValueError:
        return None


def command_kind(args, declared):
    words = simple_argv(args)
    if not words:
        return "unknown"
    program, file = declared
    if (len(words) == 2 and words[0] in (program, "/bin/" + program, "/usr/bin/" + program)
            and words[1] in (file, "./" + file)):
        return "check"
    # These direct builtin/system commands do not invoke another program.
    if words[0] in ("pwd", "/bin/pwd", "true", "/bin/true", "echo", "/bin/echo"):
        return "other"
    if words[0] in ("ls", "/bin/ls") and all(x in ("-l", "-a", "-la", "-al", ".") for x in words[1:]):
        return "other"
    return "unknown"


def exit_at_workspace(row, keeper):
    if row.get("tool_error") is not False:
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
            or body.get("ok") is not (code == 0)):
        return None
    return code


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
    if (active is not None or rows[-1]["record_type"] != "run_finished"
            or operation["operation_id"] != admission["operation_id"]
            or operation["outcome_ref"] != rows[0]["session_id"] + "#1"
            or not isinstance(rows[0].get("prompt"), str)
            or not rows[0]["prompt"].startswith(case["prompt"])
            or keeper != "coding-eval-" + run.name or traces.parent.name != keeper):
        raise ValueError("trace does not prove the complete admitted operation")
    decision = {"state": "not_run"}
    for index, (start, finish) in enumerate(calls):
        tool = start["tool_name"]
        if tool in ("Read", "keeper_tool_search", "keeper_memory_search", "keeper_memory_write"):
            continue
        if tool in ("Edit", "Write"):
            # Any later observed edit invalidates a previous result. A refusal
            # or opaque result does not establish whether that edit took effect.
            if finish.get("tool_error") is False:
                decision = {"state": "not_run"} if decision["state"] != "unreported" else decision
            continue
        if tool != "Execute":
            decision = {"state": "unreported"}
            continue
        kind = command_kind(start["tool_input"], cmd)
        if kind == "other":
            continue
        if kind != "check" or index == 0:
            decision = {"state": "unreported"}
            continue
        code = exit_at_workspace(finish, keeper)
        previous = calls[index - 1][1]["seq"]
        receipt = witness_file(run, operation["operation_id"], rows[0], previous)
        if code is None or not receipt.is_file():
            decision = {"state": "unreported"}
            continue
        captured = read(receipt)
        grade = read(run / "verify-receipt.json")
        candidate = grade["inputs"].get("worker_workspace", {})
        if (captured.get("operation_id") != operation["operation_id"] or captured.get("session_id") != rows[0]["session_id"]
                or captured.get("worker_run_id") != rows[0]["worker_run_id"] or captured.get("last_tool_seq") != previous
                or not isinstance(captured.get("version"), str) or captured["version"] != candidate.get("version")
                or candidate.get("protected_unchanged") is not True or candidate.get("changed") is not True):
            decision = {"state": "unreported"}
            continue
        decision = {"state": "ran", "exit_code": code, "tool_use_id": start["tool_use_id"],
                    "workspace_version": captured["version"]}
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
