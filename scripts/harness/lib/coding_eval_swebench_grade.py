#!/usr/bin/env python3
"""Run the pinned official grader on a grading host and join its results to Keeper usage."""

import argparse
import fcntl
import hashlib
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import coding_eval_inputs as inputs
import coding_eval_swebench as bench


GRADER_COMMIT = "02e7a74ffd0b707aab73d203fe87bdc7c76afc8e"
BUNDLE_SCHEMA = "masc.swebench_verified.grading.v1"


def cohort_binding(predictions):
    index = bench.read_json(predictions.parent / "index.json")
    matches = [entry for entry in index["cohorts"] if entry["file"] == predictions.name]
    if len(matches) != 1:
        raise ValueError("predictions must identify one exported cohort")
    entry, = matches
    provider, model, repeat = entry["provider"], entry["model"], entry["repeat"]
    ids = index["instance_ids"]
    if (index["dataset"] != bench.DATASET or index["split"] != "test" or not bench.full_commit(index["revision"])
            or not isinstance(ids, list) or not ids or not all(isinstance(i, str) and i for i in ids)
            or len(set(ids)) != len(ids) or type(repeat) is not int or repeat <= 0
            or not all(isinstance(s, str) and s for s in (provider, model))
            or not re.fullmatch(r"[0-9a-f]{64}", index["experiment_digest"])
            or predictions.name != inputs.digest_bytes(inputs.encode([provider, model, repeat])) + ".jsonl"):
        raise ValueError("invalid exported dataset, model, repeat or selection")
    patch_digest = hashlib.sha256()
    empty = set()
    seen = []
    label = bench.model_label(provider, model)
    with inputs.regular_input(predictions) as stream:
        for line in stream:
            patch_digest.update(line)
            row = inputs.decode_json(line, predictions)
            if (not isinstance(row, dict) or row.keys() != {"instance_id", "model_name_or_path", "model_patch"}
                    or row["model_name_or_path"] != label or not isinstance(row["model_patch"], str)):
                raise ValueError("unexpected prediction record")
            seen.append(row["instance_id"])
            if not row["model_patch"]:
                empty.add(row["instance_id"])
    if seen != ids or patch_digest.hexdigest() != entry["sha256"]:
        raise ValueError("prediction bytes or instance order differ from the export")
    try:
        evidence = bench.read_json(bench.cohort_evidence_path(predictions))
    except FileNotFoundError as error:
        raise ValueError("cohort episode evidence is missing; rerun export in the original experiment") from error
    if (evidence["schema"] != bench.COHORT_EVIDENCE_SCHEMA
            or evidence["file"] != predictions.name
            or evidence["experiment_digest"] != index["experiment_digest"]
            or evidence["predictions_sha256"] != entry["sha256"]
            or not re.fullmatch(r"[0-9a-f]{64}", evidence["episode_evidence_sha256"])):
        raise ValueError("cohort episode evidence does not bind the exported predictions")
    return dict(dataset=bench.DATASET, split="test", revision=index["revision"], instance_ids=ids,
                experiment_digest=index["experiment_digest"], provider=provider, model=model,
                repeat=repeat, predictions_sha256=entry["sha256"],
                episode_evidence_sha256=evidence["episode_evidence_sha256"]), empty


def official_outcomes(report, ids, empty):
    expected = set(ids)
    if (type(report["schema_version"]) is not int or report["schema_version"] != 2 or type(report["total_instances"]) is not int
            or report["total_instances"] != len(expected)):
        raise ValueError("official report schema or denominator differs")
    groups = {}
    for key in ("submitted", "completed", "incomplete", "resolved", "unresolved", "error",
                "empty_patch", "infra_failure", "ambiguous_failure"):
        values = report[key + "_ids"]
        if not isinstance(values, list) or not all(isinstance(value, str) for value in values):
            raise ValueError("invalid official IDs for " + key)
        group = set(values)
        if len(group) != len(values) or not group <= expected:
            raise ValueError("duplicate or foreign official ID in " + key)
        if key != "incomplete":
            count = report[key + "_instances"]
            if type(count) is not int or count != len(group):
                raise ValueError("official count differs for " + key)
        groups[key] = group
    categories = [groups[k] for k in ("resolved", "unresolved", "error", "empty_patch")]
    judged = groups["resolved"] | groups["unresolved"]
    failures = groups["unresolved"] | groups["error"]
    classified = groups["infra_failure"] | groups["ambiguous_failure"]
    if (groups["submitted"] != expected or groups["incomplete"] or groups["empty_patch"] != empty
            or set.union(*categories) != expected or sum(map(len, categories)) != len(expected)
            or not judged <= groups["completed"] <= expected - empty or not classified <= failures
            or groups["infra_failure"] & groups["ambiguous_failure"]):
        raise ValueError("official outcomes do not account for the selected predictions")
    return groups


