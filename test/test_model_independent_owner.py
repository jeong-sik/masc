#!/usr/bin/env python3
"""Native owner/settings boot without a usable model. No provider or guest calls."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import tempfile
import time
import unittest
from urllib.request import Request, urlopen
from urllib.error import HTTPError, URLError

BINARY = None


def runtime_without_exact_output_lanes(text):
    kept, skip, removed_lanes = [], False, 0
    for line in text.splitlines(keepends=True):
        if line.lstrip().startswith('['):
            skip = line.lstrip().startswith('[runtime.exact_output_lanes')
            if skip:
                removed_lanes += 1
        if not skip:
            kept.append(line)
    if removed_lanes == 0:
        raise AssertionError(
            'runtime fixture no longer declares an exact-output lane section; '
            'update test/test_model_independent_owner.py together with '
            'scripts/fixtures/release-evidence/runtime.toml.'
        )
    return ''.join(kept)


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
        if response.status != 200:
            raise AssertionError(f'local-login failed ({response.status}): {body!r}')
        cookie_val = None
        for header_name, header_val in response.getheaders():
            if header_name.lower() == 'set-cookie':
                pair = header_val.split(';', 1)[0].strip()
                if pair.startswith('__Host-masc_session='):
                    cookie_val = pair.split('=', 1)[1]
                    break
        if not cookie_val:
            raise AssertionError('local-login did not return __Host-masc_session')
        return key, cookie_val, json.loads(body)['csrf_token']
    finally:
        connection.close()


class OwnerWithoutModel(unittest.TestCase):
    def test_owner_auth_and_settings_survive_missing_or_invalid_runtime(self):
        invalid = '[runtime]\ndefault = "missing.model"\n'
        # The file at boot, what the server lacks with it, and what the save that
        # corrects it answers of the internal jobs: the seed has them, and the seed
        # without lanes has none.
        started = {'status': 'applied', 'requires_restart': False}
        no_jobs = {'status': 'unpublished', 'requires_restart': False, 'reason': None}
        for contents, reason, registry in [(None, 'config_missing', None), (invalid, 'config_invalid', started),
                                           (invalid, 'config_invalid', no_jobs), ('seed_without_lanes', None, None)]:
            with self.subTest(reason=reason, registry=registry), tempfile.TemporaryDirectory(prefix='masc-owner-no-model-') as tmp:
                root = Path(tmp).resolve()
                base = root / 'workspace'
                home = root / 'home'
                xdg = root / 'xdg'
                base.mkdir(mode=0o700)
                home.mkdir(mode=0o700)
                xdg.mkdir(mode=0o700)
                env = {'PATH': os.environ.get('PATH', '/usr/bin:/bin'), 'HOME': str(home),
                       'XDG_CONFIG_HOME': str(xdg),
                       'MASC_CONFIG_BOOTSTRAP': 'skip', 'MASC_KEEPER_AUTONOMOUS_ENABLED': 'false'}
                subprocess.run([BINARY, 'init', '--base-path', str(base)], env=env, check=True,
                               stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
                # A fresh workspace declares no Keeper, so the boot below names
                # one the operator declared, as the Patchbay would.
                (base / '.masc/config/keepers/first.toml').write_text(
                    '[keeper]\nactivation_mode = "manual"\nsandbox_profile = "docker"\n'
                    'sandbox_image = "base"\ninstructions = "Answer the operator."\n')
                runtime = base / '.masc/config/runtime.toml'
                seed = runtime.read_text()
                seed_without_lanes = runtime_without_exact_output_lanes(seed)
                if contents == 'seed_without_lanes': contents = seed_without_lanes
                if contents is None: runtime.unlink()
                else: runtime.write_text(contents)
                with socket.socket() as sock:
                    sock.bind(('127.0.0.1', 0)); port = sock.getsockname()[1]
                url = f'http://127.0.0.1:{port}'
                def get(path, headers=None):
                    try:
                        with urlopen(Request(url+path, headers=headers or {}), timeout=2) as response:
                            return response.status, json.load(response)
                    except HTTPError as error:
                        return error.code, None
                with (root / 'server.log').open('wb') as log:
                    process = subprocess.Popen([BINARY, 'start', '--base-path', str(base), '--port', str(port)],
                                               env=env, stdout=log, stderr=log, start_new_session=True)
                    try:
                        deadline = time.monotonic() + 60
                        while True:
                            self.assertIsNone(process.poll(), 'owner server exited before settings became available')
                            try:
                                status, ready_body = get('/health/ready')
                                if status == 200 and ready_body.get('ready') is True:
                                    break
                            except (URLError, TimeoutError, OSError):
                                pass
                            self.assertLess(time.monotonic(), deadline, 'owner readiness deadline exceeded')
                            time.sleep(.1)
                        self.assertEqual(get('/health?full=1')[0], 401)
                        key, cookie_val, csrf = local_operator_login(port, base)
                        session_get = {'Cookie': f'__Host-masc_session={cookie_val}', 'Origin': url}
                        session_post = {
                            'Cookie': f'__Host-masc_session={cookie_val}',
                            'Origin': url,
                            'X-Masc-Csrf-Token': csrf,
                            'Content-Type': 'application/json',
                        }
                        status, health = get('/health?full=1', session_get)
                        self.assertEqual(status, 200)
                        self.assertTrue(health.get('startup', {}).get('state_ready'))
                        observation = health['startup']['model_runtime']
                        self.assertEqual(observation['status'], 'setup_required' if reason else 'available')
                        self.assertEqual(observation['reason'], reason)
                        if reason == 'config_invalid':
                            self.assertIn('missing.model', observation['message'])
                        self.assertIn(get('/api/v1/runtime/config/raw')[0], (401, 403))
                        status, _ = get('/api/v1/runtime/config/raw', session_get)
                        self.assertEqual(status, 404 if contents is None else 200)
                        if reason:
                            request = Request(url + '/api/v1/keepers/first/boot', data=b'{}',
                                              headers=session_post)
                            with self.assertRaises(HTTPError) as rejected:
                                urlopen(request, timeout=5)
                            self.assertEqual(rejected.exception.code, 503)
                            self.assertIn('setup required', rejected.exception.read().decode())
                        self.assertFalse((base / '.masc/keepers/first.json').exists())
                        self.assertEqual(runtime.read_text() if runtime.exists() else None, contents)
                        with self.assertRaises(HTTPError) as rejected:
                            urlopen(Request(url + '/api/v1/runtime/setup/resume', data=b'{}'), timeout=5)
                        self.assertIn(rejected.exception.code, (401, 403))
                        if registry:
                            # The save that corrects the file starts what waited for
                            # a model, whether or not the file has internal jobs.
                            raw = get('/api/v1/runtime/config/raw', session_get)[1]
                            body = {'source_text': seed if registry == started else seed_without_lanes,
                                    'expected_source_revision': raw['source_revision'],
                                    'expected_source_path': raw['path']}
                            with urlopen(Request(url + '/api/v1/runtime/config/raw', data=json.dumps(body).encode(),
                                                 headers=session_post), timeout=10) as response:
                                saved = json.load(response)
                            self.assertEqual(saved['application']['exact_output_registry'], registry)
                            self.assertEqual(get('/health', session_get)[1]['startup']['model_runtime'],
                                             {'status': 'available', 'reason': None, 'message': None})
                        # Model settings are saved by another process, exactly as the CLI
                        # wizard does. Resume must affect this same existing owner.
                        runtime.write_text(seed_without_lanes)
                        resume_url = url + '/api/v1/runtime/setup/resume'
                        other_directory = root / 'other-config'
                        other_directory.mkdir()
                        before = get('/health', session_get)[1]['startup']['model_runtime']['status']
                        request = Request(resume_url,
                                          data=json.dumps({'expected_config_directory': str(other_directory)}).encode(),
                                          headers=session_post)
                        with self.assertRaises(HTTPError) as rejected:
                            urlopen(request, timeout=5)
                        self.assertEqual(rejected.exception.code, 409)
                        detail = rejected.exception.read().decode()
                        self.assertIn('a different configuration directory', detail)
                        self.assertNotIn(str(other_directory), detail)
                        self.assertEqual(get('/health', session_get)[1]['startup']['model_runtime']['status'], before)
                        config_directory = (base / '.masc/config').resolve()
                        attested_body = json.dumps({'expected_config_directory': str(config_directory)}).encode()
                        # Missing CSRF token on session POST must be refused 403.
                        no_csrf_headers = {'Cookie': f'__Host-masc_session={cookie_val}', 'Origin': url,
                                           'Content-Type': 'application/json'}
                        with self.assertRaises(HTTPError) as rejected:
                            urlopen(Request(resume_url, data=attested_body, headers=no_csrf_headers), timeout=5)
                        self.assertEqual(rejected.exception.code, 403)
                        for attempt, body in enumerate((b'{}', b'', attested_body)):
                            if attempt == 0:
                                result = subprocess.run([BINARY, 'runtime-resume', '--base-path', str(base),
                                                         '--port', str(port)], env=env,
                                                        capture_output=True, text=True, timeout=30)
                                self.assertEqual(result.returncode, 0, result.stderr)
                                self.assertNotIn(key, result.stdout + result.stderr)
                                self.assertNotIn(cookie_val, result.stdout + result.stderr)
                            with urlopen(Request(resume_url, data=body, headers=session_post), timeout=10) as response:
                                resumed = json.load(response)
                            if body == attested_body:
                                self.assertIs(resumed['config_directory_confirmed'], True)
                            else:
                                self.assertNotIn('config_directory_confirmed', resumed)
                            self.assertFalse(resumed['exact_output_authority_available'])
                            self.assertEqual(resumed['model_setup']['status'], 'available')
                        self.assertIsNone(process.poll(), 'resume must preserve the running workspace owner')
                        self.assertEqual(get('/health', session_get)[1]['startup']['model_runtime']['status'], 'available')
                    finally:
                        if process.poll() is None:
                            os.killpg(process.pid, signal.SIGTERM)
                            try: process.wait(timeout=10)
                            except subprocess.TimeoutExpired:
                                os.killpg(process.pid, signal.SIGKILL); process.wait(timeout=5)

    def test_restart_replaces_and_stop_ends_a_real_server(self):
        with tempfile.TemporaryDirectory(prefix='masc-owner-restart-') as tmp:
            root = Path(tmp).resolve()
            base = root / 'workspace'
            home = root / 'home'
            xdg = root / 'xdg'
            base.mkdir(mode=0o700)
            home.mkdir(mode=0o700)
            xdg.mkdir(mode=0o700)
            env = {'PATH': os.environ.get('PATH', '/usr/bin:/bin'), 'HOME': str(home),
                   'XDG_CONFIG_HOME': str(xdg),
                   'MASC_CONFIG_BOOTSTRAP': 'skip', 'MASC_KEEPER_AUTONOMOUS_ENABLED': 'false'}
            subprocess.run([BINARY, 'init', '--base-path', str(base)], env=env, check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
            runtime = base / '.masc/config/runtime.toml'
            runtime.write_text(runtime_without_exact_output_lanes(runtime.read_text()))
            with socket.socket() as sock:
                sock.bind(('127.0.0.1', 0)); port = sock.getsockname()[1]

            def ready():
                try:
                    with urlopen(f'http://127.0.0.1:{port}/health/ready', timeout=2) as response:
                        return response.status == 200
                except (HTTPError, URLError, TimeoutError, OSError):
                    return False

            def gone(pid):
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    return True
                return False

            said = root / 'restart.out'
            accepted = root / 'accepted-restart.out'

            def replacement(output=said):
                started = re.search(r'Started pid (\d+)', output.read_text() if output.exists() else '')
                return int(started.group(1)) if started else None

            def command_line(pid):
                return subprocess.run(['ps', '-ww', '-o', 'command=', '-p', str(pid)],
                                      capture_output=True, text=True, timeout=30).stdout

            with (root / 'server.log').open('wb') as log:
                process = subprocess.Popen([BINARY, 'start', '--base-path', str(base), '--port', str(port)],
                                           env=env, stdout=log, stderr=log, start_new_session=True)
                try:
                    deadline = time.monotonic() + 60
                    while not ready():
                        self.assertIsNone(process.poll(), 'the server exited before it was ready')
                        self.assertLess(time.monotonic(), deadline, 'readiness deadline exceeded')
                        time.sleep(.1)
                    keeper_meta = base / '.masc/keepers/restart-fixture.json'
                    keeper_meta.parent.mkdir(exist_ok=True)
                    old_meta = '{"schema_version": 0}\n'
                    keeper_meta.write_text(old_meta)
                    refused_log = root / 'refused-replacement.log'
                    refused = subprocess.run(
                        [BINARY, 'restart', '--base-path', str(base), '--port', str(port),
                         '--log', str(refused_log)],
                        env=env, capture_output=True, text=True, timeout=30,
                        stdin=subprocess.DEVNULL)
                    self.assertEqual(refused.returncode, 1, refused.stdout + refused.stderr)
                    self.assertIn('Restart left the running server in place', refused.stderr)
                    self.assertIn('keeper_meta', refused.stderr)
                    self.assertIn(str(keeper_meta), refused.stderr)
                    self.assertIn('run restart again with --accept-store-quarantine', refused.stderr)
                    self.assertIn('Fresh state required', refused.stderr)
                    self.assertEqual(keeper_meta.read_text(), old_meta)
                    self.assertFalse(refused_log.exists())
                    self.assertIsNone(process.poll())
                    self.assertTrue(ready())
                    keeper_meta.unlink()
                    # A store that cannot be read at all is not the operator's
                    # to accept. A directory at the file's path is one: restart
                    # refuses with the flag too, names no flag, and the server
                    # stays.
                    keeper_meta.mkdir()
                    for flags in ([], ['--accept-store-quarantine']):
                        blocked = subprocess.run(
                            [BINARY, 'restart', *flags, '--base-path', str(base), '--port', str(port),
                             '--log', str(refused_log)],
                            env=env, capture_output=True, text=True, timeout=30,
                            stdin=subprocess.DEVNULL)
                        self.assertEqual(blocked.returncode, 1, blocked.stdout + blocked.stderr)
                        self.assertIn('Restart left the running server in place', blocked.stderr)
                        self.assertIn('quarantine cannot bypass an unavailable store', blocked.stderr)
                        self.assertNotIn('--accept-store-quarantine', blocked.stderr)
                        self.assertNotIn('to stop', blocked.stdout)
                        self.assertFalse(refused_log.exists())
                    self.assertIsNone(process.poll())
                    self.assertTrue(ready())
                    keeper_meta.rmdir()
                    with said.open('wb') as out:
                        result = subprocess.run([BINARY, 'restart', '--base-path', str(base), '--port', str(port)],
                                                env=env, stdout=out, stderr=subprocess.PIPE, text=True,
                                                timeout=120, stdin=subprocess.DEVNULL)
                    printed = said.read_text()
                    self.assertEqual(result.returncode, 0, printed + result.stderr)
                    self.assertIn(f'(pid {process.pid}) on port {port} to stop', printed)
                    ready_lines = [line for line in printed.splitlines() if line.startswith('Ready after')]
                    self.assertEqual(len(ready_lines), 1, printed)
                    self.assertRegex(ready_lines[0], r'^Ready after [0-9.]+ s: masc')
                    self.assertNotIn('the account server', ready_lines[0])
                    self.assertIsNotNone(replacement(), printed)
                    self.assertNotEqual(replacement(), process.pid)
                    self.assertIsNotNone(process.wait(timeout=120))
                    self.assertFalse(gone(replacement()), 'the replacement is not running')
                    self.assertTrue(ready())
                    # Without the flag the replacement is not told to accept
                    # anything.
                    self.assertIn('--wait-for-previous-owner', command_line(replacement()))
                    self.assertNotIn('--accept-store-quarantine', command_line(replacement()))
                    # The operator accepts the quarantine with the same command.
                    # The running server is asked to stop and the next one moves
                    # the file aside as it boots.
                    keeper_meta.write_text(old_meta)
                    with accepted.open('wb') as out:
                        result = subprocess.run(
                            [BINARY, 'restart', '--accept-store-quarantine',
                             '--base-path', str(base), '--port', str(port)],
                            env=env, stdout=out, stderr=subprocess.PIPE, text=True,
                            timeout=120, stdin=subprocess.DEVNULL)
                    printed = accepted.read_text()
                    self.assertEqual(result.returncode, 0, printed + result.stderr)
                    self.assertIn('moves aside 1 store(s)', printed)
                    self.assertIn(f'keeper_meta keeper=restart-fixture path={keeper_meta}', printed)
                    self.assertIn(f'(pid {replacement()}) on port {port} to stop', printed)
                    self.assertLess(printed.index('moves aside 1 store(s)'), printed.index('to stop'))
                    self.assertIsNotNone(replacement(accepted), printed)
                    self.assertNotEqual(replacement(accepted), replacement())
                    self.assertFalse(keeper_meta.exists(), 'the refused file is still in place')
                    moved = sorted(keeper_meta.parent.glob(keeper_meta.name + '.rejected-*'))
                    self.assertEqual(len(moved), 1, [path.name for path in keeper_meta.parent.iterdir()])
                    self.assertEqual(moved[0].read_text(), old_meta)
                    self.assertFalse(gone(replacement(accepted)), 'the second replacement is not running')
                    self.assertTrue(ready())
                    self.assertIn('--accept-store-quarantine', command_line(replacement(accepted)))
                    # Stop asks that server once and returns when no process
                    # holds the workspace any more.
                    serving = replacement(accepted)
                    stop = [BINARY, 'stop', '--base-path', str(base), '--port', str(port)]
                    stopped = subprocess.run(stop, env=env, capture_output=True, text=True,
                                             timeout=120, stdin=subprocess.DEVNULL)
                    self.assertEqual(stopped.returncode, 0, stopped.stdout + stopped.stderr)
                    self.assertIn(f'(pid {serving}) on port {port} to stop', stopped.stdout)
                    self.assertIn(f'pid {serving} let go of the workspace after', stopped.stdout)
                    self.assertFalse(ready())
                    deadline = time.monotonic() + 10
                    while time.monotonic() < deadline and not gone(serving):
                        time.sleep(.1)
                    self.assertTrue(gone(serving), 'the server that was asked to stop still runs')
                    # The lease file stays behind unheld: there is nothing to stop.
                    again = subprocess.run(stop, env=env, capture_output=True, text=True,
                                           timeout=30, stdin=subprocess.DEVNULL)
                    self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
                    self.assertIn('Nothing to stop.', again.stdout)
                finally:
                    if process.poll() is None:
                        os.killpg(process.pid, signal.SIGTERM)
                        try: process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            os.killpg(process.pid, signal.SIGKILL); process.wait(timeout=5)
                    for new_pid in (replacement(), replacement(accepted)):
                        if new_pid is not None and not gone(new_pid):
                            try:
                                os.killpg(new_pid, signal.SIGTERM)
                            except ProcessLookupError:
                                pass
                            deadline = time.monotonic() + 10
                            while time.monotonic() < deadline and not gone(new_pid):
                                time.sleep(.1)
                            if not gone(new_pid):
                                try:
                                    os.killpg(new_pid, signal.SIGKILL)
                                except ProcessLookupError:
                                    pass


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', required=True)
    args, remaining = parser.parse_known_args()
    BINARY = args.binary
    unittest.main(argv=['test_model_independent_owner.py', *remaining], verbosity=2)
