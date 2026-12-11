#!/usr/bin/env python3
"""Prepare SWE-bench Verified issues and export Keeper submissions for its official grader."""

import argparse
from collections import Counter
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import quote, urlencode
from urllib.error import URLError
from urllib.request import urlopen

import coding_eval_inputs as inputs
import coding_eval_usage as usage


# The pinned grader (coding_eval_swebench_grade.GRADER_COMMIT) builds each test
# spec from the `image` column. This dataset carries it; the older
# princeton-nlp copy does not, and its rows fail the grader with KeyError.
DATASET = "SWE-bench/SWE-bench_Verified"
SCHEMA = "masc.swebench_verified.case.v1"
COHORT_EVIDENCE_SCHEMA = "masc.swebench_verified.cohort_evidence.v1"
WORKER_FIELDS = ("instance_id", "repo", "base_commit", "problem_statement")
RECEIPT_FIELDS = (
    "case_id", "run_index", "run_id", "operation_id", "provider", "model",
    "experiment_digest", "memory_mode", "status", "duration_ms", "started_at", "recorded_at",
    "tool_calls", "input_tokens", "output_tokens", "usage_scope", "cost_usd", "error",
)


def full_commit(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value) is not None


def publish(path, data):
    """Publish bytes or a stream of byte chunks once and return its SHA-256."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent) as tmp:
        digest = hashlib.sha256()
        blocks = (data,) if isinstance(data, bytes) else data
        for block in blocks:
            tmp.write(block)
            digest.update(block)
        tmp.flush()
        os.fsync(tmp.fileno())
        try:
            os.link(tmp.name, path)
        except FileExistsError:
            if inputs.file_identity(path, path.name)["sha256"] != digest.hexdigest():
                raise ValueError(f"existing artifact differs: {path}")
        return digest.hexdigest()


def read_json(path):
    with inputs.regular_input(path) as stream:
        return inputs.decode_json(stream.read(), path)


def checked_case(case):
    fields = {"schema", "dataset", "revision", "split", "row_index", "dataset_rows", "timeout_sec", *WORKER_FIELDS}
    if (not isinstance(case, dict) or case.keys() != fields
            or case["schema"] != SCHEMA or case["dataset"] != DATASET or case["split"] != "test"
            or not full_commit(case["revision"]) or not full_commit(case["base_commit"])):
        raise ValueError("invalid SWE-bench case or revision")
    repo = case["repo"]
    if not isinstance(repo, str) or not re.fullmatch(r"[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError("expected a GitHub owner/repository")
    if repo.split("/")[1] in (".", ".."):
        raise ValueError("invalid repository name")
    prefix = repo.replace("/", "__") + "-"
    if not isinstance(case["instance_id"], str) or not re.fullmatch(re.escape(prefix) + r"[0-9]+", case["instance_id"]):
        raise ValueError("SWE-bench instance ID does not match its repository")
    if (type(case["row_index"]) is not int or type(case["dataset_rows"]) is not int
            or not 0 <= case["row_index"] < case["dataset_rows"]
            or type(case["timeout_sec"]) is not int or case["timeout_sec"] <= 0
            or not isinstance(case["problem_statement"], str) or not case["problem_statement"].strip()
            or "\x00" in case["problem_statement"]):
        raise ValueError("invalid issue, row position or episode duration")
    return case


def viewer_rows(revision, offset, length):
    query = urlencode(dict(dataset=DATASET, config="default", split="test", revision=revision,
                           offset=offset, length=length))
    with urlopen("https://datasets-server.huggingface.co/rows?" + query, timeout=30) as response:
        if response.headers.get_all("x-revision") != [revision]:
            raise ValueError("the dataset viewer did not serve the requested revision")
        data = inputs.decode_json(response.read(), "dataset viewer")
    if data["partial"] is not False or len(data["rows"]) != length:
        raise ValueError("expected the complete requested range of dataset rows")
    rows = []
    for idx, item in enumerate(data["rows"], start=offset):
        truncated = item["truncated_cells"]
        if (type(item["row_idx"]) is not int or item["row_idx"] != idx
                or not isinstance(truncated, list) or set(truncated).intersection(WORKER_FIELDS)):
            raise ValueError("dataset row index or worker field completeness differs")
        rows.append({key: item["row"][key] for key in WORKER_FIELDS})
    return data["num_rows_total"], rows


def load_pinned_table(revision):
    # The datasets Hub-name loader may use its latest cached version on a
    # connection error. A full commit with the Hub snapshot client selects
    # that commit both online and offline; datasets then opens a local tree.
    if not full_commit(revision):
        raise ValueError("expected a full dataset commit")
    try:
        from datasets import load_dataset
        from huggingface_hub import snapshot_download
    except ImportError as error:
        raise ValueError("loading a pinned dataset snapshot requires datasets and huggingface_hub") from error
    snapshot = Path(snapshot_download(repo_id=DATASET, repo_type="dataset", revision=revision)).resolve()
    if snapshot.name != revision or not (snapshot / "README.md").is_file():
        raise ValueError("the requested dataset snapshot and its split metadata are unavailable")
    return load_dataset(str(snapshot), name="default", split="test", verification_mode="basic_checks")


@lru_cache(maxsize=1)
def pinned_worker_table(revision):
    return load_pinned_table(revision).select_columns(list(WORKER_FIELDS))


def published_cases(revision, offset, durations):
    try:
        total, rows = viewer_rows(revision, offset, len(durations))
    except (URLError, TimeoutError, ValueError, KeyError, TypeError):
        table = pinned_worker_table(revision)
        total = len(table)
        if offset + len(durations) > total:
            raise ValueError("selection exceeds the pinned dataset")
        rows = [table[idx] for idx in range(offset, offset + len(durations))]
    return [checked_case({"schema": SCHEMA, "dataset": DATASET, "revision": revision, "split": "test",
                          "row_index": idx, "dataset_rows": total, "timeout_sec": duration,
                          **{key: row[key] for key in WORKER_FIELDS}})
            for idx, (row, duration) in enumerate(zip(rows, durations, strict=True), start=offset)]


def prepare(args):
    if not full_commit(args.revision) or args.row < 0 or args.timeout_sec <= 0:
        raise ValueError("use a full dataset revision, a non-negative row and a positive episode duration")
    case, = published_cases(args.revision, args.row, [args.timeout_sec])
    destination = args.cases / case["instance_id"] / "swebench.json"
    publish(destination, inputs.encode(case) + b"\n")
    print(destination)


def load_case(directory, plan_path=None):
    case = checked_case(read_json(directory / "swebench.json"))
    if directory.name != case["instance_id"]:
        raise ValueError("case directory and instance ID differ")
    if plan_path is not None:
        expected = read_json(plan_path)["case_digests"][directory.name]
        if inputs.digest_bytes(inputs.encode(case)) != expected:
            raise ValueError("case differs from the validated experiment plan")
    return case


def plan(args):
    selected = args.case_ids.split(",") if args.case_ids else []
    if len(set(selected)) != len(selected):
        raise ValueError("duplicate selected instance IDs")
    paths = ([args.cases / case_id for case_id in selected] if selected
             else [p.parent for p in sorted(args.cases.glob("*/swebench.json"))])
    if any(Path(x).name != x or x in ("", ".", "..") for x in selected):
        raise ValueError("invalid selected instance ID")
    cases = [load_case(p) for p in paths]
    revisions = {(c["revision"], c["dataset_rows"]) for c in cases}
    if len(revisions) != 1 or len({c["row_index"] for c in cases}) != len(cases):
        raise ValueError("select distinct instances from one nonempty pinned dataset")
    models = []
    for pair in args.models.split(","):
        provider, sep, model = pair.partition(":")
        if not (provider and sep and model) or [provider, model] in models:
            raise ValueError("expected distinct provider:model pairs")
        models.append([provider, model])
    if args.repeats <= 0:
        raise ValueError("at least one episode per selected instance is required")
    revision, total = revisions.pop()
    # Re-authenticate cached inputs before building or admitting a Keeper.
    # /rows accepts up to 100 contiguous rows. Batch dense selections and
    # leave the unselected gaps out of the request.
    ordered = sorted(cases, key=lambda case: case["row_index"])
    begin = 0
    while begin < len(ordered):
        end = begin + 1
        while (end < len(ordered) and end - begin < 100
               and ordered[end]["row_index"] == ordered[end - 1]["row_index"] + 1):
            end += 1
        batch = ordered[begin:end]
        if published_cases(revision, batch[0]["row_index"], [c["timeout_sec"] for c in batch]) != batch:
            raise ValueError("cached worker inputs differ from the pinned public dataset")
        begin = end
    value = {"dataset": DATASET, "revision": revision, "split": "test", "dataset_rows": total,
             "case_ids": [c["instance_id"] for c in cases],
             "case_digests": {c["instance_id"]: inputs.digest_bytes(inputs.encode(c)) for c in cases},
             "models": models, "repeats": args.repeats}
    publish(args.out, inputs.encode(value) + b"\n")


def worker_request(case):
    message = (f"Resolve the following issue in {case['repo']} at {case['base_commit']}.\n\n"
               + case["problem_statement"]
               + "\n\nSubmit the proposed change as a Git patch in prediction.patch at the root of your Keeper playground. "
                 "From the workspace checkout, stage the intended changes and run "
               + f"git diff --cached --binary {case['base_commit']} > ../prediction.patch before finishing.")
    return {"id": case["instance_id"], "timeout_sec": case["timeout_sec"], "prompt": message,
            "test_files": [], "worker_check": None}


def checkout(case, workspace, *, source=None):
    # Fetch a single immutable base before the Keeper receives its message.
    # The worker gets neither later solution commits nor a checkout of the grading dataset.
    if os.path.lexists(workspace.parent / "prediction.patch"):
        raise ValueError("Keeper playground already contains a prediction")
    workspace.parent.mkdir(parents=True, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
    url = source or f"https://github.com/{case['repo']}.git"
    with tempfile.TemporaryDirectory(dir=workspace.parent) as staging:
        candidate = Path(staging) / "workspace"
        subprocess.run(["git", "init", "--quiet", "--template=", str(candidate)], env=env, check=True)
        git = ["git", "-C", str(candidate), "-c", "core.hooksPath=" + os.devnull]
        subprocess.run(git + ["fetch", "--quiet", "--depth=1", "--no-tags", "--no-recurse-submodules",
                              url, case["base_commit"]], env=env, check=True)
        actual = subprocess.check_output(git + ["rev-parse", "--verify", "FETCH_HEAD^{commit}"], env=env, text=True).strip()
        if actual != case["base_commit"]:
            raise ValueError("fetched commit does not match the selected instance")
        subprocess.run(git + ["checkout", "--quiet", "--detach", actual], env=env, check=True)
        # rename can replace an empty directory, never a nonempty worktree.
        candidate.rename(workspace)


def read_patch(playground):
    root = os.open(playground, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        with inputs.regular_input("prediction.patch", dir_fd=root) as stream:
            return stream.read().decode("utf-8")
    finally:
        os.close(root)


def require_settlement(run, op, *, states=("Succeeded",)):
    request = read_json(run / "msg-request.json")
    admission = read_json(run / "msg-submit.json")
    final = read_json(run / "operation-final.json")
    if (not all(isinstance(item, dict) for item in (request, admission, final))
            or request.get("name") != "coding-eval-" + run.name
            or not isinstance(request.get("message"), str) or not request["message"]
            or not isinstance(op, str) or not op or admission.get("operation_id") != op
            or final.get("operation_id") != op or final.get("state") not in states):
        raise ValueError("episode lacks matching Keeper admission and terminal settlement")


def require_failed_usage_settlement(run, episode):
    if episode["usage_scope"] == "settled_keeper_turn":
        if episode["status"] != "provider_error":
            raise ValueError("unsettled episode cannot claim settled Keeper usage")
        require_settlement(run, episode["operation_id"], states=("Failed", "Cancelled"))


def message_identity(run):
    path = run / "msg-request.json"
    return inputs.file_identity(path, path.name) if os.path.lexists(path) else None


def partial_usage_for(run, episode):
    partial = usage.checked_partial(episode.get("observed_response_usage"), episode["operation_id"])
    if partial is None:
        return None
    if (episode["usage_scope"] is not None
            or any(episode[k] is not None for k in ("input_tokens", "output_tokens", "cost_usd"))):
        raise ValueError("episode mixes settled and partial usage")
    request = read_json(run / "msg-request.json")
    admission = read_json(run / "msg-submit.json")
    if (not isinstance(request, dict) or not isinstance(admission, dict)
            or request.get("name") != "coding-eval-" + run.name
            or not isinstance(request.get("message"), str) or not request["message"]
            or admission.get("operation_id") != partial["operation_id"]):
        raise ValueError("response subtotal lacks matching Keeper admission")
    return partial


def finish(run, playground, episode):
    receipt = {key: episode[key] for key in RECEIPT_FIELDS}
    partial = partial_usage_for(run, episode)
    if partial is not None:
        receipt["observed_response_usage"] = partial
    patch = ""
    reason = None
    if receipt["status"] == "ok":
        require_settlement(run, receipt["operation_id"])
        try:
            patch = read_patch(playground)
            state = "submitted" if patch else "empty_patch"
        except (OSError, ValueError) as error:
            state, reason = "patch_unavailable", str(error)
    elif receipt["status"] in ("provider_error", "timeout", "transport_error"):
        require_failed_usage_settlement(run, receipt)
        state = "episode_failed"
    else:
        raise ValueError("unknown Keeper episode status")
    receipt.update(benchmark="swebench-verified", official_verdict=None, request=message_identity(run),
                   submission={"state": state, "model_patch": patch,
                               "sha256": inputs.digest_bytes(patch.encode()), "reason": reason})
    publish(run / "evidence.json", inputs.encode(receipt) + b"\n")


def model_label(provider, model):
    return "masc/" + quote(provider, safe="") + "/" + quote(model, safe="")


def cohort_episodes(out, frozen, case_ids, provider, model, repeat):
    for case_id in case_ids:
        identity = dict(provider=provider, model=model, case_id=case_id, run_index=repeat,
                        experiment_digest=frozen["experiment_digest"], memory_mode=frozen["inputs"]["memory_mode"])
        run_id = "run-" + inputs.digest_bytes(inputs.encode(identity))
        run = out / "runs" / run_id
        row = read_json(run / "evidence.json")
        if (row["run_id"] != run_id or row["benchmark"] != "swebench-verified" or row["official_verdict"] is not None
                or row["request"] != message_identity(run)
                or any(type(row[key]) is not type(v) or row[key] != v for key, v in identity.items())):
            raise ValueError(f"episode identity differs for {run_id}")
        submission = row["submission"]
        patch, state = submission["model_patch"], submission["state"]
        if (not isinstance(patch, str) or inputs.digest_bytes(patch.encode()) != submission["sha256"]
                or state not in {"submitted", "empty_patch", "patch_unavailable", "episode_failed"}
                or bool(patch) != (state == "submitted")):
            raise ValueError(f"inconsistent submission for {run_id}")
        if state == "episode_failed":
            if row["status"] not in ("provider_error", "timeout", "transport_error"):
                raise ValueError(f"invalid failure status for {run_id}")
            require_failed_usage_settlement(run, row)
        elif row["status"] != "ok":
            raise ValueError(f"submission without a completed episode for {run_id}")
        else:
            require_settlement(run, row["operation_id"])
        partial_usage_for(run, row)
        yield row


def prediction_line(row, label):
    return inputs.encode(dict(instance_id=row["case_id"], model_name_or_path=label,
                              model_patch=row["submission"]["model_patch"])) + b"\n"


def episode_evidence_line(row):
    return inputs.encode(row) + b"\n"


def cohort_evidence_path(predictions):
    return predictions.with_suffix(".evidence.json")


def cohort_lines(out, frozen, case_ids, provider, model, repeat, counts, evidence_digest):
    label = model_label(provider, model)
    for row in cohort_episodes(out, frozen, case_ids, provider, model, repeat):
        counts[row["submission"]["state"]] += 1
        evidence_digest.update(episode_evidence_line(row))
        yield prediction_line(row, label)


def frozen_study(out):
    plan_path = out / "swebench-plan.json"
    frozen = read_json(out / "experiment.json")
    study = read_json(plan_path)
    experiment = frozen["experiment_digest"]
    if (experiment != inputs.digest_bytes(inputs.encode(frozen["inputs"]))
            or frozen["inputs"]["swebench_plan"] != inputs.file_identity(plan_path, "swebench-plan.json")):
        raise ValueError("the SWE-bench plan does not match the frozen experiment")
    return frozen, study


def export(out):
    frozen, study = frozen_study(out)
    cohorts = []
    directory = out / "swebench-predictions"
    for provider, model in study["models"]:
        for repeat in range(1, study["repeats"] + 1):
            counts = Counter()
            evidence_digest = hashlib.sha256()
            name = inputs.digest_bytes(inputs.encode([provider, model, repeat])) + ".jsonl"
            predictions = directory / name
            digest = publish(predictions, cohort_lines(
                out, frozen, study["case_ids"], provider, model, repeat, counts, evidence_digest))
            evidence = dict(schema=COHORT_EVIDENCE_SCHEMA, file=name, experiment_digest=frozen["experiment_digest"],
                            predictions_sha256=digest, episode_evidence_sha256=evidence_digest.hexdigest())
            publish(cohort_evidence_path(predictions), inputs.encode(evidence) + b"\n")
            cohorts.append(dict(provider=provider, model=model, repeat=repeat, file=name,
                                sha256=digest, submissions=dict(counts)))
    index = {"dataset": DATASET, "revision": study["revision"], "split": study["split"],
             "instance_ids": study["case_ids"], "experiment_digest": frozen["experiment_digest"],
             "cohorts": cohorts, "official_verdict": None}
    # The index is the completion marker, published only after every cohort.
    publish(directory / "index.json", inputs.encode(index) + b"\n")
    print(directory / "index.json")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest="action", required=True)
    fetch = commands.add_parser("prepare")
    fetch.add_argument("--revision", required=True)
    fetch.add_argument("--row", type=int, required=True)
    fetch.add_argument("--timeout-sec", type=int, required=True, help="experiment's solver time limit")
    fetch.add_argument("--cases", type=Path, required=True)
    admission = commands.add_parser("plan")
    admission.add_argument("--cases", type=Path, required=True)
    admission.add_argument("--case-ids", default="")
    admission.add_argument("--models", required=True)
    admission.add_argument("--repeats", type=int, required=True)
    admission.add_argument("--out", type=Path, required=True)
    request = commands.add_parser("worker-request")
    request.add_argument("case", type=Path)
    request.add_argument("--plan", type=Path)
    setup = commands.add_parser("checkout")
    setup.add_argument("case", type=Path)
    setup.add_argument("workspace", type=Path)
    setup.add_argument("--plan", type=Path, required=True)
    record = commands.add_parser("finish")
    record.add_argument("run", type=Path)
    record.add_argument("playground", type=Path)
    emit = commands.add_parser("export")
    emit.add_argument("--out", required=True, type=Path)
    args = cli.parse_args()
    if args.action == "prepare":
        prepare(args)
    elif args.action == "plan":
        plan(args)
    elif args.action == "worker-request":
        print(json.dumps(worker_request(load_case(args.case, args.plan)), ensure_ascii=False))
    elif args.action == "checkout":
        checkout(load_case(args.case, args.plan), args.workspace)
    elif args.action == "finish":
        finish(args.run, args.playground, inputs.decode_json(sys.stdin.read(), "episode"))
    else:
        export(args.out)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f"SWE-bench: {error}")
