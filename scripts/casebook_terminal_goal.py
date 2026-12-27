"""Drive the exact release TUI in the A12 disposable workspace only.

The terminal stream stays private. Only the known synthetic observation, its
server readback and input identities are exported. No writes via the API.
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
TITLE = 'WarehouseEast'
FIRST_VALUE = '12 of 30'
FIRST_NOTE = 'note:west shelf count'
EXPECTED_VALUE = '30 of 30'
PLAN = """query ReadStock {
  planning { __typename ... on PlanningSnapshot {
    goals { goalId title criterionRevision phase { kind }
      measurement { __typename ... on GoalMeasurementReported {
        criterionRevision observedValue actor recordedAt
        evidence { __typename ... on EvidenceNote { reference }
          ... on EvidenceBoardPost { reference postId } }
      } }
    }
  } }
}"""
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


FOLLOWUP_TITLE = 'DispatchTomorrow'
ORIGINAL_TITLE = 'WarehouseCounts'
EDITED_TITLE = 'WarehouseCounts revised'
ORIGINAL_BODY = 'Counting pallets'
EDITED_BODY = '30 counted #east'
SUMMARY = 'Closed after recount'
COMMENT = 'Checked all labels'
SEARCH = """query StockFeed {
  boardPosts(first: 12, sortBy: RECENT, excludeSystem: true, excludeSuperseded: true) {
    unreadableSources edges { node { postId title } }
  }
}"""
POST = """query StockPost($id: String!) {
  boardPost(id: $id) {
    __typename
    ... on BoardPost {
      id postId title body author authorRevision replyCount
      closed { closedBy summary } successor { postId }
      comments(last: 5) { edges { node { commentId parent { commentId } content author } } }
    }
  }
}"""
PACKET = re.compile(rb'\x1b\]52;c;([A-Za-z0-9+/=]*)\x1b\\')


def nodes(page: dict[str, object]) -> tuple[dict[str, object], ...]:
    edges = page['edges']
    if not isinstance(edges, list):
        raise ValueError('edges not a list')
    return tuple(as_object(as_object(edge)['node']) for edge in edges)


def check_post(row: dict[str, object], original: dict[str, object],
               *, title: str, body: str, count: int) -> str:
    require(all(row[k] == original[k] for k in ('id', 'postId', 'author')), 'changed post')
    require(row['title'] == title and row['body'] == body, 'wrong content')
    revision = row['authorRevision']
    require(isinstance(revision, str) and bool(revision), 'no author edition')
    comments = nodes(as_object(row['comments']))
    require(row['replyCount'] == count == len(comments), 'wrong number of replies')
    if count:
        first = comments[0]
        require(first['content'] == COMMENT and first['author'] == row['author']
                and first['parent'] is None and bool(first['commentId']), 'different reply')
    return str(revision)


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

    def observe(self) -> tuple[dict[str, object], ...]:
        response = self.get('/graphql?' + urllib.parse.urlencode(
            {'query': PLAN, 'operationName': 'ReadStock'}, quote_via=urllib.parse.quote))
        require(not response.get('errors'), 'planning query error')
        planning = as_object(as_object(response['data'])['planning'])
        rows = planning['goals']
        if not isinstance(rows, list):
            raise ValueError('missing planning snapshot')
        return tuple(as_object(row) for row in rows if as_object(row).get('title') == TITLE)


def observation(row: dict[str, object]) -> dict[str, object]:
    return as_object(row['measurement'])


def verify(row: dict[str, object], before: dict[str, object],
           value: str, note: str, post: str | None = None) -> dict[str, object]:
    latest = observation(row)
    require(all(row[k] == before[k] for k in ('phase', 'goalId', 'criterionRevision')),
            'changing an observation changed the goal')
    require(latest['__typename'] == 'GoalMeasurementReported', 'missing measurement')
    require(latest['criterionRevision'] == before['criterionRevision'], 'wrong criterion')
    require(latest['observedValue'] == value, 'wrong measurement')
    evidence = as_object(latest['evidence'])
    require(evidence['reference'] == note, 'wrong evidence')
    if post is None:
        require(evidence['__typename'] == 'EvidenceNote', 'not a note')
    else:
        require(evidence['__typename'] == 'EvidenceBoardPost' and evidence['postId'] == post,
                'not the copied board reference')
    require(all(isinstance(latest[k], str) and str(latest[k]).strip()
                for k in ('actor', 'recordedAt')), 'missing observation provenance')
    return {'goalId': row['goalId'], 'criterion': row['criterionRevision'],
            'phaseKind': row['phase'], 'value': value, 'evidence': note,
            'recordedAt': latest['recordedAt'], 'actorPresent': True}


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
                              'scenario': 'board-goal', 'passed': False}
    trace = mark_path
    board_seed = base.parent / 'posts-saved.json'
    seed = base.parent / 'goal-saved.json'
    raw = base.parent / (name + '.ansi')
    events: list[str] = []

    def mark(stage: str) -> None:
        trace.write_text(json.dumps(dict(info, stage=stage, events=events), indent=2))

    mark('read-before')
    rows = trial.observe()
    if trial.phase == 'refusals':
        require(len(rows) == 1, 'wrong number of goals after restart')
        previous = as_object(json.loads(seed.read_text()))
        current = rows[0]
        require(current == previous, 'stored observation changed after restart')
        mark('board-after-restart')
        restored = json.loads(board_seed.read_text())
        require(isinstance(restored, list) and len(restored) == 2, 'missing posts')
        for expected in restored:
            require(expected == trial.article(public_id(as_object(expected))), 'post changed on restart')
        post_id = public_id(as_object(restored[0]))
        next_id = public_id(as_object(restored[1]))
        info['board'] = {'number': post_id, 'successor': next_id, 'restarted': True}
        info.update(verify(current, previous, EXPECTED_VALUE, 'board:' + post_id, post_id))
        info['passed'] = True
        mark('read-after-restart')
        return
    require(not rows, 'workspace already used')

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
            # planning query before submission, after submission and on restart.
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

        def create(title: str, text: str) -> tuple[str, dict[str, object]]:
            require(key('new-post', b'n', until=(b'NewBoardPost',)), 'no post form')
            paste('post-title', title)
            key('post-body-field', b'\t')
            paste('post-body', text)
            key('publish', b'\r')
            deadline = time.monotonic() + 12.
            while time.monotonic() < deadline:
                read(.45)
                rows = tuple(r for r in trial.feed() if r['title'] == title)
                if rows:
                    require(len(rows) == 1, 'duplicate post')
                    number = public_id(rows[0])
                    row = trial.article(number)
                    check_post(row, row, title=title, body=text, count=0)
                    require(row['closed'] is None and row['successor'] is None, 'not open')
                    read(1.)
                    key('first-row', b'\x1b[H')
                    read(.8)
                    return copy('copy-public-number', b'#', number), row
            raise TrialFailure('post not found')

        def article_form(event: str, chord: bytes, ready: bytes) -> None:
            again = b'Pressthekeyagainafterthepostreloads'
            start = stream.tell()
            require(key(event, chord, until=(ready, again)), 'no author action')
            stream.flush()
            seen = CSI.sub(b'', OSC.sub(b'', raw.read_bytes()[start:])).replace(b' ', b'')
            if ready not in seen and again in seen:
                read(1.5)
                require(key(event + '-after-read', chord, until=(ready,)), 'no author form')

        def changed(label: str, post_id: str, previous: dict[str, object],
                    *, comment: bool = False) -> dict[str, object]:
            key(label, b'\r')
            deadline = time.monotonic() + 12.
            field = 'replyCount' if comment else 'authorRevision'
            while time.monotonic() < deadline:
                read(.52)
                row = trial.article(post_id)
                if row[field] != previous[field]:
                    read(1.25)
                    return row
            raise TrialFailure('no board transition')

        def exercise_board() -> str:
            key('knowledge', b'3', until=(b'SignalThreads', b'AllBoard', b'Board'))
            read(1.)
            require(all(p['title'] not in (ORIGINAL_TITLE, FOLLOWUP_TITLE)
                        for p in trial.feed()), 'duplicate setup')
            next_id, later = create(FOLLOWUP_TITLE, 'Send the receipt')
            current_id, start = create(ORIGINAL_TITLE, ORIGINAL_BODY)
            require(current_id != next_id, 'posts must be distinct')
            initial_rev = check_post(start, start, title=ORIGINAL_TITLE, body=ORIGINAL_BODY, count=0)
            article_form('comment', b'c', b'Comment\xc2\xb7Entertosend')
            paste('comment-draft', COMMENT)
            copy('copy-comment-draft', b'\x19', COMMENT)
            discussion = changed('publish-reply', current_id, start, comment=True)
            replied_rev = check_post(discussion, start, title=ORIGINAL_TITLE,
                                     body=ORIGINAL_BODY, count=1)
            require(initial_rev == replied_rev, 'comment made the text stale')
            article_form('edit', b'e', b'Editpost')
            key('replace-title', b'\x15')
            paste('revised-title', EDITED_TITLE)
            key('edit-body-field', b'\t')
            key('replace-body', b'\x15')
            paste('revised-body', EDITED_BODY)
            copy('copy-body-draft', b'\x19', EDITED_BODY)
            edited = changed('save-edit', current_id, discussion)
            edited_rev = check_post(edited, start, title=EDITED_TITLE, body=EDITED_BODY, count=1)
            require(edited['comments'] == discussion['comments'], 'edit changed the comment')
            copy('copy-saved-body', b'y', EDITED_BODY)
            article_form('close', b'x', b'Closepost')
            paste('summary', SUMMARY)
            key('successor-field', b'\t')
            paste('copied-number', next_id)
            closed = changed('save-close', current_id, edited)
            closed_rev = check_post(closed, start, title=EDITED_TITLE, body=EDITED_BODY, count=1)
            require(closed['closed'] == {'closedBy': start['author'], 'summary': SUMMARY}
                    and closed['successor'] == {'postId': next_id}
                    and closed['comments'] == discussion['comments'], 'incomplete close')
            copy('copy-after-close', b'#', current_id)
            key('decline-comment', b'c', until=(b'Thispostisclosedtocomments',))
            read(1.)
            require(trial.article(current_id) == closed, 'closed thread changed')
            article_form('reopen', b'x', b'Reopenpost')
            opened = changed('save-reopen', current_id, closed)
            last = check_post(opened, start, title=EDITED_TITLE, body=EDITED_BODY, count=1)
            versions = (initial_rev, edited_rev, closed_rev, last)
            require(len(set(versions)) == len(versions), 'reused author revision')
            require(opened['closed'] is None and opened['successor'] is None
                    and opened['comments'] == discussion['comments'], 'bad reopen')
            require(trial.article(next_id) == later, 'modified the successor')
            number = copy('copy-after-reopen', b'#', current_id)
            board_seed.write_text(json.dumps([opened, later]))
            info['board'] = {'number': number, 'successor': next_id, 'revisions': len(versions),
                             'replies': 1, 'sameComment': True, 'successorUnchanged': True,
                             'clipboard': ['number', 'draft comment', 'draft body', 'saved body'],
                             'summary': SUMMARY, 'reopened': True}
            return number

        def goal(value: str | None) -> dict[str, object]:
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                read(.40)
                results = trial.observe()
                if len(results) == 1:
                    record = results[0]
                    if value is None or observation(record).get('observedValue') == value:
                        return record
            raise TrialFailure('the submitted state did not reach the server')

        def record(value: str, note: str) -> dict[str, object]:
            ready = key('measure', b'T', until=(b'Observedvalue', b'Recordmeasurement',
                                               b'Evidencereference'))
            require(ready, 'measurement modal did not open')
            paste('value', value)
            key('source', b'\t')
            paste('evidence', note)
            key('record', b'\r')
            result = goal(value)
            read(1.5)
            return result

        try:
            info['loginReady'] = read(8., ('ADMIN·SES'.encode(),))
            read(.8)
            posted = exercise_board()
            mark('board-persisted')
            info['goalsReady'] = key('work', b'2', until=(b'GoalsPipeline', b'Nomatchinggoals',
                                                         b'Selectagoal'))
            read(.7)
            created = key('new', b'n', until=(b'Goaltitle', b'CreateGoal', b'Createagoal'))
            require(created, 'new goal form did not open')
            paste('goal-title', TITLE)
            key('measure-kind', b'\t')
            key('condition', b'\t')
            paste('target', '30 boxes counted')
            key('procedure', b'\t')
            paste('procedure-text', 'Count boxes at each warehouse')
            key('create', b'\r')
            initial = goal(None)
            require(observation(initial)['__typename'] == 'GoalMeasurementNotRecorded',
                    'expected no measurement before entry')
            info.update(beforePhase=initial['phase'], goalId=initial['goalId'],
                        criterion=initial['criterionRevision'])
            # Keep draining refreshes, even if the updated row arrived with the response.
            read(2.0, (b'Countboxesateachwarehouse', b'Recordvalue', TITLE.encode()))
            read(.5)
            first = record(FIRST_VALUE, FIRST_NOTE)
            info['first'] = verify(first, initial, FIRST_VALUE, FIRST_NOTE)
            source_ref = 'board:' + posted
            saved = record(EXPECTED_VALUE, source_ref)
            info.update(verify(saved, initial, EXPECTED_VALUE, source_ref, posted))
            require(observation(first)['actor'] == observation(saved)['actor'],
                    'unexpected actor change')
            seed.write_text(json.dumps(saved))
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
                'NewBoardPost', 'WarehouseCounts', 'Boardpostcreated', 'DispatchTomorrow',
                'Editpost', 'Closepost', 'Reopenpost', 'Postupdated.', 'Copyfield',
                'Thispostisclosedtocomments.', 'Postnumber', 'Onlytheauthor',
                'Thepostchanged.', 'Commentposted', 'Copypostnumber', 'Pressthekeyagain',
                'Goaltitle', 'WarehouseEast', 'Recordmeasurement', 'Observedvalue',
                'Evidencereference', 'Measurementrecorded', 'Refreshgoals', 'Selectagoal',
                'Loadtheserverworkspace', 'Reloadthegoalcriterion', 'Unconfirmed',
                '12of30', '30of30')}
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
