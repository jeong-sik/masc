#!/usr/bin/env python3
"""`masc models`, run as the setup runs it, and the check `masc setup` ends its
model step with: the real executable, a scratch workspace and a scratch HOME.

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
from uuid import UUID

from setup_cli_fixtures import ModelServer, signed_in_client

MASC = Path(sys.argv.pop(1)).resolve()
ANNOUNCER = Path(sys.argv.pop(1)).resolve()
CAPABILITY_PROBE = Path(sys.argv.pop(1)).resolve()
LANE_PROBE = Path(sys.argv.pop(1)).resolve()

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
# How `masc setup` ends when no account that Keepers call can work.
NOBODY_CAN_WORK = 3
SAVED = {'ok': True, 'revision': 'b' * 64, 'accounts': []}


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

    def order_of_two(self):
        """An order that calls Claude Code and then a server of the person's own.
        That server, and the step that calls it."""
        server = ModelServer()
        self.addCleanup(server.close)
        tiny = {'service': 'own-server', 'model': server.MODEL}
        self.connect([dict(label='Study PC', **{'with': dict(address=server.address, key=None)})],
                     [dict(change='describe_model', tools_support=True, max_context=server.WINDOW, **tiny),
                      dict(change='set_order', order='main', max_context=None, steps=[OPUS, tiny])])
        return server, tiny

    def masc_setup(self, port):
        """`masc setup` where nobody is there to choose anything."""
        return subprocess.run(
            [str(MASC), 'setup', '--no-browser', '--base-path', str(self.base), '--port', port],
            env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)

    def running_server(self, *checks, listings=(), ready=200):
        """The next stream or listing per read, and SAVED to other requests."""
        listings = iter(listings)
        sent, checks = [], list(checks)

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
                if self.path == '/health/ready':
                    self.answer('{}', status=ready)
                else:
                    self.answer('{}', status=200 if self.path == '/auth/session' else 404)

            def do_POST(self):
                sent.append((self.path, json.loads(self.rfile.read(int(self.headers['content-length'])))))
                if self.path == '/api/v1/runtime/models/listed':
                    self.answer(json.dumps(next(listings)))
                elif self.path == '/api/v1/runtime/models/check':
                    rows = checks.pop(0)
                    if callable(rows):
                        rows = rows(sent[-1][1])
                    if isinstance(rows, tuple):
                        self.answer(*rows)
                    else:
                        self.answer(''.join(f'event: step\ndata: {json.dumps(row)}\n\n' for row in rows),
                                    'text/event-stream')
                else:
                    self.answer(json.dumps(SAVED))

        server = ThreadingHTTPServer(('127.0.0.1', 0), Server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        port = str(server.server_address[1])
        session = self.base / '.masc/auth/local-operator.session'
        session.parent.mkdir(parents=True, exist_ok=True)
        session.write_text('sess-fixture.' + 'a' * 64 + '\n')
        session.chmod(0o600)
        holder = subprocess.Popen(
            [str(ANNOUNCER), '--base-path', str(self.base), '--port', port, '--kind', 'account'],
            env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(holder.wait, 30)
        self.addCleanup(holder.stdin.close)
        self.addCleanup(holder.stdout.close)
        self.assertTrue(holder.stdout.readline().startswith('ready '))
        return sent, port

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
            'calls': [dict(OPUS, accounts=['claude-code'])]})
        services = {row['service']: row for row in found['services']}
        self.assertEqual(
            [services['claude-code'][key] for key in ('by', 'installed', 'signedIn', 'client', 'suggested')],
            ['LOGIN', True, True, 'claude-code', {'model': 'claude-opus-5-6', 'effort': 'high'}])
        self.assertEqual([services['codex'][key] for key in ('installed', 'signedIn')], [False, None])

    def test_login_file_absence_and_read_failure_have_different_states(self):
        path = self.root / 'home/.claude.json'
        path.unlink()

        def claude_signed_in():
            return next(row['signedIn'] for row in self.found()['services']
                        if row['service'] == 'claude-code')

        self.assertIs(claude_signed_in(), False)
        path.mkdir()
        self.assertIsNone(claude_signed_in())

    def test_a_default_that_is_no_order_is_not_a_new_workspace(self):
        # An order put in its place would change what every Keeper calls.
        for default, refusals in (('default = "mian"', [dict(code='order_absent', order='mian')]), ('', [])):
            with self.subTest(default=default):
                written = SETTINGS.replace('default = "main"', default)
                self.settings.write_text(written)
                [refusal] = self.models('found', status=1)
                self.assertEqual(refusal['refusals'], refusals)
                self.assertEqual(self.settings.read_text(), written)

    def test_found_says_which_jobs_nobody_here_can_do(self):
        def lacks():
            return {row['name']: row['lacks'] for row in self.found()['jobs'] if row['followsDefault']}

        self.settings.write_text('''[runtime]
default = "main"

[providers.own]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
exact-body-timeout-s = 60.0

[runtime.services.own.models.tiny]
max-context = 65536
tools-support = true

[runtime.orders.main]
steps = [{ service = "own", model = "tiny" }]
''')
        # A server MASC knows nothing of answers Keepers and does no job.
        self.assertEqual(lacks()['verifier_exact'], 'ABLE_ACCOUNT')
        [glm] = [row['suggested'] for row in self.found()['services'] if row['service'] == 'glm-coding']
        own = self.written()['runtime']['orders']['main']['steps'][0]
        self.connect([dict(service='glm-coding', **{'with': dict(variable='ZAI_API_KEY')})],
                     [dict(change='set_order', order='main', max_context=None,
                           steps=[own, dict(service='glm-coding', model=glm['model'])])])
        self.assertEqual(lacks()['verifier_exact'], None)

    def test_accounts_are_connected_ordered_and_asked(self):
        server = ModelServer()
        self.addCleanup(server.close)
        study_pc = dict(label='Study PC', **{'with': dict(address=server.address, key=None)})
        models = [{'model': server.MODEL, 'window': server.WINDOW, 'takes_tools': True}]
        own = self.connect([study_pc])
        self.assertEqual(own['accounts'], [{
            'account': 'own-server', 'orders': [], 'jobs': [], 'seats': [], 'models': models}])
        # The same server again is the account that is there, and it says its models by that name.
        self.assertEqual(self.connect([study_pc], status=1)['refusals'],
                         [dict(code='already_connected', account='own-server')])
        listed = [dict(row, takes_images=None, efforts=None, thinking_switch=False) for row in models]
        self.assertEqual(self.models('listed', dict(account='own-server')), [dict(models=listed)])
        request = dict(account='own-server', listing_id='019ae144-abc1-7012-9012-abcdef987651',
                       expected_revision=own['revision'])
        self.assertEqual(self.models('listed', request), [dict(
            ok=True, account='own-server', listing_id=request['listing_id'],
            source_revision=own['revision'], models=listed)])
        [conflict] = self.models('listed', dict(request, expected_revision='a' * 64), status=1)
        self.assertEqual(conflict['code'], 'revision_conflict')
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

    def test_a_client_that_runs_on_a_key_is_here(self):
        # It answers, and its login says nobody's name.
        self.env['ANTHROPIC_API_KEY'] = KEY
        signed_in_client(self.root / 'bin/codex', self.root / 'home')
        (self.root / 'home/.codex/auth.json').write_text(
            json.dumps({'auth_mode': 'apikey', 'OPENAI_API_KEY': KEY, 'tokens': None}))
        here = {row['service']: row for row in self.found()['found']}
        self.assertEqual(
            [[here[client][key] for key in ('source', 'login', 'variable')] for client in ('claude-code', 'codex')],
            [['OWN_LOGIN', None, 'ANTHROPIC_API_KEY'], ['OWN_LOGIN', None, None]])
        # The same key for the API spends the limit of that client.
        self.assertEqual([here['claude'][key] for key in ('sameLoginAs', 'sameKeyAs')],
                         [['claude-code'], ['Claude Code']])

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
        said = [dict(step=1, account=None, answered=False, usable=False, refusals=[{'code': 'nobody_answers'}]),
                dict(step=0, account='claude-code', answered=True, usable=True, model=None, seconds=1)]
        sent, port = self.running_server(said)
        request = dict(expected_revision='a' * 64, changes=[],
                       accounts=[dict(service='deepseek', **{'with': dict(key=KEY)})])
        self.assertEqual(self.models('connect', request, port), [SAVED])
        self.assertEqual(self.models('check', dict(steps=[OPUS, OPUS]), port), said)
        self.assertEqual(sent, [('/api/v1/runtime/models/accounts', request),
                                ('/api/v1/runtime/models/check', dict(steps=[OPUS, OPUS]))])
        self.assertEqual(self.settings.read_text(), SETTINGS,
                         'the command wrote the file under a running server')

    def test_listed_requires_the_same_read_from_the_running_server(self):
        request = dict(account='own', listing_id='019ae144-abc1-7012-9012-abcdef987651',
                       expected_revision='b' * 64)
        row = dict(model='small', window=8192, takes_tools=True, takes_images=None,
                   efforts=['low', 'high'], thinking_switch=False)
        answer = dict(ok=True, account='own', listing_id=request['listing_id'],
                      source_revision=request['expected_revision'], models=[row])
        invalid = [dict(models=[row]), dict(answer, ok=False), dict(answer, error='declined'),
                   dict(answer, listing_id='other'), dict(answer, source_revision='c' * 64),
                   dict(answer, account='elsewhere'), dict(answer, models=[row, row]),
                   dict(answer, models=[dict(row, window=-1)]),
                   dict(answer, models=[dict(row, takes_images='yes')]),
                   dict(answer, models=[dict(row, efforts=['high', 'high'])]),
                   dict(answer, models=[dict(model='missing')])]
        sent, port = self.running_server(listings=[*invalid, answer, dict(answer, models=[])])
        for reply in invalid:
            with self.subTest(reply=reply):
                [refusal] = self.models('listed', request, port, status=1)
                self.assertIn('error', refusal)
                self.assertNotIn('models', refusal)
        self.assertEqual(self.models('listed', request, port), [answer])
        self.assertEqual(self.models('listed', request, port), [dict(answer, models=[])])
        self.assertEqual(sent, [('/api/v1/runtime/models/listed', request)] * (len(invalid) + 2))

    def test_check_holds_the_selected_file_locally_and_through_a_server(self):
        check_id = '019ae144-abc1-7012-9012-abcdef987654'
        revision = 'a' * 64
        request = dict(check_id=check_id, expected_revision=revision, steps=[OPUS, OPUS])
        [refusal] = self.models('check', request, status=1)
        self.assertEqual(refusal['code'], 'revision_conflict')
        reply = dict(step=0, check_id=check_id, source_revision=revision,
                     account='claude-code', answered=True, usable=True, model=None, seconds=1)
        late = [dict(reply, step=1, check_id='other'), dict(reply, step=1, source_revision='b' * 64)]
        sent, port = self.running_server([reply, reply, *late], [dict(reply, step=1), reply])
        heard, refusal = self.models('check', request, port, status=1)
        self.assertEqual(heard, reply)
        self.assertIn('error', refusal)
        self.assertEqual(self.models('check', request, port), [dict(reply, step=1), reply])
        self.assertEqual(sent, [('/api/v1/runtime/models/check', request)] * 2)

    def test_a_server_that_stops_while_it_asks_has_not_asked_everybody(self):
        # Its stream ends like one that said everything.
        said = dict(step=1, account='claude-code', answered=True, usable=True, model=None, seconds=1)
        _, port = self.running_server([said])
        heard, refusal = self.models('check', dict(steps=[OPUS, OPUS]), port, status=1)
        self.assertEqual(heard, said)
        self.assertIn('error', refusal)

    def test_setup_goes_on_to_the_next_account_as_a_turn_does(self):
        server, _ = self.order_of_two()
        (self.root / 'bin/claude').write_text('#!/bin/sh\nexit 1\n')
        # Its port is taken, so setup ends before it starts a server.
        ended = self.masc_setup(server.address.rpartition(':')[2])
        said = ended.stdout + ended.stderr
        self.assertEqual(ended.stdout.count('Model connection: '), 2, said)
        self.assertNotEqual(ended.returncode, NOBODY_CAN_WORK, said)

    def test_setup_lets_the_running_server_ask(self):
        # It has the keys that Keepers use, and it judges an answer like the model screens.
        _, tiny = self.order_of_two()
        silent = dict(step=0, account='claude-code', answered=False, usable=False,
                      code='timed_out', message='No answer came.', detail=None)
        spent = dict(step=0, account='own-server', answered=False, usable=True,
                     code='quota_exhausted', message='It is used up.', detail=None)
        revision = self.found()['revision']

        def for_request(row):
            return lambda request: [dict(row, check_id=request['check_id'],
                                         source_revision=request['expected_revision'])]

        sent, port = self.running_server(for_request(silent), for_request(spent))
        ended = self.masc_setup(port)
        self.assertNotEqual(ended.returncode, NOBODY_CAN_WORK, ended.stdout + ended.stderr)
        received = [body for path, body in sent if path.endswith('/models/check')]
        self.assertEqual([body['expected_revision'] for body in received], [revision, revision])
        ids = {UUID(body['check_id']) for body in received}
        self.assertEqual(len(ids), 2)
        self.assertTrue(all(value.version == 7 for value in ids))
        self.assertEqual([body['steps'] for body in received],
                         [[dict(OPUS, accounts=['claude-code'])], [dict(tiny, accounts=['own-server'])]])

    def test_an_owner_that_cannot_check_never_falls_back_to_this_process(self):
        local, _ = self.order_of_two()
        started = self.root / 'client-started'
        (self.root / 'bin/claude').write_text(f'#!/bin/sh\necho called >> "{started}"\nexit 1\n')
        sent, port = self.running_server(ready=503)
        local.asked.clear()
        # A running workspace advertises one port. Its readiness can fail
        # there, and a caller can also have selected another port.
        for selected in (port, local.address.rpartition(':')[2]):
            for setup in (False, True):
                with self.subTest(port=selected, setup=setup):
                    if setup:
                        ended = self.masc_setup(selected)
                    else:
                        ended = subprocess.run(
                            [str(MASC), 'models', 'check-default', '--base-path', str(self.base), '--port', selected],
                            env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
                    self.assertEqual(ended.returncode, 1, ended.stdout + ended.stderr)
                    self.assertNotIn('choose another connection', ended.stderr)
                    self.assertFalse(started.exists(), ended.stdout + ended.stderr)
                    self.assertEqual(local.asked, [])
                    self.assertEqual(sent, [])
                    reason = 'masc restart' if setup else 'starting'
                    self.assertIn(reason if selected == port else f'--port {port}', ended.stderr)

    def test_check_default_cannot_claim_an_unconfirmed_reply_or_ask_the_next_account(self):
        # Two configured calls. A refusal can move to the next. An unreadable
        # receipt cannot, even when one event in it looks like a success.
        self.order_of_two()
        revision = self.found()['revision']
        answer = dict(step=0, account='claude-code', answered=True, usable=True, model=None, seconds=1)

        def response(fault):
            def send(request):
                row = dict(answer, check_id=request['check_id'], source_revision=request['expected_revision'])
                if fault == 'duplicate':
                    return [row, row]
                if fault == 'legacy':
                    return [answer]
                if fault == 'bare flag':
                    return [dict(step=0, usable=True, check_id=request['check_id'], source_revision=revision)]
                if fault == 'status':
                    return f'event: step\ndata: {json.dumps(row)}\n\n', 'text/event-stream', 202
                if fault == 'media':
                    return f'event: step\ndata: {json.dumps(row)}\n\n', 'application/json', 200
                if fault == 'event':
                    return f'event: error\ndata: {json.dumps(row)}\n\n', 'text/event-stream', 200
                if fault == 'repeated key':
                    data = '{"usable":true,' + json.dumps(row)[1:]
                    return f'event: step\ndata: {data}\n\n', 'text/event-stream', 200
                if fault == 'wrong account':
                    return [dict(row, account='own-server')]
                if fault == 'wrong file':
                    return [dict(row, source_revision='b' * 64)]
                if fault == 'wrong request':
                    return [dict(row, check_id='019ae144-abc1-7012-9012-abcdef987654')]
                if fault == 'contradiction':
                    return [dict(row, code='invalid_credential')]
                if fault == 'duration':
                    return [dict(row, seconds=-1)]
                if fault == 'denied':
                    return [dict(step=0, account='claude-code', answered=False, usable=True,
                                 code='key_refused', message='not usable', detail=None,
                                 check_id=request['check_id'], source_revision=revision)]
                return [row]
            return send

        cases = ['bare flag', 'wrong account', 'wrong file', 'wrong request', 'duplicate',
                 'contradiction', 'duration', 'denied', 'status', 'media', 'event', 'repeated key',
                 'legacy', 'valid']
        sent, port = self.running_server(*map(response, cases))
        for count, fault in enumerate(cases, 1):
            with self.subTest(fault=fault):
                result = subprocess.run(
                    [str(MASC), 'models', 'check-default', '--base-path', str(self.base), '--port', port],
                    env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
                self.assertEqual(len(sent), count, sent)
                self.assertEqual(sent[-1][1]['expected_revision'], revision)
                self.assertEqual(result.returncode, 0 if fault == 'valid' else 1,
                                 result.stdout + result.stderr)
                self.assertEqual('tool roundtrip verified' in result.stdout, fault == 'valid')

    def test_accounts_are_asked_only_in_a_workspace_somebody_chose(self):
        server, tiny = self.order_of_two()
        started, client = self.root / 'started', self.root / 'bin/claude'
        signed_in = client.rename(self.root / 'signed-in-claude')
        client.write_text(f'#!/bin/sh\necho started >> "{started}"\nexec "{signed_in}" "$@"\n')
        client.chmod(0o700)
        scenario = self.root / 'scenario.json'
        scenario.write_text(json.dumps(dict(system_prompt='Be brief.', prompts=['Hello'])))
        own = f'own-server.{server.MODEL}'
        # Each command, the request it reads, and its exit status when it refuses.
        commands = [
            (['models', 'listed'], dict(account='own-server'), 1),
            (['models', 'check'], dict(steps=[OPUS, tiny]), 1),
            (['models', 'check-default'], None, 1),
            (['runtime-verify', own], None, 2),
            (['runtime-token-sample', '--scenario', str(scenario), '--runtime', own], None, 1)]

        def run(cwd, command, request, *selection):
            server.asked.clear()
            started.unlink(missing_ok=True)
            return subprocess.run(
                [str(MASC), *command, *selection], cwd=cwd, env=self.env,
                input='' if request is None else json.dumps(request),
                capture_output=True, text=True, timeout=120)

        def asks(case, cwd, *selection):
            for command, request, _ in commands:
                with self.subTest(case, command=command):
                    result = run(cwd, command, request, *selection)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertTrue(server.asked or started.exists())

        for command, request, status in commands:
            with self.subTest('only the current directory', command=command):
                result = run(self.base, command, request)
                said = result.stdout + result.stderr
                self.assertEqual(result.returncode, status, said)
                self.assertIn('--base-path', said)
                self.assertIn('--record-only', said)
                self.assertEqual(server.asked, [])
                self.assertFalse(started.exists())
                if command[0] == 'runtime-verify':
                    self.assertEqual(json.loads(result.stdout)['failure']['code'], 'workspace_not_chosen')
                elif command[1] in ('listed', 'check'):
                    self.assertIn('--base-path', json.loads(result.stdout)['error'])
        asks('--base-path', self.base, '--base-path', '.')
        record = self.root / 'config/masc/default-base-path'
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f'{self.base}\n')
        asks('the recorded default, from its own folder', self.base)
        asks('the recorded default, from a folder with no workspace', self.root / 'home')

    def test_setup_without_its_screens_asks_accounts_only_in_a_workspace_somebody_chose(self):
        server, _ = self.order_of_two()
        started, client = self.root / 'started', self.root / 'bin/claude'
        signed_in = client.rename(self.root / 'signed-in-claude')
        client.write_text(f'#!/bin/sh\necho started >> "{started}"\nexec "{signed_in}" "$@"\n')
        client.chmod(0o700)
        # Its port is taken, so setup ends before it starts a server.
        port = server.address.rpartition(':')[2]

        def setup(cwd, *options):
            server.asked.clear()
            started.unlink(missing_ok=True)
            return subprocess.run(
                [str(MASC), 'setup', '--port', port, *options], cwd=cwd, env=self.env,
                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)

        def files():
            return {path: path.read_bytes() for path in self.base.rglob('*') if path.is_file()}

        before = files()
        for options in (['--no-browser'], ['--connect', 'claude-code']):
            with self.subTest('only the current directory', options=options):
                refused = setup(self.base, *options)
                self.assertEqual(refused.returncode, 1, refused.stdout + refused.stderr)
                self.assertIn('--base-path', refused.stderr)
                self.assertIn('--record-only', refused.stderr)
                self.assertEqual(server.asked, [])
                self.assertFalse(started.exists())
                self.assertEqual(files(), before)

        def asks(case, cwd, *options):
            with self.subTest(case):
                ended = setup(cwd, '--no-browser', *options)
                self.assertTrue(started.exists(), ended.stdout + ended.stderr)
                self.assertNotEqual(ended.returncode, NOBODY_CAN_WORK, ended.stdout + ended.stderr)

        asks('--base-path', self.base, '--base-path', '.')
        with self.subTest('a first install without a terminal'):
            new = self.root / 'new'
            ended = setup(self.root / 'home', '--no-browser', '--base-path', str(new))
            self.assertEqual(ended.returncode, NOBODY_CAN_WORK, ended.stdout + ended.stderr)
            self.assertTrue((new / '.masc/config/runtime.toml').is_file())
        record = self.root / 'config/masc/default-base-path'
        self.assertFalse(record.exists())
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f'{self.base}\n')
        asks('the recorded default, from its own folder', self.base)
        asks('the recorded default, from a folder with no workspace', self.root / 'home')

    def test_the_probes_ask_accounts_only_in_a_workspace_somebody_chose(self):
        server, _ = self.order_of_two()
        started, client = self.root / 'started', self.root / 'bin/claude'
        signed_in = client.rename(self.root / 'signed-in-claude')
        client.write_text(f'#!/bin/sh\necho started >> "{started}"\nexec "{signed_in}" "$@"\n')
        client.chmod(0o700)

        def run(cwd, program, *options):
            server.asked.clear()
            started.unlink(missing_ok=True)
            return subprocess.run([str(program), *options], cwd=cwd, env=self.env,
                                  stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)

        def files():
            return {path: path.read_bytes() for path in self.base.rglob('*') if path.is_file()}

        before = files()
        for program, options, status in (
                (CAPABILITY_PROBE, ['--tool', 'Read'], 1),
                (LANE_PROBE, ['--lane', 'hitl', '--runtime', 'any'], 2)):
            with self.subTest('only the current directory', program=program.name):
                refused = run(self.base, program, *options)
                self.assertEqual(refused.returncode, status, refused.stdout + refused.stderr)
                self.assertIn('--base-path', refused.stderr)
                self.assertIn('--record-only', refused.stderr)
                self.assertEqual(files(), before)

        # What calls no model still reads the workspace of the current directory.
        listed = run(self.base, CAPABILITY_PROBE, '--list-runtimes')
        self.assertEqual(listed.returncode, 0, listed.stdout + listed.stderr)
        runtimes = [line.split('\t')[0] for line in listed.stdout.splitlines() if '\t' in line]
        [own] = [runtime for runtime in runtimes if runtime.startswith('own-server.')]
        claude = next(runtime for runtime in runtimes if runtime.startswith('claude-code.'))
        tools = run(self.base, CAPABILITY_PROBE, '--list-tools')
        self.assertIn('Read', tools.stdout.splitlines())
        self.assertEqual((server.asked, started.exists()), ([], False))

        def asks(case, cwd, *selection):
            with self.subTest(case):
                probed = run(cwd, CAPABILITY_PROBE, '--tool', 'Read', '--runtime', own, *selection)
                self.assertEqual(probed.returncode, 0, probed.stdout + probed.stderr)
                self.assertTrue(server.asked, probed.stdout + probed.stderr)
                probed = run(cwd, LANE_PROBE, '--lane', 'hitl', '--runtime', claude, '--trials', '1',
                             *selection)
                self.assertEqual(probed.returncode, 0, probed.stdout + probed.stderr)
                self.assertTrue(started.exists(), probed.stdout + probed.stderr)

        asks('--base-path', self.base, '--base-path', '.')
        record = self.root / 'config/masc/default-base-path'
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f'{self.base}\n')
        asks('the recorded default, from its own folder', self.base)
        asks('the recorded default, from a folder with no workspace', self.root / 'home')


if __name__ == '__main__':
    unittest.main()
