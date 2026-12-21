#!/usr/bin/env python3
"""Exercise the sweep's selection and its stop rules without contacting GitHub."""
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit


HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location('approval_merge_sweep',
                                              HERE / 'approval-merge-sweep.py')
assert SPEC is not None and SPEC.loader is not None
SWEEP = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SWEEP)
# The model of GitHub that linked-issues is tested against; the sweep hands it
# the same documents.
LINKED_SPEC = importlib.util.spec_from_file_location('test_linked_issues',
                                                     HERE / 'test_linked_issues.py')
assert LINKED_SPEC is not None and LINKED_SPEC.loader is not None
LINKED = importlib.util.module_from_spec(LINKED_SPEC)
LINKED_SPEC.loader.exec_module(LINKED)


def sha(number):
    return f'{number:040x}'


def approval(login, number, state='APPROVED'):
    return {'state': state, 'author': {'login': login}, 'commit': {'oid': sha(number)}}


def row(number, base='main', *, approvals=2, **changes):
    value = {'number': number, 'isDraft': False, 'mergeable': 'MERGEABLE',
             'isCrossRepository': False, 'baseRefName': base, 'headRefName': f'b{number}',
             'headRefOid': sha(number), 'autoMergeRequest': None,
             'latestOpinionatedReviews': {'nodes': [
                 approval(f'reviewer-{n}', number) for n in range(approvals)]}}
    return dict(value, **changes)


def check_run(conclusion, name=None, started=None):
    """A check run; the listing names it and dates its start, a bare one does not."""
    run = {'__typename': 'CheckRun', 'conclusion': conclusion}
    if name is not None:
        run['name'] = name
    if started is not None:
        run['startedAt'] = started
    return run


def commit_status(state):
    return {'__typename': 'StatusContext', 'state': state}


def rollup(*checks):
    """The head commit's checks as the listing query returns them."""
    return {'contexts': {'nodes': list(checks)}}


def never(number):
    raise AssertionError(f'#{number} needed no stack lookup')


