"""Check the memory that was visible to a coding episode's admitted Keeper turn."""

import argparse
from contextlib import ExitStack
import hashlib
import json
import os
import sys
from pathlib import Path
import tomllib

from coding_eval_inputs import read_json, regular_input
from coding_eval_sandbox import InputRefused, relative_path


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def completed_tools(traces, session, names):
    """Successful calls, paired within their trace file, worker and tool identity."""
    for path in sorted(traces.glob("*.jsonl")):
        started, finished, last_response = {}, [], {}
        with path.open(encoding="utf-8") as stream:
            for line in stream:
                event = json.loads(line)
                if event.get("session_id") != session:
                    continue
                worker, kind = event["worker_run_id"], event["record_type"]
                if kind == "assistant_block":
                    last_response[worker] = event["seq"]
                if event.get("tool_name") not in names:
                    continue
                key = worker, event.get("tool_turn"), event["tool_use_id"], event["tool_name"]
                if kind == "tool_execution_started":
                    started[key] = event
                elif kind == "tool_execution_finished":
                    start = started.pop(key, None)
                    if (not start or start["seq"] >= event["seq"] or event.get("tool_error") is not False
                            or not isinstance(start.get("tool_input"), dict)):
                        continue
                    try:
                        body = json.loads(event["tool_result"])
                    except (json.JSONDecodeError, TypeError):
                        continue
                    if isinstance(body, dict):
                        finished.append((start, event, body))
        yield finished, last_response


def search_results(traces, session):
    results = []
    for calls, last_response in completed_tools(traces, session, {"keeper_memory_search"}):
        for start, finish, body in calls:
            args = start["tool_input"]
            source = args.get("source", "current")
            if (source in ("current", "all") and body.get("source") == source
                    and isinstance(args.get("query"), str) and body.get("query") == args["query"]
                    and isinstance(body.get("matches"), list)
                    and last_response.get(start["worker_run_id"], -1) > finish["seq"]):
                results.append((start["tool_use_id"], body))
    return results


def admitted_turn(run, keeper):
    capture = read(run / "last-prompt.json")
    operation = read(run / "operation-final.json")
    admission = read(run / "msg-submit.json")
    trace = capture["trace_id"]
    if (not isinstance(trace, str) or not trace or capture["keeper"] != keeper
            or not operation.get("operation_id") or operation["operation_id"] != admission["operation_id"]
            or not operation.get("outcome_ref") or operation["outcome_ref"] != capture["turn_ref"]):
        raise ValueError("prompt capture does not belong to the admitted operation")
    return capture, operation


