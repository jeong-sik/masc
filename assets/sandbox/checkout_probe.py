import os, sys, json, subprocess, time, stat
from collections import deque
from concurrent.futures import ThreadPoolExecutor

# The arguments are built by the OCaml side; a malformed one is its
# defect and ends the probe with a traceback the caller reports.
catalog = json.loads(sys.argv[1])
checkout_budget = int(sys.argv[2])
entry_budget = int(sys.argv[3])
target_ref_stale_after_s = int(sys.argv[4])
mode = sys.argv[5]
if mode not in ('inspect', 'layout'):
    raise ValueError('unknown probe mode')
checkout_inspection_sec = float(sys.argv[6])
inspection_workers = int(sys.argv[7])

def canon_url(u):
    if not u: return ''
    u = u.strip().lower()
    if '@' in u and ':' in u and not u.startswith('http'):
        u = u.split('@', 1)[1].replace(':', '/')
    elif '://' in u:
        u = u.split('://', 1)[1]
    if '@' in u:
        u = u.split('@', 1)[1]
    u = u.rstrip('/')
    if u.endswith('.git'): u = u[:-4]
    return u

catalog_by_url = {}
for repo in catalog:
    u = canon_url(repo.get('url'))
    if u: catalog_by_url[u] = repo

def inspect_git(path):
    # Every git call in this checkout shares one deadline. A call past it
    # is a field that was not read; the other checkouts keep their own.
    deadline = time.monotonic() + checkout_inspection_sec

    def run(args):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        try:
            # A name git prints as it is stored need not be UTF-8. It must not
            # end the probe, which reports the other checkouts too.
            return subprocess.run(['git', '-C', path] + list(args), capture_output=True,
                                  encoding='utf-8', errors='replace', timeout=remaining)
        except (subprocess.TimeoutExpired, OSError):
            # No git on the endpoint, or the call ran past the deadline:
            # that field is unavailable, the rest of the row still reports.
            return None

    def git(*args):
        r = run(args)
        return r.stdout.strip() if r is not None and r.returncode == 0 else None

    # git remote get-url exits 2 only for "no such remote", and it needs a
    # repository, so an unusable one (dubious ownership, a broken .git) dies
    # with 128 instead. The host lane reads the same command the same way
    # (Repo_git.get_origin_url). Any outcome but 0 or 2 is a read that did
    # not happen.
    origin = None
    origin_state = 'unavailable'
    r = run(['remote', 'get-url', 'origin'])
    if r is not None:
        if r.returncode == 0 and r.stdout.strip():
            origin = r.stdout.strip()
            origin_state = 'present'
        elif r.returncode == 2:
            origin_state = 'missing'
    branch = git('symbolic-ref', '--short', '-q', 'HEAD') or git('rev-parse', '--abbrev-ref', 'HEAD')
    head = git('rev-parse', 'HEAD')
    status = git('--no-optional-locks', 'status', '--porcelain=v1', '--untracked-files=normal')
    dirty = None
    changed_files = None
    if status is not None:
        lines = [l for l in status.splitlines() if not l.startswith('!!')]
        changed_files = len(lines)
        dirty = changed_files > 0

    upstream_head = None
    ahead = None
    behind = None
    target_ref = None
    target_ref_last_observed_at_unix = None

    default_branch = None
    if origin:
        default_branch = catalog_by_url.get(canon_url(origin), {}).get('default_branch')

    if default_branch:
        target_ref = 'origin/' + default_branch
        upstream_head = git('rev-parse', target_ref)
        if upstream_head:
            counts = git('rev-list', '--left-right', '--count', f'{target_ref}...HEAD')
            if counts:
                parts = counts.split()
                if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                    behind = int(parts[0])
                    ahead = int(parts[1])
            if behind == 0 and ahead == 0:
                reflog = git('reflog', 'show', '-1', '--date=unix', '--format=%gd', target_ref)
                if reflog and '@{' in reflog and reflog.endswith('}'):
                    moved = reflog.rsplit('@{', 1)[1][:-1]
                    if moved.isdigit():
                        target_ref_last_observed_at_unix = int(moved)
                if target_ref_last_observed_at_unix is None or \
                   time.time() - target_ref_last_observed_at_unix > target_ref_stale_after_s:
                    common = git('rev-parse', '--path-format=absolute', '--git-common-dir')
                    if common:
                        common = os.path.realpath(common)
                        receipt_path = os.path.join(common, 'masc-target-ref-observation.json')
                        try:
                            with open(receipt_path, encoding='utf-8') as source:
                                receipt = json.load(source)
                            observed = receipt.get('observed_at_unix')
                            if receipt.get('common_dir') == common and \
                               receipt.get('target_ref') == target_ref and \
                               receipt.get('oid') == upstream_head and \
                               canon_url(receipt.get('origin_url')) == canon_url(origin) and \
                               type(observed) is int and observed > 0:
                                target_ref_last_observed_at_unix = max(
                                    target_ref_last_observed_at_unix or 0, observed)
                        except (OSError, ValueError, AttributeError):
                            pass

    return {
        'origin': origin,
        'origin_state': origin_state,
        'branch': branch,
        'head': head,
        'dirty': dirty,
        'changed_files': changed_files,
        'target_ref': target_ref,
        'upstream_head': upstream_head,
        'target_ref_last_observed_at_unix': target_ref_last_observed_at_unix,
        'ahead': ahead,
        'behind': behind
    }