class Selection(unittest.TestCase):
    def test_a_ready_pull_request_on_main_is_selected(self):
        self.assertEqual(SWEEP.select([row(1)], never), [1])

    def test_what_the_worker_would_certainly_hold_is_not_selected(self):
        stale = row(6, approvals=1)
        stale['latestOpinionatedReviews']['nodes'][0]['commit']['oid'] = sha(999)
        refused = row(8)
        refused['latestOpinionatedReviews']['nodes'].append(
            approval('reviewer-9', 8, 'CHANGES_REQUESTED'))
        rows = [row(1, approvals=0), row(2, isDraft=True), row(3, headRefName='release/v1'),
                row(4, mergeable='CONFLICTING'), row(5, 'other-branch'), stale,
                refused, row(9, isCrossRepository=True)]
        self.assertEqual(SWEEP.select(rows, never), [])

    def test_a_check_that_said_no_stops_repeated_entry(self):
        for conclusion in ('FAILURE', 'TIMED_OUT', 'STARTUP_FAILURE', 'ACTION_REQUIRED'):
            with self.subTest(conclusion=conclusion):
                failed = row(11, statusCheckRollup=rollup(check_run('SUCCESS'),
                                                          check_run(conclusion)))
                self.assertEqual(SWEEP.select([failed], never), [])
        for state in ('FAILURE', 'ERROR'):
            with self.subTest(state=state):
                refused = row(12, statusCheckRollup=rollup(commit_status('SUCCESS'),
                                                           commit_status(state)))
                self.assertEqual(SWEEP.select([refused], never), [])

    def test_a_cancelled_check_says_nothing(self):
        # Approval merge request cancels its own older runs and the cancelled
        # run stays in the rollup, whose aggregate state reads FAILURE. #53381
        # was approved on its head and mergeable, UNSTABLE for that alone, and
        # no sweep picked it.
        cancelled = row(13, statusCheckRollup=rollup(check_run('SUCCESS'),
                                                     check_run('CANCELLED')))
        self.assertEqual(SWEEP.select([cancelled], never), [13])

    def test_a_failed_run_that_a_newer_run_of_the_same_name_replaced_says_nothing(self):
        # #53686: `type-check` failed twice on a stale merge ref (01:54Z, 02:04Z),
        # then passed on the same head (02:13Z). The rollup keeps all three; the
        # pull request was approved and CLEAN, and no sweep picked it. The
        # listing's order is not the runs' order, so both orders are read.
        failed_once = check_run('FAILURE', 'type-check', '2026-11-20T01:54:55Z')
        failed_twice = check_run('FAILURE', 'type-check', '2026-11-20T02:04:39Z')
        passed = check_run('SUCCESS', 'type-check', '2026-11-20T02:13:11Z')
        changes = check_run('SUCCESS', 'changes', '2026-11-20T02:13:00Z')
        for checks in ([failed_once, failed_twice, passed, changes],
                       [passed, changes, failed_twice, failed_once]):
            with self.subTest(first=checks[0]['startedAt']):
                replaced = row(30, statusCheckRollup=rollup(*checks))
                self.assertEqual(SWEEP.select([replaced], never), [30])

    def test_the_newest_run_of_a_name_decides_even_when_an_older_run_passed(self):
        passed = check_run('SUCCESS', 'type-check', '2026-11-20T02:00:00Z')
        failed = check_run('FAILURE', 'type-check', '2026-11-20T02:10:00Z')
        for checks in ([passed, failed], [failed, passed]):
            with self.subTest(first=checks[0]['conclusion']):
                refused = row(31, statusCheckRollup=rollup(*checks))
                self.assertEqual(SWEEP.select([refused], never), [])

    def test_a_failure_under_another_name_is_not_replaced_by_a_pass(self):
        refused = row(32, statusCheckRollup=rollup(
            check_run('FAILURE', 'changes', '2026-11-20T02:00:00Z'),
            check_run('SUCCESS', 'type-check', '2026-11-20T02:10:00Z')))
        self.assertEqual(SWEEP.select([refused], never), [])

    def test_a_rerun_that_has_not_started_replaces_the_failed_run(self):
        # A queued re-run has no start yet; it is the newest, and a run that has
        # not decided leaves the pull request selectable.
        queued = row(33, statusCheckRollup=rollup(
            check_run('FAILURE', 'type-check', '2026-11-20T02:00:00Z'),
            check_run(None, 'type-check')))
        self.assertEqual(SWEEP.select([queued], never), [33])

    def test_a_check_that_has_not_decided_stays_selectable(self):
        # A running check has no conclusion yet; a pending or expected status
        # can still pass on a later run.
        undecided = [check_run(None), check_run('SKIPPED'), check_run('NEUTRAL'),
                     commit_status('PENDING'), commit_status('EXPECTED'),
                     commit_status('SUCCESS')]
        rows = [row(20 + offset, statusCheckRollup=rollup(check))
                for offset, check in enumerate(undecided)]
        self.assertEqual(SWEEP.select(rows, never), [20, 21, 22, 23, 24, 25])

    def test_a_row_without_a_rollup_stays_selectable(self):
        self.assertEqual(SWEEP.select([row(1), row(2, statusCheckRollup=None)], never), [1, 2])

    def test_a_failure_among_unknown_kinds_still_stops_entry(self):
        # The listing is a union; a member this code does not know says nothing,
        # and a null member must not hide the failed check beside it.
        mixed = row(14, statusCheckRollup=rollup({'__typename': 'Something'}, None,
                                                 check_run('FAILURE')))
        unknown = row(15, statusCheckRollup=rollup({'__typename': 'Something'}, None))
        self.assertEqual(SWEEP.select([mixed, unknown], never), [15])

    def test_a_workflow_file_pull_request_is_left_to_the_human_path(self):
        touched = row(16, files={'totalCount': 1,
                                 'nodes': [{'path': '.github/workflows/ci.yml'}]})
        source = row(17, files={'totalCount': 1,
                                'nodes': [{'path': 'lib/keeper/keeper_loop.ml'}]})
        self.assertEqual(SWEEP.select([touched, source], never), [17])

    def test_a_truncated_workflow_listing_falls_through_to_the_worker(self):
        truncated = row(18, files={'totalCount': 300, 'nodes': []})
        unavailable = row(19, files=None)
        partial = row(20, files={'totalCount': 2, 'nodes': [None, {'path': 'lib/a.ml'}]})
        self.assertEqual(SWEEP.select([truncated, unavailable, partial], never), [18, 19, 20])

    def test_an_approval_from_a_commit_author_or_committer_account_counts(self):
        # GitHub refuses only the opener's own approval. Every session commits
        # through one shared account, so the commit author and committer say
        # nothing about who reviewed; their approvals count like any other.
        shared = row(41, approvals=1)
        shared['commits'] = {'nodes': [{
            'commit': {'author': {'user': {'login': 'reviewer-0'}},
                        'committer': {'user': {'login': 'reviewer-0'}}}}]}
        self.assertEqual(SWEEP.select([shared], never), [41])

    def test_a_reserved_pull_request_is_left_to_github(self):
        self.assertEqual(SWEEP.select([row(1, autoMergeRequest={'enabledAt': 't'})], never), [])

    def test_a_fully_ready_stack_is_selected_once_and_after_single_pull_requests(self):
        rows = [row(1), row(2, 'b1'), row(3, 'b2'), row(9)]
        self.assertEqual(SWEEP.select(rows, never), [9, 1])

    def test_a_native_stack_with_an_unready_layer_waits(self):
        rows = [row(1), row(2, 'b1', approvals=0)]
        asked = []
        self.assertEqual(SWEEP.select(rows, lambda n: asked.append(n) or True), [])
        self.assertEqual(asked, [1])

    def test_an_ordinary_pull_request_merges_without_the_branch_built_on_it(self):
        rows = [row(1), row(2, 'b1', approvals=0)]
        self.assertEqual(SWEEP.select(rows, lambda n: False), [1])

    def test_native_membership_uses_one_lazy_open_list_across_pages(self):
        pages = [[{'number': 1}, {'number': 2, 'stack': None}],
                 [{'number': 3, 'stack': {'number': 9}}]]
        with patch.object(SWEEP, 'gh', return_value=pages) as gh:
            in_stack = SWEEP.native_stack_lookup('owner/repo')
            gh.assert_not_called()
            self.assertFalse(in_stack(1))
            self.assertFalse(in_stack(2))
            self.assertTrue(in_stack(3))
            self.assertTrue(in_stack(4))  # Gone since selection. Skip this candidate.
            gh.assert_called_once_with(['api', 'repos/owner/repo/pulls?state=open&per_page=100',
                                        '--paginate', '--slurp'])

    def test_branches_that_name_each_other_end_the_walk(self):
        rows = [row(1), row(2, 'b1'), row(3, 'b2', headRefName='b1')]
        self.assertEqual(SWEEP.select(rows, never), [1])

    def test_scope_bottom_maps_native_stack_members_to_bottom(self):
        rows = [row(1), row(2, 'b1'), row(3, 'b2')]
        self.assertEqual(SWEEP.scope_bottom(rows, 1, lambda n: 10), 1)
        self.assertEqual(SWEEP.scope_bottom(rows, 2, lambda n: 10), 1)
        self.assertEqual(SWEEP.scope_bottom(rows, 3, lambda n: 10), 1)

    def test_scope_bottom_does_not_map_non_native_child_to_parent(self):
        rows = [row(1), row(2, 'b1', approvals=0)]
        self.assertEqual(SWEEP.scope_bottom(rows, 1, lambda n: None), 1)
        self.assertIsNone(SWEEP.scope_bottom(rows, 2, lambda n: None))

    def test_scope_bottom_rejects_mismatched_stack_numbers_and_vanished_prs(self):
        rows = [row(1), row(2, 'b1'), row(3, 'b2')]
        different_stack = {1: 10, 2: 20, 3: 20}
        self.assertIsNone(SWEEP.scope_bottom(rows, 3, lambda n: different_stack[n]))
        detached_middle = {1: 10, 2: None, 3: 10}
        self.assertIsNone(SWEEP.scope_bottom(rows, 3, lambda n: detached_middle[n]))
        self.assertIsNone(SWEEP.scope_bottom(rows, 2, lambda n: SWEEP._MISSING))
        cross_repo = [row(1), row(2, 'b1', isCrossRepository=True)]
        self.assertIsNone(SWEEP.scope_bottom(cross_repo, 2, lambda n: 10))

    def test_scope_bottom_rejects_cycles_and_missing_or_ambiguous_parents(self):
        cyclic = [row(1, 'b2'), row(2, 'b1')]
        self.assertIsNone(SWEEP.scope_bottom(cyclic, 1, lambda n: 10))
        missing_parent = [row(2, 'deleted-base')]
        self.assertIsNone(SWEEP.scope_bottom(missing_parent, 2, lambda n: 10))
        ambiguous = [row(1, headRefName='dup'), row(2, headRefName='dup'), row(3, 'dup')]
        self.assertIsNone(SWEEP.scope_bottom(ambiguous, 3, lambda n: 10))

    def test_stack_lookups_distinguishes_missing_pr_from_native_stack(self):
        pages = [[{'number': 1, 'stack': None}, {'number': 2, 'stack': {'number': 9}}]]
        with patch.object(SWEEP, 'gh', return_value=pages) as gh:
            in_stack, stack_number_of = SWEEP.stack_lookups('owner/repo')
            self.assertFalse(in_stack(1))
            self.assertTrue(in_stack(2))
            self.assertTrue(in_stack(99))
            self.assertIsNone(stack_number_of(1))
            self.assertEqual(stack_number_of(2), 9)
            self.assertIs(stack_number_of(99), SWEEP._MISSING)
            gh.assert_called_once()


