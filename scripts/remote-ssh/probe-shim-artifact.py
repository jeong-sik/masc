#!/usr/bin/env python3
"""Exercise a candidate shim's actual config/frame and bind its artifact bytes."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import struct
import subprocess
import sys
import tempfile


# The source identity declaration lib/build_commit/probe-commit.sh generates,
# read with the grammar the host uses on the mounted shim (Source_identity.scan):
# the host refuses a shim that carries none, or several, or another source's
# (#52968, RFC host-and-shim-share-one-build-identity).
OBJECT_ID = rb"(?:[0-9a-f]{64}|[0-9a-f]{40})"
SOURCE_DECLARATION = re.compile(
    rb"MASC_SOURCE_IDENTITY=(" + OBJECT_ID + rb")/(clean|modified:" + OBJECT_ID + rb");")


# The one identity the shim declares. A candidate is built from a checked-out
# commit with nothing changed, so anything else is not this candidate's shim.
def source_identity(shim_bytes, source_commit):
    found = []
    for commit, state in SOURCE_DECLARATION.findall(shim_bytes):
        identity = (commit.decode(), state.decode())
        if identity not in found:
            found.append(identity)
    if len(found) != 1:
        raise SystemExit(f"candidate shim must declare exactly one source identity; found {found}")
    commit, state = found[0]
    if commit != source_commit or state != "clean":
        raise SystemExit(
            f"candidate shim was built from {commit}/{state}, not {source_commit}/clean")
    return f"{commit}/{state}"


# The directory the candidate's Effect box opens to every payload. It is the
# shim's own constant (effect_shared_tmp in lib/exec_shim/exec_shim.ml).
SHARED_TMP = "/tmp"


def outside_shared_tmp(path):
    """False when [path] lies under the shared tmp, links followed."""
    shared = os.path.realpath(SHARED_TMP)
    target = os.path.realpath(path)
    return not (target == shared or target.startswith(shared + os.sep))


# A private directory for the probe's files, outside the shared tmp: the
# candidate's Effect box opens /tmp to every payload, so its shim refuses a
# config that keeps an env file there, and this probe writes one. The
# account's home comes first; one that cannot be written to is passed over
# for the directory the probe runs in. A directory that lies under the shared
# tmp after all (a home or a working directory kept there, or reached through
# a link) is passed over for the next place: there the probe would fail for a
# reason that is not the shim's.
def scratch_tree():
    try:
        working = os.getcwd()
    except OSError:
        working = ""
    for parent in filter(None, (os.environ.get("HOME"), working)):
        try:
            tree = tempfile.TemporaryDirectory(prefix="masc-shim-artifact-", dir=parent)
        except OSError:
            continue
        if outside_shared_tmp(tree.name):
            return tree
        # A home kept under the shared tmp is passed over for the working
        # directory; the message below says so when that is under it too.
        where = Path(SHARED_TMP).resolve()
        tree.cleanup()
        print(f"the home directory's trees lie under the shared tmp {where}; "
              "trying the working directory", file=sys.stderr)
    raise SystemExit("neither the home directory nor the current directory can hold "
                     "the probe's files outside the shared tmp: run it from a directory "
                     "outside it, with a home directory outside it")
    raise SystemExit("neither the home directory nor the current directory can hold the probe's files")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shim", type=Path, required=True)
    parser.add_argument("--source-commit", required=True)
    parser.add_argument("--arch", choices=("arm64", "amd64"), required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    source = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if source != args.source_commit:
        raise SystemExit("candidate checkout differs from requested source")
    expected_machine = {"arm64": "aarch64", "amd64": "x86_64"}[args.arch]
    if platform.system() != "Linux" or platform.machine() != expected_machine:
        raise SystemExit("shim must be exercised on its native Linux architecture")
    shim = args.shim.resolve(strict=True)
    shim_bytes = shim.read_bytes()
    binary_sha = hashlib.sha256(shim_bytes).hexdigest()
    identity = source_identity(shim_bytes, source)
    file_description = subprocess.check_output(["file", str(shim)], text=True).strip()
    if "statically linked" not in file_description:
        raise SystemExit("candidate shim is not statically linked")
    # The tree goes under the account's home when there is one, outside the
    # shared tmp (scratch_tree says why).
    scratch = scratch_tree()
    with scratch as directory:
        root = Path(directory)
        workspace = root / "workspace with spaces"
        workspace.mkdir()
        scratch = root / "scratch"
        scratch.mkdir()
        env_file = root / "endpoint.env"
        env_file.write_text("SSH_ARTIFACT_MARKER=config-loaded\n")
        config = root / "shim.conf"
        config.write_text(f"remote_root={workspace}\nenv_allowlist=\n"
                          f"path=/usr/bin:/bin\nenv_file={env_file}\n"
                          f"scratch_root={scratch}\n")
        env = dict(os.environ, MASC_EXEC_SHIM_CONFIG=str(config))
        probe = json.loads(subprocess.check_output([str(shim), "--probe"], env=env))
        if probe.get("name") != "masc-exec-shim" or probe.get("version", "").split(".")[0] != "3":
            raise SystemExit("candidate did not report supported protocol 3")
        encode = lambda value: base64.b64encode(value.encode()).decode("ascii")
        argv = ["/bin/sh", "-c", 'printf "%s" "$SSH_ARTIFACT_MARKER"']
        request = dict(v=3, argv=list(map(encode, argv)), env=[],
                       cwd=encode(str(workspace)), remote_root=encode(str(workspace)),
                       timeout_sec=10.0, stdin_len=0, mode="effect")
        body = json.dumps(request).encode()
        # Hold stdin open until settlement, matching the real SSH transport.
        # File-backed captures let wait() reap without pipe-buffer deadlocks.
        with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
            with subprocess.Popen([str(shim)], stdin=subprocess.PIPE, stdout=stdout,
                                  stderr=stderr, env=env) as process:
                try:
                    process.stdin.write(struct.pack(">Q", len(body)) + body)
                    process.stdin.flush()
                    status = process.wait(timeout=60)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()
                    process.stdin.close()
                stdout.seek(0)
                stderr.seek(0)
                output, errors = stdout.read(), stderr.read()
        pieces = errors.split(b"\x1e")
        if status != 0 or output != b"config-loaded" or len(pieces) != 3 or pieces[-1] != b"":
            raise SystemExit(f"framed config execution failed: status={status} stdout={output!r} stderr={errors!r}")
        trailer = json.loads(pieces[1])["masc_exec_result"]
        required = {"v", "exit", "signal", "timed_out", "shim_error"}
        if (type(trailer) is not dict or not required.issubset(trailer)
                or type(trailer["v"]) is not int or trailer["v"] != 3
                or type(trailer["exit"]) is not int or trailer["exit"] != 0
                or trailer["signal"] is not None or trailer["timed_out"] is not False
                or trailer["shim_error"] is not None):
            raise SystemExit(f"framed execution did not succeed: {trailer!r}")
    if hashlib.sha256(shim.read_bytes()).hexdigest() != binary_sha:
        raise SystemExit("candidate bytes changed during probe")
    receipt = dict(schema_version=1, source_commit=source,
                   source_tree=subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], text=True).strip(),
                   workflow_head=os.environ.get("GITHUB_SHA"),
                   run_id=os.environ.get("GITHUB_RUN_ID"), run_attempt=os.environ.get("GITHUB_RUN_ATTEMPT"),
                   platform="linux-" + args.arch, binary_sha256=binary_sha,
                   binary_bytes=shim.stat().st_size, file_description=file_description,
                   source_identity=identity,
                   probe=probe, framed_config_execution=dict(exit=status, stdout=output.decode(), trailer=trailer),
                   driver_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                   installed=False, ssh_transport_exercised=False, keeper_exercised=False,
                   production=False, release_verified=False)
    args.output.write_text(json.dumps(receipt, indent=2) + "\n")
    print(f"Static shim {args.arch} config/frame execution PASS; source={source} sha256={binary_sha}")


if __name__ == "__main__":
    main()
