"""The terminal, the picker and the document tools of setup, and the commands beside it."""
import contextlib
import io
import importlib.util
import json
import os
import pty
import select
import signal
import termios
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

BINARY = None
if len(sys.argv) > 2 and sys.argv[1] == '--binary':
    BINARY = str(Path(sys.argv.pop(2)).resolve())
    sys.argv.pop(1)

ROOT = Path(__file__).resolve().parents[1]
MODULE = importlib.util.spec_from_file_location('runtime_setup', ROOT / 'scripts/install-runtime-setup.py')
assert MODULE is not None and MODULE.loader is not None
SETUP = importlib.util.module_from_spec(MODULE)
MODULE.loader.exec_module(SETUP)


def presentation_readiness(base='/tmp/workspace', parser='started', renderer='missing') -> dict:
    return dict(schema='masc.presentation_tools_readiness.v1', scope='workspace_host_runtime',
                base_path=base, presentation_inspection='not_run',
                pdf_tools=dict(schema='masc.pdf_tools_readiness.v1', status='tools_available',
                    scope='current_process_environment', pdf_inspection='not_run',
                    checks=[dict(command=tool, status='started') for tool in ('pdftotext', 'pdftoppm')]),
                status='tools_available' if parser == renderer == 'started' else 'unavailable',
                checks=[dict(component='python_pptx', command=base + '/.masc/runtime-tools/presentation/bin/python3', status=parser),
                        dict(component='libreoffice', command='soffice', status=renderer)])


class PresentationPrerequisites(unittest.TestCase):
    def test_refresh_checks_the_same_selected_document_tools_again(self):
        present = presentation_readiness(renderer='started')
        pdf = present['pdf_tools']
        missing_pdf = dict(pdf, status='unavailable',
                           checks=[dict(row, status='missing') for row in pdf['checks']])
        for dependency, missing, ready, workspace_args in (
            ('pdf-tools', missing_pdf, pdf, []),
            ('presentation-tools', presentation_readiness(), present, ['--base-path', '/tmp/workspace']),
        ):
            with self.subTest(dependency=dependency):
                replies = [subprocess.CompletedProcess([], 0, json.dumps(dict(
                    schema='masc.prerequisite_actions.v1', actions=[], dependency_readiness=readiness)))
                    for readiness in (missing, ready)]
                with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                        patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()):
                    self.assertTrue(SETUP.prerequisite_menu('masc', dependency, base_path='/tmp/workspace'))
                command = ['masc', 'prerequisite-actions', dependency] + workspace_args
                self.assertEqual([call.args[0] for call in run.call_args_list], [command, command])

    def test_partial_install_stays_unavailable_and_uses_selected_workspace(self):
        readiness = presentation_readiness()
        catalog = dict(schema='masc.prerequisite_actions.v1', dependency_readiness=readiness,
                       actions=[dict(id='presentation_parser_install', label='Install parser', detail='Workspace parser',
                                     source_url='https://python-pptx.readthedocs.io/en/latest/user/install.html', requires_admin=False)])
        receipt = dict(schema='masc.prerequisite_action_result.v1', status='commands_completed_recheck_required',
                       readiness='unavailable', dependency_readiness=readiness)
        output = io.StringIO()
        with patch.object(SETUP.subprocess, 'run', side_effect=[
                subprocess.CompletedProcess([], 0, json.dumps(catalog), ''),
                subprocess.CompletedProcess([], 0, json.dumps(receipt), '')]) as run, \
                patch.object(SETUP, 'pick', return_value=(0, 'Install parser')), contextlib.redirect_stderr(output):
            self.assertTrue(SETUP.prerequisite_menu('masc', 'presentation-tools', base_path='/tmp/workspace'))
        self.assertTrue(all(call.args[0][-2:] == ['--base-path', '/tmp/workspace'] for call in run.call_args_list))
        self.assertIn('libreoffice: missing', output.getvalue())
        self.assertNotIn('Both presentation dependencies started successfully', output.getvalue())

    def test_claimed_ready_cannot_hide_a_failed_parser(self):
        readiness = presentation_readiness(parser='failed', renderer='started')
        readiness['status'] = 'tools_available'
        with self.assertRaises(SETUP.SetupError):
            SETUP.decode_presentation_tools_readiness(readiness)

    def test_ready_other_workspace_does_not_enable_the_selected_workspace(self):
        with self.assertRaisesRegex(SETUP.SetupError, 'another workspace'):
            SETUP.decode_presentation_tools_readiness(
                presentation_readiness(base='/tmp/other', renderer='started'), '/tmp/selected')

    def test_presentation_readiness_requires_poppler(self):
        readiness = presentation_readiness(renderer='started')
        readiness['pdf_tools']['checks'][1]['status'] = 'missing'
        readiness['pdf_tools']['status'] = 'unavailable'
        with self.assertRaises(SETUP.SetupError):
            SETUP.decode_presentation_tools_readiness(readiness)
        readiness['status'] = 'unavailable'
        self.assertFalse(SETUP.decode_presentation_tools_readiness(readiness).available)

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_impress_readiness_requires_generated_pdf(self):
        for output, expected in [(None, 'failed'), ('not a PDF', 'failed'), ('%PDF-1.7\n', 'started')]:
            with self.subTest(output=output), tempfile.TemporaryDirectory() as directory:
                commands = Path(directory) / 'commands'
                commands.mkdir()
                renderer = commands / 'soffice'
                renderer.write_text('#!' + sys.executable + '\n' +
                    'import pathlib, sys\n' +
                    "assert sys.argv[sys.argv.index('--convert-to') + 1] == 'pdf:impress_pdf_Export'\n" +
                    "directory = pathlib.Path(sys.argv[sys.argv.index('--outdir') + 1])\n" +
                    "assert pathlib.Path(sys.argv[-1]).suffix == '.fodp'\n" +
                    ('pass\n' if output is None else "(directory / 'probe.pdf').write_text(" + repr(output) + ")\n"))
                renderer.chmod(0o755)
                env = dict(os.environ, PATH=str(commands) + os.pathsep + os.environ.get('PATH', ''))
                assert BINARY is not None
                result = subprocess.run([BINARY, 'prerequisite-actions', 'presentation-tools',
                    '--base-path', directory], env=env, capture_output=True, text=True, check=True)
                observed = SETUP.decode_presentation_tools_readiness(json.loads(result.stdout)['dependency_readiness'])
                renderer_check = next(row for row in observed.checks if row['component'] == 'libreoffice')
                self.assertEqual(renderer_check['status'], expected)

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_successful_install_commands_cannot_hide_failed_renderer_probe(self):
        with tempfile.TemporaryDirectory() as directory:
            commands = Path(directory) / 'commands'
            commands.mkdir()
            # Package managers are fixtures: this test must never install host packages.
            for name, code in [('brew', 0), ('sudo', 0), ('soffice', 7)]:
                command = commands / name
                command.write_text('#!/bin/sh\nexit ' + str(code) + '\n')
                command.chmod(0o755)
            env = dict(os.environ, PATH=str(commands) + os.pathsep + os.environ.get('PATH', ''))
            base = Path(directory) / 'workspace'
            base.mkdir()
            assert BINARY is not None
            args = [BINARY, 'prerequisite-actions', 'presentation-tools', '--base-path', str(base)]
            catalog = subprocess.run(args, env=env, capture_output=True, text=True, check=True)
            actions = json.loads(catalog.stdout)['actions']
            if not any(row['id'] == 'presentation_renderer_install' for row in actions):
                self.skipTest('host has only manual renderer instructions')
            result = subprocess.run(args + ['--execute', 'presentation_renderer_install'],
                                    env=env, capture_output=True, text=True)
            receipt = json.loads(result.stdout)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(receipt['status'], 'failed')
            self.assertEqual(receipt['readiness'], 'unavailable')
            self.assertEqual(list(base.iterdir()), [], 'renderer fixture cannot create a parser environment')

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_native_catalog_does_not_substitute_another_python(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory) / 'workspace'
            base.mkdir()
            commands = Path(directory) / 'commands'
            commands.mkdir()
            renderer = commands / 'soffice'
            renderer.write_text('#!/bin/sh\nprintf "fixture LibreOffice version\\n"\n')
            renderer.chmod(0o755)
            env = dict(os.environ, PATH=str(commands) + os.pathsep + os.environ.get('PATH', ''))
            before = list(base.iterdir())
            assert BINARY is not None
            result = subprocess.run([BINARY, 'prerequisite-actions', 'presentation-tools', '--base-path', str(base)],
                                    env=env, capture_output=True, text=True, check=True)
            self.assertEqual(list(base.iterdir()), before, 'detection must not install or create a workspace environment')
            observed = SETUP.decode_presentation_tools_readiness(json.loads(result.stdout)['dependency_readiness'])
            checks = {row['component']: row for row in observed.checks}
            self.assertEqual(checks['python_pptx']['status'], 'missing')
            self.assertEqual(checks['libreoffice']['status'], 'failed')
            self.assertFalse(observed.available)
            # An actual isolated interpreter without third-party packages must
            # fail the import, even though the interpreter itself starts.
            venv = base / '.masc/runtime-tools/presentation'
            subprocess.run([sys.executable, '-I', '-m', 'venv', '--without-pip', str(venv)], check=True)
            result = subprocess.run([BINARY, 'prerequisite-actions', 'presentation-tools', '--base-path', str(base)],
                                    env=env, capture_output=True, text=True, check=True)
            observed = SETUP.decode_presentation_tools_readiness(json.loads(result.stdout)['dependency_readiness'])
            parser = next(row for row in observed.checks if row['component'] == 'python_pptx')
            self.assertEqual(parser['status'], 'failed')
            self.assertIn('pptx', parser['detail'])
            self.assertFalse(observed.available)


