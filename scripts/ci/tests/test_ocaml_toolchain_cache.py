"""Exercise cache selection without restoring or writing a runner cache."""

import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

ACTION = (
    Path(__file__).resolve().parents[3]
    / ".github/actions/setup-ocaml-toolchain/action.yml"
)


class ToolchainCacheTests(unittest.TestCase):
    def test_save_requires_the_default_branch_and_run_commit(self):
        action = ACTION.read_text()
        self.assertIn(
            "DEFAULT_BRANCH_REF: ${{ github.ref == "
            "format('refs/heads/{0}', github.event.repository.default_branch) }}",
            action,
        )
        for cache in ("OCaml toolchain", "opam binary"):
            for operation, comparison, variant in (
                ("Restore", "!=", "/restore"),
                ("Restore and save", "==", ""),
            ):
                self.assertRegex(
                    action,
                    rf"(?m)^    - name: {operation} {cache} \([^\n]+\)\n"
                    rf"(?:      id: [^\n]+\n)?"
                    rf"      if: steps\.opam-toolchain-key\.outputs\.cache-save "
                    rf"{comparison} 'true'\n"
                    rf"      uses: actions/cache{variant}@",
                )

        script = textwrap.dedent(re.search(
            r"(?ms)^      id: opam-toolchain-key\n.*?^      run: \|\n"
            r"((?:^        [^\n]*\n|^\n)+)",
            action,
        )[1])
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)

        def git(*args):
            return subprocess.check_output(
                ["git", *args], cwd=root, env=env, text=True,
            ).strip()

        git("init", "-q")
        for message in ("event", "candidate"):
            git("-c", "user.name=test", "-c", "user.email=test@example.invalid",
                "commit", "--allow-empty", "-qm", message)
        event_sha = git("rev-parse", "HEAD^")
        candidate_sha = git("rev-parse", "HEAD")

        output = root / "outputs"
        for event, default_ref, checkout, run_sha, expected in (
            ("schedule", "true", event_sha, event_sha, "true"),
            ("workflow_dispatch", "true", event_sha, event_sha, "true"),
            ("workflow_dispatch", "true", candidate_sha, event_sha, "false"),
            ("workflow_dispatch", "false", event_sha, event_sha, "false"),
            ("pull_request", "false", event_sha, event_sha, "false"),
            ("schedule", "true", event_sha, "", "false"),
        ):
            with self.subTest(event=event, default_ref=default_ref, checkout=checkout, run_sha=run_sha):
                git("checkout", "--detach", "-q", checkout)
                output.write_text("")
                subprocess.run(
                    ["bash", "-euc", script], cwd=root, check=True,
                    env={
                        **env,
                        "GITHUB_EVENT_NAME": event, "DEFAULT_BRANCH_REF": default_ref,
                        "GITHUB_SHA": run_sha, "GITHUB_OUTPUT": str(output),
                        "ImageOS": "ubuntu24", "ImageVersion": "fixture",
                        "CACHE_DEPENDENCY_HASH": "fixture", "CACHE_PREFIX": "opam-",
                        "OPAM_VERSION": "2.5.0", "RUNNER_OS": "Linux",
                        "RUNNER_ARCH": "X64", "RUNNER_TOOL_CACHE": str(root),
                    },
                )
                self.assertIn(f"cache-save={expected}", output.read_text().splitlines())


if __name__ == "__main__":
    unittest.main()
