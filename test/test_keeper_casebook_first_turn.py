"""Two separate real workspaces on a disposable, Docker-enabled CI runner."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile


def exercise(binary: Path, smoke: Path, entry: str) -> int:
    with tempfile.TemporaryDirectory(prefix='first-chat-proof-') as directory:
        print(f'FIRST_CHAT entry={entry} begin', flush=True)
        run = subprocess.run(
            [sys.executable, str(smoke), '--binary', str(binary),
             '--image', 'masc-sandbox-test:ci', '--backend', 'docker',
             '--casebook-entry', entry, '--output-dir', directory],
            timeout=420, check=False)
        if run.returncode:
            print(f'FIRST_CHAT entry={entry} failed exit={run.returncode}', flush=True)
            return run.returncode
        receipt = Path(directory) / 'receipt.json'
        if not receipt.is_file():
            raise RuntimeError('No completion receipt for ' + entry)
        print(f'FIRST_CHAT entry={entry} complete', flush=True)
        return 0


def main() -> int:
    if os.environ.get('MASC_TEST_ALLOW_REAL_DOCKER') != '1':
        raise RuntimeError('This proof needs an isolated Docker runner')
    binary = Path(sys.argv[1]).resolve(strict=True)
    smoke = Path(sys.argv[2]).resolve(strict=True)
    results = tuple(exercise(binary, smoke, entry) for entry in ('dashboard', 'cli'))
    return int(any(results))


if __name__ == '__main__':
    sys.exit(main())