class Terminal(unittest.TestCase):
    def test_color_follows_no_color(self):
        with patch.object(SETUP.sys.stderr, 'isatty', return_value=True), \
                patch.dict(SETUP.os.environ, {'TERM': 'xterm', 'NO_COLOR': ''}):
            self.assertEqual(SETUP.paint('x', 'fail'), '\x1b[1;31mx\x1b[0m')
        with patch.object(SETUP.sys.stderr, 'isatty', return_value=True), \
                patch.dict(SETUP.os.environ, {'TERM': 'xterm', 'NO_COLOR': '1'}):
            self.assertEqual(SETUP.paint('x', 'fail'), 'x')

    def test_ctrl_c_in_the_picker_cancels_without_a_traceback(self):
        master, slave = pty.openpty()
        # CI can start Python with SIGINT ignored; this child models a foreground terminal.
        program = ('import importlib.util,json,signal; '
                   'signal.signal(signal.SIGINT, signal.default_int_handler); '
                   's=importlib.util.spec_from_file_location("setup",' +
                   repr(str(ROOT / 'scripts/install-runtime-setup.py')) +
                   '); m=importlib.util.module_from_spec(s); s.loader.exec_module(m);\n'
                   'try:\n'
                   '    m.pick("Choose a connection", ["Claude Code / claude-opus-5-5"])\n'
                   'except m.SetupError as error:\n'
                   '    print(json.dumps({"cancelled": str(error)}))')
        process = subprocess.Popen([sys.executable, '-c', program], stdin=slave, stderr=slave,
                                   stdout=subprocess.PIPE, env=dict(os.environ, TERM='xterm'))
        try:
            terminal = b''
            while b'1/1 shown' not in terminal:
                self.assertTrue(select.select([master], [], [], 5)[0], 'picker did not render')
                terminal += os.read(master, 65536)
            # cbreak keeps ISIG on, so a real terminal delivers Ctrl-C as
            # SIGINT, never as the \x03 byte the key loop handles. The child
            # is not this pty's foreground group, so the same signal is sent
            # directly; the line discipline would deliver exactly this.
            os.kill(process.pid, signal.SIGINT)
            while True:
                ready = select.select([master, process.stdout], [], [], 5)[0]
                self.assertTrue(ready, 'picker did not finish')
                if master in ready:
                    terminal += os.read(master, 65536)
                if process.stdout in ready:
                    break
            output, _ = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 0, terminal)
            self.assertIn(b'setup cancelled; existing connections were preserved', output)
            self.assertNotIn(b'Traceback', terminal + output)
        finally:
            process.kill()
            process.wait()
            assert process.stdout is not None
            process.stdout.close()
            os.close(master)
            os.close(slave)

    def test_ctrl_c_outside_the_picker_exits_as_a_cancelled_setup(self):
        with patch.object(SETUP.sys, 'argv', ['setup', '--binary', '/fixture/masc', '--journey']), \
                patch.object(SETUP, 'journey', side_effect=KeyboardInterrupt), \
                self.assertRaises(SystemExit) as error:
            SETUP.main()
        self.assertEqual(error.exception.code, 'runtime setup cancelled; existing connections were preserved')


