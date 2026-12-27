"""Release executable lists agree with scripts/release-companions.json across every copy.

task-3500 and #45119.  `scripts/release-companions.json` is the declarative SSOT
listing every release-named executable (`asset_name`, `build_target`, `kind`,
`builder`, `macos_notice`, `glibc_checked`, `otool_checked`).  Scripts and
workflows inside the repository read that manifest directly; self-contained
artifacts that run outside a checkout (`install.sh`, `build-linux-release.sh`,
`release-dashboard-bundle.py`'s standalone fallback, and
`lib/installed_dashboard.ml`) are verified here against the manifest.

Agreement alone missed #45119: every copy lacked the browser Add-on programs
at once.  So the manifest must also hold what the product looks for beside
masc or on PATH at run time: each ``Native_addon_program`` name
(lib/lane_addon/native_addon_program.ml) and the worker command of each
browser package masc carries (addons/browser/<source>/lane.toml).
"""
import argparse
import ast
import importlib.util
import json
import re
import subprocess
import sys
import tomllib
import unittest
from pathlib import Path

PRIMARY = 'masc'
MANIFEST_NAME = 'release-companions.json'

MANIFEST_ENTRIES = []
MANIFEST_NAMES = []
PACKAGER_NAMES = []
SMOKE_SCRIPT = ''
GATE_PLATFORMS = []
GATE_EXPECTED = set()
PARSER_ALLOWLIST = set()
LINUX_BUILD_TARGETS = []
RELEASE_WORKFLOW_STEPS = {}
PROBE_WORKFLOW_STEPS = {}
INSTALLER_UNINSTALL = []
INSTALLER_COMPANIONS = []
LOCAL_INSTALLER_SCRIPT = ''
LOCAL_INSTALLER_BUILD_TARGETS = []
BUNDLE_COMPANIONS = set()
BUNDLE_FALLBACK_COMPANIONS = set()
NATIVE_PROGRAMS = []
BROWSER_WORKERS = {}


def _checked(path, label, names):
    if not names or any(not isinstance(name, str) or not name for name in names):
        raise AssertionError(f'{path}: {label} did not parse into non-empty strings: {names!r}')
    if len(set(names)) != len(names):
        raise AssertionError(f'{path}: {label} has duplicates: {names!r}')
    return list(names)


def _load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f'{path}: cannot load Python module')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_manifest(path):
    """scripts/release-companions.json declarative SSOT."""
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('schema') != 'masc.release-companions.v1':
        raise AssertionError(f'{path}: unexpected schema {data.get("schema")!r}')
    entries = data.get('executables')
    if not isinstance(entries, list) or not entries:
        raise AssertionError(f'{path}: missing executables list')
    required_keys = {
        'asset_name', 'build_target', 'kind', 'builder',
        'macos_notice', 'glibc_checked', 'otool_checked',
    }
    for entry in entries:
        if not isinstance(entry, dict) or set(entry) != required_keys:
            raise AssertionError(f'{path}: malformed executable entry {entry!r}')
        if entry['kind'] not in ('primary', 'companion'):
            raise AssertionError(f'{path}: unexpected kind in {entry!r}')
        if entry['builder'] not in ('dune', 'cargo', 'script'):
            raise AssertionError(f'{path}: unexpected builder in {entry!r}')
        for flag in ('macos_notice', 'glibc_checked', 'otool_checked'):
            if type(entry[flag]) is not bool:
                raise AssertionError(f'{path}: non-bool {flag} in {entry!r}')
    names = _checked(path, 'executables[].asset_name', [e['asset_name'] for e in entries])
    primaries = [e['asset_name'] for e in entries if e['kind'] == 'primary']
    if primaries != [PRIMARY]:
        raise AssertionError(f'{path}: expected single primary {PRIMARY!r}, got {primaries!r}')
    return entries, names


def read_packager_names(path):
    """scripts/package-macos-runtime.py NAMES loaded from release-companions.json."""
    text = path.read_text(encoding='utf-8')
    if MANIFEST_NAME not in text:
        raise AssertionError(f'{path}: expected to read {MANIFEST_NAME}')
    module = _load_module('package_macos_runtime_check', path)
    return _checked(path, 'NAMES', list(module.NAMES))


