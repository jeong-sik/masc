"""Shared runtime.toml fixtures, clients and servers for setup tests."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shlex
import sys
import threading

# Claude Code rejects a declared window under its autocompact floor
# (runtime_claude_code.ml: autocompact_window_floor_tokens = 100_000), so a
# claude-code fixture declares at least the floor. The floor is restated here
# on purpose: when the OCaml constant moves, these fixtures and the
# window-floor assertions in both test files change in the same commit. The
# floor rejection itself is pinned OCaml-side by
# test/test_runtime_claude_code_config.ml (#54355); these fixtures only keep
# the declared windows above that floor.
CLAUDE_CODE_WINDOW_FLOOR = 100000

# A protocol without a floor keeps the window the fixtures always declared.
PROBE_FALLBACK_WINDOW = 32768


def probe_fixture_toml(protocol, command, account_home):
    # codex-app-server keeps its 32768 window: that protocol has no floor.
    window = CLAUDE_CODE_WINDOW_FLOOR if protocol == 'claude-code' else PROBE_FALLBACK_WINDOW
    return (
        '[runtime]\ndefault = "probe_fixture.probe_fixture"\n'
        '[providers.probe_fixture]\n'
        'display-name = "Probe fixture"\n'
        f'protocol = {json.dumps(protocol)}\n'
        f'command = {json.dumps(str(command))}\n'
        f'account-home = {json.dumps(str(account_home))}\n'
        '[models.probe_fixture]\napi-name = "fixture-model"\n'
        f'max-context = {window}\ntools-support = true\nstreaming = true\n'
        '[probe_fixture.probe_fixture]\n')


def official_fixture_toml(command, account_home):
    return (
        '[runtime]\ndefault = "official_fixture.official_fixture"\n'
        '[providers.official_fixture]\n'
        'display-name = "Official fixture"\n'
        'protocol = "claude-code"\n'
        f'command = {json.dumps(str(command))}\n'
        f'account-home = {json.dumps(str(account_home))}\n'
        '[models.official_fixture]\napi-name = "fixture-model"\n'
        f'max-context = {CLAUDE_CODE_WINDOW_FLOOR}\ntools-support = true\nstreaming = true\n'
        '[official_fixture.official_fixture]\n')


def signed_in_client(program, home):
    """Puts a client named `program` that is signed in as me@example.com, and
    that finishes a check, on a computer whose home is `home`."""
    program.parent.mkdir(parents=True, exist_ok=True)
    client = Path(__file__).resolve().parent / 'fixtures/official_client.py'
    program.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} {shlex.quote(str(client))} "$@"\n')
    program.chmod(0o700)
    if program.name == 'claude':
        account = dict(emailAddress='me@example.com', accountUuid='me', organizationUuid='team')
        (home / '.claude.json').write_text(json.dumps(dict(oauthAccount=account)))
    else:
        assert program.name == 'codex', program
        claims = {'email': 'me@example.com',
                  'https://api.openai.com/auth': dict(chatgpt_account_id='team',
                                                      chatgpt_user_id='me')}
        body = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=')
        (home / '.codex').mkdir(mode=0o700)
        (home / '.codex/auth.json').write_text(json.dumps(dict(tokens=dict(
            id_token=f'e30.{body}.sig', access_token='not-a-real-token'))))


class ModelServer:
    """A server of the operator's own with one model, which calls the tool it
    is given and repeats what the tool said, as a check wants."""

    MODEL = 'tiny'
    WINDOW = 32768

    def __init__(self):
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def answer(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header('content-type', 'application/json')
                self.send_header('content-length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                if self.path == '/v1/models':
                    self.answer(200, dict(data=[dict(
                        id=ModelServer.MODEL, context_length=ModelServer.WINDOW,
                        supported_parameters=['tools'])]))
                else:
                    self.answer(404, {})

            def do_POST(self):
                request = json.loads(self.rfile.read(int(self.headers['content-length'])))
                if self.path != '/v1/chat/completions':
                    self.answer(404, {})
                    return
                results = [row for row in request['messages'] if row['role'] == 'tool']
                if results:
                    reason, said = 'stop', dict(content=results[0]['content'])
                else:
                    call = dict(name=request['tools'][0]['function']['name'], arguments='{}')
                    reason, said = 'tool_calls', dict(content=None, tool_calls=[
                        dict(id='call_1', type='function', function=call)])
                self.answer(200, dict(
                    id='1', object='chat.completion', model=request['model'],
                    choices=[dict(index=0, finish_reason=reason,
                                  message=dict(role='assistant', **said))],
                    usage=dict(prompt_tokens=15, completion_tokens=10, total_tokens=25)))

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.address = f'http://127.0.0.1:{self.server.server_address[1]}'
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()
