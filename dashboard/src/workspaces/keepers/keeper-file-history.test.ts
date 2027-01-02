// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { decodeFileChange, decodeFileHistory } from './keeper-file-history-api'
import { KeeperFilesTab } from './keeper-files-tab'

describe('decoders', () => {
  it('writes the server’s rows as the unified diff the viewer reads', () => {
    expect(decodeFileChange({
      unified: [
        { kind: 'hunk', oldStart: 3, oldCount: 2, newStart: 3, newCount: 3, section: 'def run():' },
        { kind: 'context', oldLine: 3, newLine: 3, text: '' },
        { kind: 'delete', oldLine: 4, newLine: null, text: '-- old' },
        { kind: 'add', oldLine: null, newLine: 4, text: '++ new' },
        { kind: 'add', oldLine: null, newLine: 5, text: '' },
      ],
      has_changes: true,
    })).toEqual({
      kind: 'lines',
      diffText: '@@ -3,2 +3,3 @@ def run():\n \n--- old\n+++ new\n+',
    })
  })

  it('keeps a change without lines apart from no change', () => {
    const whole = (what: unknown) => decodeFileChange({ unified: [], has_changes: true, no_hunk_change: what })
    expect(decodeFileChange({ unified: [], has_changes: false })).toEqual({ kind: 'none' })
    expect(whole({ kind: 'binary' })).toEqual({ kind: 'whole', what: { kind: 'binary' } })
    expect(whole({ kind: 'mode_changed', old_mode: '100644', new_mode: '100755' }))
      .toEqual({ kind: 'whole', what: { kind: 'mode_changed', oldMode: '100644', newMode: '100755' } })
    expect(whole(undefined)).toEqual({ kind: 'whole', what: { kind: 'unnamed' } })
  })

  it('refuses an answer it cannot read', () => {
    expect(() => decodeFileHistory({ ok: true })).toThrow(/commits/)
    expect(() => decodeFileHistory({ ok: true, commits: [{ hash: 'abc1234' }] })).toThrow(/timestamp_ms/)
    expect(decodeFileHistory({ ok: true, commits: [] })).toEqual([])
    for (const ok of [undefined, false, 'true']) {
      expect(() => decodeFileHistory({ ok, commits: [] })).toThrow()
    }
    const first = { hash: 'aaaa', timestamp_ms: 0, author: 'A', subject: '' }
    for (const change of [{ hash: ' ' }, { timestamp_ms: 0.5 }, { timestamp_ms: Number.MAX_SAFE_INTEGER }]) {
      expect(() => decodeFileHistory({ ok: true, commits: [first, { ...first, hash: 'bbbb', ...change }] })).toThrow()
    }
    expect(() => decodeFileChange({ unified: [{ kind: 'moved', text: 'a' }], has_changes: true })).toThrow(/moved/)
    expect(() => decodeFileChange({ unified: [] })).toThrow(/has_changes/)
  })

  it('decodes optional git/diff anchor metadata strictly for uncommitted, since_fork, and commit kinds', () => {
    const base = {
      unified: [
        { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 1 },
        { kind: 'add', oldLine: null, newLine: 1, text: 'x = 2' },
      ],
      has_changes: true,
    }
    expect(decodeFileChange({ ...base, anchor: { kind: 'uncommitted', file_revision: 'abc123' } }))
      .toEqual({ kind: 'lines', diffText: '@@ -1,1 +1,1 @@\n+x = 2', anchor: { kind: 'uncommitted', file_revision: 'abc123' } })
    expect(decodeFileChange({ ...base, anchor: { kind: 'since_fork', base_ref: 'origin/main', file_revision: 'def456' } }))
      .toEqual({ kind: 'lines', diffText: '@@ -1,1 +1,1 @@\n+x = 2', anchor: { kind: 'since_fork', base_ref: 'origin/main', file_revision: 'def456' } })
    expect(decodeFileChange({ ...base, anchor: { kind: 'commit', commit: 'deadbeef' } }))
      .toEqual({ kind: 'lines', diffText: '@@ -1,1 +1,1 @@\n+x = 2', anchor: { kind: 'commit', commit: 'deadbeef' } })

    expect(() => decodeFileChange({ ...base, anchor: { kind: 'branch_head' } })).toThrow(/anchor\.kind/)
    expect(() => decodeFileChange({ ...base, anchor: { kind: 'since_fork', base_ref: '  ' } })).toThrow(/base_ref/)
    expect(() => decodeFileChange({ ...base, anchor: { kind: 'commit', commit: '' } })).toThrow(/commit/)
    expect(() => decodeFileChange({ ...base, anchor: { kind: 'uncommitted', file_revision: 123 } })).toThrow(/file_revision/)
  })
})

