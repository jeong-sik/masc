"""CLI must return after a keep-alive HTTP response, on success and refusal.

Run with an already-built masc binary; no model or daemon. Uses a temporary
workspace seeded with a host-local operator key exchanged via loopback
POST /api/v1/auth/local-login for an Admin session cookie.
Usage: python3 test/test_keeper_create_cli_exit.py /path/to/masc
"""
import contextlib
import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

BINARY = str(Path(sys.argv.pop(1)).resolve())

# cmdliner's exit status for a command line it could not parse.
CLI_ERROR = 124

LOCAL_OPERATOR_KEY = 'b' * 64
SESSION_COOKIE_VALUE = 'sess-fixture-1.' + ('a' * 64)


@contextlib.contextmanager
def fixture_server(status, body, *, drop_response: bool = False):
    received = []
    login_requests = []

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def do_POST(self):
            request = self.rfile.read(int(self.headers['Content-Length']))
            if self.path == '/api/v1/auth/local-login':
                login_requests.append(json.loads(request))
                payload = json.dumps({'ok': True}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header(
                    'Set-Cookie',
                    f'__Host-masc_session={SESSION_COOKIE_VALUE}; Path=/; HttpOnly; Secure; SameSite=Strict',
                )
                self.send_header('Content-Length', str(len(payload)))
                self.send_header('Connection', 'keep-alive')
                self.end_headers()
                self.wfile.write(payload)
                self.wfile.flush()
                return

            received.append(
                (
                    self.path,
                    self.headers.get('Cookie'),
                    self.headers.get('Origin'),
                    self.headers.get('X-Masc-Csrf-Token'),
                    json.loads(request),
                )
            )
            if drop_response:
                self.close_connection = True
                return
            payload = json.dumps(body).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(payload)))
            # Leave the connection alive: client scope must close it before
            # joining its switch; waiting for server EOF masks the bug.
            self.send_header('Connection', 'keep-alive')
            self.end_headers()
            self.wfile.write(payload)
            self.wfile.flush()

        def log_message(self, format: str, *args: object) -> None:
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_port, received, login_requests
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


def keeper_create(base, port, *extra, host='127.0.0.1'):
    return subprocess.run(
        [BINARY, 'keeper-create', '--base-path', base, '--host', host,
         '--port', str(port), '--name', 'fixture', '--network-mode', 'none',
         '--instructions', 'Read the fixture.', *extra],
        text=True, capture_output=True, timeout=15)


def update_receipt() -> dict[str, object]:
    return {
        'ok': True, 'action': 'up', 'name': 'fixture',
        'detail': {'runtime_sync': 'lane_restarted', 'meta': {'name': 'fixture'}},
    }


