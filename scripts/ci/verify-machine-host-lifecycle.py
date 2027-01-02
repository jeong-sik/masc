#!/usr/bin/env python3
"""Remote Linux CI proof of real host attachment; uses only synthetic media."""
import argparse
import base64
from contextlib import closing
import hashlib
from http.client import HTTPConnection, HTTPException
import http.server
import json
import os
import re
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import urllib.parse

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
from mcp_http_wire import response_for


# Zero-filled stand-ins for the C-BIOS ROMs and cartridge, keyed by worker volume path.
MSX_FIXTURE_CART = 'fixture.rom'
MSX_FIXTURE_FILES = (
    ('/state/.masc/msx/bios/cbios_main_msx2.rom', 32768),
    ('/state/.masc/msx/bios/cbios_logo_msx2.rom', 16384),
    ('/state/.masc/msx/bios/cbios_sub.rom', 16384),
    ('/state/.masc/msx/carts/' + MSX_FIXTURE_CART, 16384),
)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def command(args, **kwargs):
    return subprocess.check_output(args, text=True, timeout=90, **kwargs).strip()


def operator_session(binary, base, port, env):
    # Lane attach and detach need CanAdmin, which no PAT carries: sign in as the
    # workspace's local operator and send its session the way a browser does.
    command([str(binary), 'login', '--base-path', str(base), '--port', str(port)], env=env)
    cookie = '__Host-masc_session=' + (base / '.masc/auth/local-operator.session').read_text().strip()
    origin = 'http://127.0.0.1:' + str(port)
    with closing(HTTPConnection('127.0.0.1', port, timeout=10)) as connection:
        connection.request('GET', '/auth/session', headers={'Cookie': cookie})
        with connection.getresponse() as response:
            if not 200 <= response.status < 300:
                raise RuntimeError(f'GET /auth/session returned HTTP {response.status}')
            csrf = json.load(response)['csrf_token']
    assert cookie and csrf
    return {'Cookie': cookie, 'Origin': origin, 'x-masc-csrf-token': csrf}


def wait_for(label, read, accept, server):
    # CI observation deadline, never a production machine/agent lifetime policy.
    deadline = time.monotonic() + 90
    while True:
        if server.poll() is not None:
            raise RuntimeError('host exited during ' + label)
        value = read()
        if accept(value):
            return value
        if time.monotonic() >= deadline:
            raise TimeoutError(label + ': last observation ' + repr(value))
        time.sleep(0.25)


class Sink(http.server.BaseHTTPRequestHandler):
    requests = []

    def parse_request(self):
        accepted = super().parse_request()
        if accepted:
            self.requests.append({'method': self.command, 'path': self.path})
        return accepted

    def do_POST(self):
        self.send_response(503)
        self.end_headers()

    def do_GET(self):
        self.send_response(503)
        self.end_headers()

    def log_message(self, *_args):
        pass


