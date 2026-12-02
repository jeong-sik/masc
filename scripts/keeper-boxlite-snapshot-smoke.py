#!/usr/bin/env python3
"""Prove a BoxLite disk snapshot restores a file and an installed dependency."""

import argparse
import asyncio
import json
from pathlib import Path
import tempfile
import time


async def read(stream):
    return ''.join([chunk async for chunk in stream])


async def guest(box, script):
    execution = await box.exec('sh', ['-ec', script], timeout_secs=120)
    result, stdout, stderr = await asyncio.gather(
        execution.wait(), read(execution.stdout()), read(execution.stderr()))
    if result.exit_code != 0:
        raise RuntimeError(f'guest command failed ({result.exit_code}): {stderr}')
    return stdout.strip()


async def stopped_handle(runtime, box):
    identity = box.id
    await box.stop()
    return await runtime.get(identity)


async def prove(image, output):
    import boxlite

    runtime = boxlite.Boxlite(boxlite.Options(home_dir=str(output / 'state')))
    identity = None
    failure = None
    try:
        start = time.monotonic()
        options = boxlite.BoxOptions(image=image, memory_mib=512, cpus=1, auto_remove=False)
        box = await runtime.create(options)
        identity = box.id
        await box.start()
        start_ms = (time.monotonic() - start) * 1000
        dependency = await guest(
            box, "apk add --no-cache python3 py3-packaging >&2; mkdir -p /keeper-work; "
                 "printf first-turn > /keeper-work/revision; sync; "
                 "python3 -c 'import packaging; print(packaging.__version__)'")
        if not dependency:
            raise RuntimeError('guest reported no installed package version')
        box = await stopped_handle(runtime, box)
        snapshot = 'keeper-first-turn'
        start = time.monotonic()
        await box.snapshot.create(name=snapshot)
        snapshot_ms = (time.monotonic() - start) * 1000
        await box.start()
        changed = await guest(
            box, 'printf later-turn > /keeper-work/revision; '
                 'apk del py3-packaging >&2; '
                 'python3 -c \'import importlib.util; assert importlib.util.find_spec("packaging") is None\'; '
                 'sync; cat /keeper-work/revision')
        if changed != 'later-turn':
            raise RuntimeError('guest did not record the later modification')
        start = time.monotonic()
        box = await stopped_handle(runtime, box)
        await box.snapshot.restore(snapshot)
        box = await runtime.get(identity)
        await box.start()
        restored = await guest(
            box, 'cat /keeper-work/revision; printf "\\n"; '
                 'python3 -c "import packaging; print(packaging.__version__)"')
        ready_ms = (time.monotonic() - start) * 1000
        if restored.splitlines() != ['first-turn', dependency]:
            raise RuntimeError(f'snapshot did not restore the saved file and dependency: {restored!r}')
        return {'image': image, 'dependency': {'packaging': dependency}, 'restored_revision': 'first-turn',
                'milliseconds': {'source_start_ms': start_ms, 'snapshot_ms': snapshot_ms,
                                 'restore_to_command_ms': ready_ms}}
    except BaseException as error:
        failure = error
        raise
    finally:
        try:
            if identity is not None:
                await runtime.remove(identity, force=True)
        except Exception as error:
            if failure is None:
                raise
            failure.add_note(f'BoxLite cleanup failed for {identity}: {error}')
        finally:
            runtime.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, required=True)
    parser.add_argument('--image', default='docker.io/library/alpine:3.23')
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='boxlite-snapshot-', dir=args.output_dir.resolve()))
    receipt = asyncio.run(prove(args.image, output))
    path = output / 'receipt.json'
    path.write_text(json.dumps(receipt, indent=2) + '\n')
    print(path)


if __name__ == '__main__':
    main()
