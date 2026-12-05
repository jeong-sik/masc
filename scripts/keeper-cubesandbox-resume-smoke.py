#!/usr/bin/env python3
"""Pause and resume one CubeSandbox guest while another continues working."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shlex
import subprocess
import tempfile
import time
import uuid


CHALLENGE_FILE = '/dev/shm/masc-keeper-ssh-challenge'


def guest(sandbox, script, *args, timeout=30):
    command = shlex.join(['sh', '-ec', script, 'sh', *args])
    result = sandbox.commands.run(command, timeout=timeout)
    if result.exit_code != 0:
        raise RuntimeError(f'guest command failed ({result.exit_code}): {result.stderr}')
    return result.stdout.strip()


def prove(template, keeper_proof=None):
    from e2b import Sandbox, SandboxState

    if not os.environ.get('E2B_API_URL') or not os.environ.get('E2B_API_KEY'):
        raise RuntimeError('set E2B_API_URL and E2B_API_KEY for the CubeSandbox deployment')
    api = {'api_url': os.environ['E2B_API_URL'], 'api_key': os.environ['E2B_API_KEY']}

    sandboxes = {}
    measurements = {}
    failure = None

    def timed(phase, action):
        start = time.monotonic()
        result = action()
        measurements[phase] = (time.monotonic() - start) * 1000
        return result

    def create(phase):
        sandbox = timed(phase, lambda: Sandbox.create(template=template, timeout=300, **api))
        sandboxes[sandbox.sandbox_id] = sandbox
        return sandbox

    seed = '''
        mkdir -p "$HOME/keeper-work"
        printf '%s' "$1" > "$HOME/keeper-work/revision"
        printf '%s' "$1" > /dev/shm/keeper-revision
        cat /proc/sys/kernel/random/boot_id
    '''
    inspect = '''
        test "$(cat "$HOME/keeper-work/revision")" = "$1"
        test "$(cat /dev/shm/keeper-revision)" = "$1"
        cat /proc/sys/kernel/random/boot_id
    '''
    try:
        first = create('first_create_ms')
        second = create('second_create_ms')
        if first.sandbox_id == second.sandbox_id:
            raise RuntimeError('CubeSandbox returned the same identity for two creates')
        first_boot = guest(first, seed, 'first-turn')
        second_boot = guest(second, seed, 'parallel-worker')
        if not first_boot or not second_boot:
            raise RuntimeError('both guests must report a boot ID')

        def pause_and_resume(guest_path=None, timeout=None):
            deadline = time.monotonic() + timeout if timeout is not None else None

            def remaining(default=None):
                if deadline is None:
                    return default
                budget = deadline - time.monotonic()
                if budget <= 0:
                    raise TimeoutError('CubeSandbox exceeded the Keeper lifecycle deadline')
                return budget

            digest_script = 'test -s "$1"; sha256sum "$1"'
            if guest_path is not None:
                before = guest(first, digest_script, str(guest_path), timeout=remaining(30))
            paused = timed('pause_ms', lambda: first.pause(request_timeout=remaining()))
            if paused is False or first.get_info(request_timeout=remaining()).state != SandboxState.PAUSED:
                raise RuntimeError('CubeSandbox did not report the first guest as paused')
            if guest(second, seed, 'worker-advanced', timeout=remaining(30)) != second_boot:
                raise RuntimeError('the parallel guest rebooted while the first was paused')
            resumed = timed('resume_ms', lambda: first.connect(request_timeout=remaining()))
            if resumed.sandbox_id != first.sandbox_id:
                raise RuntimeError('resume connected to a different sandbox')
            sandboxes[resumed.sandbox_id] = resumed
            if resumed.get_info(request_timeout=remaining()).state != SandboxState.RUNNING:
                raise RuntimeError('CubeSandbox did not report the resumed guest as running')
            if guest(resumed, inspect, 'first-turn', timeout=remaining(30)) != first_boot:
                raise RuntimeError('the original guest boot state did not survive')
            if guest(second, inspect, 'worker-advanced', timeout=remaining(30)) != second_boot:
                raise RuntimeError('the parallel workspace did not retain its own changes')
            if guest_path is not None:
                after = guest(resumed, digest_script, str(guest_path), timeout=remaining(30))
                if after != before:
                    raise RuntimeError('the resumed CubeSandbox did not retain the Keeper file')
            return json.dumps({'resumed_sandbox': resumed.sandbox_id, 'parallel_sandbox': second.sandbox_id,
                               'milliseconds': measurements}) + '\n'

        if keeper_proof is None:
            pause_and_resume()
        else:
            challenge = uuid.uuid4().hex
            guest(first, 'umask 022; printf "%s\\n" "$1" > "$2"', challenge, CHALLENGE_FILE)
            keeper_proof(first.sandbox_id, first_boot, challenge, pause_and_resume)
        return {'template': template, 'resumed_sandbox': first.sandbox_id,
                'parallel_sandbox': second.sandbox_id, 'milliseconds': measurements}
    except BaseException as error:
        failure = error
        raise
    finally:
        errors = []
        for identity, sandbox in sandboxes.items():
            try:
                sandbox.kill()
            except Exception as error:
                errors.append(f'{identity}: {error}')
        if errors:
            detail = 'CubeSandbox cleanup failed for ' + ', '.join(errors)
            if failure is None:
                raise RuntimeError(detail)
            failure.add_note(detail)


def run_keeper(args, output, sandbox_id, boot_id, challenge, transition):
    config = output / 'endpoint.toml'
    command = args.keeper_endpoint_command.resolve(strict=True)
    subprocess.run([command, sandbox_id, config], check=True, timeout=args.startup_timeout)
    smoke = runpy.run_path(str(Path(__file__).resolve().with_name('keeper-first-turn-smoke.py')))
    identity = smoke['GuestIdentity'](boot_id, CHALLENGE_FILE, challenge)
    if smoke['run_ssh_workspace'](
            args.binary, args.ssh_bootstrap, args.guest_shim, config, output, transition=transition,
            startup_timeout=args.startup_timeout, lifecycle_timeout=args.lifecycle_timeout,
            expected_guest=identity, ssh_disk_free_min_kib=args.ssh_disk_free_min_kib):
        raise RuntimeError('Keeper failed the CubeSandbox workspace smoke test')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--template', required=True)
    parser.add_argument('--output-dir', required=True, type=Path)
    parser.add_argument('--keeper-endpoint-command', type=Path,
                        help='Executable receiving the first sandbox ID and a path for its pinned SSH endpoint TOML')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--ssh-bootstrap', type=Path)
    parser.add_argument('--guest-shim', type=Path)
    parser.add_argument('--startup-timeout', type=int, default=60)
    parser.add_argument('--lifecycle-timeout', type=int, default=90)
    parser.add_argument('--ssh-disk-free-min-kib', type=int,
                        help='Free KiB the guest root needs in the Keeper proof; passed to the shared SSH harness')
    args = parser.parse_args()
    keeper_options = (args.keeper_endpoint_command, args.binary, args.ssh_bootstrap, args.guest_shim)
    if any(keeper_options) and not all(keeper_options):
        parser.error('Keeper proof needs --keeper-endpoint-command, --binary, --ssh-bootstrap and --guest-shim')
    if args.ssh_disk_free_min_kib is not None and not all(keeper_options):
        parser.error('--ssh-disk-free-min-kib applies only to the Keeper proof')
    if min(args.startup_timeout, args.lifecycle_timeout) <= 0:
        parser.error('startup and lifecycle deadlines must be positive')
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='cube-resume-', dir=args.output_dir.resolve()))
    if args.keeper_endpoint_command:
        receipt = prove(args.template,
                        lambda sandbox, boot_id, challenge, transition:
                            run_keeper(args, output, sandbox, boot_id, challenge, transition))
    else:
        receipt = prove(args.template)
    path = output / 'receipt.json'
    path.write_text(json.dumps(receipt, indent=2) + '\n')
    print(path)


if __name__ == '__main__':
    main()