def read_gate_expectations(path, manifest_names):
    """scripts/ci/prepare-release-publication.py PLATFORMS + expected assets."""
    text = path.read_text(encoding='utf-8')
    if MANIFEST_NAME not in text:
        raise AssertionError(f'{path}: expected to read {MANIFEST_NAME}')
    platforms_match = re.search(r'^PLATFORMS\s*=\s*\(([^)]*)\)', text, re.M)
    if platforms_match is None:
        raise AssertionError(f'{path}: no `PLATFORMS = (...)` tuple found')
    platforms = _checked(path, 'PLATFORMS', list(ast.literal_eval('(' + platforms_match.group(1) + ')')))
    body_match = re.search(r'^def validate_distribution.*?(?=^def |\Z)', text, re.S | re.M)
    if body_match is None:
        raise AssertionError(f'{path}: no validate_distribution() function found')
    body = body_match.group(0)
    if 'load_release_executable_names()' not in body:
        raise AssertionError(f'{path}: validate_distribution must call load_release_executable_names()')
    static_match = re.search(r'expected\s*=\s*\{([^}]*)\}', body)
    if static_match is None:
        raise AssertionError(f'{path}: no `expected = {{...}}` set inside validate_distribution')
    expected = set(ast.literal_eval('{' + static_match.group(1) + '}'))
    for arch in platforms:
        expected.update({f'{name}-{arch}' for name in manifest_names})
        expected.update({
            f'masc-dashboard-{arch}.tar.gz',
            f'masc-release-dashboard-bundle-{arch}.py',
            f'masc-runtime-{arch}.tar.gz',
        })
    return platforms, expected


def read_parser_allowlist(path):
    """lib/installed_dashboard.ml closed parse_companions allowlist."""
    text = path.read_text(encoding='utf-8')
    match = re.search(r'let parse_companions json =\n.*?~optional:\[([^\]]*)\]', text, re.S)
    if match is None:
        raise AssertionError(f'{path}: no parse_companions allowlist found')
    return _checked(path, 'parse_companions allowlist', re.findall(r'"([^"]+)"', match.group(1)))


def read_linux_build_targets(path):
    """scripts/build-linux-release.sh `release_binaries=( ... )` Dune targets."""
    text = path.read_text(encoding='utf-8')
    match = re.search(r'^release_binaries=\(\n(.*?)^\)', text, re.S | re.M)
    if match is None:
        raise AssertionError(f'{path}: no `release_binaries=( ... )` block found')
    return _checked(path, 'release_binaries', match.group(1).split())


def step_script(path, text, name):
    """The `run: |` body of the one workflow step named `name`.

    Shell line continuations are joined, so each command is one line.
    """
    lines = text.splitlines()
    starts = [index for index, line in enumerate(lines)
              if re.fullmatch(r'\s*- name: ' + re.escape(name) + r'\s*', line)]
    if len(starts) != 1:
        raise AssertionError(f'{path}: expected one step named {name!r}, found {len(starts)}')
    step_line = lines[starts[0]]
    step_indent = len(step_line) - len(step_line.lstrip())
    for index in range(starts[0] + 1, len(lines)):
        stripped = lines[index].lstrip()
        indent = len(lines[index]) - len(stripped)
        if stripped and indent <= step_indent:
            break
        if re.fullmatch(r'run: \|\s*', stripped):
            body = []
            for line in lines[index + 1:]:
                inner = line.lstrip()
                if inner and len(line) - len(inner) <= indent:
                    break
                body.append(line)
            return re.sub(r'\\\n\s*', ' ', '\n'.join(body))
    raise AssertionError(f'{path}: step {name!r} has no `run: |` block')


def read_installer(path):
    """scripts/install.sh: the uninstall list and every installed companion."""
    text = path.read_text(encoding='utf-8')
    uninstall = re.search(r'^uninstall_masc\(\) \{.*?^  for name in ([^;]+); do', text, re.S | re.M)
    if uninstall is None:
        raise AssertionError(f'{path}: no `for name in ...; do` loop in uninstall_masc()')
    assets = dict(re.findall(r'^([A-Z_]+)="([a-z0-9-]+)-\$PLATFORM_SUFFIX"$', text, re.M))
    destinations = dict(re.findall(r'^([A-Z_]+)="\$PREFIX/([a-z0-9-]+)"$', text, re.M))
    companions = []
    for asset_variable, destination_variable in re.findall(
            r'^install_release_companion "\$([A-Z_]+)" "\$([A-Z_]+)"$', text, re.M):
        if asset_variable not in assets or destination_variable not in destinations:
            raise AssertionError(f'{path}: install_release_companion names an undefined '
                                 f'{asset_variable} or {destination_variable}')
        if assets[asset_variable] != destinations[destination_variable]:
            raise AssertionError(f'{path}: companion asset {assets[asset_variable]} is installed '
                                 f'as {destinations[destination_variable]}')
        companions.append(destinations[destination_variable])
    return (_checked(path, 'uninstall list', uninstall.group(1).split()),
            _checked(path, 'installed companions', companions))


