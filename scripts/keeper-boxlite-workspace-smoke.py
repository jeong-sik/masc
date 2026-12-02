#!/usr/bin/env python3
"""Restore a BoxLite workspace and resume the same Keeper conversation."""

import argparse
import asyncio
import json
import os
from pathlib import Path
import runpy
import select
import shlex
import signal
import subprocess
import tempfile
import time


BOX = 'keeper-boxlite-ssh'
ROOT = '/keeper-work'
SNAPSHOT = 'turn-one'
SSHD = ('/usr/sbin/sshd -p 2222 -o PermitRootLogin=prohibit-password -o PasswordAuthentication=no '
        '-o KbdInteractiveAuthentication=no -o AllowAgentForwarding=no -o AllowTcpForwarding=no')


class LocalBox:
    def __init__(self, cli, home, log):
        self.home = home
        self.log = log
        self.cli = [cli, '--home', home]
        self.env = {name: value for name, value in os.environ.items() if not name.startswith('BOXLITE_')}
        self.env['BOXLITE_EXPERIMENTAL'] = 'custom-kernel'
        self.tunnel = None

    def command(self, *args, timeout):
        result = subprocess.run([*self.cli, *args], capture_output=True, text=True,
                                env=self.env, timeout=timeout)
        if result.returncode:
            raise RuntimeError(f'BoxLite {args[0]} failed ({result.returncode}): {result.stderr.strip()}')
        return result.stdout.strip()

    def guest(self, script, timeout):
        return self.command('exec', BOX, '--', 'sh', '-ec', script, timeout=timeout)

    def open_tunnel(self, port, timeout):
        with self.log.open('a') as stderr:
            self.tunnel = subprocess.Popen(
                [*self.cli, 'network', 'tunnel', BOX, '2222', '--listen', f'127.0.0.1:{port}'],
                env=self.env, text=True, stdout=subprocess.PIPE, stderr=stderr)
        if not select.select([self.tunnel.stdout], [], [], timeout)[0]:
            raise TimeoutError('timed out waiting for the BoxLite SSH tunnel')
        address = self.tunnel.stdout.readline().strip()
        host, _, bound_port = address.removeprefix('tcp://').partition(':')
        if host != '127.0.0.1' or not bound_port.isdecimal() or not int(bound_port):
            raise RuntimeError(f'BoxLite reported SSH address {address!r}; expected loopback. See {self.log}')
        if port and int(bound_port) != port:
            raise RuntimeError('the BoxLite SSH tunnel did not reopen on the pinned port')
        return int(bound_port)

    def close_tunnel(self, timeout):
        if self.tunnel is None:
            return
        child = self.tunnel
        self.tunnel = None
        try:
            child.send_signal(signal.SIGINT)
            child.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
            raise
        finally:
            child.stdout.close()

    async def snapshot(self, *, restore):
        import boxlite

        # The CLI and SDK take the same BoxLite home lock. The tunnel and CLI
        # commands release it before opening this SDK handle.
        runtime = boxlite.Boxlite(boxlite.Options(home_dir=str(self.home)))
        try:
            box = await runtime.get(BOX)
            if box is None:
                raise RuntimeError('BoxLite could not reopen the test box for its disk snapshot')
            if restore:
                await box.snapshot.restore(SNAPSHOT)
            else:
                await box.snapshot.create(name=SNAPSHOT)
        finally:
            runtime.close()


async def snapshot_with_deadline(box, restore, timeout):
    await asyncio.wait_for(box.snapshot(restore=restore), timeout=timeout)


def transition(box, port, guest_path, timeout):
    start = time.monotonic()

    def remaining():
        seconds = start + timeout - time.monotonic()
        if seconds <= 0:
            raise TimeoutError('BoxLite restore exceeded the lifecycle deadline')
        return seconds

    path = shlex.quote(str(guest_path))
    inspect = (f'test -s {path}; sha256sum {path}; '
               'python3 -c "import packaging; print(packaging.__version__)"')
    box.close_tunnel(remaining())
    capture = box.guest(f'sync; {inspect}', remaining())
    box.command('stop', BOX, timeout=remaining())
    asyncio.run(snapshot_with_deadline(box, False, remaining()))
    box.command('start', BOX, timeout=remaining())
    box.guest(f'printf overwritten > {path}; test "$(cat {path})" = overwritten; '
              'apk del py3-packaging >&2; '
              'python3 -c \'import importlib.util; assert importlib.util.find_spec("packaging") is None\'; sync',
              remaining())
    box.command('stop', BOX, timeout=remaining())
    asyncio.run(snapshot_with_deadline(box, True, remaining()))
    box.command('start', BOX, timeout=remaining())
    restored = box.guest(f'{SSHD}; {inspect}', remaining())
    if restored != capture:
        raise RuntimeError('BoxLite did not restore the original Keeper file and package')
    box.open_tunnel(port, remaining())
    return json.dumps({'restored_packaging': restored.splitlines()[-1],
                       'restored_workspace_sha256': restored.split()[0],
                       'checkpoint_roundtrip_ms': (time.monotonic() - start) * 1000}) + '\n'


