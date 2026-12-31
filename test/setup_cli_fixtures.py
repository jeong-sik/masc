"""Clients and servers that the setup tests share."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shlex
import sys
import threading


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
    is given and repeats what the tool said, as a check wants. `asked` holds
    the path of each request."""

    MODEL = 'tiny'
    WINDOW = 32768

    def __init__(self):
        self.asked = asked = []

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
                asked.append(self.path)
                if self.path == '/v1/models':
                    self.answer(200, dict(data=[dict(
                        id=ModelServer.MODEL, context_length=ModelServer.WINDOW,
                        supported_parameters=['tools'])]))
                else:
                    self.answer(404, {})

            def do_POST(self):
                asked.append(self.path)
                request = json.loads(self.rfile.read(int(self.headers['content-length'])))
                if self.path != '/v1/chat/completions':
                    self.answer(404, {})
                    return
                results = [row for row in request['messages'] if row['role'] == 'tool']
                if results:
                    reason, said = 'stop', dict(content=results[0]['content'])
                elif not request.get('tools'):
                    reason, said = 'stop', dict(content='Hello.')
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