def ref(name, tip=1, *pulls, truncated=False):
    return {'name': name, 'target': {'oid': sha(tip)},
            'associatedPullRequests': {'pageInfo': {'hasNextPage': truncated}, 'nodes': [
                {'state': state, 'headRefOid': sha(head), 'isCrossRepository': fork,
                 'mergedBy': None if merger is None else {'login': merger}}
                for state, head, fork, merger in pulls]}}


WORKER = ('MERGED', 1, False, 'github-actions')


def branches(*refs):
    """What `walk` answers for BRANCHES: the repository's fields and its branches."""
    return {'defaultBranchRef': {'name': 'main'}}, list(refs)


class GitHub:
    """Answers the reads of `clean_branches` and records the branches it deletes.

    GitHub lists the pull requests in `opened_after_first_delete`, as
    (side, branch, number), only once a first branch is gone. Reading the open
    pull requests of a branch in `unreadable` fails.
    """

    def __init__(self, refs, *, default: str | None = 'main', opened_after_first_delete=(),
                 unreadable=()):
        self.refs = refs
        self.default = None if default is None else {'name': default}
        self.opened = opened_after_first_delete
        self.unreadable = unreadable
        self.deleted = []

    def gh(self, arguments):
        last = {'hasNextPage': False, 'endCursor': None}
        if arguments[:2] == ['api', 'graphql'] and arguments[3] == f'query={SWEEP.BRANCHES}':
            return {'data': {'repository': {'defaultBranchRef': self.default,
                                            'refs': {'pageInfo': last, 'nodes': self.refs}}}}
        if arguments[:2] == ['api', 'graphql'] and arguments[3] == f'query={SWEEP.OPEN_PULLS}':
            return {'data': {'repository': {'pullRequests': {'pageInfo': last, 'nodes': []}}}}
        address = urlsplit(arguments[1])
        if address.path == 'repos/owner/repo/branches':
            return []
        if address.path == 'repos/owner/repo/pulls':
            query = parse_qs(address.query)
            side = 'head' if 'head' in query else 'base'
            asked = query[side][0]
            if asked.removeprefix('owner:') in self.unreadable:
                raise ValueError('API rate limit exceeded')
            listed = self.opened if self.deleted else ()
            return [{'number': number} for opened_side, branch, number in listed
                    if opened_side == side and
                    asked == (f'owner:{branch}' if side == 'head' else branch)]
        raise AssertionError(f'unexpected gh call: {arguments}')

    def push(self, command, **_):
        self.deleted.append(command[-1].removeprefix(':refs/heads/'))
        return subprocess.CompletedProcess(command, 0, '', '')

    def clean(self):
        with patch.object(SWEEP, 'gh', side_effect=self.gh), \
             patch.object(SWEEP.subprocess, 'run', side_effect=self.push):
            return SWEEP.clean_branches('owner/repo', SWEEP.time.monotonic(), False)