class Host:
    def __init__(self, port, session, artifact):
        self.port = port
        self.session_headers, self.artifact = session, artifact
        self.session = None
        self.version = None
        self.sequence = 0
        self.journal = (artifact / 'http.jsonl').open('w')

    def http(self, path, payload=None, *, rpc_id=None):
        headers = {**self.session_headers, 'Accept': 'application/json, text/event-stream',
                   'Connection': 'close'}
        if self.session:
            headers['Mcp-Session-Id'] = self.session
        if self.version:
            headers['MCP-Protocol-Version'] = self.version
        data = None if payload is None else json.dumps(payload).encode()
        if data is not None:
            headers['Content-Type'] = 'application/json'
        method = 'GET' if data is None else 'POST'
        with closing(HTTPConnection('127.0.0.1', self.port, timeout=30)) as connection:
            connection.request(method, path, body=data, headers=headers)
            with connection.getresponse() as response:
                status = response.status
                session = response.headers.get('Mcp-Session-Id')
                if session:
                    self.session = session
                if rpc_id is not None and status == 200:
                    value = response_for(response, response.headers.items(), rpc_id)
                else:
                    body = response.read()
                    value = json.loads(body) if body else None
        # Credentials/session headers are deliberately never serialized.
        self.journal.write(json.dumps({'path': path, 'request': payload,
                                      'status': status, 'response': value}) + '\n')
        self.journal.flush()
        return status, value

    def rpc(self, method, params):
        self.sequence += 1
        status, value = self.http('/mcp', {'jsonrpc': '2.0', 'id': self.sequence,
            'method': method, 'params': params}, rpc_id=self.sequence)
        assert status == 200 and value['id'] == self.sequence, (status, value)
        assert 'error' not in value, value
        return value['result']

    def tools(self):
        """The listed tools and, for each shared-machine tool, its machines."""
        names, machines, cursor, seen = set(), {}, None, set()
        while True:
            page = self.rpc('tools/list', {} if cursor is None else {'cursor': cursor})
            for tool in page['tools']:
                assert tool['name'] not in names, 'duplicate tool name'
                names.add(tool['name'])
                if tool['name'].startswith('masc_machine_'):
                    machines[tool['name']] = set(tool['inputSchema']['properties']['machine']['enum'])
            cursor = page.get('nextCursor')
            if cursor is None:
                return names, machines
            assert cursor not in seen, 'pagination cycle'
            seen.add(cursor)

    def call(self, machine, operation, arguments=None):
        value = self.rpc('tools/call', {'name': 'masc_machine_' + operation,
                                      'arguments': {'machine': machine, **(arguments or {})}})
        assert value.get('isError') is not True, value
        return value

    def api(self, path, payload=None):
        status, value = self.http('/api/v1/lane-addons' + path, payload)
        assert status == 200, (status, value)
        return value

    def inspect(self, ident):
        result = self.api('?' + urllib.parse.urlencode({'instance_id': ident}))
        matches = [i for i in result['instances'] if i['instance_id'] == ident]
        assert len(matches) == 1, result
        if matches[0]['phase']['kind'] == 'failed':
            raise RuntimeError(str(matches[0]['phase']))
        return matches[0]

    def live(self, machine):
        return self.http('/api/v1/lane-addons/live?source_kind=' + machine + '_capture')

    def screen_png(self, machine):
        path = '/api/v1/lane-addons/live/screen.png?source_kind=' + machine + '_capture'
        headers = {**self.session_headers, 'Connection': 'close'}
        with closing(HTTPConnection('127.0.0.1', self.port, timeout=30)) as connection:
            connection.request('GET', path, headers=headers)
            with connection.getresponse() as response:
                status = response.status
                content_type = response.headers.get('Content-Type')
                body = response.read()
        self.journal.write(json.dumps({'path': path, 'status': status,
                                      'content_type': content_type, 'bytes': len(body)}) + '\n')
        self.journal.flush()
        return status, content_type, body


def png(host, machine, suffix):
    result = host.call(machine, 'screen')
    pictures = [i for i in result['content'] if i['type'] == 'image']
    assert len(pictures) == 1 and pictures[0]['mimeType'] == 'image/png'
    content = base64.b64decode(pictures[0]['data'], validate=True)
    assert content.startswith(b'\x89PNG\r\n\x1a\n')
    (host.artifact / (machine + '-' + suffix + '.png')).write_bytes(content)
    return result['structuredContent']