def read_local_installer(path):
    """scripts/install-local-build.sh reads release-companions.json and prints its Dune targets."""
    text = path.read_text(encoding='utf-8')
    if MANIFEST_NAME not in text:
        raise AssertionError(f'{path}: expected to read {MANIFEST_NAME}')
    raw = subprocess.check_output(['bash', str(path), '--print-build-targets'], text=True).splitlines()
    targets = [line.removeprefix('./') for line in raw]
    return text, _checked(path, '--print-build-targets', targets)


def read_bundle_companions(path):
    """scripts/release-dashboard-bundle.py runtime COMPANIONS and standalone fallback."""
    text = path.read_text(encoding='utf-8')
    if MANIFEST_NAME not in text:
        raise AssertionError(f'{path}: expected to read {MANIFEST_NAME}')
    module = _load_module('release_dashboard_bundle_check', path)
    return (
        set(_checked(path, 'COMPANIONS', sorted(module.COMPANIONS))),
        set(_checked(path, '_FALLBACK_COMPANIONS', sorted(module._FALLBACK_COMPANIONS))),
    )


def read_native_programs(path):
    """lib/lane_addon/native_addon_program.ml `let name = function` cases."""
    text = path.read_text(encoding='utf-8')
    match = re.search(r'^let name = function\n((?:[ \t]*\|.*\n)+)', text, re.M)
    if match is None:
        raise AssertionError(f'{path}: no `let name = function` cases found')
    return _checked(path, 'Native_addon_program names',
                    re.findall(r'\|\s*\w+\s*->\s*"([^"]+)"', match.group(1)))


def read_browser_workers(directory):
    """The command each carried browser package (addons/browser/<source>/lane.toml) runs.

    A bare command is looked up on PATH; one with a slash runs from the package.
    """
    manifests = sorted(directory.glob('*/lane.toml'))
    if not manifests:
        raise AssertionError(f'{directory}: no browser package manifest */lane.toml found')
    workers = {}
    for manifest in manifests:
        command = tomllib.loads(manifest.read_text(encoding='utf-8')).get('command')
        if not isinstance(command, list) or not command or not isinstance(command[0], str):
            raise AssertionError(f'{manifest}: command is not a non-empty list: {command!r}')
        if '/' not in command[0]:
            workers[manifest.parent.name] = command[0]
    return workers