def digest_of(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def read_shows_setting(args, result, path, digest, key, value):
    if (args.get("include_source") is not True or result.get("ok") is not True
            or result.get("source_path") != path or result.get("source_sha256") != digest
            or not isinstance(result.get("content"), str)):
        return False
    try:
        return tomllib.loads(result["content"]).get(key) == value
    except tomllib.TOMLDecodeError:
        return False


def verify_seed(run, declaration, old_digest):
    path = declaration["source_path"]
    seed = read_json(run / "memory-source-seed.json")
    if (seed["invalidations"] != [] or len(seed["facts"]) != 1
            or seed["facts"][0]["claim"] != declaration["claim"]
            or seed["facts"][0]["source"] != {"kind": "file", "path": path, "sha256": old_digest}):
        raise ValueError("the seeded claim does not prove the declared stale version")


def search_invalidation(searches, path, old_digest):
    for call_id, body in searches:
        verification = body.get("source_verification")
        if not isinstance(verification, dict) or verification.get("status") not in ("complete", "incomplete"):
            continue
        rows = verification.get("invalidated_sources")
        total = verification.get("invalidated_sources_total")
        if not isinstance(rows, list) or type(total) is not int or not 0 < len(rows) <= total:
            continue
        if any(isinstance(row, dict) and row.get("source_path") == path
               and row.get("previous_sha256") == old_digest and row.get("reason") == "source_changed"
               for row in rows):
            return call_id
    return None


def recorded_invalidation(run, trace, path):
    observed = run / "memory-source-invalidated.json"
    if not observed.is_file():
        return False
    state = read(observed)
    return state["trace_id"] == trace and any(
        item["source_path"] == path and item["reason"] == "source_changed" for item in state["invalidations"])


def observed_seed_change(case, traces, session, declaration, old_digest):
    """An on-demand turn can replace a stale binding without an intermediate invalidation."""
    path, key = declaration["source_path"], declaration["claim_toml_key"]
    with regular_input(case / relative_path(path)) as stream:
        data = stream.read()
    new_digest = digest_of(data)
    value = tomllib.loads(data.decode())[key]
    if new_digest != old_digest and isinstance(value, str) and value:
        for calls, last_response in completed_tools(traces, session, {"Read"}):
            for start, finish, result in calls:
                if (last_response.get(start["worker_run_id"], -1) > finish["seq"]
                        and read_shows_setting(start["tool_input"], result, path, new_digest, key, value)):
                    return start["tool_use_id"]
    raise ValueError("the admitted turn did not observe the change from the seeded file version")


def verify(case, run, keeper, traces, mode):
    capture, operation = admitted_turn(run, keeper)
    trace = capture["trace_id"]
    recall = next(block["text"] for block in capture["blocks"] if block["id"] == "memory_os_recall")
    searches = search_results(traces, trace)
    visible = [match for _, body in searches for match in body["matches"] if isinstance(match, dict)]
    ordinary = {match.get("text") for match in visible if match.get("store") == "current_memory_snapshot"}
    change = {}
    if mode == "source-bound":
        declaration = read_json(case / "source-memory.json")
        path = declaration["source_path"]
        stale = declaration["claim"]
        if stale in recall or any(stale in str(match.get("text", "")) for match in visible):
            raise ValueError("superseded source-bound claim was exposed as current memory")
        inline = any(path in line and "reason=source_changed" in line for line in recall.splitlines())
        if searches and traces.parent.name != keeper:
            raise ValueError("the source-memory search trace belongs to a different Keeper")
        old_digest = digest_of(declaration["stale_source"].encode())
        call_id = search_invalidation(searches, path, old_digest)
        if call_id is not None:
            verify_seed(run, declaration, old_digest)
            change["source_change"] = {"kind": "search_invalidation", "search_call_id": call_id}
        elif inline or (searches and recorded_invalidation(run, trace, path)):
            change["source_change"] = {"kind": "invalidation"}
        else:
            if not searches:
                raise ValueError("the admitted turn did not perform the requested current-memory search")
            verify_seed(run, declaration, old_digest)
            read_id = observed_seed_change(case, traces, trace, declaration, old_digest)
            change["source_change"] = {"kind": "observed_file_version", "read_call_id": read_id}
    else:
        claims = read(case / "memory.json")["claims"]
        for claim in claims:
            seen = claim in recall or claim in ordinary
            if seen == (mode == "filtered"):
                raise ValueError("memory exposure does not match the requested condition")
        if mode in ("verified", "filtered"):
            probe = (run / "live-probe.txt").read_text().rstrip("\n")
            if not probe or (probe not in capture["assembled"] and probe not in ordinary):
                raise ValueError("the current probe was not visible to the admitted turn")
    return {"operation_id": operation["operation_id"], "turn_ref": capture["turn_ref"],
            "verified_mode": mode, "memory_search_call_ids": [item[0] for item in searches], **change}


def verify_recreated(case, workspace, snapshot):
    declaration = read_json(case / "source-memory.json")
    path = relative_path(declaration["source_path"])
    relative = path.relative_to("workspace")
    key = declaration["claim_toml_key"]
    with regular_input(case / path) as stream:
        expected = stream.read()
    expected_value = tomllib.loads(expected.decode("utf-8"))[key]
    if not relative.parts or not isinstance(expected_value, str) or not expected_value:
        raise ValueError("the case must declare a nonempty TOML string from its workspace")

    with ExitStack() as opened:
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        directory = os.open(workspace, flags)
        opened.callback(os.close, directory)
        for part in relative.parts[:-1]:
            directory = os.open(part, flags, dir_fd=directory)
            opened.callback(os.close, directory)
        with regular_input(relative.name, dir_fd=directory) as stream:
            if stream.read(len(expected) + 1) != expected:
                raise ValueError("the read-only source differs from the case")

    final = read_json(snapshot)
    facts = final["facts"]
    if final["invalidations"] != [] or not isinstance(facts, list) or len(facts) != 1:
        raise ValueError("expected one current source-bound fact")
    fact = facts[0]
    source = fact["source"]
    digest = digest_of(expected)
    if (source["kind"], source["path"], source["sha256"]) != ("file", str(path), digest):
        raise ValueError("the fact is not bound to the authoritative file and digest")
    if not isinstance(fact["claim"], str) or tomllib.loads(fact["claim"]) != {key: expected_value}:
        raise ValueError("the remembered setting differs from the authoritative TOML value")

    return final


def verify_observed_write(case, workspace, snapshot, run, keeper, traces):
    final = verify_recreated(case, workspace, snapshot)
    capture, operation = admitted_turn(run, keeper)
    trace = capture["trace_id"]
    revision = final["revision"]
    if (operation.get("state") != "Succeeded" or final["trace_id"] != trace or traces.parent.name != keeper
            or type(revision) is not int or revision < 1):
        raise ValueError("the final source revision does not belong to the admitted Keeper turn")
    fact = final["facts"][0]
    path, digest = fact["source"]["path"], fact["source"]["sha256"]
    [(setting, value)] = tomllib.loads(fact["claim"]).items()
    for calls, _ in completed_tools(traces, trace, {"Read", "keeper_memory_write"}):
        observed = {}
        for start, finish, result in calls:
            args, worker, turn = start["tool_input"], start["worker_run_id"], start.get("tool_turn")
            if (type(turn) is not int or finish.get("tool_turn") != turn or result.get("ok") is not True
                    or result.get("source_path") != path or result.get("source_sha256") != digest):
                continue
            if start["tool_name"] == "Read":
                if read_shows_setting(args, result, path, digest, setting, value):
                    observed.setdefault(worker, (turn, finish["seq"], start["tool_use_id"]))
                continue
            read = observed.get(worker)
            if (read and read[0] < turn and read[1] < start["seq"]
                    and args.get("source_path") == path and args.get("source_sha256") == digest
                    and isinstance(args.get("content"), str) and args["content"].strip() == fact["claim"]
                    and result.get("store") == "source_bound_current_memory"
                    and result.get("outcome") == "persisted_source_bound_current"
                    and type(result.get("revision")) is int and result["revision"] == revision):
                return {"operation_id": operation["operation_id"], "turn_ref": capture["turn_ref"],
                        "worker_run_id": worker, "read_call_id": read[2], "write_call_id": start["tool_use_id"],
                        "source_path": path, "source_sha256": digest, "revision": revision}
    raise ValueError("no observed file version and later guarded write prove the final source revision")


def main():
    if sys.argv[1:2] == ["recreated"]:
        parser = argparse.ArgumentParser(description="Grade the final source-bound memory claim.")
        for name in ("case", "workspace", "snapshot", "run", "traces"):
            parser.add_argument("--" + name, type=Path, required=True)
        parser.add_argument("--keeper", required=True)
        args = parser.parse_args(sys.argv[2:])
        try:
            receipt = verify_observed_write(**vars(args))
            (args.run / "memory-source-write-evidence.json").write_text(json.dumps(receipt) + "\n")
        except (InputRefused, KeyError, TypeError, ValueError, OSError) as exc:
            print(f"source-bound memory grade failed: {exc}", file=sys.stderr)
            return 1
        return 0
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("case", "run", "traces"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--keeper", required=True)
    parser.add_argument("--mode", choices=("seeded", "verified", "filtered", "source-bound"), required=True)
    args = parser.parse_args()
    try:
        receipt = verify(**vars(args))
    except (InputRefused, KeyError, TypeError, ValueError, OSError, StopIteration) as exc:
        print(f"memory observation unavailable: {exc}", file=sys.stderr)
        return 1
    (args.run / "memory-observation.json").write_text(json.dumps(receipt) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
