"""Tests for scripts/lib/package.py: the package is published as it is
in the repository, whole, with the shared modules its worker imports beside it."""

from trpg_table_install_case import ADDONS, PLAYER_SKILL, InstallCase, imported_modules, package_files


class Install(InstallCase):
    def test_the_package_is_its_tree_and_the_shared_modules_its_worker_imports(self):
        files = package_files(ADDONS)
        self.assertEqual(sorted(name for name in files if "/" not in name),
                         ["action_input.py", "answers.py", "asks.py", "events.py", "exports.py", "flow.py", "frames.py",
                          "lane.toml", "narrate.py", "projection.py", "protocol.py", "records.py", "rules.py",
                          "schemas.py", "screen.py", "server.py", "strict.py", "table.py", "themes.py", "watch.py"])
        self.assertIn(f"skills/{PLAYER_SKILL}/SKILL.md", files)
        self.assertIn("prompts/narrate.md", files)
        self.assertIn("schemas/narrate.json", files)
        self.assertFalse(any("Dockerfile" in name or "README" in name or "__pycache__" in name for name in files))

    def test_the_player_skill_the_installer_names_is_the_one_the_package_ships(self):
        skill = package_files(ADDONS)[f"skills/{PLAYER_SKILL}/SKILL.md"].decode("utf-8")
        self.assertIn(f"name: {PLAYER_SKILL}\n", skill)

    def test_a_manifest_that_breaks_a_host_process_rule_is_refused(self):
        manifest = self.repo / "addons" / "trpg-table" / "lane.toml"
        original = manifest.read_text(encoding="utf-8")
        state_dir = '"--state-dir", "{state_dir}"'
        for broken, message in (
            (('runtime = "host_process"\n', 'image = "masc-lane-trpg-table:0.3.0"\n'), "must run as a host process"),
            ((state_dir, '"--state-dir"'), "exactly once"),
            ((state_dir, state_dir + ', "{state_dir}"'), "exactly once"),
            (("max_reply_bytes = 4194304\n", "max_reply_bytes = 4194304\ncpus = 0.5\n"), "only max_reply_bytes"),
            (('mode = "persistent"\n', 'mode = "ephemeral"\n'), "must keep persistent state"),
        ):
            with self.subTest(broken=broken[1]):
                self.assertIn(broken[0], original)
                manifest.write_text(original.replace(broken[0], broken[1]), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, message):
                    package_files(self.repo / "addons")
                manifest.write_text(original, encoding="utf-8")

    def test_a_symlink_in_the_package_is_refused_even_when_dangling(self):
        (self.repo / "addons" / "trpg-table" / "dangling.py").symlink_to(self.root / "nowhere.py")
        with self.assertRaisesRegex(ValueError, "Refusing symlinked package file"):
            package_files(self.repo / "addons")

    def test_every_module_the_worker_imports_is_published_including_what_those_import(self):
        self.assertEqual(imported_modules(
            "import json, os\nfrom pathlib import Path\nimport a.b as c\nfrom records import Log\n"
            "# import notcode\nx = 1\n"), {"json", "os", "pathlib", "a", "records"})
        addons = self.repo / "addons"
        (addons / "records.py").write_text("import protocol\n", encoding="utf-8")
        (addons / "trpg-table" / "uses_nothing.py").write_text("", encoding="utf-8")
        (addons / "trpg-table" / "only_records.py").write_text("from records import Log\n", encoding="utf-8")
        (addons / "protocol.py").write_text("import os\n", encoding="utf-8")
        files = package_files(addons)
        self.assertIn("protocol.py", files)
        self.assertNotIn("os.py", files)


if __name__ == "__main__":
    import unittest
    unittest.main()
