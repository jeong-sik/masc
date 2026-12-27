#!/usr/bin/env python3
"""Installed MASC -> fixture model -> actual sandbox tools -> canonical checkpoint.

Uses a prepared image or a disposable Linux SSH endpoint. The scripted model
checks tool routing and persistence. Evidence survives in --output-dir.
"""
import argparse
from contextlib import suppress
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path, PurePosixPath
from select import select
import signal
import socket
import shutil
import subprocess
import tempfile
import threading
import time
import tomllib
import urllib.error
import urllib.request
import uuid
from types import SimpleNamespace
from typing import NamedTuple

# The server reads the SSH endpoint disk reserve from this runtime.toml key
# only, so a run sets it in the isolated workspace's file.
SSH_DISK_RESERVE_KEY = 'sandbox.ssh_preflight_disk_free_min_kib'


class SmokeError(RuntimeError):
    pass


class RejectRedirects(urllib.request.HTTPRedirectHandler):
    """Keep operator credentials on the requested route."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GuestIdentity(NamedTuple):
    boot_id: str
    challenge_file: str
    challenge: str


def ledger_execution_evidence(base, keeper, tool_use_id):
    """One Execute call's audit fields from the tool-call ledger.

    Shell receipts are recorded there for every call; the ToolResult the model
    reads carries them only when they are unusual (masc#39035). The row is
    committed before the result reaches the model.
    """
    found = []
    for path in sorted((base / '.masc/tool_calls').rglob('*.jsonl')):
        for line in path.read_text().splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            if (row.get('keeper') == keeper and row.get('tool_use_id') == tool_use_id
                    and isinstance(row.get('execution_evidence'), dict)):
                found.append(row['execution_evidence'])
    if len(found) != 1:
        raise SmokeError(f'expected one ledger execution_evidence for {tool_use_id}, found {len(found)}')
    return found[0]


def objects(value):
    """Decode structured envelopes and stdout JSON without substring verdicts."""
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from objects(child)
    elif isinstance(value, list):
        for child in value:
            yield from objects(child)
    elif isinstance(value, str):
        for line in value.splitlines():
            try:
                decoded = json.loads(line)
            except (ValueError, TypeError):
                continue
            if isinstance(decoded, (dict, list)):
                yield from objects(decoded)


def proof_from(value, marker):
    return next((obj for obj in objects(value)
                 if obj.get('marker') == marker and isinstance(obj.get('cwd'), str)
                 and isinstance(obj.get('hostname'), str) and type(obj.get('uid')) is int), None)


class NoteRead:
    """The scheduled model may use the two identities only if it actually saw them."""

    def __init__(self, row, message, note, other):
        self.name = 'masc_schedule_notes_list'
        self.call_id = 'scheduled-notes-read'
        self.args = dict(schedule_id=row['schedule_id'], expected_schedule_instance_id=row['schedule_instance_id'])
        self.prompt = message
        self.note = note
        self.other = other
        self.discovery = False
        self.issued = False
        self.done = None

    def reply(self, model, incoming):
        messages = incoming.get('messages', [])
        text = json.dumps(messages, ensure_ascii=False)
        results = [m.get('content') for m in messages
                   if m.get('role') == 'tool' and m.get('tool_call_id') == self.call_id]
        if self.other in text:
            raise SmokeError('a note on the other schedule reached this turn')
        if results:
            if not self.issued or len(results) != 1:
                raise SmokeError('unexpected result lineage for schedule notes')
            pages = [o for o in objects(results[0]) if isinstance(o.get('notes'), list)]
            valid = any(o.get('schedule_id') == self.args['schedule_id'] and o.get('total_count') == 1
                        and len(o['notes']) == 1 and o['notes'][0].get('body') == self.note
                        and o['notes'][0].get('schedule_id') == self.args['schedule_id'] for o in pages)
            if not valid:
                print('NOTE_PROOF result=' + json.dumps(dict(pages=len(pages), marker=self.note in text,
                    kinds=[o['error_kind'] for o in objects(results[0]) if 'error_kind' in o])), flush=True)
                raise SmokeError('the real Keeper result did not contain the note on its own schedule')
            self.done = dict(wake_ids=2, note_in_wake=False, via_search=self.discovery, notes_in_result=1,
                             other_in_result=False, tool=self.name, request_to_result=True)
            return model.completion({'role': 'assistant', 'content': 'SCHEDULE_NOTE_ACK_' + self.note}, 'stop')
        if self.note in text:
            raise SmokeError('schedule note was visible before the notes tool returned')
        identifiers = sum(x in text for x in self.args.values())
        if self.prompt not in text or identifiers != 2:
            print('NOTE_PROOF unexpected_input=' + json.dumps(dict(prompt=self.prompt in text,
                  identities=identifiers, tools=len(incoming.get('tools', [])))), flush=True)
            raise SmokeError('scheduled model request lacked the wake or either exact identity')
        if self.issued:
            raise SmokeError('no matching ToolResult in the next request')
        offered = {tool.get('function', {}).get('name') for tool in incoming.get('tools', [])}
        if self.name in offered:
            name, args, call_id = self.name, self.args, self.call_id
            self.issued = True
        elif not self.discovery and 'keeper_tool_search' in offered:
            self.discovery = True
            name, args, call_id = 'keeper_tool_search', {'names': [self.name]}, 'discover-notes'
        else:
            raise SmokeError('no schedule notes tool after discovery')
        print('NOTE_PROOF call=' + name + ' prompt=present wake_ids=2 note_in_wake=false', flush=True)
        return model.completion({'role': 'assistant', 'content': None, 'tool_calls': [
            {'id': call_id, 'type': 'function',
             'function': {'name': name, 'arguments': json.dumps(args)}}]}, 'tool_calls')


def check_scheduled_notes(url, credential, keeper, model, server, driver):
    from lib.mcp_http_wire import response_for

    def write(name, body):
        print('NOTE_PROOF operator=' + name, flush=True)
        result = json.loads(request(url + '/api/v1/tools/' + name, credential, body))
        if result.get('ok') is not True:
            raise SmokeError('schedule operator write rejected: ' + name)
        return result['data']

    def identity(row):
        return {'schedule_id': row['schedule_id'], 'expected_schedule_instance_id': row['schedule_instance_id']}

    def append(row, note):
        name = 'masc_schedule_note_add'
        protocol = '2026-07-28'
        uid = str(uuid.uuid4())
        args = {**identity(row), 'body': note}
        packet = dict(jsonrpc='2.0', id=uid, method='tools/call',
                      params={'name': name, 'arguments': args, '_meta': {
                          'io.modelcontextprotocol/protocolVersion': protocol,
                          'io.modelcontextprotocol/clientCapabilities': {}}})
        headers = {**credential, 'Content-Type': 'application/json', 'Accept': 'application/json, text/event-stream',
                   'Mcp-Protocol-Version': protocol, 'Mcp-Method': 'tools/call', 'Mcp-Name': name}
        call = urllib.request.Request(url + '/mcp', data=json.dumps(packet).encode(), headers=headers)
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), RejectRedirects())
        with opener.open(call, timeout=10) as response:
            answer = response_for(response, response.headers.items(), uid)
        result = answer.get('result', {})
        if result.get('isError') or not any(o.get('note_count') == 1 and
                o.get('note', {}).get('body') == note and o['note'].get('schedule_id') == row['schedule_id']
                for o in objects(result.get('content'))):
            raise SmokeError('MCP did not confirm the exact note and target')
        print('NOTE_PROOF append=confirmed', flush=True)

    other, wanted = 'other-' + uuid.uuid4().hex, '오늘 점검할 문서 ' + uuid.uuid4().hex
    second = write('masc_schedule_create', dict(keeper_name=keeper, due_in_sec=3600,
                   message='Isolated cancellation control', recurrence_kind='one_shot'))
    append(second, other)
    try:
        write('masc_schedule_cancel', identity(second))
    except urllib.error.HTTPError as rejected:
        print('NOTE_PROOF missing_reason_status=' + str(rejected.code), flush=True)
        if rejected.code != 400 or json.loads(rejected.read()).get('ok') is not False:
            raise SmokeError('unexpected rejection for missing cancellation reason')
    else:
        raise SmokeError('cancelled the control without a reason')
    cancelled = write('masc_schedule_cancel', {**identity(second), 'reason': 'Finish the control case'})
    if cancelled['schedule']['schedule_id'] != second['schedule_id'] or cancelled['status'] != 'ok':
        raise SmokeError('wrong cancellation target')
    print('NOTE_PROOF with_reason=cancelled', flush=True)
    instruction = ('Read the note on this schedule by calling masc_schedule_notes_list with the '
                   'schedule_id and expected_schedule_instance_id from this wake. Report the note.')
    row = write('masc_schedule_create', dict(keeper_name=keeper, due_in_sec=60, urgency='immediate',
                message=instruction, delivery='queue', recurrence_kind='one_shot'))
    if row['schedule_id'] == second['schedule_id']:
        raise SmokeError('control id reused')
    probe = NoteRead(row, instruction, wanted, other)
    with model.lock:
        model.scheduled_read = probe
    addressed = dict(target=identity(row), control=identity(second), wanted=wanted, other=other)
    output, _ = driver.communicate(json.dumps(addressed) + '\n', timeout=120)
    if driver.returncode or output.strip() != 'reloaded and isolated':
        raise SmokeError('the browser did not verify the written note and the control')

    def observed(remaining):
        if model.error:
            raise SmokeError(model.error)
        return probe.done

    proof = wait_until('scheduled invocation and its ToolResult', observed, server, timeout=140)
    print('NOTE_PROOF ' + json.dumps(proof, sort_keys=True), flush=True)
    return proof


class ModelFixture:
    def __init__(self, marker, output):
        self.marker, self.output = marker, output
        self.requests = []
        self.tool_name = None
        self.search_requested = False
        self.proof = None
        self.error = None
        self.lock = threading.Lock()
        self.call_id = 'first-turn-proof-call'
        self.final = 'FIRST_KEEPER_TURN_COMPLETED_' + marker
        self.filename = 'first-turn-proof.json'
        self.scheduled_read = None

    def reply(self, request):
        with self.lock:
            if self.scheduled_read is not None:
                return self.scheduled_read.reply(self, request)
            self.record(request)
            messages = request.get('messages', [])
            results = [m for m in messages if m.get('role') == 'tool'
                       and m.get('tool_call_id') == self.call_id]
            if results:
                self.proof = proof_from(results[-1].get('content'), self.marker)
                if self.proof is None:
                    raise SmokeError('Execute returned no structured Docker proof: ' + str(results[-1]))
                message = {'role': 'assistant', 'content': self.final}
                finish = 'stop'
            else:
                if len(self.requests) != (2 if self.search_requested else 1):
                    raise SmokeError('model re-requested without the expected ToolResult')
                offered = {t.get('function', {}).get('name') for t in request.get('tools', [])}
                self.tool_name = next((name for name in ('Execute', 'tool_execute') if name in offered), None)
                if self.tool_name is None:
                    if self.search_requested or 'keeper_tool_search' not in offered:
                        raise SmokeError('installed Keeper offered no Execute tool')
                    self.search_requested = True
                    return {'id': 'fixture-discovery', 'object': 'chat.completion',
                            'model': 'deepseek-v4.1-flash', 'choices': [{'index': 0,
                            'message': {'role': 'assistant', 'content': None, 'tool_calls': [{
                                'id': 'first-turn-discovery', 'type': 'function', 'function': {
                                    'name': 'keeper_tool_search',
                                    'arguments': json.dumps({'names': ['Execute']})}}]},
                            'finish_reason': 'tool_calls'}],
                            'usage': {'prompt_tokens': 1, 'completion_tokens': 1, 'total_tokens': 2}}
                code = ('import json,os,socket; from pathlib import Path; '
                        'p={"marker":' + repr(self.marker) + ',"cwd":os.getcwd(),'
                        '"hostname":socket.gethostname(),"uid":os.getuid()}; '
                        's=json.dumps(p,sort_keys=True); Path(' + repr(self.filename)
                        + ').write_text(s+"\\n"); print(s)')
                args = {'argv': ['python3', '-c', code]}
                message = {'role': 'assistant', 'content': None, 'tool_calls': [{
                    'id': self.call_id, 'type': 'function', 'function': {
                        'name': self.tool_name, 'arguments': json.dumps(args)}}]}
                finish = 'tool_calls'
            return self.completion(message, finish)

    def record(self, request):
        self.requests.append(request)
        (self.output / 'model-requests.json').write_text(json.dumps(self.requests, indent=2))
        if request.get('model') != 'deepseek-v4.1-flash':
            raise SmokeError('unexpected auxiliary model request: ' + str(request.get('model')))

    def completion(self, message, finish):
        return {'id': 'fixture-' + str(len(self.requests)), 'object': 'chat.completion',
                'model': 'deepseek-v4.1-flash', 'choices': [{'index': 0, 'message': message,
                'finish_reason': finish}], 'usage': {'prompt_tokens': 1, 'completion_tokens': 1,
                                                    'total_tokens': 2}}

    def serve(self):
        fixture = self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_POST(self):
                try:
                    request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                    response = fixture.reply(request)
                    status = 200
                except (SmokeError, ValueError, KeyError) as error:
                    fixture.error = str(error)
                    response, status = {'error': {'message': str(error)}}, 500
                content_type = 'application/json'
                if status == 200 and request.get('stream'):
                    choice = response['choices'][0]
                    delta = choice['message'].copy()
                    if 'tool_calls' in delta:
                        delta['tool_calls'] = [dict(call, index=index)
                                               for index, call in enumerate(delta['tool_calls'])]
                    chunks = [dict(id=response['id'], object='chat.completion.chunk',
                                   model=response['model'], choices=[dict(index=0, delta=delta,
                                                                         finish_reason=None)]),
                              dict(id=response['id'], object='chat.completion.chunk',
                                   model=response['model'], choices=[dict(index=0, delta={},
                                       finish_reason=choice['finish_reason'])], usage=response['usage'])]
                    data = (''.join('data: ' + json.dumps(chunk) + '\n\n' for chunk in chunks)
                            + 'data: [DONE]\n\n').encode()
                    content_type = 'text/event-stream'
                else:
                    data = json.dumps(response).encode()
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return server


class RemoteWorkspaceFixture(ModelFixture):
    """Exercise the same Keeper work tree using both files and shell tools."""

    def __init__(self, marker, output):
        super().__init__(marker, output)
        self.filename = 'keeper-workspace-proof.py'
        self.original = (
            'import json, os, socket, sys\n'
            'from pathlib import Path\n'
            'state = "written"\n'
            'assert state == sys.argv[1]\n'
            f'print(json.dumps(dict(marker={marker!r}, cwd=os.getcwd(),'
            ' hostname=socket.gethostname(), uid=os.getuid(), state=state,'
            ' boot_id=Path("/proc/sys/kernel/random/boot_id").read_text().strip())))\n'
        )
        self.edited = self.original.replace('state = "written"', 'state = "edited"', 1)

    def begin_turn(self, turn):
        self.final = f'WORKSPACE_{turn.upper()}_COMPLETE_{self.marker}'
        self.call_id = f'workspace-{turn}-execute'
        self.tool_name = 'Execute'
        self.proof = None
        self.discovery_calls = set()
        read = {'file_path': self.filename}
        execute = {'argv': ['python3', self.filename, 'edited'], 'intent': 'request_effect'}
        self.steps = [
            ('Write', {**read, 'content': self.original}, {'bytes_written': len(self.original)}),
            ('Read', read, {'content': self.original}),
            ('Edit', {**read, 'old_string': 'state = "written"',
                      'new_string': 'state = "edited"'}, {'changed': True, 'occurrences': 1}),
        ] if turn == 'write' else [('Read', read, {'content': self.edited})]
        self.steps.append(('Execute', execute, None))
        self.turn = turn

    def checkpoint_evidence(self):
        return SimpleNamespace(call_id=self.call_id, tool_name=self.tool_name,
                               marker=self.marker, proof=self.proof, final=self.final)

    def tool_call(self, call_id, name, args):
        return self.completion({'role': 'assistant', 'content': None, 'tool_calls': [
            {'id': call_id, 'type': 'function',
             'function': {'name': name, 'arguments': json.dumps(args)}}]}, 'tool_calls')

    def reply(self, request):
        with self.lock:
            self.record(request)
            results = {m['tool_call_id']: m.get('content') for m in request.get('messages', [])
                       if m.get('role') == 'tool' and isinstance(m.get('tool_call_id'), str)}
            offered = {t.get('function', {}).get('name') for t in request.get('tools', [])}
            for index, (name, args, expected) in enumerate(self.steps):
                call_id = self.call_id if name == 'Execute' else f'workspace-{self.turn}-{index}'
                if call_id not in results:
                    if name in offered:
                        return self.tool_call(call_id, name, args)
                    if name in self.discovery_calls or 'keeper_tool_search' not in offered:
                        raise SmokeError(f'the Keeper did not offer {name} during {self.turn}')
                    self.discovery_calls.add(name)
                    return self.tool_call(call_id + '-discover', 'keeper_tool_search', {'names': [name]})
                result = results[call_id]
                if expected is None:
                    self.proof = proof_from(result, self.marker)
                    if not self.proof or self.proof.get('state') != 'edited' or not self.proof.get('boot_id'):
                        raise SmokeError(f'Execute did not observe the edited guest file during {self.turn}')
                else:
                    if not any(obj.get('ok') is True and obj.get('via') == 'remote_ssh'
                               and all(obj.get(key) == value for key, value in expected.items())
                               for obj in objects(result)):
                        raise SmokeError(f'{name} did not return the expected SSH workspace evidence')
            return self.completion({'role': 'assistant', 'content': self.final}, 'stop')


def command(argv, env, timeout=90):
    try:
        result = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise SmokeError(f'{argv[:2]} timed out after {timeout}s; stdout={error.stdout!r}; stderr={error.stderr!r}') from error
    if result.returncode:
        raise SmokeError(f'{argv[0]} {argv[1]} exited {result.returncode}: {result.stderr}\n{result.stdout}')
    return result.stdout


def lifecycle_hook(path, keeper, env, cwd, timeout):
    path = Path(path).resolve(strict=True)
    with subprocess.Popen([path, keeper], env=env, cwd=cwd,
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          start_new_session=True) as child:
        try:
            stdout, stderr = child.communicate(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            # A vendor CLI child may still hold the VM state lock after the hook exits.
            with suppress(ProcessLookupError):
                os.killpg(child.pid, signal.SIGKILL)
            if isinstance(error, KeyboardInterrupt):
                raise
            raise SmokeError(f'lifecycle hook {path} timed out after {timeout}s; '
                             f'stdout={error.stdout!r}; stderr={error.stderr!r}') from error
        if child.returncode:
            raise SmokeError(f'lifecycle hook {path} exited {child.returncode}: {stderr}\n{stdout}')
        return stdout


def request(url, credential=None, body=None, timeout=30):
    headers = {'Content-Type': 'application/json', **(credential or {})}
    data = None if body is None else json.dumps(body).encode()
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), RejectRedirects())
    with opener.open(urllib.request.Request(url, data=data, headers=headers), timeout=timeout) as response:
        return response.read()


def masc_metadata(event):
    """masc keeps a frame's threadId and runId in metadata.masc on every kind
    but RUN_STARTED and RUN_FINISHED (RFC-agui-1-0-conformance D2)."""
    metadata = event.get('metadata')
    masc = metadata.get('masc') if isinstance(metadata, dict) else None
    return masc if isinstance(masc, dict) else {}


def require_chat_completion(output, expected_reply, keeper, request_id):
    """A closed HTTP stream can still carry an unsuccessful Keeper run.

    The response opens with RUN_STARTED, whose metadata.masc is the
    acceptance; the turn runs between masc.KEEPER_TURN_STARTED and
    masc.KEEPER_TURN_FINISHED; the run ends with RUN_FINISHED built from the
    operation record (RFC-agui-1-0-conformance D2)."""
    state = 0
    thread_id = 'keeper:' + keeper
    run_id = 'keeper-operation-run-' + request_id

    def in_run(event):
        return (masc_metadata(event).get('threadId') == thread_id
                and masc_metadata(event).get('runId') == run_id)

    def custom(event, name):
        return event.get('type') == 'CUSTOM' and event.get('name') == name and in_run(event)

    for line in output.read_text(encoding='utf-8').splitlines():
        if not line.startswith('data:'):
            continue
        try:
            event = json.loads(line[5:])
        except ValueError as error:
            raise SmokeError('chat stream contains invalid event JSON') from error
        if not isinstance(event, dict):
            raise SmokeError('chat stream contains a non-object event')
        kind = event.get('type')
        if kind == 'RUN_ERROR':
            raise SmokeError('Keeper chat stream reported a failed run')
        if (state == 0 and kind == 'RUN_STARTED' and event.get('threadId') == thread_id
                and event.get('runId') == run_id
                and masc_metadata(event).get('operationId') == request_id):
            state = 1
        elif state == 1 and custom(event, 'masc.KEEPER_TURN_STARTED'):
            state = 2
        elif (state == 2 and custom(event, 'masc.KEEPER_REPLY_DETAILS')
              and isinstance(event.get('value'), dict)
              and event['value'].get('reply') == expected_reply
              and event['value'].get('turn_outcome') == 'visible_reply'):
            state = 3
        elif state == 3 and custom(event, 'masc.KEEPER_TURN_FINISHED'):
            state = 4
        elif (state == 4 and kind == 'RUN_FINISHED' and event.get('threadId') == thread_id
              and event.get('runId') == run_id and event.get('outcome') == {'type': 'success'}):
            state = 5
    if state != 5:
        raise SmokeError('Keeper chat stream has no completed run with the expected reply')


def chat_request(url, credential, body, output, *, expected_reply):
    # SSE heartbeats reset a socket read timeout indefinitely. Bound the
    # acceptance process itself and preserve partial events on failure.
    # curl only skips its default config when --disable is the first argument.
    with output.open('wb') as stream:
        try:
            result = subprocess.run(
                ['curl', '--disable', '--noproxy', '*', '--no-location',
                 '--silent', '--show-error', '--fail-with-body', '--no-buffer',
                 '--config', '-', '--data-binary', json.dumps(body), url],
                input=''.join('header = "' + name + ': ' + value + '"\n'
                              for name, value in {'Content-Type': 'application/json', **credential}.items()).encode(),
                stdout=stream, stderr=subprocess.PIPE, timeout=180)
        except subprocess.TimeoutExpired as error:
            raise SmokeError('first-turn stream exceeded 180s; partial events saved') from error
    if result.returncode:
        raise SmokeError('first-turn stream failed: ' + result.stderr.decode())
    require_chat_completion(output, expected_reply, body['name'], body['request_id'])


def wait_until(description, action, server, timeout=60):
    deadline = time.monotonic() + timeout
    while (remaining := deadline - time.monotonic()) > 0:
        if server.poll() is not None:
            raise SmokeError('MASC exited while waiting for ' + description)
        value = action(remaining)
        if value and time.monotonic() < deadline:
            return value
        time.sleep(min(0.2, max(0, deadline - time.monotonic())))
    raise SmokeError('timed out waiting for ' + description)


def file_sha256(path):
    with Path(path).open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def require_checkpoint_inspector(fixture):
    """Refuse an incompatible pinned binary before running the Keeper workflow."""
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed before capability check')
    command([fixture.checkpoint_binary, 'inspect-checkpoint', '--help'], fixture.checkpoint_env)
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed during capability check')


def pinned_binary_commit(fixture):
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed before commit lookup')
    commit = command([fixture.checkpoint_binary, 'build-commit'], fixture.checkpoint_env).strip()
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed during commit lookup')
    return commit


def checkpoint_evidence_span(messages, fixture):
    """Return the ordered call-to-final span in one decoded checkpoint."""
    if not isinstance(messages, list):
        raise SmokeError('checkpoint inspection has no message list')
    stage, start = 0, None
    for index, message in enumerate(messages):
        if not isinstance(message, dict) or not isinstance(message.get('content'), list):
            raise SmokeError('checkpoint inspection has an invalid message')
        blocks = [block for block in message['content'] if isinstance(block, dict)]
        if stage == 0 and message.get('role') == 'assistant' and any(
                block.get('type') == 'tool_use' and block.get('id') == fixture.call_id
                and block.get('name') == fixture.tool_name for block in blocks):
            stage, start = 1, index
        elif stage == 1 and message.get('role') == 'tool' and any(
                block.get('type') == 'tool_result' and block.get('tool_use_id') == fixture.call_id
                and block.get('is_error') is False
                and proof_from(block.get('text_content', block.get('content')), fixture.marker) == fixture.proof
                for block in blocks):
            stage = 2
        elif stage == 2 and message.get('role') == 'assistant' and any(
                block.get('type') == 'text' and block.get('text') == fixture.final for block in blocks):
            return start, index
    return None


def require_checkpoint_resume(data, initial_trace, initial_evidence, resumed_evidence):
    messages = data['checkpoint']['messages']
    initial = checkpoint_evidence_span(messages, initial_evidence)
    resumed = checkpoint_evidence_span(messages, resumed_evidence)
    if (data['trace_id'] != initial_trace or initial is None or resumed is None
            or initial[1] >= resumed[0]):
        raise SmokeError('resumed checkpoint did not preserve the original turn on the same trace')


def checkpoint_proof(base, fixture, timeout):
    # The same pinned executable that ran the Keeper loads the canonical head
    # with the production checkpoint codec and session lock. Its JSON is a
    # decoded projection; the content digest is not a hash of the head file.
    if fixture.proof is None or not fixture.call_id or not fixture.tool_name:
        raise SmokeError('checkpoint inspection has no original tool proof')
    deadline = time.monotonic() + timeout
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed before inspection')
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise SmokeError('checkpoint inspection exceeded the remaining wait')
    try:
        result = subprocess.run(
            [fixture.checkpoint_binary, 'inspect-checkpoint', '--base-path', str(base),
             '--keeper', fixture.checkpoint_keeper],
            capture_output=True, text=True, timeout=remaining, cwd=base,
            env=fixture.checkpoint_env)
    except subprocess.TimeoutExpired as error:
        raise SmokeError('checkpoint inspection exceeded the remaining wait') from error
    if result.returncode:
        raise SmokeError('checkpoint inspection failed: ' + result.stderr.strip())
    if file_sha256(fixture.checkpoint_binary) != fixture.checkpoint_binary_sha256:
        raise SmokeError('checkpoint inspector binary changed during inspection')
    try:
        data = json.loads(result.stdout)
    except ValueError as error:
        raise SmokeError('checkpoint inspection did not return JSON') from error
    if (not isinstance(data, dict) or data.get('schema') != 'masc.checkpoint-inspection.v1'
            or data.get('keeper') != fixture.checkpoint_keeper):
        raise SmokeError('checkpoint inspection names another keeper or schema')
    if not isinstance(data.get('trace_id'), str) or not data['trace_id']:
        raise SmokeError('checkpoint inspection has no trace identity')
    if data.get('status') == 'not_found':
        return None
    checkpoint, reference, trace = data.get('checkpoint'), data.get('reference'), data.get('trace_id')
    if (data.get('status') != 'available' or not isinstance(checkpoint, dict)
            or not isinstance(reference, dict) or not isinstance(trace, str) or not trace
            or checkpoint.get('session_id') != trace or reference.get('trace_id') != trace
            or type(reference.get('turn_count')) is not int
            or checkpoint.get('turn_count') != reference['turn_count']
            or not isinstance(reference.get('content_sha256'), str)
            or len(reference['content_sha256']) != 64
            or any(c not in '0123456789abcdef' for c in reference['content_sha256'])):
        raise SmokeError('checkpoint inspection has an invalid reference')
    raw_path = data.get('canonical_path')
    if not isinstance(raw_path, str):
        raise SmokeError('checkpoint inspection has no canonical path')
    path = Path(raw_path)
    if (not path.is_absolute() or path.name != trace + '.json'
            or path.parent.name != trace or not path.resolve().is_relative_to(base.resolve())):
        raise SmokeError('checkpoint inspection has an invalid canonical path')
    messages, boundary = checkpoint.get('messages'), data.get('history_boundary')
    if (not isinstance(messages, list) or not isinstance(boundary, dict)
            or type(boundary.get('closed_messages')) is not int
            or type(boundary.get('open_messages')) is not int
            or boundary['closed_messages'] < 0 or boundary['open_messages'] < 0
            or boundary['closed_messages'] + boundary['open_messages'] != len(messages)):
        raise SmokeError('checkpoint inspection has an invalid history boundary')
    span = checkpoint_evidence_span(messages, fixture)
    if span is not None and span[1] < boundary['closed_messages']:
        return path, data
    return None


def stop_server(server):
    if server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=15)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


def require_sandbox_receipts(base, keeper, tool_use_id, *, remote_endpoint=None):
    evidence = ledger_execution_evidence(base, keeper, tool_use_id)
    route = {'via': evidence.get('via'), 'remote_endpoint': evidence.get('remote_endpoint'),
             'tool_use_id': tool_use_id}
    if remote_endpoint is not None and (
            route['via'], route['remote_endpoint']) != ('remote_ssh', remote_endpoint):
        raise SmokeError(f'Execute ledger did not record the declared SSH endpoint {remote_endpoint}')
    shim = evidence.get('shim_execution_evidence') or {}
    receipts = shim.get('receipts', []) if shim.get('status') == 'recorded' else []
    if not any(entry.get('status') == 'observed'
               and entry.get('receipt', {}).get('boundary') == 'sandbox_applied'
               and (remote_endpoint is None or entry.get('receipt', {}).get('mode') == 'effect')
               and entry.get('outcome') == {'exit': 0, 'signal': None, 'timed_out': False, 'shim_error': False}
               for entry in receipts):
        raise SmokeError('Execute has no successful shim sandbox receipt in the ledger')
    return receipts, route


def strict_proof_path(value: str) -> PurePosixPath:
    if not isinstance(value, str) or not value or "\x00" in value:
        raise SmokeError('proof path must be a nonempty path string')
    path = PurePosixPath(value)
    if not path.is_absolute() or any(part in ('.', '..') for part in value.split('/')):
        raise SmokeError('proof path must be absolute without traversal segments')
    return path


class KataPathProjection(NamedTuple):
    host_root: PurePosixPath
    guest_root: PurePosixPath

    def guest_cwd(self, model_cwd: str) -> PurePosixPath:
        try:
            relative = strict_proof_path(model_cwd).relative_to(self.host_root)
        except ValueError as error:
            raise SmokeError('model proof cwd is outside this Keeper playground') from error
        return self.guest_root / relative

    def match_proof(self, raw: dict, model: dict) -> dict:
        if not isinstance(raw, dict) or not isinstance(model, dict):
            raise SmokeError('Kata proofs must be JSON objects')
        cwd = strict_proof_path(raw.get('cwd'))
        if cwd != self.guest_cwd(model.get('cwd')):
            raise SmokeError('guest proof cwd differs from the projected model cwd')
        projected = dict(raw, cwd=str(self.host_root / cwd.relative_to(self.guest_root)))
        if projected != model:
            raise SmokeError('guest volume file differs from actual ToolResult')
        return projected


def kata_path_projection(base: Path, keeper: str, mount_destination: str) -> KataPathProjection:
    # Keeper_remote_path.host_root / keeper_remote_root map only this Keeper's
    # playground namespace. Do not resolve guest paths through the host FS.
    if not keeper or '/' in keeper or keeper in ('.', '..'):
        raise SmokeError('invalid proof Keeper name')
    return KataPathProjection(
        strict_proof_path(str(base)) / '.masc' / 'playground' / keeper,
        strict_proof_path(mount_destination) / keeper)


def kata_proof(args, fixture, base, output, runtime_env, server):
    ids = command(['nerdctl', 'ps', '-aq', '--no-trunc', '--filter',
                   'label=masc.mcp.keeper=' + args.keeper], runtime_env).split()
    if len(ids) != 1:
        raise SmokeError('expected one actual Kata Keeper container')
    rows = json.loads(command(['nerdctl', 'inspect', '--mode', 'native', *ids], runtime_env))
    (output / 'kata-native-inspect.json').write_text(json.dumps(rows, indent=2))
    container = rows[0]
    spec = container['Spec']
# Canonical home of this runtime id: lib/keeper/keeper_microvm_kata_vmm.ml (Keeper_microvm_kata_vmm.default_shim_runtime_id). Keep literals in sync with it.
    if container['Runtime']['Name'] != 'io.containerd.kata.v2':
        raise SmokeError('Keeper container did not use the Kata runtime')
    # nerdctl v2.3.5 labels.Networks is JSON-encoded []string.
    if json.loads(container.get('Labels', {}).get('nerdctl/networks', 'null')) != ['none']:
        raise SmokeError('original Kata guest network is not none')
    if spec.get('hostname') != fixture.proof['hostname']:
        raise SmokeError('ToolResult hostname differs from the actual Kata guest')
    if spec.get('root', {}).get('readonly') is not True:
        raise SmokeError('Kata guest rootfs is not read-only')
    user = spec['process']['user']
    if user['uid'] != os.getuid() or user['uid'] != fixture.proof['uid'] or spec['process'].get('capabilities', {}).get('effective'):
        raise SmokeError('guest UID or capability boundary differs from the actual tool')
    mounts = spec['mounts']
    work_mount = next((mount for mount in mounts if mount['destination'] == '/masc-work'), None)
    shim_mount = next((mount for mount in mounts if mount['destination'] == '/opt/masc-exec-shim'), None)
    if not work_mount or not shim_mount:
        raise SmokeError('Kata work volume or release shim mount is absent')
    if 'ro' not in shim_mount.get('options', []) or 'rw' in shim_mount.get('options', []):
        raise SmokeError('guest release shim mount is not read-only')
    if Path(shim_mount['source']).resolve() != base / '.masc/microvm/shim':
        raise SmokeError('guest did not mount this workspace release shim')
    receipts, _ = require_sandbox_receipts(base, args.keeper, fixture.call_id)
    (output / 'shim-execution-receipts.json').write_text(json.dumps(receipts, indent=2))
    projection = kata_path_projection(base, args.keeper, work_mount['destination'])
    proof_path = str(projection.guest_cwd(fixture.proof['cwd']) / fixture.filename)
    identity = f"{user['uid']}:{user['gid']}"
    raw_proof = command(['nerdctl', 'exec', '--user', identity, ids[0],
                         'cat', proof_path], runtime_env)
    (output / 'tool-proof.json').write_text(raw_proof)
    (output / 'tool-proof-model-projected.json').write_text(json.dumps(fixture.proof) + '\n')
    proof = json.loads(raw_proof)
    projection.match_proof(proof, fixture.proof)
    expected_volume = 'masc-keeper-work-' + args.keeper
    volumes = json.loads(command(['nerdctl', 'volume', 'inspect', expected_volume], runtime_env))
    matching = [volume for volume in volumes
                if volume.get('Name') == expected_volume
                and Path(volume['Mountpoint']).resolve() == Path(work_mount['source']).resolve()]
    if len(matching) != 1:
        raise SmokeError('Kata work mount is not an identified managed named volume')
    volume = matching[0]['Name']
    (output / 'work-volume.json').write_text(json.dumps(matching[0], indent=2))
    checkpoint, data = wait_until('canonical final Kata checkpoint',
                                 lambda remaining: checkpoint_proof(base, fixture, remaining), server)
    # Stop the MASC owner before independently recreating a guest over its
    # persisted volume. This is a persistence probe, not a second model turn.
    stop_server(server)
    remaining = command(['nerdctl', 'ps', '-aq', '--no-trunc', '--filter',
                         'label=masc.mcp.keeper=' + args.keeper], runtime_env).split()
    if remaining:
        command(['nerdctl', 'rm', '-f', *remaining], runtime_env)
    reread = command(['nerdctl', 'run', '--rm', '--name', args.keeper + '-persistence',
        '--label', 'masc.mcp.keeper=' + args.keeper, '--runtime', 'io.containerd.kata.v2',
        '--pull', 'never', '--network', 'none', '--read-only', '--cap-drop', 'ALL', '--tmpfs', '/tmp',
        '--user', identity, '-v', volume + ':/masc-work', args.image, 'cat', proof_path], runtime_env)
    if reread != raw_proof:
        raise SmokeError('proof bytes did not survive Kata guest recreation')
    (output / 'volume-recreated-proof.json').write_text(reread)
    return ids[0], checkpoint, data


def load_ssh_endpoint(path):
    text = Path(path).read_text()
    config = tomllib.loads(text)
    node = config
    for key in ('exec', 'ssh', 'endpoints'):
        if not isinstance(node, dict) or set(node) != {key}:
            raise SmokeError('SSH config must contain one endpoint table and its fields')
        node = node[key]
    if not isinstance(node, dict) or len(node) != 1:
        raise SmokeError('SSH config must contain one endpoint table and its fields')
    name, endpoint = next(iter(node.items()))
    if not isinstance(endpoint, dict):
        raise SmokeError('SSH config requires an endpoint table')
    for key in ('identity_file', 'known_hosts_file'):
        value = endpoint.get(key)
        if not isinstance(value, str) or not Path(value).is_absolute() or not Path(value).is_file():
            raise SmokeError(f'the SSH fixture needs an existing absolute {key}')
    return text, name, endpoint


def prove_remote_workspace(args, fixture, base, output, server, url, credential, endpoint_name, endpoint):
    keeper = args.keeper
    guest_root = strict_proof_path(endpoint['remote_root']) / keeper
    host_root = strict_proof_path(str(base)) / '.masc' / 'playground' / keeper
    proof_turns = {}
    first_evidence = None
    first_trace = None
    transition_ms = None
    has_transition = args.between_turns is not None
    for turn in ('write', 'resume'):
        fixture.begin_turn(turn)
        start = time.monotonic()
        chat_request(url + '/api/v1/keepers/chat/stream', credential,
            {'name': keeper, 'message': f'Run the SSH workspace {turn} turn.',
             'request_id': f'workspace-{turn}-{fixture.marker}'}, output / f'{turn}-chat-stream.txt',
            expected_reply=fixture.final)
        elapsed_ms = (time.monotonic() - start) * 1000
        if fixture.error:
            raise SmokeError(fixture.error)
        if fixture.proof is None or strict_proof_path(fixture.proof['cwd']) != guest_root:
            raise SmokeError('Execute reported a cwd outside the declared Keeper root')
        if (Path(str(host_root)) / fixture.filename).exists():
            raise SmokeError('a remote workspace write also created the file in the host playground')
        receipts, route = require_sandbox_receipts(
            base, keeper, fixture.call_id, remote_endpoint=endpoint_name)
        _, inspection = wait_until(f'canonical checkpoint after {turn}',
                                   lambda remaining: checkpoint_proof(base, fixture, remaining), server)
        (output / f'{turn}-checkpoint-inspection.json').write_text(json.dumps(inspection, indent=2))
        proof_turns[turn] = {'chat_ms': elapsed_ms, 'guest': fixture.proof, 'execution_route': route,
                             'shim_receipts': receipts, 'checkpoint': inspection['reference']}
        if first_evidence is None:
            first_evidence = fixture.checkpoint_evidence()
            first_trace = inspection['trace_id']
            if has_transition:
                start = time.monotonic()
                lifecycle_output = lifecycle_hook(args.between_turns, keeper, fixture.checkpoint_env,
                                                  base, args.lifecycle_timeout)
                transition_ms = (time.monotonic() - start) * 1000
                (output / 'between-turns.txt').write_text(lifecycle_output)
        else:
            require_checkpoint_resume(inspection, first_trace, first_evidence, fixture.checkpoint_evidence())
            if not has_transition and fixture.proof['boot_id'] != first_evidence.proof['boot_id']:
                raise SmokeError('the guest rebooted between consecutive turns')
    receipt = {'schema': 'masc.ssh_workspace_continuity.v1', 'result': 'PASS',
               'binary_sha256': fixture.checkpoint_binary_sha256,
               'binary_commit': pinned_binary_commit(fixture), 'keeper': keeper,
               'backend': 'remote_ssh', 'trace_id': first_trace,
               'between_turns_ms': transition_ms, 'turns': proof_turns}
    (output / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print(json.dumps(receipt))


def open_first_conversation(driver, base, url, keeper, role, question, final):
    declaration = base / '.masc/config/keepers' / (keeper + '.toml')
    if declaration.exists():
        raise SmokeError('expected a fresh declaration')
    assert driver.stdin is not None and driver.stdout is not None
    driver.stdin.write(json.dumps({'origin': url, 'workspace': str(base), 'keeper': keeper,
                                   'role': role, 'question': question, 'final': final}) + '\n')
    driver.stdin.flush()
    if not select([driver.stdout], [], [], 125)[0]:
        raise SmokeError('did not receive the browser save result')
    line = driver.stdout.readline()
    if not line:
        raise SmokeError('the browser stopped before saving')
    digest = json.loads(line)['digest']
    if digest != file_sha256(declaration):
        raise SmokeError('the dashboard receipt is for a different file')
    settings = tomllib.loads(declaration.read_text())['keeper']
    if settings['instructions'] != role or settings['activation_mode'] != 'on_demand':
        raise SmokeError('role or activation mode did not persist')
    if not (base / '.masc/keepers' / (keeper + '.json')).is_file():
        raise SmokeError('missing initial Keeper snapshot')
    print('CHAT_PROOF file_hash=matched role=saved mode=on_demand initial_snapshot=present', flush=True)
    return digest


def run(args):
    binary = str(Path(args.binary).resolve(strict=True))
    output = Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    marker = uuid.uuid4().hex
    keeper = 'first-turn-' + marker[:12]
    args.keeper = keeper
    ssh = args.backend == 'remote_ssh'
    runtime, profile = {'docker': ('docker', 'docker'), 'nerdctl_kata': ('nerdctl', 'microvm'),
                        'remote_ssh': (None, 'remote_ssh')}[args.backend]
    ssh_config, endpoint_name, ssh_endpoint = (
        load_ssh_endpoint(args.ssh_endpoint_config) if ssh else (None, None, None))
    fixture = RemoteWorkspaceFixture(marker, output) if ssh else ModelFixture(marker, output)
    fixture.checkpoint_binary = binary
    fixture.checkpoint_binary_sha256 = file_sha256(binary)
    fixture.checkpoint_keeper = keeper
    model_server = fixture.serve()
    server = None
    docker_env = os.environ.copy()
    owned = []
    owned_volumes = ['masc-keeper-work-' + keeper] if args.backend == 'nerdctl_kata' else []
    try:
        docker_host = None
        if args.backend == 'docker':
            # Exits nonzero, and so raises, when Docker's store lacks the image.
            command(['docker', 'image', 'inspect', args.image], docker_env)
            docker_host = docker_env.get('DOCKER_HOST')
            if not docker_host:
                contexts = json.loads(command(['docker', 'context', 'inspect'], docker_env))
                docker_host = contexts[0]['Endpoints']['docker']['Host']
        elif args.backend == 'nerdctl_kata':
            if os.getuid() <= 0:
                raise SmokeError('installed Kata acceptance must run as a nonroot host user')
            if not args.guest_shim:
                raise SmokeError('--backend nerdctl_kata requires --guest-shim from the installed release')
            images = json.loads(command(['nerdctl', 'image', 'inspect', '--mode', 'native', args.image], docker_env))
            if not images:
                raise SmokeError('general image was not loaded into the configured nerdctl store')
            (output / 'kata-image-native.json').write_text(json.dumps(images, indent=2))
        # Desktop/Colima share the user's home by default, while macOS's
        # /private/var temporary tree need not be visible to the Docker VM.
        with tempfile.TemporaryDirectory(prefix='masc-first-turn-', dir=Path.home()) as directory:
            # The account store lives under HOME and must not sit inside the
            # base path, so the workspace and HOME are siblings.
            base = Path(directory).resolve() / 'workspace'
            base.mkdir()
            home = Path(directory).resolve() / 'home'
            home.mkdir()
            if ssh:
                (home / '.ssh').mkdir(mode=0o700)
            allowed_env = {'PATH', 'LANG', 'LC_ALL', 'TMPDIR', 'DOCKER_HOST',
                           'DOCKER_CONTEXT', 'DOCKER_CONFIG'}
            env = {k: v for k, v in os.environ.items() if k in allowed_env}
            env.pop('DOCKER_CONTEXT', None)
            env.pop('DOCKER_CONFIG', None)
            if docker_host:
                env['DOCKER_HOST'] = docker_host
            env.update(HOME=str(home), MASC_KEEPER_AUTONOMOUS_ENABLED='true')
            fixture.checkpoint_env = env
            require_checkpoint_inspector(fixture)
            command([binary, 'init', '--base-path', str(base)], env)
            # A Keeper names a catalog image; this host's catalog makes the
            # image under test the build `base` starts from.
            if not ssh:
                (base / '.masc' / 'config' / 'sandbox-image-builds.toml').write_text(
                    f'[images.base.{args.backend}]\nreference = "{args.image}"\n')
            if args.backend == 'nerdctl_kata':
                source = Path(args.guest_shim).resolve(strict=True)
                actual = hashlib.sha256(source.read_bytes()).hexdigest()
                sidecar = source.with_name(source.name + '.sha256')
                expected = sidecar.read_text().split() if sidecar.is_file() else []
                if not expected or expected[0] != actual:
                    raise SmokeError('installed release shim checksum sidecar missing or mismatched')
                target = base / '.masc/microvm/shim'
                target.mkdir(parents=True)
                shutil.copy2(source, target / 'masc-exec-shim')
                (target / 'masc-exec-shim').chmod(0o755)
                (target / 'masc-exec-shim.sha256').write_text(actual + '  masc-exec-shim\n')
            config = base / '.masc/config'
            # Reuse the checked release startup contracts, including mandatory
            # exact-output lanes; only endpoint and transport streaming differ.
            fixtures = Path(__file__).resolve().parent / 'fixtures/release-evidence'
            model_endpoint = f'http://127.0.0.1:{model_server.server_port}/v1'
            content = (fixtures / 'runtime.toml').read_text()
            if 'http://127.0.0.1:9/v1' not in content:
                raise SmokeError('release runtime fixture endpoint contract changed')
            content = content.replace('http://127.0.0.1:9/v1', model_endpoint)
            content = content.replace('streaming = true', 'streaming = false')
            (config / 'runtime.toml').write_text(content if not ssh else content + '\n' + ssh_config)
            if args.browser_journey:
                # Preserve any init examples in the trial's private home.
                for example in (config / 'keepers').glob('*.toml'):
                    example.rename(home / ('example-' + example.name))
                env['MASC_CONFIG_BOOTSTRAP'] = 'skip'
            if ssh and args.ssh_disk_free_min_kib is not None:
                command([binary, 'config', 'set', '--base-path', str(base),
                         f'{SSH_DISK_RESERVE_KEY}={args.ssh_disk_free_min_kib}'], env)
            if ssh:
                bootstrap = str(Path(args.ssh_bootstrap).resolve(strict=True))
                shim = str(Path(args.guest_shim).resolve(strict=True))
                provisioned = command([bootstrap, '--base-path', str(base), '--endpoint', endpoint_name,
                                       '--shim', shim, '--keeper', keeper], env)
                (output / 'ssh-bootstrap.txt').write_text(provisioned)
            with socket.socket() as sock:
                sock.bind(('127.0.0.1', 0))
                port = sock.getsockname()[1]
            url = f'http://127.0.0.1:{port}'
            # The offline login bootstraps the workspace and saves the local
            # operator's session, which the server accepts once it runs. The
            # approval mode needs CanAdmin, which no PAT has, and /health names
            # the workspace and the build only to a signed-in caller.
            command([binary, 'login', '--base-path', str(base), '--port', str(port)], env)
            credential = {'Cookie': '__Host-masc_session='
                          + (base / '.masc/auth/local-operator.session').read_text().strip()}
            driver = None
            with (output / 'server.log').open('w') as log:
                server = subprocess.Popen([binary, 'start', '--base-path', str(base), '--host',
                                           '127.0.0.1', '--port', str(port)], env=env, stdout=log, stderr=log, cwd=base)
                try:
                    def health(remaining):
                        try:
                            snapshot = json.loads(request(url + '/health', credential,
                                                          timeout=min(2, remaining)))
                            return snapshot if snapshot.get('startup', {}).get('state_ready') is True else None
                        except (urllib.error.URLError, TimeoutError):
                            return None
                    healthy = wait_until('isolated server health', health, server, timeout=args.startup_timeout)
                    actual_base = healthy.get('paths', {}).get('effective_base_path')
                    if actual_base != str(base):
                        raise SmokeError(f'health base path mismatch: {actual_base!r}')
                    if healthy.get('build', {}).get('executable_sha256') != fixture.checkpoint_binary_sha256:
                        raise SmokeError('server health names another executable')
                    (output / 'health.json').write_text(json.dumps(healthy, indent=2))
                    # A session's POST names its origin and the session's CSRF token.
                    session = json.loads(request(url + '/auth/session', credential))
                    credential.update({'Origin': url, 'x-masc-csrf-token': session['csrf_token']})
                    up_url = url + '/api/v1/keepers/' + keeper + '/up'
                    manifest = {'name': keeper, 'sandbox_profile': profile,
                                'skills': {'names': []}, 'activation_mode': 'manual',
                                'instructions': 'Execute the isolated first-turn proof and report its actual result.'}
                    if args.browser_journey:
                        manifest['instructions'] = '첫 점검에서 실제 명령의 결과를 보고하세요.\n담당 번호 ' + uuid.uuid4().hex
                        question = '첫 작업 ' + uuid.uuid4().hex + '을 점검하고 결과를 알려주세요.'
                        driver = subprocess.Popen(['node', args.browser_journey], env=env,
                                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
                        creation = open_first_conversation(driver, base, url, keeper, manifest['instructions'],
                                                           question, fixture.final)
                    elif ssh:
                        creation = request(up_url, credential,
                            {**manifest, 'remote_endpoint': endpoint_name, 'network_mode': 'inherit'},
                            timeout=args.startup_timeout).decode()
                    else:
                        profile_args = ['--sandbox-image', 'base', '--network-mode', 'none']
                        if args.backend == 'nerdctl_kata':
                            profile_args.extend(['--microvm-backend', 'nerdctl_kata'])
                        try:
                            creation = command([binary, 'keeper-create', '--base-path', str(base),
                                '--host', '127.0.0.1', '--port', str(port),
                                '--name', keeper, '--sandbox-profile', profile, *profile_args,
                                '--no-skills', '--activation-mode', 'manual', '--instructions', manifest['instructions']], env)
                        except SmokeError:
                            # This is an installed CLI acceptance for Docker and Kata.
                            try:
                                direct = request(up_url, credential,
                                    {**manifest, 'sandbox_image': 'base', 'network_mode': 'none',
                                     **({'microvm_backend': 'nerdctl_kata'} if args.backend == 'nerdctl_kata' else {})},
                                    timeout=15)
                                (output / 'direct-up-diagnostic.json').write_bytes(direct)
                            except (urllib.error.URLError, TimeoutError) as diagnostic_error:
                                detail = (diagnostic_error.read().decode()
                                          if isinstance(diagnostic_error, urllib.error.HTTPError) else str(diagnostic_error))
                                (output / 'direct-up-diagnostic.txt').write_text(detail)
                            raise
                    (output / 'keeper-create.txt').write_text(creation)
                    # Only this disposable workspace is affected. The proof
                    # tests execution wiring, not the approval judge model.
                    mode = json.loads(request(url + '/api/v1/dashboard/gate/mode', credential,
                                              {'mode': 'always_allow'}))
                    (output / 'approval-mode.json').write_text(json.dumps(mode, indent=2))
                    if mode.get('ok') is not True or mode.get('mode') != 'always_allow':
                        raise SmokeError('approval mode was not applied')
                    tool_mode = json.loads(request(url + '/api/v1/keepers/tool-approval-mode', credential,
                                                   {'name': keeper, 'mode': 'yolo'}))
                    if tool_mode.get('keeper') != keeper or tool_mode.get('mode') != 'yolo':
                        raise SmokeError('tool approval mode was not applied')
                    if ssh:
                        prove_remote_workspace(args, fixture, base, output, server, url, credential, endpoint_name,
                                               ssh_endpoint)
                        return
                    if driver is not None:
                        driver.stdin.write('send\n')
                        driver.stdin.flush()
                        if not select([driver.stdout], [], [], 265)[0] or driver.stdout.readline().strip() != 'first reply':
                            raise SmokeError('the browser failed to read the first answer')
                    else:
                        chat_request(url + '/api/v1/keepers/chat/stream', credential,
                            {'name': keeper, 'message': 'Run the isolated ' + args.backend + ' proof once, then report completion.',
                             'request_id': 'kmsg-' + marker}, output / 'chat-stream.txt',
                            expected_reply=fixture.final)
                    if fixture.error:
                        raise SmokeError(fixture.error)
                    if fixture.proof is None or len(fixture.requests) != (3 if fixture.search_requested else 2):
                        raise SmokeError('expected exactly tool-request then actual ToolResult/final response')
                    if driver is not None:
                        first = json.dumps(fixture.requests[0]['messages'], ensure_ascii=False)
                        if any(json.dumps(value, ensure_ascii=False)[1:-1] not in first
                               for value in (manifest['instructions'], question)):
                            raise SmokeError('first model call lost the role or the first user message')
                        print('CHAT_PROOF first_model_input=role_and_question_received', flush=True)
                    if args.backend == 'nerdctl_kata':
                        container_id, checkpoint, data = kata_proof(
                            args, fixture, base, output, docker_env, server)
                    else:
                        ids = command(['docker', 'ps', '-aq', '--filter', 'label=masc.mcp.keeper=' + keeper], docker_env).split()
                        if not ids:
                            raise SmokeError('no actual Keeper Docker container found')
                        inspected = json.loads(command(['docker', 'inspect', *ids], docker_env))
                        owned = ids
                        (output / 'docker-inspect.json').write_text(json.dumps(inspected, indent=2))
                        container = next((item for item in inspected
                                          if item['Config']['Hostname'] == fixture.proof['hostname']), None)
                        if container is None or container['HostConfig']['NetworkMode'] != 'none':
                            raise SmokeError('tool proof did not originate in isolated Keeper Docker container')
                        guest_path = PurePosixPath(fixture.proof['cwd']) / fixture.filename
                        host_file = None
                        for mount in container['Mounts']:
                            try:
                                suffix = guest_path.relative_to(mount['Destination'])
                            except ValueError:
                                continue
                            candidate = (Path(mount['Source']) / str(suffix)).resolve()
                            if candidate.is_relative_to(base) and candidate.is_file():
                                host_file = candidate
                                break
                        if host_file is None or json.loads(host_file.read_text()) != fixture.proof:
                            raise SmokeError('host-mounted file does not match actual ToolResult')
                        (output / 'tool-proof.json').write_text(host_file.read_text())
                        checkpoint, data = wait_until('durable final checkpoint',
                            lambda remaining: checkpoint_proof(base, fixture, remaining), server)
                        container_id = container['Id']
                    (output / 'checkpoint.json').write_text(json.dumps(data['checkpoint'], indent=2))
                    (output / 'checkpoint-inspection.json').write_text(json.dumps(data, indent=2))
                    receipt = {'schema': 'masc.first_keeper_turn.v1', 'result': 'PASS',
                        'binary_sha256': fixture.checkpoint_binary_sha256,
                        'binary_commit': pinned_binary_commit(fixture),
                        'keeper': keeper, 'model': 'scripted loopback fixture', 'model_requests': len(fixture.requests),
                        'image': args.image, 'container_id': container_id, 'backend': args.backend,
                        'checkpoint_relative_path': str(checkpoint.relative_to(base)),
                        'checkpoint_reference': data['reference'],
                        'claims': ['actual ' + args.backend + ' Execute', 'ToolResult returned to model',
                                   ('host file matched' if args.backend == 'docker' else
                                    'shim receipt and volume bytes survive guest recreation'),
                                   'canonical checkpoint contains final answer'],
                        'not_measured': ['model quality', 'long-running Keeper continuity']}
                    if args.backend == 'nerdctl_kata':
                        receipt['proof_artifacts'] = {
                            'raw_guest': 'tool-proof.json',
                            'model_projected': 'tool-proof-model-projected.json',
                            'raw_guest_after_recreation': 'volume-recreated-proof.json'}
                    if driver is not None:
                        receipt['schedule_notes'] = check_scheduled_notes(url, credential, keeper, fixture, server, driver)
                    (output / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
                    if driver is None:
                        print(json.dumps(receipt))
                finally:
                    if driver is not None and driver.poll() is None:
                        driver.terminate()
                        driver.wait(timeout=15)
                    stop_server(server)
                    if runtime is not None:
                        ids = command([runtime, 'ps', '-aq', '--filter',
                                       'label=masc.mcp.keeper=' + keeper], docker_env).split()
                        owned = list(set(owned + ids))
                        if owned:
                            command([runtime, 'rm', '-fv' if runtime == 'docker' else '-f', *owned], docker_env)
                    if owned_volumes:
                        existing_volumes = command([runtime, 'volume', 'ls', '--format', '{{.Name}}'], docker_env).splitlines()
                        for volume in owned_volumes:
                            if volume in existing_volumes:
                                command([runtime, 'volume', 'rm', volume], docker_env)
    finally:
        model_server.shutdown()
        model_server.server_close()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser-journey', type=Path)
    parser.add_argument('--backend', choices=('docker', 'nerdctl_kata', 'remote_ssh'), default='docker')
    parser.add_argument('--guest-shim', help='Static Linux release shim (Kata also needs its .sha256 sidecar)')
    parser.add_argument('--binary', required=True)
    parser.add_argument('--image', help='Existing image in the Docker or Kata store')
    parser.add_argument('--ssh-endpoint-config', help='TOML snippet for one disposable SSH endpoint')
    parser.add_argument('--ssh-bootstrap', help='Installed masc-exec-ssh-bootstrap from the same release')
    parser.add_argument('--ssh-disk-free-min-kib', type=int,
                        help='Free KiB the SSH endpoint remote root needs, written to the isolated '
                        "runtime.toml as [sandbox] ssh_preflight_disk_free_min_kib (default: the build's value)")
    parser.add_argument('--between-turns', help='Optional executable that receives the Keeper name '
                        'and performs a guest lifecycle operation between the two SSH turns')
    parser.add_argument('--startup-timeout', type=int, default=60,
                        help='Seconds to wait for server readiness and SSH Keeper provisioning (default 60)')
    parser.add_argument('--lifecycle-timeout', type=int, default=90,
                        help='Seconds the between-turn lifecycle hook may run (default 90)')
    parser.add_argument('--output-dir', required=True)
    args = parser.parse_args(argv)
    if args.startup_timeout <= 0:
        parser.error('--startup-timeout must be positive')
    if args.lifecycle_timeout <= 0:
        parser.error('--lifecycle-timeout must be positive')
    if args.backend == 'remote_ssh':
        if not (args.ssh_endpoint_config and args.ssh_bootstrap and args.guest_shim) or args.image:
            parser.error('remote_ssh requires --ssh-endpoint-config, --ssh-bootstrap and --guest-shim')
        if args.ssh_disk_free_min_kib is not None and args.ssh_disk_free_min_kib < 0:
            parser.error('--ssh-disk-free-min-kib must be 0 or more')
    elif (not args.image or args.ssh_endpoint_config or args.ssh_bootstrap or args.between_turns
          or args.ssh_disk_free_min_kib is not None):
        parser.error('Docker and Kata require --image and use no SSH fixture options')
    try:
        if args.backend == 'remote_ssh':
            destination = Path(args.output_dir).resolve()
            destination.mkdir(parents=True, exist_ok=True)
            args.output_dir = tempfile.mkdtemp(prefix='ssh-workspace-', dir=destination)
            print(f'SSH workspace evidence in {args.output_dir}', flush=True)
        run(args)
    except (SmokeError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        Path(args.output_dir).mkdir(parents=True, exist_ok=True)
        (Path(args.output_dir) / 'failure.txt').write_text(str(error) + '\n')
        if args.browser_journey:
            reason = str(error) if isinstance(error, SmokeError) else type(error).__name__
            raise SystemExit('CHAT_PROOF failed: ' + reason.split(':')[0][:90])
        raise SystemExit('first Keeper turn: FAIL: ' + str(error))


if __name__ == '__main__':
    main()
