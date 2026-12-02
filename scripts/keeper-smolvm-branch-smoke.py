#!/usr/bin/env python3
"""Prove four independent smolvm branches and a checkpoint restore."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--smolvm', required=True, type=Path)
    parser.add_argument('--output-dir', required=True, type=Path)
    parser.add_argument('--image', default='docker.io/library/alpine:3.23')
    args = parser.parse_args()
    runtime = args.smolvm.resolve(strict=True)
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='smolvm-branches-', dir=args.output_dir.resolve()))
    state = output / 'state'
    checkpoint = output / 'source.smolcheckpoint'
    measurements = {}

    def machine(action, *options, phase=None, timeout=180):
        start = time.monotonic()
        result = subprocess.run(
            [runtime, 'machine', action, '--state-dir', state, *options],
            text=True, capture_output=True, timeout=timeout,
        )
        with (output / 'smolvm.log').open('a') as log:
            log.write(result.stdout)
            log.write(result.stderr)
        if result.returncode != 0:
            raise RuntimeError(f'smolvm {action} exited {result.returncode}. See {output / "smolvm.log"}')
        if phase is not None:
            measurements[phase] = (time.monotonic() - start) * 1000
        return result.stdout

    def guest(name, script, value):
        machine('exec', '--name', name, '--', 'sh', '-ec', script, 'sh', value)

    store_markers = '''
        mkdir -p /keeper-work
        printf '%s' "$1" > /keeper-work/revision
        printf '%s' "$1" > /dev/shm/keeper-revision
    '''
    check_markers = '''
        test "$(cat /keeper-work/revision)" = "$1"
        test "$(cat /dev/shm/keeper-revision)" = "$1"
    '''
    source = 'keeper-source'
    restored = 'keeper-restored'
    branches = [f'keeper-branch-{index}' for index in range(4)]
    owned = {restored, *branches, source}
    failure = None
    try:
        machine('create', '--name', source, '--image', args.image, '--cpus', '1',
                '--mem', '512', '--restore-cache-entries', '0', '--', 'sleep', '86400')
        machine('start', '--name', source, '--branchable', phase='source_start_ms')
        guest(source, store_markers, 'base')
        machine('branch', '--from', source, '--count', str(len(branches)), '--parallel',
                str(len(branches)), '--name-prefix', 'keeper-branch', '--no-wait-ready',
                phase='branch_batch_ms')
        for branch in branches:
            guest(branch, check_markers, 'base')
            guest(branch, store_markers, branch)
        for branch in branches:
            guest(branch, check_markers, branch)
        guest(source, check_markers, 'base')
        machine('checkpoint', '--name', source, '--output', checkpoint, phase='checkpoint_ms')
        guest(source, store_markers, 'after-checkpoint')
        machine('create', '--name', restored, '--from', checkpoint,
                '--restore-cache-entries', '0', phase='unpack_ms')
        machine('start', '--name', restored, phase='restore_start_ms')
        guest(restored, check_markers, 'base')
        guest(source, check_markers, 'after-checkpoint')
    except BaseException as error:
        failure = error
        raise
    finally:
        # This state directory belongs to one invocation, including partial batches.
        for name in sorted(owned):
            try:
                machine('stop', '--name', name, timeout=30)
            except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
                with (output / 'smolvm.log').open('a') as log:
                    log.write(f'Cleanup {name}: {error}\n')
        try:
            records = json.loads(machine('ls', '--json'))
            remaining = [row['name'] for row in records
                         if row['name'] in owned and row['state'] != 'stopped']
            if remaining:
                raise RuntimeError(f'VMs left after cleanup: {", ".join(remaining)}')
        except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError, KeyError) as error:
            if failure is None:
                raise
            failure.add_note(f'Could not verify smolvm cleanup: {error}')
    receipt = {'branches': branches, 'restored': restored, 'image': args.image,
               'checkpoint_bytes': checkpoint.stat().st_size, 'milliseconds': measurements}
    path = output / 'receipt.json'
    path.write_text(json.dumps(receipt, indent=2) + '\n')
    print(path)


if __name__ == '__main__':
    main()