class CompanionListConsistency(unittest.TestCase):
    maxDiff = None

    def assertSameNames(self, expected, actual, where,
                        reference='scripts/release-companions.json'):
        self.assertEqual(
            {'missing': sorted(set(expected) - set(actual)),
             'unexpected': sorted(set(actual) - set(expected))},
            {'missing': [], 'unexpected': []},
            f'{where} differs from {reference}')

    def companions(self):
        return {e['asset_name'] for e in MANIFEST_ENTRIES if e['kind'] == 'companion'}

    def dune_targets(self):
        return [e['build_target'] for e in MANIFEST_ENTRIES if e['builder'] == 'dune']

    def test_packager_reads_every_manifest_executable(self):
        self.assertSameNames(MANIFEST_NAMES, PACKAGER_NAMES,
                             'package-macos-runtime.py NAMES')

    def test_smoke_reads_manifest_for_assets_and_executable_check(self):
        self.assertIn(MANIFEST_NAME, SMOKE_SCRIPT)
        self.assertIn('for a in "${EXECUTABLES[@]}"; do', SMOKE_SCRIPT)
        self.assertIn('ASSETS+=("$name-$ARCH")', SMOKE_SCRIPT)

    def test_gate_expects_every_manifest_executable_on_every_platform(self):
        missing = [f'{name}-{arch}'
                   for name in MANIFEST_NAMES
                   for arch in GATE_PLATFORMS
                   if f'{name}-{arch}' not in GATE_EXPECTED]
        self.assertEqual([], missing,
                         f'prepare-release-publication.py validate_distribution misses: {missing}')

    def test_parser_allowlist_equals_receipt_companions(self):
        self.assertSameNames(self.companions(), PARSER_ALLOWLIST,
                             'installed_dashboard.ml parse_companions allowlist')

    def test_linux_release_build_matches_manifest_dune_targets(self):
        self.assertSameNames(self.dune_targets(), LINUX_BUILD_TARGETS,
                             'build-linux-release.sh release_binaries')

    def test_manifest_flags_match_builders(self):
        for entry in MANIFEST_ENTRIES:
            with self.subTest(asset=entry['asset_name']):
                if entry['builder'] == 'dune':
                    self.assertTrue(entry['build_target'].startswith('bin/'))
                    self.assertTrue(entry['macos_notice'])
                    self.assertTrue(entry['glibc_checked'])
                    self.assertTrue(entry['otool_checked'])
                elif entry['builder'] == 'cargo':
                    self.assertTrue(entry['build_target'].startswith('tools/'))
                    self.assertFalse(entry['macos_notice'])
                    self.assertTrue(entry['glibc_checked'])
                    self.assertTrue(entry['otool_checked'])
                else:
                    self.assertTrue(entry['build_target'].startswith('scripts/'))
                    self.assertFalse(entry['macos_notice'])
                    self.assertFalse(entry['glibc_checked'])
                    self.assertFalse(entry['otool_checked'])

    def test_release_workflow_reads_manifest_in_every_packaging_step(self):
        expected_filters = {
            'Build (macOS)': 'e["builder"] == "dune"',
            'Collect OCaml dependency notices (macOS)': 'e["macos_notice"]',
            'Package binary': "manifest['executables']",
            'Assert shipped Linux binaries meet the glibc floor': 'e["glibc_checked"]',
            'Package binary-matched dashboard distribution': 'e["kind"] == "companion"',
            'Verify advertised release assets': 'e["asset_name"]',
        }
        for step_name, selector in expected_filters.items():
            with self.subTest(step=step_name):
                body = RELEASE_WORKFLOW_STEPS[step_name]
                self.assertIn(MANIFEST_NAME, body)
                self.assertIn(selector, body)
                self.assertNotIn('< <(', body)

    def test_probe_workflow_reads_manifest_including_otool_check(self):
        expected_filters = {
            'Build runtime companions': 'e["builder"] == "dune"',
            'Bundle relocatable runtime with release filenames': "manifest['executables']",
            'Validate packaged identity and record dependencies': 'e["otool_checked"]',
        }
        for step_name, selector in expected_filters.items():
            with self.subTest(step=step_name):
                body = PROBE_WORKFLOW_STEPS[step_name]
                self.assertIn(MANIFEST_NAME, body)
                self.assertIn(selector, body)
                self.assertNotIn('< <(', body)

    def test_installer_installs_and_uninstalls_every_companion(self):
        self.assertSameNames(self.companions(), INSTALLER_COMPANIONS,
                             'install.sh install_release_companion calls')
        self.assertSameNames(MANIFEST_NAMES, INSTALLER_UNINSTALL, 'install.sh uninstall list')

    def test_local_installer_reads_manifest_and_builds_every_dune_target(self):
        self.assertIn(MANIFEST_NAME, LOCAL_INSTALLER_SCRIPT)
        self.assertSameNames(self.dune_targets(), LOCAL_INSTALLER_BUILD_TARGETS,
                             'install-local-build.sh --print-build-targets')

    def test_bundle_helper_and_fallback_match_manifest_companions(self):
        self.assertSameNames(self.companions(), BUNDLE_COMPANIONS,
                             'release-dashboard-bundle.py COMPANIONS')
        self.assertSameNames(self.companions(), BUNDLE_FALLBACK_COMPANIONS,
                             'release-dashboard-bundle.py _FALLBACK_COMPANIONS')

    def test_release_ships_every_program_the_browser_addon_runs(self):
        required = [('Native_addon_program', name) for name in NATIVE_PROGRAMS]
        required += [(f'addons/browser/{source}/lane.toml command', worker)
                     for source, worker in BROWSER_WORKERS.items()]
        companions = self.companions()
        unshipped = sorted(f'{where}: {name}' for where, name in required
                           if name not in companions)
        self.assertEqual(
            [],
            unshipped,
            'a release installation lacks programs the browser Add-on runs; add them to '
            'scripts/release-companions.json and the self-contained copies this suite checks')