class MergedLeftovers(unittest.TestCase):
    def test_a_branch_whose_worker_merge_ended_at_its_tip_goes(self):
        self.assertEqual(SWEEP.merged_leftovers([ref('b1', 1, WORKER)], [], set(), 'main'),
                         [('b1', sha(1))])

    def test_everything_else_stays(self):
        refs = [ref('main', 1, WORKER),
                ref('release/v1', 1, WORKER),
                ref('moved', 2, WORKER),                      # a commit after the merge
                ref('reused', 1, WORKER, ('OPEN', 1, False, None)),
                ref('base-of-open', 1, WORKER),
                ref('head-of-open', 1, WORKER),               # its open pull request was not listed
                ref('too-many-pull-requests', 1, WORKER, truncated=True),
                ref('develop', 1, WORKER),
                ref('merged-by-a-person', 1, ('MERGED', 1, False, 'someone')),
                ref('merger-unknown', 1, ('MERGED', 1, False, None)),
                ref('fork', 1, ('MERGED', 1, True, 'github-actions')),
                ref('no-pull-request', 1)]
        rows = [row(9, 'base-of-open'), row(8, headRefName='head-of-open')]
        self.assertEqual(SWEEP.merged_leftovers(refs, rows, {'develop'}, 'main'), [])

    def test_protected_names_come_from_every_page_of_the_rest_listing(self):
        pages = {1: [{'name': f'release/{n}'} for n in range(100)], 2: [{'name': 'develop'}]}
        def listing(arguments):
            return pages[int(arguments[-1].rsplit('=', 1)[1])]
        with patch.object(SWEEP, 'gh', side_effect=listing):
            names = SWEEP.protected_branches('owner/repo')
        self.assertEqual(len(names), 101)
        self.assertIn('develop', names)

    def test_an_unreadable_protection_listing_deletes_nothing(self):
        with patch.object(SWEEP, 'walk', return_value=branches(ref('b1', 1, WORKER))), \
             patch.object(SWEEP, 'open_pulls', return_value=[]), \
             patch.object(SWEEP, 'protected_branches', side_effect=ValueError('refused')), \
             patch.object(SWEEP.subprocess, 'run') as run:
            record = SWEEP.clean_branches('owner/repo', SWEEP.time.monotonic(), False)
        run.assert_not_called()
        self.assertEqual(record, {'error': 'refused'})

    def test_deleting_carries_a_lease_on_the_tip(self):
        done = subprocess.CompletedProcess([], 0, '', '')
        with patch.object(SWEEP.subprocess, 'run', return_value=done) as run:
            self.assertIsNone(SWEEP.delete_branch('owner/repo', 'b1', sha(1)))
        command = run.call_args.args[0]
        self.assertIn(f'--force-with-lease=refs/heads/b1:{sha(1)}', command)
        self.assertEqual(command[-2:], ['https://github.com/owner/repo.git', ':refs/heads/b1'])

    def test_a_refusal_and_an_unreadable_listing_are_records(self):
        refused = subprocess.CompletedProcess([], 1, '', 'stale info')
        with patch.object(SWEEP, 'walk', return_value=branches(ref('b1', 1, WORKER))), \
             patch.object(SWEEP, 'open_pulls', return_value=[]), \
             patch.object(SWEEP, 'protected_branches', return_value=set()), \
             patch.object(SWEEP.KEEP, 'kept_by_open_pull', return_value=None), \
             patch.object(SWEEP.subprocess, 'run', return_value=refused):
            record = SWEEP.clean_branches('owner/repo', SWEEP.time.monotonic(), False)
        self.assertEqual(record, {'found': 1, 'deleted': 0, 'not_reached': 0,
                                  'refused': [{'branch': 'b1', 'reason': 'stale info'}]})
        with patch.object(SWEEP, 'walk', side_effect=ValueError('refused')):
            self.assertEqual(SWEEP.clean_branches('owner/repo', 0, False),
                             {'error': 'refused'})

    def test_a_pull_request_opened_during_the_sweep_keeps_its_base(self):
        with patch.object(SWEEP, 'walk', return_value=branches(ref('b1', 1, WORKER))), \
             patch.object(SWEEP, 'open_pulls', return_value=[row(9, 'b1')]) as listing, \
             patch.object(SWEEP, 'protected_branches', return_value=set()), \
             patch.object(SWEEP.subprocess, 'run') as run:
            record = SWEEP.clean_branches('owner/repo', SWEEP.time.monotonic(), False)
        listing.assert_called_once()
        run.assert_not_called()
        self.assertEqual(record['found'], 0)

    def test_a_dry_run_deletes_nothing(self):
        with patch.object(SWEEP, 'walk', return_value=branches(ref('b1', 1, WORKER))), \
             patch.object(SWEEP, 'open_pulls', return_value=[]), \
             patch.object(SWEEP, 'protected_branches', return_value=set()), \
             patch.object(SWEEP.subprocess, 'run') as run:
            record = SWEEP.clean_branches('owner/repo', SWEEP.time.monotonic(), True)
        run.assert_not_called()
        self.assertEqual((record['found'], record['not_reached']), (1, 1))

    def test_a_pull_request_opened_after_the_first_delete_keeps_the_next_branch(self):
        for side in ('base', 'head'):
            with self.subTest(side=side):
                github = GitHub([ref('b1', 1, WORKER), ref('b2', 1, WORKER)],
                                opened_after_first_delete=[(side, 'b2', 9)])
                record = github.clean()
                self.assertEqual(github.deleted, ['b1'])
                self.assertEqual([refusal['branch'] for refusal in record['refused']], ['b2'])

    def test_a_branch_whose_open_pull_requests_cannot_be_read_stays(self):
        github = GitHub([ref('b1', 1, WORKER), ref('b2', 1, WORKER)], unreadable={'b1'})
        record = github.clean()
        self.assertEqual(github.deleted, ['b2'])
        self.assertEqual([refusal['branch'] for refusal in record['refused']], ['b1'])

    def test_the_default_branch_stays_whatever_its_name(self):
        github = GitHub([ref('develop', 1, WORKER), ref('b1', 1, WORKER)], default='develop')
        self.assertEqual(github.clean()['found'], 1)
        self.assertEqual(github.deleted, ['b1'])
        unread = GitHub([ref('b1', 1, WORKER)], default=None)
        self.assertIn('error', unread.clean())
        self.assertEqual(unread.deleted, [])


def closer(number, *, merged=True, repository='owner/repo'):
    return {'number': number, 'merged': merged, 'repository': {'nameWithOwner': repository}}


def open_issue(number, *closers, total=None):
    return {'number': number, 'url': LINKED.url(number),
            'closedByPullRequestsReferences': {
                'totalCount': len(closers) if total is None else total, 'nodes': list(closers)}}


class Repository(LINKED.FakeGitHub):
    """linked-issues' model of GitHub, with the open issues the sweep lists first.

    The listing is answered from the model in pages of the document's `first`
    and kept in `listings`; every other document goes to linked-issues' model.
    """

    def __init__(self, issues, *pulls, **behaviour):
        super().__init__(*pulls, **behaviour)
        self.issues, self.listings = list(issues), []

    def __call__(self, document, **variables):
        if document != SWEEP.OPEN_ISSUES:
            return super().__call__(document, **variables)
        self.listings.append(variables.get('cursor'))
        _, selections = LINKED.parse(document)
        return LINKED.resolve({'repository': self.listing}, selections, variables)

    def listing(self, arguments, variables):
        return dict(self.repository(arguments, variables), issues=self.page)

    def page(self, arguments, variables):
        assert LINKED.argument(arguments, 'states', variables) == 'OPEN', arguments
        assert 'after: $cursor' in arguments, arguments
        start = int(variables.get('cursor', 0))
        end = start + int(LINKED.argument(arguments, 'first', variables))
        return {'pageInfo': {'hasNextPage': end < len(self.issues), 'endCursor': str(end)},
                'nodes': self.issues[start:end]}


