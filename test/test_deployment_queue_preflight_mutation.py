"""Run real validate-stores binaries against the same queue fixtures.

The test-only counterpart is compiled from bin/deployment_preflight_helper.ml.
Its sole mutation omits Keeper_event_queue from validate_stores enumeration.
No command response is stubbed, and no production bypass is introduced.

The production binary also reports the blob sweep scope: an entry the scope
does not classify is named without refusing, and a scope it cannot read fails.
"""

import argparse
import difflib
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def generate(source_path, output_path, evidence_path):
    original = source_path.read_text()
    start_marker = "let validate_stores ~jobs base_path =\n"
    end_marker = "let validate_stores_cmd =\n"
    assert original.count(start_marker) == original.count(end_marker) == 1, (
        f"marker mismatch: start={original.count(start_marker)} "
        f"end={original.count(end_marker)}; "
        "bin/deployment_preflight_helper.ml changed shape, update the markers")
    start = original.index(start_marker)
    end = original.index(end_marker, start)
    body = original[start:end]
    anchor = "      D.Id.all\n"
    assert body.count(anchor) == 1, "expected exactly one validate_stores enumeration"
    replacement = (
        "      (List.filter (fun id -> id <> D.Id.Keeper_event_queue) D.Id.all)\n"
    )
    mutated = original[:start] + body.replace(anchor, replacement, 1) + original[end:]
    assert mutated.count(replacement) == 1
    assert mutated.replace(replacement, anchor, 1) == original
    difference = "".join(difflib.unified_diff(
        original.splitlines(keepends=True), mutated.splitlines(keepends=True),
        fromfile="bin/deployment_preflight_helper.ml",
        tofile="test/deployment_preflight_queue_omitted.ml"))
    output_path.write_text(mutated)
    evidence_path.write_text(json.dumps({
        "mutation": "omit only Keeper_event_queue from validate_stores",
        "source_sha256": sha256(original.encode()),
        "mutant_sha256": sha256(mutated.encode()),
        "diff": difference,
    }, indent=2) + "\n")


def invoke(executable, *arguments):
    result = subprocess.run([str(executable), *arguments],
                            text=True, capture_output=True, check=False)
    print(json.dumps({"executable": str(executable), "arguments": arguments,
                      "returncode": result.returncode,
                      "stdout": result.stdout, "stderr": result.stderr}), flush=True)
    return result


def require_queue_refusal(result, case_name):
    assert result.returncode == 124, f"{case_name}: expected queue refusal, got {result.returncode}"
    assert "keeper event queue rows=1 refused=1" in result.stdout.splitlines(), (
        f"{case_name}: failure did not come from the queue decoder")


def require_fixture_outcome(result, case_name, *, normal):
    # validate-stores reports all scans, but a failed scan takes precedence
    # over refused rows on stderr. Inspect both kinds of stdout report.
    reports = [line for line in result.stdout.splitlines() if line and not line[0].isspace()]
    refused = [line for line in reports if " refused=" in line and not line.endswith(" refused=0")]
    expected = ["keeper event queue rows=1 refused=1"] if normal else []
    assert refused == expected, f"{case_name}: unexpected row refusals {refused}"
    failures = [line for line in reports if " scan_failed=" in line]
    if failures:
        # The ledger independently reads the queue to bind schedule receipts.
        assert (len(failures) == 1 and failures[0].startswith("keeper reaction ledger scan_failed=fixture: ")
                and result.returncode == 124 and " ".join(result.stderr.split()).endswith(
                    "store scan failed: keeper reaction ledger")), (
            f"{case_name}: unexpected failed scans {failures}")
    else:
        assert result.returncode == (124 if normal else 0), f"{case_name}: unexpected exit {result.returncode}"


def require_tool_blob_scope_report(normal, root):
    # An earlier build left this lock; no scope entry names it any more.
    leftover = root / "leftover_scope_entry"
    (leftover / ".masc").mkdir(parents=True)
    (leftover / ".masc" / "goal-notification-delivery.lock").write_bytes(b"")
    result = invoke(normal, "validate-stores", "--base-path", str(leftover))
    assert result.returncode == 0, "an unclassified scope entry refused the deploy"
    assert "tool blob scope unclassified=1\n" in result.stdout
    assert "unclassified: " in result.stdout
    assert "goal-notification-delivery.lock" in result.stdout
    # A nested scope place the walk cannot open fails the scan.
    unreadable = root / "unreadable_scope_place"
    (unreadable / ".masc").mkdir(parents=True)
    (unreadable / ".masc" / "lane-addons").symlink_to("missing-place")
    result = invoke(normal, "validate-stores", "--base-path", str(unreadable))
    assert result.returncode > 0, "an unreadable scope place passed validate-stores"
    assert "tool blob scope scan_failed=" in result.stdout
    assert "store scan failed: tool blob scope" in " ".join(result.stderr.split())
    print("tool blob scope report: PASS", flush=True)


