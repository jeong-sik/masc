"""A12: two independent installed server/dashboard runs, without a live workspace.

Invoked only by the existing Manual probe artifacts workflow. Browser checks
are adapted from the original #58340 installed HTTP proof. No API is mocked.
Only evidence/ is publishable; private/ contains disposable auth and logs.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import time
import tomllib
import traceback
import urllib.request


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--binary', required=True, type=Path)
parser.add_argument('--dashboard', required=True, type=Path)
parser.add_argument('--source-sha', required=True)
parser.add_argument('--browser-cache', required=True, type=Path)
parser.add_argument('--output', required=True, type=Path)
parser.add_argument('--scenario', choices=('board', 'notes'))
args = parser.parse_args()
if args.scenario is None:
    # Both suites install the same build. Their Keeper settings differ.
    for name in ('notes', 'board'):
        subprocess.run([sys.executable, __file__, *sys.argv[1:], '--scenario', name], check=True)
    raise SystemExit(0)
notes = args.scenario == 'notes'
repo = Path(__file__).resolve().parents[1]
output = args.output.resolve() if notes else args.output.resolve() / 'board'
output.mkdir(parents=True, exist_ok=False)
private = output / 'private'
private.mkdir(mode=0o700)
evidence = output / 'evidence' if notes else args.output.resolve() / 'evidence/board'
evidence.mkdir()
binary = args.binary.resolve()
dashboard = args.dashboard.resolve()
identity = json.loads((dashboard / '.build-identity.json').read_text())
require(identity['schema'] == 'masc.dashboard-build.v1', 'unexpected dashboard identity schema')
require(identity['source_commit'] == args.source_sha, 'dashboard commit differs')
identities = set(re.findall(rb'MASC_SOURCE_IDENTITY=([0-9a-f]{40}/(?:clean|modified:[0-9a-f]{40}));', binary.read_bytes()))
require(identities == {f'{args.source_sha}/clean'.encode()}, 'binary is not the exact clean source')
# Refuse edited drivers: the evidence names the actual committed inputs.
report_script = 'scripts/patchbay_installed_report.py'
inputs = ['scripts/patchbay-installed-acceptance.py', report_script,
          'scripts/casebook_terminal_direct.py',
          'dashboard/e2e/patchbay-installed.mjs',
          'scripts/lib/install-dashboard-beside-binary.sh', 'test/fixtures/item-http/runtime.toml']
manifest = {'source_sha': args.source_sha, 'binary_sha256': digest(binary),
            'dashboard_identity': identity, 'inputs': {}, 'runs': [], 'passed': False,
            'stage': 'prepare'}
exit_code = 0
# This shell calls the production installer transaction, without building.
install = r'''
set -euo pipefail
source "$1/scripts/lib/install-dashboard-beside-binary.sh"
source_identity_of() { printf '%s/clean\n' "$("$1" build-commit)"; }
workspace() { :; }
lock_local_install_prefix "$3"
install_server_and_dashboard "$2" "$3" "$4" workspace
'''


def save_manifest():
    pending = private / 'acceptance.json'
    pending.write_text(json.dumps(manifest, indent=2) + '\n')
    pending.replace(evidence / 'acceptance.json')


# Only process groups created by this probe are signalled. Keep the registry
# until cleanup completes, including a signal arriving during Popen itself.
owned = {}
launching = False
finalizing = False
cancelled = None


def terminated(signum, _frame):
    global cancelled
    cancelled = signum
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    if not launching and not finalizing:
        raise SystemExit(128 + signum)


def start_owned(command, **kwargs):
    global launching
    launching = True
    try:
        process = subprocess.Popen(command, start_new_session=True, **kwargs)
        owned[process.pid] = process
    finally:
        launching = False
    if cancelled is not None:
        raise SystemExit(128 + cancelled)
    return process


def stop_owned(process):
    def send(signum):
        try:
            os.killpg(process.pid, signum)
        except ProcessLookupError:
            pass
    send(signal.SIGTERM)
    try:
        process.wait(timeout=30)
    except subprocess.TimeoutExpired:
        send(signal.SIGKILL)
        process.wait()
    # A child must not outlive a completed group leader.
    send(signal.SIGKILL)
    owned.pop(process.pid, None)


def run_owned(command, *, input=None, timeout=None, capture_output=False, check=True, **kwargs):
    if input is not None:
        kwargs['stdin'] = subprocess.PIPE
    if capture_output:
        kwargs.update(stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    process = start_owned(command, **kwargs)
    try:
        stdout, stderr = process.communicate(input=input, timeout=timeout)
        if check and process.returncode != 0:
            raise subprocess.CalledProcessError(process.returncode, command)
        return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
    finally:
        stop_owned(process)


def publish_results():
    # A signal can arrive while we read and encode screenshots. Stage them
    # privately. Commit only after the probe's final disposition is known.
    global exit_code
    try:
        if report_script in manifest['inputs']:
            from patchbay_installed_report import write_report
            pending = private / 'index.html'
            complete = write_report(evidence, manifest, pending)
            if manifest['passed'] and not complete:
                manifest.update(passed=False, stage='report', failure_kind='incomplete_evidence')
                exit_code = 1
            # All child processes and evidence reads have finished. Freeze
            # the result for the renames and the single stdout receipt.
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            if cancelled is not None and complete:
                write_report(evidence, dict(manifest, passed=False), pending)
            pending.replace(evidence / 'index.html')
    except Exception:
        if manifest['passed']:
            manifest.update(passed=False, stage='report', failure_kind='report_failed')
        exit_code = 1
        (private / 'report-error.log').write_text(traceback.format_exc())
    finally:
        if cancelled is not None:
            manifest.update(passed=False, cancelled_signal=cancelled)
            exit_code = 128 + cancelled
        save_manifest()
        print(json.dumps({'kind': 'a12-installed-acceptance', **manifest},
                         separators=(',', ':')), flush=True)


signal.signal(signal.SIGTERM, terminated)
signal.signal(signal.SIGINT, terminated)
# The same destination and envelope exercise a live and a retired output of
# the same schedule and group. Only the source changes between each pair.
controls = {
    'schedule-tick': 'schedule:probe.out.tick',
    'group-submission': 'group:app-builders.out.task_submitted',
}
invalid_sources = {
    'removed-0': 'schedule:probe.out.failed',
    'removed-1': 'connector:probe.out.received',
    'removed-2': 'domain:candle.out.paid',
    'removed-3': 'domain:artifacts.out.published',
    'removed-4': 'group:app-builders.out.artifact_published',
}
try:
    for number in (1, 2):
        run = private / f'run-{number}'
        run.mkdir(mode=0o700)
        home, workspace, prefix = run / 'home', run / 'workspace', run / 'prefix'
        home.mkdir(mode=0o700)
        workspace.mkdir()
        env = {key: os.environ[key] for key in ('PATH', 'LANG', 'LC_ALL', 'LD_LIBRARY_PATH')
               if key in os.environ}
        for key, value in {'HOME': home, 'XDG_CONFIG_HOME': home / 'config',
                           'XDG_CACHE_HOME': home / 'cache', 'XDG_DATA_HOME': home / 'data',
                           'XDG_STATE_HOME': home / 'state', 'TMPDIR': run / 'tmp'}.items():
            value.mkdir(parents=True, exist_ok=True)
            env[key] = str(value)
        env.update(MASC_HOST='127.0.0.1',
                   MASC_KEEPER_AUTONOMOUS_ENABLED='1' if notes else '0', MASC_OTEL_ENABLED='0',
                   PLAYWRIGHT_BROWSERS_PATH=str(args.browser_cache.resolve()))
        for relative in inputs:
            committed = run_owned(['git', '-C', str(repo), 'show',
                                   f'{args.source_sha}:{relative}'], env=env, capture_output=True).stdout
            require(committed == (repo / relative).read_bytes(), f'edited input: {relative}')
            manifest['inputs'][relative] = hashlib.sha256(committed).hexdigest()
        actual = run_owned([str(binary), 'build-commit'], env=env, text=True,
                           capture_output=True).stdout.strip()
        require(actual == args.source_sha, 'binary build-commit differs')
        manifest['stage'] = 'install'
        with (run / 'install.log').open('wb') as log:
            run_owned(['bash', '-c', install, 'patchbay-install', str(repo), str(dashboard),
                            str(prefix), str(binary)], cwd=run, env=env, stdout=log,
                           stderr=subprocess.STDOUT)
        installed = prefix / 'masc'
        require(digest(installed) == manifest['binary_sha256'], 'installed binary differs')
        require(json.loads((prefix / 'assets/dashboard/.build-identity.json').read_text()) == identity,
                'installed dashboard differs')
        manifest['stage'] = 'init'
        with (run / 'init.log').open('wb') as log:
            run_owned([str(installed), 'init', '--config-only', '--base-path', str(workspace)],
                           cwd=run, env=env, stdout=log, stderr=subprocess.STDOUT)
        config = workspace / '.masc/config'
        runtime = config / 'runtime.toml'
        # Reuse the established HTTP fixture's inert loopback provider; no host credentials.
        runtime.write_text((repo / 'test/fixtures/item-http/runtime.toml').read_text()
                           + '\n[transport]\nhost = \"127.0.0.1\"\nhttps_port = 0\n'
                           + f'\n[autonomous]\nenabled = {str(notes).lower()}\n[reactive]\nenabled = false\n')
        # Only the on-demand operator created by the browser is admitted.
        # Saving a declaration with bootstrap off does not register a target.
        for keeper in (config / 'keepers').glob('*.toml'):
            keeper.unlink()
        env['MASC_CONFIG_BOOTSTRAP'] = 'skip'
        if notes:
            # One real image in this GitHub-hosted Linux job, two separately
            # initialized catalogs. Never use a tag or settings from the host Mac.
            require(os.environ.get('RUNNER_OS') == 'Linux'
                    and os.environ.get('GITHUB_ACTIONS') == 'true',
                    'the manual probe runs on GitHub Actions for Linux')
            image = 'masc-schedule-notes:' + args.source_sha
            if number == 1:
                manifest['stage'] = 'build-base'
                run_owned([str(installed), 'sandbox-image', '--tag', image], cwd=run, env=env)
            manifest['stage'] = 'promote-base'
            run_owned([str(installed), 'sandbox-image', 'promote', '--base-path', str(workspace),
                       'base', image], cwd=run, env=env)
            catalog = tomllib.loads((config / 'sandbox-image-builds.toml').read_text())
            require(catalog['images']['base']['docker']['reference'] == image,
                    'the registered Docker build differs')
            image_id = run_owned(['docker', 'image', 'inspect', '--format', '{{.Id}}', image],
                                 cwd=run, env=env, text=True, capture_output=True).stdout.strip()
            require(re.fullmatch(r'sha256:[0-9a-f]{64}', image_id), 'missing local image digest')
            require(manifest.setdefault('base_image', image_id) == image_id, 'the two images differ')
        result_dir = evidence / f'run-{number}'
        result_dir.mkdir()
        record = {'run': number, 'private_home': str(home), 'private_prefix': str(prefix),
                  'base_promoted': notes,
                  'isolated_environment': {key: env[key] for key in ('HOME', 'XDG_CONFIG_HOME',
                      'XDG_CACHE_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'TMPDIR')},
                  'binary_sha256': digest(installed), 'server_exits': [], 'passed': False}
        manifest['runs'].append(record)
        save_manifest()
        for phase in ('preset', 'refusals'):
            # Inject only while the original server is stopped. No racing writer.
            if phase == 'refusals':
                patch_dir = config / 'patches'
                patch_dir.mkdir(exist_ok=True)
                for patch_id, source in {**controls, **invalid_sources}.items():
                    (patch_dir / f'{patch_id}.toml').write_text(
                        '[patch]\nname = "Jack grammar fixture"\nenabled = false\n'
                        'operator_authority = false\n\n[[cables]]\nid = "probe"\n'
                        f'from = "{source}"\nto = "keeper:fixture.in.inbox"\n'
                        'wake = "now"\nwhen = "any"\nexclude_actor = false\n')
            with socket.socket() as reservation:
                reservation.bind(('127.0.0.1', 0))
                port = reservation.getsockname()[1]
            origin = f'http://127.0.0.1:{port}'
            manifest['stage'] = f'{phase}-startup'
            with (run / f'{phase}-server.log').open('wb') as log:
                server = start_owned([str(installed), '--port', str(port), '--base-path', str(workspace)],
                                          cwd=run, env=env, stdout=log, stderr=subprocess.STDOUT)
                try:
                    deadline = time.monotonic() + 120
                    while True:
                        require(server.poll() is None, 'owned server exited before readiness')
                        observed = run_owned([str(installed), 'setup-server', '--base-path',
                                                   str(workspace), '--port', str(port)],
                                                  env=env, capture_output=True, text=True, timeout=30, check=False)
                        owner = json.loads(observed.stdout)
                        if owner.get('status') == 'same_workspace' and owner.get('server_pid') == server.pid:
                            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                            try:
                                with opener.open(origin + '/health/ready', timeout=2) as response:
                                    if response.status == 200:
                                        break
                            except OSError:
                                pass
                        elif (owner.get('status') == 'owner_unannounced'
                              and owner.get('server_pid') != server.pid):
                            raise RuntimeError('unannounced listener is not the owned child')
                        elif owner.get('status') not in (None, 'free', 'owner_unannounced'):
                            raise RuntimeError('listener belongs to another process; no credentials sent')
                        require(time.monotonic() < deadline, 'owned server readiness deadline exceeded')
                        time.sleep(0.2)
                    request = {'scenario': args.scenario, 'origin': origin,
                               'workspace': str(workspace), 'output': str(result_dir),
                               'phase': phase, 'sourceSha': args.source_sha,
                               'controls': controls, 'invalidSources': invalid_sources}
                    manifest['stage'] = f'{phase}-browser'
                    # Playwright call logs may contain Cookie/CSRF headers. Never
                    # inherit public CI stdout/stderr, even before JS catch runs.
                    with (run / f'{phase}-browser.log').open('w') as browser_log:
                        run_owned(['node', str(repo / 'dashboard/e2e/patchbay-installed.mjs')],
                                  input=json.dumps(request), text=True, cwd=run, env=env,
                                  stdout=browser_log, stderr=subprocess.STDOUT)
                    if not notes:
                        manifest['stage'] = f'{phase}-terminal'
                        with (run / f'{phase}-terminal.log').open('w') as private_log:
                            run_owned(['python3', '-I', str(repo / 'scripts/casebook_terminal_direct.py'),
                                       '--base', str(workspace), '--port', str(port),
                                       '--runtime', str(installed), '--source', args.source_sha,
                                       '--terminal', str(binary.with_name('masc_tui.exe')),
                                       '--phase', phase, '--out', str(result_dir)],
                                      timeout=215, cwd=run, env=env, stdout=private_log,
                                      stderr=subprocess.STDOUT)
                finally:
                    stop_owned(server)
                    record['server_exits'].append({'phase': phase, 'code': server.returncode,
                                                   'stopped': server.poll() is not None})
                    save_manifest()
                require(server.returncode == 0, 'server did not exit cleanly')
        record['passed'] = True
        save_manifest()
    manifest['stage'] = 'complete'
    manifest['passed'] = True
except Exception as error:
    exit_code = 1
    manifest['failure_kind'] = ('child_failed' if isinstance(error, subprocess.CalledProcessError)
                                else 'child_timeout' if isinstance(error, subprocess.TimeoutExpired)
                                else 'probe_failed')
    # Keep Python's original diagnosis private too; no exception string is public.
    (private / 'probe-error.log').write_text(traceback.format_exc())
finally:
    finalizing = True
    # Signal-driven SystemExit also reaches here. Unwind nested browser/server
    # cleanup first, then cover cancellation during installer/readiness spawn.
    for process in reversed(list(owned.values())):
        stop_owned(process)
    publish_results()
if exit_code:
    raise SystemExit(exit_code)
