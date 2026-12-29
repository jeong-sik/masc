#!/usr/bin/env python3
"""Stage the exact distribution from a successful RC, without rebuilding it."""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
import zipfile

from release_behavior import load_profile
from release_pr_checks import check_problem, read_checks
from release_ref import version_tag

PLATFORMS = ('macos-arm64', 'linux-x64', 'linux-arm64')
COMPANIONS_MANIFEST = Path(__file__).resolve().parents[1] / 'release-companions.json'
GITHUB_REVIEWS_PATH = Path(__file__).resolve().parents[1] / 'review' / 'github-reviews.py'


def load_github_reviews(path=GITHUB_REVIEWS_PATH):
    spec = importlib.util.spec_from_file_location('github_reviews', path)
    require(spec is not None and spec.loader is not None, f'Cannot load review evaluator: {path}')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_release_executable_names(manifest_path=COMPANIONS_MANIFEST):
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    require(manifest.get('schema') == 'masc.release-companions.v1',
            'Unsupported release-companions.json schema')
    entries = manifest.get('executables')
    require(isinstance(entries, list) and bool(entries),
            'release-companions.json must list executables')
    return tuple(entry['asset_name'] for entry in entries)


def api(repo, endpoint, *, pages=False):
    command = ['gh', 'api', f'repos/{repo}/{endpoint}']
    if pages:
        command += ['--paginate', '--slurp']
    return json.loads(subprocess.check_output(command, text=True))


def require(condition, message):
    if not condition:
        raise ValueError(message)


REVIEWS = load_github_reviews()


def validate_run(run, repo, commit, run_id):
    require(run['id'] == run_id, 'RC run identity changed')
    require(run['repository']['full_name'] == repo, 'RC belongs to another repository')
    require(run['head_repository']['id'] == run['repository']['id'], 'Fork RC is not publishable')
    require(run['path'] == '.github/workflows/release-candidate.yml', 'Not a release-candidate workflow')
    require(run['event'] == 'workflow_dispatch', 'RC was not explicitly dispatched')
    require(run['head_sha'] == commit, 'RC commit differs from the version tag')
    require(run['status'] == 'completed' and run['conclusion'] == 'success', 'Release candidate verification has not succeeded')


def candidate_ref(run: dict[str, object], tag: str) -> str:
    head = run['head_branch']
    if not isinstance(head, str):
        raise ValueError('Missing RC ref')
    ref = f'refs/tags/{tag}' if head == tag else f'refs/heads/{head}'
    require(version_tag(ref) == tag, 'RC ref and version tag disagree')
    return ref


def is_release_branch_for_tag(branch: object, tag: str) -> bool:
    if not isinstance(branch, str) or not branch:
        return False
    try:
        return version_tag(f'refs/heads/{branch}') == tag
    except ValueError:
        return False


def commits_outside_main(repo: str, commit: str) -> list[str]:
    pages = api(repo, f'compare/main...{commit}?per_page=100', pages=True)
    require(isinstance(pages, list) and bool(pages) and all(isinstance(page, dict) for page in pages),
            'Unexpected compare response from GitHub')
    ahead_by = pages[0].get('ahead_by')
    require(type(ahead_by) is int and ahead_by >= 0, 'Unexpected compare ahead_by count')
    shas: list[str] = []
    for page in pages:
        commits = page.get('commits')
        require(isinstance(commits, list), 'Unexpected compare commits list')
        for row in commits:
            require(isinstance(row, dict), 'Unexpected compare commit entry')
            shas.append(REVIEWS.sha(row.get('sha'), 'release-branch commit SHA'))
    require(len(shas) == ahead_by and len(set(shas)) == ahead_by,
            f'Cannot verify all {ahead_by} release-branch commits outside main (API returned {len(shas)})')
    if ahead_by > 0:
        require(commit in shas, f'Candidate commit {commit} missing from compare/main...{commit}')
    return shas


