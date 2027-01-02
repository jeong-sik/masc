"""scripts/ci/run_tests_without_skips.py fails on a skip it was not told about."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

RUNNER = Path(__file__).resolve().parents[1] / "run_tests_without_skips.py"
WORKFLOW = RUNNER.parents[2] / ".github/workflows/pr-check.yml"
SUITE = textwrap.dedent('''
    import unittest

    class Sample(unittest.TestCase):
        def test_passes(self):
            pass

        def test_skips(self):
            self.skipTest("a program is missing")
''')


class ManualRadioTests(unittest.TestCase):
    """Run the job's selection and execution steps on a temporary checkout."""

    def test_dispatch_validates_the_whole_selection_then_isolates_each_file(self) -> None:
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)

        def git(*args: str) -> str:
            return subprocess.check_output(["git", *args], cwd=root, env=env, text=True).strip()

        git("init", "-q")
        tests = root / "addons/tests"
        tests.mkdir(parents=True)
        name = "test_radio_shift_log.py"
        other = "test_radio_schedule.py"
        skipped = "test_radio_skip.py"
        for path in ("test_radio_worker.py", "test_radio_store_in_ocaml.py", "test_other.py"):
            (tests / path).write_text(SUITE)
        for path in (name, other, skipped):
            (tests / path).write_text(textwrap.dedent('''
                import unittest
                from pathlib import Path

                class Selection(unittest.TestCase):
                    def test_run(self):
                        self.assertFalse(hasattr(unittest, "earlier_radio_file"))
                        unittest.earlier_radio_file = __name__
                        with Path("ran").open("a") as log:
                            print(Path(__file__).name, file=log)
                        if __name__ == "test_radio_skip":
                            self.skipTest("missing tool")
            '''))
        (tests / "test_radio_link.py").symlink_to(name)
        manifest = root / "scripts/ci/radio-pr.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text('{"programs":["addons/tests/test_radio_worker.py"]}')
        (manifest.parent / RUNNER.name).write_bytes(RUNNER.read_bytes())
        git("add", "addons/tests", "scripts/ci/radio-pr.json", "scripts/ci/" + RUNNER.name)
        git("-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        head = git("rev-parse", "HEAD")
        (tests / "test_radio_untracked.py").write_text(SUITE)

        def command(step: str) -> str:
            lines = WORKFLOW.read_text().splitlines()
            index = lines.index(f"      - name: {step}")
            first = lines.index("        run: |", index + 1) + 1
            block = []
            for line in lines[first:]:
                if line and not line.startswith("          "):
                    break
                block.append(line)
            return textwrap.dedent("\n".join(block))

        python = root / "radio-venv/bin/python"
        python.parent.mkdir(parents=True)
        python.symlink_to(sys.executable)
        run = "\n".join([
            command("Require a commit and radio test filenames"),
            command("Check the selected radio source and files"),
            command("Run the selected radio tests without skips"),
        ])
        ran = root / "ran"
        for sha, filename, expected, success in (
            (head, name, [name], True), (head, f"{name},{other}", [name, other], True),
            (head, f"{skipped},{other}", [skipped, other], False),
            ("main", name, [], False), ("f" * 40, name, [], False), (head, "", [], False),
            (head, "../tests/" + name, [], False), (head, name + "\n", [], False),
            (head, "test_other.py", [], False), (head, "test_radio_link.py", [], False),
            (head, "test_radio_worker.py", [], False), (head, "test_radio_store_in_ocaml.py", [], False),
            (head, "test_radio_untracked.py", [], False), (head, f"{name},{name}", [], False),
            (head, f"{name},", [], False), (head, f"{name},test_radio_worker.py", [], False),
            (head, f"{name},test_radio_link.py", [], False), (head, f"{name},../{other}", [], False),
        ):
            with self.subTest(sha=sha, filename=filename):
                ran.unlink(missing_ok=True)
                result = subprocess.run(
                    ["bash", "-euc", run], cwd=root, capture_output=True, text=True, check=False,
                    env={**env, "RUNNER_TEMP": str(root), "SOURCE_SHA": sha, "RADIO_TEST": filename},
                )
                self.assertEqual(result.returncode == 0, success, result.stderr)
                self.assertEqual(ran.read_text().splitlines() if ran.exists() else [], expected)

        # The stand-in accepts every target, and records even a rejected
        # invocation. Only the actual workflow may reject a bad manifest.
        steps = [command("Validate the station program list"), command("Build the selected station's programs")]
        opam = root / "opam"
        opam.write_text(textwrap.dedent("""\
            #!/bin/bash
            set -eu
            printf '%s\\n' "$@" > "$RUNNER_TEMP/invocation"
            shift 6
            for target in "$@"; do
              if [[ "$target" == bin/missing.exe ]]; then continue; fi
              out="_build/default/$target"
              mkdir -p "$(dirname "$out")"
              printf '#!/bin/sh\\necho "%s"\\n' "$target" > "$out"
              if [[ "$target" != bin/data.exe ]]; then chmod +x "$out"; fi
            done
        """))
        opam.chmod(0o700)
        programs = {"radio-host": "bin/host.exe", "reader": "lib/test/reader.exe"}
        # A runner may already have commands with these names. They must
        # work on the original PATH and lose to the selected build in the job.
        for name_on_path in programs:
            installed = root / name_on_path
            installed.write_text("#!/bin/sh\necho installed\n")
            installed.chmod(0o700)
        for entries, sha, builds, success in (
            ({}, head, False, False),
            ({"../bin": "bin/host.exe"}, head, False, False),
            ({"test": "../other.exe"}, head, False, False),
            (programs, "f" * 40, False, False),
            ({"first": "bin/one.exe", "reader": "bin/missing.exe"}, head, True, False),
            ({"reader": "bin/data.exe"}, head, True, False),
            (programs, head, True, True),
        ):
            with self.subTest(programs=entries, sha=sha), tempfile.TemporaryDirectory() as tmp:
                manifest.write_text(json.dumps({"executables": entries}))
                options = {**env, "PATH": f"{root}{os.pathsep}{env['PATH']}", "RUNNER_TEMP": tmp, "SOURCE_SHA": sha}
                result = subprocess.run(["bash", "-euc", "\n".join(steps)], cwd=root, capture_output=True,
                                        text=True, env=options)
                invocation = Path(tmp) / "invocation"
                self.assertEqual(invocation.exists(), builds, result.stderr)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                if not success:
                    continue
                self.assertEqual(invocation.read_text().splitlines(),
                                 ["exec", "--", "dune", "build", "--root", ".", *programs.values()])
                for installed_name in programs:
                    self.assertEqual(subprocess.check_output([installed_name], cwd=root, env=options,
                                                             text=True).strip(), "installed")
                # Exercise the job's test PATH in a new process, including the
                # difference between the manifest name and Dune's file name.
                (tests / name).write_text(textwrap.dedent('''
                    import subprocess
                    import unittest
                    class Commands(unittest.TestCase):
                        def test_tools(self):
                            for tool, target in (("radio-host", "bin/host.exe"), ("reader", "lib/test/reader.exe")):
                                self.assertEqual(subprocess.check_output([tool], text=True).strip(), target)
                '''))
                (Path(tmp) / "radio-venv").symlink_to(python.parent.parent)
                selected = subprocess.run(["bash", "-euc", command("Run the selected radio tests without skips")],
                                          cwd=root, capture_output=True, text=True,
                                          env={**options, "RADIO_PROGRAMS": "true", "RADIO_TEST": name})
                self.assertEqual(selected.returncode, 0, selected.stderr)


class RunnerTests(unittest.TestCase):
    def test_only_the_selected_directory_supplies_sibling_fixtures(self) -> None:
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        tests = root / "tests"
        tests.mkdir()
        (root / "ambient_only.py").write_text("raise AssertionError('ambient import')\n")
        (tests / "fixture_one.py").write_text("VALUE = 2\n")
        (tests / "fixture_two.py").write_text("VALUE = 3\n")
        suite = tests / "test_example.py"
        suite.write_text(textwrap.dedent("""
            import unittest
            from fixture_one import VALUE

            class Siblings(unittest.TestCase):
                def test_late_import(self):
                    import fixture_two
                    self.assertEqual(VALUE + fixture_two.VALUE, 5)
                    with self.assertRaises(ModuleNotFoundError):
                        import ambient_only
        """))
        run = subprocess.run([sys.executable, "-I", str(RUNNER), str(suite.relative_to(root))],
                             cwd=root, env={**os.environ, "PYTHONPATH": str(root)}, text=True, capture_output=True)
        self.assertEqual(run.returncode, 0, run.stderr)

    def run_suite(self, body: str, *allowed: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test_sample.py"
            path.write_text(body)
            flags = [arg for test in allowed for arg in ("--allow-skip", test)]
            return subprocess.run([sys.executable, "-I", str(RUNNER), str(path), *flags],
                                  capture_output=True, text=True, timeout=60, check=False)

    def test_a_skip_nobody_named_fails_and_names_the_test(self) -> None:
        run = self.run_suite(SUITE)
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("skipped without --allow-skip: Sample.test_skips: a program is missing", run.stderr)

    def test_a_named_skip_passes(self) -> None:
        run = self.run_suite(SUITE, "Sample.test_skips")
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_a_skip_in_a_skipped_class_fails(self) -> None:
        body = 'import unittest\n\n@unittest.skipIf(True, "a package is missing")\nclass Sample(unittest.TestCase):\n    def test_x(self):\n        pass\n'
        run = self.run_suite(body)
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("Sample.test_x: a package is missing", run.stderr)

    def test_a_name_for_a_test_that_is_gone_fails(self) -> None:
        run = self.run_suite(SUITE, "Sample.test_skips", "Sample.test_removed")
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("names a test that is not in", run.stderr)

    def test_a_failure_fails(self) -> None:
        run = self.run_suite(SUITE.replace("pass", "self.fail('broken')"), "Sample.test_skips")
        self.assertEqual(run.returncode, 1, run.stderr)

    def test_zero_tests_fails(self) -> None:
        run = self.run_suite("VALUE = 1\n")
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("no tests ran in", run.stderr)


if __name__ == "__main__":
    unittest.main()
