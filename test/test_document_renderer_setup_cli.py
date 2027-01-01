#!/usr/bin/env python3
"""`masc document-renderer-setup`: which engine it asks, by the workspace it is given.

The engines are stand-ins that record that they were asked and then fail, so no image is built.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

MASC = Path(sys.argv.pop(1)).resolve()

RUNTIME_TOML = """[providers."deepseek"]
display-name = "Fixture HTTP (deepseek)"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers."deepseek".credentials]
type = "inline"
value = "previous-fixture-key"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
[sandbox]
document_renderer_runtime = "apple_container"
microvm_dns = "192.0.2.53"
"""


class DocumentRendererSetupCommand(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        for folder in ("home", "engines", "elsewhere"):
            (self.root / folder).mkdir()
        for engine in ("docker", "container"):
            program = self.root / "engines" / engine
            program.write_text(f"""#!/bin/sh
echo {engine} >> '{self.root}/asked'
[ "$1" != build ] || printf '%s\\n' "$@" > '{self.root}/build'
exit 1
""")
            program.chmod(0o755)

    def setup_document_renderer(self, *arguments):
        """The exit status, what was said, and the engines that were asked."""
        result = subprocess.run(
            [str(MASC), "document-renderer-setup", *arguments], cwd=self.root / "elsewhere",
            env={"HOME": str(self.root / "home"), "PATH": f"{self.root}/engines:/usr/bin:/bin"},
            capture_output=True, text=True)
        asked = self.root / "asked"
        return result.returncode, result.stderr, set(asked.read_text().split()) if asked.exists() else set()

    def test_the_engine_and_its_nameserver_are_the_ones_the_workspace_names(self):
        config = self.root / "workspace/.masc/config"
        config.mkdir(parents=True)
        (config / "runtime.toml").write_text(RUNTIME_TOML)
        _, said, asked = self.setup_document_renderer("--base-path", str(self.root / "workspace"))
        self.assertEqual(asked, {"container"}, said)
        build = (self.root / "build").read_text().splitlines()
        self.assertEqual(build[build.index("--dns") + 1], "192.0.2.53")

    def test_a_mistyped_workspace_builds_nothing(self):
        for label, path in (("no folder", self.root / "workspcae"), ("no workspace", self.root / "elsewhere")):
            with self.subTest(label):
                status, said, asked = self.setup_document_renderer("--base-path", str(path))
                self.assertNotEqual(status, 0)
                self.assertIn(str(path), said)
                self.assertEqual(asked, set())

    def test_without_a_workspace_the_shipped_engine_is_asked(self):
        _, said, asked = self.setup_document_renderer()
        self.assertEqual(len(asked), 1, said)


if __name__ == "__main__":
    unittest.main()
