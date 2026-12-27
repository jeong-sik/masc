#!/usr/bin/env python3
"""Read the native merge scope and freeze identities; never mutate GitHub.

The REST stack order, not branch names, defines downstack membership. Already
merged members remain in the snapshot; closed unmerged prerequisites block it,
and so does an open member above the selected PR: only the top open PR is
merged, taking the whole stack with it.
"""
import json
import os
import re
import subprocess
import sys


class MergedDuringRead(ValueError):
    """The selected main PR landed at the expected head before the scope froze."""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def same_pull(left, right):
    """Compare the identity fields shared by detail, open list and stack rows."""
    def identity(row):
        def ref(side):
            item = row[side]
            return item['ref'], item['sha'], (item.get('repo') or {}).get('id')
        return (row['number'], row['state'], row['draft'], row['user']['id'], row['user']['login'],
                ref('base'), ref('head'))
    return identity(left) == identity(right)


def require_standalone(repo, row, rows, get):
    """A child may still name a stack absent from the parent's list row.

    A base branch only identifies a stack to check. It does not establish
    that the parent belongs to that stack.
    """
    checked = set()
    for child in rows.values():
        stack = child.get('stack')
        if (stack is None or child['base']['ref'] != row['head']['ref'] or
                child['base']['repo']['id'] != row['head']['repo']['id']):
            continue
        number = stack['number']
        require(type(number) is int and number > 0, 'invalid stack number')
        if number in checked:
            continue
        live = get(f'repos/{repo}/stacks/{number}')
        members = [member['number'] for member in live['pull_requests']]
        require(live['number'] == number and live['id'] == stack['id'] and
                child['number'] in members and row['number'] not in members,
                f'inconsistent membership of stack #{number}')
        checked.add(number)


def membership(repo, row, *, get, opened, armed=None):
    """Resolve a live PR against the open list, then the ordered native stack.

    GET /pulls/N omitted stack even for both members of #59839. Only an
    unambiguous matching list row can establish that an open PR is standalone.
    If requested, record reservations as soon as we can associate them
    with this scope, including when a later consistency check fails.
    """
    selected = row['number']
    stack = row.get('stack')
    rows = {}

    def remember(entry):
        if armed is not None and entry.get('auto_merge') is not None:
            armed[entry['number']] = entry

    remember(row)
    if row['state'] == 'open':
        for entry in opened():
            number = entry['number']
            require(number not in rows, f'duplicate #{number} in open pull requests')
            rows[number] = entry
            if number == selected:
                remember(entry)
        found = rows.get(selected, {}).get('stack')
        # Preserve an observed lower reservation even if the top moved
        # between the detail read and this list.
        if found and armed is not None:
            for entry in rows.values():
                peer = entry.get('stack')
                if peer and peer['id'] == found['id'] and peer['number'] == found['number']:
                    remember(entry)
        require(selected in rows and same_pull(row, rows[selected]),
                f'#{selected} missing or changed in open pull requests')
        require(stack is None or stack == found, f'#{selected} stack changed')
        stack = found
    if stack is None:
        require_standalone(repo, row, rows, get)
        return None, None, rows
    number = stack['number']
    require(type(number) is int and number > 0, 'invalid stack number')
    live = get(f'repos/{repo}/stacks/{number}')
    members = [item['number'] for item in live['pull_requests']]
    require(all(type(n) is int and n > 0 for n in members), 'invalid stack member')
    require(len(set(members)) == len(members) and selected in members, 'invalid stack membership')
    require(live['id'] == stack['id'] and live['number'] == number and
            live['base']['ref'] == stack['base']['ref'] and
            len(members) == stack['size'] and members.index(selected) + 1 == stack['position'],
            'stack membership changed or inconsistent')
    if rows:
        for n in members:
            if n in rows:
                remember(rows[n])
        bottom = live['pull_requests'][0]
        if bottom['state'] == 'open' and 'sha' in stack['base']:
            require(bottom['base']['sha'] == stack['base']['sha'] and
                    bottom['base']['ref'] == stack['base']['ref'], 'stack base changed')
        active = {item['number'] for item in live['pull_requests'] if item['state'] == 'open'}
        require(active == {n for n, entry in rows.items()
                           if (entry.get('stack') or {}).get('number') == number},
                f'open membership of stack #{number} changed')
        for position, member in enumerate(live['pull_requests'], 1):
            n = member['number']
            if n in active:
                require(rows[n]['stack'] == dict(stack, position=position) and
                        same_pull(member, rows[n]), f'#{n} changed while reading stack')
        destination = stack['base']['ref']
        if destination != 'main' and not destination.startswith('release/'):
            bottom_repo = bottom['base'].get('repo')
            row_repo = row['base'].get('repo')
            bottom_repo_id = (bottom_repo.get('id') if bottom_repo is not None else
                              row_repo.get('id') if row_repo is not None else None)
            member_set = set(members)
            has_open_parent = any(
                entry['number'] not in member_set
                and entry['head']['ref'] == destination
                and (entry['head'].get('repo') or {}).get('id') == bottom_repo_id
                for entry in rows.values()
            )
            require(
                has_open_parent,
                f"native stack #{number} targets {destination}, which has no open parent "
                f"pull request (it may already be merged or closed); rebase onto main before merging",
            )
    return stack, live, rows


def open_pulls(repo):
    path = f'repos/{repo}/pulls?state=open&per_page=100'
    pages = json.loads(subprocess.check_output(
        [os.environ.get('MASC_REVIEW_GH', 'gh'), 'api', path, '--paginate', '--slurp'], text=True))
    return [row for page in pages for row in page]


