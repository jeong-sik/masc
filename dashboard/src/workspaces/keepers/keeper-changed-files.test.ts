// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { decodeFolderChanges, decodeWorkFolders } from './keeper-changed-files-api'
import { newFileChange } from './keeper-file-history-api'
import { KeeperFilesTab } from './keeper-files-tab'

const none = { files: [], total: 0, withheld: 0 }

describe('decoders', () => {
  it('refuse an answer they cannot read', () => {
    const folder = { path: 'repo', state: 'branch', branch: 'main', worked_at_ms: null }
    expect(() => decodeWorkFolders({ folders: [{ ...folder, state: 'bare' }], complete: true })).toThrow(/bare/)
    expect(() => decodeWorkFolders({ folders: [{ ...folder, branch: null }], complete: true })).toThrow(/branch/)
    expect(() => decodeWorkFolders({ folders: [{ ...folder, worked_at_ms: undefined }], complete: true })).toThrow(/worked_at_ms/)
    expect(() => decodeWorkFolders({ folders: [folder] })).toThrow(/complete/)
    expect(() => decodeWorkFolders({ folders: [folder, folder], complete: true })).toThrow()
    expect(() => decodeWorkFolders({ folders: [{ ...folder, state: 'detached' }], complete: true })).toThrow()
    expect(() => decodeWorkFolders({ folders: [{ ...folder, branch: '  ' }], complete: true })).toThrow()
    const changed = (change: string) => ({ files: [{ path: 'repo/a', change }], total: 1, withheld: 0 })
    const since = (changes: unknown) =>
      ({ kind: 'since_fork', default_branch: 'origin/main', fork: 'f0f0', changes })
    expect(() => decodeFolderChanges({ root: 'repo', uncommitted: changed('renamed'), committed: { kind: 'since_unknown' } }, 'repo'))
      .toThrow(/renamed/)
    // A commit holds no file git does not track.
    expect(() => decodeFolderChanges({ root: 'repo', uncommitted: none, committed: since(changed('new')) }, 'repo')).toThrow(/new/)
    expect(() => decodeFolderChanges({ root: 'repo', uncommitted: none, committed: { kind: 'later' } }, 'repo')).toThrow(/later/)
    const file = { path: 'repo/a', change: 'modified' }
    for (const broken of [
      { ...none, total: 0.5 },
      { ...none, withheld: -1 },
      { ...none, files: [file] },
      { ...none, files: [file, file], total: 2 },
      { ...none, files: [{ ...file, path: 'repo/../other/a' }], total: 1 },
      { ...none, files: [{ ...file, path: 'repo-2/a' }], total: 1 },
    ]) {
      expect(() => decodeFolderChanges({ root: 'repo', uncommitted: none, committed: since(broken) }, 'repo')).toThrow()
    }
  })
})

describe('a new file as a change', () => {
  it('adds every line, and says where the last one does not end', () => {
    expect(newFileChange('a\n\nb\n')).toEqual({ kind: 'lines', diffText: '@@ -0,0 +1,3 @@\n+a\n+\n+b' })
    expect(newFileChange('a')).toEqual({
      kind: 'lines', diffText: '@@ -0,0 +1,1 @@\n+a\n\\ No newline at end of file',
    })
    expect(newFileChange('')).toEqual({ kind: 'whole', what: { kind: 'file_added' } })
  })
})

