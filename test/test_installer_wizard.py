"""Exercise the installer's real shell wizard through a terminal and pipes."""
import errno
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
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / "scripts/install.sh").read_text()
DEFINITIONS = SCRIPT.split('\nwhile [ $# -gt 0 ]; do', 1)[0]
SETTINGS = '''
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
                ["bash", "-c", DEFINITIONS + SETTINGS + body],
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
        'MASC_ASSETS_DIR', 'MASC_RUNTIME_EVENTS')},
}))
''')
            binary.chmod(0o755)
            assets = str(unusual / 'assets')
            base = str(unusual / 'workspace')
            variables = {'DEST': str(binary), 'DASHBOARD_ASSETS_DIR': assets,
                         'BASE_PATH': base,
                         'VERSION': 'v9.9.9', 'MASC_HTTP_PORT': '9876'}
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
                            script += ('MODEL_STEP=screens\n'
                                       'export SETUP_CANCEL=1\nfinish_model_step\n')
                        else:
                            script += ('MODEL_STEP=' + ('screens' if mode == 'reopen' else 'none') +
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
                            'MASC_ASSETS_DIR': assets,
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
                         'BASE_PATH': base, 'VERSION': 'v9.9.9', 'MASC_HTTP_PORT': '9876'}
            body = ('\nMODEL_STEP=screens\n'
                    + ''.join(key + '=' + shlex.quote(value) + '\n' for key, value in variables.items()))
            result, _ = run_shell(body + '\nfinish_model_step\nprint_install_summary\n', timeout=60)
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
            before_models = SCRIPT.split('# Check persisted state before init',1)[1].split('# --- 4b. models',1)[0]
            stage = root / 'stage'
            stage.mkdir()
            body = ('\numask 002\nDRY_RUN=0\nSEED_CONFIG=1\nexport TERM=dumb\nBASE_PATH=' + shlex.quote(str(base)) +
                    '\nRUNTIME_STAGE=' + shlex.quote(str(stage)) +
                    '\nDEST=' + shlex.quote(str(binary)) + '\nGUEST_SHIM=1\ninstall_guest_shim() { printf "shim=%s\\n" "$BASE_PATH"; }' +
                    '\nfetch_bundle_asset() { cp ' +
                    shlex.quote(str(helper)) + ' "$2"; }\n# Check persisted state before init' + before_models +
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
            self.assertEqual((chosen/'.masc').stat().st_mode & 0o022, 0)

    def test_terminal_setup_uses_installed_journey_after_artifact_installation(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / 'masc'
            binary.write_text('#!/bin/sh\n[ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 7\nprintf "journey=%s\\n" "$*"\n')
            binary.chmod(0o755)
            body = ('\nDRY_RUN=0\nDEST=' + shlex.quote(str(binary)) + '\nMASC_HTTP_PORT=9876\n'
                    'plan_model_step\n'
                    '[ "$MODEL_STEP" = screens ] || exit 8\n'
                    'finish_model_step\n')
            result, terminal = run_shell(body, b'')
        self.assertEqual(result.returncode, 0, terminal)
        self.assertIn('journey=setup --base-path /fixture --port 9876', terminal)


    def test_pool_setup_precedes_the_model_journey_even_on_failure(self):
        tail = SCRIPT.rsplit("\nconfigure_shell_path\n", 1)[1]
        for mode, shim, pool_status, model_status, expected_status in (
            ("auto", 1, 0, 0, 0),
            ("auto", 1, 1, 0, 0),
            ("auto", 1, 1, 1, 1),
            ("auto", 0, 1, 0, 0),
            ("firecracker", 1, 1, 0, 1),
            ("off", 0, 0, 1, 1),
            ("off", 0, 1, 0, 1),
        ):
            with self.subTest(mode=mode, pool_status=pool_status, model_status=model_status):
                fixture = f"""
DRY_RUN=0
SEED_CONFIG=1
PLATFORM_SUFFIX=macos-arm64
GUEST_SHIM={shim}
WORKSPACE_POOL={mode}
MASC_HTTP_PORT=9876
DEST=fixture_masc
limactl() {{ :; }}
fixture_masc() {{
  case "$1" in
    carried-addon-setup) echo addons ;;
    setup) [ "$6" = --workspace-pool ] || return 9
           echo "pool:$7"
           return {pool_status} ;;
  esac
}}
finish_model_step() {{ echo model; return {model_status}; }}
print_install_summary() {{ echo summary; }}
"""
                result, _ = run_shell(fixture + tail)
                self.assertEqual(result.returncode, expected_status, result.stderr)
                expected = ["addons"]
                if mode != "auto" or shim:
                    expected.append(f"pool:{mode}")
                expected.append("model")
                if expected_status == 0:
                    expected.append("summary")
                self.assertEqual(result.stdout.splitlines(), expected)
                resumes = [shlex.split(line) for line in result.stderr.splitlines()
                           if line.strip().startswith("env ")]
                if pool_status and (mode != "auto" or shim):
                    self.assertEqual(len(resumes), 1)
                    self.assertEqual(resumes[0][-8:], ["fixture_masc", "setup", "--workspace-pool", mode,
                                                        "--base-path", "/fixture", "--port", "9876"])
                else:
                    self.assertEqual(resumes, [])

    def test_a_port_reaches_masc_only_when_this_run_chose_one(self):
        # --port comes before the port that the workspace saved, and setup saves
        # the one it is given. An installer run again that named a port nobody
        # chose moved the workspace to it.
        tail = SCRIPT.rsplit("\nconfigure_shell_path\n", 1)[1]
        rows = [{'service': name, 'label': name, 'source': 'OWN_LOGIN', 'account': name,
                 'sameLoginAs': [], 'sameKeyAs': []} for name in ('claude-code', 'codex')]
        found = {'found': rows, 'accounts': [{'name': row['account'], 'label': row['label']} for row in rows],
                 'default': {'calls': [{'accounts': [row['account']]} for row in rows]}}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            receipt, binary = root / 'receipt.jsonl', root / 'masc'
            binary.write_text('#!' + sys.executable + '\n' + '''
import json, os, sys
with open(os.environ['COMMAND_RECEIPT'], 'a') as receipt:
    receipt.write(json.dumps(sys.argv[1:]) + '\\n')
if sys.argv[1:3] == ['models', 'found']:
    print(os.environ['FOUND'])
''')
            binary.chmod(0o755)
            fixture = ('\nDRY_RUN=0\nSEED_CONFIG=1\nPLATFORM_SUFFIX=macos-arm64\nGUEST_SHIM=1\n'
                       'limactl() { :; }\nDEST=' + shlex.quote(str(binary)) + '\n')
            for chosen in (None, '', '9876'):
                port = ['--port', chosen] if chosen else []
                workspace = ['--base-path', '/fixture', *port]
                for step, provider, pool, called in (
                    ('connect', '', 'off',
                     [['models', 'found', *workspace], ['models', 'check-default', *workspace]]),
                    ('connect', 'codex', 'firecracker', [['setup', '--connect', 'codex', *workspace]]),
                    ('screens', '', 'auto', [['setup', *workspace]]),
                ):
                    with self.subTest(chosen=chosen, step=step, provider=provider), \
                            patch.dict(os.environ, COMMAND_RECEIPT=str(receipt), FOUND=json.dumps(found)):
                        receipt.unlink(missing_ok=True)
                        os.environ.pop('MASC_HTTP_PORT', None)
                        if chosen is not None:
                            os.environ['MASC_HTTP_PORT'] = chosen
                        result, _ = run_shell(
                            fixture + 'MODEL_STEP=' + step + '\nWIZARD_PROVIDER=' + provider
                            + '\nWORKSPACE_POOL=' + pool + '\n' + tail)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        ran = [json.loads(line) for line in receipt.read_text().splitlines()]
                        self.assertEqual(ran, [
                            ['carried-addon-setup', '--declared', '--base-path', '/fixture'],
                            ['setup', *workspace, '--workspace-pool', pool], *called])
                        printed = [shlex.split(line) for line in result.stdout.splitlines()
                                   if line.startswith('  env ')]
                        self.assertEqual(len(printed), 1, result.stdout)
                        self.assertEqual(printed[0][printed[0].index(str(binary)) + 1:], [
                            *(['setup'] if step == 'connect' else []), *workspace])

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

    def test_without_a_terminal_only_what_needs_no_choice_is_connected(self):
        login = {'service': 'claude-code', 'label': 'Claude Code', 'source': 'OWN_LOGIN',
                 'account': 'claude-code', 'sameLoginAs': [], 'sameKeyAs': []}
        other_login = dict(login, service='codex', label='Codex', account='codex')
        key = {'service': 'deepseek', 'label': 'DeepSeek', 'source': 'ENVIRONMENT', 'account': None,
               'sameLoginAs': [], 'sameKeyAs': []}
        other_key = dict(key, service='openrouter', label='OpenRouter')
        its_key = dict(key, service='claude', label='Claude API', sameKeyAs=['Claude Code'])
        # As in a new workspace.
        new_login, new_other_login = (dict(row, account=None) for row in (login, other_login))
        server = {'service': 'ollama', 'label': 'Ollama', 'source': 'LOCAL_SERVER'}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            receipt, binary = root / 'receipt.json', root / 'masc'
            binary.write_text('#!' + sys.executable + '\n' + '''
import json, os, sys
from pathlib import Path
if sys.argv[1:3] == ['models', 'found']:
    found = json.loads(os.environ['FOUND'])
    called = [row for row in found if row.get('account')]
    print(json.dumps({
        'found': found,
        'accounts': [{'name': row['account'], 'label': row['label']} for row in called],
        'default': {'calls': [{'accounts': [row['account']]} for row in called]} if called else None}))
else:
    Path(os.environ['COMMAND_RECEIPT']).write_text(json.dumps(sys.argv[1:]))
    sys.exit(int(os.environ['SETUP_STATUS']))
''')
            binary.chmod(0o755)
            for wizard, provider, found, status, connected, code in (
                ('auto', '', [login, server], 0, 'claude-code', 0),
                ('auto', '', [new_login, its_key], 0, 'claude-code', 0),
                ('1', '', [new_login, new_other_login], 0, None, 1),
                ('auto', '', [key, other_key], 0, None, 0),
                ('1', '', [key, other_key], 0, None, 1),
                # Several, and Keepers call one of them already.
                ('1', '', [login, other_login], 0, 'check-default', 0),
                ('1', '', [login, key], 0, 'check-default', 0),
                ('1', '', [login, key], 1, 'check-default', 1),
                ('auto', '', [server], 0, None, 0),
                ('auto', '', [key], 1, 'deepseek', 0),
                ('auto', 'codex', [login, key], 0, 'codex', 0),
                ('auto', 'codex', [login], 1, 'codex', 1),
                # Connected, and no model answered yet.
                ('auto', 'codex', [login], 3, 'codex', 0),
            ):
                with self.subTest(wizard=wizard, provider=provider, found=found, status=status):
                    receipt.unlink(missing_ok=True)
                    values = {'DEST': str(binary), 'DRY_RUN': '0', 'WIZARD': wizard, 'WIZARD_PROVIDER': provider,
                              'COMMAND_RECEIPT': str(receipt), 'FOUND': json.dumps(found), 'SETUP_STATUS': str(status)}
                    result, _ = run_shell('\n' + ''.join(
                        'export ' + name + '=' + shlex.quote(value) + '\n' for name, value in values.items())
                        + 'plan_model_step\nfinish_model_step\n')
                    self.assertEqual(result.returncode, code, result.stderr)
                    called = json.loads(receipt.read_text())[:3] if receipt.exists() else None
                    expected = (['models', 'check-default', '--base-path'] if connected == 'check-default'
                                else connected and ['setup', '--connect', connected])
                    self.assertEqual(called, expected)

    def test_a_workspace_that_was_here_keeps_its_models_unless_the_run_asks(self):
        for provider, seed, step, code in (('', 1, 'none', 0), ('codex', 1, 'connect', 0), ('codex', 0, None, 1)):
            with self.subTest(provider=provider, seed=seed):
                result, _ = run_shell(f'''
CONFIG_PREEXISTING=1
SEED_CONFIG={seed}
WIZARD_PROVIDER={provider}
plan_model_step
printf 'step=%s\\n' "$MODEL_STEP"
''')
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertEqual('step=' + str(step) in result.stdout, code == 0)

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
