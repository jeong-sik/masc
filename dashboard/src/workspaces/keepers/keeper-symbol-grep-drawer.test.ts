// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { workFoldersKey, type WorkFolders } from './keeper-changed-files-api'
import {
  KeeperSymbolGrepDrawer,
  decodeSymbolLookupData,
  decodeWorkspaceSearchData,
} from './keeper-symbol-grep-drawer'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('KeeperSymbolGrepDrawer', () => {
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('strictly decodes symbol-lookup and workspace-search payloads and rejects malformed shapes', () => {
    expect(decodeSymbolLookupData({
      symbol: 'run_turn',
      path: 'lib',
      definitions: [{ path: 'lib/run.ml', line: 12, declaration: 'let run_turn () =', comment: 'main entry' }],
      other_places: [{ path: 'lib/main.ml', lines: [4, 20] }],
      truncated: false,
      definitions_complete: true,
      notes: ['partial note'],
    })).toEqual({
      symbol: 'run_turn',
      path: 'lib',
      definitions: [{ path: 'lib/run.ml', line: 12, declaration: 'let run_turn () =', comment: 'main entry' }],
      other_places: [{ path: 'lib/main.ml', lines: [4, 20] }],
      truncated: false,
      definitions_complete: true,
      notes: ['partial note'],
    })
    expect(() => decodeSymbolLookupData({ symbol: 'x', path: null, definitions: [{ path: 'a.ml', line: 0, declaration: null, comment: null }], other_places: [], truncated: false, definitions_complete: true, notes: [] })).toThrow(/line/)

    expect(decodeWorkspaceSearchData({
      root: 'repo',
      query: 'guard',
      ignore_case: true,
      matches: [{ path: 'repo/a.ts', line: 7, text: 'export const guard = 1' }],
      truncated: false,
    })).toEqual({
      root: 'repo',
      query: 'guard',
      ignore_case: true,
      matches: [{ path: 'repo/a.ts', line: 7, text: 'export const guard = 1' }],
      truncated: false,
    })
    expect(() => decodeWorkspaceSearchData({ root: 'repo', query: 'x', ignore_case: 'yes', matches: [], truncated: false })).toThrow(/ignore_case/)
  })

  it('queries /api/v1/lsp/symbol-lookup for Admin, renders truncation/incomplete/notes, and opens path:line hits', async () => {
    const requested: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      return jsonResponse({
        ok: true,
        data: {
          symbol: 'guard_check',
          path: 'repo/lib',
          definitions: [
            { path: 'repo/lib/guard.ml', line: 18, declaration: 'let guard_check x =', comment: 'checks invariant' },
          ],
          other_places: [
            { path: 'repo/lib/server.ml', lines: [44, 91] },
          ],
          truncated: true,
          definitions_complete: false,
          notes: ['ctags skipped generated files'],
        },
      })
    }) as typeof fetch

    const onOpenLocation = vi.fn()
    const view = render(html`
      <${KeeperSymbolGrepDrawer}
        keeperName="ocaml-dev"
        currentPath="repo/lib/main.ml"
        onOpenLocation=${onOpenLocation}
        onClose=${vi.fn()}
      />
    `)

    // Zero auto-fetch on open
    expect(requested).toEqual([])

    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'guard_check' } })
    fireEvent.change(view.getByTestId('symgrep-scope-input'), { target: { value: 'repo/lib' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))

    await waitFor(() => expect(view.getByTestId('symgrep-symbol-results')).toBeTruthy())
    expect(requested).toEqual([
      '/api/v1/lsp/symbol-lookup?keeper=ocaml-dev&symbol=guard_check&path=repo%2Flib',
    ])
    // When definitions_complete is false, show incomplete warning without redundant cap-truncation copy
    expect(view.getByTestId('symgrep-defs-incomplete')).toBeTruthy()
    expect(view.queryByTestId('symgrep-truncated')).toBeNull()
    expect(view.getByTestId('symgrep-notes').textContent).toContain('ctags skipped generated files')

    fireEvent.click(view.getByTestId('symbol-def-item'))
    expect(onOpenLocation).toHaveBeenCalledWith('repo/lib/guard.ml', 18)

    const refButtons = view.getAllByTestId('symbol-ref-line')
    expect(refButtons.map((b) => b.textContent)).toEqual([':44', ':91'])
    fireEvent.click(refButtons[1]!)
    expect(onOpenLocation).toHaveBeenCalledWith('repo/lib/server.ml', 91)
  })

  it('blocks symbol-lookup honestly for non-admin sessions with 0 fetches while allowing grep search', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'owner-1' })
    await resourceCache.fetch<WorkFolders>(
      workFoldersKey('personal-bot'),
      async () => ok({ folders: [{ path: 'repo', head: { kind: 'branch', name: 'main' }, workedAtMs: null }], complete: true }),
      { ttlMs: 60_000, reason: 'manual' },
    )

    const requested: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      return jsonResponse({
        root: 'repo',
        query: 'needle',
        ignore_case: true,
        matches: [{ path: 'repo/src/app.ts', line: 23, text: 'const NEEDLE = true' }],
        truncated: false,
      })
    }) as typeof fetch

    const onOpenLocation = vi.fn()
    const view = render(html`
      <${KeeperSymbolGrepDrawer}
        keeperName="personal-bot"
        onOpenLocation=${onOpenLocation}
        onClose=${vi.fn()}
      />
    `)

    // Non-admin defaults to grep mode
    expect(view.getByTestId('keeper-symbol-grep-drawer').getAttribute('data-mode')).toBe('grep')

    // Switching to Symbol tab shows honest operator-only notice without fetching
    fireEvent.click(view.getByTestId('symgrep-mode-symbol'))
    expect(view.getByTestId('symbol-lookup-admin-only')).toBeTruthy()
    expect(requested).toEqual([])

    // Switch back to Grep and verify 1-byte validation + ignore_case + click-to-open
    fireEvent.click(view.getByTestId('symgrep-mode-grep'))
    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'a' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    expect(view.getByTestId('symgrep-validation-error')).toBeTruthy()
    expect(requested).toEqual([])

    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'needle' } })
    fireEvent.click(view.getByTestId('symgrep-ignore-case'))
    fireEvent.submit(view.getByTestId('symgrep-form'))

    await waitFor(() => expect(view.getByTestId('symgrep-grep-results')).toBeTruthy())
    expect(requested).toEqual([
      '/api/v1/workspace/search?keeper=personal-bot&path=repo&q=needle&ignore_case=1',
    ])
    fireEvent.click(view.getByTestId('grep-match-item'))
    expect(onOpenLocation).toHaveBeenCalledWith('repo/src/app.ts', 23)
  })

  it('surfaces honest errors for 503 workspace_sandbox_not_running, 403, 404, 409, and 502 without showing empty results', async () => {
    const cases: readonly { readonly status: number; readonly body: unknown; readonly expectedCode?: string }[] = [
      { status: 503, body: { ok: false, code: 'workspace_sandbox_not_running', error: 'stopped' }, expectedCode: 'workspace_sandbox_not_running' },
      { status: 403, body: { ok: false, code: 'forbidden', error: 'admin only' } },
      { status: 404, body: { ok: false, code: 'workspace_file_unavailable', error: 'missing' } },
      { status: 409, body: { ok: false, code: 'workspace_file_changed', error: 'changed' } },
      { status: 502, body: { ok: false, error: 'rg failed' } },
    ]
    const seenMessages = new Set<string>()

    for (const c of cases) {
      authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = new URL(String(input), 'http://localhost')
        if (url.pathname === '/api/v1/lsp/symbol-lookup') {
          return jsonResponse(c.body, c.status)
        }
        return jsonResponse({ authenticated: true, role: 'admin', account_id: 'admin-1', workspace_id: 'ws-default' }, 200)
      }) as typeof fetch
      const view = render(html`
        <${KeeperSymbolGrepDrawer}
          keeperName="ocaml-dev"
          onOpenLocation=${vi.fn()}
          onClose=${vi.fn()}
        />
      `)
      fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'target_fn' } })
      fireEvent.submit(view.getByTestId('symgrep-form'))

      const errEl = await waitFor(() => view.getByTestId('symgrep-error'))
      expect(view.queryByTestId('symgrep-empty')).toBeNull()
      if (c.expectedCode) {
        expect(errEl.getAttribute('data-error-code')).toBe(c.expectedCode)
      }
      seenMessages.add(errEl.textContent ?? '')
      view.unmount()
    }
    expect(seenMessages.size).toBe(cases.length)
  })

  it('distinguishes result-cap truncation with hits vs 0 hits, and scrolls into view + focuses query input on open', async () => {
    const scrollIntoView = vi.fn()
    const origScroll = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = scrollIntoView

    let responsePayload: unknown = {
      symbol: 'capped_sym',
      path: null,
      definitions: [{ path: 'lib/a.ml', line: 10, declaration: 'let capped_sym = 1', comment: null }],
      other_places: [],
      truncated: true,
      definitions_complete: true,
      notes: [],
    }
    globalThis.fetch = vi.fn(async () => jsonResponse({ ok: true, data: responsePayload })) as typeof fetch

    try {
      const view = render(html`
        <${KeeperSymbolGrepDrawer}
          keeperName="ocaml-dev"
          onOpenLocation=${vi.fn()}
          onClose=${vi.fn()}
        />
      `)
      const input = view.getByTestId('symgrep-query-input')
      expect(scrollIntoView).toHaveBeenCalledWith({ block: 'nearest' })
      expect(document.activeElement).toBe(input)

      // 1. Cap truncation with hits
      fireEvent.change(input, { target: { value: 'capped_sym' } })
      fireEvent.submit(view.getByTestId('symgrep-form'))
      await waitFor(() => expect(view.getByTestId('symgrep-truncated').textContent).toContain('일부만 표시됩니다'))
      expect(view.queryByTestId('symgrep-defs-incomplete')).toBeNull()

      // 2. Cap truncation with 0 visible hits must NOT say "일부만 표시됩니다" alongside "찾지 못했습니다"
      responsePayload = {
        symbol: 'filtered_sym',
        path: null,
        definitions: [],
        other_places: [],
        truncated: true,
        definitions_complete: true,
        notes: [],
      }
      fireEvent.change(input, { target: { value: 'filtered_sym' } })
      fireEvent.submit(view.getByTestId('symgrep-form'))
      await waitFor(() => expect(view.getByTestId('symgrep-empty').textContent).toContain('확인된 범위에서 찾지 못했습니다'))
      expect(view.getByTestId('symgrep-truncated').textContent).not.toContain('일부만 표시됩니다')
      view.unmount()
    } finally {
      HTMLElement.prototype.scrollIntoView = origScroll
    }
  })

  it('aborts superseded queries and resets cleanly on sessionEpoch bump, keeper change, or account switch', async () => {
    const signals: AbortSignal[] = []
    const resolvers: Array<(res: Response) => void> = []

    globalThis.fetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.signal) signals.push(init.signal)
      return new Promise<Response>((resolve) => {
        resolvers.push(resolve)
      })
    }) as typeof fetch

    const view = render(html`
      <${KeeperSymbolGrepDrawer}
        keeperName="keeper-a"
        onOpenLocation=${vi.fn()}
        onClose=${vi.fn()}
      />
    `)

    // 1. First query superseded by second query -> first aborted & late answer dropped
    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'old_sym' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    await waitFor(() => expect(resolvers).toHaveLength(1))

    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'new_sym' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    await waitFor(() => expect(resolvers).toHaveLength(2))
    expect(signals[0]?.aborted).toBe(true)

    // Resolve the newer request first, then resolve the stale request -> newer result stays
    await act(async () => {
      resolvers[1]!(jsonResponse({
        ok: true,
        data: {
          symbol: 'new_sym',
          path: null,
          definitions: [{ path: 'lib/new.ml', line: 5, declaration: 'let new_sym = 1', comment: null }],
          other_places: [],
          truncated: false,
          definitions_complete: true,
          notes: [],
        },
      }))
      resolvers[0]!(jsonResponse({
        ok: true,
        data: {
          symbol: 'old_sym',
          path: null,
          definitions: [{ path: 'lib/old.ml', line: 99, declaration: 'let old_sym = 0', comment: null }],
          other_places: [],
          truncated: false,
          definitions_complete: true,
          notes: [],
        },
      }))
    })
    await waitFor(() => expect(view.getByTestId('symbol-def-item').textContent).toBe('lib/new.ml:5'))

    // 2. Keeper switch aborts in-flight search & clears previous results
    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'inflight_k' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    await waitFor(() => expect(resolvers).toHaveLength(3))

    view.rerender(html`
      <${KeeperSymbolGrepDrawer}
        keeperName="keeper-b"
        onOpenLocation=${vi.fn()}
        onClose=${vi.fn()}
      />
    `)
    expect(signals[2]?.aborted).toBe(true)
    expect(view.queryByTestId('symgrep-symbol-results')).toBeNull()
    expect((view.getByTestId('symgrep-query-input') as HTMLInputElement).value).toBe('')

    // 3. sessionEpoch advance aborts in-flight request & resets state
    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'inflight_ep' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    await waitFor(() => expect(resolvers).toHaveLength(4))

    await act(async () => {
      bumpSessionEpoch()
    })
    expect(signals[3]?.aborted).toBe(true)
    expect(view.queryByTestId('symgrep-loading')).toBeNull()
    expect((view.getByTestId('symgrep-query-input') as HTMLInputElement).value).toBe('')

    // 4. Account switch resets state & switches non-admin immediately
    fireEvent.change(view.getByTestId('symgrep-query-input'), { target: { value: 'inflight_acc' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    await waitFor(() => expect(resolvers).toHaveLength(5))

    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'worker', accountId: 'worker-2' })
    })
    expect(signals[4]?.aborted).toBe(true)
    expect(view.getByTestId('keeper-symbol-grep-drawer').getAttribute('data-mode')).toBe('grep')
  })

  it('supports roving tabIndex and arrow/Home/End keys on mode tablist and refocuses query input after non-admin switch to grep', () => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'owner-1' })
    const view = render(html`
      <${KeeperSymbolGrepDrawer}
        keeperName="personal-bot"
        onOpenLocation=${vi.fn()}
        onClose=${vi.fn()}
      />
    `)

    const symbolTab = view.getByTestId('symgrep-mode-symbol') as HTMLButtonElement
    const grepTab = view.getByTestId('symgrep-mode-grep') as HTMLButtonElement
    expect(grepTab.tabIndex).toBe(0)
    expect(symbolTab.tabIndex).toBe(-1)

    // ArrowLeft moves roving focus from grep -> symbol tab
    grepTab.focus()
    fireEvent.keyDown(grepTab, { key: 'ArrowLeft' })
    expect(document.activeElement).toBe(symbolTab)
    expect(symbolTab.tabIndex).toBe(0)
    expect(grepTab.tabIndex).toBe(-1)
    expect(view.getByTestId('symbol-lookup-admin-only')).toBeTruthy()

    // Clicking the unmounting "텍스트 검색으로 전환" button moves focus directly into queryInputRef (never body)
    const switchBtn = view.getByRole('button', { name: '텍스트 검색으로 전환' })
    switchBtn.focus()
    fireEvent.click(switchBtn)
    const queryInput = view.getByTestId('symgrep-query-input')
    expect(document.activeElement).toBe(queryInput)

    // Home / End keys navigate between tabs
    grepTab.focus()
    fireEvent.keyDown(grepTab, { key: 'Home' })
    expect(document.activeElement).toBe(symbolTab)
    fireEvent.keyDown(symbolTab, { key: 'End' })
    expect(document.activeElement).toBe(grepTab)
  })
})