class LeftoverLinkedIssues(unittest.TestCase):
    def close(self, github, *, dry_run=False, started=None):
        with patch.object(SWEEP, 'graphql', github):
            return SWEEP.close_merged_issues(
                'owner/repo', SWEEP.time.monotonic() if started is None else started, dry_run)

    def test_an_issue_a_merge_on_main_left_open_closes(self):
        github = Repository([open_issue(7, closer(101))], (101, LINKED.pull(101, LINKED.issue(7))))
        self.assertEqual(self.close(github), {
            'pull_requests': [101], 'not_reached': 0,
            'issues': [{'pr': 101, 'issue': LINKED.url(7), 'closed': True}]})
        self.assertEqual(github.closes, ['I_7'])

    def test_an_issue_of_a_stack_layer_also_closes_when_its_merge_commit_is_on_main(self):
        """A layer merges into its parent branch; one whose merge is not on main stays open."""
        github = Repository(
            [open_issue(7, closer(102)), open_issue(8, closer(103))],
            (102, LINKED.pull(102, LINKED.issue(7), base='feat/parent')),
            (103, LINKED.pull(103, LINKED.issue(8), base='feat/layer-2')),
            ahead={102: 0, 103: 2})
        record = self.close(github)
        self.assertEqual(record['pull_requests'], [102, 103])
        self.assertEqual(LINKED.decisions(record['issues']),
                         [(102, LINKED.url(7), True), (103, LINKED.url(8), False)])
        self.assertEqual(github.closes, ['I_7'])

    def test_an_issue_reopened_after_the_merge_stays_open(self):
        github = Repository([open_issue(7, closer(101))], (101, LINKED.pull(101, LINKED.issue(7))),
                            reopened_at={'I_7': [LINKED.AFTER_THE_MERGE]})
        record = self.close(github)
        self.assertEqual(LINKED.decisions(record['issues']), [(101, LINKED.url(7), False)])
        self.assertEqual(github.closes, [])

    def test_a_closer_that_did_not_merge_here_is_not_passed_and_an_unread_list_is_a_record(self):
        github = Repository([
            open_issue(7, closer(101, merged=False), closer(102, repository='other/repo')),
            open_issue(8),
            open_issue(9, None, closer(103), total=21)],
            (103, LINKED.pull(103, LINKED.issue(9))))
        record = self.close(github)
        self.assertEqual(record['pull_requests'], [103])
        self.assertEqual(record['issues'], [
            {'issue': LINKED.url(9), 'closed': False,
             'reason': '21 closing pull requests; only the first 2 were read'},
            {'issue': LINKED.url(9), 'closed': False,
             'reason': '1 closing pull requests are not readable'},
            {'pr': 103, 'issue': LINKED.url(9), 'closed': True}])
        self.assertEqual(github.closes, ['I_9'])

    def test_every_page_of_open_issues_is_read(self):
        issues = [open_issue(number) for number in range(1, 101)] + [open_issue(500, closer(101))]
        github = Repository(issues, (101, LINKED.pull(101, LINKED.issue(500))))
        self.assertEqual(self.close(github)['pull_requests'], [101])
        self.assertEqual(github.listings, [None, '100'])
        self.assertEqual(github.closes, ['I_500'])

    def test_a_dry_run_and_a_sweep_out_of_time_close_nothing(self):
        for name, behaviour in (('dry run', {'dry_run': True}),
                                ('out of time',
                                 {'started': SWEEP.time.monotonic() - SWEEP.SWEEP_SECONDS})):
            with self.subTest(name):
                github = Repository([open_issue(7, closer(101))],
                                    (101, LINKED.pull(101, LINKED.issue(7))))
                record = self.close(github, **behaviour)
                self.assertEqual(record, {'pull_requests': [101], 'not_reached': 1, 'issues': []})
                self.assertEqual((github.reads, github.closes), ([], []))

    def test_a_read_that_fails_is_a_record(self):
        with patch.object(SWEEP, 'graphql', side_effect=ValueError('API rate limit exceeded')):
            self.assertEqual(SWEEP.close_merged_issues('owner/repo', SWEEP.time.monotonic(), False),
                             {'error': 'API rate limit exceeded'})
        github = Repository([open_issue(7, closer(101))], read=ValueError('refused'))
        self.assertEqual(self.close(github)['issues'], [
            {'prs': [101], 'closed': False, 'reason': 'ValueError: refused'}])
        self.assertEqual(github.closes, [])


