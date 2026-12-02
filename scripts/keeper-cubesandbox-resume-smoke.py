#!/usr/bin/env python3
"""Pause and resume one CubeSandbox guest while another continues working."""

import argparse
import json
import os
from pathlib import Path
import shlex
import tempfile
import time


def guest(sandbox, script, *args):
    command = shlex.join(['sh', '-ec', script, 'sh', *args])
    result = sandbox.commands.run(command, timeout=30)
    if result.exit_code != 0:
        raise RuntimeError(f'guest command failed ({result.exit_code}): {result.stderr}')
    return result.stdout.strip()


def prove(template):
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
        if not first_boot or not second_boot or first_boot == second_boot:
            raise RuntimeError('the two guests must have distinct boot IDs')
        paused = timed('pause_ms', first.pause)
        if paused is False or first.get_info().state != SandboxState.PAUSED:
            raise RuntimeError('CubeSandbox did not report the first guest as paused')
        handle = paused if isinstance(paused, str) and paused else first.sandbox_id
        if guest(second, seed, 'worker-advanced') != second_boot:
            raise RuntimeError('the parallel guest rebooted while the first was paused')
        resumed = timed('resume_ms', lambda: Sandbox.connect(sandbox_id=handle, **api))
        if resumed.sandbox_id != first.sandbox_id:
            raise RuntimeError('resume connected to a different sandbox')
        sandboxes[resumed.sandbox_id] = resumed
        if resumed.get_info().state != SandboxState.RUNNING:
            raise RuntimeError('CubeSandbox did not report the resumed guest as running')
        if guest(resumed, inspect, 'first-turn') != first_boot:
            raise RuntimeError('the original guest boot state did not survive')
        if guest(second, inspect, 'worker-advanced') != second_boot:
            raise RuntimeError('the parallel workspace did not retain its own changes')
        return {'template': template, 'resumed_sandbox': resumed.sandbox_id,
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--template', required=True)
    parser.add_argument('--output-dir', required=True, type=Path)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='cube-resume-', dir=args.output_dir.resolve()))
    receipt = prove(args.template)
    path = output / 'receipt.json'
    path.write_text(json.dumps(receipt, indent=2) + '\n')
    print(path)


if __name__ == '__main__':
    main()