class MultipleSelection(unittest.TestCase):
    def terminal_choice(self, keys, expected):
        master, slave = pty.openpty()
        original = termios.tcgetattr(slave)
        program = ('import importlib.util,json; s=importlib.util.spec_from_file_location("setup",' +
                   repr(str(ROOT / 'scripts/install-runtime-setup.py')) +
                   '); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); '
                   'print(json.dumps(m.pick("Choose connections",["Codex","Claude","Ollama"],multiple=True)))')
        process = subprocess.Popen([sys.executable, '-c', program], stdin=slave, stderr=slave,
                                   stdout=subprocess.PIPE, env=dict(os.environ, TERM='xterm'))
        try:
            terminal = b''
            while b'0 marked' not in terminal:
                self.assertTrue(select.select([master], [], [], 5)[0], 'picker did not render')
                terminal += os.read(master, 65536)
            os.write(master, keys)
            # macOS waits for terminal output to drain while restoring termios.
            # Keep consuming the UI, just as a real terminal emulator does.
            while True:
                ready = select.select([master, process.stdout], [], [], 5)[0]
                self.assertTrue(ready, 'picker did not finish')
                if master in ready:
                    terminal += os.read(master, 65536)
                if process.stdout in ready:
                    break
            output, _ = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 0, terminal)
            self.assertEqual(json.loads(output), expected)
            restored = termios.tcgetattr(slave)
            # PENDIN is kernel-maintained pending-input state on macOS, not a
            # terminal mode chosen by the picker.
            restored[3] &= ~getattr(termios, 'PENDIN', 0)
            original[3] &= ~getattr(termios, 'PENDIN', 0)
            self.assertEqual(restored, original)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            assert process.stdout is not None
            process.stdout.close()
            os.close(master)
            os.close(slave)

    def _picker_program(self, labels, multiple=False, guarded=False):
        call = 'm.pick("Pick", ' + repr(labels) + (', multiple=True' if multiple else '') + ')'
        if guarded:
            body = ('try:\n'
                    '    print(json.dumps(%s))\n'
                    'except Exception as error:\n'
                    '    print(json.dumps({"error": error.__class__.__name__}))' % call)
        else:
            body = 'print(json.dumps(%s))' % call
        return ('import importlib.util,json; s=importlib.util.spec_from_file_location("setup",' +
                repr(str(ROOT / 'scripts/install-runtime-setup.py')) +
                '); m=importlib.util.module_from_spec(s); s.loader.exec_module(m);\n' + body)

    def _drive_picker(self, program, steps):
        """steps: (needle, keys, occurrences) triples; the picker redraws one
        frame per key, so a repeated footer proves the key was consumed."""
        master, slave = pty.openpty()
        original = termios.tcgetattr(slave)
        process = subprocess.Popen([sys.executable, '-c', program], stdin=slave, stderr=slave,
                                   stdout=subprocess.PIPE, env=dict(os.environ, TERM='xterm'))
        terminal = b''
        try:
            for needle, keys, occurrences in steps:
                deadline = time.monotonic() + 5
                while terminal.count(needle) < occurrences:
                    remaining = max(0.1, deadline - time.monotonic())
                    self.assertTrue(select.select([master], [], [], remaining)[0],
                                    'picker never showed ' + repr(needle) + '; tail: ' + repr(terminal[-300:]))
                    terminal += os.read(master, 65536)
                if keys:
                    os.write(master, keys)
            while True:
                ready = select.select([master, process.stdout], [], [], 5)[0]
                self.assertTrue(ready, 'picker did not finish')
                if master in ready:
                    terminal += os.read(master, 65536)
                if process.stdout in ready:
                    break
            output, _ = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 0, terminal)
            restored = termios.tcgetattr(slave)
            restored[3] &= ~getattr(termios, 'PENDIN', 0)
            original[3] &= ~getattr(termios, 'PENDIN', 0)
            self.assertEqual(restored, original)
            return json.loads(output), terminal
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            assert process.stdout is not None
            process.stdout.close()
            os.close(master)
            os.close(slave)

    def test_filter_typing_narrows_and_returns_the_real_index(self):
        result, terminal = self._drive_picker(self._picker_program(['Anthropic Claude', 'OpenAI GPT', 'Google Gemini']), [
            (b'3/3 shown', b'gpt', 1),
            (b'1/3 shown', b'\r', 1),
        ])
        self.assertEqual(result, [1])
        self.assertIn(b'Filter: gpt', terminal)

    def test_multiple_choices_made_under_a_filter_keep_real_indexes(self):
        result, _ = self._drive_picker(self._picker_program(['Alpha one', 'Alpha two', 'Beta one'], multiple=True), [
            ('0 marked · 3/3 shown'.encode(), b'alph', 1),
            (b'2/3 shown', b' ', 1),
            ('1 marked · 2/3 shown'.encode(), b'\x1b', 1),
            ('1 marked · 3/3 shown'.encode(), b'\x1b[B\x1b[B', 1),
            ('› [ ] Beta one'.encode(), b' ', 1),
            ('› [x] Beta one'.encode(), b'\r', 1),
        ])
        self.assertEqual(result, [0, 2])

    def test_enter_with_no_filter_matches_waits_instead_of_selecting(self):
        result, _ = self._drive_picker(self._picker_program(['Alpha one', 'Beta one']), [
            (b'2/2 shown', b'zzz', 1),
            (b'no matches', b'\r', 1),
            # Enter must redraw instead of returning: a second frame with the
            # same footer is the proof the key was consumed as a no-op.
            (b'no matches', b'\x7f\x7f\x7f', 2),
            (b'2/2 shown', b'\r', 2),
        ])
        self.assertEqual(result, [0])

    def test_esc_without_a_filter_still_cancels(self):
        result, _ = self._drive_picker(self._picker_program(['Alpha one', 'Beta one'], guarded=True), [
            (b'2/2 shown', b'\x1b', 1),
        ])
        self.assertEqual(result, {'error': 'SetupError'})

    def test_q_and_k_type_into_the_filter_instead_of_commanding(self):
        # Model ids start with any letter (qwen, kimi): every printable byte
        # is filter text, movement is arrows only and q no longer cancels.
        result, terminal = self._drive_picker(self._picker_program(['qwen big', 'kimi-k3', 'beta one']), [
            (b'3/3 shown', b'qwen', 1),
            (b'Filter: qwen', b'\r', 1),
        ])
        self.assertEqual(result, [0])
        result, terminal = self._drive_picker(self._picker_program(['kimi-k3', 'beta one']), [
            (b'2/2 shown', b'kimi', 1),
            (b'Filter: kimi', b'\r', 1),
        ])
        self.assertEqual(result, [0])

    def test_a_byte_right_after_esc_clears_the_filter_and_is_kept(self):
        result, _ = self._drive_picker(self._picker_program(['alpha one', 'golf two']), [
            (b'2/2 shown', b'al', 1),
            (b'Filter: al', b'\x1bg', 1),
            (b'Filter: g', b'\r', 1),
        ])
        self.assertEqual(result, [1])

    def test_narrowing_then_clearing_keeps_the_cursor_on_its_row(self):
        labels = ['opt-{}'.format(index) for index in range(10)] + ['needle row']
        result, _ = self._drive_picker(self._picker_program(labels), [
            (b'11/11 shown', b'needle', 1),
            (b'1/11 shown', b'\x1b', 1),
            (b'11/11 shown', b'\r', 1),
        ])
        self.assertEqual(result, [10])

    def test_terminal_arrows_space_and_enter_preserve_multiple_choices_and_restore_tty(self):
        self.terminal_choice(b' \x1b[B \r', [0, 1])

    def test_enter_selects_focused_option_without_space_or_typing(self):
        self.terminal_choice(b'\x1b[B\r', [1])

    def test_accessible_enter_selects_first_option(self):
        with patch('sys.stdin', io.StringIO('\n')), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.pick('Connections', ['Codex', 'Claude'], multiple=True), [0])
    def test_accessible_number_input_selects_several_without_model_typing(self):
        with patch('sys.stdin', io.StringIO('1,3\n')), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.pick('Connections', ['Codex', 'Claude', 'Ollama'], multiple=True), [0, 2])

    def test_model_labels_cannot_inject_terminal_escape_sequences(self):
        self.assertNotIn('\x1b', SETUP.terminal_text('model\x1b[2J'))

    def test_invalid_existing_workspace_can_choose_unused_sibling_without_writes(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory) / 'workspace'
            base.mkdir()
            old = base / 'old-state'
            old.write_bytes(b'preserve this state')
            replies = [subprocess.CompletedProcess([],1,json.dumps(dict(status='needs_attention',issues=[
                dict(path=str(old),detail='unsupported schema')]))),
                subprocess.CompletedProcess([],0,json.dumps(dict(status='ready',read_only=True,scope='keeper_goal_state_schema')))]
            with patch('subprocess.run',side_effect=replies), patch.object(SETUP,'pick',return_value=[0]), \
                 patch('sys.stdin.isatty',return_value=True), contextlib.redirect_stderr(io.StringIO()):
                result = SETUP.workspace_check('/fixture',base)
            self.assertEqual(result['base_path'], str(base.resolve()) + '-new')
            self.assertEqual(old.read_bytes(), b'preserve this state')
            self.assertFalse(Path(result['base_path']).exists())