def pr_covers_release_commits(repo: str, pr: object, tag: str, branch_shas: set[str]) -> bool:
    if not isinstance(pr, dict):
        return False
    base = pr.get('base')
    head = pr.get('head')
    if not isinstance(base, dict) or not isinstance(head, dict):
        return False
    base_repo = base.get('repo')
    if not isinstance(base_repo, dict) or base_repo.get('full_name') != repo:
        return False
    base_ref = base.get('ref')
    head_ref = head.get('ref')
    head_sha = head.get('sha')
    state = pr.get('state')
    merged_at = pr.get('merged_at')
    is_merged = state == 'closed' and isinstance(merged_at, str) and bool(merged_at)
    # Path 1: PR merged into a release branch for this version.
    if is_release_branch_for_tag(base_ref, tag):
        return is_merged and pr.get('merge_commit_sha') in branch_shas
    # A reviewed release PR can remain Draft through publication.
    if base_ref == 'main' and is_release_branch_for_tag(head_ref, tag):
        head_repo = head.get('repo')
        if not isinstance(head_repo, dict) or head_repo.get('full_name') != repo:
            return False
        return (state == 'open' or is_merged) and head_sha in branch_shas
    return False


def pr_problem(repo: str, pr, number: int, head_sha: str, required: frozenset[str]) -> str | None:
    pages = api(repo, f'pulls/{number}/reviews?per_page=100', pages=True)
    require(isinstance(pages, list) and all(isinstance(page, list) for page in pages),
            f'Unexpected reviews response for PR #{number}')
    reviews = [review for page in pages for review in page]
    verdict = REVIEWS.evaluate(pr, reviews, head=head_sha)
    if not verdict['approval_ids'] or verdict['change_requests'] or verdict['ambiguous_review_ids']:
        return 'No unambiguous independent approval'
    current = read_checks(repo, number)
    if (current['headRefName'] != pr['head']['ref'] or current['baseRefName'] != pr['base']['ref']
            or current['state'] != ('OPEN' if pr['state'] == 'open' else 'MERGED')):
        return 'PR changed during verification'
    if current['baseRefName'] == 'main' and current['reviewDecision'] != 'APPROVED':
        return 'PR lacks approval for main'
    # Retargeting a stack layer can expand its diff at the same head.
    # Ordinary pushes to the base branch do not retarget a PR.
    changes = current['timelineItems']['nodes']
    if not isinstance(changes, list):
        return 'Missing PR base change history'
    if changes:
        retargeted = REVIEWS.submitted_at(changes[-1]['createdAt'])
        if not any(review['id'] in verdict['approval_ids']
                   and REVIEWS.submitted_at(review['submitted_at']) > retargeted for review in reviews):
            return 'PR needs independent approval after its last base change'
    return check_problem(current, head_sha, required,
                         lambda: api(repo, f'pulls/{number}/files?per_page=100', pages=True))


def check_branch_commits_reviewed(repo: str, tag: str, commit: str) -> None:
    branch_commits = commits_outside_main(repo, commit)
    if not branch_commits:
        return
    rules = api(repo, 'rules/branches/main?per_page=100', pages=True)
    required = frozenset(check['context'] for page in rules for rule in page
                         if rule['type'] == 'required_status_checks'
                         for check in rule['parameters']['required_status_checks'])
    require(required, 'Cannot establish the required checks for main')
    branch_shas = set(branch_commits)
    review_cache: dict[tuple[int, str], str | None] = {}
    unapproved: list[str] = []
    for sha in branch_commits:
        pages = api(repo, f'commits/{sha}/pulls?per_page=100', pages=True)
        require(isinstance(pages, list) and all(isinstance(page, list) for page in pages),
                f'Unexpected pull requests response for commit {sha}')
        pulls = [pr for page in pages for pr in page]
        problems: list[str] = []
        for pr in pulls:
            if not pr_covers_release_commits(repo, pr, tag, branch_shas):
                continue
            number, _, head = REVIEWS.pr_identity(pr)
            key = (number, head)
            if key not in review_cache:
                review_cache[key] = pr_problem(repo, pr, number, head, required)
            problem = review_cache[key]
            if problem is None:
                break
            problems.append(f'#{number} {problem}')
        else:
            unapproved.append(f"{sha} ({', '.join(problems) or 'no matching PR'})")
    require(not unapproved,
            'Release branch commits outside main lack an independently approved, checked PR: '
            + ', '.join(unapproved))


