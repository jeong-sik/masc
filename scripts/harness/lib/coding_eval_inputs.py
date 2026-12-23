#!/usr/bin/env python3
"""Bind coding-eval resume receipts to the inputs that produced them."""

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib


def digest_bytes(data):
    return hashlib.sha256(data).hexdigest()


@contextmanager
def regular_input(path, *, dir_fd=None):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    with os.fdopen(fd, "rb") as stream:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode):
            raise ValueError("experiment input is not a regular file: " + str(path))
        yield stream
        after = os.fstat(fd)
        if (before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
            after.st_size, after.st_mtime_ns, after.st_ctime_ns
        ):
            raise ValueError("experiment input changed while read: " + str(path))


def file_identity(path, label):
    with regular_input(path) as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
        return {"path": label, "bytes": stream.tell(), "sha256": digest.hexdigest()}


def freeze_executable(source, destination):
    with regular_input(source) as stream:
        if not os.fstat(stream.fileno()).st_mode & 0o111:
            raise ValueError("experiment input is not executable: " + str(source))
        with destination.open("xb") as frozen:
            shutil.copyfileobj(stream, frozen)
    destination.chmod(0o500)


def runtime_identity(path, owned_assignments, original=None):
    if not owned_assignments:
        return file_identity(path, "runtime.toml")
    with regular_input(path) as stream:
        data = stream.read()
    live = tomllib.loads(data.decode())
    table = live.get("runtime", {}).get("assignments", {})
    # keeper_up adds one bare-name / quoted-runtime entry to this table.
    # Strip only the exact line of each admitted run. Every other input byte,
    # including other assignments and model definitions, stays in the digest.
    owner_lines = set()
    for keeper, model in owned_assignments:
        if table.get(keeper) != model:
            raise ValueError("runtime assignment differs for experiment Keeper: " + keeper)
        owner_lines.add(f"{keeper} = {json.dumps(model)}\n".encode())
    lines = data.splitlines(keepends=True)
    if sum(line in owner_lines for line in lines) != len(owner_lines):
        raise ValueError("runtime assignment bytes differ from the Keeper registration")
    frozen = b"".join(line for line in lines if line not in owner_lines)
    # The retained document must contain no assignment to a managed Keeper:
    # e.g. a lookalike line in another table must not authorize its deletion.
    remaining = tomllib.loads(frozen.decode()).get("runtime", {}).get("assignments", {})
    if any(keeper in remaining for keeper, _ in owned_assignments):
        raise ValueError("runtime assignment occurs outside the expected table")
    if original and len(frozen) > original["bytes"]:
        # The production TOML editor appends a header when the first Keeper
        # creates this table. Accept only its exact suffix on the frozen bytes.
        prefix = frozen[:original["bytes"]]
        if digest_bytes(prefix) == original["sha256"]:
            lines = prefix.removesuffix(b"\n").split(b"\n")
            separator = b"" if not prefix or prefix.endswith(b"\n") else b"\n"
            if lines[-1].strip():
                separator += b"\n"
            if (frozen[len(prefix):] == separator + b"[runtime.assignments]\n"
                    and "assignments" not in tomllib.loads(prefix.decode()).get("runtime", {})):
                frozen = prefix
    return {"path": "runtime.toml", "bytes": len(frozen), "sha256": digest_bytes(frozen)}


