"""Run one unittest file and fail when a test skips, unless that test is named.

A test that skips reads as a pass in `unittest`'s exit status, so a check that
only reads the status stays green when a missing package or program turns a
whole class of tests off. This runner reads the skipped tests from the result
itself and fails on any skip not named with --allow-skip. A named test that is
not in the file fails too, so an exemption cannot outlive its test.

  python3 -I scripts/ci/run_tests_without_skips.py addons/tests/test_x.py \
      --allow-skip SomeTests.test_needs_a_program
"""

from __future__ import annotations

import argparse
import importlib.util
import sys
import unittest
from collections.abc import Iterator
from pathlib import Path


def load(path: Path) -> tuple[str, unittest.TestSuite]:
    spec = importlib.util.spec_from_file_location(path.stem, path)
    if spec is None or spec.loader is None:
        raise SystemExit(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[path.stem] = module
    spec.loader.exec_module(module)
    return path.stem, unittest.defaultTestLoader.loadTestsFromModule(module)


def cases(suite: unittest.TestSuite) -> Iterator[unittest.TestCase]:
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from cases(item)
        else:
            yield item


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("file", type=Path)
    parser.add_argument("--allow-skip", action="append", default=[], metavar="CLASS.TEST",
                        help="a test that may skip on this runner; repeat for more")
    args = parser.parse_args(argv)
    # -I omits even the selected file's own directory. Fixtures beside
    # that file can be imported during collection or by an individual case.
    # Keep the caller's working directory and PYTHONPATH out of the search.
    sys.path.insert(0, str(args.file.resolve().parent))
    module, suite = load(args.file)

    def name(test: unittest.TestCase) -> str:
        return test.id().removeprefix(module + ".")

    allowed = frozenset(args.allow_skip)
    missing = sorted(allowed - {name(test) for test in cases(suite)})
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    refused = [(name(test), reason) for test, reason in result.skipped if name(test) not in allowed]
    for test, reason in refused:
        print(f"skipped without --allow-skip: {test}: {reason}", file=sys.stderr)
    for test in missing:
        print(f"--allow-skip names a test that is not in {args.file}: {test}", file=sys.stderr)
    no_tests = result.testsRun == 0
    if no_tests and not refused and not result.errors and not result.failures:
        print(f"no tests ran in {args.file}", file=sys.stderr)
    return 0 if result.wasSuccessful() and not refused and not missing and not no_tests else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