def check_candidate(repo: str, run: dict[str, object], tag: str, commit: str) -> None:
    ref = candidate_ref(run, tag)
    if ref == f'refs/tags/{tag}':
        # A tag-only dispatch has no independently selected release branch.
        comparison = api(repo, f'compare/{commit}...main')
        require(comparison['behind_by'] == 0, 'A tag-only RC must already be in main')
        return
    branch = api(repo, f'git/ref/{ref.removeprefix("refs/")}')
    require(branch['ref'] == ref and branch['object']['type'] == 'commit'
            and branch['object']['sha'] == commit, f'RC branch {ref} moved after verification')
    check_branch_commits_reviewed(repo, tag, commit)


def check_tag(repo, tag, commit):
    version_tag(f'refs/tags/{tag}')
    obj = api(repo, f'git/ref/tags/{tag}')['object']
    seen = set()
    while obj['type'] == 'tag':
        require(obj['sha'] not in seen, 'Cyclic annotated tag')
        seen.add(obj['sha'])
        obj = api(repo, f"git/tags/{obj['sha']}")['object']
    require(obj['type'] == 'commit' and obj['sha'] == commit, 'Version tag target changed')


def checked_run(repo, commit, run_id, tag):
    check_tag(repo, tag, commit)
    run = api(repo, f'actions/runs/{run_id}')
    validate_run(run, repo, commit, run_id)
    check_candidate(repo, run, tag, commit)
    pages = api(repo, f'actions/workflows/release-candidate.yml/runs?head_sha={commit}&per_page=100', pages=True)
    runs = [row for page in pages for row in page['workflow_runs'] if row['head_sha'] == commit]
    require(runs and max(row['id'] for row in runs) == run_id, 'A newer RC exists for this commit')
    return run


def select_artifact(artifacts, name, run):
    matches = [a for a in artifacts if a['name'] == name]
    require(len(matches) == 1, f'Expected one artifact: {name}')
    artifact = matches[0]
    require(artifact['expired'] is False, f'Artifact expired: {name}')
    require(artifact['workflow_run']['id'] == run['id']
            and artifact['workflow_run']['head_sha'] == run['head_sha'], 'Artifact provenance mismatch')
    require(re.fullmatch(r'sha256:[0-9a-f]{64}', artifact.get('digest') or '') is not None,
            'Artifact has no SHA-256 digest')
    return artifact


def extract_archive(archive, artifact, destination):
    with archive.open('rb') as source:
        digest = hashlib.file_digest(source, 'sha256').hexdigest()
    require('sha256:' + digest == artifact['digest'], 'Downloaded artifact digest mismatch')
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive) as bundle:
        names = set()
        for entry in bundle.infolist():
            # Both RC artifacts have a flat root. Do not accept paths or links.
            path = PurePosixPath(entry.filename)
            mode = (entry.external_attr >> 16) & 0o170000
            require(len(path.parts) == 1 and path.name not in ('.', '..')
                    and entry.filename == path.name and not entry.is_dir() and mode in (0, 0o100000),
                    f'Unexpected artifact entry: {entry.filename}')
            require(entry.filename not in names, 'Duplicate artifact entry')
            names.add(entry.filename)
            with bundle.open(entry) as source, (destination / path.name).open('wb') as target:
                shutil.copyfileobj(source, target)


def download(repo, artifact, destination):
    with tempfile.TemporaryDirectory() as temporary:
        archive = Path(temporary) / 'artifact.zip'
        with archive.open('wb') as output:
            subprocess.run(['gh', 'api', f"repos/{repo}/actions/artifacts/{artifact['id']}/zip"],
                           stdout=output, check=True)
        extract_archive(archive, artifact, destination)


def validate_receipt(receipt, run, repo, tag):
    require(receipt['schema_version'] == 2 and receipt['commit'] == run['head_sha'], 'RC receipt commit/schema mismatch')
    require(receipt['ref'] == candidate_ref(run, tag), 'RC receipt ref differs from the verified ref')
    require(receipt['run_attempt'] == run['run_attempt'], 'RC receipt is from another attempt')
    require(receipt['run_url'] == f"https://github.com/{repo}/actions/runs/{run['id']}", 'RC receipt run mismatch')
    require(receipt['checks_passed'] is True and receipt['published'] is False,
            'RC receipt is not successful verification')
    require(receipt['results'] == dict(compile='success', behavior='success', installation='success'),
            'RC receipt omits required release verification')
    require(receipt.get('behavior_scope') == load_profile(),
            'RC behavior selection differs from the reviewed release profile')


