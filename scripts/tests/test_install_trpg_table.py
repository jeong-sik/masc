"""Tests for scripts/install-trpg-table.py: the package is published as it is
in the repository, and the declaration and patch are written whole or not at all."""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "install-trpg-table.py"
SPEC = importlib.util.spec_from_file_location("install_trpg_table", SCRIPT)
PACKAGE_SPEC = importlib.util.spec_from_file_location(
    "trpg_table_package", REPO / "scripts" / "lib" / "trpg_table_package.py")
assert PACKAGE_SPEC is not None and PACKAGE_SPEC.loader is not None
trpg_table_package = importlib.util.module_from_spec(PACKAGE_SPEC)
PACKAGE_SPEC.loader.exec_module(trpg_table_package)
assert SPEC is not None and SPEC.loader is not None
install_trpg_table = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(install_trpg_table)
ADDONS = REPO / "addons"
HEX = 64


class Install(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        # A copy of the repository's package and script, so a test can change the package.
        self.repo = self.root / "repo"
        shutil.copytree(ADDONS / "trpg-table", self.repo / "addons" / "trpg-table",
                        ignore=shutil.ignore_patterns("__pycache__"))
        for shared in ("protocol.py", "records.py"):
            shutil.copyfile(ADDONS / shared, self.repo / "addons" / shared)
        (self.repo / "scripts" / "lib").mkdir(parents=True)
        shutil.copyfile(SCRIPT, self.repo / "scripts" / SCRIPT.name)
        shutil.copyfile(REPO / "scripts" / "lib" / "trpg_table_package.py",
                        self.repo / "scripts" / "lib" / "trpg_table_package.py")
        self.base = self.root / "workspace"
        self.workspace = self.base / ".masc"
        self.config = self.workspace / "config"
        self.config.mkdir(parents=True)
        self.env = {key: value for key, value in os.environ.items() if key != "MASC_CONFIG_DIR"}

    def keeper(self, name: str) -> None:
        (self.config / "keepers").mkdir(exist_ok=True)
        (self.config / "keepers" / f"{name}.toml").write_text('[keeper]\nactivation_mode = "manual"\n', encoding="utf-8")

    def run_script(self, *arguments: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-B", str(self.repo / "scripts" / SCRIPT.name), "--base-path",
                               str(self.base), *arguments], capture_output=True, text=True, env=self.env, timeout=60)

    def declaration(self) -> tuple[Path, dict[str, object]]:
        path = self.config / "lane-addons" / "trpg-table.toml"
        return path, tomllib.loads(path.read_text(encoding="utf-8"))

    def written(self) -> list[str]:
        return sorted(path.relative_to(self.workspace).as_posix() for path in self.workspace.rglob("*")
                      if path.is_file() and "keepers" not in path.parts)

    def test_the_package_is_its_tree_and_the_shared_modules_its_worker_imports(self):
        files = trpg_table_package.package_files(ADDONS)
        self.assertEqual(sorted(name for name in files if "/" not in name),
                         ["action_input.py", "answers.py", "asks.py", "events.py", "flow.py", "lane.toml", "narrate.py",
                          "projection.py", "protocol.py", "records.py", "rules.py", "schemas.py", "server.py",
                          "strict.py", "table.py"])
        self.assertIn("skills/trpg-table/SKILL.md", files)
        self.assertIn("prompts/narrate.md", files)
        self.assertIn("schemas/narrate.json", files)
        self.assertFalse(any("Dockerfile" in name or "README" in name or "__pycache__" in name for name in files))

    def test_without_a_mode_nothing_is_written_and_the_plan_is_printed(self):
        result = self.run_script("--player", "brin", "--player", "kiri")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        plan = result.stdout
        self.assertIn("Nothing is written without --write", plan)
        self.assertIn('id = "trpg-table"\nrun_id = "trpg-table"\noperator_authority = true\n', plan)
        self.assertRegex(plan, r'manifest_path = ".*packages/trpg-table/[0-9a-f]{64}/lane\.toml"')
        self.assertEqual(plan.count("from = \"addon:trpg-table/trpg-table.out.scene\""), 2)
        self.assertIn('to = "keeper:kiri.in.inbox"', plan)
        self.assertIn("[runtime.addon_exact_lanes.trpg-table.narrate]", plan)
        self.assertEqual(self.written(), [])

    def test_write_publishes_once_and_again_changes_nothing(self):
        self.keeper("brin")
        first = self.run_script("--player", "brin", "--write")
        self.assertEqual((first.returncode, first.stderr.splitlines()[0:3]), (0, [
            f"Published {self.workspace}/packages/trpg-table/"
            + trpg_table_package.digest_of(trpg_table_package.package_files(self.repo / "addons")),
            f"Declaration {self.config}/lane-addons/trpg-table.toml",
            f"Patch {self.config}/patches/trpg-table.toml"]))
        path, parsed = self.declaration()
        self.assertEqual((parsed["id"], parsed["run_id"], parsed["operator_authority"]), ("trpg-table", "trpg-table", True))
        published = Path(str(parsed["manifest_path"]))
        self.assertEqual(sorted(item.relative_to(published.parent).as_posix() for item in published.parent.rglob("*")
                                if item.is_file()),
                         sorted(trpg_table_package.package_files(self.repo / "addons")))
        patch = tomllib.loads((self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8"))
        self.assertEqual([(cable["id"], cable["from"], cable["to"], cable["wake"]) for cable in patch["cables"]],
                         [("scene-to-brin", "addon:trpg-table/trpg-table.out.scene", "keeper:brin.in.inbox", "now")])
        before = self.written()
        again = self.run_script("--player", "brin", "--write")
        self.assertEqual(again.returncode, 0)
        self.assertEqual(self.written(), before)
        self.assertEqual(len(list((self.workspace / "packages" / "trpg-table").iterdir())), 1)

    def test_a_player_without_a_keeper_declaration_stops_the_install_before_anything_is_written(self):
        self.keeper("brin")
        result = self.run_script("--player", "brin", "--player", "kiri", "--write")
        self.assertEqual(result.returncode, 1)
        self.assertIn("No Keeper declaration for kiri", result.stderr)
        self.assertEqual(self.written(), [])

    def test_a_declaration_someone_wrote_by_hand_is_not_replaced(self):
        self.keeper("brin")
        handwritten = self.config / "lane-addons" / "trpg-table.toml"
        handwritten.parent.mkdir()
        handwritten.write_text('id = "trpg-table"\nrun_id = "table"\nmanifest_path = "../elsewhere/lane.toml"\n',
                               encoding="utf-8")
        for mode in (("--write",), ("--update-existing",)):
            with self.subTest(mode=mode):
                result = self.run_script("--player", "brin", *mode)
                self.assertEqual(result.returncode, 1)
                self.assertIn("hand-written declaration", result.stderr)
        self.assertEqual(handwritten.read_text(encoding="utf-8"),
                         'id = "trpg-table"\nrun_id = "table"\nmanifest_path = "../elsewhere/lane.toml"\n')
        self.assertFalse((self.workspace / "packages").exists())

    def test_a_patch_that_differs_from_the_plan_is_not_replaced(self):
        self.keeper("brin")
        patch = self.config / "patches" / "trpg-table.toml"
        patch.parent.mkdir()
        patch.write_text('[patch]\nname = "edited by hand"\nenabled = false\n', encoding="utf-8")
        result = self.run_script("--player", "brin", "--write")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Refusing to replace a patch that differs", result.stderr)
        self.assertIn("edited by hand", patch.read_text(encoding="utf-8"))
        self.assertFalse((self.config / "lane-addons").exists())

    def test_update_existing_moves_only_the_manifest_path_to_the_new_revision(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        path, before = self.declaration()
        old = Path(str(before["manifest_path"])).parent
        (self.repo / "addons" / "trpg-table" / "prompts" / "narrate.md").write_text("You are the game master.\n",
                                                                                    encoding="utf-8")
        result = self.run_script("--update-existing")
        self.assertEqual((result.returncode, result.stderr), (0, f"Updated {path}\n"))
        after = self.declaration()[1]
        self.assertEqual({key: value for key, value in after.items() if key != "manifest_path"},
                         {key: value for key, value in before.items() if key != "manifest_path"})
        new = Path(str(after["manifest_path"])).parent
        self.assertNotEqual(new, old)
        self.assertEqual((old / "prompts" / "narrate.md").read_text(encoding="utf-8")[:16], "You are the game")
        self.assertEqual(len(list((self.workspace / "packages" / "trpg-table").iterdir())), 2)

    def test_update_existing_without_a_declaration_is_a_no_op(self):
        result = self.run_script("--update-existing")
        self.assertEqual((result.returncode, result.stderr, result.stdout), (0, "", ""))
        self.assertEqual(self.written(), [])

    def test_a_manifest_that_is_not_a_host_process_is_refused(self):
        manifest = self.repo / "addons" / "trpg-table" / "lane.toml"
        for change in ('image = "masc-lane-trpg-table:0.3.0"\n', 'command = ["python3", "-B", "server.py"]\n'):
            with self.subTest(change=change):
                original = manifest.read_text(encoding="utf-8")
                manifest.write_text(original.replace('runtime = "host_process"\n', change), encoding="utf-8")
                with self.assertRaises(ValueError):
                    trpg_table_package.package_files(self.repo / "addons")
                manifest.write_text(original, encoding="utf-8")

    def test_the_published_worker_runs_from_its_own_directory(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        published = Path(str(self.declaration()[1]["manifest_path"])).parent
        state = self.root / "state"   # the host names and creates this directory before it starts the worker
        state.mkdir()
        requests = "".join(json.dumps(request) + "\n" for request in (
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "name": "lane_act", "params": {"name": "lane_act", "arguments": {
                "context": {"instance_id": "trpg-table-1", "incarnation": "trpg-table-1"}, "request_id": "open-1",
                "action": {"kind": "open", "premise": "Two thieves wake in a cell", "language": "ko", "party": [
                    {"seat": "brin", "name": "Brin", "operator": False,
                     "abilities": {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}}]}}}}))
        # No PYTHONPATH and another working directory: the worker has only its own package beside it.
        env = {key: value for key, value in self.env.items() if key != "PYTHONPATH"}
        worker = subprocess.run([sys.executable, "-B", str(published / "server.py"), "--state-dir", str(state)],
                                input=requests, capture_output=True, text=True, cwd=self.root, env=env, timeout=60)
        self.assertEqual(worker.returncode, 0, worker.stderr)
        replies = [json.loads(line) for line in worker.stdout.splitlines()]
        self.assertEqual(replies[0]["result"]["serverInfo"]["name"], "masc-trpg-table")
        self.assertEqual(replies[1]["result"]["structuredContent"]["status"], "confirmed", replies[1])
        log = (state / "trpg-table" / "log.jsonl").read_text(encoding="utf-8").splitlines()
        self.assertEqual([event["kind"] for event in json.loads(log[0])["events"]],
                         ["campaign_opened", "narration_requested"])
        self.assertEqual(sorted(path.name for path in published.iterdir() if path.is_dir()),
                         ["prompts", "schemas", "skills"])


if __name__ == "__main__":
    unittest.main()
