"""Run the macOS installer bootstrap with poisoned host Python/Brew commands."""
import os
from pathlib import Path
import shlex
import subprocess
import unittest
import test_release_dashboard_bundle as fixtures

INSTALLER = Path(__file__).resolve().parents[1] / 'scripts/install.sh'


class PortableBootstrap(unittest.TestCase):
    def setUp(self):
        self.fixture = fixtures.Distribution('test_round_trip_keeps_exact_pair_and_build_time_after_source_removal')
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        f = self.fixture
        f.arch, f.asset = 'macos-arm64', 'masc-macos-arm64'
        self.bin = f.root / 'host-bin'
        self.bin.mkdir()
        self.calls = f.root / 'forbidden-calls'
        def command(name, body):
            path = self.bin / name
            path.write_text('#!/bin/sh\n' + body + '\n')
            path.chmod(0o755)
        command('uname', 'case "$1" in -m) echo arm64 ;; *) echo Darwin ;; esac')
        command('sw_vers', 'echo "${TEST_MACOS_VERSION:-26.0}"')
        command('python3', 'exit 98')
        for name in ('brew', 'xcode-select'):
            command(name, 'echo ' + name + ' >> ' + shlex.quote(str(self.calls)) + '; exit 98')
        self.env = dict(os.environ, PATH=str(self.bin) + ':/usr/bin:/bin:/usr/sbin:/sbin', MASC_WIZARD='0')

    def run_installer(self, args, mirror=None, cwd=None, **env):
        values = dict(self.env, **env)
        if mirror is not None:
            values['MASC_RELEASE_BASE_URL'] = mirror.parent.as_uri()
        result = subprocess.run(['/bin/bash', str(INSTALLER), '--prefix', str(self.fixture.prefix),
                                 '--base-path', str(self.fixture.root / 'workspace'), *args],
                                cwd=cwd, env=values, capture_output=True, text=True, timeout=60)
        self.assertFalse(self.calls.exists(), self.calls.read_text() if self.calls.exists() else '')
        return result

    def matching_managed_binary(self):
        release = self.fixture.prefix / '.masc-releases' / ('a' * 64)
        release.mkdir(parents=True)
        binary = release / 'masc'
        binary.write_bytes(self.fixture.binary.read_bytes())
        binary.chmod(0o755)
        (self.fixture.prefix / 'masc').symlink_to(binary.resolve())

    def test_help_and_dry_run_never_launch_brew_or_xcode(self):
        for args in (['--help'], ['--dry-run', '--version', 'v9.9.9']):
            result = self.run_installer(args)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_dry_run_without_python_reports_force_and_provider_plan(self):
        binary = self.fixture.prefix / 'masc'
        binary.write_bytes(self.fixture.binary.read_bytes())
        binary.chmod(0o755)
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9', '--force', '--provider', 'codex'],
                                    MASC_WIZARD='1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('overwriting because --force is set', result.stdout + result.stderr)
        self.assertIn('[dry-run] would connect codex', result.stdout)
        self.assertIn('[dry-run] would download to', result.stdout)

    def test_dry_run_uses_available_non_system_python_for_full_planning(self):
        import sys
        marker = self.fixture.root / "python-used"
        interpreter = self.bin / "python3"
        interpreter.write_text("#!/bin/sh\necho used >> " + shlex.quote(str(marker)) +
                               "\nexec " + shlex.quote(sys.executable) + ' "$@"\n')
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9', '--no-wizard', '--no-guest-shim'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertGreater(len(marker.read_text().splitlines()), 1)
        self.assertIn('[dry-run] would install verified binary/dashboard bundle', result.stdout)

    def test_dry_run_refuses_foreign_version_without_executing_it(self):
        mirror = self.fixture.mirror()
        binary = self.fixture.prefix / 'masc'
        marker = self.fixture.root / 'foreign-executed'
        for reported in ('0.34.0', '9.9.9'):
            with self.subTest(reported=reported):
                old_bytes = ('#!/bin/sh\necho called >> ' + shlex.quote(str(marker)) +
                             '\necho ' + reported + '\n').encode()
                binary.write_bytes(old_bytes)
                binary.chmod(0o755)
                result = self.run_installer(['--dry-run', '--version', 'v9.9.9',
                                             '--no-wizard', '--no-seed', '--no-guest-shim'], mirror)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('pass --force', result.stderr)
                self.assertEqual(binary.read_bytes(), old_bytes)
                self.assertFalse(marker.exists(), 'unknown executable was started')
                self.assertFalse((self.fixture.root / 'workspace').exists())

    def test_dry_run_accepts_matching_release_without_usable_python(self):
        mirror = self.fixture.mirror()
        self.matching_managed_binary()
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9',
                                     '--no-wizard', '--no-seed', '--no-guest-shim'], mirror)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('verified release checksum; skipping download', result.stdout)

    def test_dry_run_does_not_probe_python_beside_an_unknown_symlink(self):
        foreign = self.fixture.root / 'foreign'
        (foreign / 'python/bin').mkdir(parents=True)
        (foreign / 'masc').write_text('#!/bin/sh\nexit 0\n')
        (foreign / 'masc').chmod(0o755)
        marker = self.fixture.root / 'foreign-python-executed'
        python = foreign / 'python/bin/python3'
        python.write_text('#!/bin/sh\ntouch ' + shlex.quote(str(marker)) + '\nexit 0\n')
        python.chmod(0o755)
        (self.fixture.prefix / 'masc').symlink_to(foreign / 'masc')
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9', '--force',
                                     '--no-wizard', '--no-seed', '--no-guest-shim'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(marker.exists(), 'unverified private interpreter was started')

    def test_dry_run_cannot_use_unverified_override_as_identity(self):
        mirror = self.fixture.mirror()
        (mirror / 'SHA256SUMS').unlink()
        self.matching_managed_binary()
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9', '--allow-unverified',
                                     '--no-wizard', '--no-seed', '--no-guest-shim'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('cannot verify', result.stderr)
        self.assertIn('pass --force', result.stderr)

    def test_dry_run_preserves_version_conflict(self):
        mirror = self.fixture.mirror()
        self.fixture.old()
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9', '--no-wizard'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pass --force', result.stderr)

    def test_rosetta_shell_selects_apple_silicon_build(self):
        # Under Rosetta 2 `uname -m` says x86_64; the CPU is still arm64, so the
        # arm64 build and its macOS 26 minimum apply.
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -m) echo x86_64 ;; *) echo Darwin ;; esac\n')
        (self.bin / 'sysctl').write_text('#!/bin/sh\n[ "$2" = sysctl.proc_translated ] && echo 1\n')
        (self.bin / 'sysctl').chmod(0o755)
        result = self.run_installer(['--dry-run', '--version', 'v9.9.9'], TEST_MACOS_VERSION='26.0')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('platform: masc-macos-arm64', result.stdout + result.stderr)

    def test_intel_mac_is_refused_before_release_resolution(self):
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -m) echo x86_64 ;; *) echo Darwin ;; esac\n')
        (self.bin / 'sysctl').write_text('#!/bin/sh\nexit 1\n')
        (self.bin / 'sysctl').chmod(0o755)
        result = self.run_installer([])
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('Intel Macs are not supported', result.stderr)
        self.assertNotIn('resolving latest release', result.stderr)

    def test_version_without_v_prefix_is_normalized(self):
        result = self.run_installer(['--dry-run', '--version', '9.9.9'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('version: v9.9.9', result.stdout + result.stderr)

    def test_old_macos_fails_before_download(self):
        result = self.run_installer(['--version', 'v9.9.9'], TEST_MACOS_VERSION='15.7')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('minimum macOS 26.0', result.stderr)
        self.assertIn('/releases/tag/v0.90.0', result.stderr)

    def test_offline_uninstall_needs_no_interpreter(self):
        self.fixture.old()
        result = self.run_installer(['--uninstall'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.fixture.prefix / 'masc').exists())

    def test_explicit_version_bootstraps_without_host_python(self):
        mirror = self.fixture.mirror()
        result = self.run_installer(['--version', 'v9.9.9', '--no-seed', '--no-guest-shim', '--no-wizard'], mirror)
        self.assertEqual(result.returncode, 0, result.stderr)
        installed = (self.fixture.prefix / 'masc').resolve().parent
        fixtures.bundle.verify_tree(installed, self.fixture.asset)
        self.assertTrue((installed / 'python/bin/python3').is_file())

    def test_what_the_installer_runs_is_out_of_reach_of_a_keeper(self):
        # The commands of a Keeper write in the temporary folder, and a person
        # starts the installer in any folder. Python takes a module from the
        # folder of a script, or from the one it was started in, before its own.
        f = self.fixture
        ran, path = f.root / 'ran', f.root / 'path'
        f.binary.write_text('#!/bin/sh\n'
            'base= previous=\n'
            'for word in "$@"; do [ "$previous" != --base-path ] || base=$word; previous=$word; done\n'
            'case "$1" in\n'
            '  build-commit) echo ' + fixtures.COMMIT + ' ;;\n'
            '  --version) echo 9.9.9 ;;\n'
            '  init) mkdir -p "$base/.masc/config"; : > "$base/.masc/config/runtime.toml" ;;\n'
            '  setup-preflight) echo \'{"status":"ready","read_only":true,"scope":"keeper_goal_state_schema"}\' ;;\n'
            '  setup) printf "%s\\n" "$PATH" > ' + shlex.quote(str(path)) + ' ;;\n'
            'esac\n')
        mirror = f.mirror()
        setup = INSTALLER.with_name('install-runtime-setup.py').read_bytes()
        (mirror / 'install-runtime-setup.py').write_bytes(setup)
        with (mirror / 'SHA256SUMS').open('a') as checksums:
            checksums.write(fixtures.hashlib.sha256(setup).hexdigest() + '  install-runtime-setup.py\n')
        # mktemp of macOS does not read TMPDIR. This one does, as that of Linux.
        mktemp = self.bin / 'mktemp'
        mktemp.write_text('#!/bin/sh\nfolder=\n[ "$1" != -d ] || { folder=-d; shift; }\n'
                          'exec /usr/bin/mktemp $folder "${1:-$TMPDIR/tmp.XXXXXXXXXX}"\n')
        mktemp.chmod(0o755)
        shared = f.root / 'shared'
        shared.mkdir()
        (shared / 'json.py').write_text(f'open({str(ran)!r}, "w").close()\nraise SystemExit(9)\n')
        result = self.run_installer(['--version', 'v9.9.9', '--no-guest-shim', '--provider', 'fixture'], mirror,
                                    cwd=shared, MASC_WIZARD='1', TMPDIR=str(shared))
        self.assertFalse(ran.exists(), result.stderr)
        self.assertEqual(result.returncode, 0, result.stderr)
        # A server that setup starts looks for its programs along this PATH for
        # as long as it runs, and a folder that is gone can be made again.
        self.assertEqual(path.read_text(), str(f.prefix) + ':' + self.env['PATH'] + '\n')
        self.assertEqual([p.name for p in shared.iterdir()], ['json.py'])
        self.assertEqual(list(f.prefix.glob('.masc-stage*')), [])

    def latest_redirect_curl(self, target):
        # Stub only the redirect GitHub sends for the public latest-release
        # page, and fail any api.github.com request; every asset download,
        # checksum, extraction and interpreter execution remains real.
        curl = self.bin / 'curl'
        curl.write_text('#!/bin/sh\ncase "$*" in '
                        '*github.com/jeong-sik/masc/releases/latest*) '
                        f"printf '302 %s' '{target}' ;; "
                        '*api.github.com*) exit 22 ;; '
                        '*) exec /usr/bin/curl "$@" ;; esac\n')
        curl.chmod(0o755)

    def test_latest_resolution_precedes_python_bootstrap(self):
        mirror = self.fixture.mirror()
        self.latest_redirect_curl('https://github.com/jeong-sik/masc/releases/tag/v9.9.9')
        result = self.run_installer(['--no-seed', '--no-guest-shim', '--no-wizard'], mirror)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_latest_redirect_without_a_tag_installs_nothing(self):
        mirror = self.fixture.mirror()
        self.latest_redirect_curl('https://github.com/jeong-sik/masc/releases')
        result = self.run_installer(['--no-seed', '--no-guest-shim', '--no-wizard'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.fixture.prefix / 'masc').exists())

    def test_unverified_override_cannot_execute_tampered_python(self):
        mirror = self.fixture.mirror()
        runtime = mirror / 'masc-runtime-macos-arm64.tar.gz'
        runtime.write_bytes(runtime.read_bytes() + b'tampered')
        result = self.run_installer(['--version', 'v9.9.9', '--allow-unverified', '--no-guest-shim'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('bundled Python checksum differs', result.stderr)
        self.assertFalse((self.fixture.prefix / 'masc').exists())

    def test_installer_self_contained_companion_list_matches_manifest(self):
        import json
        import re

        manifest = json.loads(INSTALLER.with_name('release-companions.json').read_text(encoding='utf-8'))
        manifest_names = [entry['asset_name'] for entry in manifest['executables']]
        manifest_companions = {entry['asset_name'] for entry in manifest['executables']
                               if entry['kind'] == 'companion'}
        script = INSTALLER.read_text(encoding='utf-8')
        uninstall = re.search(r'^uninstall_masc\(\) \{.*?^  for name in ([^;]+); do', script, re.S | re.M)
        self.assertIsNotNone(uninstall)
        self.assertEqual(sorted(uninstall.group(1).split()), sorted(manifest_names))
        assets = dict(re.findall(r'^([A-Z_]+)="([a-z0-9-]+)-\$PLATFORM_SUFFIX"$', script, re.M))
        destinations = dict(re.findall(r'^([A-Z_]+)="\$PREFIX/([a-z0-9-]+)"$', script, re.M))
        installed = []
        for asset_var, dest_var in re.findall(
                r'^install_release_companion "\$([A-Z_]+)" "\$([A-Z_]+)"$', script, re.M):
            self.assertEqual(assets[asset_var], destinations[dest_var])
            installed.append(destinations[dest_var])
        self.assertEqual(sorted(installed), sorted(manifest_companions))
        self.assertEqual(set(fixtures.bundle._FALLBACK_COMPANIONS), manifest_companions)


class LinuxPortableBootstrap(unittest.TestCase):
    run_installer = PortableBootstrap.run_installer

    def setUp(self):
        import shutil
        PortableBootstrap.setUp(self)
        # Only ordinary shell/bootstrap utilities remain. No python3, pip, apt,
        # or user's bin directory can accidentally satisfy the installation.
        (self.bin / 'python3').unlink()
        for name in ('curl', 'chmod', 'mkdir', 'mktemp', 'readlink', 'dirname', 'basename',
                     'awk', 'tar', 'gzip', 'sha256sum', 'shasum', 'rm', 'mv', 'cp', 'cat', 'grep',
                     'sed', 'tr', 'cut', 'sort', 'head', 'tail', 'date', 'sleep', 'ln', 'env'):
            tool = shutil.which(name)
            if not tool:
                continue
            if name == 'shasum':
                # macOS /usr/bin/shasum is a perl wrapper that refuses to run
                # when $0 is not its canonical path ("perl ... can't run
                # host-bin/shasum"). A symlink makes $0 the host-bin path, and
                # the sandbox PATH carries no perl, so the wrapper dies. A
                # shell shim that execs the real path keeps $0 canonical and
                # lets the absolute #!/usr/bin/perl shebang resolve.
                shim = self.bin / name
                shim.write_text('#!/bin/sh\nexec ' + shlex.quote(tool) + ' "$@"\n')
                shim.chmod(0o755)
            else:
                (self.bin / name).symlink_to(tool)
        self.env['PATH'] = str(self.bin)

    def platform(self, cpu, suffix):
        (self.bin / 'uname').write_text('#!/bin/sh\ncase "$1" in -m) echo ' + cpu + ' ;; *) echo Linux ;; esac\n')
        self.fixture.arch = suffix
        self.fixture.asset = 'masc-' + suffix

    def install(self, cpu, suffix):
        self.platform(cpu, suffix)
        mirror = self.fixture.mirror()
        result = self.run_installer(['--version', 'v9.9.9', '--no-seed', '--no-guest-shim', '--no-wizard'], mirror)
        self.assertEqual(result.returncode, 0, result.stderr)
        installed = (self.fixture.prefix / 'masc').resolve().parent
        fixtures.bundle.verify_tree(installed, self.fixture.asset)
        self.assertTrue((installed / 'python/bin/python3').is_file())

    def test_x64_installs_without_host_python(self):
        self.install('x86_64', 'linux-x64')

    def test_arm64_installs_without_host_python(self):
        self.install('aarch64', 'linux-arm64')

    def test_dry_run_needs_no_python_or_download(self):
        self.platform('aarch64', 'linux-arm64')
        result = self.run_installer(['--version', 'v9.9.9', '--dry-run', '--no-seed', '--no-guest-shim'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('bundled Linux Python', result.stdout)

    def test_wrong_architecture_has_no_fallback(self):
        self.platform('riscv64', 'linux-arm64')
        result = self.run_installer(['--version', 'v9.9.9', '--no-seed', '--no-guest-shim'])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('unsupported', result.stderr)

    def test_offline_smoke_requires_linux_runtime_in_its_mirror(self):
        self.platform('x86_64', 'linux-x64')
        mirror = self.fixture.mirror()
        (mirror / 'masc-runtime-linux-x64.tar.gz').unlink()
        result = subprocess.run(['/bin/bash', str(INSTALLER.with_name('install-smoke.sh')), str(mirror), 'linux-x64'],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('missing release asset', result.stderr)
        self.assertIn('masc-runtime-linux-x64.tar.gz', result.stderr)

    def test_missing_linux_runtime_checksum_has_no_unverified_fallback(self):
        self.platform('x86_64', 'linux-x64')
        mirror = self.fixture.mirror()
        sums = mirror / 'SHA256SUMS'
        sums.write_text(''.join(line for line in sums.read_text().splitlines(True) if 'masc-runtime-linux-x64' not in line))
        result = self.run_installer(['--version', 'v9.9.9', '--allow-unverified', '--no-seed', '--no-guest-shim'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('bundled Python checksum missing', result.stderr)
        self.assertFalse((self.fixture.prefix / 'masc').exists())

    def test_tampered_linux_runtime_never_executes_even_with_override(self):
        self.platform('aarch64', 'linux-arm64')
        mirror = self.fixture.mirror()
        runtime = mirror / 'masc-runtime-linux-arm64.tar.gz'
        runtime.write_bytes(runtime.read_bytes() + b'tampered')
        result = self.run_installer(['--version', 'v9.9.9', '--allow-unverified', '--no-seed', '--no-guest-shim'], mirror)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('bundled Python checksum differs', result.stderr)
        self.assertFalse((self.fixture.prefix / 'masc').exists())


if __name__ == '__main__':
    unittest.main()
