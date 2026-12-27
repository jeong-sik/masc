"""Run the production dashboard and the matching binary on a prepared hosted runner."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main() -> None:
    if os.environ.get('MASC_TEST_ALLOW_REAL_DOCKER') != '1' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('requires the isolated Docker job')
    checkout = Path(os.environ['GITHUB_WORKSPACE']).resolve(strict=True)
    revision = os.environ['GITHUB_SHA']
    dashboard = checkout / 'dashboard'
    print('CHAT_PROOF preparing dashboard', flush=True)
    subprocess.run(['pnpm', 'install', '--frozen-lockfile'], cwd=dashboard, check=True,
                   timeout=210, stdout=subprocess.DEVNULL)
    subprocess.run(['pnpm', 'build'], cwd=dashboard, check=True, timeout=210, stdout=subprocess.DEVNULL)
    bundle = checkout / 'assets/dashboard'
    identity = json.loads((bundle / '.build-identity.json').read_text())
    if identity['source_commit'] != revision:
        raise RuntimeError('dashboard did not come from the selected commit')
    with tempfile.TemporaryDirectory(prefix='casebook-browser-') as directory:
        root = Path(directory)
        binary = root / 'prefix' / 'masc'
        binary.parent.mkdir()
        shutil.copy2(Path(sys.argv[1]).resolve(strict=True), binary)
        shutil.copytree(bundle, binary.parent / 'assets/dashboard')
        actual = subprocess.check_output([str(binary), 'build-commit'], text=True).strip()
        if actual != revision:
            raise RuntimeError('binary did not come from the selected commit')
        print('CHAT_PROOF dashboard_and_executable=' + revision, flush=True)
        smoke = Path(sys.argv[2]).resolve(strict=True)
        result = root / 'evidence'
        script = dashboard / 'e2e/casebook-browser-chat.mjs'
        subprocess.run([sys.executable, str(smoke), '--binary', str(binary),
                        '--image', 'masc-sandbox-test:ci', '--backend', 'docker',
                        '--browser-journey', str(script), '--output-dir', str(result)],
                       timeout=480, check=True)
        receipt = json.loads((result / 'receipt.json').read_text())
        if receipt['result'] != 'PASS' or receipt['binary_commit'] != revision or receipt['backend'] != 'docker':
            raise RuntimeError('unmatched first-turn receipt')
        print('CHAT_PROOF ' + json.dumps({'source': revision, 'claims': receipt['claims'],
                                          'model_calls': receipt['model_requests']}), flush=True)


if __name__ == '__main__':
    main()