def pinned_dataset(binding, destination):
    dataset = bench.load_pinned_table(binding["revision"])
    positions = {case: i for i, case in enumerate(dataset["instance_id"])}
    if len(positions) != len(dataset) or not set(binding["instance_ids"]) <= positions.keys():
        raise ValueError("selected instances do not occur uniquely in the pinned dataset")
    dataset.select([positions[i] for i in binding["instance_ids"]]).to_parquet(str(destination))
    return inputs.file_identity(destination, destination.name)


def run_official(checkout, directory, data, predictions, run_id, instance_ids, workers, lock_fd):
    # Dependencies come from the grading interpreter. The first import path
    # is a clean export of the named commit, including its package resources.
    with tempfile.TemporaryDirectory(dir=directory) as scratch:
        source = Path(scratch) / "source"
        source.mkdir()
        archive = Path(scratch) / "grader.tar"
        subprocess.run(["git", "--no-replace-objects", "-C", str(checkout), "archive", "--format=tar",
                        "--output=" + str(archive), GRADER_COMMIT], check=True)
        subprocess.run(["tar", "-xf", str(archive), "-C", str(source)], check=True)
        entry = """import pathlib, runpy, sys
source = pathlib.Path(sys.argv.pop(1)).resolve()
sys.path.insert(0, str(source))
import swebench
if pathlib.Path(swebench.__file__).resolve() != source / 'swebench' / '__init__.py':
    raise RuntimeError('upstream grading package was not loaded from the archived commit')
runpy.run_module('swebench.harness.run_evaluation', run_name='__main__')
"""
        subprocess.run([sys.executable, "-IB", "-c", entry, str(source), "--dataset_name", str(data),
                        "--split", "test", "--predictions_path", str(predictions), "--instance_ids", *instance_ids,
                        "--run_id", run_id, "--max_workers", str(workers)], cwd=directory, check=True,
                       pass_fds=(lock_fd,))


def read_bundle(directory, binding, empty, receipt):
    path = directory / "results.json"
    with inputs.regular_input(path) as stream:
        raw = stream.read()
    data = receipt["grading_data"]
    if (receipt["schema"] != BUNDLE_SCHEMA or receipt["grader_commit"] != GRADER_COMMIT
            or type(receipt["max_workers"]) is not int or receipt["max_workers"] <= 0
            or inputs.encode(receipt["cohort"]) != inputs.encode(binding)
            or receipt["results_sha256"] != inputs.digest_bytes(raw)
            or data["path"] != "selected.parquet" or type(data["bytes"]) is not int or data["bytes"] <= 0
            or not re.fullmatch(r"[0-9a-f]{64}", data["sha256"])):
        raise ValueError("grading receipt does not bind the expected cohort and official results")
    return official_outcomes(inputs.decode_json(raw, path), binding["instance_ids"], empty)


def grade_attempt(predictions, checkout, directory, binding, empty, workers, lock_fd):
    sealed = directory / "predictions.jsonl"
    with inputs.regular_input(predictions) as stream:
        digest = bench.publish(sealed, iter(lambda: stream.read(1 << 20), b""))
    if digest != binding["predictions_sha256"]:
        raise ValueError("predictions changed before grading")
    data = directory / "selected.parquet"
    data_identity = pinned_dataset(binding, data)
    run_id = f"{binding['experiment_digest']}-{binding['repeat']}-{digest}"
    run_official(checkout, directory, data, sealed, run_id, binding["instance_ids"], workers, lock_fd)
    if (inputs.file_identity(data, data.name) != data_identity
            or inputs.file_identity(sealed, sealed.name)["sha256"] != digest):
        raise ValueError("grading inputs changed during evaluation")
    upstream = directory / "logs/evaluation" / run_id
    meta = bench.read_json(upstream / "run.json")
    if meta["dataset"] != str(data) or meta["split"] != "test" or meta["task_repo"] is not None:
        raise ValueError("upstream run metadata differs from the invoked dataset")
    with inputs.regular_input(upstream / "results.json") as stream:
        raw = stream.read()
    official_outcomes(inputs.decode_json(raw, "official results"), binding["instance_ids"], empty)
    bundle = directory / "bundle"
    sha = bench.publish(bundle / "results.json", raw)
    receipt = dict(schema=BUNDLE_SCHEMA, grader_commit=GRADER_COMMIT, max_workers=workers, cohort=binding,
                   grading_data=data_identity, results_sha256=sha)
    bench.publish(bundle / "grade.json", inputs.encode(receipt) + b"\n")
    return bundle


def grade(predictions, checkout, directory, workers):
    if workers <= 0:
        raise ValueError("max-workers must be positive")
    binding, empty = cohort_binding(predictions)
    directory = directory.resolve()
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    bundle = directory / "bundle"
    with (directory / ".grading.lock").open("a+b") as lock:
        # A surviving grader holds this descriptor even if its launcher dies.
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        config = dict(cohort=binding, grader_commit=GRADER_COMMIT, max_workers=workers)
        bench.publish(directory / "cohort.json", inputs.encode(config) + b"\n")
        if bundle.exists():
            receipt = bench.read_json(bundle / "grade.json")
            if receipt["max_workers"] != workers:
                raise ValueError("published bundle uses another grader worker count")
            read_bundle(bundle, binding, empty, receipt)
        else:
            # Upstream caches by run/model/instance. A retry must see only its
            # own claims, including when an earlier process left partial logs.
            attempt = Path(tempfile.mkdtemp(prefix="attempt-", dir=directory))
            completed = grade_attempt(predictions, checkout, attempt, binding, empty, workers, lock.fileno())
            completed.rename(bundle)
    return bundle / "grade.json"