@unittest.skipUnless(BINARY, 'actual binary is supplied by targeted CI')
class WorkspaceFromCurrentDirectory(unittest.TestCase):
    """A current directory holding `.masc/config` is the workspace, run against
    the real binary.

    Measured on 0.35.16 with an empty HOME: inside a workspace, `masc init`
    exited 1 saying no base path was set, right after logging the cwd.
    """

    def run_masc(self, home, cwd, *argv):
        assert BINARY is not None
        environment = dict(HOME=str(home), PATH=os.environ.get('PATH', '/usr/bin:/bin'),
                           XDG_CONFIG_HOME=str(home / 'config'))
        return subprocess.run([BINARY, *argv], cwd=cwd, env=environment,
                              capture_output=True, text=True, timeout=120)

    def test_init_inside_a_workspace_uses_it_and_outside_names_the_choices(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            workspace = home / 'ws'
            elsewhere = home / 'elsewhere'
            workspace.mkdir()
            elsewhere.mkdir()
            seeded = self.run_masc(home, elsewhere, 'init', '--config-only', '--base-path', str(workspace))
            self.assertEqual(seeded.returncode, 0, seeded.stderr)
            inside = self.run_masc(home, workspace, 'init', '--config-only')
            self.assertEqual(inside.returncode, 0, inside.stderr)
            root = os.path.realpath(workspace) + '/.masc/config'
            self.assertIn('root=' + root + ')', inside.stdout)
            outside = self.run_masc(home, elsewhere, 'init', '--config-only')
            self.assertNotEqual(outside.returncode, 0)
            self.assertIn('No MASC workspace was found', outside.stderr)
            self.assertIn('--base-path', outside.stderr)
            self.assertFalse((elsewhere / '.masc').exists())

    def test_doctor_and_setup_answer_in_the_same_order_as_init(self):
        # The setup journey offers the workspace doctor reports, so a workspace
        # cwd has to reach doctor too; setup without a terminal refuses by name.
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            workspace = home / 'ws'
            elsewhere = home / 'elsewhere'
            workspace.mkdir()
            elsewhere.mkdir()
            seeded = self.run_masc(home, elsewhere, 'init', '--config-only', '--base-path', str(workspace))
            self.assertEqual(seeded.returncode, 0, seeded.stderr)
            doctor = self.run_masc(home, workspace, 'doctor', '--json')
            self.assertEqual(doctor.returncode, 0, doctor.stderr)
            self.assertEqual(json.loads(doctor.stdout)['base_path'], os.path.realpath(workspace))
            nowhere = self.run_masc(home, elsewhere, 'doctor', '--json')
            self.assertIsNone(json.loads(nowhere.stdout)['base_path'])
            setup = self.run_masc(home, elsewhere, 'setup', '--no-browser')
            self.assertNotEqual(setup.returncode, 0)
            self.assertIn('No MASC workspace was found', setup.stderr)


@unittest.skipUnless(BINARY, 'actual binary is supplied by targeted CI')
class CompiledLocalVoiceSetup(unittest.TestCase):
    REMOTE_TTS = """
[voice.tts]
default_model = "remote-model"
default_voice = "remote-voice"
[voice.tts.agent_voices]
imp = "imp-remote-voice"
[[voice.tts.endpoints]]
id = "remote-tts"
kind = "openai_compat"
base_url = "https://voice.fixture.invalid/v1"
"""
    REMOTE_STT = """
[voice.stt]
default_model = "remote-transcription-model"
send_on_stop = true
[[voice.stt.endpoints]]
id = "remote-stt"
kind = "openai_compat"
base_url = "https://voice.fixture.invalid/v1"
"""

    @contextlib.contextmanager
    def workspace(self, voice=''):
        fixture = ROOT / 'scripts/fixtures/release-evidence'
        with tempfile.TemporaryDirectory(prefix='voice-install-') as directory:
            base = Path(directory)
            config = base / '.masc/config'
            config.mkdir(parents=True)
            (config / 'runtime.toml').write_bytes((fixture / 'runtime.toml').read_bytes())
            runtime = config / 'runtime.toml'
            existing = runtime.read_text()
            if voice:
                # Match table headers only. An inline table such as
                # [voice] followed by tts = { ... } is outside this guard.
                voice_sections = [
                    line.strip()
                    for line in existing.splitlines()
                    if line.strip().startswith(('[voice.tts', '[voice.stt'))
                ]
                if voice_sections:
                    raise AssertionError(
                        'release-evidence runtime fixture already declares '
                        f'{voice_sections}; update test/test_install_runtime_setup.py '
                        'together with scripts/fixtures/release-evidence/runtime.toml.'
                    )
            runtime.write_text(existing + voice)
            yield base, runtime

    # voice-local-setup looks --voice up in the list say prints before it
    # writes. The host running this may have no say at all -- the release job
    # is Linux -- or a different list, so these run against a say that lists
    # Yuna and nothing else, which is the host they describe.
    FAKE_SAY = ("#!/bin/sh\n"
                "if [ \"$1\" = -v ] && [ \"$2\" = '?' ]; then\n"
                "  printf 'Yuna                ko_KR    # hello\\n'; exit 0\n"
                "fi\n"
                "exit 1\n")

    def configure(self, base, *arguments):
        assert BINARY is not None
        env = {key: value for key, value in os.environ.items()
               if not key.startswith(('MASC_', 'AGENT_CORE_'))}
        with tempfile.TemporaryDirectory(prefix='voice-fake-say-') as bin_dir:
            say = Path(bin_dir) / 'say'
            say.write_text(self.FAKE_SAY)
            say.chmod(0o755)
            env['PATH'] = bin_dir + os.pathsep + env.get('PATH', '')
            return subprocess.run(
                [BINARY, 'voice-local-setup', '--base-path', str(base), *arguments],
                capture_output=True, text=True, env=env, check=False)

    def test_a_voice_say_does_not_list_is_refused_and_nothing_is_written(self):
        # say does not fail on a name it does not have: measured 2026-09-13,
        # say -v NoSuchVoice exited 0 with the same bytes as -v Yuna, and
        # before this check the command wrote default_voice = "NoSuchVoice".
        for name in ('NoSuchVoice', 'Yu'):
            with self.subTest(name=name), self.workspace() as (base, runtime):
                before = runtime.read_bytes()
                result = self.configure(base, '--voice', name)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(f'say has no voice named "{name}"', result.stderr)
                self.assertIn('nothing was written', result.stderr)
                self.assertEqual(runtime.read_bytes(), before)
        # say matches names without regard to case, so the check does too.
        with self.workspace() as (base, runtime):
            result = self.configure(base, '--voice', 'yuna')
            self.assertEqual(result.returncode, 0, result.stderr)

    @contextlib.contextmanager
    def voice_mcp_server(self, status=200):
        """A voice MCP endpoint that records each tools/call and answers it."""
        import http.server
        import threading
        calls = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get('Content-Length', '0'))
                calls.append(json.loads(self.rfile.read(length)))
                body = json.dumps({'jsonrpc': '2.0', 'id': 1, 'result': {
                    'content': [{'type': 'text', 'text': '{"status": "spoken"}'}]}}).encode()
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format, *_args):
                del format

        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f'http://127.0.0.1:{server.server_address[1]}/mcp', calls
        finally:
            server.shutdown()
            server.server_close()

    def verify_voice(self, voice):
        assert BINARY is not None
        with self.workspace(voice) as (base, runtime):
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            return subprocess.run([BINARY, 'voice-verify', '--base-path', str(base),
                                   '--json', '--message', 'check'],
                                  capture_output=True, text=True, env=env, check=False)

    # A configuration whose only speaker is an MCP tool used to be reported as
    # nothing answering, and voice-verify exited 1 for a voice that worked. The
    # probe asks agent_speak, the tool a turn calls.
    def test_mcp_voice_probe_asks_agent_speak(self):
        assert BINARY is not None
        for status, state, code in ((200, 'answered', 0), (500, 'refused', 1)):
            with self.subTest(status=status), self.voice_mcp_server(status) as (url, calls):
                result = self.verify_voice(
                    '\n[voice.tts]\ndefault_voice = "fixture-voice"\ndefault_model = "fixture-model"\n'
                    '[[voice.tts.endpoints]]\nid = "mcp"\nkind = "voice_mcp"\n'
                    f'mcp_url = "{url}"\n')
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                attempt = json.loads(result.stdout)['tts'][0]
                self.assertEqual(attempt['state'], state, attempt)
                self.assertEqual(len(calls), 1, calls)
                params = calls[0]['params']
                self.assertEqual(params['name'], 'agent_speak')
                self.assertEqual(params['arguments']['message'], 'check')
                self.assertEqual(params['arguments']['voice'], 'fixture-voice')
                if state == 'answered':
                    self.assertIn('fixture-voice', attempt['detail'])

    @contextlib.contextmanager
    def speech_server(self, *, allow_anonymous=False):
        """An OpenAI-shaped speech service that records each Authorization header."""
        import http.server
        import threading
        keys = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get('Content-Length', '0')))
                key = self.headers.get('Authorization')
                keys.append(key)
                known = key == 'Bearer good-key' or (allow_anonymous and key is None)
                if not known:
                    body = b'{"error": "unknown key"}'
                elif self.path.endswith('/audio/transcriptions'):
                    body = b'{"text": "fixture transcript"}'
                else:
                    body = b'ID3' + bytes(400)
                self.send_response(200 if known else 401)
                self.send_header('Content-Type', 'audio/mpeg' if body.startswith(b'ID3') else 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format, *_args):
                del format

        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f'http://127.0.0.1:{server.server_address[1]}/v1', keys
        finally:
            server.shutdown()
            server.server_close()

    # Every endpoint that names a key was refused before a request left the
    # machine, because the command never said whose accounts it may use. The key
    # goes out and each endpoint's own answer is reported.
    def test_a_voice_service_is_asked_with_the_key_of_the_host(self):
        assert BINARY is not None
        env = {key: value for key, value in os.environ.items()
               if not key.startswith(('MASC_', 'AGENT_CORE_'))}
        env |= {'VOICE_GOOD_KEY': 'good-key', 'VOICE_OLD_KEY': 'old-key'}
        endpoints = (('good', 'VOICE_GOOD_KEY'), ('old', 'VOICE_OLD_KEY'))
        command = [BINARY, 'voice-verify', '--json', '--message', 'check']

        with tempfile.TemporaryDirectory(prefix='voice-verify-elsewhere-') as elsewhere, \
                tempfile.TemporaryDirectory(prefix='voice-verify-home-') as home, \
                self.speech_server() as (url, keys):
            env |= {'HOME': home}
            env.pop('XDG_CONFIG_HOME', None)
            voice = '\n[voice.tts]\ndefault_voice = "alloy"\ndefault_model = "fixture-model"\n' + ''.join(
                f'[[voice.tts.endpoints]]\nid = "{name}"\nkind = "openai_compat"\n'
                f'base_url = "{url}"\napi_key_env = "{key}"\n' for name, key in endpoints)
            with self.workspace(voice) as (base, _runtime):
                result = subprocess.run(
                    command + ['--base-path', str(base)], capture_output=True, text=True,
                    env=env, cwd=elsewhere, check=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            answers = [(row['endpoint_id'], row['state']) for row in json.loads(result.stdout)['tts']]
            self.assertEqual(answers, [('good', 'answered'), ('old', 'refused')], result.stdout)
            self.assertIn('401', result.stdout)
            self.assertEqual(keys, ['Bearer good-key', 'Bearer old-key'])

    # The voice settings of the folder the command happens to run in may not
    # name a program or a key. The same settings work once the operator names
    # the folder, with --base-path or as the recorded default.
    def test_command_and_key_settings_need_a_named_workspace(self):
        assert BINARY is not None
        with tempfile.TemporaryDirectory(prefix='voice-verify-scope-') as directory, \
                self.speech_server() as (url, keys):
            root = Path(directory)
            home, plain, marker = root / 'home', root / 'plain', root / 'ran'
            home.mkdir()
            (plain / '.masc').mkdir(parents=True)
            program = root / 'program'
            program.write_text(f'#!/bin/sh\necho "$1" >> "{marker}"\nexit 1\n')
            program.chmod(0o755)
            audio = root / 'check.wav'
            audio.write_bytes(b'RIFF' + (36).to_bytes(4, 'little') + b'WAVEfmt ' + bytes(28))
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(('MASC_', 'AGENT_CORE_')) and key != 'XDG_CONFIG_HOME'}
            env |= {'HOME': str(home), 'VOICE_GOOD_KEY': 'good-key', 'ELEVENLABS_API_KEY': 'old-key'}
            keyed = {'id': 'keyed', 'kind': 'openai_compat', 'base_url': url, 'api_key_env': 'VOICE_GOOD_KEY'}
            built_in = {'id': 'built-in-key', 'kind': 'elevenlabs_direct', 'base_url': url}
            sections = {
                'tts': {'default_voice': 'alloy', 'default_model': 'fixture-model', 'endpoints': [
                    keyed, built_in, {'id': 'program', 'kind': 'macos_say', 'command': str(program)}]},
                'stt': {'default_model': 'fixture-model', 'endpoints': [
                    keyed, built_in, {'id': 'program', 'kind': 'whisper_cli', 'command': str(program),
                                      'model': str(root / 'whisper-model.bin')}]}}
            (plain / '.masc/voice_config.json').write_text(json.dumps(sections))
            voice = ''
            for name, section in sections.items():
                voice += f'\n[voice.{name}]\n' + ''.join(
                    f'{key} = {json.dumps(value)}\n' for key, value in section.items() if key != 'endpoints')
                for endpoint in section['endpoints']:
                    voice += f'[[voice.{name}.endpoints]]\n' + ''.join(
                        f'{key} = {json.dumps(value)}\n' for key, value in endpoint.items())

            def verify(cwd, *arguments):
                keys.clear()
                marker.unlink(missing_ok=True)
                return subprocess.run(
                    [BINARY, 'voice-verify', '--json', '--message', 'check', '--audio', str(audio), *arguments],
                    capture_output=True, text=True, env=env, cwd=cwd, check=False)

            def refused(result):
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                report = json.loads(result.stdout)
                for name in ('tts', 'stt'):
                    rows = {row['endpoint_id']: row for row in report[name]}
                    for endpoint, setting in (('keyed', 'api_key_env'), ('built-in-key', 'ELEVENLABS_API_KEY'),
                                              ('program', 'command')):
                        self.assertEqual(rows[endpoint]['state'], 'refused', result.stdout)
                        for part in (setting, '--base-path', 'default workspace'):
                            self.assertIn(part, rows[endpoint]['detail'])
                self.assertEqual(keys, [])
                self.assertFalse(marker.exists())

            def asked(result):
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(json.loads(result.stdout)['tts'][0]['state'], 'answered', result.stdout)
                # One request with the key for each of TTS and STT, and a run of
                # the program for each: say lists its voices, whisper reads -m.
                self.assertEqual(keys.count('Bearer good-key'), 2, result.stdout)
                self.assertEqual(marker.read_text().split(), ['-v', '-m'], result.stdout)

            with self.subTest('no workspace'):
                refused(verify(plain))
            with self.subTest('keyless endpoint with no workspace'), self.speech_server(allow_anonymous=True) as (public_url, public_keys):
                path = plain / '.masc/voice_config.json'
                endpoint = {'id': 'keyless', 'kind': 'openai_compat', 'base_url': public_url}
                path.write_text(json.dumps({
                    'tts': {'default_voice': 'alloy', 'default_model': 'fixture-model',
                            'endpoints': [endpoint]},
                    'stt': {'default_model': 'fixture-model', 'endpoints': [endpoint]},
                }))
                result = verify(plain)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                report = json.loads(result.stdout)
                for name in ('tts', 'stt'):
                    self.assertEqual(report[name][0]['state'], 'answered', result.stdout)
                self.assertEqual(public_keys, [None, None])
            with self.workspace(voice) as (base, _runtime):
                with self.subTest('current directory'):
                    refused(verify(base))
                with self.subTest('--base-path'):
                    asked(verify(plain, '--base-path', str(base)))
                record = home / '.config/masc/default-base-path'
                record.parent.mkdir(parents=True)
                record.write_text(f'{base}\n')
                with self.subTest('recorded default, from its own folder'):
                    asked(verify(base))
                with self.subTest('another folder with a recorded default'):
                    record.write_text(f'{home}\n')
                    (home / '.masc/config').mkdir(parents=True)
                    refused(verify(base))

    def test_a_disabled_mcp_endpoint_is_not_asked(self):
        assert BINARY is not None
        with self.voice_mcp_server() as (url, calls):
            result = self.verify_voice(
                '\n[voice.tts]\ndefault_voice = "fixture-voice"\ndefault_model = "fixture-model"\n'
                '[[voice.tts.endpoints]]\nid = "mcp"\nkind = "voice_mcp"\n'
                f'mcp_url = "{url}"\nenabled = false\n')
            self.assertEqual(result.returncode, 1, result.stderr)
            attempt = json.loads(result.stdout)['tts'][0]
            self.assertEqual(attempt['state'], 'skipped')
            self.assertEqual(attempt['detail'], 'disabled in the configuration')
            self.assertEqual(calls, [])

    def test_speaking_keeps_remote_defaults_and_scopes_the_local_voice(self):
        import tomllib
        with self.workspace(self.REMOTE_TTS) as (base, runtime):
            before = tomllib.loads(runtime.read_text())['voice']['tts']
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 0, result.stderr)
            after = tomllib.loads(runtime.read_text())['voice']['tts']
            for key in ('default_model', 'default_voice', 'agent_voices'):
                self.assertEqual(after[key], before[key])
            self.assertEqual(after['endpoints'][0], before['endpoints'][0])
            self.assertEqual(after['endpoints'][1]['default_voice'], 'Yuna')
            self.assertEqual(after['endpoints'][1]['kind'], 'macos_say')

    def test_a_new_tts_section_keeps_per_keeper_voice_overrides_effective(self):
        import tomllib
        with self.workspace() as (base, runtime):
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 0, result.stderr)
            tts = tomllib.loads(runtime.read_text())['voice']['tts']
            self.assertEqual(tts['default_voice'], 'Yuna')
            self.assertEqual(len(tts['endpoints']), 1)
            endpoint = tts['endpoints'][0]
            self.assertEqual(endpoint['id'], 'macos-say')
            self.assertEqual(endpoint['kind'], 'macos_say')
            # An endpoint voice outranks per-Keeper mappings. The fresh
            # section owns this default so those mappings remain effective.
            self.assertNotIn('default_voice', endpoint)

    def test_a_directory_that_was_never_initialized_is_told_to_run_init(self):
        # Voice is a section of the configuration masc init writes. Measured
        # before this: exit 1 and the raw Sys_error text for the missing file,
        # which names neither the workspace nor what to run.
        with tempfile.TemporaryDirectory(prefix='voice-no-init-') as directory:
            base = Path(directory)
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn('No masc workspace at', result.stderr)
            self.assertIn('masc init --base-path', result.stderr)
            self.assertNotIn('Sys_error', result.stderr)
            self.assertEqual(list(base.iterdir()), [])

    def test_setting_the_same_voice_again_keeps_per_keeper_voices_effective(self):
        # The second run finds a [voice.tts] section -- the first run's -- and
        # that section is say's own, so its default is the place for the voice.
        # Measured before the placement asked who owns the default: the second
        # run put default_voice on the endpoint and a keeper mapped to another
        # voice spoke in this one. A workspace already left that way is
        # repaired by the next run, because the endpoint is written whole.
        import tomllib
        with self.workspace() as (base, runtime):
            for _ in range(2):
                result = self.configure(base, '--voice', 'Yuna')
                self.assertEqual(result.returncode, 0, result.stderr)
            tts = tomllib.loads(runtime.read_text())['voice']['tts']
            self.assertEqual(tts['default_voice'], 'Yuna')
            self.assertEqual(len(tts['endpoints']), 1)
            self.assertNotIn('default_voice', tts['endpoints'][0])
        stale = ('\n[[voice.tts.endpoints]]\nid = "macos-say"\nkind = "macos_say"\n'
                 'enabled = true\ndefault_voice = "Yuna"\n\n[voice.tts]\ndefault_voice = "Yuna"\n')
        with self.workspace(stale) as (base, runtime):
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 0, result.stderr)
            tts = tomllib.loads(runtime.read_text())['voice']['tts']
            self.assertNotIn('default_voice', tts['endpoints'][0])

    def test_voice_verify_checks_the_workspace_it_is_pointed_at(self):
        # A workspace set up with --base-path is checked with --base-path. The
        # loader finds runtime.toml through the environment, so without the flag
        # and with nothing exported there is no workspace to check -- and the
        # answer says that, rather than naming a JSON file nobody made.
        # On a host without `say` the endpoint refuses; the configuration is
        # still found, which is what this asks.
        assert BINARY is not None
        with self.workspace() as (base, runtime):
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 0, result.stderr)
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            # A fresh HOME as well: a workspace recorded as the default under the
            # real one is found without the flag, which is right, but is not the
            # machine this describes.
            with tempfile.TemporaryDirectory(prefix='voice-verify-elsewhere-') as elsewhere, \
                    tempfile.TemporaryDirectory(prefix='voice-verify-home-') as home:
                env['HOME'] = home
                pointed = subprocess.run(
                    [BINARY, 'voice-verify', '--base-path', str(base), '--message', 'check'],
                    capture_output=True, text=True, env=env, cwd=elsewhere, check=False)
                self.assertIn('macos-say', pointed.stdout, pointed.stderr)
                self.assertNotIn('voice config missing', pointed.stdout)
                unpointed = subprocess.run(
                    [BINARY, 'voice-verify', '--message', 'check'],
                    capture_output=True, text=True, env=env, cwd=elsewhere, check=False)
                self.assertEqual(unpointed.returncode, 1)
                self.assertIn('no workspace is resolved', unpointed.stdout, unpointed.stderr)

    def test_a_local_model_lands_on_its_own_endpoint(self):
        # The file used to be written as the section's default_model, which is
        # what every remote endpoint in the section is asked for, so this was
        # refused outright. It goes on the whisper endpoint now.
        import tomllib
        with self.workspace(self.REMOTE_STT) as (base, runtime):
            before = tomllib.loads(runtime.read_text())['voice']['stt']
            result = self.configure(base, '--voice', 'Yuna', '--model', '/fixture/ggml.bin')
            self.assertEqual(result.returncode, 0, result.stderr)
            after = tomllib.loads(runtime.read_text())['voice']['stt']
            self.assertEqual(after['default_model'], before['default_model'])
            self.assertEqual(after['endpoints'][0], before['endpoints'][0])
            local = [e for e in after['endpoints'] if e['id'] == 'whisper-local']
            self.assertEqual(len(local), 1, after)
            self.assertEqual(local[0]['model'], '/fixture/ggml.bin')
            self.assertEqual(local[0]['kind'], 'whisper_cli')

    def test_standalone_source_is_not_shadowed_by_partial_toml(self):
        for contents in ('{"tts":null,"stt":null}', 'invalid JSON'):
            with self.subTest(contents=contents), self.workspace() as (base, runtime):
                standalone = base / '.masc/voice_config.json'
                standalone.write_text(contents)
                before = runtime.read_bytes()
                result = self.configure(base, '--voice', 'Yuna')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(standalone), result.stderr)
                self.assertEqual(runtime.read_bytes(), before)
                self.assertEqual(standalone.read_text(), contents)

    def test_existing_toml_remains_authoritative_over_standalone(self):
        with self.workspace(self.REMOTE_TTS) as (base, _runtime):
            standalone = base / '.masc/voice_config.json'
            standalone.write_text('unused invalid JSON')
            result = self.configure(base, '--voice', 'Yuna')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(standalone.read_text(), 'unused invalid JSON')

    def test_an_endpoint_name_collision_does_not_replace_a_provider(self):
        for endpoint_id, provider, arguments in (
                ('macos-say', self.REMOTE_TTS.replace('remote-tts', 'macos-say'),
                 ('--voice', 'Yuna')),
                ('whisper-local', self.REMOTE_STT.replace('remote-stt', 'whisper-local'),
                 ('--model', '/fixture/ggml.bin'))):
            with self.subTest(arguments=arguments), self.workspace(provider) as (base, runtime):
                before = runtime.read_bytes()
                result = self.configure(base, *arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(endpoint_id, result.stderr)
                self.assertEqual(runtime.read_bytes(), before)


if __name__ == '__main__':
    unittest.main()