root = '.'
checkouts = []
paths = {}
queue = deque([''])
scanned = 0
limit = None
unreadable = None
root_entries = sorted(os.listdir(root)) if mode == "layout" else None

def git_link_at(path):
    try:
        kind = os.lstat(os.path.join(path, '.git')).st_mode
    except OSError:
        # Not there, or in a folder that cannot be searched: listing that
        # folder says which.
        return None
    if stat.S_ISDIR(kind): return 'directory'
    if stat.S_ISREG(kind): return 'pointer_file'
    return None

def repository_dir(path):
    """Where the repository of a checkout is: the same for a clone and its
    worktrees, which name it in [.git] and [commondir]. Read without git."""
    own = os.path.join(path, '.git')
    try:
        found = own
        if os.path.isfile(own):
            with open(own, errors='surrogateescape') as f:
                label, _, pointed = f.read(8192).rstrip('\r\n').partition(': ')
            if label != 'gitdir':
                raise ValueError('not a pointer to a Git directory')
            found = os.path.join(path, pointed)
        common = os.path.join(found, 'commondir')
        if os.path.isfile(common):
            with open(common, errors='surrogateescape') as f:
                found = os.path.join(found, f.read(8192).rstrip('\r\n'))
        return os.path.realpath(found)
    except (OSError, ValueError):
        # Unreadable, or no path: then it shares a repository with no other.
        return os.path.realpath(own)

def lone_head(repository):
    """The HEAD file of a repository that has no worktree but its own, or None
    where git has to be asked."""
    own = os.path.join(repository, 'HEAD')
    try:
        if os.path.lexists(os.path.join(repository, 'worktrees')):
            return None
        # Without these two git finds no repository there.
        if not all(os.path.isdir(os.path.join(repository, part)) for part in ('objects', 'refs')):
            return None
        # A link names a branch by where it leads, and a pipe never ends.
        if not stat.S_ISREG(os.lstat(own).st_mode):
            return None
        with open(own, encoding='utf-8') as f:
            head, _, more = f.read(8192).partition('\n')
        return head if not more else None
    except (OSError, ValueError):
        return None

def record_checkout(path, rel, git_link):
    checkouts.append({
        'relative_path': rel or '.',
        'name': os.path.basename(os.path.abspath(path)),
        'git_link': git_link
    })
    paths[rel or '.'] = path

root_git_link = git_link_at(root)
if root_git_link:
    record_checkout(root, '', root_git_link)
else:
    # Past either budget by one, as the host walk is: the extra find is
    # what says the budget was exhausted rather than exactly met.
    while queue and len(checkouts) <= checkout_budget and scanned <= entry_budget:
        rel = queue.popleft()
        full = os.path.join(root, rel) if rel else root
        try:
            entries = root_entries if not rel and root_entries is not None else sorted(os.listdir(full))
        except OSError as error:
            if unreadable is None:
                unreadable = {'kind': 'directory_unreadable',
                              'relative_path': rel, 'detail': str(error)}
            continue
        scanned += len(entries)
        if scanned > entry_budget:
            break
        for e in entries:
            if e in ('.', '..'): continue
            c_full = os.path.join(full, e)
            # lstat never follows directory or .git symlinks out of the tree.
            try:
                kind = os.lstat(c_full).st_mode
            except OSError:
                # Gone since the listing: the Keeper works in this tree.
                continue
            if stat.S_ISDIR(kind):
                c_rel = os.path.join(rel, e) if rel else e
                git_link = git_link_at(c_full)
                if git_link:
                    record_checkout(c_full, c_rel, git_link)
                    if len(checkouts) > checkout_budget:
                        break
                    continue
                # A .git that is a link is not a checkout, and still ends the
                # walk there, as in the host walk: the files of such a
                # worktree alone can use up the entry budget.
                if os.path.islink(os.path.join(c_full, '.git')):
                    continue
                queue.append(c_rel)

if len(checkouts) > checkout_budget:
    limit = {'kind': 'checkout_budget_exhausted', 'budget': checkout_budget}
elif scanned > entry_budget:
    limit = {'kind': 'entry_budget_exhausted', 'scanned': scanned, 'budget': entry_budget}
elif unreadable is not None:
    limit = unreadable

checkouts.sort(key=lambda c: c['relative_path'])
checkouts = checkouts[:checkout_budget]

# Git runs after the walk, only in the checkouts that are reported (the one
# found past the budget is never inspected), and in a few checkouts at a
# time. Each checkout's reads depend on nothing outside it, so the rows are
# the ones a one-at-a-time pass would print, in the same order.
if mode == 'inspect' and checkouts:
    with ThreadPoolExecutor(max_workers=inspection_workers) as pool:
        inspections = pool.map(inspect_git, [paths[c['relative_path']] for c in checkouts])
        for row, info in zip(checkouts, inspections):
            row.update(info)

if mode == 'layout':
    repositories = {}
    for row in checkouts:
        found = repository_dir(paths[row['relative_path']])
        row['repository'] = repositories.setdefault(found, len(repositories))
        row['lone_head'] = lone_head(found)

result = {
    'checkouts': checkouts,
    'scanned': scanned,
    'limit': limit
}
if mode == "layout":
    result["entries"] = root_entries
print(json.dumps(result))
