"""Check the installed TUI's Direct and workspace paths in each isolated installation.

Use the browser and PTY on the same isolated Board. The private PTY capture never leaves the runner.
"""
import argparse
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import termios
import time
import urllib.request
import urllib.parse
from dataclasses import dataclass

ROWS, COLS = 55, 185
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
class Trial:
    base: Path
    runtime: Path
    terminal: Path
    port: int
    source: str
    phase: str
    out: Path

    def get(self, path: str) -> dict[str, object]:
        # Use only the operator minted by 'login' in this private installation.
        origin = f'http://127.0.0.1:{self.port}'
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
    command = [str(terminal), '--base-path', str(base), '--host', '127.0.0.1',
               '--port', str(trial.port), '--lang', 'en', '--no-auto-start']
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
            key('repeat-publish', b'\x10')
            direct = saved(TITLE)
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
            require(len(find(TITLE)) == 1 and public_id(shared) != public_id(direct), 'duplicate after retry')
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
