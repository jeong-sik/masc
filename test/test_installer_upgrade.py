"""Exercise installer config effects without a compiler or network."""
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

INSTALLER = (Path(__file__).resolve().parents[1] / 'scripts/install.sh').read_text()


def section(start, end):
    return INSTALLER.split(start, 1)[1].split(end, 1)[0]


class UpgradeConfigTest(unittest.TestCase):
    def exercise(self, reset=False, missing_runtime=False, init_failure="", later_failure=False, terminal=None):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            config = base / '.masc/config'
            config.mkdir(parents=True)
            runtime = config / 'runtime.toml'
            if not missing_runtime:
                runtime.write_text('[runtime]\ndefault = "operator-choice"\n')
            keeper = config / 'keepers/custom.toml'
            keeper.parent.mkdir()
            keeper.write_text('custom instructions\n')
            skill = base / '.masc/skills/custom/SKILL.md'
            skill.parent.mkdir(parents=True)
            skill.write_text('operator skill\n')
            binary = base / 'masc'
            binary.write_text('''#!/usr/bin/env bash
# Stands in for `masc init`, reading its flags the way the binary does:
# --base-path <dir>, --force, and --skills-only (an upgrade seeds Skills
# alone and leaves the config tree as it is). The subcommand and the base
# path are asserted rather than read by position: the upgrade path inserts
# --skills-only ahead of --base-path, and a positional read turned the flag
# itself into a path. optional.toml stands for a config file the operator
# deleted -- an ordinary upgrade must not put it back.
set -eu
test "$1" = init
shift
seed_base=""
skills_only=0
config_only=0
mode_only=0
force_seed=0
record_default=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --base-path) seed_base="$2"; shift 2 ;;
    --skills-only) skills_only=1; shift ;;
    --config-only) config_only=1; shift ;;
    --account-mode-only) mode_only=1; shift ;;
    --force) force_seed=1; shift ;;
    # The installer asks for this only on a terminal. The fake leaves a marker
    # so the test can tell a terminal install from a scripted one.
    --record-default) record_default=1; shift ;;
    *) echo "unexpected init argument: $1" >&2; exit 2 ;;
  esac
done
test -n "$seed_base"
if [ "$mode_only" -eq 1 ]; then echo single_user; exit 0; fi
if [ "$record_default" -eq 1 ]; then touch "$seed_base/record-default-requested"; fi
cfg="$seed_base/.masc/config"
if [ "$skills_only" -eq 0 ]; then
  mkdir -p "$cfg"
  for name in runtime.toml optional.toml; do
    if [ ! -e "$cfg/$name" ] || [ "$force_seed" -eq 1 ]; then
      echo seeded > "$cfg/$name"
    fi
  done
fi
if [ "$config_only" -eq 1 ]; then
  if [ "$TEST_INIT_FAILURE" = config ]; then
    echo 'config read failed' >&2
    exit 7
  fi
  exit 0
fi
# The real installer must have ended its bundle rollback transaction first.
test -e "$seed_base/bundle-committed"
skill_root="$seed_base/.masc/skills"
if [ ! -e "$skill_root/browser-lanes" ]; then
  mkdir -p "$skill_root/browser-lanes"
  echo builtin > "$skill_root/browser-lanes/SKILL.md"
fi
echo 'preserved operator-edited browser-lanes' >&2
echo 'recovery: masc skills-refresh browser-lanes' >&2
if [ "$TEST_INIT_FAILURE" = skills ]; then
  echo 'receipt read failed' >&2
  exit 7
fi
echo initialized
''')
            binary.chmod(0o755)
            script = '''set -euo pipefail
FORCE=1
RESET_CONFIG="$TEST_RESET"
SEED_CONFIG=1
DRY_RUN=0
DRY_RUN_WITHOUT_PYTHON=0
CONFIG_PREEXISTING=0
WORKSPACE_MODE=
SINGLE_USER=0
TEAM=
WIZARD=auto
WIZARD_PROVIDER=""
WIZARD_SANDBOX=""
REPO=fixture/repo
VERSION=v0.0.0
MASC_INSTALL_CONFIG_FETCH_TIMEOUT_S=1
MASC_INSTALL_CURL_RETRIES=0
PARTIAL_FILES=()
log() { printf '%s\\n' "$*"; }
die() { echo "$*" >&2; exit 1; }
run_wizard() { touch "$BASE_PATH/wizard-ran"; }
is_tty() { [ "$TEST_TERMINAL" = 1 ]; }
verify_checksum() { :; }
curl() {
  local output=""
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then output="$2"; shift 2; else shift; fi
  done
  case "$output" in
    */.masc-team.*) echo 'reset instructions' > "$output" ;;
    *) echo 'keepers/custom.toml' > "$output" ;;
  esac
}
'''
            script += 'prepare_workspace_mode() {' + section('prepare_workspace_mode() {', '\nprint_install_summary()')
            script += '\n[ ! -d "$BASE_PATH/.masc/config" ] || CONFIG_PREEXISTING=1\nprepare_workspace_mode\n'
            script += 'maybe_run_wizard() {' + section('maybe_run_wizard() {', '\nis_tty()')
            script += '\n' + section('# --- 4. seed minimum config', '# --- 4c. keeper team preset').split('\n', 1)[1]
            script += 'seed_team() {' + section('seed_team() {', '\nif [ -n "$TEAM" ]; then')
            script += '\nseed_team classic\ntest "$(command -v masc)" = "$DEST"\n'
            script += '\nif [ "$TEST_LATER_FAILURE" = 1 ]; then exit 9; fi\n'
            # Execute the actual commit-to-refresh sequence. The fake binary
            # refuses package publication until this helper commits the bundle.
            script += 'BUNDLE_HELPER=fixture\npython3() { touch "$BASE_PATH/bundle-committed"; }\n'
            commit = 'python3 "$BUNDLE_HELPER" commit --prefix "$PREFIX"'
            script += commit + section(commit, '\nconfigure_shell_path') + '\n'
            self.assertLess(INSTALLER.index('# --- 4. seed minimum config'), INSTALLER.index(commit))
            env = dict(os.environ, BASE_PATH=str(base), PREFIX=str(base), DEST=str(binary), TEST_RESET=str(int(reset)),
                       TEST_INIT_FAILURE=init_failure, TEST_LATER_FAILURE=str(int(later_failure)),
                       TEST_TERMINAL=str(int(bool(terminal))))
            result = subprocess.run(['bash', '-c', script], env=env, text=True, capture_output=True)
            diagnostics = result.stdout + result.stderr
            if later_failure or init_failure == 'config':
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((base / 'bundle-committed').exists())
                self.assertFalse((base / '.masc/skills/browser-lanes').exists())
                self.assertEqual(skill.read_text(), 'operator skill\n')
                if init_failure == 'config':
                    self.assertIn('config read failed', diagnostics)
                return
            self.assertTrue((base / 'bundle-committed').exists(), result.stderr)
            self.assertIn('preserved operator-edited browser-lanes', diagnostics)
            self.assertIn('recovery: masc skills-refresh browser-lanes', diagnostics)
            if init_failure:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('receipt read failed', diagnostics)
                self.assertNotIn('initialized', diagnostics)
                return
            self.assertIn('initialized', diagnostics)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(runtime.read_text(), 'seeded\n' if reset or missing_runtime else '[runtime]\ndefault = "operator-choice"\n')
            self.assertEqual(keeper.read_text(), 'reset instructions\n' if reset else 'custom instructions\n')
            self.assertEqual((base / 'wizard-ran').exists(), reset)
            self.assertEqual((config / 'optional.toml').exists(), reset or missing_runtime,
                             'ordinary upgrade must preserve removed optional config')
            self.assertEqual(skill.read_text(), 'operator skill\n')
            self.assertEqual((base / '.masc/skills/browser-lanes/SKILL.md').read_text(), 'builtin\n')
            if terminal is not None:
                self.assertEqual((base / 'record-default-requested').exists(), terminal)

    def test_force_upgrade_preserves_custom_config_and_team(self):
        self.exercise()

    def test_upgrade_reseeds_a_missing_runtime_without_resetting_the_team(self):
        self.exercise(missing_runtime=True)

    def test_skill_seed_failure_preserves_full_diagnostics_and_fails_install(self):
        self.exercise(init_failure="skills")

    # A scripted install once left a temp workspace as a developer machine's
    # default (measured 2026-09-15). Only a person on a terminal records one.
    def test_scripted_config_seed_does_not_record_the_default_workspace(self):
        self.exercise(missing_runtime=True, terminal=False)

    def test_terminal_config_seed_records_the_default_workspace(self):
        self.exercise(missing_runtime=True, terminal=True)

    def test_config_seed_failure_preserves_full_diagnostics_and_fails_install(self):
        self.exercise(missing_runtime=True, init_failure="config")

    def test_later_failure_does_not_publish_skills_before_commit(self):
        self.exercise(later_failure=True)
        self.exercise(missing_runtime=True, later_failure=True)
        self.exercise(reset=True, later_failure=True)

    def test_explicit_reset_replaces_config_and_team_and_runs_wizard(self):
        self.exercise(reset=True)

    def run_seed_team(self, base, manifest, checksums):
        # seed_team as the installer defines it, with the network and the
        # release checksums replaced by the manifest and hashes given here.
        script = f'''set -euo pipefail
umask 022
BASE_PATH={base}
REPO=fixture/repo
VERSION=v0.0.0
DRY_RUN=0
RESET_CONFIG=0
WIZARD_SANDBOX=""
MASC_INSTALL_CONFIG_FETCH_TIMEOUT_S=1
MASC_INSTALL_CURL_RETRIES=0
PARTIAL_FILES=()
log() {{ printf '%s\\n' "$*"; }}
warn() {{ printf 'warn: %s\\n' "$*" >&2; }}
die() {{ echo "$*" >&2; exit 1; }}
verify_checksum() {{
  case " {checksums} " in *" $2 "*) echo "verified $2" ;; *) die "no checksum entry for $2 in SHA256SUMS" ;; esac
}}
curl() {{
  local output="" url=""
  while [ "$#" -gt 0 ]; do
    case "$1" in -o) output="$2"; shift 2 ;; --max-time|--retry) shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac
  done
  case "$url" in
    */manifest.txt) printf '%s\\n' {manifest} > "$output" ;;
    *) echo fetched > "$output" ;;
  esac
}}
'''
        script += 'seed_team() {' + section('seed_team() {', '\nif [ -n "$TEAM" ]; then')
        script += '\nseed_team classic\n'
        return subprocess.run(['bash', '-c', script], text=True, capture_output=True)

    def test_team_manifest_must_carry_a_release_checksum(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            result = self.run_seed_team(base, "keepers/a.toml", "presets/classic/keepers/a.toml")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('no checksum entry for presets/classic/manifest.txt', result.stderr)
            self.assertFalse((base / '.masc/config/keepers').exists())

    def test_team_manifest_path_escaping_the_config_is_refused_before_mkdir(self):
        for rel in ('../evil/x.toml', '/tmp/x.toml', 'a/../../x.toml', "'a b.toml'"):
            with self.subTest(rel=rel), tempfile.TemporaryDirectory() as directory:
                base = Path(directory)
                result = self.run_seed_team(base, rel, "presets/classic/manifest.txt")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('manifest has an unsafe path', result.stderr)
                self.assertFalse((base / '.masc/evil').exists())
                self.assertEqual(sorted(p.name for p in (base / '.masc/config').iterdir()), [])

    def test_team_manifest_path_through_a_symlink_is_refused(self):
        # A clean manifest path must not follow an existing link under the
        # config directory out of it.
        for link in ('keepers', 'keepers/a.toml'):
            with self.subTest(link=link), tempfile.TemporaryDirectory() as directory:
                base = Path(directory)
                config = base / '.masc/config'
                outside = base / 'outside'
                outside.mkdir()
                (config / 'keepers').mkdir(parents=True)
                if link == 'keepers':
                    (config / 'keepers').rmdir()
                    (config / 'keepers').symlink_to(outside)
                else:
                    (config / link).symlink_to(outside / 'a.toml')
                result = self.run_seed_team(
                    base, "keepers/a.toml", "presets/classic/manifest.txt presets/classic/keepers/a.toml")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('path crosses a symlink', result.stderr)
                self.assertEqual(list(outside.iterdir()), [])

    def test_team_uses_its_own_temporary_file(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            config = base / '.masc/config/keepers'
            config.mkdir(parents=True)
            outside = base / 'outside'
            outside.write_text('keep my file')
            partial = config / 'a.toml.partial'
            partial.symlink_to(outside)
            result = self.run_seed_team(
                base, "keepers/a.toml", "presets/classic/manifest.txt presets/classic/keepers/a.toml")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(partial.is_symlink())
            self.assertEqual(outside.read_text(), 'keep my file')
            self.assertEqual((config / 'a.toml').read_text(), 'fetched\n')

    def test_team_manifest_verified_then_files_seeded(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            result = self.run_seed_team(
                base, "keepers/a.toml", "presets/classic/manifest.txt presets/classic/keepers/a.toml")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('verified presets/classic/manifest.txt', result.stdout)
            self.assertEqual((base / '.masc/config/keepers/a.toml').read_text(), 'fetched\n')
            self.assertEqual(stat.S_IMODE((base / '.masc/config/keepers/a.toml').stat().st_mode), 0o644)


if __name__ == '__main__':
    unittest.main()