def absent(host, machine):
    status, value = host.live(machine)
    assert status == 503, (status, value)
    # A generic observation failure is insufficient: require the explicit absence.
    assert value == {'code': 'machine_observation_unavailable',
                     'error': 'No attached shared machine worker is available'}, value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--expected-source', required=True)
    parser.add_argument('--artifact', type=Path, required=True)
    args = parser.parse_args()
    source, artifact = args.source.resolve(), args.artifact.resolve()
    artifact.mkdir(parents=True, exist_ok=False)
    assert re.fullmatch(r'[0-9a-f]{40}', args.expected_source), 'expected-source must be a full lowercase SHA'
    assert command(['git', '-C', str(source), 'rev-parse', 'HEAD']) == args.expected_source
    binary = source / '_build/default/bin/main_eio.exe'
    receipt = {'source_commit': args.expected_source, 'workflow_commit': os.environ.get('GITHUB_SHA'),
               'workflow_run_id': os.environ.get('GITHUB_RUN_ID'),
               'host_sha256': digest(binary), 'checks': [], 'instances': {},
               'scope': 'Native host public tool and active-context lifecycle; not Keeper prompt injection, installation reconciliation, deployment or game play'}
    manifests = {m: tomllib.loads((source / 'addons' / (m + '-machine') / 'lane.toml').read_text())
                 for m in ('msx', 'dos')}
    exports = {m: set(v['world']['tools']['export']) for m, v in manifests.items()}
    all_exports = exports['msx'] | exports['dos']
    assert exports['msx'].isdisjoint(exports['dos'])
    # All images are built from the same explicit source before this probe.
    for machine, manifest in manifests.items():
        meta, = json.loads(command(['docker', 'image', 'inspect', manifest['image']]))
        assert meta['Architecture'] == 'amd64'
        assert meta['Config']['Labels']['org.opencontainers.image.revision'] == args.expected_source
        receipt.setdefault('images', {})[machine] = meta['Id']
        receipt.setdefault('workers', {})[machine] = {
            'sha256': digest(source / 'addons' / ('masc-' + machine + '-addon-worker')),
            'manifest_sha256': digest(source / 'addons' / (machine + '-machine') / 'lane.toml')}
    with tempfile.TemporaryDirectory(prefix='masc-host-lifecycle-') as temporary:
        base = Path(temporary).resolve()
        raw_log = base / 'host.raw.log'
        bootstrap = source / 'scripts/harness/lib/server_bootstrap.sh'
        env = {key: os.environ[key] for key in ('PATH', 'HOME', 'LANG', 'TMPDIR') if key in os.environ}
        env.update({'MASC_OTEL_ENABLED': '0'})
        command(['bash', '-c', 'source "$1"; harness_seed_server_config "$2" "$3"',
                 'seed', str(bootstrap), str(source), str(base)], env=env)
        sink = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Sink)
        thread = threading.Thread(target=sink.serve_forever, daemon=True)
        thread.start()
        runtime = base / '.masc/config/runtime.toml'
        contents = runtime.read_text()
        assert contents.count('http://127.0.0.1:9/v1') == 1
        runtime.write_text(contents.replace('http://127.0.0.1:9/v1',
                           'http://127.0.0.1:' + str(sink.server_port) + '/v1'))
        with socket.socket() as reservation:
            reservation.bind(('127.0.0.1', 0))
            port = reservation.getsockname()[1]
        host, session, server = None, {}, None
        identities = {}
        log = raw_log.open('wb')
        try:
            server = subprocess.Popen([str(binary), '--host', '127.0.0.1', '--port', str(port),
                '--base-path', str(base)], env=env, cwd=base, stdout=log, stderr=subprocess.STDOUT)
            def ready():
                try:
                    with closing(HTTPConnection('127.0.0.1', port, timeout=2)) as connection:
                        connection.request('GET', '/health/ready')
                        with connection.getresponse() as response:
                            return response.status == 200
                except (OSError, HTTPException):
                    return False
            wait_for('host readiness', ready, bool, server)
            session = operator_session(binary, base, port, env)
            host = Host(port, session, artifact)
            whoami_status, whoami = host.http('/api/v1/auth/whoami')
            assert whoami_status == 200, (whoami_status, whoami)
            operator_id = whoami['principal']['id']
            assert isinstance(operator_id, str) and operator_id, whoami
            initialized = host.rpc('initialize', {'protocolVersion': '2025-11-25',
                'clientInfo': {'name': 'machine-host-proof', 'version': '1'}, 'capabilities': {}})
            host.version = initialized['protocolVersion']
            status, _ = host.http('/mcp', {'jsonrpc': '2.0', 'method': 'notifications/initialized'})
            assert status in (200, 202, 204)
            baseline, machine_tools = host.tools()
            assert not (baseline & all_exports) and not machine_tools

            def serves(attached):
                # Every machine attached now is offered through the shared tools,
                # no other one is, and no worker tool is listed beside them.
                names, machine_tools = host.tools()
                assert names - set(machine_tools) == baseline
                for tool in ('load', 'screen', 'press', 'step', 'save', 'restore'):
                    assert machine_tools.get('masc_machine_' + tool, set()) == attached, (tool, machine_tools)
                assert set().union(*machine_tools.values()) == attached

            for machine in manifests:
                absent(host, machine)
            receipt['checks'].append('detached_tools_and_active_context_absent')
            active = set()
            for machine, manifest in manifests.items():
                attached = host.api('/attach', {'manifest_path': str(source / 'addons' / (machine + '-machine') / 'lane.toml'),
                    'run_id': 'host-proof-' + machine, 'binding': {'sources': []}})
                ident = attached['instance_id']
                owner = [str(base / '.masc/lane-addons'),
                         json.dumps(['manual', ident], separators=(',', ':')), manifest['id']]
                identities[machine] = {'instance_id': ident, 'owner': owner}
                entry = wait_for('attach ' + machine, lambda: host.inspect(ident),
                    lambda e: e['phase']['kind'] in ('attached', 'observing') and e['observation_seq'] > 0, server)
                resource = entry['resource']
                assert resource['kind'] == 'container', resource
                container = resource['id']
                assert isinstance(container, str) and container, resource
                identities[machine]['container_id'] = container
                meta, = json.loads(command(['docker', 'container', 'inspect', container]))
                assert meta['Config']['Labels']['masc.lane.instance'] == ident
                assert meta['Image'] == receipt['images'][machine]
                assert meta['State']['Running'] is True
                mount, = [m for m in meta['Mounts'] if m['Destination'] == '/state']
                assert mount['Type'] == 'volume'
                volume = mount['Name']
                volume_meta, = json.loads(command(['docker', 'volume', 'inspect', volume]))
                assert json.loads(volume_meta['Labels']['masc.lane.state.owner']) == owner
                identities[machine].update({'volume': volume, 'owner': owner})
                receipt['instances'][machine] = dict(identities[machine])
                active.add(machine)
                serves(active)
                if machine == 'msx':
                    absent(host, 'dos')
                    # A load requires a cartridge and a boot needs the BIOS. Provision zero-filled
                    # stand-ins into this owned new volume only.
                    for path, size in MSX_FIXTURE_FILES:
                        subprocess.run(['docker', 'exec', '-i', container, 'sh', '-c',
                            'mkdir -p "$(dirname "$1")" && cat > "$1"', 'sh', path],
                            input=bytes(size), check=True, timeout=30)
                else:
                    # An idle worker has no loaded guest. Provision only this owned new volume.
                    fixture = bytes.fromhex('b409ba0d01cd21b400cd16ebfa') + b'HI$'
                    subprocess.run(['docker', 'exec', '-i', container, 'sh', '-c',
                        'mkdir -p /state/.masc/dos/programs && cat > /state/.masc/dos/programs/hello.com'],
                        input=fixture, check=True, timeout=30)
                host.call(machine, 'load', {'program': MSX_FIXTURE_CART if machine == 'msx' else 'hello.com'})
                before = png(host, machine, 'before')
                if machine == 'msx':
                    host.call(machine, 'step', {'frames': 1})
                else:
                    assert 'HI' in before['screen_text']
                    assert before['controller'] == operator_id
                    host.call(machine, 'press', {'keys': ['space']})
                after = png(host, machine, 'after')
                clock = 'frame' if machine == 'msx' else 'steps'
                assert after[clock] > before[clock]
                # Explicit public refresh; no direct access to worker control ports.
                host.api('/observe', {'instance_id': ident})
                def context():
                    snapshot = host.api('?' + urllib.parse.urlencode({'instance_id': ident}))
                    return snapshot, host.live(machine)
                def current_context(value):
                    snapshot, (status, live) = value
                    rows = snapshot['rows']
                    return (status == 200 and live.get('state') == 'changed'
                        and not live.get('refreshing') and len(rows) == 1
                        and rows[0]['clock']['value'] == str(after[clock])
                        and snapshot['instances'][0]['observation_seq'] == live['observation_seq'])
                snapshot, (status, live) = wait_for('live ' + machine, context, current_context, server)
                assert status == 200 and live['source_kind'] == machine + '_capture'
                row, = snapshot['rows']
                assert row['lane_id'] == ident + '/' + machine + '/screen'
                assert live['incarnation'] == row['subject_id']
                # The frame JSON names the PNG blob; the screen route sends the PNG file.
                screen = live['screen']
                assert screen['format'] == 'png' and set(screen) == {'format', 'width', 'height', 'png'}
                status, content_type, picture = host.screen_png(machine)
                assert status == 200 and content_type == 'image/png', (status, content_type)
                assert picture.startswith(b'\x89PNG\r\n\x1a\n') and picture[12:16] == b'IHDR'
                assert (int.from_bytes(picture[16:20], 'big'), int.from_bytes(picture[20:24], 'big')) \
                    == (screen['width'], screen['height'])
                assert hashlib.sha256(picture).hexdigest() == screen['png']['sha256']
                # The blob is the PNG file itself, stored under a .png name.
                sha = screen['png']['sha256']
                assert screen['png']['uri'] == 'lane-png:' + sha, screen['png']
                evidence = base / '.masc/lane-addons/evidence' / sha[:2]
                assert (evidence / (sha + '.png')).read_bytes() == picture
                assert not (evidence / (sha + '.json')).exists()
                receipt['instances'][machine]['live'] = {k: v for k, v in live.items() if k != 'screen'}
                rows = host.api('/slice?' + urllib.parse.urlencode({'run_id': 'host-proof-' + machine}))['rows']
                assert rows and any(r['lane_id'] == ident + '/' + machine + '/screen' for r in rows)
                receipt['checks'].append(machine + '_attached_declared_tools_native_execution_and_context')
            for machine in ('msx', 'dos'):
                identity = identities[machine]
                host.api('/detach', {'instance_id': identity['instance_id']})
                wait_for('detach ' + machine, lambda: host.inspect(identity['instance_id']),
                    lambda e: e['phase']['kind'] == 'detached', server)
                active.remove(machine)
                serves(active)
                absent(host, machine)
                remaining = json.loads(command(['docker', 'container', 'ls', '-a', '--filter',
                    'label=masc.lane.instance=' + identity['instance_id'], '--format', '{{json .ID}}']) or 'null')
                assert remaining is None, 'host detach left its container'
                rows = host.api('/slice?' + urllib.parse.urlencode({'run_id': 'host-proof-' + machine}))['rows']
                assert rows, 'detach must preserve historical evidence'
                if machine == 'msx':
                    host.call('dos', 'press', {'keys': ['space']})
                    png(host, 'dos', 'after-msx-detach')
                receipt['checks'].append(machine + '_detached_tools_context_and_container_absent_history_retained')
            assert all(r == {'method': 'GET', 'path': '/v1/models'} for r in Sink.requests), Sink.requests
            receipt['checks'].append('no_model_generation_only_catalog_discovery')
            receipt['status'] = 'passed'
        finally:
            cleanup = []
            if server is not None and server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=10)
            log.close()
            if host is not None:
                host.journal.close()
            # Cleanup can remove only containers bearing an exact observed instance
            # label, and volumes whose complete ownership tuple was verified.
            for identity in identities.values():
                try:
                    ids = command(['docker', 'container', 'ls', '-aq', '--filter',
                                   'label=masc.lane.instance=' + identity['instance_id']]).split()
                    for ident in ids:
                        command(['docker', 'container', 'rm', '--force', ident])
                    volumes = command(['docker', 'volume', 'ls', '-q', '--filter',
                                       'label=masc.lane.state.owner']).split()
                    removed = []
                    for volume in volumes:
                        meta, = json.loads(command(['docker', 'volume', 'inspect', volume]))
                        if json.loads(meta['Labels']['masc.lane.state.owner']) == identity['owner']:
                            command(['docker', 'volume', 'rm', volume])
                            removed.append(volume)
                    cleanup.append({'instance_id': identity['instance_id'], 'cleaned': True,
                                    'removed_volumes': removed})
                except (subprocess.SubprocessError, AssertionError, KeyError, ValueError) as error:
                    cleanup.append({'instance_id': identity['instance_id'], 'cleaned': False,
                                    'error': str(error)})
            # A failed attach response may omit its ID after creating state.
            # Report any uncollected volume from this unique workspace rather
            # than claiming complete cleanup from only the received receipts.
            residual = []
            try:
                volumes = command(['docker', 'volume', 'ls', '-q', '--filter',
                                   'label=masc.lane.state.owner']).split()
                for volume in volumes:
                    meta, = json.loads(command(['docker', 'volume', 'inspect', volume]))
                    owner = json.loads(meta['Labels']['masc.lane.state.owner'])
                    if isinstance(owner, list) and owner and owner[0] == str(base / '.masc/lane-addons'):
                        residual.append(volume)
            except (subprocess.SubprocessError, KeyError, ValueError) as error:
                residual.append('cleanup inventory unavailable: ' + str(error))
            receipt['residual_workspace_volumes'] = residual
            sink.shutdown()
            sink.server_close()
            thread.join(timeout=5)
            receipt['provider_requests'] = Sink.requests
            receipt['cleanup'] = cleanup
            # Only this no-secret fixture runs in the process; redact the
            # operator credentials even if an unexpected diagnostic prints them.
            content = raw_log.read_text(errors='replace') if raw_log.exists() else ''
            secrets = {session[key] for key in ('Cookie', 'x-masc-csrf-token') if key in session}
            secrets |= {value.split('=', 1)[1] for value in secrets if value.startswith('__Host-masc_session=')}
            auth_dir = base / '.masc/auth'
            operator_files = [auth_dir / ('local-operator.' + kind) for kind in ('key', 'session', 'pat')]
            for token_file in [*auth_dir.glob('*.token'), *(f for f in operator_files if f.exists())]:
                value = token_file.read_text().strip()
                if value:
                    secrets.add(value)
            for value in secrets:
                content = content.replace(value, '[REDACTED]')
            (artifact / 'host.log').write_text(content)
            if (any(r != {'method': 'GET', 'path': '/v1/models'} for r in Sink.requests)
                    or residual or any(not row['cleaned'] for row in cleanup)):
                receipt['status'] = 'failed'
            receipt.setdefault('status', 'failed')
            (artifact / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
        assert receipt['status'] == 'passed', receipt
    print(json.dumps({'status': receipt['status'], 'checks': receipt['checks']}))


if __name__ == '__main__':
    main()
