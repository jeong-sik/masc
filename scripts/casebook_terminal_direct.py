"""Check the installed TUI's Direct and workspace paths in each isolated installation.

Use the browser and PTY on the same isolated Board. The private PTY capture never leaves the runner.
"""
import argparse
import base64
import fcntl
import hashlib
import http.client
import http.server
import json
import os
from pathlib import Path
import pty
import queue
import re
import select
import signal
import struct
import subprocess
import termios
import threading
import time
import urllib.error
import urllib.request
import urllib.parse
from dataclasses import dataclass, replace

ROWS, COLS = 55, 185
SERVER = '127.0.0.1'
TRIAL_LINK = '127.0.0.2'
# Record method and status for these fixed installed-client paths only.
# Never copy path parameters, request contents, response bodies or headers.
PROBE_ROUTES = frozenset({
    '/health', '/health/ready', '/graphql', '/mcp',
    '/api/v1/auth/events', '/api/v1/auth/whoami', '/api/v1/auth/keepers',
    '/api/v1/stream/fleet', '/api/v1/activity/events', '/api/v1/machines/stream',
    '/api/v1/models/metrics/stream', '/api/v1/dashboard/logs/stream',
    '/api/v1/voice/config', '/api/v1/tool-metrics/series/stream', '/api/v1/voice/transcribe',
    '/api/v1/workspace/children', '/api/v1/auth/local-login', '/api/v1/keepers/ask-answer',
    '/api/v1/keepers/tool-approval-mode', '/api/v1/runtime/models/accounts',
    '/api/v1/skills/editor/sources', '/api/v1/runtime/models/listed',
    '/api/v1/tui/preferences', '/api/v1/config/schema', '/api/v1/runtime/config/raw',
    '/api/v1/attachments', '/api/v1/attachments/limits', '/api/v1/workspace/files',
    '/api/v1/tools/masc_board_comment', '/api/v1/tools/masc_board_post',
    '/api/v1/tools/masc_board_vote', '/api/v1/runtime/models',
    '/api/v1/keepers/oauth/providers', '/api/v1/presets', '/api/v1/repositories',
})
CSI = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]')
OSC = re.compile(rb'\x1b\].*?(?:\x07|\x1b\\)', re.S)


class TrialFailure(RuntimeError):
    """Contains only a constant assertion name from the isolated journey."""


def require(condition: bool, detail: str) -> None:
    if not condition:
        raise TrialFailure(detail)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def as_object(value: object) -> dict[str, object]:
    if isinstance(value, dict) and all(isinstance(key, str) for key in value):
        return {str(k): v for k, v in value.items()}
    raise ValueError("not a JSON object")

REPLIES = """query Replies($id:String!) {
  boardPost(id:$id) {
    __typename
    ... on BoardPost { comments(last:5) { edges { node { commentId content } } } }
  }
}"""
TERMINAL_REPLY = 'Confirmed from terminal'
BROWSER_REPLY = 'Confirmed from dashboard'
TITLE = 'PrivateStockCheck'
SHARED = 'SharedStockCount'
SUMMARY = 'Stock count finished'

SEARCH = """query StockFeed {
  boardPosts(first: 12, sortBy: RECENT, excludeSystem: true, excludeSuperseded: true) {
    unreadableSources edges { node { postId title } }
  }
}"""
POST = """query StockPost($id: String!) {
  boardPost(id: $id) {
    __typename
    ... on BoardPost {
      postId title body visibility audience { __typename ... on BoardAudienceTargets { targets } }

    }
  }
}"""
PACKET = re.compile(rb'\x1b\]52;c;([A-Za-z0-9+/=]*)\x1b\\')


def nodes(page: dict[str, object]) -> tuple[dict[str, object], ...]:
    edges = page['edges']
    if not isinstance(edges, list):
        raise ValueError('edges not a list')
    return tuple(as_object(as_object(edge)['node']) for edge in edges)


def public_id(row: dict[str, object]) -> str:
    value = row['postId']
    if not isinstance(value, str) or not value.strip():
        raise ValueError('missing post number')
    return value


@dataclass(frozen=True, slots=True)
class Sent:
    operation: str
    identity: str
    post_id: str