def validate_distribution(directory, checkout):
    expected = {'install.sh', 'install-runtime-setup.py', 'SHA256SUMS',
                'masc-exec-shim-linux-amd64', 'masc-exec-shim-linux-arm64',
                'masc-exec-shim-licenses-linux-amd64.tar.gz', 'masc-exec-shim-licenses-linux-arm64.tar.gz',
                'masc-alphatex-programs-linux-x64.tar.gz', 'masc-alphatex-programs-linux-arm64.tar.gz'}
    executable_names = load_release_executable_names()
    for arch in PLATFORMS:
        expected.update({f'{name}-{arch}' for name in executable_names})
        expected.update({f'masc-dashboard-{arch}.tar.gz', f'masc-release-dashboard-bundle-{arch}.py',
                         f'masc-runtime-{arch}.tar.gz'})
    actual = {p.name for p in directory.iterdir()}
    require(actual == expected, 'Distribution assets are missing or unexpected')
    hashes = {}
    for line in (directory / 'SHA256SUMS').read_text().splitlines():
        match = re.fullmatch(r'([0-9a-f]{64}) [ *](.+)', line)
        require(match is not None, 'Malformed distribution checksum')
        digest, name = match.groups()
        path = PurePosixPath(name)
        require(not path.is_absolute() and '..' not in path.parts and name not in hashes,
                'Unsafe or duplicate checksum path')
        if name in actual and name != 'SHA256SUMS':
            file = directory / name
        elif name == 'runtime.toml':
            file = checkout / 'config/runtime.toml'
        else:
            require(path.parts[0] == 'presets', 'Unknown checksum source')
            file = checkout / path
        with file.open('rb') as source:
            require(hashlib.file_digest(source, 'sha256').hexdigest() == digest,
                    f'Distribution checksum mismatch: {name}')
        hashes[name] = digest
    require(expected - {'SHA256SUMS'} <= hashes.keys(), 'Distribution asset lacks a checksum')


def prepare(repo, commit, run_id, tag, output, checkout):
    require(not output.exists(), 'Publication staging directory already exists')
    run = checked_run(repo, commit, run_id, tag)
    pages = api(repo, f'actions/runs/{run_id}/artifacts?per_page=100', pages=True)
    artifacts = [a for page in pages for a in page['artifacts']]
    receipt_artifact = select_artifact(artifacts, f"candidate-verification-{commit}-attempt-{run['run_attempt']}", run)
    distribution = select_artifact(artifacts, f"release-distribution-{run_id}", run)
    download(repo, receipt_artifact, output / 'receipt')
    receipt = json.loads((output / 'receipt/candidate-verification.json').read_text())
    validate_receipt(receipt, run, repo, tag)
    download(repo, distribution, output / 'assets')
    validate_distribution(output / 'assets', checkout)
    # RC checked this exact body, including its compare link and run URL.
    shutil.copyfile(output / 'receipt/release-body.md', output / 'release-body.md')
    plan = dict(repo=repo, commit=commit, run_id=run_id, tag=tag, attempt=run['run_attempt'])
    (output / 'publication.json').write_text(json.dumps(plan, indent=2) + '\n')
    recheck(output)
    print(f"Staged verified RC {run_id} attempt {run['run_attempt']} for {tag}; no rebuild")


def recheck(output):
    plan = json.loads((output / 'publication.json').read_text())
    run = checked_run(plan['repo'], plan['commit'], plan['run_id'], plan['tag'])
    require(run['run_attempt'] == plan['attempt'], 'RC was rerun after artifacts were selected')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo')
    parser.add_argument('--commit')
    parser.add_argument('--run', type=int)
    parser.add_argument('--tag')
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--recheck', action='store_true')
    args = parser.parse_args()
    if args.recheck:
        recheck(args.output)
    else:
        require(all((args.repo, args.commit, args.run, args.tag)), 'repo, commit, run and tag are required')
        prepare(args.repo, args.commit, args.run, args.tag, args.output, Path.cwd())


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, StopIteration, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f'Release publication refused: {error}') from error