def main():
    parser = argparse.ArgumentParser(
        description='Assert every release executable list agrees with scripts/release-companions.json.')
    parser.add_argument('--manifest', type=Path, default=None,
                        help='scripts/release-companions.json')
    parser.add_argument('--packager', type=Path, required=True,
                        help='scripts/package-macos-runtime.py')
    parser.add_argument('--smoke', type=Path, required=True,
                        help='scripts/install-smoke.sh')
    parser.add_argument('--gate', type=Path, required=True,
                        help='scripts/ci/prepare-release-publication.py')
    parser.add_argument('--parser', type=Path, required=True,
                        help='lib/installed_dashboard.ml')
    parser.add_argument('--linux-build', type=Path, required=True,
                        help='scripts/build-linux-release.sh')
    parser.add_argument('--release-workflow', type=Path, required=True,
                        help='.github/workflows/release-build.yml')
    parser.add_argument('--installer', type=Path, required=True,
                        help='scripts/install.sh')
    parser.add_argument('--local-installer', type=Path, default=None,
                        help='scripts/install-local-build.sh')
    parser.add_argument('--bundle', type=Path, required=True,
                        help='scripts/release-dashboard-bundle.py')
    parser.add_argument('--runtime-probe', type=Path, required=True,
                        help='.github/workflows/linux-x64-probe.yml')
    parser.add_argument('--native-programs', type=Path, required=True,
                        help='lib/lane_addon/native_addon_program.ml')
    parser.add_argument('--browser-packages', type=Path, required=True,
                        help='addons/browser')
    args = parser.parse_args()
    manifest_path = args.manifest or args.packager.with_name(MANIFEST_NAME)

    global MANIFEST_ENTRIES, MANIFEST_NAMES, PACKAGER_NAMES, SMOKE_SCRIPT
    global GATE_PLATFORMS, GATE_EXPECTED, PARSER_ALLOWLIST, LINUX_BUILD_TARGETS
    global RELEASE_WORKFLOW_STEPS, PROBE_WORKFLOW_STEPS
    global INSTALLER_UNINSTALL, INSTALLER_COMPANIONS
    global LOCAL_INSTALLER_SCRIPT, LOCAL_INSTALLER_BUILD_TARGETS
    global BUNDLE_COMPANIONS, BUNDLE_FALLBACK_COMPANIONS
    global NATIVE_PROGRAMS, BROWSER_WORKERS

    MANIFEST_ENTRIES, MANIFEST_NAMES = read_manifest(manifest_path)
    PACKAGER_NAMES = read_packager_names(args.packager)
    SMOKE_SCRIPT = args.smoke.read_text(encoding='utf-8')
    GATE_PLATFORMS, GATE_EXPECTED = read_gate_expectations(args.gate, MANIFEST_NAMES)
    PARSER_ALLOWLIST = set(read_parser_allowlist(args.parser))
    LINUX_BUILD_TARGETS = read_linux_build_targets(args.linux_build)
    release_text = args.release_workflow.read_text(encoding='utf-8')
    RELEASE_WORKFLOW_STEPS = {
        name: step_script(args.release_workflow, release_text, name)
        for name in (
            'Build (macOS)',
            'Collect OCaml dependency notices (macOS)',
            'Package binary',
            'Assert shipped Linux binaries meet the glibc floor',
            'Package binary-matched dashboard distribution',
            'Verify advertised release assets',
        )
    }
    probe_text = args.runtime_probe.read_text(encoding='utf-8')
    PROBE_WORKFLOW_STEPS = {
        name: step_script(args.runtime_probe, probe_text, name)
        for name in (
            'Build runtime companions',
            'Bundle relocatable runtime with release filenames',
            'Validate packaged identity and record dependencies',
        )
    }
    INSTALLER_UNINSTALL, INSTALLER_COMPANIONS = read_installer(args.installer)
    local_installer_path = args.local_installer or args.installer.with_name('install-local-build.sh')
    LOCAL_INSTALLER_SCRIPT, LOCAL_INSTALLER_BUILD_TARGETS = read_local_installer(local_installer_path)
    BUNDLE_COMPANIONS, BUNDLE_FALLBACK_COMPANIONS = read_bundle_companions(args.bundle)
    NATIVE_PROGRAMS = read_native_programs(args.native_programs)
    BROWSER_WORKERS = read_browser_workers(args.browser_packages)

    suite = unittest.TestLoader().loadTestsFromTestCase(CompanionListConsistency)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(0 if result.wasSuccessful() else 1)


if __name__ == '__main__':
    main()
