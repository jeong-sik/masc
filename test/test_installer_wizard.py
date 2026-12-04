"""Exercise the installer's real shell wizard through a terminal and pipes."""
import errno
import http.server
import json
import os
from pathlib import Path
import pty
import shlex
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / "scripts/install.sh").read_text()
DEFINITIONS = SCRIPT.split('\nwhile [ $# -gt 0 ]; do', 1)[0]
CATALOG = '''
PROVIDER_IDS=(one two)
PROVIDER_NAMES=(One Two)
PROVIDER_KEYS=("" "")
PROVIDER_ENDPOINTS=(https://one.invalid https://two.invalid)
PROVIDER_PING_URLS=(https://one.invalid/health https://two.invalid/health)
PROVIDER_DEFAULT_RUNTIME_IDS=(one.model two.model)
PROVIDER_KINDS=(provider provider)
PROVIDER_COMMANDS=("" "")
load_provider_catalog() { :; }
update_runtime_default() { printf 'selected=%s\\n' "$2"; }
DRY_RUN=1
BASE_PATH=/fixture
'''


# Shared macOS CI runners spend 2.7-4.0s on 5-spawn wizard tests; 30s gives
# 7.5x-11.1x headroom (matching test/test_install_local_build.py and
# test/test_install_runtime_setup.py) while still failing fast on real hangs.
DEFAULT_SHELL_TIMEOUT = 30


def _decode_timeout_stream(data):
    if data is None:
        return ""
    if isinstance(data, bytes):
        return data.decode(errors="replace")
    return data


def run_shell(body, terminal_input=None, timeout=DEFAULT_SHELL_TIMEOUT):
    master = slave = reader = None
    terminal = bytearray()
    try:
        if terminal_input is not None:
            master, slave = pty.openpty()

            def drain():
                while True:
                    try:
                        chunk = os.read(master, 65536)
                        if not chunk:
                            return
                        terminal.extend(chunk)
                    except OSError as error:
                        if error.errno != errno.EIO:
                            raise
                        return

            reader = threading.Thread(target=drain)
            reader.start()
            os.write(master, terminal_input)
        try:
            result = subprocess.run(
                ["bash", "-c", DEFINITIONS + CATALOG + body],
                stdin=slave if slave is not None else subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=slave if slave is not None else subprocess.PIPE,
                text=True, timeout=timeout,
            )
        except subprocess.TimeoutExpired as error:
            if slave is not None:
                os.close(slave)
                slave = None
            if reader is not None:
                reader.join(timeout=5)
                reader = None
            terminal_snapshot = bytes(terminal)
            terminal_text = terminal_snapshot.decode(errors="replace")
            stdout_text = _decode_timeout_stream(error.stdout)
            stderr_text = _decode_timeout_stream(error.stderr)
            raise AssertionError(
                f"shell command timed out after {timeout}s\n"
                f"--- pty terminal ({len(terminal_snapshot)} bytes) ---\n"
                f"{terminal_text or '<empty>'}\n"
                f"--- stdout ---\n"
                f"{stdout_text or '<empty>'}\n"
                f"--- stderr ---\n"
                f"{stderr_text or '<empty>'}"
            ) from error
        if slave is not None:
            os.close(slave)
            slave = None
            reader.join(timeout=5)
            if reader.is_alive():
                raise RuntimeError("terminal output reader did not finish")
        return result, terminal.decode()
    finally:
        if slave is not None:
            os.close(slave)
        if reader is not None:
            reader.join(timeout=5)
        if master is not None:
            os.close(master)


