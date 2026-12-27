"""Run a browser against the published Linux installer in a fresh hosted workspace."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def file_digest(path: Path) -> str:
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def install(root: Path, revision: str) -> Path:
    tag = 'v0.92.0'
    download = 'https://github.com/jeong-sik/masc/releases/download/' + tag + '/'
    checks = (
        ('install.sh', 'f85613e597326adb1df1f6657a22c13160c1fc33372d8942a5f72b34bc69da7b'),
        ('SHA256SUMS', '78acd23d721513e2ec6aabbe47bac36fd02ac98f44b57c6c6d813e933f3290e4'),
    )
    for name, expected in checks:
        subprocess.run(['curl', '--fail', '--silent', '--show-error', '--location', '--proto', '=https',
                        '--retry', '2', '--max-time', '30', '--output', root / name, download + name],
                       check=True, timeout=100)
        if file_digest(root / name) != expected:
            raise RuntimeError('release file changed: ' + name)
    expected_dashboard = '6e475002604c7656d4ce1fb49a63c11f664425c9ef76c00d0b181a43eeef7b91'
    dashboard_name = 'masc-dashboard-linux-x64.tar.gz'
    checksums = (root / 'SHA256SUMS').read_text().splitlines()
    if [expected_dashboard, dashboard_name] not in [line.split() for line in checksums]:
        raise RuntimeError('release checksum list differs from the published dashboard asset')
    print('CHAT_PROOF installer_and_checksums=matched tag=' + tag, flush=True)
    home, prefix, base = root / 'home', root / 'prefix', root / 'base'
    home.mkdir()
    base.mkdir()
    subprocess.run(['bash', root / 'install.sh', '--version', tag, '--prefix', prefix, '--base-path', base,
                    '--no-wizard', '--shell-path', 'none', '--no-guest-shim', '--no-seed'],
                   cwd=root, env={'HOME': str(home), 'PATH': os.environ['PATH']}, check=True,
                   timeout=330, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    binary = (prefix / 'masc').resolve(strict=True)
    if not binary.is_relative_to(prefix / '.masc-releases'):
        raise RuntimeError('expected the installed release')
    expected_binary = '8e8482db6acd306d8eb93e46605616cebc2071dfb1dccc1db58cf77315cf49b6'
    if file_digest(binary) != expected_binary:
        raise RuntimeError('binary differs from the public Linux x64 asset')
    bundle = binary.parent / 'assets/dashboard'
    manifest = binary.parent / 'release.json'
    if not (bundle / 'index.html').is_file():
        raise RuntimeError('installed dashboard index is absent')
    for record in (manifest, bundle / '.build-identity.json'):
        actual = subprocess.check_output(['jq', '-er', '.source_commit', record], text=True).strip()
        if actual != revision:
            raise RuntimeError('release revision differs: ' + record.name)
    print('CHAT_PROOF published_linux_x64=' + expected_binary + ' dashboard_receipt=' +
          file_digest(manifest), flush=True)
    return binary


def main() -> None:
    if os.environ.get('MASC_TEST_ALLOW_REAL_DOCKER') != '1' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('requires the isolated Docker job')
    checkout = Path(os.environ['GITHUB_WORKSPACE']).resolve(strict=True)
    revision = '1574ba70ddd9c08a8381eecb528dd8b541e71498'
    dashboard = checkout / 'dashboard'
    print('CHAT_PROOF test_driver=' + os.environ['GITHUB_SHA'], flush=True)
    subprocess.run(['pnpm', 'install', '--frozen-lockfile'], cwd=dashboard, check=True,
                   timeout=210, stdout=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory(prefix='casebook-browser-') as directory:
        root = Path(directory).resolve(strict=True)
        binary = install(root, revision)
        actual = subprocess.check_output([str(binary), 'build-commit'], text=True).strip()
        if actual != revision:
            raise RuntimeError('binary did not come from the selected commit')
        print('CHAT_PROOF dashboard_and_executable=' + revision, flush=True)
        smoke = Path(sys.argv[1]).resolve(strict=True)
        result = root / 'evidence'
        script = dashboard / 'e2e/casebook-browser-chat.mjs'
        subprocess.run([sys.executable, str(smoke), '--binary', str(binary),
                        '--image', 'masc-sandbox-test:ci', '--backend', 'docker',
                        '--browser-journey', str(script), '--output-dir', str(result)],
                       timeout=480, check=True)
        receipt = json.loads((result / 'receipt.json').read_text())
        if not receipt['schedule_notes']['request_to_result']:
            raise RuntimeError('missing scheduled note read')
        if receipt['result'] != 'PASS' or receipt['binary_commit'] != revision or receipt['backend'] != 'docker':
            raise RuntimeError('unmatched first-turn receipt')
        print('CHAT_PROOF ' + json.dumps({'source': revision, 'claims': receipt['claims'],
                                          'model_calls': receipt['model_requests']}), flush=True)


if __name__ == '__main__':
    main()
