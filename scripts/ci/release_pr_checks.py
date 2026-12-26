"""Verify required PR jobs at the reviewed head without starting more CI."""
from __future__ import annotations

from collections.abc import Callable
import json
import subprocess
from typing import TypedDict

from pr_source_changes import needs_rocq_check, needs_type_check


QUERY = """
query($owner: String!, $name: String!, $number: Int!, $targets: [PullRequestTimelineItemsItemType!]!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      headRefOid baseRefName headRefName state reviewDecision changedFiles
      timelineItems(last: 1, itemTypes: $targets) {
        nodes {
          ... on BaseRefChangedEvent { createdAt }
          ... on AutomaticBaseChangeSucceededEvent { createdAt }
        }
      }
      statusCheckRollup {
        commit { oid }
        contexts(first: 100) {
          pageInfo { hasNextPage }
          nodes {
            ... on CheckRun {
              name status conclusion
              checkSuite { workflowRun { runNumber event file { path } } }
            }
          }
        }
      }
    }
  }
}
"""


class WorkflowRun(TypedDict):
    runNumber: int
    event: str
    file: dict[str, str]


class CheckRun(TypedDict):
    name: str
    status: str
    conclusion: str | None
    checkSuite: dict[str, WorkflowRun | None]


class Contexts(TypedDict):
    pageInfo: dict[str, bool]
    nodes: list[CheckRun]


class Rollup(TypedDict):
    commit: dict[str, str]
    contexts: Contexts


class PullRequest(TypedDict):
    headRefOid: str
    headRefName: str
    baseRefName: str
    state: str
    reviewDecision: str | None
    changedFiles: int
    timelineItems: dict[str, list[dict[str, str]]]
    statusCheckRollup: Rollup | None


def read_checks(repo: str, number: int) -> PullRequest:
    owner, name = repo.split('/')
    result = json.loads(subprocess.check_output([
        'gh', 'api', 'graphql', '-f', f'query={QUERY}', '-f', f'owner={owner}',
        '-f', f'name={name}', '-F', 'targets[]=BASE_REF_CHANGED_EVENT',
        '-F', 'targets[]=AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT', '-F', f'number={number}',
    ], text=True))
    if result.get('errors'):
        raise ValueError(f'Cannot read checks of candidate PR #{number}')
    pr: PullRequest = result['data']['repository']['pullRequest']
    return pr


def check_problem(pr: PullRequest, head: str, required: frozenset[str],
                  read_files: Callable[[], list[list[dict[str, str]]]]) -> str | None:
    """Check only required jobs. A skip needs evidence from the changed paths."""
    rollup = pr['statusCheckRollup']
    if not rollup or pr['headRefOid'] != head or rollup['commit']['oid'] != head:
        return f'No PR checks at {head}'
    contexts = rollup['contexts']
    if contexts['pageInfo']['hasNextPage'] is not False:
        return f'Incomplete PR checks at {head}'
    # A restack can leave several suites on one SHA (#53686). Read one
    # current workflow run as a unit, never a passing job from an older run.
    runs: dict[int, list[CheckRun]] = {}
    for row in contexts['nodes']:
        suite = row.get('checkSuite')
        run = suite['workflowRun'] if suite else None
        if (run and run['event'] == 'pull_request'
                and run['file']['path'] == '.github/workflows/pr-type-check.yml'):
            runs.setdefault(run['runNumber'], []).append(row)
    if not runs:
        return f'No PR type-check workflow at {head}'
    latest = runs[max(runs)]
    skipped: set[str] = set()
    for name in sorted(required):
        matches = [row for row in latest if row['name'] == name]
        if not matches:
            return f'Missing {name} in PR workflow run {max(runs)} at {head}'
        for check in matches:
            if check['status'] != 'COMPLETED':
                return f'No completed PR job for {name} at {head}'
            if check['conclusion'] == 'SKIPPED' and name in ('type-check', 'rocq-proofs'):
                skipped.add(name)
            elif check['conclusion'] != 'SUCCESS':
                return f'Required {name} check did not pass at {head}'
    if not skipped:
        return None
    # A lower stack layer can report skipped jobs even when it changes inputs.
    # Check both sides of a rename, as the PR selector does.
    files = [row for page in read_files() for row in page]
    count = pr['changedFiles']
    if not files or len({row['filename'] for row in files}) != count or len(files) != count:
        return 'Incomplete candidate PR file list'
    paths = [row['filename'] for row in files]
    paths.extend(row['previous_filename'] for row in files if row['status'] == 'renamed')
    if 'type-check' in skipped and needs_type_check(paths):
        return 'PR skipped type-check despite changing build inputs'
    if 'rocq-proofs' in skipped and needs_rocq_check(paths):
        return 'PR skipped rocq-proofs despite changing proof inputs'
    return None
