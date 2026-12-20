"""Tests for scripts/install-trpg-table.py: the declaration is written whole or not
at all, and only what this script wrote is ever replaced."""

import json
from pathlib import Path
import shlex
import subprocess
import sys
import tomllib

from trpg_table_install_case import PLAYER_SKILL, InstallCase, digest_of, package_files


class Install(InstallCase):
    def test_unavailable_patch_directory_blocks_the_plan_before_publication(self):
        self.keeper("brin")
        occupied = self.config / "patches"
        occupied.write_text("previous layout", encoding="utf-8")
        for mode in ((), ("--write",)):
            with self.subTest(mode=mode):
                result = self.run_script("--player", "brin", *mode)
                self.assertEqual(result.returncode, 1)
                self.assertIn(str(occupied), result.stderr if mode else result.stdout)
                self.assertFalse((self.workspace / "packages").exists())
                self.assertFalse((self.config / "lane-addons").exists())
        self.assertEqual(occupied.read_text(encoding="utf-8"), "previous layout")

    def test_the_plan_reports_a_package_that_publication_would_refuse(self):
        self.assertEqual(self.run_script("--write").returncode, 0)
        prompt = Path(str(self.declaration()[1]["manifest_path"])).parent / "prompts" / "narrate.md"
        prompt.write_text("Local revision", encoding="utf-8")
        refused = self.run_script("--write")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("does not match its revision", refused.stderr)
        plan = self.run_script()
        self.assertEqual((plan.returncode, plan.stderr), (1, ""))
        self.assertIn(f"Would be refused: {refused.stderr.strip()}", plan.stdout)
        self.assertEqual(prompt.read_text(encoding="utf-8"), "Local revision")

    def test_without_a_mode_nothing_is_written_and_the_plan_is_printed(self):
        undeclared = self.run_script("--player", "brin", "--player", "kiri")
        self.assertEqual((undeclared.returncode, undeclared.stderr), (1, ""))
        self.assertIn("# Would be refused: No Keeper declaration for brin, kiri under", undeclared.stdout)
        self.assertIn("masc keeper-create --base-path", undeclared.stdout)
        self.assertIn('to = "keeper:kiri.in.inbox"', undeclared.stdout)
        self.keeper("brin")
        self.keeper("kiri")
        result = self.run_script("--player", "brin", "--player", "kiri")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertNotIn("Would be refused", result.stdout)
        plan = result.stdout
        self.assertIn("Nothing is written without --write", plan)
        self.assertIn('id = "trpg-table"\nrun_id = "trpg-table"\noperator_authority = true\n', plan)
        self.assertRegex(plan, r'manifest_path = ".*packages/trpg-table/[0-9a-f]{64}/lane\.toml"')
        self.assertEqual(plan.count('from = "addon:trpg-table/trpg-table.out.scene"'), 2)
        self.assertIn("[runtime.addon_exact_lanes.trpg-table.narrate]", plan)
        self.assertEqual(self.written(), [])

    def test_write_publishes_once_and_again_changes_nothing(self):
        self.keeper("brin")
        first = self.run_script("--player", "brin", "--write")
        self.assertEqual((first.returncode, first.stderr.splitlines()[0:3]), (0, [
            f"Published {self.workspace}/packages/trpg-table/"
            + digest_of(package_files(self.repo / "addons")),
            f"Declaration {self.config}/lane-addons/trpg-table.toml",
            f"Patch {self.config}/patches/trpg-table.toml"]))
        path, parsed = self.declaration()
        self.assertEqual((parsed["id"], parsed["run_id"], parsed["operator_authority"]),
                         ("trpg-table", "trpg-table", True))
        published = Path(str(parsed["manifest_path"]))
        self.assertEqual(sorted(item.relative_to(published.parent).as_posix()
                                for item in published.parent.rglob("*") if item.is_file()),
                         sorted(package_files(self.repo / "addons")))
        patch = tomllib.loads((self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8"))
        self.assertEqual([(cable["id"], cable["from"], cable["to"], cable["wake"]) for cable in patch["cables"]],
                         [("scene-to-brin", "addon:trpg-table/trpg-table.out.scene", "keeper:brin.in.inbox", "now")])
        before = self.written()
        again = self.run_script("--player", "brin", "--write")
        self.assertEqual(again.returncode, 0)
        self.assertIn(f"Patch {self.config}/patches/trpg-table.toml (unchanged)", again.stderr)
        self.assertEqual(self.written(), before)
        self.assertEqual(len(list((self.workspace / "packages" / "trpg-table").iterdir())), 1)

    def test_a_player_without_a_keeper_declaration_stops_the_install_before_anything_is_written(self):
        self.keeper("brin")
        result = self.run_script("--player", "brin", "--player", "kiri", "--write")
        self.assertEqual(result.returncode, 1)
        self.assertIn("No Keeper declaration for kiri", result.stderr)
        self.assertIn(f"masc keeper-create --base-path {self.base} --name <keeper> --activation-mode on_demand "
                      "--sandbox-profile <docker|microvm|remote_ssh> --sandbox-image <image> "
                      "--network-mode <none|inherit|policy> ", result.stderr)
        self.assertIn(f'--skill {PLAYER_SKILL} --instructions "<what this character is and does>"', result.stderr)
        self.assertEqual(self.written(), [])

    def test_the_command_quotes_a_workspace_path_that_has_a_space(self):
        self.keeper("brin")
        spaced = self.root / "work space"
        spaced.symlink_to(self.base, target_is_directory=True)
        result = self.run_script("--player", "kiri", "--write", base=spaced)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"--base-path '{spaced}' --name <keeper>", result.stderr)
        self.assertEqual(self.written(), [])

    def test_the_hint_names_the_planned_workspace_after_a_symlink_and_parent(self):
        child = self.base / "child"
        child.mkdir()
        alias = self.root / "alias"
        alias.symlink_to(child, target_is_directory=True)
        result = self.run_script("--player", "kiri", base=alias / "..")
        self.assertEqual(result.returncode, 1)
        command = result.stdout.split("masc keeper-create ", 1)[1].splitlines()[0]
        words = shlex.split(command)
        self.assertTrue(Path(words[words.index("--base-path") + 1]).samefile(self.base))
        self.assertEqual(self.written(), [])

    def test_the_command_ends_before_any_profile_notes(self):
        result = self.run_script("--player", "kiri")
        self.assertEqual(result.returncode, 1)
        command = result.stdout.split("masc keeper-create ", 1)[1].splitlines()[0]
        self.assertEqual(shlex.split(command)[-2:], ["--instructions", "<what this character is and does>"])
        self.assertIn("--remote-endpoint", result.stdout)
        self.assertIn("--microvm-backend", result.stdout)
        self.assertEqual(self.written(), [])

    def test_with_config_dir_no_command_is_named(self):
        self.keeper("brin")
        elsewhere = self.root / "elsewhere"
        (elsewhere / "keepers").mkdir(parents=True)
        for mode in ((), ("--write",)):
            with self.subTest(mode=mode):
                result = self.run_script("--config-dir", str(elsewhere), "--player", "kiri", *mode)
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"No Keeper declaration for kiri under {elsewhere / 'keepers'}. Declare it under that "
                              "config dir: masc keeper-create writes through the running server, which does not read "
                              "--config-dir.", result.stderr if mode else result.stdout)
                self.assertNotIn("keeper-create --base-path", result.stdout + result.stderr)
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
        prompt = old / "prompts" / "narrate.md"
        self.assertTrue(prompt.read_text(encoding="utf-8").startswith("You are the game master of a tabletop"))
        (self.repo / "addons" / "trpg-table" / "prompts" / "narrate.md").write_text(
            "You are the game master.\n", encoding="utf-8")
        result = self.run_script("--update-existing")
        self.assertEqual((result.returncode, result.stderr.splitlines()[:2]), (0, [
            f"Published {old.parent}/{digest_of(package_files(self.repo / 'addons'))}",
            f"Updated {path}"]))
        after = self.declaration()[1]
        self.assertEqual({key: value for key, value in after.items() if key != "manifest_path"},
                         {key: value for key, value in before.items() if key != "manifest_path"})
        new = Path(str(after["manifest_path"])).parent
        self.assertNotEqual(new, old)
        self.assertEqual((new / "prompts" / "narrate.md").read_text(encoding="utf-8"), "You are the game master.\n")
        self.assertTrue(prompt.read_text(encoding="utf-8").startswith("You are the game master of a tabletop"))
        self.assertEqual(len(list((self.workspace / "packages" / "trpg-table").iterdir())), 2)

    def test_update_existing_lets_a_declaration_from_before_pictures_run_two_model_outputs_at_once(self):
        """A declaration the installer wrote before pictures runs one model
        output at a time, which would hold each narration behind a picture."""
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        path, before = self.declaration()
        text = path.read_text(encoding="utf-8")
        path.write_text(text.replace("max_exact_in_flight = 2\n", ""), encoding="utf-8")
        self.assertNotIn("max_exact_in_flight", self.declaration()[1])
        self.assertEqual(self.run_script("--update-existing").returncode, 0)
        after = self.declaration()[1]
        self.assertEqual(after["max_exact_in_flight"], 2)
        self.assertEqual({key: value for key, value in after.items() if key != "manifest_path"},
                         {key: value for key, value in before.items() if key != "manifest_path"})

    def test_update_existing_keeps_a_larger_number_of_model_outputs_and_raises_a_smaller_one(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        path = self.declaration()[0]
        text = path.read_text(encoding="utf-8")
        for written, kept in (("max_exact_in_flight = 4", "max_exact_in_flight = 4"),
                              ("max_exact_in_flight = 1  # one at a time", "max_exact_in_flight = 2  # one at a time"),
                              ('"max_exact_in_flight" = 1', '"max_exact_in_flight" = 2')):
            with self.subTest(written=written):
                path.write_text(text.replace("max_exact_in_flight = 2", written), encoding="utf-8")
                self.assertEqual(self.run_script("--update-existing").returncode, 0)
                after = path.read_text(encoding="utf-8")
                self.assertIn(kept + "\n", after)
                self.assertEqual(after.count("max_exact_in_flight"), 1)

    def test_update_existing_without_a_declaration_is_a_no_op(self):
        result = self.run_script("--update-existing")
        self.assertEqual((result.returncode, result.stderr, result.stdout), (0, "", ""))
        self.assertEqual(self.written(), [])

    def test_the_published_worker_runs_from_its_own_directory(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        published = Path(str(self.declaration()[1]["manifest_path"])).parent
        state = self.root / "state"   # the host names and creates this directory before it starts the worker
        state.mkdir()
        abilities = [{"ability": ability, "score": score}
                     for ability, score in {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}.items()]
        requests = "".join(json.dumps(request) + "\n" for request in (
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                        "clientInfo": {"name": "t", "version": "1"}}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "lane_act", "arguments": {
                "context": {"instance_id": "trpg-table-1", "incarnation": "trpg-table-1"}, "request_id": "open-1",
                "action": {"kind": "open", "premise": "Two thieves wake in a cell", "goal": "Get out of the cell",
                           "language": "ko", "party": [
                    {"seat": "brin", "name": "Brin", "operator": False, "abilities": abilities}]}}}}))
        # No PYTHONPATH and another working directory: the worker has only its own package beside it.
        env = {key: value for key, value in self.env.items() if key != "PYTHONPATH"}
        worker = subprocess.run([sys.executable, "-B", str(published / "server.py"), "--state-dir", str(state),
                                 "--screen-port", "0"],
                                input=requests, capture_output=True, text=True, cwd=self.root, env=env, timeout=60)
        self.assertEqual(worker.returncode, 0, worker.stderr)
        replies = [json.loads(line) for line in worker.stdout.splitlines()]
        self.assertEqual(replies[0]["result"]["serverInfo"]["name"], "masc-trpg-table")
        self.assertEqual(replies[1]["result"]["structuredContent"]["status"], "confirmed", replies[1])
        log = (state / "trpg-table" / "campaigns" / "1" / "log.jsonl").read_text(encoding="utf-8").splitlines()
        self.assertEqual([event["kind"] for event in json.loads(log[0])["events"]],
                         ["campaign_opened", "narration_requested"])
        self.assertEqual(sorted(path.name for path in published.iterdir() if path.is_dir()),
                         ["prompts", "rulesets", "schemas", "screen", "skills"])

    def test_an_unreadable_neighbour_declaration_does_not_hide_this_one(self):
        (self.config / "lane-addons").mkdir()
        (self.config / "lane-addons" / "other.toml").write_bytes(b"id = \xff\xfe")
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        own = self.config / "lane-addons" / "trpg-table.toml"
        own.write_bytes(b"id = \xff")
        result = self.run_script("--player", "brin")
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertTrue(result.stderr.startswith(f"Cannot parse {own}"), result.stderr)


if __name__ == "__main__":
    import unittest
    unittest.main()