def tree_identity(root):
    result = []
    for directory, directories, files in os.walk(root, followlinks=False):
        for name in sorted(directories):
            if (Path(directory) / name).is_symlink():
                raise ValueError("experiment input directory is a symlink")
        for name in sorted(files):
            path = Path(directory) / name
            result.append(file_identity(path, str(path.relative_to(root))))
    return sorted(result, key=lambda row: row["path"])


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def decode_json(data, label):
    # Canonical re-encoding must not erase ambiguous source identities before
    # the report's strict decoder can inspect them. The hook sees every object,
    # including objects nested inside the experiment inputs or a receipt.
    def unique_object(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise ValueError("duplicate JSON object key " + repr(key) + " in " + str(label))
            value[key] = item
        return value

    return json.loads(data, object_pairs_hook=unique_object)


def read_json(path):
    return decode_json(path.read_text(), path)


def keeper_commit_matches(response, request_id, runtime_id, path, *, keeper=None):
    try:
        if keeper is not None:
            if response["ok"] is not False or response["action"] != "up" or response["name"] != keeper:
                return False
            write = response["keeper_config_write"]
        else:
            if (response["jsonrpc"] != "2.0" or type(response["id"]) is not int
                    or response["id"] != request_id or "error" in response or "_harness_error" in response):
                return False
            result = response["result"]
            call = result["_meta"]["com.github.yousleepwhen.masc/call"]
            if result["isError"] is not True or call["tool"] != "masc_keeper_up":
                return False
            write = call["metadata"]["keeper_config_write"]
        revision = write["revision"]["runtime_assignment"]
        if (write["applied"] is not True or revision["state"] != "runtime_config_present"
                or revision["assignment"] != {"state": "assigned", "runtime_id": runtime_id}):
            return False
        source_revision = revision["source_revision"]
    except (KeyError, TypeError):
        return False
    # Match the server's domain-separated source revision for the raw TOML.
    # The regular experiment check still validates the exact Keeper row and
    # the original experiment digest with all admitted assignments removed.
    with regular_input(path) as stream:
        return source_revision == digest_bytes(b"runtime_config_source\x00" + stream.read())


def model_identity(args):
    return {"provider": args.provider, "model": args.model}


# What the eval says of a model that the catalog of masc does not describe.
UNDESCRIBED_MODEL = {"max_context": 32768, "tools_support": True}


def order_name(args):
    # The order that calls the model. Names that differ only in punctuation stay
    # apart, so it is the hash of the pair as it was asked for.
    return "model-" + digest_bytes(encode(model_identity(args)))


def way_in(found, service):
    # How an account of the service gets in on this computer.
    for row in found["found"]:
        if row["service"] != service:
            continue
        # A client that runs on a key names its variable, and still gets in by itself.
        if row["source"] == "OWN_LOGIN":
            return {"own_login": True}
        if row["variable"]:
            return {"variable": row["variable"]}
        return {"kept_login": row["keptLogin"]} if row["keptLogin"] else {}
    raise ValueError(f"masc finds no login, key or server of {service} on this computer")


def connect_models(args):
    """Has masc give every requested model an order of its own in the config
    copy, and connect the services the copy has no account of."""
    def models(command, request):
        done = subprocess.run([args.binary, "models", command, "--base-path", args.base_path],
                              input=encode(request), stdout=subprocess.PIPE)
        return done.returncode, decode_json(done.stdout, "masc models " + command)

    code, found = models("found", {})
    if code:
        raise ValueError(found["error"])
    connected = {account["service"] for account in found["accounts"]}
    accounts, changes = {}, []
    for entry in args.models.split(","):
        service, model = entry.split(":", 1)
        if service not in connected and service not in accounts:
            accounts[service] = {"service": service, "with": way_in(found, service)}
        order = order_name(argparse.Namespace(provider=service, model=model))
        print(f"[coding-eval] order {order} calls {entry}", file=sys.stderr)
        changes.append({"change": "set_order", "order": order, "max_context": None,
                        "steps": [{"service": service, "model": model}]})
    request = {"expected_revision": found["revision"], "accounts": list(accounts.values()),
               "changes": changes}
    code, answer = models("connect", request)
    undescribed = [{"change": "describe_model", "service": row["service"], "model": row["model"],
                    **UNDESCRIBED_MODEL}
                   for row in answer.get("refusals", ()) if row["code"] == "unknown_window"]
    if undescribed:
        for row in undescribed:
            print(f"[coding-eval] masc does not know {row['service']}:{row['model']}; the eval takes it "
                  f"to read {row['max_context']} tokens and to use tools", file=sys.stderr)
        code, answer = models("connect", {**request, "changes": undescribed + changes})
    if code:
        raise ValueError(answer["error"])


def run_identity(args):
    return {**model_identity(args), "case_id": args.case_id, "run_index": args.run_index,
            "experiment_digest": args.experiment_digest, "memory_mode": args.memory_mode}


def check_receipt(args):
    row = read_json(args.receipt)
    expected = {**run_identity(args), "run_id": args.run_id}
    if not isinstance(row, dict) or any(
        type(row.get(key)) is not type(value) or row[key] != value
        for key, value in expected.items()
    ):
        raise ValueError("run receipt identity differs from the requested run: " + str(args.receipt))


def experiment(args, original_runtime=None):
    scripts = [
        "scripts/harness_coding_eval.sh",
        "scripts/harness/lib/coding_eval_evidence.sh",
        "scripts/harness/lib/coding_eval_inputs.py", "scripts/harness/lib/coding_eval_memory.py",
        "scripts/harness/lib/coding_eval_worker_check.py", "scripts/harness/lib/coding_eval_usage.py",
        "scripts/harness/lib/coding_eval_sandbox.py",
        "scripts/harness/lib/server_bootstrap.sh",
        "scripts/harness/lib/local_operator_transport.sh",
        "scripts/harness/lib/mcp_call.sh", "scripts/harness/lib/mcp_jsonrpc.sh",
        "scripts/harness/lib/test_framework.sh", "scripts/lib/mcp_http_wire.py",
        "scripts/harness/prompts/coding_keeper.txt",
    ]
    swebench_plan = getattr(args, "swebench_plan", None)
    if swebench_plan is not None:
        scripts.extend(["scripts/harness/lib/coding_eval_swebench.py",
                        "scripts/harness/prompts/coding_swebench_keeper.txt"])
    inputs = {
        "source_head": subprocess.check_output(
            ["git", "-C", str(args.root), "rev-parse", "HEAD"], text=True
        ).strip(),
        "models": sorted(args.models.split(",")),
        "memory_mode": args.memory_mode,
        "execution_mode": args.execution_mode,
        "sandbox_profile": "docker",
        "grader_image_id": args.image,
        "corpus": tree_identity(args.cases),
        "source_config": tree_identity(args.root / "config"),
        "runtime_config": runtime_identity(args.runtime_config, getattr(args, "keeper_assignment", []), original_runtime),
        "scripts": [file_identity(args.root / path, path) for path in scripts],
        "binaries": [
            file_identity(args.binary, "masc"),
            file_identity(args.report_binary, "coding_eval_report_cli"),
        ],
        "acceptance_manifest": None,
    }
    if args.acceptance_manifest:
        inputs["acceptance_manifest"] = file_identity(args.acceptance_manifest, "acceptance.json")
    if swebench_plan is not None:
        inputs["swebench_plan"] = file_identity(swebench_plan, "swebench-plan.json")
    return {
        "schema": "masc.coding_eval.experiment.v1",
        "experiment_digest": digest_bytes(encode(inputs)),
        "inputs": inputs,
    }


def write_new(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data + b"\n")


def capture(args):
    if args.out.exists() or args.out.is_symlink():
        if args.out.is_symlink():
            raise ValueError("experiment manifest must not be a symlink")
        existing = read_json(args.out)
        current = experiment(args, existing["inputs"]["runtime_config"])
        if existing != current:
            raise ValueError("experiment inputs differ from --out; use a new output directory")
    elif args.check:
        raise ValueError("experiment manifest is missing")
    else:
        current = experiment(args)
        old_receipts = list((args.out.parent / "runs").glob("*/evidence.json"))
        old_index = args.out.parent / "runs.jsonl"
        if old_receipts or (old_index.exists() and old_index.stat().st_size):
            raise ValueError("existing run evidence has no bound experiment manifest")
        write_new(args.out, encode(current))
    print(current["experiment_digest"])


def capture_managed_assets(runtime, experiment_path, out, check):
    manifest = read_json(experiment_path)
    domains = ("prompts", "tools", "mcp")
    requested = {row["path"]: row["sha256"] for row in manifest["inputs"]["source_config"]
                 if row["path"].partition("/")[0] in domains}
    effective = {}
    for domain in domains:
        directory = runtime / domain
        if not directory.is_dir() or directory.is_symlink():
            raise ValueError("missing managed asset directory: " + str(directory))
        for row in tree_identity(directory):
            if row["path"] != "managed-assets.json":
                effective[f'{domain}/{row["path"]}'] = row["sha256"]
    differences = {name: {"source_sha256": requested.get(name), "effective_sha256": effective.get(name)}
                   for name in sorted(requested.keys() | effective.keys())
                   if requested.get(name) != effective.get(name)}
    current = {"experiment_digest": manifest["experiment_digest"],
               "effective_sha256": effective, "differences_from_source": differences}
    if out.exists() or out.is_symlink():
        if out.is_symlink() or read_json(out) != current:
            raise ValueError("effective managed assets differ from the frozen run")
    elif check:
        raise ValueError("effective managed asset receipt is missing")
    else:
        if list((out.parent / "runs").glob("*/evidence.json")):
            raise ValueError("cannot attach unobserved managed assets to previous episodes")
        write_new(out, encode(current))


def collect(args):
    manifest = read_json(args.experiment)
    expected = manifest["experiment_digest"]
    if expected != digest_bytes(encode(manifest["inputs"])):
        raise ValueError("experiment manifest digest mismatch")
    rows = []
    seen = set()
    for path in sorted(args.runs.glob("*/evidence.json")):
        row = read_json(path)
        if row.get("experiment_digest") != expected:
            raise ValueError("run evidence belongs to another experiment: " + str(path))
        if row.get("memory_mode") != manifest["inputs"]["memory_mode"]:
            raise ValueError("run memory mode differs from its experiment: " + str(path))
        if row.get("run_id") in seen:
            raise ValueError("duplicate run identity: " + str(path))
        seen.add(row.get("run_id"))
        rows.append(encode(row))
    fd, name = tempfile.mkstemp(prefix=".coding-eval-rows-", dir=args.out.parent)
    temporary = Path(name)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(b"\n".join(rows) + b"\n")
        os.replace(temporary, args.out)
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    freeze = commands.add_parser("freeze-executable")
    freeze.add_argument("source", type=Path)
    freeze.add_argument("destination", type=Path)
    commit = commands.add_parser("verify-keeper-commit")
    identity = commit.add_mutually_exclusive_group(required=True)
    identity.add_argument("--request-id", type=int)
    identity.add_argument("--keeper")
    commit.add_argument("--runtime-id", required=True)
    commit.add_argument("--runtime-config", type=Path, required=True)
    capture_parser = commands.add_parser("capture")
    capture_parser.add_argument("--root", required=True, type=Path)
    capture_parser.add_argument("--cases", required=True, type=Path)
    capture_parser.add_argument("--runtime-config", required=True, type=Path)
    capture_parser.add_argument("--keeper-assignment", nargs=2, action="append", default=[])
    capture_parser.add_argument("--binary", required=True, type=Path)
    capture_parser.add_argument("--report-binary", required=True, type=Path)
    capture_parser.add_argument("--models", required=True)
    capture_parser.add_argument("--memory-mode", required=True)
    capture_parser.add_argument("--execution-mode", required=True)
    capture_parser.add_argument("--image", required=True)
    capture_parser.add_argument("--acceptance-manifest", type=Path)
    capture_parser.add_argument("--swebench-plan", type=Path)
    capture_parser.add_argument("--out", required=True, type=Path)
    capture_parser.add_argument("--check", action="store_true")
    collect_parser = commands.add_parser("collect")
    collect_parser.add_argument("--experiment", required=True, type=Path)
    collect_parser.add_argument("--runs", required=True, type=Path)
    collect_parser.add_argument("--out", required=True, type=Path)
    connect = commands.add_parser("connect-models")
    connect.add_argument("--binary", required=True)
    connect.add_argument("--base-path", required=True)
    connect.add_argument("--models", required=True)
    for command in ("order-name", "run-id", "check-receipt"):
        identity_parser = commands.add_parser(command)
        identity_parser.add_argument("--provider", required=True)
        identity_parser.add_argument("--model", required=True)
        if command != "order-name":
            identity_parser.add_argument("--case-id", required=True)
            identity_parser.add_argument("--run-index", required=True, type=int)
            identity_parser.add_argument("--experiment-digest", required=True)
            identity_parser.add_argument("--memory-mode", required=True)
        if command == "check-receipt":
            identity_parser.add_argument("--receipt", required=True, type=Path)
            identity_parser.add_argument("--run-id", required=True)
    assets = commands.add_parser("managed-assets")
    assets.add_argument("--runtime", type=Path, required=True)
    assets.add_argument("--experiment", type=Path, required=True)
    assets.add_argument("--out", type=Path, required=True)
    assets.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        if args.command == "freeze-executable":
            freeze_executable(args.source, args.destination)
        elif args.command == "verify-keeper-commit":
            response = decode_json(sys.stdin.read(), "keeper_up response")
            return 0 if keeper_commit_matches(response, args.request_id, args.runtime_id, args.runtime_config, keeper=args.keeper) else 1
        elif args.command == "managed-assets":
            capture_managed_assets(args.runtime, args.experiment, args.out, args.check)
        elif args.command == "capture":
            capture(args)
        elif args.command == "collect":
            collect(args)
        elif args.command == "connect-models":
            connect_models(args)
        elif args.command == "order-name":
            print(order_name(args))
        elif args.command == "run-id":
            print("run-" + digest_bytes(encode(run_identity(args))))
        else:
            check_receipt(args)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print("coding-eval experiment refused: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