def missing_reply(port: int, seen: queue.SimpleQueue[Sent],
                  counts: queue.SimpleQueue[str]) -> http.server.ThreadingHTTPServer:
    """Only between the owned Linux PTY and its verified loopback installation.
    Forward requests unchanged and close one response after the Board commits.
    Neither headers nor request bodies are added to the evidence.
    """
    dropped = threading.Event()

    class BoardLink(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, format: str, *args: object) -> None:
            return

        def read_input(self) -> bytes:
            if self.headers.get('Transfer-Encoding', '').lower() != 'chunked':
                return self.rfile.read(int(self.headers.get('Content-Length', '0')))
            parts: list[bytes] = []
            while True:
                size = int(self.rfile.readline().split(b';', 1)[0], 16)
                if size == 0:
                    require(self.rfile.readline() == b'\r\n', 'unexpected request trailer')
                    return b''.join(parts)
                parts.append(self.rfile.read(size))
                require(self.rfile.read(2) == b'\r\n', 'invalid fixture request')

        def forward(self) -> None:
            route = urllib.parse.urlsplit(self.path).path
            label = self.command + ' ' + (route if route in PROBE_ROUTES else 'other')
            counts.put(label + ' received')
            payload = self.read_input()
            headers = {k: v for k, v in self.headers.items()
                       if k.lower() not in {'transfer-encoding', 'connection', 'content-length', 'accept-encoding'}}
            headers['Connection'] = 'close'
            tunnel = http.client.HTTPConnection(SERVER, port, timeout=40)
            try:
                tunnel.request(self.command, self.path, body=payload or None, headers=headers)
                reply = tunnel.getresponse()
                counts.put(label + ' ' + str(reply.status))
                sent = None
                if self.command == 'POST' and route == '/graphql':
                    req = as_object(json.loads(payload))
                    if req.get('operationName') == 'TuiCreateDirectBoardPostMutation':
                        sent = as_object(as_object(req['variables'])['input'])
                streaming = reply.headers.get_content_type() == 'text/event-stream'
                response = None if streaming else reply.read()
                if reply.status >= 500:
                    counts.put(label + (' stream-failure' if streaming else ' response-failure'))
                    if response and reply.headers.get_content_type() == 'application/json':
                        decoded = json.loads(response)
                        if isinstance(decoded, dict):
                            for field in ('error', 'errors', 'message', 'code', 'detail', 'result', 'config_path'):
                                if field in decoded:
                                    counts.put(label + ' has-' + field)
                if route == '/api/v1/voice/config' and reply.status == 200 and response:
                    config = as_object(json.loads(response))
                    body = as_object(config.get('data', config))
                    stt = body['stt']
                    if stt is None:
                        counts.put(label + ' no-stt')
                    elif isinstance(stt, dict) and isinstance(stt.get('active_endpoint'), dict):
                        available = stt['active_endpoint']['enabled']
                        if isinstance(available, bool):
                            counts.put(label + (' enabled' if available else ' disabled'))
                if sent is not None and reply.status == 200:
                    if response is None:
                        raise TrialFailure('streamed direct mutation')
                    data = as_object(as_object(json.loads(response))['data'])
                    creation = as_object(data['createDirectBoardPost'])
                    require(creation['__typename'] == 'BoardPostCreated', 'expected a committed post')
                    number = public_id(as_object(creation['post']))
                    submission = as_object(sent['submission'])
                    stable = {**sent, 'submission': {'id': submission['id']}}
                    fingerprint = digest(json.dumps(stable, sort_keys=True).encode())
                    mode = str(submission['mode'])
                    seen.put(Sent(mode, fingerprint, number))
                    if mode == 'PUBLISH' and not dropped.is_set():
                        dropped.set()
                        self.close_connection = True
                        return
                self.send_response_only(reply.status)
                for name, value in reply.getheaders():
                    if name.lower() not in {'connection', 'transfer-encoding', 'keep-alive', 'content-length'}:
                        self.send_header(name, value)
                # http.client has already removed framing from the upstream body.
                # Keep the terminal pool's HTTP/1.1 connection between requests.
                if response is None:
                    self.send_header('Transfer-Encoding', 'chunked')
                elif self.command != 'HEAD' and reply.status not in {204, 304}:
                    self.send_header('Content-Length', str(len(response)))
                self.end_headers()
                if response is not None:
                    self.wfile.write(response)
                else:
                    while chunk := reply.read1(65536):
                        self.wfile.write(f'{len(chunk):x}\r\n'.encode() + chunk + b'\r\n')
                    self.wfile.write(b'0\r\n\r\n')
                counts.put(label + ' delivered')
            finally:
                tunnel.close()

        do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = forward

    # Server_request_authority checks the port even on loopback. Bind the
    # link to the same port on its own loopback address. Both clients send
    # their own Host and Origin unchanged. The server checks both as usual.
    return http.server.ThreadingHTTPServer((TRIAL_LINK, port), BoardLink)