def prove(args, output, home):
    key = output / 'id_ed25519'
    pin_file = output / 'known_hosts'
    box = LocalBox(args.boxlite_cli.resolve(strict=True), home, output / 'tunnel.log')
    kernel = args.kernel.resolve(strict=True)
    timeout = args.lifecycle_timeout
    created = False
    failure = None
    try:
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], check=True)
        box.command('create', '--name', BOX, '--cpus', '1', '--memory', '512',
                    '--kernel', kernel, '--kernel-format', 'raw', 'alpine:3.23',
                    'sleep', '86400', timeout=timeout)
        created = True
        box.command('start', BOX, timeout=timeout)
        public = shlex.quote(key.with_suffix('.pub').read_text().strip())
        pin = box.guest('apk add --no-cache openssh python3 py3-packaging git ripgrep >&2; '
                        f'install -d -m 0700 /root/.ssh; mkdir -p {ROOT} /run/sshd; '
                        f'printf \'%s\\n\' {public} > /root/.ssh/authorized_keys; '
                        'chmod 0600 /root/.ssh/authorized_keys; ssh-keygen -A >&2; '
                        f'{SSHD}; cat /etc/ssh/ssh_host_ed25519_key.pub', timeout).split()
        if len(pin) < 2 or pin[0] != 'ssh-ed25519':
            raise RuntimeError('the box console did not provide its SSH ED25519 key')
        port = box.open_tunnel(0, timeout)
        pin_file.write_text(f'[127.0.0.1]:{port} {pin[0]} {pin[1]}\n')
        config = output / 'endpoint.toml'
        config.write_text('[exec.ssh.endpoints.boxlite-proof]\n'
                          f'host = "127.0.0.1"\nuser = "root"\nremote_root = "{ROOT}"\nport = {port}\n'
                          f'identity_file = {json.dumps(str(key))}\n'
                          f'known_hosts_file = {json.dumps(str(pin_file))}\n'
                          'private_home = true\n')

        smoke = runpy.run_path(str(Path(__file__).resolve().with_name('keeper-first-turn-smoke.py')))
        harness_args = ['--backend', 'remote_ssh', '--binary', str(args.binary),
                        '--ssh-bootstrap', str(args.ssh_bootstrap), '--guest-shim', str(args.guest_shim),
                        '--ssh-endpoint-config', str(config), '--lifecycle-timeout', str(timeout),
                        '--output-dir', str(output)]
        if args.startup_timeout is not None:
            harness_args.extend(['--startup-timeout', str(args.startup_timeout)])
        result = smoke['main'](harness_args, transition=lambda path, limit: transition(box, port, path, limit))
        if result:
            raise RuntimeError('Keeper failed the BoxLite workspace smoke test')
    except BaseException as error:
        failure = error
        raise
    finally:
        try:
            try:
                box.close_tunnel(timeout)
            finally:
                if created:
                    box.command('rm', '-f', BOX, timeout=timeout)
        except Exception as error:
            if failure is None:
                raise
            failure.add_note(f'BoxLite cleanup failed: {error}')
        finally:
            key.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--boxlite-cli', required=True, type=Path)
    parser.add_argument('--kernel', required=True, type=Path, help='Raw Linux kernel with Landlock support')
    parser.add_argument('--binary', required=True, type=Path)
    parser.add_argument('--ssh-bootstrap', required=True, type=Path)
    parser.add_argument('--guest-shim', required=True, type=Path)
    parser.add_argument('--startup-timeout', type=int, help='Passed to the shared SSH harness')
    parser.add_argument('--lifecycle-timeout', type=int, default=180,
                        help='Seconds for the BoxLite restore and cleanup deadlines (default 180)')
    parser.add_argument('--output-dir', required=True, type=Path)
    args = parser.parse_args()
    if args.lifecycle_timeout <= 0:
        parser.error('--lifecycle-timeout must be positive')
    if args.startup_timeout is not None and args.startup_timeout <= 0:
        parser.error('--startup-timeout must be positive')
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='boxlite-workspace-', dir=args.output_dir.resolve()))
    with tempfile.TemporaryDirectory(prefix='state-', dir=output) as home:
        prove(args, output, Path(home))


def terminate(sig, _frame):
    raise SystemExit(128 + sig)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, terminate)
    main()
