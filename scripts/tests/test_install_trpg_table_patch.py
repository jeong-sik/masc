"""Tests for the Patchbay patch scripts/install-trpg-table.py writes with
scripts/lib/trpg_table_patch.py: the script's own patch follows a new plan, an edit does not."""

import tomllib

from trpg_table_install_case import InstallCase


class Install(InstallCase):
    def test_player_is_a_keeper_name_and_need_not_be_a_slug(self):
        players = ["owner.with.internal.dots", "table_player", "game.in.progress", "r" * 128]
        for name in players:
            self.keeper(name)
        arguments = [arg for name in players for arg in ("--player", name)]
        result = self.run_script("--write", *arguments)
        self.assertEqual(result.returncode, 0, result.stderr)
        patch = tomllib.loads((self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8"))
        self.assertEqual([cable["to"] for cable in patch["cables"]], [f"keeper:{n}.in.inbox" for n in players])

    def test_invalid_or_reserved_player_never_creates_a_patch(self):
        for name in ("Upper", ".", "..", "tool_usage", ".shutdown-operations", ".configuration-removals", "r" * 129):
            with self.subTest(name=name):
                result = self.run_script("--write", "--player", name)
                self.assertEqual(result.returncode, 1)
                self.assertIn("Invalid Keeper name", result.stderr)
        self.assertFalse((self.config / "patches").exists())

    def test_write_without_a_player_says_that_no_patch_was_written(self):
        result = self.run_script("--write")
        self.assertEqual(result.returncode, 0)
        self.assertIn("No patch written: pass --player", result.stderr)
        self.assertNotIn(f"Patch {self.config}/patches/trpg-table.toml", result.stderr)
        self.assertFalse((self.config / "patches").exists())
        self.assertTrue(self.declaration()[0].is_file())

    def test_a_player_added_later_replaces_the_patch_this_script_wrote(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        self.keeper("kiri")
        plan = self.run_script("--player", "brin", "--player", "kiri")
        self.assertEqual((plan.returncode, plan.stderr), (0, ""))
        self.assertIn("(changed)", plan.stdout)
        self.assertEqual(self.run_script("--player", "brin", "--player", "kiri", "--write").returncode, 0)
        patch = tomllib.loads((self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8"))
        self.assertEqual([cable["id"] for cable in patch["cables"]], ["scene-to-brin", "scene-to-kiri"])
        after = self.run_script("--player", "brin", "--player", "kiri")
        self.assertEqual((after.returncode, "(changed)" in after.stdout), (0, False))

    def test_update_existing_with_players_refreshes_the_patch_this_script_wrote(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        self.keeper("kiri")
        result = self.run_script("--update-existing", "--player", "brin", "--player", "kiri")
        self.assertEqual(result.returncode, 0)
        self.assertEqual([line for line in result.stderr.splitlines() if line.startswith(("Patch", "Updated", "Declaration"))],
                         [f"Patch {self.config}/patches/trpg-table.toml"])
        patch = tomllib.loads((self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8"))
        self.assertEqual([cable["id"] for cable in patch["cables"]], ["scene-to-brin", "scene-to-kiri"])

    def test_a_patch_someone_edited_is_refused_but_the_plan_still_prints(self):
        self.keeper("brin")
        patch = self.config / "patches" / "trpg-table.toml"
        patch.parent.mkdir()
        patch.write_text('[patch]\nname = "TRPG table"\nenabled = true\n\n[[cables]]\nid = "scene-to-brin"\n'
                         'from = "addon:trpg-table/trpg-table.out.scene"\nto = "keeper:brin.in.inbox"\n'
                         'wake = "at_tick"\nwhen = "any"\nexclude_actor = false\n', encoding="utf-8")
        plan = self.run_script("--player", "brin")
        self.assertEqual(plan.returncode, 1)
        self.assertIn("# Would be refused: Refusing to replace a patch that differs from this plan", plan.stdout)
        self.assertIn('to = "keeper:brin.in.inbox"', plan.stdout)
        result = self.run_script("--player", "brin", "--write")
        self.assertEqual(result.returncode, 1)
        self.assertIn('wake = "at_tick"', patch.read_text(encoding="utf-8"))
        self.assertFalse((self.workspace / "packages").exists())

    def test_a_patch_the_operator_turned_off_stays_off(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        patch = self.config / "patches" / "trpg-table.toml"
        patch.write_text(patch.read_text(encoding="utf-8").replace("enabled = true", "enabled = false"),
                         encoding="utf-8")
        self.keeper("kiri")
        self.assertEqual(self.run_script("--player", "brin", "--player", "kiri", "--write").returncode, 0)
        text = patch.read_text(encoding="utf-8")
        self.assertIn("enabled = false", text)
        self.assertEqual(text.count("[[cables]]"), 2)

    def test_a_run_id_that_would_move_the_addresses_is_refused_and_the_default_keeps_the_declared_one(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--run-id", "table", "--player", "brin", "--write").returncode, 0)
        self.assertEqual(self.declaration()[1]["run_id"], "table")
        other = self.run_script("--run-id", "trpg-table", "--player", "brin", "--write")
        self.assertEqual(other.returncode, 1)
        self.assertIn("has run_id 'table'", other.stderr)
        self.assertIn("--run-id 'trpg-table' would move its Patchbay addresses", other.stderr)
        plan = self.run_script("--player", "brin")
        self.assertEqual((plan.returncode, plan.stderr), (0, ""))
        self.assertEqual(plan.stdout.count('from = "addon:table/trpg-table.out.scene"'), 1)

    def test_a_keeper_named_twice_gets_one_cable(self):
        self.keeper("brin")
        result = self.run_script("--player", "brin", "--player", "brin", "--write")
        self.assertEqual(result.returncode, 0, result.stderr)
        text = (self.config / "patches" / "trpg-table.toml").read_text(encoding="utf-8")
        self.assertEqual((text.count("[[cables]]"), text.count('id = "scene-to-brin"')), (1, 1))
        self.assertEqual(self.run_script("--player", "brin").returncode, 0)

    def test_a_table_someone_added_to_the_patch_is_not_dropped(self):
        self.keeper("brin")
        self.assertEqual(self.run_script("--player", "brin", "--write").returncode, 0)
        patch = self.config / "patches" / "trpg-table.toml"
        patch.write_text(patch.read_text(encoding="utf-8")
                         + '\n[utilities]\nid = "gate"\nkind = "gate"\ngate = "true"\n', encoding="utf-8")
        result = self.run_script("--player", "brin", "--write")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Refusing to replace a patch that differs from this plan", result.stderr)
        self.assertIn('[utilities]', patch.read_text(encoding="utf-8"))


if __name__ == "__main__":
    import unittest
    unittest.main()