class Wizard(unittest.TestCase):
    def test_next_and_resume_commands_preserve_the_selected_workspace(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            # Shell syntax in user-selected paths must survive copying the
            # command, rather than becoming expansion or command substitution.
            unusual = root / "space ' \" $HOME `touch injected` $(touch injected)"
            unusual.mkdir()
            binary = unusual / 'masc'
            receipt = root / 'receipt.json'
            binary.write_text('#!' + sys.executable + '\n' + '''
import json, os, sys
from pathlib import Path
if os.environ.get('SETUP_CANCEL') == '1':
    sys.exit(9)
Path(os.environ['COMMAND_RECEIPT']).write_text(json.dumps({
    'argv': sys.argv[1:],
    'env': {key: os.environ.get(key) for key in (
        'MASC_ASSETS_DIR', 'MASC_BASE_PATH', 'AGENT_CORE_MODEL_CATALOG',
        'MASC_RUNTIME_EVENTS')},
}))
''')
            binary.chmod(0o755)
            assets = str(unusual / 'assets')
            base = str(unusual / 'workspace')
            catalog = str(unusual / 'catalog.json')
            variables = {'DEST': str(binary), 'DASHBOARD_ASSETS_DIR': assets,
                         'BASE_PATH': base, 'AGENT_CORE_MODEL_CATALOG': catalog,
                         'VERSION': 'v9.9.9', 'MASC_PORT': '9876'}
            body = '\n' + ''.join(key + '=' + shlex.quote(value) + '\n'
                                  for key, value in variables.items())
            for mode, expected_argv in (
                ('next', ['setup', '--base-path', base, '--port', '9876']),
                ('reopen', ['--base-path', base, '--port', '9876']),
                ('resume', ['setup', '--base-path', base, '--port', '9876']),
            ):
                for runtime_events in (None, '0'):
                    with self.subTest(mode=mode, runtime_events=runtime_events):
                        script = body + ('unset MASC_RUNTIME_EVENTS\n' if runtime_events is None
                                         else 'MASC_RUNTIME_EVENTS=0\n')
                        if mode == 'resume':
                            script += ('DRY_RUN=0\nRUN_SETUP_JOURNEY=1\n'
                                       'export SETUP_CANCEL=1\nfinish_setup_journey\n')
                        else:
                            script += ('RUN_SETUP_JOURNEY=' + ('1' if mode == 'reopen' else '0') +
                                       '\nprint_install_summary\n')
                        result, _ = run_shell(script)
                        self.assertEqual(result.returncode, 1 if mode == 'resume' else 0,
                                         result.stderr)
                        commands = [line.strip() for line in
                                    (result.stdout + result.stderr).splitlines()
                                    if line.startswith('  env ')]
                        self.assertEqual(len(commands), 1)
                        env = dict(os.environ, COMMAND_RECEIPT=str(receipt))
                        env.pop('SETUP_CANCEL', None)
                        env.pop('MASC_RUNTIME_EVENTS', None)
                        copied = subprocess.run(['bash', '-c', commands[0]], cwd=root,
                                                env=env, capture_output=True, text=True,
                                                timeout=DEFAULT_SHELL_TIMEOUT)
                        self.assertEqual(copied.returncode, 0, copied.stderr)
                        observed = json.loads(receipt.read_text())
                        self.assertEqual(observed['argv'], expected_argv)
                        self.assertEqual(observed['env'], {
                            'MASC_ASSETS_DIR': assets, 'MASC_BASE_PATH': base,
                            'AGENT_CORE_MODEL_CATALOG': catalog,
                            'MASC_RUNTIME_EVENTS': runtime_events,
                        })
                        self.assertFalse((root / 'injected').exists())

    def test_a_finished_setup_journey_offers_the_workspace_command_in_summary(self):
        # `masc setup` on a terminal runs the shipped journey. When it finishes
        # cleanly, the summary offers the command that opens the workspace.
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            base = str(root / 'accounts')
            receipt = root / 'receipt.json'
            binary = root / 'masc'
            binary.write_text('#!' + sys.executable + '\n' + '''
import json, os, sys
from pathlib import Path
command = sys.argv[1]
if command == 'setup':
    sys.exit(0)
else:
    Path(os.environ['COMMAND_RECEIPT']).write_text(json.dumps(sys.argv[1:]))
''')
            binary.chmod(0o755)
            variables = {'DEST': str(binary), 'DASHBOARD_ASSETS_DIR': str(root / 'assets'),
                         'BASE_PATH': base, 'VERSION': 'v9.9.9', 'MASC_PORT': '9876'}
            body = ('\nDRY_RUN=0\nRUN_SETUP_JOURNEY=1\n'
                    + ''.join(key + '=' + shlex.quote(value) + '\n' for key, value in variables.items()))
            result, _ = run_shell(body + '\nfinish_setup_journey\nprint_install_summary\n', timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('Open this workspace or continue setup', result.stdout)
            self.assertNotIn('setup did not finish', result.stderr)
            commands = [line.strip() for line in result.stdout.splitlines() if line.startswith('  env ')]
            self.assertEqual(len(commands), 1, result.stdout)
            copied = subprocess.run(['bash', '-c', commands[0]], cwd=root,
                                    env=dict(os.environ, COMMAND_RECEIPT=str(receipt)),
                                    capture_output=True, text=True, timeout=DEFAULT_SHELL_TIMEOUT)
            self.assertEqual(copied.returncode, 0, copied.stderr)
            self.assertEqual(json.loads(receipt.read_text()), ['--base-path', base, '--port', '9876'])

    def test_authenticated_provider_probe_keeps_credentials_out_of_curl_argv(self):
        key = 'synthetic-provider-probe-credential'
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            receipt = root / 'curl.json'
            curl = root / 'curl'
            curl.write_text('#!' + sys.executable + '\n' + '''
import json, os, stat, sys
from pathlib import Path
arguments = sys.argv[1:]
headers = []
for index, argument in enumerate(arguments):
    if argument in ('-H', '--header'):
        value = arguments[index + 1]
        if value.startswith('@'):
            path = Path(value[1:])
            headers.append({'value': path.read_text(),
                            'pipe': stat.S_ISFIFO(path.stat().st_mode)})
        else:
            headers.append({'value': value, 'pipe': False})
Path(os.environ['CURL_RECEIPT']).write_text(json.dumps({
    'argv': arguments, 'headers': headers,
}))
print(os.environ['CURL_STATUS'], end='')
''')
            curl.chmod(0o755)
            for status, exit_code in (('200', 0), ('401', 1)):
                with self.subTest(status=status):
                    body = (
                        '\nPATH=' + shlex.quote(str(root)) + ':"$PATH"\n'
                        'export CURL_RECEIPT=' + shlex.quote(str(receipt)) + '\n'
                        'export CURL_STATUS=' + status + '\n'
                        'PROVIDER_KEYS=(PROBE_API_KEY "")\n'
                        'PROBE_API_KEY=' + shlex.quote(key) + '\n'
                        'ping_provider 0 "$PROBE_API_KEY"\n'
                    )
                    result, _ = run_shell(body)
                    self.assertEqual(result.returncode, exit_code, result.stderr)
                    observed = json.loads(receipt.read_text())
                    self.assertNotIn(key, '\0'.join(observed['argv']))
                    self.assertEqual(observed['headers'], [{
                        'value': 'Authorization: Bearer ' + key + '\n',
                        'pipe': True,
                    }])
                    self.assertIn('https://one.invalid/health', observed['argv'])
                    self.assertNotIn(key, result.stdout + result.stderr)

    def test_incompatible_workspace_selection_happens_before_installer_seed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            base = root / 'old workspace'
            state = base / '.masc/config/keepers/imp.toml'
            state.parent.mkdir(parents=True)
            state.write_bytes(b'[keeper]\nautoboot_enabled = true\n')
            before = (state.read_bytes(), state.stat().st_ino, state.stat().st_mtime_ns)
            calls = root / 'calls.jsonl'
            binary = root / 'masc'
            binary.write_text('#!' + sys.executable + '\n' + '''import json,sys
from pathlib import Path
base=Path(sys.argv[sys.argv.index('--base-path')+1])
with Path(''' + repr(str(calls)) + ''').open('a') as stream:
 stream.write(json.dumps([sys.argv[1],str(base)])+'\\n')
if sys.argv[1]=='setup-preflight':
 old=base/'.masc/config/keepers/imp.toml'
 print(json.dumps(dict(status='needs_attention' if old.exists() else 'ready',read_only=True,
  scope='keeper_goal_state_schema',issues=[dict(path=str(old),detail='old state')] if old.exists() else [])))
 sys.exit(1 if old.exists() else 0)
assert sys.argv[1]=='init'
config=base/'.masc/config';config.mkdir(parents=True,exist_ok=True)
(config/'runtime.toml').write_text('[runtime]\\n')
print('init complete')
''')
            binary.chmod(0o755)
            helper = ROOT / 'scripts/install-runtime-setup.py'
            before_wizard = SCRIPT.split('# Check persisted state before init',1)[1].split('# --- 4b. first-run wizard',1)[0]
            body = ('\nDRY_RUN=0\nSEED_CONFIG=1\nexport TERM=dumb\nBASE_PATH=' + shlex.quote(str(base)) +
                    '\nDEST=' + shlex.quote(str(binary)) + '\nGUEST_SHIM=1\ninstall_guest_shim() { printf "shim=%s\\n" "$BASE_PATH"; }' +
                    '\nfetch_bundle_asset() { cp ' +
                    shlex.quote(str(helper)) + ' "$2"; }\n# Check persisted state before init' + before_wizard +
                    '\nprintf "chosen=%s\\n" "$BASE_PATH"\n')
            result, terminal = run_shell(body,b'\n')
            self.assertEqual(result.returncode,0,terminal)
            chosen = Path(str(base) + '-new').resolve()
            self.assertIn('chosen='+str(chosen),result.stdout)
            # The guest shim goes to the workspace the check settled on, not the old one.
            self.assertIn('shim='+str(chosen),result.stdout)
            import json
            observed = [json.loads(line) for line in calls.read_text().splitlines()]
            self.assertEqual(observed,[['setup-preflight',str(base.resolve())],
                                       ['setup-preflight',str(chosen)],['init',str(chosen)]])
            self.assertEqual((state.read_bytes(),state.stat().st_ino,state.stat().st_mtime_ns),before)
            self.assertFalse((base/'.masc/config/runtime.toml').exists())
            self.assertTrue((chosen/'.masc/config/runtime.toml').exists())

    def test_terminal_setup_uses_installed_journey_after_artifact_installation(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / 'masc'
            binary.write_text('#!/bin/sh\n[ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 7\nprintf "journey=%s\\n" "$*"\n')
            binary.chmod(0o755)
            body = ('\nDRY_RUN=0\nDEST=' + shlex.quote(str(binary)) + '\nMASC_PORT=9876\n'
                    'run_wizard "$BASE_PATH"\n'
                    '[ "$RUN_SETUP_JOURNEY" -eq 1 ] || exit 8\n'
                    'finish_setup_journey\n')
            result, terminal = run_shell(body, b'')
        self.assertEqual(result.returncode, 0, terminal)
        self.assertIn('journey=setup --base-path /fixture --port 9876', terminal)

    def test_local_authentication_challenge_is_not_reported_as_stopped(self):
        class AuthRequired(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(401)
                self.send_header('Content-Length', '0')
                self.end_headers()
            def log_message(self, *args):
                pass
        with http.server.HTTPServer(('127.0.0.1', 0), AuthRequired) as server:
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                body = ('\nPROVIDER_KINDS=(provider)\n'
                        f'PROVIDER_ENDPOINTS=(http://127.0.0.1:{server.server_port})\n'
                        f'PROVIDER_PING_URLS=(http://127.0.0.1:{server.server_port}/models)\n'
                        'provider_availability_label 0\n')
                result, _ = run_shell(body)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), 'authentication required')
            finally:
                server.shutdown()
                thread.join()


    def test_new_workspace_prompts_and_defaults_to_masc_under_home(self):
        with tempfile.TemporaryDirectory() as directory:
            result, terminal = run_shell(
                '\ncd ' + shlex.quote(directory) + '\nBASE_PATH=""\n'
                'choose_install_base_path\nprintf "workspace=%s\\n" "$BASE_PATH"\n', b'\n')
        self.assertEqual(result.returncode, 0, terminal)
        self.assertIn('Workspace directory', terminal)
        self.assertIn('workspace=' + os.environ['HOME'] + '/MASC\n', result.stdout)

    def test_existing_workspace_remains_the_suggested_location(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / '.masc/config').mkdir(parents=True)
            result, terminal = run_shell(
                '\ncd ' + shlex.quote(directory) + '\nBASE_PATH=""\n'
                'choose_install_base_path\nprintf "workspace=%s\\n" "$BASE_PATH"\n', b'\n')
            self.assertIn('workspace=' + directory, result.stdout)
        self.assertEqual(result.returncode, 0, terminal)

    def test_custom_workspace_with_spaces_is_preserved(self):
        result, terminal = run_shell(
            '\nBASE_PATH=""\nchoose_install_base_path\nprintf "workspace=%s\\n" "$BASE_PATH"\n',
            b'/tmp/masc workspace\n')
        self.assertEqual(result.returncode, 0, terminal)
        self.assertIn('workspace=/tmp/masc workspace', result.stdout)

    def test_explicit_workspace_does_not_prompt(self):
        result, terminal = run_shell(
            '\nchoose_install_base_path\nprintf "workspace=%s\\n" "$BASE_PATH"\n', b'\n')
        self.assertEqual(result.returncode, 0, terminal)
        self.assertNotIn('Workspace directory', terminal)
        self.assertIn('workspace=/fixture', result.stdout)




    def test_explicit_provider_applies_to_existing_config(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / ".masc/config"
            config.mkdir(parents=True)
            (config / "runtime.toml").touch()
            result, _ = run_shell('''
CONFIG_PREEXISTING=1
WIZARD_PROVIDER=two
run_wizard() { printf 'wizard=%s\\n' "$WIZARD_PROVIDER"; }
maybe_run_wizard "''' + directory + '"\n')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('wizard=two', result.stdout)

    def test_explicit_provider_requires_runtime_config(self):
        with tempfile.TemporaryDirectory() as directory:
            result, _ = run_shell('WIZARD_PROVIDER=two\nmaybe_run_wizard "' + directory + '"\n')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('runtime.toml not found; cannot run wizard', result.stderr)

    def test_noninteractive_ambiguous_sources_do_not_change_default(self):
        result, _ = run_shell('run_wizard "$BASE_PATH"\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('skipping first-time setup wizard', result.stdout)
        self.assertNotIn('selected=', result.stdout)

    def test_an_explicit_provider_only_uses_its_post_selection_probe(self):
        fixture = '''
PROVIDER_ENDPOINTS=(http://127.0.0.1:11 http://127.0.0.1:12)
exec 3>&1
curl() { printf 'probe=%s\\n' "${!#}" >&3; printf 200; }
docker() { printf 'docker=%s\\n' "$*" >&3; }
WIZARD_PROVIDER=two
'''
        for dry_run, no_ping, expected in (
            (1, 0, []), (0, 1, []), (0, 0, ['probe=https://two.invalid/health']),
        ):
            with self.subTest(dry_run=dry_run, no_ping=no_ping):
                result, _ = run_shell(fixture + f'DRY_RUN={dry_run}\nMASC_INSTALL_NO_PING={no_ping}\n'
                                      'run_wizard "$BASE_PATH"\n')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('selected=two.model', result.stdout)
                self.assertEqual(
                    [line for line in result.stdout.splitlines() if line.startswith(('probe=', 'docker='))],
                    expected,
                )

    def test_automatic_selection_reuses_connectivity_already_observed(self):
        fixture = '''
exec 3>&1
DRY_RUN=0
MASC_INSTALL_NO_PING=0
PROVIDER_KEYS=("" SETUP_TEST_UNSET_KEY)
unset SETUP_TEST_UNSET_KEY
DEST=masc
masc() { printf 'probe=%s\\n' "$*" >&3; }
curl() {
  local mode=public arg
  for arg in "$@"; do
    if [ "$arg" = -H ]; then mode=authenticated; fi
  done
  printf 'probe=%s %s\\n' "$mode" "${!#}" >&3
  printf 200
}
'''
        local_endpoint = 'PROVIDER_ENDPOINTS=(http://127.0.0.1:11 https://two.invalid)\n'
        public_probe = 'probe=public https://one.invalid/health'
        for source, catalog, expected in (
            ('local', local_endpoint, [public_probe]),
            ('subscription', 'PROVIDER_KINDS=(subscription provider)\nPROVIDER_COMMANDS=(bash "")\n',
             ['probe=runtime-probe --base-path /fixture one.model']),
            ('authenticated', local_endpoint + 'PROVIDER_KEYS[0]=SETUP_TEST_KEY\nexport SETUP_TEST_KEY=fixture\n',
             [public_probe, 'probe=authenticated https://one.invalid/health']),
        ):
            with self.subTest(source=source):
                result, _ = run_shell(fixture + catalog + 'run_wizard "$BASE_PATH"\n')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('selected=one.model', result.stdout)
                self.assertIn('provider connectivity: ok', result.stdout)
                self.assertEqual([line for line in result.stdout.splitlines() if line.startswith('probe=')],
                                 expected)

    def test_subscription_cli_without_login_is_not_connectivity_success(self):
        result, _ = run_shell('''
PROVIDER_KINDS=(subscription subscription)
PROVIDER_COMMANDS=(bash bash)
DEST=false
if ping_provider 0 ""; then echo false-success; else echo login-not-ready; fi
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('login-not-ready', result.stdout)
        self.assertNotIn('false-success', result.stdout)

    def test_unsupported_login_probe_is_neither_success_nor_failure(self):
        result, _ = run_shell('''
PROVIDER_KINDS=(subscription subscription)
PROVIDER_COMMANDS=(bash bash)
probe_unavailable() { return 3; }
DEST=probe_unavailable
WIZARD_PROVIDER=one
DRY_RUN=0
run_wizard "$BASE_PATH"
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('login probe unavailable', result.stdout)
        self.assertNotIn('provider connectivity: ok', result.stdout)
        self.assertNotIn('check did not pass', result.stderr)

    def test_missing_healthcheck_is_skipped(self):
        result, _ = run_shell('''
PROVIDER_PING_URLS=("" "")
if provider_ping_possible 0 ""; then echo false-success; else echo check-unavailable; fi
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('check-unavailable', result.stdout)

    def test_healthcheck_checks_the_declared_url_once(self):
        fixture = '''
PROVIDER_ENDPOINTS=(http://127.0.0.1:1)
PROVIDER_PING_URLS=(https://status.invalid/ready)
curl() {
  local arg literal=0
  for arg in "$@"; do
    if [ "$arg" = --globoff ]; then literal=1; fi
  done
  [ "$literal" -eq 1 ] && [ "${!#}" = https://status.invalid/ready ] || return 1
  printf 200
}
'''
        for command, expected in (
            ('provider_availability_label 0', 'reachable'),
            ('ping_provider 0 ""', ''),
            ('PROVIDER_KEYS=(FIXTURE_KEY)\nping_provider 0 fixture', ''),
        ):
            with self.subTest(command=command):
                result, _ = run_shell(fixture + command + '\n')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected)

    def test_healthcheck_failure_keeps_the_request_url_private(self):
        fixture = '''
PROVIDER_PING_URLS=('https://fixture:fixture-healthcheck-marker@status.invalid/ready?signature=fixture-healthcheck-marker#fixture-healthcheck-marker')
exec 3>&1
curl() {
  [ "${!#}" = "${PROVIDER_PING_URLS[0]}" ] || return 1
  printf 'probed declared URL\n' >&3
  printf '%s' "$fixture_status"
  [ "$fixture_status" != 000 ]
}
'''
        for invocation in (
            'ping_provider 0 ""',
            'PROVIDER_KEYS=(FIXTURE_KEY)\nping_provider 0 fixture',
        ):
            for status, message in (
                ('000', 'One: could not reach the healthcheck endpoint'),
                ('418', 'One: healthcheck returned HTTP 418'),
            ):
                with self.subTest(invocation=invocation, status=status):
                    result, _ = run_shell(f'{fixture}\nfixture_status={status}\n{invocation}')
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertEqual(result.stdout, 'probed declared URL\n')
                    self.assertIn(message, result.stderr)
                    self.assertNotIn('fixture-healthcheck-marker', result.stderr)
                    self.assertNotIn('status.invalid', result.stderr)

    def test_conflicting_flags_fail_before_download(self):
        for args, message in [
            (["--provider", "one", "--no-wizard"], "--provider requires"),
            (["--sandbox", "docker"], "--sandbox requires --team"),
        ]:
            with self.subTest(args=args):
                result = subprocess.run(["bash", str(ROOT / 'scripts/install.sh'), *args], capture_output=True, text=True, timeout=DEFAULT_SHELL_TIMEOUT)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertNotIn('downloading', result.stdout)

    def test_timeout_reports_pty_and_child_output(self):
        with self.assertRaises(AssertionError) as raised:
            run_shell(
                "\nprintf 'stdout-before-hang\\n'\n"
                "printf 'pty-before-hang\\n' >&2\n"
                "exec sleep 10\n",
                b"",
                timeout=2,
            )
        self.assertIsInstance(raised.exception.__cause__, subprocess.TimeoutExpired)
        message = str(raised.exception)
        self.assertIn("timed out after 2s", message)
        self.assertIn("pty-before-hang", message)
        self.assertIn("stdout-before-hang", message)


if __name__ == '__main__':
    unittest.main()
