"""Drive the exact release TUI in the A12 disposable workspace only.

The terminal stream stays private. Only the known synthetic observation, its
server readback and input identities are exported. No writes via the API.
"""
import argparse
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
EXPECTED_VALUE = '12 of 30'
EXPECTED_NOTE = 'note:west shelf count'
PLAN = """query ReadStock {
  planning { __typename ... on PlanningSnapshot {
    goals { goalId title criterionRevision phase { kind }
      measurement { __typename ... on GoalMeasurementReported {
        criterionRevision observedValue actor recordedAt
        evidence { __typename ... on EvidenceNote { reference } }
      } }
    }
  } }
}"""
CSI = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]')
OSC = re.compile(rb'\x1b\].*?(?:\x07|\x1b\\)', re.S)


def require(condition: bool, detail: str) -> None:
    if not condition:
        raise RuntimeError(detail)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def as_object(value: object) -> dict[str, object]:
    if isinstance(value, dict) and all(isinstance(key, str) for key in value):
        return {str(k): v for k, v in value.items()}
    raise ValueError("not a JSON object")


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


def verify(row: dict[str, object], before: dict[str, object]) -> dict[str, object]:
    latest = observation(row)
    require(all(row[k] == before[k] for k in ('phase', 'goalId', 'criterionRevision')),
            'changing an observation changed the goal')
    require(latest['__typename'] == 'GoalMeasurementReported', 'missing measurement')
    require(latest['criterionRevision'] == before['criterionRevision'], 'wrong criterion')
    require(latest['observedValue'] == EXPECTED_VALUE, 'wrong measurement')
    evidence = as_object(latest['evidence'])
    require(evidence['__typename'] == 'EvidenceNote' and evidence['reference'] == EXPECTED_NOTE,
            'wrong evidence')
    require(all(isinstance(latest[k], str) and str(latest[k]).strip()
                for k in ('actor', 'recordedAt')), 'missing observation provenance')
    return {'goalId': row['goalId'], 'criterion': row['criterionRevision'],
            'phase': row['phase'], 'value': EXPECTED_VALUE, 'evidence': EXPECTED_NOTE,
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
                              'scenario': 'goal', 'passed': False}
    trace = mark_path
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
        info.update(verify(current, previous))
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
    process = subprocess.Popen(command, stdin=slave, stdout=slave, stderr=slave, env=env)
    os.close(slave)
    with raw.open('wb') as stream:
        def read(duration: float, until: tuple[bytes, ...] = ()) -> None:
            # Labels steer navigation only. The oracle is the authenticated
            # planning query before submission, after submission and on restart.
            deadline = time.monotonic() + duration
            pending = bytearray()
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    return
                if not select.select([master], [], [], max(0., deadline - time.monotonic()))[0]:
                    break
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    return
                if not chunk:
                    break
                stream.write(chunk)
                if b'\x1b[6n' in chunk:
                    os.write(master, b'\x1b[1;1R')
                if until:
                    pending.extend(chunk)
                    plain = CSI.sub(b'', OSC.sub(b'', pending)).replace(b' ', b'')
                    if any(text in plain for text in until):
                        break

        def key(label: str, data: bytes, *, until: tuple[bytes, ...] = ()) -> None:
            require(process.poll() is None, 'terminal exited')
            events.append(label)
            mark(label)
            os.write(master, data)
            read(5.0 if until else 0.22, until)

        def paste(label: str, text: str) -> None:
            key(label, b'\x1b[200~' + text.encode() + b'\x1b[201~')

        def goal(reported: bool) -> dict[str, object]:
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                read(.40)
                results = trial.observe()
                if len(results) == 1:
                    record = results[0]
                    if not reported or observation(record)['__typename'] == 'GoalMeasurementReported':
                        return record
            raise RuntimeError('the submitted state did not reach the server')

        try:
            read(6.0, (b'Pulse', b'Work'))
            read(1.0)
            key('work', b'2', until=(b'GoalsPipeline', b'Nomatchinggoals', b'Selectagoal'))
            read(.7)
            key('new', b'n', until=(b'Goaltitle', b'CreateGoal'))
            paste('goal-title', TITLE)
            key('measure-kind', b'\t')
            key('condition', b'\t')
            paste('target', '30 boxes counted')
            key('procedure', b'\t')
            paste('procedure-text', 'Count boxes at each warehouse')
            key('create', b'\r')
            initial = goal(False)
            require(observation(initial)['__typename'] == 'GoalMeasurementNotRecorded',
                    'expected no measurement before entry')
            info['beforePhase'] = initial['phase']
            # Let the planning refresh complete before opening the form.
            read(2.0, (b'Countboxesateachwarehouse', b'Recordvalue'))
            key('measure', b'm', until=(b'Observedvalue', b'Recordmeasurement'))
            paste('value', EXPECTED_VALUE)
            key('source', b'\t')
            paste('evidence', EXPECTED_NOTE)
            key('record', b'\r')
            saved = goal(True)
            info.update(verify(saved, initial))
            read(1.5)
            seed.write_text(json.dumps(saved))
            key('quit', b'\x11')
            if process.poll() is None:
                key('confirm-quit', b'\x11')
            read(1.)
            info['passed'] = True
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
            info['ptySha256'] = digest(raw.read_bytes())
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