@dataclass(frozen=True, slots=True)
class Trial:
    base: Path
    runtime: Path
    terminal: Path
    port: int
    source: str
    phase: str
    out: Path
    through_link: bool = False

    def get(self, path: str) -> dict[str, object]:
        # Use only the operator minted by 'login' in this private installation.
        origin = f'http://{TRIAL_LINK if self.through_link else SERVER}:{self.port}'
        local = (self.base / '.masc/auth/local-operator.session').read_text().strip()
        request = urllib.request.Request(origin + path, headers={
            'Cookie': '__Host-masc_session=' + local, 'Accept': 'application/json'})
        http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with http.open(request, timeout=5) as response:
            require(response.status == 200 and response.url == origin + path, "GET failed")
            return as_object(json.load(response))

    def board(self, query: str, op: str, field: str, post_id: str | None = None) -> dict[str, object]:
        params = {'query': query, 'operationName': op}
        if post_id is not None:
            params['variables'] = json.dumps({'id': post_id})
        response = self.get('/graphql?' + urllib.parse.urlencode(params, quote_via=urllib.parse.quote))
        require(not response.get('errors'), 'board query error')
        return as_object(as_object(response['data'])[field])

    def feed(self) -> tuple[dict[str, object], ...]:
        feed = self.board(SEARCH, 'StockFeed', 'boardPosts')
        require(feed['unreadableSources'] == [], 'partial feed')
        return nodes(feed)

    def article(self, post_id: str) -> dict[str, object]:
        post = self.board(POST, 'StockPost', 'boardPost', post_id)
        require(post['__typename'] == 'BoardPost' and public_id(post) == post_id, 'lost post')
        return post