class KeeperCreateExitTest(unittest.TestCase):
    def seed_local_operator(self, base):
        """Write a 0600 local-operator.key under <base>/.masc/auth/ so
        keeper-create exchanges it via loopback /api/v1/auth/local-login."""
        auth_dir = Path(base) / '.masc' / 'auth'
        auth_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(auth_dir, 0o700)
        key_path = auth_dir / 'local-operator.key'
        key_path.write_text(LOCAL_OPERATOR_KEY + '\n', encoding='utf-8')
        os.chmod(key_path, 0o600)

    def exercise(self, status, body, expected_text, backend=None):
        with fixture_server(status, body) as (port, received, login_requests):
            with tempfile.TemporaryDirectory() as base:
                self.seed_local_operator(base)
                result = keeper_create(
                    base, port, '--sandbox-profile', 'microvm' if backend else 'docker',
                    *(['--microvm-backend', backend] if backend else []))
        self.assertEqual(result.returncode == 0, status == 200, result.stdout + result.stderr)
        self.assertIn(expected_text, result.stdout + result.stderr)
        self.assertGreaterEqual(len(login_requests), 1)
        self.assertEqual(login_requests[0], {'key': LOCAL_OPERATOR_KEY})
        expected_count = 1 if status == 200 else 2
        self.assertEqual(len(received), expected_count)
        expected_origin = f'http://127.0.0.1:{port}'
        for path, cookie, origin, csrf, payload in received:
            self.assertEqual(path, '/api/v1/keepers/fixture/up')
            self.assertEqual(cookie, f'__Host-masc_session={SESSION_COOKIE_VALUE}')
            self.assertEqual(origin, expected_origin)
            self.assertTrue(csrf and len(csrf) == 64, 'expected 64-hex X-Masc-Csrf-Token header')
            self.assertEqual(payload['name'], 'fixture')
            self.assertNotIn('create_only', payload)
            self.assertEqual(payload.get('microvm_backend'), backend)

    def test_success_response_exits_with_idle_connection(self):
        self.exercise(200, update_receipt(), 'already existed')

    def test_explicit_linux_backend_reaches_server(self):
        for backend in ('nerdctl_kata', 'firecracker'):
            with self.subTest(backend=backend):
                self.exercise(200, update_receipt(), 'already existed', backend=backend)

    def test_create_only_sends_one_conditional_write_and_requires_creation(self) -> None:
        created = {
            'ok': True, 'action': 'up', 'name': 'fixture',
            'detail': {'name': 'fixture', 'sandbox_profile': 'docker', 'network_mode': 'none'},
        }
        cases = (
            (200, created, 0),
            (409, {'ok': False, 'error': 'existing keeper'}, 1),
            (400, {'ok': False, 'error': 'existing keeper'}, 1),
            (200, update_receipt(), 1),
            (200, {**created, 'name': 'someone-else'}, 1),
            (200, {'name': 'fixture'}, 1),
        )
        for status, response, code in cases:
            with self.subTest(response=response), fixture_server(status, response) as server:
                port, received, _ = server
                with tempfile.TemporaryDirectory() as base:
                    self.seed_local_operator(base)
                    result = keeper_create(base, port, '--sandbox-profile', 'docker',
                                           '--create-only')
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertEqual([path for path, *_ in received], ['/api/v1/keepers/fixture/up'])
                payload = received[0][-1]
                self.assertIs(payload['create_only'], True)
                self.assertEqual(payload['network_mode'], 'none')
                self.assertEqual(payload['instructions'], 'Read the fixture.')

    def test_disconnect_after_receiving_the_declaration_does_not_repeat_it(self) -> None:
        for flags in ((), ('--create-only',)):
            with self.subTest(flags=flags), fixture_server(200, {}, drop_response=True) as server:
                port, received, _ = server
                with tempfile.TemporaryDirectory() as base:
                    self.seed_local_operator(base)
                    result = keeper_create(base, port, '--sandbox-profile', 'docker', *flags)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual([path for path, *_ in received], ['/api/v1/keepers/fixture/up'])

    def test_backend_flag_conflicts_with_editor(self):
        with tempfile.TemporaryDirectory() as base:
            result = subprocess.run([BINARY, 'keeper-create', '--base-path', base, '--edit',
                                     '--microvm-backend', 'nerdctl_kata'],
                                    text=True, capture_output=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('cannot be combined', result.stderr)

    def test_saved_workspace_port_is_the_target_without_a_port_flag(self):
        """Without --port the declaration goes where every other command looks:
        the workspace's saved port, not a port written in code."""
        with fixture_server(200, update_receipt()) as (port, received, login_requests):
            with tempfile.TemporaryDirectory() as base:
                self.seed_local_operator(base)
                config = Path(base) / '.masc' / 'config'
                config.mkdir(parents=True, exist_ok=True)
                (config / 'connection.toml').write_text(
                    f'[server]\nhttp_port = {port}\n', encoding='utf-8')
                env = {key: value for key, value in os.environ.items() if key != 'MASC_HTTP_PORT'}
                result = subprocess.run(
                    [BINARY, 'keeper-create', '--base-path', base, '--host', '127.0.0.1',
                     '--name', 'fixture', '--network-mode', 'none',
                     '--instructions', 'Read the fixture.', '--sandbox-profile', 'docker'],
                    text=True, capture_output=True, timeout=15, env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([path for path, *_ in received], ['/api/v1/keepers/fixture/up'])
        self.assertEqual(received[0][2], f'http://127.0.0.1:{port}')

    def test_unauthorized_response_exits_with_idle_connection(self):
        self.exercise(401, {'error': 'fixture refusal'}, 'fixture refusal')

    def test_non_loopback_host_is_refused_before_any_request(self):
        with fixture_server(200, {'name': 'fixture'}) as (port, received, login_requests):
            with tempfile.TemporaryDirectory() as base:
                self.seed_local_operator(base)
                result = keeper_create(
                    base, port, '--sandbox-profile', 'docker', host='example.com')
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn('Nothing was created.', result.stderr)
        self.assertEqual(received, [])
        self.assertEqual(login_requests, [])

    def test_missing_local_operator_credential_fails_closed(self):
        with fixture_server(200, {'name': 'fixture'}) as (port, received, login_requests):
            with tempfile.TemporaryDirectory() as base:
                result = keeper_create(base, port, '--sandbox-profile', 'docker')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(received, [])
        self.assertEqual(login_requests, [])

    def test_legacy_token_and_agent_flags_are_refused_before_any_request(self):
        with fixture_server(200, {'name': 'fixture'}) as (port, received, login_requests):
            with tempfile.TemporaryDirectory() as base:
                for flag, value in (('--token', 'fixture-token'), ('--agent', 'fixture-agent')):
                    result = keeper_create(base, port, '--sandbox-profile', 'docker', flag, value)
                    self.assertEqual(result.returncode, CLI_ERROR, result.stdout + result.stderr)
                    self.assertIn(f"unknown option '{flag}'", result.stderr)
                    self.assertNotIn(value, result.stdout + result.stderr)
        self.assertEqual(received, [])
        self.assertEqual(login_requests, [])


if __name__ == '__main__':
    unittest.main()
