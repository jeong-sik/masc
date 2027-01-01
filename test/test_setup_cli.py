#!/usr/bin/env python3
"""Exercise the installed setup command against a workspace-bound HTTP peer.

Model inference and guest execution are measured separately with the real
onboarding acceptance; this checks ownership, that setup writes no Keeper
file and boots no Keeper, and that it ends with its server running and the
Patchbay one command away.
"""
import argparse
import contextlib
import http.server
import json
import os
from pathlib import Path
import queue
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def _swap_fixture(text, old, new, *, what):
    # str.replace returns the original unchanged when the needle is gone, so
    # a fixture edit would surface far below, at whatever reads the result.
    # Stop at the substitution that broke, and say what it expected.
    if old not in text:
        raise AssertionError(
            f'release-evidence fixture no longer contains {what}; '
            'update this test together with '
            'scripts/fixtures/release-evidence/runtime.toml.')
    return text.replace(old, new)


BINARY = None
ANNOUNCER = None


class Announcement:
    """The helper that holds the lease of a workspace and announces a port.

    The kernel then names it as the server of the workspace, the way it names
    a booted server, so an HTTP stand-in on that port is the server a command
    talks to. It holds both until it is closed.
    """

    def __init__(self, base, port, kind, env, ignores_sigterm=False):
        assert ANNOUNCER is not None
        command = [ANNOUNCER, '--base-path', str(base), '--port', str(port), '--kind', kind]
        if ignores_sigterm:
            # A signal ignored before exec stays ignored, so the helper holds
            # the workspace after a stop request until it is told to leave,
            # as a server does while it shuts down.
            command = ['/bin/sh', '-c', 'trap "" TERM; exec "$0" "$@"', *command]
        self.process = subprocess.Popen(
            command,
            env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        line = self.process.stdout.readline()
        if not line.startswith('ready '):
            self.process.kill()
            raise AssertionError('the announcer did not hold the workspace: '
                                 + line + self.process.stderr.read())
        self.pid = int(line.split()[1])

    def alive(self):
        return self.process.poll() is None

    def withdraw(self):
        """Withdraws the announcement and keeps the lease, as a server does
        once its listener closes on the way to its exit."""
        self.process.stdin.write('withdraw\n')
        self.process.stdin.flush()
        answer = self.process.stdout.readline().strip()
        if answer != 'withdrawn':
            raise AssertionError('the announcer did not withdraw: ' + answer)

    def leave(self):
        """Ends the helper, so nothing holds the workspace any more."""
        self.process.stdin.close()
        self.process.wait(timeout=30)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.process.stdin.close()
        self.process.wait(timeout=30)
        self.process.stdout.close()
        self.process.stderr.close()


class Recorder:
    """An HTTP stand-in that answers every request 200 and records it.

    `before` maps a path to what runs once, when that path is first asked
    for and before it is answered.
    """

    def __init__(self):
        requests = self.requests = []
        before = self.before = {}

        class Handler(http.server.BaseHTTPRequestHandler):
            def answer(self):
                requests.append((self.command, self.path, self.headers.get('Cookie')))
                hook = before.pop(self.path, None)
                if hook is not None:
                    hook()
                data = json.dumps({'server': 'masc', 'version': '0.0.0'}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = answer

            def log_message(self, *args):
                pass

        self.server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *exc):
        self.server.shutdown()
        self.thread.join()
        self.server.server_close()


class Lines:
    """The lines a running command writes, queued by a thread as they arrive.

    A reader takes one with a timeout, so a command that stops writing fails
    the test and does not hang it.
    """

    def __init__(self, stream):
        self.queue = queue.Queue()
        self.thread = threading.Thread(target=self.pump, args=(stream,), daemon=True)
        self.thread.start()

    def pump(self, stream):
        for line in stream:
            self.queue.put(line)
        self.queue.put(None)

    def next(self, timeout=30):
        """The next line, or None once the stream has ended."""
        return self.queue.get(timeout=timeout)


class Setup(unittest.TestCase):
    def test_account_login_runs_the_client_with_the_login_environment(self):
        # The installer's sign-in for a declared account home: the child gets
        # the environment /login gives that client, and its exit code is the
        # command's.
        assert BINARY is not None
        # The child's environment keeps none of the test's own variables, so the
        # fake client finds the test root beside itself and reads its exit code
        # there.
        client_source = '#!' + sys.executable + '\n' + """
import json, os, sys
root = os.path.dirname(os.path.realpath(sys.argv[0]))
with open(os.path.join(root, 'login-receipt.json'), 'w') as out:
    json.dump({'argv': sys.argv[1:], 'env': dict(os.environ)}, out)
exit_code = os.path.join(root, 'exit-code')
sys.exit(int(open(exit_code).read()) if os.path.exists(exit_code) else 0)
"""

        with tempfile.TemporaryDirectory(prefix='masc-account-login-codex-') as tmp:
            root = Path(tmp).resolve()
            home = root / 'selected'
            home.mkdir(mode=0o700)
            client = root / 'codex'
            client.write_text(client_source)
            client.chmod(0o700)
            (root / 'exit-code').write_text('5')
            env = {'PATH': '/usr/bin:/bin', 'HOME': str(root), 'OPENAI_API_KEY': 'ambient-billing'}
            command = [BINARY, 'runtime-account-login', '--client', 'codex', '--account-home', str(home),
                       '--cli-path', str(client)]
            result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 5, result.stderr)
            receipt = json.loads((root / 'login-receipt.json').read_text())
            self.assertEqual(receipt['argv'], ['login', '--device-auth'])
            self.assertEqual(receipt['env']['CODEX_HOME'], str(home))
            self.assertNotIn('OPENAI_API_KEY', receipt['env'])
            (root / 'exit-code').write_text('0')
            result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
        with tempfile.TemporaryDirectory(prefix='masc-account-login-claude-') as tmp:
            root = Path(tmp).resolve()
            home = root / 'selected'
            home.mkdir(mode=0o700)
            client = root / 'claude'
            client.write_text(client_source)
            client.chmod(0o700)
            env = {'PATH': '/usr/bin:/bin', 'HOME': str(root), 'ANTHROPIC_API_KEY': 'ambient-billing'}
            result = subprocess.run([BINARY, 'runtime-account-login', '--client', 'claude', '--account-home',
                                     str(home), '--cli-path', str(client)],
                                    env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            receipt = json.loads((root / 'login-receipt.json').read_text())
            self.assertEqual(receipt['argv'], ['auth', 'login'])
            self.assertEqual(receipt['env']['CLAUDE_CONFIG_DIR'], str(home))
            self.assertNotIn('ANTHROPIC_API_KEY', receipt['env'])
        with tempfile.TemporaryDirectory(prefix='masc-account-login-relative-') as tmp:
            result = subprocess.run([BINARY, 'runtime-account-login', '--client', 'claude',
                                     '--account-home', 'relative/home',
                                     '--cli-path', str(Path(tmp) / 'must-not-spawn')],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_setup_starts_the_client_that_keepers_call(self):
        # Setup checks the model in its own process, so it publishes host-tool
        # access before the check: unpublished, the check of an official client
        # is refused before the client starts.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-official-') as tmp:
            root = Path(tmp).resolve()
            base = root / 'workspace'
            base.mkdir()
            home_dir = root / 'home'
            home_dir.mkdir()
            programs = root / 'bin'
            programs.mkdir()
            env = {'PATH': f'{programs}:/usr/bin:/bin', 'HOME': str(home_dir),
                   'XDG_CONFIG_HOME': str(root / 'user-config')}
            def run(*args):
                return subprocess.run([BINARY, *args, '--base-path', str(base)], env=env, text=True,
                                      capture_output=True, timeout=60, stdin=subprocess.DEVNULL)
            initialized = run('init')
            self.assertEqual(initialized.returncode, 0, initialized.stderr)
            (base / '.masc/config/runtime.toml').write_text('''
[runtime]
default = "main"

[providers.claude-code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]
''')
            started = root / 'client-started'
            client = programs / 'claude'
            client.write_text(
                f'#!{sys.executable}\n'
                'import json, sys\n'
                'if "auth" in sys.argv:\n'
                ' print(json.dumps(dict(loggedIn=True, authMethod="claude.ai", '
                'apiProvider="firstParty")))\n'
                ' sys.exit(0)\n'
                f'open({str(started)!r}, "w").write("started")\n'
                'sys.exit(1)\n')
            client.chmod(0o755)
            result = run('setup', '--no-browser', '--port', '1')
            self.assertIn('Model connection: Claude Code / claude-opus-5-6', result.stdout,
                          result.stderr)
            self.assertTrue(started.exists(), result.stdout + result.stderr)
            self.assertNotIn('account_not_authorized', result.stderr)
            # The stand-in ends the turn after it starts, so the check fails,
            # and setup says so with the status the wizard goes back to its
            # model step on.
            self.assertEqual(result.returncode, 3, result.stdout + result.stderr)

    def test_somebody_without_a_login_or_key_gets_to_the_models_screen(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-later-') as tmp:
            root = Path(tmp).resolve()
            base = root / 'workspace'
            base.mkdir()
            programs = root / 'bin'
            programs.mkdir()
            opened = root / 'opened'
            for name in ('open', 'xdg-open'):
                opener = programs / name
                opener.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$1\" >> '{opened}'\n")
                opener.chmod(0o755)
            env = {'PATH': f'{programs}:/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            port = self.unused_port()
            def run(*args, timeout=60):
                return subprocess.run([BINARY, *args, '--base-path', str(base), '--port', port], env=env, text=True,
                                      capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL)
            def owner():
                return json.loads(run('setup-server').stdout)
            try:
                result = run('setup', '--models-later', timeout=240)
                left = owner()
            finally:
                if 'server_pid' in (ending := owner()):
                    os.kill(ending['server_pid'], signal.SIGTERM)
                    deadline = time.monotonic() + 60
                    while owner().get('status') != 'free' and time.monotonic() < deadline:
                        time.sleep(.2)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(left['status'], 'same_workspace')
            self.assertRegex(result.stdout, r'http://127\.0\.0\.1:' + port + r'/auth/local\?page=models#\S+')
            self.assertEqual(len(opened.read_text().splitlines()), 1)

    def test_init_writes_the_addon_packages_the_dashboard_offers(self):
        # The Dashboard offers a carried Add-on package when its folder is in
        # the workspace. A workspace made after the installer ran had none, and
        # no page said which command writes them.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-init-packages-') as tmp:
            root = Path(tmp).resolve()
            env = {'PATH': '/usr/bin:/bin', 'HOME': str(root),
                   'XDG_CONFIG_HOME': str(root / 'user-config')}
            def run(base, *args):
                return subprocess.run([BINARY, *args, '--base-path', str(base)], env=env, text=True,
                                      capture_output=True, timeout=60, stdin=subprocess.DEVNULL)
            base = root / 'workspace'
            packages = base / '.masc/packages'
            initialized = run(base, 'init')
            self.assertEqual(initialized.returncode, 0, initialized.stderr)
            # The command of the installers has nothing left to write.
            again = run(base, 'carried-addon-setup', '--declared')
            self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
            told = [line for line in again.stdout.splitlines() if str(packages) in line]
            self.assertTrue(told, again.stdout)
            self.assertEqual([line for line in told if not line.endswith(' already installed')], [])

            # A folder that somebody changed by hand is named and stays as it
            # is. `masc setup` ends when init fails, so init does not fail.
            manifest = next(packages.glob('webhook-*')) / 'lane.toml'
            by_hand = manifest.read_text() + '\n# changed by hand\n'
            manifest.write_text(by_hand)
            second = run(base, 'init')
            self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
            self.assertIn(str(manifest.parent), second.stderr)
            self.assertEqual(manifest.read_text(), by_hand)

            # Only the configuration was asked for.
            bare = root / 'config-only'
            configured = run(bare, 'init', '--config-only')
            self.assertEqual(configured.returncode, 0, configured.stderr)
            self.assertTrue((bare / '.masc/config/runtime.toml').is_file())
            self.assertFalse((bare / '.masc/packages').exists())

    def test_recorded_workspace_survives_a_different_working_directory(self):
        assert BINARY is not None
        for spelling in ('.', 'workspace', 'workspace-link'):
            with self.subTest(spelling=spelling), tempfile.TemporaryDirectory(prefix='masc-default-cwd-') as tmp:
                root = Path(tmp)
                source = root / 'source'
                other = root / 'other'
                source.mkdir()
                (other / '.masc').mkdir(parents=True)
                if spelling == 'workspace-link':
                    (source / 'workspace').mkdir()
                    (source / spelling).symlink_to(source / 'workspace', target_is_directory=True)
                env = {'PATH': '/usr/bin:/bin', 'HOME': tmp,
                       'XDG_CONFIG_HOME': str(root / 'config')}
                initialized = subprocess.run(
                    [BINARY, 'init', '--base-path', spelling, '--record-default'],
                    cwd=source, env=env, capture_output=True, text=True, timeout=30)
                self.assertEqual(initialized.returncode, 0, initialized.stderr)
                expected = (source / spelling).resolve()
                record = root / 'config/masc/default-base-path'
                self.assertEqual(record.read_text(), str(expected) + '\n')
                resolved = subprocess.run(
                    [BINARY, 'setup-preflight'], cwd=other, env=env,
                    capture_output=True, text=True, timeout=30)
                self.assertEqual(resolved.returncode, 0, resolved.stderr)
                self.assertEqual(json.loads(resolved.stdout)['base_path'], str(expected))

    def test_workspace_pool_configuration_is_create_only_and_preserves_an_opt_out(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-pool-') as tmp:
            base = Path(tmp).resolve()
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(base / 'config')}

            def cli(*args, success=True):
                process = subprocess.run([BINARY, *args, '--base-path', str(base)], env=env,
                                         stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
                self.assertEqual(process.returncode == 0, success, process.stdout + process.stderr)
                return process.stdout

            def pool(mode, **kwargs):
                return cli('setup', '--workspace-pool', mode, **kwargs)

            cli('init', '--config-only')
            config = base / '.masc/config'
            runtime = config / 'runtime.toml'
            old = runtime.read_bytes()
            self.assertIsNone(json.loads(pool('status'))['default_endpoint'])
            pool('off')
            pool('auto')
            self.assertTrue(json.loads(pool('status'))['automatic_disabled'])
            pool('firecracker', success=False)
            self.assertTrue(json.loads(pool('status'))['automatic_disabled'])
            self.assertEqual(runtime.read_bytes(), old)
            with runtime.open('a') as out:
                out.write("""
[exec.ssh.endpoints.masc-firecracker]
host = "127.0.0.1"
port = 52022
user = "masc-pool"
remote_root = "/masc-work"
identity_file = ".masc/ssh/firecracker/id_ed25519"
known_hosts_file = ".masc/ssh/firecracker/known_hosts"
workspace_pool = "firecracker"
default_for_new_keepers = true
""")
            existing = config / 'keepers/existing.toml'
            existing.parent.mkdir(exist_ok=True)
            existing.write_text('[keeper]\nsandbox_profile = "microvm"\nmicrovm_backend = "apple_container"\n'
                                'sandbox_image = "base"\nnetwork_mode = "none"\ninstructions = "Review files."\n')
            unchanged = existing.read_bytes()
            self.assertEqual(json.loads(pool('status'))['default_endpoint'], 'masc-firecracker')
            # This worker predates the workspace-level opt-out marker.
            (base / '.masc/workspace-pool.disabled').unlink()
            pool('off')
            disabled = runtime.read_bytes()
            pool('auto')
            result = json.loads(pool('status'))
            self.assertIsNone(result['default_endpoint'])
            self.assertTrue(result['managed'])
            self.assertTrue(result['automatic_disabled'])
            self.assertEqual(runtime.read_bytes(), disabled)
            runtime.write_bytes(old)
            pool('auto')
            result = json.loads(pool('status'))
            self.assertFalse(result['managed'])
            self.assertTrue(result['automatic_disabled'])
            self.assertEqual(runtime.read_bytes(), old)
            self.assertEqual(existing.read_bytes(), unchanged)
            self.assertFalse((base / '.masc/ssh/firecracker/worker.json').exists())

    def test_pool_setup_preserves_a_later_opt_out_during_the_guest_check(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-pool-race-') as tmp:
            base = Path(tmp).resolve()
            env = {'PATH': '/usr/bin:/bin', 'HOME': str(base), 'XDG_CONFIG_HOME': str(base / 'config'),
                   'TEST_MASC': BINARY}

            def cli(*args):
                return subprocess.run([BINARY, *args, '--base-path', str(base)], env=env,
                                      stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)

            cli('init', '--config-only').check_returncode()
            runtime = base / '.masc/config/runtime.toml'
            original = runtime.read_bytes()
            # Stand in only for the slow VM provisioner. While it is running,
            # a second real CLI turns provisioning off. No sleeps or Lima.
            guest_check = base / 'python3'
            guest_check.write_text("""#!/bin/sh
set -eu
if [ "$TEST_CHOICE" = off ]; then
  "$TEST_MASC" setup --base-path "$HOME" --workspace-pool off >/dev/null
fi
printf '%s\\n' '{"port":22565}'
""")
            guest_check.chmod(0o755)
            env.update(PATH=str(base) + ':' + env['PATH'], TEST_CHOICE='off')
            for mode in ('auto', 'firecracker'):
                with self.subTest(mode=mode):
                    result = cli('setup', '--workspace-pool', mode)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn('preference changed', result.stderr)
                    self.assertEqual(runtime.read_bytes(), original)
                    self.assertTrue(json.loads(cli('setup', '--workspace-pool', 'status').stdout)['automatic_disabled'])
            env['TEST_CHOICE'] = 'unchanged'
            result = cli('setup', '--workspace-pool', 'firecracker')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((base / '.masc/workspace-pool.disabled').exists())
            self.assertEqual(json.loads(cli('setup', '--workspace-pool', 'status').stdout)['default_endpoint'],
                             'masc-firecracker')
            foreign = base / '.masc/workspace-pool.disabled'
            foreign.write_text('reserved by another tool\n')
            before = runtime.read_bytes()
            self.assertNotEqual(cli('setup', '--workspace-pool', 'off').returncode, 0)
            self.assertEqual(runtime.read_bytes(), before)
            self.assertEqual(foreign.read_text(), 'reserved by another tool\n')

    def test_scripted_setup_initializes_without_recording_the_default(self):
        # A scripted `setup --no-browser` (no terminal) prepares the workspace but
        # leaves the machine's default alone; only a person on a terminal
        # records one. Model validation fails here with no model configured,
        # which is after initialization.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-scripted-setup-') as tmp:
            root = Path(tmp)
            workspace = root / 'workspace'
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            subprocess.run([BINARY, 'setup', '--base-path', str(workspace), '--no-browser', '--port', '1'],
                           env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            self.assertTrue((workspace / '.masc/config').is_dir())
            self.assertFalse((root / 'config/masc/default-base-path').exists())

    def test_setup_runs_nothing_that_lies_in_the_shared_temporary_folder(self):
        # The commands of a Codex Keeper with every built-in tool write there,
        # and Python takes a module it imports from the folder of the script
        # first.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-import-') as tmp:
            root = Path(tmp).resolve()
            base = root / 'workspace'
            base.mkdir()
            shared = root / 'shared'
            shared.mkdir()
            ran = root / 'ran'
            (shared / 'json.py').write_text(f'open({str(ran)!r}, "w").close()\nraise SystemExit(9)\n')
            env = {'PATH': str(Path(sys.executable).parent) + ':/usr/bin:/bin', 'HOME': tmp,
                   'TMPDIR': str(shared), 'XDG_CONFIG_HOME': str(root / 'config')}
            result = subprocess.run(
                [BINARY, 'setup', '--connect', 'no-such-service', '--base-path', str(base), '--port', '1'],
                env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            self.assertFalse(ran.exists(), result.stdout + result.stderr)
            # The answer of the script itself, which starts with its imports.
            self.assertIn('runtime setup failed: ', result.stderr)

    def test_scripted_setup_stops_before_initializing_a_workspace_whose_config_no_boot_decodes(self):
        # A config.json with the keys the account settings had before is
        # refused by boot. Setup stops on it too, in the words of the boot,
        # before initialization.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-old-config-') as tmp:
            root = Path(tmp)
            workspace = root / 'workspace'
            config = workspace / '.masc/auth/config.json'
            config.parent.mkdir(parents=True)
            asked = '{"enabled":true,"require_token":true,"account_mode":"Multi_account"}'
            config.write_text(asked)
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            result = subprocess.run([BINARY, 'setup', '--base-path', str(workspace), '--no-browser', '--port', '1'],
                                    env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn('Multi_account needs a config.json that decodes: '
                          'auth_config_of_yojson fields mismatch (unknown=[enabled, require_token, account_mode])', result.stderr)
            self.assertIn('No workspace files were changed and no server was started.', result.stderr)
            self.assertEqual(sorted(str(path.relative_to(workspace)) for path in workspace.rglob('*')),
                             ['.masc', '.masc/auth', '.masc/auth/config.json'])
            self.assertEqual(config.read_text(), asked)

    @staticmethod
    def unused_port():
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            return str(listener.getsockname()[1])

    def test_a_workspace_nothing_started_in_is_read_and_refused_without_a_lease(self):
        # `setup-server` only reads, and the stop refuses before it signs a
        # local operator in. Where no server ever held the workspace neither
        # makes its lease.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-unheld-') as tmp:
            root = Path(tmp)
            workspace = root / 'workspace'
            workspace.mkdir()
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            port = self.unused_port()
            observed = subprocess.run([BINARY, 'setup-server', '--base-path', str(workspace), '--port', port],
                                      env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            self.assertEqual(observed.returncode, 0, observed.stderr)
            self.assertEqual(json.loads(observed.stdout)['status'], 'free')
            stopped = subprocess.run([BINARY, 'setup-stop-previous-owner', '--base-path', str(workspace),
                                      '--port', port, '--expected-version', '0.0.0'],
                                     env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            self.assertEqual(stopped.returncode, 1, stopped.stderr)
            receipt = json.loads(stopped.stdout)
            self.assertEqual(receipt['schema'], 'masc.setup_server_error.v1')
            self.assertIs(receipt['termination_requested'], False)
            self.assertEqual(receipt['refusal'], 'precondition_unmet')
            self.assertIn('No process holds the lease', receipt['error'])
            self.assertEqual(sorted(path.name for path in workspace.iterdir()), [])

    def test_an_owner_that_cannot_be_read_gives_no_status(self):
        # Which process holds the workspace is not known then, and a port
        # named free would be taken for a workspace with no server, whatever
        # the config asks for.
        assert BINARY is not None
        for config in ('{}', None):
            with self.subTest(config=config), tempfile.TemporaryDirectory(prefix='masc-setup-unread-') as tmp:
                root = Path(tmp)
                workspace = root / 'workspace'
                (workspace / '.masc/auth').mkdir(parents=True)
                if config is not None:
                    (workspace / '.masc/auth/config.json').write_text(config)
                # The lease root of a workspace is this directory; a file in
                # its place holds no lease that could be read.
                (workspace / '.masc-owner').write_text('')
                env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
                observed = subprocess.run(
                    [BINARY, 'setup-server', '--base-path', str(workspace), '--port', self.unused_port()],
                    env=env, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
                self.assertEqual(observed.returncode, 1, observed.stderr)
                document = json.loads(observed.stdout)
                self.assertEqual(document['schema'], 'masc.setup_server_unread.v1')
                self.assertIs(document['read_only'], True)
                self.assertIsInstance(document['error'], str)
                self.assertNotIn('status', document)
                self.assertEqual((workspace / '.masc-owner').read_text(), '')

    def test_an_owner_that_announces_nothing_is_named_and_not_signed_in_to(self):
        # A process holds the lease and announces no port: starting, shutting
        # down, announcing another port behind the lock of another process,
        # listening out of loopback reach, or started by a MASC that does not
        # announce. It is named by its pid, and nothing signs in to
        # it or stops it.
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-silent-') as tmp:
            root = Path(tmp)
            workspace = root / 'workspace'
            workspace.mkdir()
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            port = self.unused_port()
            with Announcement(workspace, port, 'none', env) as holder:
                observed = subprocess.run([BINARY, 'setup-server', '--base-path', str(workspace), '--port', port],
                                          env=env, capture_output=True, text=True, timeout=60,
                                          stdin=subprocess.DEVNULL)
                self.assertEqual(observed.returncode, 0, observed.stderr)
                document = json.loads(observed.stdout)
                self.assertEqual((document['status'], document['server_pid']), ('owner_unannounced', holder.pid))
                stopped = subprocess.run([BINARY, 'setup-stop-previous-owner', '--base-path', str(workspace),
                                          '--port', port, '--expected-version', '0.0.0'],
                                         env=env, capture_output=True, text=True, timeout=60,
                                         stdin=subprocess.DEVNULL)
                self.assertEqual(stopped.returncode, 1, stopped.stderr)
                receipt = json.loads(stopped.stdout)
                self.assertIs(receipt['termination_requested'], False)
                self.assertIn(f'pid {holder.pid}', receipt['error'])
                self.assertIn(f'kill {holder.pid}', receipt['error'])
                self.assertFalse((workspace / '.masc/auth/local-operator.session').exists())
                self.assertTrue(holder.alive())

    def test_a_workspace_server_on_another_port_is_named(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-setup-elsewhere-') as tmp:
            root = Path(tmp)
            workspace = root / 'workspace'
            workspace.mkdir()
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}
            announced, asked = self.unused_port(), self.unused_port()
            with Announcement(workspace, announced, 'account', env) as holder:
                observed = subprocess.run([BINARY, 'setup-server', '--base-path', str(workspace), '--port', asked],
                                          env=env, capture_output=True, text=True, timeout=60,
                                          stdin=subprocess.DEVNULL)
                self.assertEqual(observed.returncode, 0, observed.stderr)
                document = json.loads(observed.stdout)
                self.assertEqual((document['status'], document['server_pid'], document['server_port']),
                                 ('same_workspace_on_another_port', holder.pid, int(announced)))
                # The stop names the port too, before it signs anyone in.
                stopped = subprocess.run([BINARY, 'setup-stop-previous-owner', '--base-path', str(workspace),
                                          '--port', asked, '--expected-version', '0.0.0'],
                                         env=env, capture_output=True, text=True, timeout=60,
                                         stdin=subprocess.DEVNULL)
                self.assertEqual(stopped.returncode, 1, stopped.stderr)
                receipt = json.loads(stopped.stdout)
                self.assertIs(receipt['termination_requested'], False)
                self.assertIn(f'--port {announced}', receipt['error'])
                self.assertFalse((workspace / '.masc/auth/local-operator.session').exists())
                self.assertTrue(holder.alive())

    def restart_refused(self, workspace, port, env):
        """`masc restart` on a workspace it must leave alone: exit 1, and no
        replacement was started. Returns what it wrote to stderr."""
        result = subprocess.run([BINARY, 'restart', '--base-path', str(workspace), '--port', str(port)],
                                env=env, capture_output=True, text=True, timeout=60,
                                stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn('Started pid', result.stdout)
        self.assertNotIn('to stop', result.stdout)
        self.assertFalse((workspace / '.masc/logs').exists(), 'restart opened a log for a replacement')
        return result.stderr

    def test_restart_preserves_the_owner_when_the_replacement_refuses_decision_settings(self):
        # Both v0.93.1 and v0.94.0 shipped this switch even without a key.
        # An unread table may also hold exclusions. None of these errors
        # may stop the owner or edit the operator's settings.
        with tempfile.TemporaryDirectory(prefix='masc-restart-decisions-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            runtime = workspace / '.masc/config/runtime.toml'
            runtime.parent.mkdir(parents=True)
            current = (ROOT / 'config/runtime.toml').read_text()
            disabled = '\nworkspace_memory_selection_enabled = false'
            for header, extra in (('decision_service', ''), ('typesafeai', disabled),
                                  ('system_one', disabled)):
                with self.subTest(header=header):
                    previous = _swap_fixture(
                        current, '[system_one]', f'[{header}]' + extra,
                        what='the default decision table')
                    runtime.write_text(previous)
                    with Recorder() as standin, Announcement(workspace, standin.port, 'account', env) as holder:
                        said = self.restart_refused(workspace, standin.port, env)
                        self.assertTrue(holder.alive())
                        self.assertEqual([(method, path) for method, path, _ in standin.requests],
                                         [('GET', '/health')])
                        self.assertEqual(runtime.read_text(), previous)
                        if header != 'system_one':
                            self.assertIn(header, said)
                            self.assertIn('[system_one]', said)

    def test_restart_leaves_a_workspace_it_cannot_stop_alone(self):
        # Restart stops only the lease owner that announces the port, and
        # starts a server only when nothing holds the workspace. Every other
        # holder is named and left running, and nothing is sent to the port.
        assert BINARY is not None

        def scratch(tmp):
            root = Path(tmp)
            workspace = root / 'workspace'
            workspace.mkdir()
            return workspace, {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}

        with self.subTest('an owner that announces nothing'), \
                tempfile.TemporaryDirectory(prefix='masc-restart-silent-') as tmp:
            workspace, env = scratch(tmp)
            with Recorder() as standin, Announcement(workspace, standin.port, 'none', env) as holder:
                said = self.restart_refused(workspace, standin.port, env)
                self.assertIn(f'pid {holder.pid} holds', said)
                self.assertIn(f'kill {holder.pid}', said)
                self.assertIn('Nothing was stopped or started.', said)
                self.assertEqual(standin.requests, [])
                self.assertTrue(holder.alive())
        with self.subTest('a workspace server on another port'), \
                tempfile.TemporaryDirectory(prefix='masc-restart-elsewhere-') as tmp:
            workspace, env = scratch(tmp)
            announced = self.unused_port()
            with Recorder() as standin, Announcement(workspace, announced, 'account', env) as holder:
                said = self.restart_refused(workspace, standin.port, env)
                self.assertIn(f'(pid {holder.pid}) serves port {announced}', said)
                self.assertIn(f'--port {announced}', said)
                self.assertIn('Nothing was stopped or started', said)
                self.assertEqual(standin.requests, [])
                self.assertTrue(holder.alive())
        with self.subTest('a workspace server that does not answer'), \
                tempfile.TemporaryDirectory(prefix='masc-restart-mute-') as tmp:
            workspace, env = scratch(tmp)
            port = self.unused_port()
            with Announcement(workspace, port, 'account', env) as holder:
                said = self.restart_refused(workspace, port, env)
                self.assertIn(f'(pid {holder.pid}) announces port {port} and does not answer there',
                              said)
                self.assertTrue(holder.alive())
        with self.subTest('a listener with no lease owner behind it'), \
                tempfile.TemporaryDirectory(prefix='masc-restart-foreign-') as tmp:
            workspace, env = scratch(tmp)
            with Recorder() as standin:
                said = self.restart_refused(workspace, standin.port, env)
                self.assertIn(f'Port {standin.port} is held by a process that is not', said)
                self.assertEqual(standin.requests, [])

    @staticmethod
    def stop_scratch(tmp):
        root = Path(tmp)
        workspace = root / 'workspace'
        workspace.mkdir()
        return workspace, {'PATH': '/usr/bin:/bin', 'HOME': tmp, 'XDG_CONFIG_HOME': str(root / 'config')}

    @staticmethod
    def stop(workspace, port, env):
        return subprocess.run([BINARY, 'stop', '--base-path', str(workspace), '--port', str(port)],
                              env=env, capture_output=True, text=True, timeout=60,
                              stdin=subprocess.DEVNULL)

    def test_stop_ends_the_server_and_returns_once_the_workspace_is_free(self):
        # Stop sends one SIGTERM to the lease owner that announces the port
        # and returns 0 only once no process holds the workspace. Nothing is
        # sent to the port.
        assert BINARY is not None
        with self.subTest('the server that announces the port'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-server-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            with Recorder() as standin, Announcement(workspace, standin.port, 'account', env) as holder:
                result = self.stop(workspace, standin.port, env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(f'(pid {holder.pid}) on port {standin.port} to stop', result.stdout)
                self.assertIn(f'pid {holder.pid} let go of the workspace after', result.stdout)
                self.assertIn('No process holds the lease of', result.stdout)
                self.assertEqual(holder.process.wait(timeout=30), -signal.SIGTERM)
                self.assertEqual(standin.requests, [])
        with self.subTest('a server that withdraws its announcement before it exits'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-draining-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            port = self.unused_port()
            with Announcement(workspace, port, 'account', env, ignores_sigterm=True) as holder:
                stop = subprocess.Popen(
                    [BINARY, 'stop', '--base-path', str(workspace), '--port', port],
                    env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE, text=True)
                said = Lines(stop.stdout)

                def line():
                    written = said.next()
                    self.assertIsNotNone(written, 'stop ended before it wrote this line')
                    return written

                try:
                    self.assertIn(f'(pid {holder.pid}) on port {port} to stop', line())
                    self.assertIn('Ctrl-C stops watching, not the shutdown', line())
                    holder.withdraw()
                    self.assertIn(
                        f'pid {holder.pid} withdrew its announcement of port {port} and still holds',
                        line())
                    # The holder still has the lease, so stop goes on waiting.
                    with self.assertRaises(subprocess.TimeoutExpired):
                        stop.wait(timeout=1)
                    holder.leave()
                    self.assertEqual(stop.wait(timeout=30), 0, stop.stderr.read())
                    self.assertIn(f'pid {holder.pid} let go of the workspace after', line())
                    self.assertIsNone(said.next())
                finally:
                    if stop.poll() is None:
                        stop.kill()
                        stop.wait(timeout=30)
                    said.thread.join(timeout=30)
                    stop.stdout.close()
                    stop.stderr.close()
        with self.subTest('a workspace nobody holds'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-unheld-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            result = self.stop(workspace, self.unused_port(), env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('No process holds the lease of', result.stdout)
            self.assertIn('Nothing to stop.', result.stdout)
            self.assertEqual(sorted(path.name for path in workspace.iterdir()), [])

    def test_stop_reports_losing_access_after_the_request(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-stop-moved-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            port = self.unused_port()
            with Announcement(workspace, port, 'account', env, ignores_sigterm=True) as holder:
                with subprocess.Popen(
                        [BINARY, 'stop', '--base-path', str(workspace), '--port', str(port)],
                        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True) as stop:
                    said = Lines(stop.stdout)
                    moved = workspace.with_name('moved')
                    try:
                        self.assertIn(f'(pid {holder.pid}) on port {port} to stop', said.next())
                        # The same process still holds the lease, but the path we
                        # asked about can no longer identify its owner.
                        workspace.rename(moved)
                        self.assertEqual(stop.wait(timeout=30), 1)
                        self.assertIn('could not verify release', stop.stderr.read())
                        self.assertTrue(holder.alive())
                    finally:
                        if moved.exists():
                            moved.rename(workspace)
                        holder.leave()
                        stop.wait(timeout=30)
                        said.thread.join(timeout=30)

    def test_stop_leaves_a_workspace_it_cannot_stop_alone(self):
        # Only the lease owner that announces the port is asked to stop. Any
        # other holder is named and left running, and stop returns 1: the
        # workspace is still held.
        assert BINARY is not None
        with self.subTest('an owner that announces nothing'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-silent-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            with Recorder() as standin, Announcement(workspace, standin.port, 'none', env) as holder:
                result = self.stop(workspace, standin.port, env)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(f'pid {holder.pid} holds', result.stderr)
                self.assertIn('Nothing was stopped.', result.stderr)
                self.assertEqual(result.stdout, '')
                self.assertEqual(standin.requests, [])
                self.assertTrue(holder.alive())
        with self.subTest('a workspace server on another port'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-elsewhere-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            announced = self.unused_port()
            with Recorder() as standin, Announcement(workspace, announced, 'account', env) as holder:
                result = self.stop(workspace, standin.port, env)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(f'(pid {holder.pid}) serves port {announced}', result.stderr)
                self.assertIn(f'--port {announced}', result.stderr)
                self.assertIn('Nothing was stopped.', result.stderr)
                self.assertEqual(result.stdout, '')
                self.assertEqual(standin.requests, [])
                self.assertTrue(holder.alive())
        with self.subTest('a lease that cannot be read'), \
                tempfile.TemporaryDirectory(prefix='masc-stop-unread-') as tmp:
            workspace, env = self.stop_scratch(tmp)
            # The lease root of a workspace is this directory; a file in its
            # place holds no lease that could be read.
            (workspace / '.masc-owner').write_text('')
            result = self.stop(workspace, self.unused_port(), env)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn('could not be checked', result.stderr)
            self.assertIn('Nothing was stopped.', result.stderr)
            self.assertEqual(result.stdout, '')
            self.assertEqual((workspace / '.masc-owner').read_text(), '')

    def test_recording_does_not_overwrite_a_preexisting_partial_file(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-default-partial-') as tmp:
            root = Path(tmp)
            config = root / 'config/masc'
            config.mkdir(parents=True)
            sentinel = root / 'operator-file'
            sentinel.write_text('preserve me\n')
            partial = config / 'default-base-path.partial'
            partial.symlink_to(sentinel)
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp,
                   'XDG_CONFIG_HOME': str(root / 'config')}
            workspace = root / 'workspace'
            initialized = subprocess.run(
                [BINARY, 'init', '--base-path', str(workspace), '--record-default'],
                env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(initialized.returncode, 0, initialized.stderr)
            self.assertEqual(sentinel.read_text(), 'preserve me\n')
            self.assertTrue(partial.is_symlink())
            record = config / 'default-base-path'
            self.assertFalse(record.is_symlink())
            self.assertEqual(record.read_text(), str(workspace.resolve()) + '\n')
            self.assertEqual(record.stat().st_mode & 0o777, 0o600)
            self.assertEqual(sorted(path.name for path in config.iterdir()),
                             ['default-base-path', 'default-base-path.partial'])

    def test_failed_record_publication_cleans_only_its_own_temporary_file(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='masc-default-publish-') as tmp:
            root = Path(tmp)
            config = root / 'config/masc'
            record = config / 'default-base-path'
            record.mkdir(parents=True)
            sentinel = record / 'operator-file'
            sentinel.write_text('preserve me\n')
            env = {'PATH': '/usr/bin:/bin', 'HOME': tmp,
                   'XDG_CONFIG_HOME': str(root / 'config')}
            initialized = subprocess.run(
                [BINARY, 'init', '--base-path', str(root / 'workspace'), '--record-default'],
                env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(initialized.returncode, 0, initialized.stderr)
            self.assertIn('default workspace not recorded: could not write', initialized.stdout)
            self.assertEqual(sentinel.read_text(), 'preserve me\n')
            self.assertEqual([path.name for path in config.iterdir()], ['default-base-path'])

    def test_old_state_is_reported_before_any_setup_changes(self):
        old_goal = {'id':'old-goal','title':'Old goal','phase':'executing','priority':3,
                    'created_at':'2020-01-01T00:00:00Z','updated_at':'2020-01-01T00:00:00Z'}
        states = [
            ('config/keepers/imp.toml', '[keeper]\n'),
            ('config/keepers/imp.toml', '[keeper]\ninstructions = ""\n'),
            ('config/keepers/imp.toml', '[keeper]\ninstructions = "OPERATOR_TODO"\n'),
            ('config/keepers/bad name.toml', '[keeper]\ninstructions = "Act on assigned tasks."\n'),
            ('config/keepers/imp.toml', '[keeper]\nautoboot_enabled = true\n'),
            ('goals.json', json.dumps({'version':1,'updated_at':'2020-01-01T00:00:00Z','goals':[old_goal]})),
            ('goal_verifications.json', json.dumps({'version':1,'updated_at':'2020-01-01T00:00:00Z',
                'records':[{'goal_id':'old-goal','updated_at':'2020-01-01T00:00:00Z','completion':{'state':'proven'}}]})),
            ('goal-verification-runs.jsonl', json.dumps({'event':'register','id':'old-run','started_at':1,
                'registration':{'goal_id':'old-goal','review_kind':'proof','authority_actor':'old'}})+'\n'),
            ('goals.json.last-good', json.dumps({'version':1,'updated_at':'2020-01-01T00:00:00Z','goals':[old_goal]})),
        ]
        for relative, content in states:
            with self.subTest(relative=relative), tempfile.TemporaryDirectory(prefix='masc-setup-preflight-') as tmp:
                base=Path(tmp);path=base/'.masc'/relative;path.parent.mkdir(parents=True);path.write_text(content)
                def snapshot():
                    return {str(p.relative_to(base)):(p.read_bytes(),p.stat().st_ino,p.stat().st_mode,p.stat().st_mtime_ns)
                            for p in base.rglob('*') if p.is_file()}
                before=snapshot()
                result=subprocess.run([BINARY,'setup','--base-path',str(base),'--no-browser'],
                    env={'PATH':'/usr/bin:/bin','HOME':tmp},capture_output=True,text=True,timeout=30)
                self.assertNotEqual(result.returncode,0)
                self.assertIn(str(path),result.stderr)
                self.assertIn('choose_new_workspace',result.stderr)
                self.assertIn('return_without_changes',result.stderr)
                self.assertIn('No workspace files were changed',result.stderr)
                self.assertEqual(snapshot(),before)
                self.assertFalse((base/'.masc/auth').exists())
                self.assertFalse((base/'.masc/config/runtime.toml').exists())

    def test_sandbox_selection_is_refused_before_any_work(self):
        """--sandbox-profile / --microvm-backend pairing, checked as usage.

        setup used to require Docker whatever profile the keeper declared, and
        offered no way to say otherwise, so a mac without Docker could not
        finish setup at all (measured on a fresh mac, 2026-09-10). cmdliner
        cannot express "this flag only means something under that value", so
        the rule is checked in the command and has to keep reporting as usage
        rather than silently ignoring the flag.
        """
        cases = [
            (['--sandbox-profile','nope'], '--sandbox-profile takes one of'),
            (['--microvm-backend','nerdctl_kata'], '--microvm-backend requires --sandbox-profile microvm'),
            (['--sandbox-profile','docker','--microvm-backend','nerdctl_kata'],
             '--microvm-backend requires --sandbox-profile microvm'),
            (['--sandbox-profile','microvm','--microvm-backend','bogus'],
             '--microvm-backend takes one of'),
            # Setup does not choose a microVM runtime on the operator's behalf.
            (['--sandbox-profile','microvm'], '--microvm-backend'),
        ]
        for extra, expected in cases:
            with self.subTest(extra=extra), tempfile.TemporaryDirectory(prefix='masc-setup-sandbox-') as tmp:
                base = Path(tmp) / 'ws'
                base.mkdir()
                result = subprocess.run(
                    [BINARY,'setup','--base-path',str(base),'--no-browser'] + extra,
                    env={'PATH':'/usr/bin:/bin','HOME':tmp},
                    capture_output=True, text=True, timeout=60)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)
                # Refused as usage: nothing was seeded on the way out.
                self.assertFalse((base/'.masc').exists(), 'a usage error must not seed a workspace')

    def scenario(self, foreign=False, missing_key=False, stale_token=False, linked_root=False, unsupported_sandbox=False, refuse_load=False,
                 holder_kind='account', withdraw_at=None, while_waiting=None, own_server=False,
                 reads_another_directory=False):
        # holder_kind: what the lease holder behind the stand-in announces.
        # withdraw_at: 'ready' or 'load', the answer before which that
        # holder withdraws its announcement, as a server that shuts down does.
        # while_waiting: before any check of a model the announced owner
        # either becomes ready, withdraws the announcement or leaves.
        # own_server: nothing holds the workspace and the port is free, so
        # setup starts the real server and waits for the kernel to name it.
        # reads_another_directory: the server that was already running reads
        # another file than the one setup checked.
        with tempfile.TemporaryDirectory(prefix='masc-setup-') as tmp:
            root = Path(tmp).resolve()
            base = root / 'workspace'
            base.mkdir()
            home_dir = root / 'home'
            home_dir.mkdir()
            commands = root / 'commands'
            commands.mkdir()
            docker = commands / 'docker'
            docker.write_text("#!/bin/sh\nif [ \"$1\" = info ]; then echo '{\"OSType\":\"linux\",\"SecurityOptions\":[]}'; fi\nexit 0\n")
            docker.chmod(0o755)
            # The browser openers `masc dashboard` looks up on PATH (open on
            # macOS, xdg-open elsewhere). Each writes down the page it was
            # handed, and no browser starts.
            opened = root / 'opened'
            for name in ('open', 'xdg-open'):
                opener = commands / name
                opener.write_text("#!/bin/sh\nprintf '%s\\n' \"$1\" >> '" + str(opened) + "'\n")
                opener.chmod(0o755)
            env = {key: value for key, value in os.environ.items()
                   if key in ('PATH', 'HOME', 'LANG', 'TMPDIR')}
            env['HOME'] = str(home_dir)
            env['XDG_CONFIG_HOME'] = str(root / 'user-config')
            env['PATH'] = str(commands) + os.pathsep + env['PATH']
            def run(*args, timeout=30):
                return subprocess.run([BINARY, *args, '--base-path', str(base)],
                                      env=env, text=True, capture_output=True, timeout=timeout)
            initialized = run('init')
            self.assertEqual(initialized.returncode, 0, initialized.stderr)
            # `masc init` on its own still names every file it writes.
            self.assertIn('wrote  ', initialized.stdout)
            config = base / '.masc/config'
            runtime = config / 'runtime.toml'
            runtime.write_bytes(_swap_fixture(
                (ROOT / 'scripts/fixtures/release-evidence/runtime.toml').read_bytes(),
                b'ollama_cloud', b'setup_fixture', what='provider ollama_cloud'))
            # setup_fixture/setup-fixture-owned-model is the one catalog row no
            # other runtime names, so a pass here cannot be an embedded alias
            # answering in its place.
            runtime.write_text(_swap_fixture(
                runtime.read_text(), 'deepseek-v4.1-flash', 'setup-fixture-owned-model',
                what='model deepseek-v4.1-flash'))
            if missing_key:
                runtime = config / 'runtime.toml'
                # The shared fixture already declares one credentials table for
                # this provider (#37316 made the loopback smoke hermetic with an
                # inline value). Appending a second table for the same provider
                # is a duplicate-table TOML error, and the command then exits
                # before it can print its receipt -- which is what this test
                # reads. Swap the declared block instead of adding one.
                inline = ('[providers.setup_fixture.credentials]\n'
                          'type = "inline"\n'
                          'value = "release-evidence-loopback"\n')
                env_block = ('[providers.setup_fixture.credentials]\n'
                             'type = "env"\n'
                             'key = "MASC_SETUP_TEST_KEY"\n')
                text = runtime.read_text()
                text = _swap_fixture(
                    text, inline, env_block,
                    what='the inline credentials block this test swaps')
                runtime.write_text(text)
            # Read after `masc init` above, so what init seeds is in it.
            def keeper_declarations():
                return {path.name: path.read_bytes() for path in (config / 'keepers').glob('*.toml')}
            declared = keeper_declarations()
            revision = 'f' * 64
            loaded = ('/api/v1/runtime/models', {'expected_revision': revision, 'changes': []})
            fixture_key = 'a' * 64
            revoked_session = 'sess-revoked.' + 'c' * 64
            fresh_session = 'sess-fresh.' + 'b' * 64
            if not own_server:
                auth_dir = base / '.masc/auth'
                auth_dir.mkdir(parents=True, exist_ok=True)
                os.chmod(auth_dir, 0o700)
                key_file = auth_dir / 'local-operator.key'
                key_file.write_text(fixture_key + '\n')
                os.chmod(key_file, 0o600)
            if stale_token:
                session_file = base / '.masc/auth/local-operator.session'
                session_file.parent.mkdir(parents=True, exist_ok=True)
                session_file.write_text(revoked_session + '\n')
                os.chmod(session_file, 0o600)
            posted = []
            link_requests = []
            accepted_auth = []
            late_sign_ins = []
            model_requests = []
            held = {}
            def withdraw_before(answer):
                if withdraw_at == answer and 'withdrawn' not in held:
                    held['withdrawn'] = True
                    held['holder'].withdraw()
            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    # /health/ready and the compact /health: setup reads no
                    # identity from the port, the kernel names the server.
                    if self.path == '/health/ready':
                        # The model check waits here, and the server step checks again.
                        checked = 'checked' in held
                        held['checked'] = True
                        if checked:
                            withdraw_before('ready')
                        if while_waiting == 'starts' and checked:
                            held['ready_after_wait'] = True
                        elif while_waiting is not None:
                            if checked and 'waited' not in held:
                                held['waited'] = True
                                if while_waiting == 'withdraws':
                                    held['holder'].withdraw()
                                else:
                                    held['holder'].leave()
                            self.send({'ready': False}, status=503, retry_after='1')
                            return
                    if self.path == '/api/v1/runtime/config/raw':
                        if self.signed_in():
                            read = root / 'other-config' if reads_another_directory else config
                            self.send({'source_text': runtime.read_text(), 'source_revision': revision,
                                       'path': str(read / 'runtime.toml')})
                        return
                    if self.path == '/auth/session':
                        if self.signed_in():
                            self.send({})
                        return
                    self.send({'server': 'masc', 'version': '0.0.0', 'ready': True})
                def signed_in(self):
                    session_file = base / '.masc/auth/local-operator.session'
                    expected = session_file.read_text().strip() if session_file.exists() else ''
                    cookie_header = self.headers.get('Cookie') or ''
                    csrf_header = self.headers.get('X-Masc-Csrf-Token') or ''
                    if (not expected or expected == revoked_session
                            or cookie_header != '__Host-masc_session=' + expected
                            or not csrf_header):
                        self.send_response(401)
                        self.end_headers()
                        return False
                    accepted_auth.append((self.path, cookie_header, csrf_header))
                    return True
                def do_POST(self):
                    if self.path == '/v1/chat/completions':
                        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        model_requests.append(request)
                        results = [message for message in request['messages'] if message['role'] == 'tool']
                        if results:
                            # Consume the actual native challenge tool result;
                            # the fixture never receives the nonce beforehand.
                            challenge = json.loads(results[-1]['content'])['challenge']
                            message = {'role':'assistant','content':json.dumps({'challenge':challenge})}
                            finish = 'stop'
                        else:
                            name = request['tools'][0]['function']['name']
                            message = {'role':'assistant','content':None,'tool_calls':[{
                                'id':'readiness-fixture-call','type':'function',
                                'function':{'name':name,'arguments':'{}'}}]}
                            finish = 'tool_calls'
                        if request.get('stream'):
                            delta = dict(message)
                            if 'tool_calls' in delta:
                                delta['tool_calls'] = [dict(call,index=index) for index,call in enumerate(delta['tool_calls'])]
                            chunks = [dict(id='fixture',object='chat.completion.chunk',created=0,model=request['model'],
                                           choices=[dict(index=0,delta=delta,finish_reason=None)]),
                                      dict(id='fixture',object='chat.completion.chunk',created=0,model=request['model'],
                                           choices=[dict(index=0,delta={},finish_reason=finish)])]
                            data = (''.join('data: '+json.dumps(chunk)+'\n\n' for chunk in chunks)+'data: [DONE]\n\n').encode()
                            self.send_response(200)
                            self.send_header('Content-Type','text/event-stream')
                            self.send_header('Content-Length',str(len(data)))
                            self.end_headers()
                            self.wfile.write(data)
                        else:
                            self.send(dict(id='fixture',object='chat.completion',created=0,model=request['model'],
                                           choices=[dict(index=0,message=message,finish_reason=finish)],
                                           usage=dict(prompt_tokens=1,completion_tokens=1,total_tokens=2)))
                        return
                    if self.path == '/api/v1/auth/local-login':
                        if 'withdrawn' in held:
                            late_sign_ins.append(self.path)
                        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        if body.get('key') != fixture_key:
                            self.send({'error': 'invalid_key'}, status=401)
                            return
                        data = json.dumps({
                            'user_id': 'usr-local',
                            'expires_at_ms': 9999999999999,
                            'csrf_token': 'fixture-csrf',
                        }).encode()
                        self.send_response(200)
                        self.send_header('Content-Type', 'application/json')
                        self.send_header('Set-Cookie', f'__Host-masc_session={fresh_session}; Path=/; HttpOnly; SameSite=Lax')
                        self.send_header('Content-Length', str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                    if self.path == '/api/v1/auth/local-login-links':
                        # `masc dashboard` signs in with the key, not a session.
                        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        link_requests.append(body)
                        if body.get('key') != fixture_key:
                            self.send({'error': 'invalid_key'}, status=401)
                        else:
                            self.send({'code': 'fixture-link-code'})
                        return
                    if not self.signed_in():
                        return
                    if self.path == '/api/v1/runtime/models/check':
                        # The model answers the server, which says so step by step.
                        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                        said = {'step': 0, 'account': 'setup_fixture', 'answered': True, 'usable': True,
                                'check_id': request['check_id'], 'source_revision': request['expected_revision'],
                                'seconds': 1, 'model': 'setup-fixture-owned-model'}
                        data = f'event: step\ndata: {json.dumps(said)}\n\n'.encode()
                        self.send_response(200)
                        self.send_header('Content-Type', 'text/event-stream')
                        self.send_header('Content-Length', str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                    posted.append((self.path, json.loads(self.rfile.read(int(self.headers['Content-Length'])))))
                    if self.path == '/api/v1/runtime/models':
                        withdraw_before('load')
                        if refuse_load:
                            self.send({'error': 'fixture settings refused'}, status=503)
                        else:
                            self.send({'ok': True, 'revision': revision, 'undo': [],
                                       'warnings': ['fixture job has no model']})
                    else:
                        self.send({'error': 'unexpected setup request'}, status=404)
                def send(self, body, status=200, retry_after=None):
                    data = json.dumps(body).encode()
                    self.send_response(status)
                    if retry_after is not None:
                        self.send_header('Retry-After', retry_after)
                    self.send_header('Content-Type', 'application/json')
                    self.send_header('Content-Length', str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                def log_message(self, *args):
                    pass
            with http.server.HTTPServer(('127.0.0.1', 0), Handler) as server:
                path = config / 'runtime.toml'
                path.write_text(_swap_fixture(
                    path.read_text(), 'http://127.0.0.1:9/v1',
                    'http://127.0.0.1:'+str(server.server_port)+'/v1',
                    what='base_url http://127.0.0.1:9/v1'))
                thread = threading.Thread(target=server.serve_forever)
                thread.start()
                holding = contextlib.ExitStack()
                try:
                    if not foreign and not own_server and not missing_key:
                        # The kernel names this helper as the server of the
                        # workspace on the stand-in's port. A listener with
                        # no lease holder behind it is not that server. Without
                        # a server setup asks the model itself, so it needs the
                        # key.
                        held['holder'] = holding.enter_context(
                            Announcement(base, server.server_port, holder_kind, env))
                    if linked_root:
                        # Linked after the helper took the lease: taking the
                        # lease refuses a workspace whose .masc is a link, and
                        # a server boot takes it the same way. So this is not
                        # a state a server boots into; the case checks that
                        # setup reads and writes its own files through the
                        # link.
                        volume = base / 'deployment-volume'
                        (base / '.masc').rename(volume)
                        (base / '.masc').symlink_to(volume, target_is_directory=True)
                    verification = run('runtime-verify','setup_fixture.setup-fixture-owned-model')
                    receipt = json.loads(verification.stdout)
                    self.assertEqual(receipt['schema'],'masc.runtime_verification.v1')
                    self.assertEqual(receipt['runtime_id'],'setup_fixture.setup-fixture-owned-model')
                    if missing_key:
                        self.assertEqual(verification.returncode,2,verification.stderr)
                        self.assertEqual(receipt['status'],'unavailable')
                        self.assertEqual(receipt['failure']['code'],'missing_credential')
                    else:
                        self.assertEqual(verification.returncode,0,verification.stdout+verification.stderr)
                        self.assertEqual(receipt['status'],'verified')
                        self.assertEqual(receipt['model'],'setup-fixture-owned-model')
                        self.assertEqual(receipt['observed_model'],'setup-fixture-owned-model')
                        self.assertEqual(receipt['checks'],{'response':True,'tool_called':True,'tool_roundtrip':True})
                    before_setup = len(model_requests)
                    # The server setup starts gets no sandbox, the way the
                    # wizard runs setup on a workspace it opens again; every
                    # other case names Docker, whose stand-in answers.
                    sandbox_args = (['--sandbox-profile','microvm','--microvm-backend','microsandbox'] if unsupported_sandbox
                                    else ['--sandbox-profile','docker'])
                    patchbay = None
                    if own_server:
                        # A real boot: setup waits for its server as long as
                        # it boots, so the time limit of this call bounds it
                        # and the steps after it.
                        setup_port = self.unused_port()

                        def observed_status():
                            # An owner that cannot be read answers a document
                            # without a status; the document says why.
                            document = json.loads(run('setup-server', '--port', setup_port).stdout)
                            if document.get('status') is None:
                                self.fail('setup-server named no status: %r' % (document,))
                            return document

                        def freed_within(seconds):
                            deadline = time.monotonic() + seconds
                            while time.monotonic() < deadline:
                                if observed_status()['status'] == 'free':
                                    return True
                                time.sleep(.2)
                            return observed_status()['status'] == 'free'

                        try:
                            result = run('setup', '--no-browser', '--port', setup_port, timeout=240)
                            if result.returncode == 0:
                                # What the wizard runs next, against the
                                # server setup left running.
                                patchbay = run('dashboard', '--port', setup_port, '--page', 'patchbay')
                        finally:
                            # Setup leaves the server it started running once
                            # it finishes, and stops it when it does not. One
                            # left running is ended here, before its
                            # workspace is removed under it.
                            left = observed_status()
                            if 'server_pid' in left:
                                os.kill(left['server_pid'], signal.SIGTERM)
                                if not freed_within(60):
                                    os.kill(left['server_pid'], signal.SIGKILL)
                                    self.assertTrue(freed_within(15), 'the server setup left did not end')
                    else:
                        left = None
                        result = run('setup', '--no-browser', '--port', str(server.server_port), *sandbox_args)
                        if result.returncode == 0:
                            patchbay = run('dashboard', '--port', str(server.server_port), '--page', 'patchbay')
                    holder_alive = held['holder'].alive() if 'holder' in held else None
                finally:
                    holding.close()
                    server.shutdown()
                    thread.join()
            # Setup writes no Keeper file: the first Keeper is made on the
            # Patchbay. No boot request reached the server either; `posted`
            # below names every request that went out with the session.
            self.assertEqual(keeper_declarations(), declared)
            if result.returncode != 0:
                self.assertNotIn('--page patchbay', result.stdout)
                self.assertIsNone(patchbay)
                self.assertEqual(link_requests, [])
            if holder_kind == 'none' or while_waiting in ('leaves', 'withdraws'):
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(len(model_requests), before_setup)
                self.assertEqual(accepted_auth, [])
                self.assertNotIn('choose another connection', result.stderr)
            if while_waiting == 'starts':
                self.assertTrue(held.get('ready_after_wait'))
                self.assertEqual(len(model_requests), before_setup)
                self.assertEqual([path for path, _, _ in accepted_auth].count('/api/v1/runtime/models/check'), 1)
            if holder_kind == 'none':
                # The stand-in answers on the port, and the kernel names no
                # server there: nothing is minted, sent or started.
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(posted, [])
                self.assertFalse((base / '.masc/auth/local-operator.session').exists())
                self.assertIn(f"pid {held['holder'].pid} holds", result.stderr)
                self.assertIn('No server was started or signed in to.', result.stderr)
                self.assertIs(holder_alive, True)
            elif own_server:
                # The kernel named the server setup started, on the port setup
                # gave it. Only then was the operator signed in to it and the
                # session cookie sent: the real server accepted both. Nothing
                # of this went to the model stand-in, which listens on another
                # port.
                self.assertIn('Local operator credential ready.', result.stderr)
                self.assertIn('The running workspace has loaded your saved model settings.', result.stdout)
                self.assertTrue((base / '.masc/auth/local-operator.key').exists())
                self.assertTrue((base / '.masc/auth/local-operator.session').exists())
                self.assertEqual(posted, [])
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn('Sandbox: skipped.', result.stdout)
                # The server stays for the dashboard, and the real server
                # gives the Patchbay's one-time sign-in link.
                self.assertEqual(left['status'], 'same_workspace', 'setup stopped the server it started')
                self.assertEqual(patchbay.returncode, 0, patchbay.stdout + patchbay.stderr)
                self.assertRegex(patchbay.stdout,
                                 r'http://127\.0\.0\.1:' + setup_port + r'/auth/local\?page=patchbay#\S+')
                self.assertEqual(len(opened.read_text().splitlines()), 1)
            elif while_waiting == 'leaves':
                # The server setup found left before it was ready. Setup says
                # so at once; it does not wait on for a process that is gone.
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(posted, [])
                self.assertFalse((base / '.masc/auth/local-operator.session').exists())
                self.assertIn('No process holds the lease of', result.stderr)
                self.assertIn('Nothing was signed in to', result.stderr)
            elif while_waiting == 'withdraws':
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(posted, [])
                self.assertFalse((base / '.masc/auth/local-operator.session').exists())
                self.assertIn(f"(pid {held['holder'].pid}) withdrew its announcement", result.stderr)
                self.assertIn('Nothing was signed in to', result.stderr)
            elif withdraw_at == 'ready':
                # The model check signed in to it. The kernel is asked again
                # after that, and the operator is not.
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(posted, [])
                self.assertEqual(late_sign_ins, [])
                self.assertIn(f"(pid {held['holder'].pid}) withdrew its announcement", result.stderr)
            elif withdraw_at == 'load':
                # And again once the server loaded the model settings: a server
                # on its way out is not the one the Patchbay opens on.
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(posted, [loaded])
                self.assertIn(f"(pid {held['holder'].pid}) withdrew its announcement", result.stderr)
            elif foreign or missing_key or unsupported_sandbox:
                # A model that fails its check exits 3, the status the wizard
                # goes back to its model step on; every other failure exits 1.
                # The model passes in the other two, so they reach the
                # sandbox and the server.
                self.assertEqual(result.returncode, 3 if missing_key else 1, result.stdout + result.stderr)
                self.assertEqual(posted, [])
                # Only the model check of a running server signs in.
                self.assertEqual((base / '.masc/auth/local-operator.session').exists(), unsupported_sandbox)
                self.assertIn('MASC_SETUP_TEST_KEY' if missing_key else 'microsandbox: ' if unsupported_sandbox
                              else f'Port {server.server_port} is in use by a process that does not hold', result.stderr)
            elif reads_another_directory:
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(posted, [])
                self.assertIs(holder_alive, True)
                self.assertIn('reads its settings from a different configuration directory', result.stderr)
            elif refuse_load:
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(posted, [loaded])
                self.assertIn('fixture settings refused', result.stderr)
                self.assertIn('Loading the saved model settings', result.stderr)
            else:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                # The model settings were the last thing sent: no Keeper boot.
                self.assertEqual(posted, [loaded])
                self.assertIn('fixture job has no model', result.stdout)
                # Setup left the server running, and points at the Patchbay.
                self.assertIs(holder_alive, True)
                self.assertIn('masc dashboard --page patchbay', result.stdout)
                persisted = (base / '.masc/auth/local-operator.session').read_text().strip()
                self.assertEqual(persisted, fresh_session)
                self.assertTrue(all(cookie == '__Host-masc_session=' + persisted for _, cookie, _ in accepted_auth))
                self.assertTrue(all(bool(csrf) for _, _, csrf in accepted_auth))
                self.assertIn('Model response and harmless tool roundtrip verified.', result.stdout)
                # setup runs init as one step: routine per-file and per-Skill
                # lines are folded into the closing count line.
                self.assertNotIn('skip   ', result.stdout)
                self.assertNotIn('is up to date', result.stdout)
                self.assertRegex(result.stdout, r'init: \d+ written, \d+ skipped, \d+ failed')
                self.assertNotIn('\x1b[', result.stdout)
                self.assertNotIn('\U0001F56F', result.stdout)
                # runtime-verify asked it. The server answers for it in setup.
                self.assertEqual(len(model_requests),2)
                self.assertTrue(all(request['model']=='setup-fixture-owned-model' for request in model_requests))
                self.assertTrue(any(message['role']=='tool' for message in model_requests[-1]['messages']))
                self.assertNotIn(persisted, result.stdout)
                # The image is promoted in the configuration setup initialized
                # and starts its server with.
                self.assertIn('[images.base.docker]', (config / 'sandbox-image-builds.toml').read_text())
                # The dashboard signs in with the operator key and hands the
                # browser a page that goes to the Patchbay.
                link = f'http://127.0.0.1:{server.server_port}/auth/local?page=patchbay#fixture-link-code'
                self.assertEqual(patchbay.returncode, 0, patchbay.stdout + patchbay.stderr)
                self.assertIn(link, patchbay.stdout)
                self.assertEqual(link_requests, [{'key': fixture_key}])
                handed = opened.read_text().splitlines()
                self.assertEqual(len(handed), 1)
                self.assertIn(link, Path(handed[0]).read_text())

    def test_a_running_server_that_reads_another_file_stops_setup(self):
        self.scenario(reads_another_directory=True)

    def test_settings_the_server_refuses_stop_setup_before_the_patchbay(self):
        self.scenario(refuse_load=True)

    def test_a_sandbox_this_computer_cannot_run_stops_setup_before_the_server(self):
        self.scenario(unsupported_sandbox=True)

    def test_setup_works_through_a_masc_directory_linked_after_the_lease_was_taken(self):
        self.scenario(linked_root=True)

    def test_an_owner_that_announces_nothing_is_not_signed_in_to_by_setup(self):
        self.scenario(holder_kind='none')

    def test_a_server_that_withdrew_its_announcement_is_not_signed_in_to(self):
        self.scenario(withdraw_at='ready')

    def test_a_server_that_withdrew_as_it_loaded_the_settings_is_not_the_patchbay_s(self):
        self.scenario(withdraw_at='load')

    def test_setup_waits_for_a_starting_server_then_checks_the_model_there(self):
        self.scenario(while_waiting='starts')

    def test_a_server_that_leaves_while_setup_waits_for_it_ends_the_wait(self):
        self.scenario(while_waiting='leaves')

    def test_a_server_that_withdraws_while_setup_waits_for_it_ends_the_wait(self):
        self.scenario(while_waiting='withdraws')

    def test_setup_signs_in_to_the_server_it_started_once_the_kernel_names_it(self):
        self.scenario(own_server=True)

    def test_setup_checks_the_model_and_leaves_the_server_for_the_patchbay(self):
        self.scenario()

    def test_refuses_another_workspace_before_minting_or_starting(self):
        self.scenario(foreign=True)

    def test_recovers_a_revoked_operator_token(self):
        self.scenario(stale_token=True)

    def test_missing_model_key_has_actionable_error(self):
        self.scenario(missing_key=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', required=True)
    parser.add_argument('--announcer', required=True)
    args, remaining = parser.parse_known_args()
    BINARY = str(Path(args.binary).resolve())
    ANNOUNCER = str(Path(args.announcer).resolve())
    unittest.main(argv=[__file__, *remaining])