class Sweeping(unittest.TestCase):
    def sweep(self, exits, *, rows=None, in_stack=None, stack_numbers=None,
              clock=None, freeze=None, argv=('sweep',)):
        runs = []
        def run(command, **kwargs):
            runs.append((command[-1], kwargs['env']['DISPATCH_PR'],
                         kwargs['env']['GITHUB_EVENT_NAME']))
            return subprocess.CompletedProcess(command, exits[len(runs) - 1])
        patches = [patch.object(SWEEP, 'open_pulls',
                                return_value=[row(1), row(2), row(3)] if rows is None else rows),
                   patch.object(SWEEP, 'quota', return_value=None),
                   patch.object(SWEEP, 'clean_branches', return_value={'found': 0}),
                   patch.object(SWEEP, 'close_merged_issues',
                                return_value={'pull_requests': [], 'not_reached': 0, 'issues': []}),
                   patch.object(SWEEP.subprocess, 'run', side_effect=run),
                   patch.dict(os.environ, dict(GITHUB_REPOSITORY='owner/repo',
                                               **({'MASC_RELEASE_FREEZE': freeze}
                                                  if freeze is not None else {}))),
                   patch.object(SWEEP.sys, 'argv', list(argv))]
        if in_stack is not None or stack_numbers is not None:
            lookup_in = (in_stack if in_stack is not None
                         else lambda n: stack_numbers.get(n) is not None)
            lookup_num = (stack_numbers.get if stack_numbers is not None
                          else lambda n: 10 if lookup_in(n) else None)
            patches.append(patch.object(
                SWEEP, 'stack_lookups',
                return_value=(lookup_in, lookup_num)))
        if clock is not None:
            patches.append(patch.object(SWEEP.time, 'monotonic', side_effect=clock))
        output = io.StringIO()
        for item in patches:
            item.start()
        try:
            with redirect_stdout(output):
                code = SWEEP.main()
        finally:
            for item in reversed(patches):
                item.stop()
        return code, runs, output.getvalue()

    def test_targeted_sweep_starts_worker_with_requested_pr_and_stack_id(self):
        stack_rows = [row(1), row(2, 'b1'), row(3, 'b2')]
        seen_envs = []
        def run(command, **kwargs):
            seen_envs.append((kwargs['env'].get('DISPATCH_PR'), kwargs['env'].get('DISPATCH_STACK')))
            return subprocess.CompletedProcess(command, 0)
        with patch.object(SWEEP, 'open_pulls', return_value=stack_rows), \
             patch.object(SWEEP, 'stack_lookups',
                          return_value=(lambda n: True, lambda n: 10)), \
             patch.object(SWEEP, 'quota', return_value=None), \
             patch.object(SWEEP, 'clean_branches', return_value={'found': 0}), \
             patch.object(SWEEP, 'close_merged_issues',
                          return_value={'pull_requests': [], 'not_reached': 0, 'issues': []}), \
             patch.object(SWEEP.subprocess, 'run', side_effect=run), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep', '--pr', '3']), \
             redirect_stdout(io.StringIO()) as output:
            code = SWEEP.main()
        self.assertEqual(code, 0)
        self.assertEqual(seen_envs, [('3', '10')])
        raw = output.getvalue().split('::endgroup::\n')[-1]
        payload = json.loads(raw)
        self.assertEqual(payload['candidates'], [3])
        self.assertEqual(payload['target_resolution'], {
            'status': 'selected', 'target': 3, 'bottom': 1, 'stack': 10})

    def test_targeted_sweep_distinguishes_unmapped_from_not_ready(self):
        rows = [row(1), row(2, 'b1', approvals=0)]
        code, runs, output = self.sweep(
            [], rows=rows, in_stack=lambda n: False, argv=('sweep', '--pr', '2'))
        self.assertEqual((code, runs), (0, []))
        payload = json.loads(output)
        self.assertEqual(payload['candidates'], [])
        self.assertEqual(payload['target_resolution']['status'], 'unmapped')
        self.assertIn('not in a native stack', payload['target_resolution']['reason'])

        code, runs, output = self.sweep(
            [], rows=rows, stack_numbers={1: 10, 2: 10}, argv=('sweep', '--pr', '2'))
        self.assertEqual((code, runs), (0, []))
        payload = json.loads(output)
        self.assertEqual(payload['candidates'], [])
        self.assertEqual(payload['target_resolution']['status'], 'not_ready')
        self.assertEqual(payload['target_resolution']['bottom'], 1)
        self.assertEqual(payload['target_resolution']['stack'], 10)
        self.assertIn('#1', payload['target_resolution']['reason'])

    def test_targeted_sweep_worker_blocks_submission_after_stack_membership_change(self):
        import importlib.util as _util
        test_spec = _util.spec_from_file_location('test_auto_merge_e2e', HERE / 'test_approval_auto_merge.py')
        assert test_spec is not None and test_spec.loader is not None
        auto_test_mod = _util.module_from_spec(test_spec)
        test_spec.loader.exec_module(auto_test_mod)
        auto_mod = auto_test_mod.MERGE

        def sweep_rows():
            return [
                row(101, 'main', headRefName='layer-101'),
                row(102, 'layer-101', headRefName='layer-102'),
            ]

        for scenario in ('unstacked', 'moved_stack', 'unchanged'):
            with self.subTest(scenario=scenario):
                captured_envs = []
                def capture_dispatch(command, **kwargs):
                    captured_envs.append(dict(kwargs['env']))
                    return subprocess.CompletedProcess(command, 0)
                with patch.object(SWEEP, 'open_pulls', return_value=sweep_rows()), \
                     patch.object(SWEEP, 'stack_lookups',
                                  return_value=(lambda n: True, lambda n: 900)), \
                     patch.object(SWEEP, 'quota', return_value=None), \
                     patch.object(SWEEP, 'clean_branches', return_value={'found': 0}), \
                     patch.object(SWEEP, 'close_merged_issues',
                                  return_value={'pull_requests': [], 'not_reached': 0, 'issues': []}), \
                     patch.object(SWEEP.subprocess, 'run', side_effect=capture_dispatch), \
                     patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
                     patch.object(SWEEP.sys, 'argv', ['sweep', '--pr', '102']), \
                     redirect_stdout(io.StringIO()):
                    self.assertEqual(SWEEP.main(), 0)
                self.assertEqual(len(captured_envs), 1)
                self.assertEqual(captured_envs[0].get('DISPATCH_PR'), '102')
                self.assertEqual(captured_envs[0].get('DISPATCH_STACK'), '900')
                env = dict(captured_envs[0], GITHUB_STEP_SUMMARY='', MASC_RELEASE_FREEZE='0')
                with auto_test_mod.FakeGitHub(['open', 'open']) as github:
                    if scenario == 'unstacked':
                        github.pulls[102]['base'] = {'ref': 'main', 'sha': auto_test_mod.sha(0), 'repo': auto_test_mod.HOME}
                        github.pulls[102]['stack'] = None
                        github.pulls[101]['stack'] = {'id': 7, 'number': 900, 'base': {'ref': 'main'}, 'position': 1, 'size': 1}
                        github.stack = {'id': 7, 'number': 900, 'base': {'ref': 'main'}, 'pull_requests': [auto_test_mod.listed(github.pulls[101])]}
                    elif scenario == 'moved_stack':
                        for num in (101, 102):
                            github.pulls[num]['stack'] = dict(github.pulls[num]['stack'], number=901)
                        github.stack = dict(github.stack, number=901)
                        orig_output = github.output
                        def moved_output(cmd):
                            if any('/stacks/901' in part for part in cmd):
                                body = json.dumps(github.stack)
                                return ('HTTP/2.0 200 OK\nContent-Type: application/json\n\n' + body
                                        if '--include' in cmd else body)
                            return orig_output(cmd)
                        github.output = moved_output
                    worker_out = io.StringIO()
                    worker_err = io.StringIO()
                    with patch.dict(os.environ, env, clear=True), \
                         patch.object(auto_mod.sys, 'argv', ['auto-merge', '--hand-off-now']), \
                         patch.object(auto_mod, 'submit', return_value={'status': 'merged'}) as submit, \
                         patch.object(auto_mod, 'wake_main_build', return_value={}), \
                         patch.object(auto_mod, 'delete_merged_heads', return_value={}), \
                         patch.object(auto_mod, 'close_linked_issues', return_value={}), \
                         redirect_stdout(worker_out), redirect_stderr(worker_err):
                        worker_code = auto_mod.main()
                    diag = f'out={worker_out.getvalue()!r} err={worker_err.getvalue()!r}'
                    if scenario == 'unchanged':
                        self.assertEqual(worker_code, 0, diag)
                        submit.assert_called_once()
                        self.assertEqual(submit.call_args.args[1], 102)
                    else:
                        self.assertEqual(worker_code, 0, diag)
                        submit.assert_not_called()
                        self.assertEqual(github.mutations, [])
                        self.assertIn('"status": "held"', worker_out.getvalue())
                        if scenario == 'moved_stack':
                            self.assertIn('no longer in native stack #900', worker_out.getvalue())

    def test_each_candidate_gets_one_worker_run_that_hands_its_receipt_off(self):
        code, runs, output = self.sweep([0, 1, 0])
        self.assertEqual(code, 0)  # a held or failed scope does not fail the sweep
        self.assertEqual(runs, [('--hand-off-now', n, 'workflow_dispatch') for n in '123'])
        self.assertIn('"stopped": null', output)
        self.assertIn('"linked_issues": {', output)

    def test_a_quota_exit_stops_the_sweep(self):
        code, runs, output = self.sweep([SWEEP.QUOTA_EXIT])
        self.assertEqual((code, len(runs)), (0, 1))
        self.assertIn('"stopped": "quota reached"', output)
        self.assertIn('"not_reached": [\n    2,\n    3\n  ]', output)

    def test_no_worker_starts_after_the_sweep_time(self):
        ticks = iter([0, 0, SWEEP.SWEEP_SECONDS, SWEEP.SWEEP_SECONDS])
        code, runs, output = self.sweep([0], clock=lambda: next(ticks))
        self.assertEqual((code, len(runs)), (0, 1))
        self.assertIn('"stopped": "sweep time used up"', output)

    def test_an_unreadable_listing_is_the_only_red_sweep(self):
        errors = io.StringIO()
        with patch.object(SWEEP, 'open_pulls', side_effect=ValueError('refused')), \
             patch.object(SWEEP, 'quota', return_value={'core': {'remaining': 0}}), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), redirect_stderr(errors):
            self.assertEqual(SWEEP.main(), 1)
        self.assertIn('refused', errors.getvalue())
        self.assertIn('"quota_before": {"core": {"remaining": 0}}', errors.getvalue())

    def test_the_quota_record_keeps_limit_and_reset(self):
        budget = {'remaining': 7, 'limit': 9, 'reset': 11, 'used': 2}
        answer = {'resources': {'core': budget, 'graphql': budget, 'search': budget}}
        with patch.object(SWEEP, 'gh', return_value=answer):
            self.assertEqual(SWEEP.quota(), {
                name: {'remaining': 7, 'limit': 9, 'reset': 11} for name in ('core', 'graphql')})
        with patch.object(SWEEP, 'gh', side_effect=ValueError('refused')):
            self.assertIsNone(SWEEP.quota())

    def test_a_refusal_is_recorded_from_its_start(self):
        refused = subprocess.CompletedProcess([], 1, '', 'API rate limit exceeded' + 'x' * 900)
        with patch.object(SWEEP.subprocess, 'run', return_value=refused), \
             self.assertRaisesRegex(ValueError, '^API rate limit exceeded'):
            SWEEP.gh(['api', 'graphql'])

    def test_the_exit_status_matches_the_worker(self):
        spec = importlib.util.spec_from_file_location('worker', HERE / 'approval-auto-merge.py')
        assert spec is not None and spec.loader is not None
        worker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(worker)
        self.assertEqual(SWEEP.QUOTA_EXIT, worker.QUOTA_EXIT)
        self.assertEqual(SWEEP.REQUIRED_APPROVALS, worker.REQUIRED_APPROVALS)

    def test_the_worker_run_carries_its_kill_budget(self):
        seen = {}
        def run(command, **kwargs):
            seen.update(kwargs['env'])
            return subprocess.CompletedProcess(command, 0)
        with patch.object(SWEEP, 'open_pulls', return_value=[row(1)]), \
             patch.object(SWEEP, 'quota', return_value=None), \
             patch.object(SWEEP, 'clean_branches', return_value={'found': 0}), \
             patch.object(SWEEP.subprocess, 'run', side_effect=run), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()):
            self.assertEqual(SWEEP.main(), 0)
        self.assertEqual(seen.get('DISPATCH_WORKER_BUDGET_SECONDS'),
                         str(SWEEP.WORKER_TIMEOUT_SECONDS))

    def test_a_frozen_sweep_starts_no_worker(self):
        code, runs, output = self.sweep([], freeze='1')
        self.assertEqual((code, runs), (0, []))
        # The gate fires before the quota read, so the report carries the
        # skip reason and the reservation reclaim; these rows carry none.
        self.assertIn('"status": "freeze_skipped"', output)
        self.assertIn('MASC_RELEASE_FREEZE=1', output)
        self.assertNotIn('quota_before', output)
        self.assertNotIn('"open":', output)

    def test_a_dry_sweep_still_walks_during_the_freeze(self):
        code, runs, output = self.sweep([], freeze='1', argv=('sweep', '--dry-run'))
        self.assertEqual((code, runs), (0, []))
        self.assertIn('"stopped": "dry run"', output)
        self.assertNotIn('freeze_skipped', output)

    def test_the_sweep_reads_the_freeze_variable_when_the_env_is_empty(self):
        def gh(arguments):
            if arguments == ['api', 'repos/owner/repo/actions/variables/'
                                   'MASC_RELEASE_FREEZE']:
                return {'value': '1'}
            raise AssertionError(arguments)
        with patch.object(SWEEP, 'gh', side_effect=gh), \
             patch.object(SWEEP, 'open_pulls', return_value=[]) as walk, \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()) as output:
            self.assertEqual(SWEEP.main(), 0)
        # The one open-list read of a frozen sweep is the reclaim walk; the
        # quota read and the worker runs stay skipped.
        walk.assert_called_once()
        self.assertIn('freeze_skipped', output.getvalue())

    def test_a_frozen_sweep_reclaims_armed_reservations(self):
        """task-4046 review: the reclaim runs during a freeze — a pre-freeze
        reservation would still let GitHub merge on the required checks —
        but a freeze-exempt row keeps its reservation."""
        armed, exempt = row(1), row(2)
        armed['autoMergeRequest'] = {'enabledAt': '2026-11-24T10:00:00Z'}
        exempt['autoMergeRequest'] = {'enabledAt': '2026-11-24T10:00:00Z'}
        exempt['labels'] = {'nodes': [{'name': 'freeze-exempt'}]}
        commands, errors = [], io.StringIO()
        def run(command, **kwargs):
            commands.append(list(command))
            return subprocess.CompletedProcess(command, 0)
        with patch.object(SWEEP, 'open_pulls', return_value=[armed, exempt, row(3)]), \
             patch.object(SWEEP, 'quota') as quota, \
             patch.object(SWEEP.subprocess, 'run', side_effect=run), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo',
                                     'MASC_RELEASE_FREEZE': '1'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()) as output, redirect_stderr(errors):
            self.assertEqual(SWEEP.main(), 0)
        self.assertEqual(commands, [['gh', 'pr', 'merge', '1', '--repo',
                                     'owner/repo', '--disable-auto']])
        quota.assert_not_called()
        self.assertIn('"status": "freeze_skipped"', output.getvalue())
        self.assertIn('"reclaimed"', output.getvalue())
        self.assertIn('"not_reclaimed": []', output.getvalue())
        self.assertEqual(errors.getvalue(), '')

    def test_a_frozen_sweep_reports_a_failed_reclaim_and_continues(self):
        """task-4046 review: a missed reclaim is one stderr line and the
        report still names it — the sweep never stops at the first row."""
        armed = row(1, autoMergeRequest={'enabledAt': '2026-11-24T10:00:00Z'})
        refused = subprocess.CompletedProcess([], 1, '',
                                             'gh: pull request 1 is not armed')
        errors = io.StringIO()
        with patch.object(SWEEP, 'open_pulls', return_value=[armed]), \
             patch.object(SWEEP, 'quota'), \
             patch.object(SWEEP.subprocess, 'run', return_value=refused), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo',
                                     'MASC_RELEASE_FREEZE': '1'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()) as output, redirect_stderr(errors):
            self.assertEqual(SWEEP.main(), 0)
        self.assertIn('"not_reclaimed"', output.getvalue())
        self.assertIn('could not reclaim the armed reservation on #1',
                      errors.getvalue())
        self.assertIn('not armed', errors.getvalue())

    def test_an_unreadable_freeze_variable_is_not_a_freeze_but_not_silent(self):
        """task-4046 review: the sweep's fail-open fallback says so on stderr."""
        errors = io.StringIO()
        def gh(arguments):
            if arguments == ['api', 'repos/owner/repo/actions/variables/'
                                   'MASC_RELEASE_FREEZE']:
                raise ValueError('Resource not accessible by integration')
            raise AssertionError(arguments)
        with patch.object(SWEEP, 'gh', side_effect=gh), \
             patch.object(SWEEP, 'open_pulls', return_value=[]), \
             patch.object(SWEEP, 'quota', return_value=None), \
             patch.object(SWEEP, 'clean_branches', return_value={'found': 0}), \
             patch.object(SWEEP, 'close_merged_issues',
                          return_value={'pull_requests': [], 'not_reached': 0,
                                        'issues': []}), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()) as output, redirect_stderr(errors):
            self.assertEqual(SWEEP.main(), 0)
        # Not frozen, and the report says the ordinary path ran: only the run
        # log carries the reason the gate could not be read.
        self.assertNotIn('freeze_skipped', output.getvalue())
        recorded = errors.getvalue()
        self.assertIn('MASC_RELEASE_FREEZE', recorded)
        self.assertIn('Resource not accessible by integration', recorded)
        self.assertIn('treating the release freeze as off', recorded)

    def test_a_missing_freeze_variable_is_a_quiet_off_state(self):
        """task-4046 review: a variable that does not exist is the ordinary
        off state — the sweep walks, no freeze_skipped, no stderr line."""
        errors = io.StringIO()
        def gh(arguments):
            if arguments == ['api', 'repos/owner/repo/actions/variables/'
                                   'MASC_RELEASE_FREEZE']:
                raise ValueError('gh: Not Found (HTTP 404)')
            raise AssertionError(arguments)
        with patch.object(SWEEP, 'gh', side_effect=gh), \
             patch.object(SWEEP, 'open_pulls', return_value=[]) as walk, \
             patch.object(SWEEP, 'quota', return_value=None), \
             patch.object(SWEEP, 'clean_branches', return_value={'found': 0}), \
             patch.object(SWEEP, 'close_merged_issues',
                          return_value={'pull_requests': [], 'not_reached': 0,
                                        'issues': []}), \
             patch.dict(os.environ, {'GITHUB_REPOSITORY': 'owner/repo'}), \
             patch.object(SWEEP.sys, 'argv', ['sweep']), \
             redirect_stdout(io.StringIO()) as output, redirect_stderr(errors):
            self.assertEqual(SWEEP.main(), 0)
        self.assertEqual(walk.call_count, 1)
        self.assertNotIn('freeze_skipped', output.getvalue())
        self.assertNotIn('release-freeze', errors.getvalue())
        self.assertNotIn('MASC_RELEASE_FREEZE', errors.getvalue())

    def test_orphaned_native_stack_on_merged_parent_branch_is_never_selected_or_mapped(self):
        """#60574: once parent #60540 merged and left its branch alive, the open
        native stack [#60546, #60547] rooted there must not be selected or mapped."""
        dead_base = 'rfc/slack-channel-names-and-scopes'
        rows = [
            row(60546, base=dead_base, headRefName='stack-a'),
            row(60547, base='stack-a', headRefName='stack-b'),
        ]
        self.assertEqual(SWEEP.select(rows, lambda n: 900), [])
        resolved = SWEEP.resolve_target_scope(rows, 60547, lambda n: 900)
        self.assertEqual(resolved['status'], 'unmapped')
        self.assertIn(dead_base, resolved['reason'])
        self.assertIn('no open pull request', resolved['reason'])


if __name__ == '__main__':
    unittest.main()
