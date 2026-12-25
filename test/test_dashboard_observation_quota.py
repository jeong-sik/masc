"""Native H1 burst proof: observations do not spend the MCP operation bucket."""
import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, ProxyHandler, build_opener

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "lib"))
from mcp_http_wire import response_for


def local_operator_login(port, base):
    key = (base / '.masc/auth/local-operator.key').read_text().strip()
    origin = f'http://127.0.0.1:{port}'
    connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
    try:
        connection.request(
            'POST',
            '/api/v1/auth/local-login',
            body=json.dumps({'key': key}).encode(),
            headers={'Content-Type': 'application/json', 'Origin': origin},
        )
        response = connection.getresponse()
        body = response.read()
        assert response.status == 200, (response.status, body)
        cookie_val = None
        for header_name, header_val in response.getheaders():
            if header_name.lower() == 'set-cookie':
                pair = header_val.split(';', 1)[0].strip()
                if pair.startswith('__Host-masc_session='):
                    cookie_val = pair.split('=', 1)[1]
                    break
        assert cookie_val, 'missing __Host-masc_session Set-Cookie'
        assert cookie_val.encode() not in body, 'session cookie leaked into JSON body'
        return key, cookie_val, json.loads(body)['csrf_token']
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', type=Path, required=True)
    args = parser.parse_args()
    binary = args.binary.resolve()
    fixtures = Path(__file__).resolve().parent.parent / 'scripts/fixtures/release-evidence'
    with tempfile.TemporaryDirectory(prefix='masc-observation-quota-') as temporary:
        root = Path(temporary).resolve()
        base = root / 'workspace'
        home = root / 'home'
        xdg = root / 'xdg'
        base.mkdir(mode=0o700)
        home.mkdir(mode=0o700)
        xdg.mkdir(mode=0o700)
        config = base / '.masc/config'
        config.mkdir(parents=True)
        shutil.copyfile(fixtures / 'runtime.toml', config / 'runtime.toml')
        # Zero refill makes the burst assertions independent of machine speed.
        with (config / 'runtime.toml').open('a') as runtime_toml:
            runtime_toml.write('\n[transport]\nrate_limit_per_sec = 0.0\nrate_burst = 100\n'
                               'agent_rate_limit_per_sec = 0.0\nagent_rate_burst = 4\n')
        assets = root / 'assets/dashboard/assets'
        assets.mkdir(parents=True)
        (assets / 'fixture.js').write_text('/* quota observation fixture */\n')
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            port = sock.getsockname()[1]
        origin = f'http://127.0.0.1:{port}'
        env = {key: value for key, value in os.environ.items() if key in ('PATH', 'TMPDIR', 'LANG', 'LC_ALL', 'USER', 'SHELL')}
        env.update(HOME=str(home), XDG_CONFIG_HOME=str(xdg),
                   MASC_ASSETS_DIR=str(root / 'assets'),
                   MASC_KEEPER_AUTONOMOUS_ENABLED='false')
        opener = build_opener(ProxyHandler({}))
        observations = []
        session_state = {'key': None, 'cookie': None, 'csrf': None}

        def http(path, body=None, *, invalid_bearer=False, anonymous=False, method=None, extra=None):
            headers = {'Content-Type': 'application/json',
                       'Accept': 'application/json, text/event-stream',
                       'Origin': origin}
            if invalid_bearer:
                headers['Authorization'] = 'Bearer invalid-fixture-token'
            elif not anonymous and session_state['cookie'] is not None:
                headers['Cookie'] = f"__Host-masc_session={session_state['cookie']}"
                headers['X-Masc-Csrf-Token'] = session_state['csrf']
            headers.update(extra or {})
            request = Request(origin + path,
                data=None if body is None else json.dumps(body).encode(), headers=headers, method=method)
            try:
                response = opener.open(request, timeout=10)
            except HTTPError as error:
                response = error
            with response:
                status, data = response.status, response.read()
                if path == '/mcp' and status == 200:
                    raw = json.dumps(response_for(data, response.headers.items(), body['id']))
                else:
                    raw = data.decode()
            if session_state['cookie']:
                assert session_state['cookie'] not in raw, 'session cookie echoed'
            if session_state['key']:
                assert session_state['key'] not in raw, 'local operator key echoed'
            observations.append({'method': request.get_method(), 'path': path, 'status': status})
            return status, raw

        with (root / 'server.log').open('wb') as log:
            process = subprocess.Popen([str(binary), 'start', '--base-path', str(base), '--host', '127.0.0.1', '--port', str(port)],
                                       cwd=base, env=env, stdout=log, stderr=subprocess.STDOUT)
            try:
                deadline = time.monotonic() + 60
                while True:
                    assert process.poll() is None, (root / 'server.log').read_text()[-8000:]
                    try:
                        status, raw = http('/health/ready', anonymous=True)
                        if status == 200 and json.loads(raw).get('ready') is True:
                            break
                    except (URLError, OSError):
                        pass
                    assert time.monotonic() < deadline, 'native server did not become ready'
                    time.sleep(0.02)
                key, cookie_val, csrf = local_operator_login(port, base)
                session_state.update(key=key, cookie=cookie_val, csrf=csrf)
                for _ in range(60):
                    status, raw = http('/dashboard/assets/fixture.js')
                    assert status == 200 and 'quota observation fixture' in raw, (status, raw)
                for _ in range(4):
                    status, raw = http('/api/v1/providers')
                    assert status == 200, (status, raw)
                for _ in range(8):
                    status, raw = http('/api/v1/dashboard/browser-lane/clients')
                    if status == 200:
                        assert 'clients' in json.loads(raw)['data'], (status, raw)
                    else:
                        assert status == 503 and json.loads(raw)['error'] == 'no browser Add-on is attached', (status, raw)
                meta = {'io.modelcontextprotocol/protocolVersion': '2026-07-28',
                        'io.modelcontextprotocol/clientInfo': {'name': 'quota-fixture', 'version': '1'},
                        'io.modelcontextprotocol/clientCapabilities': {}}
                def mcp(index):
                    return http('/mcp', {'jsonrpc': '2.0', 'id': index, 'method': 'tools/call',
                        'params': {'name': 'masc_status', 'arguments': {}, '_meta': meta}},
                        extra={'mcp-protocol-version': '2026-07-28', 'mcp-method': 'tools/call',
                               'mcp-name': 'masc_status'})
                for index in range(4):
                    status, raw = mcp(index)
                    assert status == 200, (index, status, raw)
                    result = json.loads(raw)
                    assert 'result' in result and not result['result'].get('isError'), result
                status, raw = mcp(4)
                assert status == 429 and json.loads(raw)['message'] == 'Per-agent rate limit exceeded', (status, raw)
                status, raw = http('/api/v1/dashboard/browser-lane/interact', {})
                assert status == 429 and json.loads(raw)['message'] == 'Per-agent rate limit exceeded', (status, raw)
                permission_reads = ('/api/v1/dashboard/workspace-memory-curator',
                                    '/api/v1/operator/digest')
                for path in permission_reads:
                    status, raw = http(path)
                    assert status == 200, (path, status, raw)
                for path in ('/dashboard/assets/fixture.js', '/api/v1/providers'):
                    status, raw = http(path)
                    assert status == 200, (path, status, raw)
                status, raw = http('/api/v1/dashboard/browser-lane/clients')
                if status == 200:
                    assert 'clients' in json.loads(raw)['data'], (status, raw)
                else:
                    assert status == 503 and json.loads(raw)['error'] == 'no browser Add-on is attached', (status, raw)
                status, _ = http('/api/v1/providers', invalid_bearer=True)
                assert status in (401, 403), status
                status, _ = http('/api/v1/dashboard/browser-lane/clients', invalid_bearer=True)
                assert status in (401, 403), status
                status, raw = http('/api/v1/dashboard/browser-lane/clients')
                if status == 200:
                    assert 'clients' in json.loads(raw)['data'], (status, raw)
                else:
                    assert status == 503 and json.loads(raw)['error'] == 'no browser Add-on is attached', (status, raw)
                status, raw = http('/api/v1/dashboard/browser-lane/read', {})
                assert status == 429 and json.loads(raw)['message'] == 'Per-agent rate limit exceeded', (status, raw)
                for _ in range(100):
                    status, raw = http('/dashboard/assets/fixture.js')
                    if status == 429:
                        assert json.loads(raw)['message'] == 'Rate limit exceeded', raw
                        break
                    assert status == 200, (status, raw)
                else:
                    raise AssertionError('IP resource limit disappeared')
                print('DASHBOARD_OBSERVATION_QUOTA ' + json.dumps({'protocol': 'h1', 'asset_reads_before_operations': 60,
                    'authorized_reads_before_operations': 4, 'MCP_operations_accepted': 4,
                    'operation_quota_exhaustion_enforced': True, 'auth_still_required': True,
                    'permission_reads_after_exhaustion': list(permission_reads),
                    'IP_quota_exhaustion_enforced': True, 'requests': observations}))
            finally:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == '__main__':
    main()
