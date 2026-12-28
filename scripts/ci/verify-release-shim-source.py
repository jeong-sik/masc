#!/usr/bin/env python3
"""Check that packaged servers and guest exec shims share the release source."""

import argparse
import mmap
import os
from pathlib import Path
import re


# Match the embedded declaration understood by lib/build_commit/source_identity.ml.
OBJECT_ID = rb"(?:[0-9a-f]{64}|[0-9a-f]{40})"
DECLARATION = re.compile(
    rb"MASC_SOURCE_IDENTITY=(" + OBJECT_ID + rb"/(?:clean|modified:" + OBJECT_ID + rb"));"
)
ASSETS = (
    "masc-macos-arm64",
    "masc-linux-x64",
    "masc-linux-arm64",
    "masc-exec-shim-linux-amd64",
    "masc-exec-shim-linux-arm64",
)


def read_identities(path: Path) -> set[str]:
    with path.open("rb") as binary:
        if os.fstat(binary.fileno()).st_size == 0:
            return set()
        with mmap.mmap(binary.fileno(), 0, access=mmap.ACCESS_READ) as data:
            return {match[1].decode("ascii") for match in DECLARATION.finditer(data)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--source-commit", required=True)
    args = parser.parse_args()
    expected = f"{args.source_commit}/clean"
    for asset in ASSETS:
        try:
            identities = read_identities(args.dist / asset)
        except OSError as error:
            raise SystemExit(f"{asset}: cannot read release asset: {error.strerror}") from error
        if identities != {expected}:
            observed = ", ".join(sorted(identities)) or "no source identity"
            raise SystemExit(f"{asset}: expected {expected}; found {observed}")
    print(f"Release servers and guest exec shims declare {expected}")


if __name__ == "__main__":
    main()