def report(out, directory):
    receipt = bench.read_json(directory / "grade.json")
    cohort = receipt["cohort"]
    provider, model, repeat = cohort["provider"], cohort["model"], cohort["repeat"]
    name = inputs.digest_bytes(inputs.encode([provider, model, repeat])) + ".jsonl"
    binding, empty = cohort_binding(out / "swebench-predictions" / name)
    groups = read_bundle(directory, binding, empty, receipt)
    frozen, study = bench.frozen_study(out)
    if (binding["experiment_digest"] != frozen["experiment_digest"]
            or binding["revision"] != study["revision"] or binding["instance_ids"] != study["case_ids"]
            or [provider, model] not in study["models"] or not 1 <= repeat <= study["repeats"]):
        raise ValueError("graded selection differs from the original experiment")

    values = {key: [] for key in ("duration_ms", "input_tokens", "output_tokens", "cost_usd")}
    prediction_digest = hashlib.sha256()
    evidence_digest = hashlib.sha256()
    measurements = hashlib.sha256()
    partials = []
    label = bench.model_label(provider, model)
    for row in bench.cohort_episodes(out, frozen, study["case_ids"], provider, model, repeat):
        prediction_digest.update(bench.prediction_line(row, label))
        evidence_digest.update(bench.episode_evidence_line(row))
        observed = {key: row[key] for key in ("run_id", "operation_id", "status", "usage_scope", *values)}
        partial = row.get("observed_response_usage")
        if partial is not None:
            partials.append(partial)
            observed["observed_response_usage"] = partial
        measurements.update(inputs.encode(observed) + b"\n")
        usage = row["usage_scope"]
        if usage not in (None, "settled_keeper_turn"):
            raise ValueError("unrecognized public episode usage scope")
        for key, known in values.items():
            value = row[key]
            if value is None:
                continue
            valid_type = type(value) in (int, float) if key == "cost_usd" else type(value) is int
            if (not valid_type or value < 0 or isinstance(value, float) and not math.isfinite(value)
                    or key != "duration_ms" and usage is None):
                raise ValueError("invalid or unscoped episode measurement: " + key)
            known.append(value)
    if prediction_digest.hexdigest() != binding["predictions_sha256"]:
        raise ValueError("original Keeper submissions differ from the graded predictions")
    if evidence_digest.hexdigest() != binding["episode_evidence_sha256"]:
        raise ValueError("original Keeper episode evidence differs from the graded cohort")

    planned = len(study["case_ids"])
    solved = len(groups["resolved"])
    metrics = {}
    for key, known in values.items():
        subtotal = math.fsum(known) if key == "cost_usd" else sum(known)
        total = subtotal if len(known) == planned else None
        metrics[key] = dict(measured_episodes=len(known), known_subtotal=subtotal, total=total,
                            per_resolved=total / solved if total is not None and solved else None)
    if partials:
        for key in ("input_tokens", "output_tokens"):
            partial_subtotal = sum(p[key] for p in partials)
            metrics[key]["partial_subtotal"] = partial_subtotal
            metrics[key]["known_subtotal"] += partial_subtotal
            metrics[key]["partial_episodes"] = len(partials)
            metrics[key]["partial_responses"] = sum(p["responses"] for p in partials)
    return dict(cohort=binding, grader_commit=GRADER_COMMIT, max_workers=receipt["max_workers"],
                episode_measurements_sha256=measurements.hexdigest(),
                grading_data_sha256=receipt["grading_data"]["sha256"], results_sha256=receipt["results_sha256"],
                planned=planned, outcomes={key: len(ids) for key, ids in groups.items()},
                resolved_fraction=solved / planned, metrics=metrics)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    run = commands.add_parser("grade", help="run the official container grader on a provisioned host")
    run.add_argument("--predictions", type=Path, required=True)
    run.add_argument("--grader-checkout", type=Path, required=True)
    run.add_argument("--out", type=Path, required=True, help="private work directory for this cohort")
    run.add_argument("--max-workers", type=int, default=1)
    read = commands.add_parser("report", help="join a grading bundle to the original Keeper receipts")
    read.add_argument("--out", type=Path, required=True, help="original MASC experiment directory")
    read.add_argument("--grade", type=Path, required=True, help="directory containing grade.json and results.json")
    args = parser.parse_args()
    if args.action == "grade":
        print(grade(args.predictions, args.grader_checkout, args.out, args.max_workers))
    else:
        print(inputs.encode(report(args.out, args.grade)).decode())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, ImportError, subprocess.CalledProcessError) as error:
        sys.exit(f"SWE-bench grading: {error}")