def read_scope(repo, selected, expected_head, *, get=None, opened=None, armed=None):
    """The snapshot of the merge scope, and each member's row keyed by number.

    A row holds what a reader of the member's reviews needs: number, user and
    head. Only the selected pull request is read by itself. Every other layer
    comes from the stack listing, which carries the same state, draft, merge
    date, branches, commits and author (compared field by field on stacks
    #51445 and #51256, 2026-11-12). Reading each layer again cost one request
    per layer on every admission, out of the 1,000 an hour that all workflows
    of the repository share.
    """
    if get is None:
        def get(path):
            return json.loads(subprocess.check_output(
                [os.environ.get('MASC_REVIEW_GH', 'gh'), 'api', path, '--jq', '.'], text=True))

    row = get(f'repos/{repo}/pulls/{selected}')
    require(row['number'] == selected, 'wrong pull request')
    require(row['head']['sha'] == expected_head, f'#{selected} head moved')
    if (row['state'] == 'closed' and row['merged'] is True and row['draft'] is False
            and row['base']['ref'] == 'main' and row['base']['repo']['full_name'] == repo
            and isinstance(row.get('merge_commit_sha'), str)
            and re.fullmatch('[0-9a-f]{40}', row['merge_commit_sha'])):
        raise MergedDuringRead(f'#{selected} merged during scope discovery')
    require(row['state'] == 'open' and row['draft'] is False and row['merged'] is False,
            f'#{selected} is not open and ready')
    stack, live, _ = membership(repo, row, get=get, armed=armed,
                                opened=opened or (lambda: open_pulls(repo)))
    return freeze_scope(row, stack, live)


def freeze_scope(row, stack, live):
    """Freeze a validated selection without re-fetching the same stack."""
    selected = row['number']

    def identity(pr, repository, stack):
        value = {key: pr[key] for key in ('state', 'draft')}
        # Freeze review-relevant identity, not volatile repository statistics.
        for side in ('base', 'head'):
            ref = pr[side]
            require(isinstance(ref['ref'], str) and ref['ref'], 'missing branch')
            require(re.fullmatch('[0-9a-f]{40}', ref['sha']) is not None, 'invalid SHA')
            value[side] = {key: ref[key] for key in ('ref', 'sha')}
            value[side]['repo'] = repository(ref.get('repo'))
        value['author_id'] = pr['user']['id']
        value['author'] = pr['user']['login']
        require(bool(value['author']), 'missing author')
        value['stack'] = stack
        return value

    def named(repo_object):
        return (repo_object or {}).get('full_name')

    if stack is None:
        return ({'stack': None, 'members': [selected],
                 'scope': [{'number': selected,
                            'identity': dict(identity(row, named, None), merged=False)}]},
                {selected: row})
    number = stack['number']
    members = [item['number'] for item in live['pull_requests']]
    # A native stack lands whole through its top open PR. Selecting a lower
    # one lands only the layers up to it, main moves, and every layer left
    # above it has to be restacked again.
    above = live['pull_requests'][members.index(selected) + 1:]
    require(all(member['state'] in ('open', 'closed') for member in above), 'unknown member state')
    open_above = [member['number'] for member in above if member['state'] == 'open']
    if open_above:
        raise ValueError(
            f"#{selected} is not the top of native stack #{number}: "
            f"{', '.join(f'#{n}' for n in open_above)} above it are open; "
            f"the stack lands whole through #{open_above[-1]}")

    # The listing names a repository by id, name and url, not by full name.
    # The selected pull request names both of its repositories in full, and a
    # stack member in any other repository is refused.
    full_names = {side['repo']['id']: side['repo']['full_name']
                  for side in (row['base'], row['head']) if side.get('repo')}

    def listed(repo_object):
        if repo_object is None:
            return None
        require(repo_object['id'] in full_names, 'stack member in another repository')
        return full_names[repo_object['id']]

    scope, rows = [], {}
    for position, member in enumerate(live['pull_requests'][:members.index(selected) + 1], 1):
        require(member['state'] in ('open', 'closed'), 'unknown member state')
        merged = member['merged_at'] is not None
        require(type(member['draft']) is bool, 'invalid draft flag')
        require(member['state'] != 'closed' or merged,
                f"#{member['number']} is closed without merging and blocks the selected stack")
        require(member['state'] != 'open' or not merged, 'open member has a merge date')
        value = dict(identity(member, listed, dict(stack, position=position)), merged=merged)
        if member['number'] == selected:
            # The listing and the pull request's own answer must agree on the
            # one layer that is read both ways.
            require(value == dict(identity(row, named, stack), merged=row['merged']),
                    f'#{selected} changed while reading stack')
        scope.append({'number': member['number'], 'identity': value})
        rows[member['number']] = {key: member[key] for key in ('number', 'user', 'head')}
    return {'stack': stack, 'members': members, 'scope': scope}, rows


def snapshot(repo, selected, expected_head, *, get=None, opened=None, armed=None):
    return read_scope(repo, selected, expected_head, get=get, opened=opened, armed=armed)[0]


if __name__ == '__main__':
    try:
        print(json.dumps(snapshot(sys.argv[1], int(sys.argv[2]), sys.argv[3]), sort_keys=True))
    except (ValueError, KeyError, TypeError, IndexError, subprocess.CalledProcessError) as error:
        print(f'REFUSED: cannot establish merge scope: {error}', file=sys.stderr)
        sys.exit(2)