describe('a file’s history in the Files tab', () => {
  type Answer = { readonly status: number; readonly body: unknown }
  let originalFetch: typeof globalThis.fetch
  const asked: URL[] = []

  const node = (path: string) =>
    ({ path, label: path, depth: 0, parent: '', hasChildren: false, diff: null, keeperId: null, hueIndex: null })
  const commit = (hash: string, subject: string) =>
    ({ hash, timestamp_ms: 1_767_000_000_000, author: 'keeper', subject })

  function serve(git: (url: URL) => Answer) {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      asked.push(url)
      const answer: Answer = url.pathname === '/api/v1/workspace/children'
        ? { status: 200, body: [node('a.py'), node('b.py')] }
        : url.pathname === '/api/v1/workspace/file'
          ? { status: 200, body: { ok: true, content: 'x = 2\n', revision: 'r1' } }
          : url.pathname === '/api/v1/git/checkouts'
            ? { status: 200, body: { folders: [], complete: true } }
            : git(url)
      return new Response(JSON.stringify(answer.body), {
        status: answer.status,
        headers: { 'content-type': 'application/json' },
      })
    }) as typeof fetch
  }

  async function open(path: string) {
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    await waitFor(() => expect(view.container.querySelector(`[data-path="${path}"]`)).not.toBeNull())
    fireEvent.click(view.container.querySelector(`[data-path="${path}"]`)!)
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
    return view
  }

  const diffs = () => asked.filter((url) => url.pathname === '/api/v1/git/diff')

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
  })

  it('shows what a picked commit changed, and the file again', async () => {
    serve((url) => {
      if (url.pathname === '/api/v1/git/log') {
        return { status: 200, body: { ok: true, commits: [
          commit('bbb2222', 'raise x'),
          { ...commit('aaa1111', 'add x'), timestamp_ms: Date.UTC(2000, 0, 1) },
        ] } }
      }
      if (url.searchParams.get('commit') === null) return { status: 200, body: { unified: [], has_changes: false } }
      return {
        status: 200,
        body: {
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 1 },
            { kind: 'delete', oldLine: 1, newLine: null, text: 'x = 1' },
            { kind: 'add', oldLine: null, newLine: 1, text: 'x = 2' },
          ],
          has_changes: true,
        },
      }
    })
    const view = await open('a.py')
    await waitFor(() => expect(view.getByTestId('files-history-list')).toBeTruthy())
    expect(diffs()).toEqual([])
    const time = view.container.querySelector<HTMLTimeElement>('[data-comparison="aaa1111"] time')
    expect(Date.parse(time!.dateTime)).toBe(Date.UTC(2000, 0, 1))

    fireEvent.click(view.container.querySelector('[data-comparison="bbb2222"]')!)
    const change = await waitFor(() => view.getByTestId('files-change-lines'))
    expect(change.querySelector('[data-kind="del"]')?.textContent).toContain('x = 1')
    expect(change.querySelector('[data-kind="add"]')?.textContent).toContain('x = 2')
    expect(view.queryByTestId('files-code')).toBeNull()
    expect(diffs().map((url) => [url.searchParams.get('path'), url.searchParams.get('commit')]))
      .toEqual([['a.py', 'bbb2222']])

    fireEvent.click(view.container.querySelector('[data-comparison="uncommitted"]')!)
    await waitFor(() => expect(view.getByTestId('files-change-none')).toBeTruthy())
    expect(diffs().at(-1)?.searchParams.has('commit')).toBe(false)

    fireEvent.click(view.getByRole('button', { name: '지금 내용 보기' }))
    expect(view.getByTestId('files-code')).toBeTruthy()
    expect(document.activeElement).toBe(view.getByRole('region', { name: '열린 파일' }))

    fireEvent.click(view.container.querySelector('[data-path="b.py"]')!)
    await waitFor(() => expect(view.getByTestId('files-open-path').textContent).toBe('b.py'))
    await waitFor(() => expect(view.getByTestId('files-code')).toBeTruthy())
  })

  it('goes from a comparison to the line picked in the outline', async () => {
    serve((url) => {
      if (url.pathname === '/api/v1/git/log') {
        return { status: 200, body: { ok: true, commits: [commit('aaa1111', 'add x')] } }
      }
      if (url.pathname === '/api/v1/lsp/question') {
        return {
          status: 200,
          body: { ok: true, data: { question: 'symbols', symbols: [
            { name: 'x', kind: 'variable', kind_code: 13, detail: null, line: 1, character: 1, end_line: 1, children: [] },
          ] } },
        }
      }
      return { status: 200, body: { unified: [], has_changes: false } }
    })
    const view = await open('a.py')
    fireEvent.click(view.getByTestId('files-outline-ask'))
    await waitFor(() => expect(view.getByTestId('code-outline-list')).toBeTruthy())
    await waitFor(() => expect(view.getByTestId('files-history-list')).toBeTruthy())
    fireEvent.click(view.container.querySelector('[data-comparison="aaa1111"]')!)
    await waitFor(() => expect(view.getByTestId('files-change-none')).toBeTruthy())
    fireEvent.click(view.container.querySelector('.kp-outline-row')!)
    await waitFor(() => expect(view.container.querySelector('.rich-code-row.is-marked')?.getAttribute('data-row')).toBe('0'))
  })

  it('tells a file nobody committed from a history that was not read', async () => {
    const refusal = (status: number, code: string): Answer => ({ status, body: { ok: false, code, error: code } })
    const answers: readonly Answer[] = [
      refusal(503, 'workspace_sandbox_not_running'),
      refusal(503, 'workspace_sandbox_not_read'),
      refusal(503, 'workspace_sandbox_without_git'),
      refusal(500, 'workspace_git_failed'),
      refusal(501, 'workspace_keeper_git_not_run'),
    ]
    const said = new Set<string>()
    for (const answer of answers) {
      resourceCache.clearAll()
      serve(() => answer)
      const view = await open('a.py')
      const failed = await waitFor(() => view.getByTestId('files-history-failed'))
      expect(view.queryByTestId('files-history-empty')).toBeNull()
      said.add(failed.querySelector('[role="alert"]')!.textContent!)
      view.unmount()
    }
    expect(said.size).toBe(answers.length)

    resourceCache.clearAll()
    serve(() => ({ status: 200, body: { ok: true, commits: [] } }))
    const view = await open('a.py')
    await waitFor(() => expect(view.getByTestId('files-history-empty')).toBeTruthy())
    expect(diffs()).toEqual([])
  })

  it('reads a failed history again when asked', async () => {
    let running = false
    serve(() => running
      ? { status: 200, body: { ok: true, commits: [commit('aaa1111', 'add x')] } }
      : { status: 503, body: { ok: false, code: 'workspace_sandbox_not_running', error: 'not running' } })
    const view = await open('a.py')
    const failed = await waitFor(() => view.getByTestId('files-history-failed'))
    running = true
    fireEvent.click(failed.querySelector('button')!)
    await waitFor(() => expect(view.container.querySelector('[data-comparison="aaa1111"]')).not.toBeNull())
  })
})
