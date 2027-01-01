#!/usr/bin/env python3
"""Which engine scripts/remote-ssh/build-shim.sh builds the guest shim in, and
what it asks of it. The engines, uname and file are stand-ins."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
HELPER = (REPO / "bin/deployment_preflight_helper.exe").resolve()
SOURCES = ("dune-project", "masc.opam.locked", "lib/build_commit/probe-commit.sh",
           "scripts/remote-ssh/build-shim.sh", "scripts/remote-ssh/Dockerfile.shim-builder")
SHIM = b"the shim the engine built"

# One line of JSON per call: the engine's name, its arguments and the recipe a
# build was given, on stdin or in the directory that ends the command. An image
# is there once <engine>-has-image exists, which a build makes. A run writes
# the shim where /out is mounted. No engine answers while "stopped" exists.
ENGINE = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
here, name, args = Path(__file__).parent, Path(__file__).name, sys.argv[1:]
image, call = here / (name + "-has-image"), {"engine": name, "args": args}
if args[0] == "build":
    call["recipe"] = sys.stdin.read() if args[-1] == "-" else (Path(args[-1]) / "Dockerfile").read_text()
with (here / "calls").open("a") as calls:
    calls.write(json.dumps(call) + "\\n")
if (here / "stopped").exists():
    sys.exit(1)
if args[0] == "image":
    sys.exit(0 if image.exists() else 1)
if args[0] == "build":
    if (here / "build-fails").exists():
        sys.exit(7)
    image.touch()
if args[0] == "run":
    out = next(a[:-len(":/out")] for a in args if a.endswith(":/out"))
    (Path(out) / "masc-exec-shim-linux-arm64.partial").write_bytes(%r)
""" % SHIM


class BuildShimEngine(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.repo, self.hooks, self.scratch = root / "checkout", root / "hooks", root / "scratch"
        for directory in (self.repo, self.hooks, self.scratch):
            directory.mkdir()
        for name in SOURCES:
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / name, self.repo / name)
        git = ["git", "-C", str(self.repo), "-c", "core.hooksPath=/dev/null", "-c", "user.name=Fixture",
               "-c", "user.email=fixture@example.invalid"]
        for command in (["init", "-q"], ["add", "."], ["commit", "-qm", "fixture"]):
            subprocess.run([*git, *command], check=True)
        for engine in ("container", "docker"):
            self.hook(engine, ENGINE)
        self.hook("file", "#!/bin/sh\necho 'ELF 64-bit LSB executable, statically linked'\n")

    def hook(self, name, text):
        (self.hooks / name).write_text(text)
        (self.hooks / name).chmod(0o755)

    def build(self, system, *more):
        self.hook("uname", f"#!/bin/sh\necho {system}\n")
        env = dict(os.environ, PATH=f"{self.hooks}{os.pathsep}{os.environ['PATH']}", TMPDIR=str(self.scratch))
        return subprocess.run(["bash", "scripts/remote-ssh/build-shim.sh", "--arch", "arm64", "--out", "out", *more],
                              cwd=self.repo, env=env, text=True, capture_output=True)

    def calls(self, verb):
        lines = [json.loads(line) for line in (self.hooks / "calls").read_text().splitlines()]
        return [call for call in lines if call["args"][0] == verb]

    def engines(self):
        return {json.loads(line)["engine"] for line in (self.hooks / "calls").read_text().splitlines()}

    def built(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.repo / "out/masc-exec-shim-linux-arm64").read_bytes(), SHIM)

    def recipe(self):
        return (self.repo / "scripts/remote-ssh/Dockerfile.shim-builder").read_text()

    def test_a_mac_prepares_the_image_and_builds_in_apple_container(self):
        self.built(self.build("Darwin", "--dns", "192.0.2.53"))
        self.assertEqual(self.engines(), {"container"})
        [image] = self.calls("build")
        self.assertEqual(image["recipe"], self.recipe())
        self.assertEqual(image["args"][image["args"].index("--dns") + 1], "192.0.2.53")
        # Apple Container 1.8 and older never end a quiet build.
        self.assertNotIn("--quiet", image["args"])
        [run] = self.calls("run")
        self.assertIn(image["args"][image["args"].index("--tag") + 1], run["args"])
        self.assertEqual(list(self.scratch.iterdir()), [])

    def test_a_mac_reuses_the_image_it_has(self):
        (self.hooks / "container-has-image").touch()
        self.built(self.build("Darwin"))
        self.assertEqual(self.calls("build"), [])
        self.assertEqual(self.engines(), {"container"})

    def test_linux_builds_in_docker(self):
        self.built(self.build("Linux", "--dns", "192.0.2.53"))
        self.assertEqual(self.engines(), {"docker"})
        [image] = self.calls("build")
        self.assertEqual(image["recipe"], self.recipe())
        self.assertNotIn("--dns", image["args"])

    def test_an_image_that_cannot_be_prepared_leaves_no_shim(self):
        for system in ("Darwin", "Linux"):
            with self.subTest(system=system):
                (self.hooks / "build-fails").touch()
                self.assertEqual(self.build(system).returncode, 7)
                self.assertEqual(self.calls("run"), [])
                self.assertFalse((self.repo / "out/masc-exec-shim-linux-arm64").exists())
                self.assertEqual(list(self.scratch.iterdir()), [])

    def test_an_engine_that_does_not_answer_is_asked_for_nothing(self):
        for system, engine in (("Darwin", "container"), ("Linux", "docker")):
            for more in ((), ("--check-engine",)):
                with self.subTest(system=system, more=more):
                    (self.hooks / "calls").unlink(missing_ok=True)
                    (self.hooks / "stopped").touch()
                    self.assertEqual(self.build(system, *more).returncode, 1)
                    self.assertEqual(self.engines(), {engine})
                    self.assertEqual(self.calls("image") + self.calls("build") + self.calls("run"), [])

    def test_checking_the_engine_builds_nothing(self):
        for system in ("Darwin", "Linux"):
            with self.subTest(system=system):
                result = self.build(system, "--check-engine")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.calls("image") + self.calls("build") + self.calls("run"), [])
                self.assertFalse((self.repo / "out").exists())


class WorkspaceNameserver(unittest.TestCase):
    def nameserver(self, value):
        with tempfile.TemporaryDirectory() as workspace:
            config = Path(workspace) / ".masc/config"
            config.mkdir(parents=True)
            (config / "runtime.toml").write_text(f'[sandbox]\nmicrovm_dns = "{value}"\n')
            return subprocess.run([str(HELPER), "microvm-dns", "--base-path", workspace],
                                  text=True, capture_output=True)

    def test_the_helper_prints_the_address_the_workspace_names(self):
        answer = self.nameserver("192.0.2.53")
        self.assertEqual((answer.returncode, answer.stdout), (0, "192.0.2.53\n"), answer.stderr)

    def test_an_address_a_vm_cannot_reach_is_no_answer(self):
        answer = self.nameserver("127.0.0.1")
        self.assertNotEqual(answer.returncode, 0)
        self.assertEqual(answer.stdout, "")
        self.assertIn("sandbox.microvm_dns", answer.stderr)


if __name__ == "__main__":
    unittest.main()
