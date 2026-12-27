"""Unit tests for safe release retention/GC and `.previous` cleanup in scripts/install-radio.py."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def _load_installer():
    spec = importlib.util.spec_from_file_location("install_radio", ROOT / "scripts" / "install-radio.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


installer = _load_installer()


def _digest(seed: int) -> str:
    return f"{seed:064x}"


def _make_release(parent: Path, seed: int, mtime: int, *, file_name: str = "lane.toml") -> Path:
    d = parent / _digest(seed)
    d.mkdir(parents=True, mode=0o700)
    (d / file_name).write_text(f"# release {seed}\n", encoding="utf-8")
    os.utime(d, (mtime, mtime))
    return d


class ReleaseGcTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.workspace = self.base / ".masc"
        self.packages = self.workspace / "packages"
        self.published = self.packages / ".radio.published"
        self.published.mkdir(parents=True, mode=0o700)
        self.config_dir = self.workspace / "config"
        (self.config_dir / "lane-addons").mkdir(parents=True, mode=0o700)
        self.declaration = self.config_dir / "lane-addons" / "radio.toml"

    def _write_decl(self, manifest_path: Path):
        self.declaration.write_text(
            f'id = "radio"\nrun_id = "radio"\noperator_authority = true\nmanifest_path = "{manifest_path}"\n',
            encoding="utf-8",
        )
        self.declaration.chmod(0o600)

    def test_validate_keep_releases(self):
        self.assertEqual(installer._validate_keep_releases(1), 1)
        self.assertEqual(installer._validate_keep_releases(3), 3)
        for bad in (0, -1, True, False, "3"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                installer._validate_keep_releases(bad)

    def test_gc_retains_newest_n_active_and_symlink_targets(self):
        for seed in range(1, 7):
            _make_release(self.published, seed, mtime=1_700_000_000 + seed * 10)
        # Non-hash directory and regular file must never be pruned.
        non_hash = self.published / "notes"
        non_hash.mkdir()
        marker = self.published / "keep.txt"
        marker.write_text("keep", encoding="utf-8")
        # Symlink inside releases_dir targeting older release 1.
        (self.published / "pinned").symlink_to(_digest(1))
        # Symlink in parent directory targeting file inside older release 2.
        (self.packages / "radio-alt").symlink_to(f".radio.published/{_digest(2)}/lane.toml")
        # Symlink disguised as a 64-hex name must never be removed.
        fake_hex_link = self.published / _digest(99)
        fake_hex_link.symlink_to(_digest(6))
        # Active manifest points to older release 3 via packages/radio symlink.
        (self.packages / "radio").symlink_to(".radio.published")
        active_manifest = self.packages / "radio" / _digest(3) / "lane.toml"

        removed, errors = installer._gc_releases(
            self.published, keep=2, active_manifest=active_manifest,
        )
        self.assertEqual(errors, [])
        # Newest 2 (5, 6) + active (3) + symlinks (1, 2) retained; only 4 pruned.
        self.assertEqual(removed, [_digest(4)])
        for kept in (1, 2, 3, 5, 6):
            self.assertTrue((self.published / _digest(kept)).is_dir())
        self.assertFalse((self.published / _digest(4)).exists())
        self.assertTrue(non_hash.is_dir())
        self.assertTrue(marker.is_file())
        self.assertTrue(fake_hex_link.is_symlink())

    def test_receiver_startup_link_still_points_to_its_entry_after_multiple_publishes(self):
        startup = self.packages / ".radio.receiver"
        first = _make_release(self.published, 1, 1, file_name="public_receiver.py")
        startup.symlink_to(first, target_is_directory=True)
        for generation in range(2, installer.DEFAULT_KEEP_RELEASES + 4):
            newest = _make_release(self.published, generation, generation)
            _, errors = installer._gc_releases(self.published, active_manifest=newest / "lane.toml")
            self.assertEqual(errors, [])
        self.assertFalse((self.published / _digest(2)).exists(), "the unreferenced release should be pruned")
        self.assertTrue((startup / "public_receiver.py").samefile(first / "public_receiver.py"))

    def test_gc_skips_foreign_uid_directories_and_symlinked_root(self):
        old_dir = _make_release(self.published, 1, mtime=1_700_000_010)
        _make_release(self.published, 2, mtime=1_700_000_020)
        _make_release(self.published, 3, mtime=1_700_000_030)

        with patch.object(installer.os, "geteuid", return_value=os.geteuid() + 1):
            # Releases root itself appears owned by another uid.
            removed, errors = installer._gc_releases(self.published, keep=1)
        self.assertEqual((removed, errors), ([], []))
        self.assertTrue(old_dir.is_dir())

        real_scandir = os.scandir
        target_name = _digest(1)

        class ForeignEntry:
            def __init__(self, wrapped):
                self._wrapped = wrapped
                self.name = wrapped.name
                self.path = wrapped.path

            def stat(self, *, follow_symlinks=True):
                st = self._wrapped.stat(follow_symlinks=follow_symlinks)
                if self.name == target_name:
                    return os.stat_result((
                        st.st_mode, st.st_ino, st.st_dev, st.st_nlink,
                        st.st_uid + 1, st.st_gid, st.st_size,
                        st.st_atime, st.st_mtime, st.st_ctime,
                    ))
                return st

            def is_symlink(self):
                return self._wrapped.is_symlink()

            def __getattr__(self, name):
                return getattr(self._wrapped, name)

        class ForeignScan:
            def __init__(self, path):
                self._cm = real_scandir(path)

            def __enter__(self):
                return [ForeignEntry(e) for e in self._cm.__enter__()]

            def __exit__(self, *args):
                return self._cm.__exit__(*args)

        def scandir_published(p):
            if isinstance(p, (str, os.PathLike)) and Path(p) == self.published:
                return ForeignScan(p)
            return real_scandir(p)

        with patch.object(installer.os, "scandir", side_effect=scandir_published):
            removed, errors = installer._gc_releases(self.published, keep=1)
        self.assertEqual(errors, [])
        self.assertEqual(removed, [_digest(2)])
        self.assertTrue(old_dir.is_dir())

        # Symlinked releases_dir root is never pruned.
        link_root = self.packages / "alias-releases"
        link_root.symlink_to(".radio.published")
        removed, errors = installer._gc_releases(link_root, keep=1)
        self.assertEqual((removed, errors), ([], []))

    def test_cleanup_previous_archive_safety_guards(self):
        public = self.packages / "radio"
        archive = self.packages / ".radio.previous"
        _make_release(self.published, 10, mtime=1_700_000_100)
        self._write_decl(self.published / _digest(10) / "lane.toml")

        # When packages/radio points to .radio.previous, keep .radio.previous.
        archive.mkdir(mode=0o700)
        (archive / "old.txt").write_text("keep", encoding="utf-8")
        public.symlink_to(".radio.previous")
        self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_dir())

        # Repoint packages/radio -> .radio.published, but another symlink points into .radio.previous.
        public.unlink()
        public.symlink_to(".radio.published")
        other = self.packages / "other-ref"
        other.symlink_to(".radio.previous/old.txt")
        self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_dir())
        other.unlink()

        # Declaration pointing into .radio.previous keeps it.
        self._write_decl(archive / _digest(10) / "lane.toml")
        self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_dir())

        # Unparseable declaration keeps it.
        self.declaration.write_text("not = [valid\n", encoding="utf-8")
        self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_dir())

        # Foreign uid keeps it.
        self._write_decl(self.published / _digest(10) / "lane.toml")
        with patch.object(installer.os, "geteuid", return_value=os.geteuid() + 1):
            self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_dir())

        # Self-symlink (pending adoption) is never removed.
        shutil.rmtree(archive)
        archive.symlink_to(archive.name)
        self.assertFalse(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertTrue(archive.is_symlink())
        archive.unlink()

        # Real unreferenced owner-owned .radio.previous is removed once radio -> .radio.published.
        archive.mkdir(mode=0o700)
        (archive / "old.txt").write_text("stale", encoding="utf-8")
        self.assertTrue(installer._cleanup_previous_archive(self.packages, "radio", self.published, self.declaration))
        self.assertFalse(archive.exists())

    def test_prune_after_promotion_covers_published_and_public_receiver_releases(self):
        data_dir = self.workspace / "station-data"
        pub_releases = data_dir / "public-receiver" / "releases"
        pub_releases.mkdir(parents=True, mode=0o700)
        for seed in range(1, 6):
            _make_release(self.published, seed, mtime=1_700_000_000 + seed * 10)
            _make_release(pub_releases, seed + 100, mtime=1_700_000_000 + seed * 10, file_name="public_receiver.py")
        # Symlink in data_dir protects older public-receiver release 101.
        (data_dir / "live-receiver").symlink_to(f"public-receiver/releases/{_digest(101)}")
        (self.packages / "radio").symlink_to(".radio.published")
        stale_prev = self.packages / ".radio.previous"
        stale_prev.mkdir(mode=0o700)
        self._write_decl(self.published / _digest(5) / "lane.toml")

        summary = installer._prune_after_promotion(
            workspace=self.workspace,
            installation="radio",
            releases=self.published,
            declaration=self.declaration,
            active_digest=_digest(5),
            data_dir=data_dir,
            keep_releases=2,
        )
        self.assertEqual(summary["errors"], [])
        self.assertTrue(summary["previous_archive_removed"])
        self.assertFalse(stale_prev.exists())
        self.assertEqual(sorted(summary["pruned_releases"][str(self.published)]), [_digest(1), _digest(2), _digest(3)])
        self.assertEqual(sorted(summary["pruned_releases"][str(pub_releases)]), [_digest(102), _digest(103)])
        self.assertTrue((pub_releases / _digest(101)).is_dir())
        self.assertTrue((pub_releases / _digest(104)).is_dir())
        self.assertTrue((pub_releases / _digest(105)).is_dir())

    def test_cli_dry_run_does_not_prune_and_publish_prunes(self):
        repo = self.base / "source"
        (repo / "scripts/lib").mkdir(parents=True)
        shutil.copyfile(ROOT / "scripts/install-radio.py", repo / "scripts/install-radio.py")
        for name in ("stable_executable.py", "radio-source-id.sh"):
            shutil.copyfile(ROOT / "scripts/lib" / name, repo / "scripts/lib" / name)
        shutil.copytree(ROOT / "addons/radio", repo / "addons/radio",
                        ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copyfile(ROOT / "addons/protocol.py", repo / "addons/protocol.py")
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")

        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "user.name=Radio", "-c", "user.email=radio@example.invalid",
                 "-c", "commit.gpgsign=false", *args],
                cwd=repo, env=env, text=True,
            ).strip()

        git("init", "-q", "-b", "main")
        git("config", "maintenance.auto", "false")
        git("add", ".")
        git("commit", "-qm", "Radio release")
        git("clone", "-q", "--bare", ".", str(self.base / "remote.git"))
        git("remote", "add", "origin", str(self.base / "remote.git"))

        data_dir = self.workspace / "station-data"
        data_dir.mkdir(mode=0o700)
        station_toml = data_dir / "station.toml"
        station_toml.write_text('[participants]\nhosts = ["dj"]\n', encoding="utf-8")
        station_toml.chmod(0o600)
        pub_releases = data_dir / "public-receiver" / "releases"
        pub_releases.mkdir(parents=True, mode=0o700)
        for seed in range(1, 5):
            _make_release(self.published, seed, mtime=1_700_000_000 + seed * 10)
            _make_release(pub_releases, seed + 50, mtime=1_700_000_000 + seed * 10, file_name="public_receiver.py")
        (self.packages / "radio").symlink_to(".radio.published")
        stale_prev = self.packages / ".radio.previous"
        stale_prev.mkdir(mode=0o700)

        cmd = [
            sys.executable, "-B", str(repo / "scripts/install-radio.py"),
            "--base-path", str(self.base), "--masc-port", "8935",
            "--data-dir", str(data_dir), "--keep-releases", "2",
        ]
        bad = subprocess.run([*cmd[:-1], "0"], cwd=self.base, env=env, capture_output=True, text=True)
        self.assertNotEqual(bad.returncode, 0)

        dry = subprocess.run([*cmd, "--dry-run"], cwd=self.base, env=env, capture_output=True, text=True)
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertTrue(stale_prev.is_dir())
        self.assertTrue((self.published / _digest(1)).is_dir())
        self.assertTrue((pub_releases / _digest(51)).is_dir())

        pub = subprocess.run(cmd, cwd=self.base, env=env, capture_output=True, text=True)
        self.assertEqual(pub.returncode, 0, pub.stderr)
        summary = json.loads(pub.stdout)
        self.assertTrue(summary["gc"]["previous_archive_removed"])
        self.assertFalse(stale_prev.exists())
        self.assertFalse((self.published / _digest(1)).exists())
        self.assertFalse((self.published / _digest(2)).exists())
        self.assertFalse((self.published / _digest(3)).exists())
        self.assertTrue((self.published / _digest(4)).is_dir())
        self.assertTrue((self.published / summary["digest"]).is_dir())
        self.assertFalse((pub_releases / _digest(51)).exists())
        self.assertFalse((pub_releases / _digest(52)).exists())
        self.assertTrue((pub_releases / _digest(53)).is_dir())
        self.assertTrue((pub_releases / _digest(54)).is_dir())

    def test_render_manifest_preserves_subtable_id_and_command(self):
        import tomllib

        sample = (
            'id = "radio"\n'
            'command = ["python3", "worker.py"]\n\n'
            "[outputs.main]\n"
            'id = "keep-subtable-id"\n'
            'command = ["keep-subtable-cmd"]\n'
        )
        rendered = installer._render_manifest(
            source=sample,
            installation="radio-custom",
            python_bin="/usr/bin/python3",
            base_path=Path("/tmp/base"),
            masc_port=8935,
            data_dir=None,
            music_dir=None,
            media_dir=None,
            web_port=None,
            local_port=None,
            origin=None,
            ffmpeg=None,
            elevenlabs_key_file=None,
            runtime_tts=False,
            voice_python=None,
            voice_model_dir=None,
            apple_music_token_file=None,
            spotify_toml=None,
            spotify_soloist=None,
            image_gen=None,
            video_gen=None,
            music_gen=None,
            local_audio=False,
            local_channel=None,
            no_youtube=False,
            extra_outputs="",
        )
        parsed = tomllib.loads(rendered)
        self.assertEqual(parsed["id"], "radio-custom")
        self.assertEqual(parsed["command"][0], "/usr/bin/python3")
        self.assertEqual(parsed["outputs"]["main"]["id"], "keep-subtable-id")
        self.assertEqual(parsed["outputs"]["main"]["command"], ["keep-subtable-cmd"])

    def test_render_manifest_handles_multiline_strings_arrays_and_quoted_keys(self):
        import tomllib

        sample = (
            'note = """\n'
            "[not-a-table]\n"
            'id = "inside-basic-multiline"\n'
            '"""\n'
            "literal = '''\n"
            "[also-not-a-table]\n"
            'command = ["inside-literal"]\n'
            "'''\n"
            '"id" = "radio"\n'
            "'command' = [\n"
            '  "python3",\n'
            '  "worker.py",\n'
            "]\n\n"
            "[outputs.main]\n"
            'id = "keep-subtable-id"\n'
        )
        rendered = installer._render_manifest(
            source=sample,
            installation="radio",
            python_bin="/usr/bin/python3",
            base_path=Path("/tmp/base"),
            masc_port=8935,
            data_dir=None,
            music_dir=None,
            media_dir=None,
            web_port=None,
            local_port=None,
            origin=None,
            ffmpeg=None,
            elevenlabs_key_file=None,
            runtime_tts=False,
            voice_python=None,
            voice_model_dir=None,
            apple_music_token_file=None,
            spotify_toml=None,
            spotify_soloist=None,
            image_gen=None,
            video_gen=None,
            music_gen=None,
            local_audio=False,
            local_channel=None,
            no_youtube=False,
            extra_outputs="",
        )
        parsed = tomllib.loads(rendered)
        self.assertEqual(parsed["id"], "radio")
        self.assertEqual(parsed["command"][0], "/usr/bin/python3")
        self.assertIn('id = "inside-basic-multiline"', parsed["note"])
        self.assertIn('command = ["inside-literal"]', parsed["literal"])
        self.assertEqual(parsed["outputs"]["main"]["id"], "keep-subtable-id")

    def test_render_manifest_rejects_missing_root_id(self):
        sample = 'command = ["python3", "worker.py"]\n[outputs.main]\nid = "only-subtable"\n'
        with self.assertRaises(ValueError):
            installer._render_manifest(
                source=sample,
                installation="radio",
                python_bin="/usr/bin/python3",
                base_path=Path("/tmp/base"),
                masc_port=8935,
                data_dir=None,
                music_dir=None,
                media_dir=None,
                web_port=None,
                local_port=None,
                origin=None,
                ffmpeg=None,
                elevenlabs_key_file=None,
                runtime_tts=False,
                voice_python=None,
                voice_model_dir=None,
                apple_music_token_file=None,
                spotify_toml=None,
                spotify_soloist=None,
                image_gen=None,
                video_gen=None,
                music_gen=None,
                local_audio=False,
                local_channel=None,
                no_youtube=False,
                extra_outputs="",
            )

    def test_shared_stable_executable_and_radio_identifier_regex_ssot(self):
        import models
        import patchbay_signal
        import stable_executable

        ctl_spec = importlib.util.spec_from_file_location("radio_ctl", ROOT / "scripts" / "radio-ctl.py")
        assert ctl_spec is not None and ctl_spec.loader is not None
        radio_ctl = importlib.util.module_from_spec(ctl_spec)
        ctl_spec.loader.exec_module(radio_ctl)

        self.assertIs(installer._normalize_homebrew_cellar, stable_executable.normalize_homebrew_cellar)
        self.assertIs(installer._stable_executable_path, stable_executable.stable_executable_path)
        self.assertIs(patchbay_signal.SLUG_RE, models.SLUG_RE)
        self.assertIs(patchbay_signal.BINDING_SAFE_RE, models.BINDING_SAFE_RE)
        self.assertIs(radio_ctl.SLUG_RE, models.SLUG_RE)
        self.assertIs(radio_ctl.HANDLE_RE, models.HANDLE_RE)

        for valid in ("main", "late-night-2", "a" * 64):
            body = json.loads(patchbay_signal.delivery_body(
                "d1", "radio_break_due", context={"channel": valid}, script_ref=None,
            ))
            self.assertEqual(body["payload"].get("channel"), valid)
        for invalid in ("bad_slug", "bad-", "a--b", "a" * 65):
            body = json.loads(patchbay_signal.delivery_body(
                "d1", "radio_break_due", context={"channel": invalid}, script_ref=None,
            ))
            self.assertNotIn("channel", body["payload"], f"accepted invalid channel slug {invalid!r}")


if __name__ == "__main__":
    unittest.main()