def main(trial: Trial) -> None:
    terminal, base = trial.terminal, trial.base
    require(base == Path.cwd() / 'workspace' and base.parent.name in {'run-1', 'run-2'}
            and base.parent.parent.name == 'private' and trial.runtime.parent == base.parent / 'prefix',
            'only the current A12 installation may be exercised')
    source = subprocess.check_output([str(terminal), '--build-commit'], timeout=20).decode().strip()
    require(source == trial.source, 'wrong terminal')
    mark_path = trial.out / ('terminal-' + trial.phase + '.json')
    mark_path.write_text(json.dumps({'source':source, 'stage':'login', 'passed':False}))
    subprocess.run([str(trial.runtime), 'login', '--base-path', str(base), '--port', str(trial.port)],
                   capture_output=True, timeout=30, check=True)
    mark_path.write_text(json.dumps({'source':source, 'stage':'health', 'passed':False}))
    health = trial.get('/health?full=1')
    paths = as_object(health.get('paths', health))
    require(paths.get('effective_base_path', paths.get('base_path')) == str(base.resolve())
            and paths.get('effective_masc_root', paths.get('masc_root')) == str((base / '.masc').resolve()),
            'wrong workspace')
    instance = next((d.get('runtime_instance_id', d.get('instance_id'))
                     for d in (as_object(health.get('build', {})),
                               as_object(health.get('startup', {})), health)
                     if d.get('runtime_instance_id') or d.get('instance_id')), None)
    require(isinstance(instance, str) and bool(instance), 'no instance')
    name = 'terminal-' + trial.phase
    info: dict[str, object] = {'source': source, 'phase': trial.phase, 'rows': ROWS, 'columns': COLS,
                              'binary': digest(terminal.read_bytes()), 'instance': digest(str(instance).encode()),
                              'scenario': 'board-direct', 'passed': False}
    trace = mark_path
    board_seed = base.parent / 'posts-saved.json'
    raw = base.parent / (name + '.ansi')
    events: list[str] = []

    def mark(stage: str) -> None:
        trace.write_text(json.dumps(dict(info, stage=stage, events=events), indent=2))

    mark('read-before')
    setup = as_object(json.loads((trial.out / 'preset-result.json').read_text()))
    keeper = setup.get('directFixture')
    require(isinstance(keeper, str) and keeper.startswith('kp-'), 'missing private fixture')
    target = str(keeper)
    valid = '@' + target + ' count the boxes'
    final = valid + ' again'
    invalid = valid + ' @unknown-north'
    def find(title: str) -> tuple[dict[str, object], ...]:
        return tuple(p for p in trial.feed() if p['title'] == title)

    first = as_object(setup['fromDashboard'])
    number = str(first['id'])
    require(first['targets'] == [target] and first['visibility'] == 'DIRECT', 'unexpected readers')

    def read_comment(post_id: str, text: str) -> str | None:
        article = trial.board(REPLIES, 'Replies', 'boardPost', post_id)
        require(article['__typename'] == 'BoardPost', 'missing post')
        replies = nodes(as_object(article['comments']))
        if not replies:
            return None
        require(len(replies) == 1 and replies[0]['content'] == text, 'unexpected comment')
        comment_id = replies[0]['commentId']
        require(isinstance(comment_id, str) and bool(comment_id.strip()), 'missing comment id')
        return str(comment_id)

    def verify_row(row: dict[str, object], *, direct: bool) -> None:
        require(row['title'] == (TITLE if direct else SHARED), 'wrong title')
        require(row['body'] == (final if direct else SUMMARY), 'wrong revision')
        require(row['visibility'] == ('DIRECT' if direct else 'INTERNAL'), 'wrong audience')
        if direct:
            audience = as_object(row['audience'])
            require(audience['__typename'] == 'BoardAudienceTargets' and
                    audience['targets'] == [target], 'wrong recipients')

    if trial.phase == 'refusals':
        mark('read-again')
        previous = as_object(json.loads(board_seed.read_text()))
        for title in (TITLE, SHARED):
            original = as_object(previous[title])
            require(len(find(title)) == 1, 'wrong post count after restart')
            restored = trial.article(public_id(original))
            require(original == restored, 'changed during restart')
            verify_row(restored, direct=title == TITLE)
        before = as_object(json.loads((trial.out / 'terminal-preset.json').read_text()))
        earlier = as_object(as_object(before['board'])['dashboard'])
        require(earlier['postId'] == number and earlier['commentId'] == read_comment(number, TERMINAL_REPLY),
                'terminal comment lost on restart')
        reply_id = read_comment(public_id(as_object(previous[TITLE])), BROWSER_REPLY)
        require(reply_id is not None and reply_id != earlier['commentId'], 'no reply from dashboard')
        info['board'] = dict(direct=previous[TITLE], shared=previous[SHARED], restarted=True,
                             dashboard=earlier, replyId=reply_id)
        info['passed'] = True
        mark('read-after-restart')
        return
    require(not find(TITLE) and not find(SHARED), 'fixture already used')
    mark('terminal')
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', ROWS, COLS, 0, 0))
    # The parent runner launches this driver as the leader of its own session.
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    seen: queue.SimpleQueue[Sent] = queue.SimpleQueue()
    counts: queue.SimpleQueue[str] = queue.SimpleQueue()
    link = missing_reply(trial.port, seen, counts)
    listener = threading.Thread(target=link.serve_forever, daemon=True)
    listener.start()
    mark('check-link')
    require(link.server_port == trial.port, 'wrong service port')
    proxied = replace(trial, through_link=True)
    try:
        same_post = proxied.article(number) == trial.article(number)
    except urllib.error.HTTPError as error:
        info['checkStatus'] = error.code
        mark('refused-link')
        raise
    require(same_post, 'wrong Board instance on the trial link')
    events.append('same-post-through-trial-link')
    mark('open-terminal')
    command = [str(terminal), '--base-path', str(base), '--host', TRIAL_LINK,
               '--port', str(link.server_port), '--lang', 'en', '--no-auto-start']
    env = dict(os.environ, TERM='xterm-256color', COLORTERM='truecolor', LANG='C.UTF-8')
    # Exercise the remote terminal path. No operating system clipboard is read.
    env['SSH_TTY'] = os.ttyname(slave)
    process = subprocess.Popen(command, stdin=slave, stdout=slave, stderr=slave, env=env)
    os.close(slave)
    with raw.open('wb') as stream:
        def read(duration: float, until: tuple[bytes, ...] = ()) -> bool:
            # Labels steer navigation only. The oracle is the authenticated
            # Board query before submission, after submission and on restart.
            deadline = time.monotonic() + duration
            pending = bytearray()
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    break
                if not select.select([master], [], [], max(0., deadline - time.monotonic()))[0]:
                    break
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                stream.write(chunk)
                if b'\x1b[6n' in chunk:
                    os.write(master, b'\x1b[1;1R')
                pending.extend(chunk)
                plain = CSI.sub(b'', OSC.sub(b'', pending)).replace(b' ', b'')
                if any(text in plain for text in until):
                    return True
            return not until

        def key(label: str, data: bytes, *, until: tuple[bytes, ...] = ()) -> bool:
            require(process.poll() is None, 'terminal exited')
            events.append(label)
            mark(label)
            os.write(master, data)
            return read(8.0 if until else 0.22, until)

        def paste(label: str, text: str) -> None:
            key(label, b'\x1b[200~' + text.encode() + b'\x1b[201~')

        def copy(label: str, chord: bytes, expected: str) -> str:
            # This PTY is the recipient of OSC 52. Check its bytes, not the toast.
            offset = stream.tell()
            key(label, chord)
            deadline = time.monotonic() + 5.
            while time.monotonic() < deadline:
                read(.24)
                stream.flush()
                packets = PACKET.findall(raw.read_bytes()[offset:])
                if packets:
                    require(len(packets) == 1, 'more than one clipboard command')
                    payload = base64.b64decode(packets[0], validate=True).decode()
                    require(payload == expected, 'unexpected clipboard text')
                    return payload
            raise TrialFailure('no clipboard command')

        def article_form(event: str, chord: bytes, ready: bytes) -> None:
            again = b'Pressthekeyagainafterthepostreloads'
            start = stream.tell()
            require(key(event, chord, until=(ready, again)), 'no author action')
            stream.flush()
            seen = CSI.sub(b'', OSC.sub(b'', raw.read_bytes()[start:])).replace(b' ', b'')
            if ready not in seen and again in seen:
                read(1.5)
                require(key(event + '-after-read', chord, until=(ready,)), 'no author form')

        def absent(label: str) -> None:
            read(.64)
            require(not find(TITLE), 'post was sent before confirmation')
            events.append(label)
            mark(label)

        def saved(title: str) -> dict[str, object]:
            deadline = time.monotonic() + 15.
            while time.monotonic() < deadline:
                read(.56)
                results = find(title)
                if results:
                    require(len(results) == 1, 'duplicate')
                    row = trial.article(public_id(results[0]))
                    verify_row(row, direct=title==TITLE)
                    read(1.)
                    return row
            raise TrialFailure('no saved post')

        try:
            info['loginReady'] = read(8., ('ADMIN·SES'.encode(),))
            read(.8)
            key('board', b'3', until=(b'SignalThreads', b'AllBoard', b'Board'))
            read(1.)
            read(1.)
            key('first-row', b'\x1b[H')
            read(.9)
            copy('dashboard-number', b'#', number)
            require(read_comment(number, TERMINAL_REPLY) is None, 'comment exists')
            article_form('comment', b'c', b'Comment\xc2\xb7Entertosend')
            paste('write-terminal-comment', TERMINAL_REPLY)
            key('send-terminal-comment', b'\r')
            comment_deadline = time.monotonic() + 12.
            reply_id = None
            while time.monotonic() < comment_deadline:
                read(.54)
                reply_id = read_comment(number, TERMINAL_REPLY)
                if reply_id:
                    break
            require(reply_id is not None, 'terminal comment was not saved')
            dashboard = dict(postId=number, commentId=reply_id)
            events.append('reply-to-dashboard-post')
            read(1.2)
            key('new-post', b'n')
            read(.6)
            key('choose-direct', b'\x04')
            paste('title', TITLE)
            key('body', b'\t')
            paste('unknown-recipient', invalid)
            key('check-unknown', b'\r')
            read(1.6)
            absent('no-partial-delivery')
            copy('original-retained', b'\x19', invalid)
            key('clear-body', b'\x15')
            paste('valid-recipient', valid)
            key('preview', b'\r')
            read(1.5)
            key('repeat-enter', b'\r')
            absent('no-delivery-on-enter')
            key('return-to-draft', b'\x1b')
            read(.6)
            copy('back-to-body', b'\x19', valid)
            paste('revise-draft', ' again')
            key('old-confirmation', b'\x10')
            absent('no-delivery-on-stale-confirmation')
            copy('new-revision', b'\x19', final)
            key('preview-final', b'\r')
            read(1.5)
            key('publish', b'\x10')
            direct = saved(TITLE)
            require(not seen.empty(), 'installed submission was not observed')
            sent = seen.get_nowait()
            require(sent.operation == 'PUBLISH' and sent.post_id == public_id(direct),
                    'first response did not correspond to the saved post')
            events.append('dropped-real-terminal-reply')
            mark('before-terminal-confirmation')
            key('hide-uncertain', b'\x1b')
            read(.5)
            key('recover-form', b'n')
            read(.6)
            key('confirm-original', b'\x10')
            deadline = time.monotonic() + 10.
            while time.monotonic() < deadline and seen.empty():
                read(.25)
            require(not seen.empty(), 'terminal did not check the original send')
            restored = seen.get_nowait()
            require(restored == Sent('RECOVER', sent.identity, sent.post_id), 'not the original send')
            read(1.4)
            require(seen.empty() and len(find(TITLE)) == 1, 'duplicate terminal delivery')
            info['lostReply'] = {'operations': [sent.operation, restored.operation],
                                 'sameInput': True, 'postId': restored.post_id}
            info['board'] = dict(direct=direct)
            mark('confirmed-once')
            key('new-shared', b'n')
            read(.4)
            key('direct-again', b'\x04')
            key('choose-workspace', b'\x0f')
            paste('shared-title', SHARED)
            key('shared-body', b'\t')
            paste('shared-text', SUMMARY)
            key('publish-shared', b'\r')
            shared = saved(SHARED)
            require(seen.empty() and len(find(TITLE)) == 1
                    and public_id(shared) != public_id(direct), 'duplicate after retry')
            info['board'] = dict(direct=direct, shared=shared, restarted=False, dashboard=dashboard)
            board_seed.write_text(json.dumps({TITLE: direct, SHARED: shared}))
            key('quit', b'\x11')
            if process.poll() is None:
                key('confirm-quit', b'\x11')
            read(1.)
            require(process.wait(timeout=5) == 0, 'terminal did not quit cleanly')
            info['passed'] = True
        except TrialFailure as err:
            info['check'] = str(err)
            raise
        finally:
            if process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            os.close(master)
            link.shutdown()
            link.server_close()
            listener.join()
            stream.flush()
            data = raw.read_bytes()
            info['ptySha256'] = digest(data)
            plain = CSI.sub(b'', OSC.sub(b'', data)).replace(b' ', b'')
            info['clipboardPackets'] = len(PACKET.findall(data))
            info['diagnostic'] = {marker: marker.encode() in plain for marker in (
                'Newpost', 'Directpost', 'Checkreaders', 'Posttothesereaders',
                'Unknownrecipients', 'Postrefused', 'Postnotconfirmed', 'Directpostsent',
                'Copyfield', 'Posttoworkspace', 'Noaccess', 'Accessdenied', 'Unauthorized',
                'PrivateStockCheck', 'SharedStockCount')}
            info['exit'] = process.returncode
            totals: dict[str, int] = {}
            while not counts.empty():
                label = counts.get_nowait()
                totals[label] = totals.get(label, 0) + 1
            info['loopback'] = totals
            mark('saved' if info['passed'] else 'interrupted')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--base', type=Path, required=True)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--terminal', type=Path, required=True)
    parser.add_argument('--port', type=int, required=True)
    parser.add_argument('--source', required=True)
    parser.add_argument('--phase', choices=['preset', 'refusals'], required=True)
    parser.add_argument('--out', type=Path, required=True)
    main(Trial(**vars(parser.parse_args())))
