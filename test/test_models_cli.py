#!/usr/bin/env python3
"""`masc models found | connect | check`, run as the setup runs them: the real
executable, a scratch workspace and a scratch HOME.

What a change does to the file is in test_runtime_models_edit, and what the
routes of a server answer is in test_runtime_models_http. Here the commands
write the file themselves while no server runs, and leave it to the server
while one does (RFC-0482 §3.2).
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import tomllib
import unittest

from setup_cli_fixtures import ModelServer, signed_in_client

MASC = Path(sys.argv.pop(1)).resolve()
ANNOUNCER = Path(sys.argv.pop(1)).resolve()

SETTINGS = '''[runtime]
default = "main"
max-context = 400000

[providers.claude-code]
protocol = "claude-code"
command = "claude"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]
'''
OPUS = {'service': 'claude-code', 'model': 'claude-opus-5-6', 'effort': 'high'}
KEY = 'not-a-real-key-of-a-test'


class Commands(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='masc-models-cli-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.base = self.root / 'workspace'
        self.settings = self.base / '.masc/config/runtime.toml'
        self.settings.parent.mkdir(parents=True)
        self.settings.write_text(SETTINGS)
        home = self.root / 'home'
        home.mkdir()
        signed_in_client(self.root / 'bin/claude', home)
        self.env = {'HOME': str(home), 'XDG_CONFIG_HOME': str(self.root / 'config'),
                    'PATH': f'{self.root / "bin"}:/usr/bin:/bin', 'ZAI_API_KEY': KEY}

    def models(self, command, request=None, port='1', status=0):
        """The JSON lines a command prints."""
        result = subprocess.run(
            [str(MASC), 'models', command, '--base-path', str(self.base), '--port', port],
            env=self.env, input='' if request is None else json.dumps(request),
            capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return [json.loads(line) for line in result.stdout.splitlines()]

    def found(self):
        [found] = self.models('found')
        return found

    def connect(self, accounts, changes=(), status=0):
        [answer] = self.models('connect', status=status, request=dict(
            expected_revision=self.found()['revision'], accounts=accounts, changes=list(changes)))
        return answer

    def written(self):
        return tomllib.loads(self.settings.read_text())

    def test_found_says_what_is_here_and_what_keepers_call(self):
        found = self.found()
        here = {row['service']: row for row in found['found']}
        self.assertEqual(
            [(here['claude-code'][key]) for key in ('source', 'login', 'account')],
            ['OWN_LOGIN', 'me@example.com', 'claude-code'])
        self.assertEqual(
            [(here['glm-coding'][key]) for key in ('source', 'variable', 'account')],
            ['ENVIRONMENT', 'ZAI_API_KEY', None])
        self.assertEqual(found['default'], {
            'order': 'main', 'contextLimit': None, 'steps': [OPUS],
            'calls': [dict(OPUS, accounts=['claude-code'])], 'firstAccounts': []})
        services = {row['service']: row for row in found['services']}
        self.assertEqual(
            [services['claude-code'][key] for key in ('by', 'installed', 'client', 'suggested')],
            ['LOGIN', True, 'claude-code', {'model': 'claude-opus-5-6', 'effort': 'high'}])
        self.assertEqual(services['codex']['installed'], False)

    def test_found_says_which_jobs_nobody_here_can_do(self):
        def lacks():
            return {row['name']: row['lacks'] for row in self.found()['jobs'] if row['followsDefault']}

        self.settings.write_text('''[runtime]
default = "main"

[providers.codex]
protocol = "codex-app-server"
command = "codex"
max-concurrent = 2

[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-6.2-sol", effort = "medium" }]
''')
        alone = lacks()
        self.assertEqual((alone['verifier_exact'], alone['board_attention_exact']), ('ABLE_ACCOUNT', None))
        [glm] = [row['suggested'] for row in self.found()['services'] if row['service'] == 'glm-coding']
        codex = self.written()['runtime']['orders']['main']['steps'][0]
        self.connect([dict(service='glm-coding', **{'with': dict(variable='ZAI_API_KEY')})],
                     [dict(change='set_order', order='main', max_context=None,
                           steps=[codex, dict(service='glm-coding', model=glm['model'])])])
        self.assertEqual(lacks()['verifier_exact'], None)

    def test_accounts_are_connected_ordered_and_asked(self):
        server = ModelServer()
        self.addCleanup(server.close)
        own = self.connect([dict(label='Study PC', **{'with': dict(address=server.address, key=None)})])
        self.assertEqual(own['accounts'], [{
            'account': 'own-server', 'orders': [], 'jobs': [], 'seats': [],
            'models': [{'model': server.MODEL, 'window': server.WINDOW, 'takes_tools': True}]}])
        tiny = {'service': 'own-server', 'model': server.MODEL}
        saved = self.connect(
            [dict(service='glm-coding', **{'with': dict(variable='ZAI_API_KEY')})],
            [dict(change='describe_model', tools_support=True, max_context=server.WINDOW, **tiny),
             dict(change='set_order', order='main', max_context=None, steps=[tiny, OPUS])])
        self.assertEqual([row['account'] for row in saved['accounts']], ['glm-coding'])
        self.assertEqual(self.written()['runtime']['orders']['main']['steps'], [tiny, OPUS])
        answers = self.models('check', dict(steps=[tiny, OPUS, dict(tiny, model='nobody')]))
        by_step = {answer['step']: answer for answer in answers}
        self.assertEqual([by_step[step]['answered'] for step in range(3)], [True, True, False],
                         answers)
        self.assertEqual([by_step[step]['account'] for step in range(3)],
                         ['own-server', 'claude-code', None])

    def test_a_refused_request_keeps_neither_the_settings_nor_the_key(self):
        refused = self.connect(
            [dict(service='deepseek', **{'with': dict(key=KEY)}),
             dict(service='openrouter', **{'with': dict(variable='MASC_TEST_NOBODY_SETS_THIS')})],
            [dict(change='set_context_cap', tokens=300000)], status=1)
        self.assertEqual([row['code'] for row in refused['refusals']], ['not_on_this_computer'])
        self.assertEqual(self.settings.read_text(), SETTINGS)
        kept = [path for path in self.root.rglob('*')
                if path.is_file() and KEY in path.read_text(errors='replace')]
        self.assertEqual(kept, [])

    def test_the_coding_eval_gets_an_order_for_each_model_it_measures(self):
        inputs = Path(__file__).resolve().parents[1] / 'scripts/harness/lib/coding_eval_inputs.py'
        asked = ['claude-code:claude-opus-5-6', 'glm-coding:nobody-describes-this']
        result = subprocess.run(
            [sys.executable, str(inputs), 'connect-models', '--binary', str(MASC),
             '--base-path', str(self.base), '--models', ','.join(asked)],
            env=self.env, capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stderr)
        orders = dict(self.written()['runtime']['orders'])
        self.assertEqual(orders.pop('main')['steps'], [OPUS])
        self.assertCountEqual([order['steps'] for order in orders.values()], [
            [dict(zip(('service', 'model'), name.split(':')))] for name in asked])

    def test_a_running_server_saves_and_asks(self):
        sent, saved = {}, {'ok': True, 'revision': 'b' * 64, 'accounts': []}
        said = [{'step': 1, 'answered': False}, {'step': 0, 'answered': True}]

        class Server(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def answer(self, body, kind='application/json', status=200):
                self.send_response(status)
                self.send_header('content-type', kind)
                self.send_header('content-length', str(len(body.encode())))
                self.end_headers()
                self.wfile.write(body.encode())

            def do_GET(self):
                self.answer('{}', status=200 if self.path in ('/health/ready', '/auth/session') else 404)

            def do_POST(self):
                sent[self.path] = json.loads(self.rfile.read(int(self.headers['content-length'])))
                if self.path.endswith('/check'):
                    self.answer(''.join(f'event: step\ndata: {json.dumps(row)}\n\n' for row in said),
                                'text/event-stream')
                else:
                    self.answer(json.dumps(saved))

        server = ThreadingHTTPServer(('127.0.0.1', 0), Server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        port = str(server.server_address[1])
        session = self.base / '.masc/auth/local-operator.session'
        session.parent.mkdir(parents=True)
        session.write_text('sess-fixture.' + 'a' * 64 + '\n')
        session.chmod(0o600)
        holder = subprocess.Popen(
            [str(ANNOUNCER), '--base-path', str(self.base), '--port', port, '--kind', 'account'],
            env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(holder.wait, 30)
        self.addCleanup(holder.stdin.close)
        self.addCleanup(holder.stdout.close)
        self.assertTrue(holder.stdout.readline().startswith('ready '))
        request = dict(expected_revision='a' * 64, changes=[],
                       accounts=[dict(service='deepseek', **{'with': dict(key=KEY)})])
        self.assertEqual(self.models('connect', request, port), [saved])
        self.assertEqual(self.models('check', dict(steps=[OPUS, OPUS]), port), said)
        self.assertEqual(sent, {'/api/v1/runtime/models/accounts': request,
                                '/api/v1/runtime/models/check': dict(steps=[OPUS, OPUS])})
        self.assertEqual(self.settings.read_text(), SETTINGS,
                         'the command wrote the file under a running server')


if __name__ == '__main__':
    unittest.main()
