#!/usr/bin/env python3
# pyright: strict
"""Run one group of the radio tests registered in scripts/ci/radio-pr.json.

`web` compiles nothing. `programs` builds the executables the manifest names
and puts them first on PATH, so its tests ask the programs of this commit and
not the ones installed on the machine. It needs `dune` on PATH.

Each file runs in an interpreter of its own, so imports cannot leak between
files, and as many files run at a time as there are CPUs. A log is printed
whole when its file ends. Every file runs, and one failure fails the group.

  python3 scripts/ci/run_radio_tests.py web
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
from collections.abc import Mapping
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from pr_source_changes import radio_inputs

# A file that hangs is stopped while its log can still be printed: `changes`
# ends after 9 minutes and prints nothing more. The slowest took 60 s on
# 2026-12-29.
FILE_LIMIT_SECONDS = 240
# It needs ffmpeg, which the runner image does not carry.
ALLOWED_SKIPS = {
    "addons/tests/test_radio_web.py":
        "MultiChannelWebReceiverTests.test_commercial_spot_uses_expressive_voice_jingle_and_ducked_bgm",
}


def build(executables: Mapping[str, str], folder: Path) -> None:
    subprocess.run(["dune", "build", "--root", ".", *executables.values()], check=True)
    for name, target in executables.items():
        (folder / name).symlink_to(Path("_build/default", target).resolve(strict=True))
    os.environ["PATH"] = os.pathsep.join((str(folder), os.environ["PATH"]))


def run(path: str) -> tuple[str, str]:
    """The log of one test file, and why it failed or an empty string."""
    command = [sys.executable, "-I", str(Path(__file__).with_name("run_tests_without_skips.py")), path]
    if path in ALLOWED_SKIPS:
        command += ["--allow-skip", ALLOWED_SKIPS[path]]
    # A file, because a process the test left behind would keep a pipe open.
    with tempfile.TemporaryFile() as log:
        try:
            status = subprocess.run(
                command, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                timeout=FILE_LIMIT_SECONDS, check=False,
            ).returncode
            failure = f"ended with status {status}" if status else ""
        except subprocess.TimeoutExpired:
            failure = f"was stopped after {FILE_LIMIT_SECONDS} seconds"
        log.seek(0)
        return log.read().decode("utf-8", "replace"), failure


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("group", choices=("web", "programs"))
    group: str = parser.parse_args().group
    radio = radio_inputs()
    failed = False
    with tempfile.TemporaryDirectory() as folder:
        if group == "web":
            files = radio.web
        else:
            build(radio.executables, Path(folder))
            in_ocaml = sorted(str(path) for path in Path("addons/tests").glob("test_radio_*_in_ocaml.py"))
            files = (*radio.programs, *in_ocaml)
        with ThreadPoolExecutor(os.cpu_count()) as pool:
            running = {pool.submit(run, path): path for path in files}
            for done in as_completed(running):
                log, failure = done.result()
                print(f"::group::{running[done]} {failure or 'passed'}\n{log}::endgroup::", flush=True)
                if failure:
                    failed = True
                    print(f"::error::{running[done]} {failure}", flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
