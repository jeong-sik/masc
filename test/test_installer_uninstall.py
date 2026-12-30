"""Real installer uninstall against disposable files; dependency/network calls forbidden."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/install.sh'
NAMES = ('masc', 'masc-tui', 'masc-deployment-preflight-helper',
         'masc-check-runtime-deployment-preflight', 'masc-exec-ssh-bootstrap',
         'masc-native-addon-launcher',
         'masc-browser-addon-worker', 'masc-addon-worker', 'masc-result-filter',
         'masc-browser')


class Uninstall(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='masc-uninstall-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.prefix = self.root / 'custom bin'
        self.base = self.root / 'workspace'
        self.prefix.mkdir()
        (self.base / '.masc').mkdir(parents=True)
        (self.base / '.masc' / 'operator-data').write_text('keep')
        (self.prefix / 'unrelated-tool').write_text('keep')
        self.blocked = self.root / 'blocked'
        self.blocked.mkdir()
        for command in ('brew', 'curl', 'python3', 'uname', 'sw_vers'):
            stub = self.blocked / command
            stub.write_text('#!/bin/sh\necho forbidden-tool >&2\nexit 91\n')
            stub.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith('MASC_') and k != 'ZDOTDIR'}
        self.env.update(PATH=str(self.blocked) + ':/usr/bin:/bin', HOME=str(self.root),
                        XDG_CONFIG_HOME=str(self.root / '.config'))

    def run_installer(self, *args, cwd=None):
        return subprocess.run(['/bin/bash', str(SCRIPT), '--prefix', str(self.prefix), *args],
                              env=self.env, cwd=cwd or self.root, text=True, capture_output=True)

    def install_layout(self):
        release = self.prefix / '.masc-releases' / 'release'
        release.mkdir(parents=True)
        (release / 'masc').write_text('binary')
        for index, name in enumerate(NAMES):
            if index % 2:
                (self.prefix / name).write_text('binary')
            else:
                (self.prefix / name).symlink_to(release / 'masc')

    def keep_outside(self, base):
        """What masc keeps for one workspace in the user's config folder."""
        digest = hashlib.sha256(os.fsencode(os.path.realpath(base))).hexdigest()
        config = self.root / '.config/masc'
        # An earlier masc gave the store no random digits, and `masc auth recover`
        # leaves the store that it replaces.
        stores = [config / f'authz-stores/authz-hw-{digest[:16]}{rest}'
                  for made in ('', '-0123456789abcdef', '-fedcba9876543210')
                  for rest in (f'{made}.jsonl', f'{made}.jsonl.lock')]
        files = (config / f'authz-install-{digest[:16]}.json', *stores)
        clients = config / f'official-clients/{digest}'
        stores[0].parent.mkdir(parents=True, exist_ok=True)
        for path in files:
            path.write_text('keep')
        (clients / 'codex-workspaces').mkdir(parents=True)
        return (*files, clients)

    def test_uninstall_removes_only_owned_installation_and_is_idempotent(self):
        self.install_layout()
        for _ in range(2):
            result = self.run_installer('--uninstall')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for name in NAMES + ('.masc-releases',):
            self.assertFalse(os.path.lexists(self.prefix / name))
        self.assertEqual((self.prefix / 'unrelated-tool').read_text(), 'keep')
        self.assertEqual((self.base / '.masc' / 'operator-data').read_text(), 'keep')
        self.assertTrue(self.prefix.is_dir())

    def test_uninstall_takes_what_a_source_checkout_installed(self):
        share = self.root / 'share/masc'
        for name in ('masc-dos-addon-worker', 'masc-msx-addon-worker', 'masc-pele'):
            (self.prefix / name).write_text('program')
        viewer = share / 'alphatex/revision/viewer.mjs'
        viewer.parent.mkdir(parents=True)
        viewer.write_text('viewer')
        (self.prefix / 'masc-alphatex').symlink_to('../share/masc/alphatex/revision/viewer.mjs')
        for folder in (self.prefix / 'assets/dashboard', self.prefix / 'assets/other',
                       share / 'pele', share / 'vst-env', share / 'other'):
            folder.mkdir(parents=True)
            (folder / 'file').write_text('content')
        (self.prefix / 'assets/dashboard/.build-identity.json').write_text(
            '{"schema": "masc.dashboard-build.v1"}')
        profile = self.root / '.zshrc'
        lines = 'alias a=b\n# >>> MASC PATH >>>\nexport PATH\n# <<< MASC PATH <<<\n'
        profile.write_text(lines)
        gone = [self.prefix / name for name in
                ('masc-dos-addon-worker', 'masc-msx-addon-worker', 'masc-pele',
                 'masc-alphatex', 'assets/dashboard')]
        gone += [share / name for name in ('pele', 'alphatex', 'vst-env')]
        listed = self.run_installer('--uninstall', '--dry-run')
        self.assertEqual(listed.returncode, 0, listed.stdout + listed.stderr)
        for path in gone:
            self.assertTrue(os.path.lexists(path), path)
        for _ in range(2):
            result = self.run_installer('--uninstall')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for path in gone:
            self.assertFalse(os.path.lexists(path), path)
        self.assertEqual((self.prefix / 'assets/other/file').read_text(), 'content')
        self.assertEqual((share / 'other/file').read_text(), 'content')
        self.assertEqual(profile.read_text(), lines)
        self.assertIn(str(profile), result.stdout)

    def test_uninstall_leaves_what_another_install_or_a_person_owns(self):
        kept = [self.root / 'share/masc/pele/file', self.root / 'share/masc/alphatex/file',
                self.root / 'share/masc/vst-env/file', self.root / 'checkout/dashboard/file',
                self.prefix / 'assets/dashboard/file']
        for path in kept:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('content')
        self.assertEqual(self.run_installer('--uninstall').returncode, 0)
        for path in kept:
            self.assertEqual(path.read_text(), 'content')
        shutil.rmtree(self.prefix / 'assets')
        checkout = self.root / 'checkout'
        (checkout / 'dashboard/.build-identity.json').write_text(
            '{"schema": "masc.dashboard-build.v1"}')
        (self.prefix / 'assets').symlink_to(checkout)
        self.assertEqual(self.run_installer('--uninstall').returncode, 0)
        self.assertEqual((checkout / 'dashboard/file').read_text(), 'content')

    def test_purge_reports_the_exact_worker_without_deleting_the_vm(self):
        python = self.blocked / 'python3'
        python.unlink()
        python.symlink_to(sys.executable)
        worker = self.base / '.masc/ssh/firecracker/worker.json'
        worker.parent.mkdir(parents=True)
        name = 'masc-fc-123456789abc'
        worker.write_text(json.dumps(dict(base=str(self.base.resolve()), name=name)))
        lima = self.blocked / 'limactl'
        lima.write_text('#!/bin/sh\ntouch "$HOME/unexpected-lima-call"\nexit 1\n')
        lima.chmod(0o755)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.base))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f'limactl stop {name}', result.stderr)
        self.assertIn(f'limactl delete {name}', result.stderr)
        self.assertFalse(worker.exists())
        self.assertFalse((self.root / 'unexpected-lima-call').exists())

    def test_explicit_purge_removes_only_selected_workspace(self):
        other = self.root / 'other'
        (other / '.masc').mkdir(parents=True)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.base))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.base / '.masc').exists())
        self.assertTrue(self.base.is_dir())
        self.assertTrue((other / '.masc').is_dir())

    def test_purge_removes_what_masc_keeps_for_this_workspace_elsewhere_and_nothing_else(self):
        other = self.root / 'other'
        (other / '.masc').mkdir(parents=True)
        alias = self.root / 'workspace-link'
        alias.symlink_to(self.base, target_is_directory=True)
        purged, others = self.keep_outside(self.base), self.keep_outside(other)
        shared = self.root / '.config/masc/official-clients/muse-unpacked'
        shared.mkdir()
        placed_by_hand = self.root / '.config/masc/authz-stores/placed-by-hand.jsonl'
        placed_by_hand.write_text('keep')
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(alias))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for path in purged:
            self.assertFalse(path.exists(), path)
        for path in (*others, shared, placed_by_hand):
            self.assertTrue(path.exists(), path)

    def test_purge_of_a_missing_folder_leaves_the_config_folder_alone(self):
        others = self.keep_outside(self.base)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.root / 'gone'))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for path in others:
            self.assertTrue(path.exists(), path)

    def test_purge_asks_the_systems_own_realpath(self):
        # GNU's realpath keeps the letter case that was typed, and some people on
        # macOS have it first in PATH. This one keeps all that was typed.
        first_in_path = self.blocked / 'realpath'
        first_in_path.write_text('#!/bin/sh\nprintf "%s\\n" "$1"\n')
        first_in_path.chmod(0o755)
        alias = self.root / 'workspace-link'
        alias.symlink_to(self.base, target_is_directory=True)
        purged = self.keep_outside(self.base)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(alias))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for path in purged:
            self.assertFalse(path.exists(), path)

    def test_purge_unlinks_symlink_without_following_it(self):
        linked = self.root / 'linked-workspace'
        linked.mkdir()
        (linked / '.masc').symlink_to(self.base / '.masc', target_is_directory=True)
        kept_with_the_data = self.keep_outside(linked)
        dry = self.run_installer('--uninstall', '--purge-data', '--base-path', str(linked), '--dry-run')
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertTrue(os.path.lexists(linked / '.masc'))
        for path in kept_with_the_data:
            self.assertTrue(path.exists(), path)
            self.assertIn(str(path), dry.stdout)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(linked))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(os.path.lexists(linked / '.masc'))
        self.assertEqual((self.base / '.masc' / 'operator-data').read_text(), 'keep')
        for path in kept_with_the_data:
            self.assertTrue(path.exists(), path)
            self.assertIn(str(path), result.stdout)
        second = self.run_installer('--uninstall', '--purge-data', '--base-path', str(linked))
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertEqual((self.base / '.masc' / 'operator-data').read_text(), 'keep')
        for path in kept_with_the_data:
            self.assertFalse(path.exists(), path)

    def test_purge_refuses_a_name_that_masc_or_the_shell_cuts_short(self):
        # masc drops a blank at the end of a workspace path and `$(...)` a
        # newline. What is left names the folder beside the one that was meant.
        self.install_layout()
        beside = self.keep_outside(self.base)
        blank, newline = Path(str(self.base) + ' '), Path(str(self.base) + '\n')
        inside = self.root / 'line1\nline2'
        links = self.root / 'to-blank', self.root / 'to-newline'
        named = blank, newline, inside
        for folder in named:
            (folder / '.masc').mkdir(parents=True)
        for link, folder in zip(links, named):
            link.symlink_to(folder, target_is_directory=True)
        for bad in (str(blank), str(blank / '.masc'), str(newline), str(inside), ' ' + str(self.base),
                    '\n' + str(self.base), str(self.base) + '\t', '  ', *map(str, links)):
            for extra in ((), ('--dry-run',)):
                with self.subTest(bad=bad, extra=extra):
                    result = self.run_installer('--uninstall', '--purge-data', '--base-path', bad, *extra)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(os.path.lexists(self.prefix / 'masc'))
        for path in (self.base / '.masc/operator-data', *beside, *(folder / '.masc' for folder in named)):
            self.assertTrue(path.exists(), path)

    def test_an_option_is_not_taken_for_the_value_of_the_one_before_it(self):
        self.install_layout()
        for args in (('--uninstall', '--purge-data', '--base-path', '--dry-run'),
                     ('--uninstall', '--prefix', '--dry-run')):
            with self.subTest(args=args):
                self.assertNotEqual(self.run_installer(*args).returncode, 0)
                self.assertTrue(os.path.lexists(self.prefix / 'masc'))

    def test_purge_rejects_dotdot_across_symlink_and_allows_matching_dotdot(self):
        self.install_layout()
        lex_dir = self.root / 'a'
        real_dir = self.root / 'real'
        (lex_dir / '.masc').mkdir(parents=True)
        (lex_dir / '.masc' / 'operator-data').write_text('keep-a')
        (real_dir / '.masc').mkdir(parents=True)
        (real_dir / '.masc' / 'operator-data').write_text('keep-real')
        (real_dir / 'sub').mkdir()
        (lex_dir / 'link').symlink_to(real_dir / 'sub', target_is_directory=True)
        lex_kept = self.keep_outside(lex_dir)
        real_kept = self.keep_outside(real_dir)
        linked_ws = self.root / 'linked-dotdot'
        linked_ws.mkdir()
        (linked_ws / '.masc').symlink_to(real_dir / '.masc', target_is_directory=True)
        for bad, extra in (
            (str(lex_dir / 'link' / '..'), ()),
            (str(lex_dir / 'link' / '..'), ('--dry-run',)),
            (str(lex_dir / 'link' / '..' / '.masc'), ()),
            (str(linked_ws / '.masc' / '..'), ()),
            (str(lex_dir / 'missing' / '..'), ()),
        ):
            with self.subTest(bad=bad, extra=extra):
                result = self.run_installer('--uninstall', '--purge-data', '--base-path', bad, *extra)
                self.assertNotEqual(result.returncode, 0)
        # Even after .masc is already absent on both sides, link/../.masc must still refuse.
        shutil.rmtree(lex_dir / '.masc')
        shutil.rmtree(real_dir / '.masc')
        absent_refused = self.run_installer(
            '--uninstall', '--purge-data', '--base-path', str(lex_dir / 'link' / '..' / '.masc'))
        self.assertNotEqual(absent_refused.returncode, 0)
        self.assertTrue(os.path.lexists(self.prefix / 'masc'))
        for path in (*lex_kept, *real_kept):
            self.assertTrue(path.exists(), path)
        # Legitimate `..` across real directories (including macOS /var -> /private/var)
        # resolves identically lexically and physically and is allowed.
        sibling = self.root / 'sibling'
        sibling.mkdir()
        base_kept = self.keep_outside(self.base)
        ok_path = str(sibling) + '/../workspace'
        ok = self.run_installer('--uninstall', '--purge-data', '--base-path', ok_path)
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertFalse((self.base / '.masc').exists())
        for path in base_kept:
            self.assertFalse(path.exists(), path)
        # A directory whose name merely contains `..` (not a `..` segment) is allowed.
        dotted = self.root / 'ws..v2'
        (dotted / '.masc').mkdir(parents=True)
        dotted_kept = self.keep_outside(dotted)
        dotted_ok = self.run_installer('--uninstall', '--purge-data', '--base-path', str(dotted))
        self.assertEqual(dotted_ok.returncode, 0, dotted_ok.stdout + dotted_ok.stderr)
        self.assertFalse((dotted / '.masc').exists())
        for path in dotted_kept:
            self.assertFalse(path.exists(), path)
        # Real workspace/.masc/.. (where .masc is a real directory) resolves
        # identically lexically and physically and is allowed.
        real_dotmasc = self.root / 'real-dotmasc'
        (real_dotmasc / '.masc').mkdir(parents=True)
        real_dotmasc_kept = self.keep_outside(real_dotmasc)
        dotmasc_ok = self.run_installer(
            '--uninstall', '--purge-data', '--base-path', str(real_dotmasc / '.masc' / '..'))
        self.assertEqual(dotmasc_ok.returncode, 0, dotmasc_ok.stdout + dotmasc_ok.stderr)
        self.assertFalse((real_dotmasc / '.masc').exists())
        for path in real_dotmasc_kept:
            self.assertFalse(path.exists(), path)
        # On macOS, /tmp -> /private/tmp and /System/Volumes/Data with real-dir `..` still match,
        # whereas /tmp/.. crosses the /tmp -> /private/tmp symlink and must be refused.
        if Path('/private/tmp').is_dir() and Path('/tmp').is_symlink():
            tmp_up = self.run_installer('--uninstall', '--purge-data', '--base-path', '/tmp/..', '--dry-run')
            self.assertNotEqual(tmp_up.returncode, 0)
            with tempfile.TemporaryDirectory(prefix='masc-tmp-dotdot-', dir='/tmp') as tmp_root:
                tmp_ws = Path(tmp_root) / 'ws'
                tmp_sub = Path(tmp_root) / 'sub'
                (tmp_ws / '.masc').mkdir(parents=True)
                tmp_sub.mkdir()
                tmp_kept = self.keep_outside(tmp_ws)
                tmp_ok = self.run_installer('--uninstall', '--purge-data', '--base-path',
                                            str(tmp_sub) + '/../ws')
                self.assertEqual(tmp_ok.returncode, 0, tmp_ok.stdout + tmp_ok.stderr)
                self.assertFalse((tmp_ws / '.masc').exists())
                for path in tmp_kept:
                    self.assertFalse(path.exists(), path)
        data_vol = Path('/System/Volumes/Data')
        if data_vol.is_dir():
            dv_ws = self.root / 'dv-ws'
            dv_sub = self.root / 'dv-sub'
            (dv_ws / '.masc').mkdir(parents=True)
            dv_sub.mkdir()
            dv_long_sub = Path(str(data_vol) + os.path.realpath(dv_sub))
            if dv_long_sub.is_dir():
                dv_kept = self.keep_outside(dv_ws)
                dv_ok = self.run_installer('--uninstall', '--purge-data', '--base-path',
                                           str(dv_long_sub) + '/../dv-ws')
                self.assertEqual(dv_ok.returncode, 0, dv_ok.stdout + dv_ok.stderr)
                self.assertFalse((dv_ws / '.masc').exists())
                for path in dv_kept:
                    self.assertFalse(path.exists(), path)

    def test_purge_starts_a_relative_path_at_the_real_current_folder(self):
        # A shell that came in through a link has the link in $PWD, and masc asks
        # the system where it is. `..` leads to another workspace from each.
        self.install_layout()
        beside_link, beside_folder = self.root / 'a', self.root / 'b'
        for parent in (beside_link, beside_folder):
            (parent / 'x/.masc').mkdir(parents=True)
        (beside_link / 'sub').mkdir()
        (beside_folder / 'here').mkdir()
        here = beside_link / 'here'
        here.symlink_to(beside_folder / 'here', target_is_directory=True)
        (beside_folder / 'link').symlink_to(beside_link / 'sub', target_is_directory=True)
        others, named = self.keep_outside(beside_link / 'x'), self.keep_outside(beside_folder / 'x')
        self.env['PWD'] = str(here)
        # masc reads b/x. To the system this is a/x, which $PWD gives as well.
        doubtful = self.run_installer(
            '--uninstall', '--purge-data', '--base-path', '../link/../x', cwd=here)
        self.assertNotEqual(doubtful.returncode, 0, doubtful.stdout)
        self.assertTrue(os.path.lexists(self.prefix / 'masc'))
        for path in (beside_link / 'x/.masc', beside_folder / 'x/.masc', *others, *named):
            self.assertTrue(path.exists(), path)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', '../x', cwd=here)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for path in (beside_folder / 'x/.masc', *named):
            self.assertFalse(path.exists(), path)
        for path in (beside_link / 'x/.masc', *others):
            self.assertTrue(path.exists(), path)

    @unittest.skipUnless(os.path.isdir('/System/Volumes/Data'), 'macOS shows its data volume here')
    def test_purge_removes_what_was_kept_under_the_longer_macos_name(self):
        # A workspace that was set up under the longer name has its files under
        # it, and a record that is left there stops every later server.
        longer = '/System/Volumes/Data' + os.path.realpath(self.base)
        for spelling in (str(self.base), longer):
            with self.subTest(spelling=spelling):
                (self.base / '.masc').mkdir(exist_ok=True)
                longer_kept, short_kept = self.keep_outside(longer), self.keep_outside(self.base)
                kept = (*longer_kept, *short_kept)
                self.assertTrue(set(longer_kept).isdisjoint(short_kept))
                result = self.run_installer('--uninstall', '--purge-data', '--base-path', spelling)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertFalse((self.base / '.masc').exists())
                for path in kept:
                    self.assertFalse(path.exists(), path)

    def test_purge_removes_record_for_equivalent_workspace_paths(self):
        record = self.root / '.config/masc/default-base-path'
        record.parent.mkdir(parents=True)
        alias = self.root / 'workspace-link'
        alias.symlink_to(self.base, target_is_directory=True)
        data_alias = self.root / 'data-link'
        data_alias.symlink_to(self.base / '.masc', target_is_directory=True)
        for spelling in (str(self.base) + '/', './workspace', str(alias), str(self.base / '.masc'),
                         str(data_alias)):
            with self.subTest(spelling=spelling):
                (self.base / '.masc').mkdir(exist_ok=True)
                record.write_text(str(self.base.resolve()) + '\n')
                result = self.run_installer('--uninstall', '--purge-data', '--base-path', spelling)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertFalse(record.exists())
                self.assertFalse((self.base / '.masc').exists())

    def test_purge_preserves_another_workspaces_record(self):
        record = self.root / '.config/masc/default-base-path'
        record.parent.mkdir(parents=True)
        other = self.root / 'other'
        (other / '.masc').mkdir(parents=True)
        content = str(other.resolve()) + '\n'
        record.write_text(content)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.base))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(record.read_text(), content)
        self.assertTrue((other / '.masc').is_dir())

    def test_unreadable_record_does_not_block_explicit_purge(self):
        record = self.root / '.config/masc/default-base-path'
        record.parent.mkdir(parents=True)
        content = str(self.base.resolve()) + '\n'
        record.write_text(content)
        head = self.blocked / 'head'
        head.write_text('#!/bin/sh\nexit 1\n')
        head.chmod(0o755)
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.base))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.base / '.masc').exists())
        self.assertEqual(record.read_text(), content)
        self.assertIn('record could not be read', result.stdout)

    def test_dry_run_lists_exact_targets_without_changes(self):
        self.install_layout()
        result = self.run_installer('--uninstall', '--purge-data', '--base-path', str(self.base), '--dry-run')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for name in NAMES + ('.masc-releases',):
            self.assertIn('would remove: ' + str(self.prefix / name), result.stdout)
            self.assertTrue(os.path.lexists(self.prefix / name))
        self.assertIn('would remove: ' + str(self.base / '.masc'), result.stdout)
        self.assertTrue((self.base / '.masc').is_dir())

    def test_external_install_symlinks_are_unlinked_and_unexpected_directory_refused(self):
        external = self.root / 'external'
        external.mkdir()
        (external / 'binary').write_text('keep')
        (self.prefix / 'masc').symlink_to(external / 'binary')
        (self.prefix / '.masc-releases').symlink_to(external, target_is_directory=True)
        (self.prefix / 'masc-tui').mkdir()
        refused = self.run_installer('--uninstall')
        self.assertNotEqual(refused.returncode, 0)
        self.assertTrue((self.prefix / 'masc').is_symlink())
        (self.prefix / 'masc-tui').rmdir()
        result = self.run_installer('--uninstall')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((external / 'binary').read_text(), 'keep')
        self.assertFalse(os.path.lexists(self.prefix / '.masc-releases'))

    def test_invalid_combinations_and_pending_transaction_do_not_delete(self):
        self.install_layout()
        for args in (('--purge-data',), ('--uninstall', '--purge-data'),
                     ('--uninstall', '--provider', 'codex'), ('--uninstall', '--reset-config'),
                     ('--uninstall', '--team', 'classic'), ('--uninstall', '--force')):
            with self.subTest(args=args):
                result = self.run_installer(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(os.path.lexists(self.prefix / 'masc'))
        (self.prefix / '.masc-install-transaction').write_text('{}')
        result = self.run_installer('--uninstall')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('recover or roll back', result.stderr)
        self.assertTrue(os.path.lexists(self.prefix / 'masc'))


if __name__ == '__main__':
    unittest.main()