def run(normal, mutant, evidence_path, source_path, mutant_source_path):
    evidence = json.loads(evidence_path.read_text())
    assert evidence["source_sha256"] == sha256(source_path.read_bytes())
    assert evidence["mutant_sha256"] == sha256(mutant_source_path.read_bytes())
    print(json.dumps(evidence), flush=True)
    for executable in (normal, mutant):
        identity = invoke(executable, "build-commit")
        assert identity.returncode == 0 and identity.stdout.strip()
    names_result = invoke(normal, "durable-filenames")
    assert names_result.returncode == 0
    names = dict(line.split("=", 1) for line in names_result.stdout.splitlines())
    assert set(names) == {"snapshot", "wal"}
    assert all(name == Path(name).name for name in names.values())
    with tempfile.TemporaryDirectory(prefix="queue-preflight-mutation-") as temporary:
        root = Path(temporary).resolve()
        for case_name, filename, contents, refused, link_target_contents in (
            ("absent_queue", None, None, False, None),
            ("empty_wal", names["wal"], b"", False, None),
            ("malformed_current_queue", names["snapshot"], b"{not-json\n", True, None),
            ("malformed_wal_without_snapshot", names["wal"], b"{not-json\n", True, None),
            ("dangling_snapshot", names["snapshot"], None, True, None),
            ("dangling_wal_without_snapshot", names["wal"], None, True, None),
            ("linked_empty_wal_without_snapshot", names["wal"], None, True, b""),
        ):
            base = root / case_name
            keeper = base / ".masc" / "keepers" / "fixture"
            keeper.mkdir(parents=True)
            path = keeper / filename if filename else None
            if path is not None:
                if contents is None:
                    if link_target_contents is not None:
                        (keeper / "missing-queue-target").write_bytes(link_target_contents)
                    path.symlink_to("missing-queue-target")
                else:
                    path.write_bytes(contents)
            for label, executable in (("normal", normal), ("queue_omitted", mutant)):
                result = invoke(executable, "validate-stores", "--base-path", str(base))
                if path is not None and contents is None:
                    assert path.is_symlink(), f"{case_name}: {label} removed the queue link"
                    assert os.readlink(path) == "missing-queue-target"
                    if link_target_contents is None:
                        assert not path.exists(), f"{case_name}: {label} created the missing target"
                    else:
                        assert path.read_bytes() == link_target_contents, (
                            f"{case_name}: {label} changed the link target")
                    print(json.dumps({"case": case_name, "variant": label,
                                      "link_target": os.readlink(path)}), flush=True)
                elif path is not None:
                    assert path.read_bytes() == contents, f"{case_name}: {label} changed queue bytes"
                    print(json.dumps({"case": case_name, "variant": label,
                                      "fixture_sha256": sha256(contents),
                                      "after_sha256": sha256(path.read_bytes())}), flush=True)
                if not refused:
                    assert result.returncode == 0, f"{case_name}: {label} rejected the positive control"
                    print(f"POSITIVE CONTROL: {case_name} {label} accepted", flush=True)
                elif label == "normal":
                    require_fixture_outcome(result, case_name, normal=True)
                    require_queue_refusal(result, case_name)
                    print(f"NORMAL: {case_name} rejected by queue decoder", flush=True)
                else:
                    require_fixture_outcome(result, case_name, normal=False)
                    assert "keeper event queue " not in result.stdout
                    try:
                        require_queue_refusal(result, case_name)
                    except AssertionError as failure:
                        print(f"MUTATION DETECTED: {failure}", flush=True)
                    else:
                        raise AssertionError(f"{case_name}: omission survived the refusal assertion")
        require_tool_blob_scope_report(normal, root)
    print("queue preflight mutation control: PASS", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--generate", action="store_true")
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--mutant-source", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--normal", type=Path)
    parser.add_argument("--mutant", type=Path)
    args = parser.parse_args()
    if args.generate:
        generate(args.source, args.mutant_source, args.evidence)
    else:
        assert args.normal is not None and args.mutant is not None
        run(args.normal.resolve(), args.mutant.resolve(), args.evidence,
            args.source, args.mutant_source)