describe('the changed files in the Files tab', () => {
  type Answer = { readonly status: number; readonly body: unknown }
  let originalFetch: typeof globalThis.fetch
  const asked: URL[] = []

  const folder = (path: string, branch: string | null, worked_at_ms: number | null = null) =>
    ({ path, state: branch === null ? 'detached' : 'branch', branch, worked_at_ms })
  const folders = (...listed: readonly ReturnType<typeof folder>[]): Answer =>
    ({ status: 200, body: { folders: listed, complete: true } })
  const modified = {
    unified: [
      { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 1 },
      { kind: 'delete', oldLine: 1, newLine: null, text: 'before' },
      { kind: 'add', oldLine: null, newLine: 1, text: 'after' },
    ],
    has_changes: true,
  }

  /** `routes` answers by path; anything it leaves out is a 404. */
  function serve(routes: Readonly<Record<string, (url: URL) => Answer>>) {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      asked.push(url)
      const answer: Answer = routes[url.pathname]?.(url) ?? { status: 404, body: { ok: false, error: 'not found' } }
      return new Response(JSON.stringify(answer.body), {
        status: answer.status,
        headers: { 'content-type': 'application/json' },
      })
    }) as typeof fetch
  }

  const askedOf = (path: string) => asked.filter((url) => url.pathname === path)
  const row = (view: ReturnType<typeof render>, path: string, comparison: string) =>
    view.container.querySelector(`[data-changed-path="${path}"][data-comparison-kind="${comparison}"]`)

  beforeEach(() => {
    originalFetch = globalThis.fetch
    asked.length = 0
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('opens a changed file on what changed, against the side its list is about', async () => {
    serve({
      '/api/v1/git/checkouts': () => folders(folder('repo', 'work')),
      '/api/v1/git/changes': () => ({
        status: 200,
        body: {
          root: 'repo',
          uncommitted: {
            files: [
              { path: 'repo/a.py', change: 'modified' },
              { path: 'repo/new.py', change: 'new' },
              { path: 'repo/gone/b.py', change: 'deleted' },
              { path: 'repo/inner', change: 'repository' },
            ],
            total: 4,
            withheld: 0,
          },
          committed: {
            kind: 'since_fork', default_branch: 'origin/main', fork: 'f0f0f0f',
            changes: { files: [{ path: 'repo/a.py', change: 'modified' }], total: 1, withheld: 0 },
          },
        },
      }),
      '/api/v1/git/diff': () => ({ status: 200, body: modified }),
      '/api/v1/git/log': () => ({
        status: 200,
        body: { ok: true, commits: [{ hash: 'aaa1111', timestamp_ms: 1_767_000_000_000, author: 'keeper', subject: 'add b' }] },
      }),
      '/api/v1/workspace/file': (url) => url.searchParams.get('path') === 'repo/gone/b.py'
        ? { status: 404, body: { ok: false, error: 'gone' } }
        : { status: 200, body: { ok: true, content: 'first\nsecond\n', revision: 'r1' } },
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
    // Git does not look into another repository, so there is nothing to open.
    expect(view.container.querySelector('[data-changed-path="repo/inner"]')).toBeNull()
    expect(view.getByTestId('files-uncommitted').textContent).toContain('inner')

    fireEvent.click(row(view, 'repo/a.py', 'uncommitted')!)
    await waitFor(() => expect(view.getByTestId('files-change-lines').textContent).toContain('after'))
    expect(row(view, 'repo/a.py', 'uncommitted')!.getAttribute('aria-pressed')).toBe('true')
    expect(row(view, 'repo/a.py', 'since_fork')!.getAttribute('aria-pressed')).toBe('false')

    fireEvent.click(row(view, 'repo/a.py', 'since_fork')!)
    await waitFor(() => expect(askedOf('/api/v1/git/diff').map((url) => url.searchParams.get('base_ref')))
      .toEqual([null, 'f0f0f0f']))

    fireEvent.click(row(view, 'repo/new.py', 'new_file')!)
    await waitFor(() => {
      const added = view.getByTestId('files-change-lines').querySelectorAll('[data-kind="add"]')
      expect(added).toHaveLength(2)
    })
    expect(askedOf('/api/v1/git/diff').some((url) => url.searchParams.get('path') === 'repo/new.py')).toBe(false)

    // The file is gone; what it held and who last committed it are not.
    fireEvent.click(row(view, 'repo/gone/b.py', 'uncommitted')!)
    await waitFor(() => expect(view.getByTestId('files-open-path').textContent).toBe('repo/gone/b.py'))
    await waitFor(() => expect(view.getByTestId('files-change-lines').textContent).toContain('before'))
    await waitFor(() => expect(view.container.querySelector('[data-comparison="aaa1111"]')).not.toBeNull())
  })

  // A busy sandbox can take seconds; the reader may be elsewhere by then.
  it('moves the page to the heading of a picked file at once, and not again when what changed arrives', async () => {
    const moves: { to: string; hasRoom: boolean }[] = []
    vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(function (this: Element) {
      moves.push({
        to: this.getAttribute('aria-label') ?? this.querySelector('[data-testid="files-open-path"]')?.textContent ?? '',
        hasRoom: this.closest('[data-reading-change="true"]') !== null,
      })
    })
    // The pane alone would show its end to somebody who comes from below it.
    const once = [{ to: '열린 파일', hasRoom: true }, { to: 'repo/a.py', hasRoom: true }]
    serve({
      '/api/v1/git/checkouts': () => folders(folder('repo', 'work')),
      '/api/v1/git/changes': () => ({
        status: 200,
        body: {
          root: 'repo',
          uncommitted: { files: [{ path: 'repo/a.py', change: 'modified' }], total: 1, withheld: 0 },
          committed: { kind: 'since_unknown' },
        },
      }),
      '/api/v1/git/diff': () => ({ status: 200, body: modified }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
    fireEvent.click(row(view, 'repo/a.py', 'uncommitted')!)
    expect(moves).toEqual(once)
    await waitFor(() => expect(view.getByTestId('files-change-lines').textContent).toContain('after'))
    expect(view.getByRole('region', { name: '열린 파일' }).hasAttribute('data-reading-change')).toBe(false)
    expect(moves).toEqual(once)
  })

  it('reads the changes of a folder when it is opened, where there are several', async () => {
    serve({
      '/api/v1/git/checkouts': () => folders(folder('repo', 'main'), folder('repo/.worktrees/x', 'feat/x')),
      '/api/v1/git/changes': (url) => ({
        status: 200,
        body: {
          root: url.searchParams.get('path'),
          uncommitted: { files: [{ path: 'repo/.worktrees/x/c.py', change: 'added' }], total: 1, withheld: 0 },
          committed: { kind: 'since_unknown' },
        },
      }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-folder="repo/.worktrees/x"]')).not.toBeNull())
    expect(askedOf('/api/v1/git/changes')).toEqual([])
    fireEvent.click(view.container.querySelector('[data-folder="repo/.worktrees/x"]')!)
    await waitFor(() => expect(row(view, 'repo/.worktrees/x/c.py', 'uncommitted')).not.toBeNull())
    expect(askedOf('/api/v1/git/changes').map((url) => url.searchParams.get('path'))).toEqual(['repo/.worktrees/x'])
    // Which files were committed is not known, which is not that none were.
    expect(view.getByTestId('files-committed-unknown')).toBeTruthy()
    expect(view.queryByTestId('files-committed')).toBeNull()
  })

  // Work that was committed and cannot be told apart is not no work.
  it('does not say that nothing was committed in a shallow checkout', async () => {
    serve({
      '/api/v1/git/checkouts': () => folders(folder('repo', 'work')),
      '/api/v1/git/changes': () => ({
        status: 200,
        body: {
          root: 'repo',
          uncommitted: { files: [{ path: 'repo/a.py', change: 'modified' }], total: 1, withheld: 0 },
          committed: { kind: 'fork_not_fetched', default_branch: 'origin/main' },
        },
      }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
    expect(view.getByTestId('files-committed-unknown').textContent).toContain('origin/main')
    expect(view.queryByTestId('files-committed')).toBeNull()
  })

  it('protects an open folder from a different checkout and retries that same folder', async () => {
    let root = 'repo-other'
    serve({
      '/api/v1/git/checkouts': () => folders(folder('repo', 'main')),
      '/api/v1/git/changes': () => ({ status: 200, body: {
        root, uncommitted: { files: [{ path: `${root}/a.py`, change: 'modified' }], total: 1, withheld: 4 },
        committed: { kind: 'since_unknown' },
      } }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const failure = await view.findByTestId('files-changes-failed')
    expect(row(view, 'repo-other/a.py', 'uncommitted')).toBeNull()
    expect(askedOf('/api/v1/git/diff')).toEqual([])
    root = 'repo'
    fireEvent.click(failure.querySelector('button')!)
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
    expect(askedOf('/api/v1/git/changes').map(url => url.searchParams.get('path'))).toEqual(['repo', 'repo'])
  })

  it.each([503, 422])('retires a closed checkout even with HTTP %i before removal and return', async status => {
    let listed = [folder('repo', 'main')]
    let path = 'repo/before.ts'
    let failure = false
    serve({
      '/api/v1/git/checkouts': () => failure
        ? { status, body: { ok: false, error: 'Cannot list checkouts' } }
        : folders(...listed),
      '/api/v1/git/changes': () => ({ status: 200, body: {
        root: 'repo', uncommitted: { files: [{ path, change: 'modified' }], total: 1, withheld: 0 },
        committed: { kind: 'since_unknown' },
      } }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const toggle = () => fireEvent.click(view.container.querySelector('[data-folder="repo"]')!)
    const refresh = () => fireEvent.click(view.getByRole('button', { name: '새로 읽기' }))
    await waitFor(() => expect(row(view, path, 'uncommitted')).not.toBeNull())
    toggle()
    listed = [folder('repo', 'next')]
    path = 'repo/after.ts'
    refresh()
    await view.findByText('next')
    toggle()
    await waitFor(() => expect(row(view, path, 'uncommitted')).not.toBeNull())
    expect(row(view, 'repo/before.ts', 'uncommitted')).toBeNull()
    toggle()
    failure = true
    refresh()
    await view.findByTestId('files-folders-failed')
    failure = false
    listed = []
    refresh()
    await view.findByTestId('files-folders-empty')
    listed = [folder('repo', 'next')]
    path = 'repo/returned.ts'
    refresh()
    await view.findByText('next')
    const beforeReturn = askedOf('/api/v1/git/changes').length
    toggle()
    await waitFor(() => expect(row(view, path, 'uncommitted')).not.toBeNull())
    expect(row(view, 'repo/after.ts', 'uncommitted')).toBeNull()
    expect(askedOf('/api/v1/git/changes')).toHaveLength(beforeReturn + 1)
  })

  it('does not claim a complete empty result when a scan stopped before finding anything', async () => {
    serve({ '/api/v1/git/checkouts': () => ({ status: 200, body: { folders: [], complete: false } }) })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await view.findByTestId('files-folders-cut')
    expect(view.queryByTestId('files-folders-empty')).toBeNull()
    expect(askedOf('/api/v1/git/changes')).toEqual([])
  })

  it('keeps the folder being read open when another one appears', async () => {
    let listed = [folder('repo', 'main')]
    serve({
      '/api/v1/git/checkouts': () => folders(...listed),
      '/api/v1/git/changes': () => ({
        status: 200,
        body: {
          root: 'repo',
          uncommitted: { files: [{ path: 'repo/a.py', change: 'modified' }], total: 1, withheld: 0 },
          committed: { kind: 'since_unknown' },
        },
      }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
    listed = [folder('repo', 'main'), folder('repo/.worktrees/x', 'feat/x')]
    fireEvent.click(view.getByRole('button', { name: '새로 읽기' }))
    const added = await waitFor(() => {
      const found = view.container.querySelector('[data-folder="repo/.worktrees/x"]')
      expect(found).not.toBeNull()
      return found!
    })
    expect(added.getAttribute('aria-expanded')).toBe('false')
    await waitFor(() => expect(row(view, 'repo/a.py', 'uncommitted')).not.toBeNull())
  })

  it('puts the checkouts in dot folders behind one row, and opens the one folder it works in', async () => {
    serve({
      '/api/v1/git/checkouts': () => folders(
        folder('.opam/5.5/.opam-switch/sources/kirin', 'master'),
        folder('.tmp/tmp.A', null),
        folder('work/repo', 'feat/x'),
      ),
      '/api/v1/git/changes': (url) => ({
        status: 200,
        body: { root: url.searchParams.get('path'), uncommitted: none, committed: { kind: 'since_unknown' } },
      }),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const listed = () => [...view.container.querySelectorAll('[data-folder]')].map((node) => node.getAttribute('data-folder'))
    await waitFor(() => expect(askedOf('/api/v1/git/changes').map((url) => url.searchParams.get('path'))).toEqual(['work/repo']))
    expect(listed()).toEqual(['work/repo'])

    fireEvent.click(view.getByTestId('files-dot-folders'))
    expect(listed()).toEqual(['work/repo', '.opam/5.5/.opam-switch/sources/kirin', '.tmp/tmp.A'])
    fireEvent.click(view.container.querySelector('[data-folder=".tmp/tmp.A"]')!)
    await waitFor(() => expect(askedOf('/api/v1/git/changes').map((url) => url.searchParams.get('path')))
      .toEqual(['work/repo', '.tmp/tmp.A']))
  })

  it('starts with the place worked in last, and says when where that is known', async () => {
    const latest = Date.UTC(2026, 11, 31, 9)
    serve({
      '/api/v1/git/checkouts': () => folders(
        folder('repo/.worktrees/new', 'feat/new', latest),
        folder('beside', null, latest - 60_000),
        folder('repo/.worktrees/old', 'feat/old', latest - 120_000),
        folder('another', 'main'),
      ),
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-folder="another"]')).not.toBeNull())
    expect([...view.container.querySelectorAll('[data-folder]')].map((node) =>
      [node.getAttribute('data-folder'), node.querySelector('time')?.getAttribute('datetime') ?? null])).toEqual([
      ['repo/.worktrees/new', new Date(latest).toISOString()],
      ['repo/.worktrees/old', new Date(latest - 120_000).toISOString()],
      ['beside', new Date(latest - 60_000).toISOString()],
      ['another', null],
    ])
  })

  it('shows the worktrees a checkout at the root keeps in a dot folder', async () => {
    serve({ '/api/v1/git/checkouts': () => folders(folder('', 'main'), folder('.worktrees/x', 'feat/x')) })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector('[data-folder=".worktrees/x"]')).not.toBeNull())
    expect(view.queryByTestId('files-dot-folders')).toBeNull()
  })

  it('leaves the file tree alone when the folders cannot be read, and reads them again when asked', async () => {
    let running = false
    serve({
      '/api/v1/workspace/children': () => ({
        status: 200,
        body: [{ path: 'a.py', label: 'a.py', depth: 0, parent: '', hasChildren: false, diff: null, keeperId: null, hueIndex: null }],
      }),
      '/api/v1/git/checkouts': () => running
        ? folders()
        : { status: 503, body: { ok: false, code: 'workspace_sandbox_not_running', error: 'not running' } },
    })
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.getByTestId('files-folders-failed')).toBeTruthy())
    expect(view.queryByTestId('files-folders-empty')).toBeNull()
    await waitFor(() => expect(view.container.querySelector('[data-path="a.py"]')).not.toBeNull())
    running = true
    fireEvent.click(view.getByRole('button', { name: '새로 읽기' }))
    await waitFor(() => expect(view.getByTestId('files-folders-empty')).toBeTruthy())
  })
})
