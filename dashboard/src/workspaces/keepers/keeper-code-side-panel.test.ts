// @vitest-environment jsdom

import { observerHeaders } from '../../../fixtures/observer/headers'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  currentSessionEpoch,
  keeperRosterSources,
  markStreamGap,
  observerConnected,
  rereadMountedViews,
  RETAINED_VALUE_NOTE,
  resourceCache,
  startObserverStream,
  stopObserverStream,
} from '../../core'
import { HighlightedCodeBlock } from '../../components/common/rich-code-preview'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { html } from '../../lib/html'
import { extractDiffIdeMemos, extractIdeMemos, indexDiffIdeMemos, indexLineIdeMemos } from '../../lib/ide-memo'
import { ok } from '../../lib/result'
import { currentRoute, navigate } from '../../routes/router'
import { isMobileViewport, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperChatDraft, keeperChatDraftScope, typeMessage } from './keeper-chat-draft'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperCodeSidePanel } from './keeper-code-side-panel'
import { KeeperFilesTab } from './keeper-files-tab'
import {
  makeRosterKeeper,
  queuedOperations,
  setUpKeeperScreens,
} from './keeper-screens.test-fixture'
import type { KeeperListing } from './keeper-roster-read'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('KeeperCodeSidePanel and Live Keeper IDE Workbench', () => {
  setUpKeeperScreens()

  it('enforces RBAC fail-closed with zero fetches for unauthorized sessions and allows personal owner', async () => {
    const requested: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      if (url.includes('/api/v1/git/checkouts')) {
        return jsonResponse({ folders: [], complete: true })
      }
      return jsonResponse({})
    }))

    // Worker cannot view Operator Keeper's code panel -> 0 fetches
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'worker-1' })
    const workerView = render(html`
      <${KeeperCodeSidePanel}
        keeper=${makeRosterKeeper({ ownership: { kind: 'operator' } })}
        onClose=${vi.fn()}
        onFocusComposer=${vi.fn()}
      />
    `)
    expect(workerView.getByTestId('keeper-code-panel-locked')).toBeTruthy()
    expect(requested).toEqual([])
    workerView.unmount()

    // Non-owner worker cannot view another person's Keeper -> 0 fetches
    const nonOwnerView = render(html`
      <${KeeperCodeSidePanel}
        keeper=${makeRosterKeeper({ ownership: { kind: 'person', ownerAccountId: 'other-owner' } })}
        onClose=${vi.fn()}
        onFocusComposer=${vi.fn()}
      />
    `)
    expect(nonOwnerView.getByTestId('keeper-code-panel-locked')).toBeTruthy()
    expect(requested).toEqual([])
    nonOwnerView.unmount()

    // Unknown ownership fails closed even for Admin -> 0 fetches
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
    const unknownView = render(html`
      <${KeeperCodeSidePanel}
        keeper=${makeRosterKeeper({ ownership: { kind: 'unknown' } })}
        onClose=${vi.fn()}
        onFocusComposer=${vi.fn()}
      />
    `)
    expect(unknownView.getByTestId('keeper-code-panel-locked')).toBeTruthy()
    expect(requested).toEqual([])
    unknownView.unmount()

    // Owner of a personal Keeper (even with worker role) is authorized
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'owner-42' })
    const ownerView = render(html`
      <${KeeperCodeSidePanel}
        keeper=${makeRosterKeeper({ ownership: { kind: 'person', ownerAccountId: 'owner-42' } })}
        onClose=${vi.fn()}
        onFocusComposer=${vi.fn()}
      />
    `)
    expect(ownerView.getByTestId('keeper-code-side-panel')).toBeTruthy()
    await waitFor(() => {
      expect(requested.some((url) => url.includes('/api/v1/git/checkouts'))).toBe(true)
    })
  })

  it('switches between Debug and Code views inside the dockable side panel and steers Ide_memo into live composer', async () => {
    const keeper = makeRosterKeeper()
    const sourceText = [
      'export function run() {',
      '  // masc(code-reviewer-sister) decision: keep CAS write guard',
      '  return 1',
      '}',
    ].join('\n')

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/history/page')) {
        return jsonResponse({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.pathname.endsWith('/chat/operations')) return jsonResponse(queuedOperations())
      if (url.pathname === '/api/v1/git/checkouts') {
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'feat/ide', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [{ path: 'repo/src/guard.ts', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        return jsonResponse({
          has_changes: true,
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 2, newStart: 1, newCount: 3 },
            { kind: 'context', oldLine: 1, newLine: 1, text: 'export function run() {' },
            { kind: 'add', oldLine: null, newLine: 2, text: '  // masc(code-reviewer-sister) decision: keep CAS write guard' },
            { kind: 'context', oldLine: 2, newLine: 3, text: '  return 1' },
          ],
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({ ok: true, content: sourceText, revision: 'rev-1' })
      }
      return jsonResponse({})
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByRole('button', { name: /Debug 열기/ })).toBeTruthy()
    })

    // The chat toolbar opens and closes the code without going through Debug,
    // and the two buttons switch between the views of one panel.
    const codeToggle = view.getByTestId('chat-toggle-code')
    fireEvent.click(codeToggle)
    expect(await view.findByTestId('keeper-code-side-panel')).toBeTruthy()
    expect(codeToggle.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(view.getByRole('button', { name: /Debug 열기/ }))
    expect(await view.findByRole('tab', { name: '실행 추적' })).toBeTruthy()
    expect(view.queryByTestId('keeper-code-side-panel')).toBeNull()
    expect(codeToggle.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(codeToggle)
    expect(await view.findByTestId('keeper-code-side-panel')).toBeTruthy()
    fireEvent.click(codeToggle)
    expect(view.container.querySelector('.kp-chat-shell')?.getAttribute('data-companion-open')).toBe('false')

    // Pre-populate an unsent draft in the live composer to verify preservation
    const composer = view.getByRole('textbox', { name: 'Keeper 대화 입력' }) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: '먼저 확인할 사항' } })
    expect(composer.value).toBe('먼저 확인할 사항')

    // Open side panel via ⌘. — defaults to Debug view with exact CSS/role/close-button invariants
    fireEvent.keyDown(window, { key: '.', metaKey: true })
    expect(await view.findByRole('tab', { name: '실행 추적' })).toBeTruthy()
    const host = view.container.querySelector('.kp-chat-shell > .kp-companion.kp-side-dock-host')
    expect(host).not.toBeNull()
    const switcher = view.getByRole('group', { name: '사이드 패널 보기' })
    expect(within(switcher).getByRole('button', { name: '디버그' }).getAttribute('aria-pressed')).toBe('true')
    expect(within(switcher).getByRole('button', { name: '코드 · 변경' }).getAttribute('aria-pressed')).toBe('false')
    expect(view.getAllByRole('button', { name: '닫기' })).toHaveLength(1)

    // Switch to Code & Changes mode
    fireEvent.click(within(switcher).getByRole('button', { name: '코드 · 변경' }))
    expect(await view.findByTestId('keeper-code-side-panel')).toBeTruthy()
    expect(view.getAllByRole('button', { name: '닫기' })).toHaveLength(1)
    expect(view.getByTestId('code-panel-open-files-tab').getAttribute('href')).toBe(`#/keepers/${keeper.name}/files`)

    // Open modified file -> shows Diff with Ide_memo summary bar & inline steer button
    const changedRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/src/guard.ts"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(changedRow)

    const diffMemoBar = await view.findByTestId('ide-memo-bar')
    expect(diffMemoBar.textContent).toContain('L2 · 결정 · @code-reviewer-sister')
    expect(view.container.querySelector('.udiff-row[data-ide-memo-kind="decision"]')).not.toBeNull()

    // Click one-click steer in Diff -> appends to unsent draft & focuses composer at end
    fireEvent.click(view.getByTestId('ide-memo-steer-btn'))
    await waitFor(() => {
      expect(composer.value).toBe(
        '먼저 확인할 사항\n\n[repo/src/guard.ts:2] (decision · code-reviewer-sister): keep CAS write guard\n→ ',
      )
    })
    expect(document.activeElement).toBe(composer)
    await waitFor(() => {
      expect(composer.selectionStart).toBe(composer.value.length)
      expect(composer.selectionEnd).toBe(composer.value.length)
    })

    // Toggle to Source view (원문) and verify HighlightedCodeBlock Ide_memo badge + chip jump + steer
    fireEvent.click(view.getByTestId('code-panel-mode-source'))
    await waitFor(() => {
      expect(view.container.querySelector('.rich-code-row[data-ide-memo-kind="decision"]')).not.toBeNull()
    })
    const sourceMemoBar = view.getByTestId('ide-memo-bar')
    expect(sourceMemoBar.textContent).toContain('L2 · 결정 · @code-reviewer-sister')
    fireEvent.click(within(sourceMemoBar).getByRole('button', { name: /L2 · 결정 · @code-reviewer-sister/ }))
    expect(view.container.querySelector('.rich-code-row.is-memo-jumped[data-row="1"]')).not.toBeNull()
  })

  it('closes the full-screen Code Side Panel on mobile steer and focuses the live composer', async () => {
    viewportWidth.value = 390
    expect(isMobileViewport.peek()).toBe(true)
    const keeper = makeRosterKeeper()

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/history/page')) {
        return jsonResponse({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.pathname.endsWith('/chat/operations')) return jsonResponse(queuedOperations())
      if (url.pathname === '/api/v1/git/checkouts') {
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'feat/mobile', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [{ path: 'repo/src/mobile.ts', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        return jsonResponse({
          has_changes: true,
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 2 },
            { kind: 'add', oldLine: null, newLine: 1, text: '// masc(code-reviewer-sister) question: close panel on tap?' },
            { kind: 'context', oldLine: 1, newLine: 2, text: 'export const ok = true' },
          ],
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({
          ok: true,
          content: '// masc(code-reviewer-sister) question: close panel on tap?\nexport const ok = true\n',
          revision: 'm1',
        })
      }
      return jsonResponse({})
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const composer = await view.findByRole('textbox', { name: 'Keeper 대화 입력' }) as HTMLTextAreaElement

    fireEvent.keyDown(window, { key: '.', metaKey: true })
    expect(await view.findByRole('tab', { name: '실행 추적' })).toBeTruthy()
    fireEvent.click(view.getByTestId('side-panel-mode-code'))
    expect(await view.findByTestId('keeper-code-side-panel')).toBeTruthy()

    const changedRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/src/mobile.ts"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(changedRow)
    const steerBtn = await view.findByTestId('ide-memo-steer-btn')
    fireEvent.click(steerBtn)

    await waitFor(() => {
      expect(view.queryByTestId('keeper-code-side-panel')).toBeNull()
      expect(view.container.querySelector('.kp-chat-shell')?.getAttribute('data-companion-open')).toBe('false')
      expect(composer.value).toBe('[repo/src/mobile.ts:1] (question · code-reviewer-sister): close panel on tap?\n→ ')
      expect(document.activeElement).toBe(composer)
      expect(composer.selectionStart).toBe(composer.value.length)
      expect(composer.selectionEnd).toBe(composer.value.length)
    })
  })

  it('keeps ctx Ide_memo visible on mobile split diff and highlights memo jump alongside highlightLine', () => {
    // 1. UnifiedDiffView split mode puts ctx memo, steer button, and data-diff-row on the first (oldLine) cell
    const diffText = [
      '@@ -1,2 +1,2 @@',
      ' // masc(alpha) bookmark: context memo',
      '-const x = 1',
      '+const x = 2',
    ].join('\n')
    const diffMemos = indexDiffIdeMemos(extractDiffIdeMemos(diffText))
    const onDiffSteer = vi.fn()
    const diffView = render(html`
      <${UnifiedDiffView}
        diffText=${diffText}
        allowSplit=${true}
        ideMemos=${diffMemos}
        onMemoSteer=${onDiffSteer}
      />
    `)
    fireEvent.click(diffView.getByRole('button', { name: '나란히 보기' }))
    const ctxPair = diffView.container.querySelector('.udiff-pair:not(.udiff-pair-label)')!
    const ctxCells = ctxPair.querySelectorAll(':scope > .udiff-row[data-kind="ctx"]')
    expect(ctxCells).toHaveLength(2)
    expect(ctxCells[0]!.getAttribute('data-diff-row')).toBe('1')
    expect(ctxCells[0]!.querySelector('[data-testid="ide-memo-inline"]')).not.toBeNull()
    expect(ctxCells[0]!.querySelector('[data-testid="ide-memo-steer-btn"]')).not.toBeNull()
    expect(ctxCells[1]!.getAttribute('data-diff-row')).toBeNull()
    expect(ctxCells[1]!.querySelector('[data-testid="ide-memo-inline"]')).toBeNull()
    diffView.unmount()

    // 2. HighlightedCodeBlock shows .is-memo-jumped even when highlightLine is already active,
    // and clears it cleanly when source changes without mutating refs during render
    const sourceA = 'const a = 1\n// masc(alpha) decision: keep pure\nconst b = 2'
    const memosA = indexLineIdeMemos(extractIdeMemos(sourceA))
    const codeView = render(html`
      <${HighlightedCodeBlock}
        source=${sourceA}
        rawLang="ts"
        highlightLine=${1}
        fold=${false}
        ideMemos=${memosA}
      />
    `)
    expect(codeView.container.querySelector('.rich-code-row.is-marked[data-row="0"]')).not.toBeNull()
    fireEvent.click(within(codeView.getByTestId('ide-memo-bar')).getByRole('button', { name: /L2 · 결정 · @alpha/ }))
    expect(codeView.container.querySelector('.rich-code-row.is-marked[data-row="0"]')).not.toBeNull()
    expect(codeView.container.querySelector('.rich-code-row.is-memo-jumped[data-row="1"]')).not.toBeNull()

    const sourceB = 'const c = 3\n// masc(beta) question: changed source?\n'
    const memosB = indexLineIdeMemos(extractIdeMemos(sourceB))
    codeView.rerender(html`
      <${HighlightedCodeBlock}
        source=${sourceB}
        rawLang="ts"
        highlightLine=${1}
        fold=${false}
        ideMemos=${memosB}
      />
    `)
    expect(codeView.container.querySelector('.rich-code-row.is-memo-jumped')).toBeNull()
  })

  it('auto-refreshes via debounced Observer SSE frames without losing selected file, mode, or scrollTop', async () => {
    const keeper = makeRosterKeeper({ name: 'alpha-dev' })
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let diffVersion = 1
    let diffCalls = 0
    let folderCalls = 0

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }), {
          headers: observerHeaders,
        })
      }
      if (url.pathname === '/api/v1/git/checkouts') {
        folderCalls += 1
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'main', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [{ path: 'repo/a.ml', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        diffCalls += 1
        return jsonResponse({
          has_changes: true,
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 1 },
            { kind: 'delete', oldLine: 1, newLine: null, text: 'let v = 0' },
            { kind: 'add', oldLine: null, newLine: 1, text: `let v = ${diffVersion}` },
          ],
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({ ok: true, content: `let v = ${diffVersion}\n`, revision: `r${diffVersion}` })
      }
      return jsonResponse({})
    }))

    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))

    const view = render(html`
      <${KeeperCodeSidePanel} keeper=${keeper} onClose=${vi.fn()} onFocusComposer=${vi.fn()} />
    `)

    const fileRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/a.ml"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(fileRow)
    await waitFor(() => {
      expect(view.getByTestId('files-change-lines').textContent).toContain('let v = 1')
    })

    const viewerBody = view.getByTestId('code-panel-viewer-body')
    viewerBody.scrollTop = 140
    const beforeDiffCalls = diffCalls
    const beforeFolderCalls = folderCalls

    // Frame for a DIFFERENT keeper must NOT trigger refresh
    const pushFrame = (payload: object) => {
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(payload)}\n\n`))
    }
    pushFrame({
      type: 'workspace_dataset_changed',
      dataset: 'dashboard_observation',
      topic: 'keeper_runtime_trace',
      scope: ['keeper', 'unrelated-keeper'],
    })
    await new Promise((resolve) => setTimeout(resolve, 450))
    expect(diffCalls).toBe(beforeDiffCalls)
    expect(folderCalls).toBe(beforeFolderCalls)

    // Burst of 3 frames for THIS keeper coalesces into 1 debounced refresh and preserves DOM + scrollTop
    diffVersion = 2
    pushFrame({
      type: 'workspace_dataset_changed',
      dataset: 'dashboard_observation',
      topic: 'keeper_runtime_trace',
      scope: ['keeper', 'alpha-dev'],
    })
    pushFrame({
      type: 'workspace_dataset_changed',
      dataset: 'dashboard_observation',
      topic: 'keeper_runtime_trace',
      scope: ['keeper', 'alpha-dev'],
    })
    pushFrame({
      type: 'keeper_turn_succeeded',
      name: 'alpha-dev',
      elapsed_ms: 420,
      ts_unix: 1_800_000_000,
    })

    await waitFor(() => {
      expect(view.getByTestId('files-change-lines').textContent).toContain('let v = 2')
    }, { timeout: 2_000 })

    expect(diffCalls).toBe(beforeDiffCalls + 1)
    expect(folderCalls).toBe(beforeFolderCalls + 1)
    expect(view.getByTestId('code-panel-open-path').textContent).toBe('repo/a.ml')
    expect(view.getByTestId('code-panel-viewer-body')).toBe(viewerBody)
    expect(viewerBody.scrollTop).toBe(140)
    expect(view.getByTestId('code-panel-live-status').textContent).toBe('실시간')

    // Reconnect and resync listeners also coalesce and refresh in-place without scroll loss
    diffVersion = 3
    await act(async () => {
      markStreamGap('observer_resync_required')
      rereadMountedViews()
    })
    await waitFor(() => {
      expect(view.getByTestId('files-change-lines').textContent).toContain('let v = 3')
    }, { timeout: 2_000 })
    expect(view.getByTestId('code-panel-viewer-body')).toBe(viewerBody)
    expect(viewerBody.scrollTop).toBe(140)

    // Advancing session epoch cancels pending debounced refresh cleanly and ends the observer stream
    const callsBeforeEpoch = diffCalls
    diffVersion = 4
    pushFrame({
      type: 'keeper_turn_changed',
      name: 'alpha-dev',
    })
    await act(async () => {
      bumpSessionEpoch()
      await stream
    })
    await new Promise((resolve) => setTimeout(resolve, 450))
    expect(diffCalls).toBe(callsBeforeEpoch)
  })

  it('retains last diff and scroll on transient HTTP 503 auto-refresh, shows RETAINED_VALUE_NOTE, and surfaces non-retryable 403', async () => {
    const keeper = makeRosterKeeper({ name: 'beta-dev' })
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let failMode: 'ok' | '503' | 'source 503' | '403' = 'ok'
    let diffVersion = 1

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }), {
          headers: observerHeaders,
        })
      }
      if (url.pathname.startsWith('/api/v1/git/') || url.pathname.startsWith('/api/v1/workspace/')) {
        if (failMode === '503' || (failMode === 'source 503' && url.pathname === '/api/v1/workspace/file')) {
          return jsonResponse({ ok: false, error: 'temporary upstream outage' }, 503)
        }
        if (failMode === '403') {
          return jsonResponse({ ok: false, error: 'forbidden' }, 403)
        }
      }
      if (url.pathname === '/api/v1/git/checkouts') {
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'main', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [{ path: 'repo/b.ml', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        return jsonResponse({
          has_changes: true,
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 1, newStart: 1, newCount: 1 },
            { kind: 'delete', oldLine: 1, newLine: null, text: 'let b = 0' },
            { kind: 'add', oldLine: null, newLine: 1, text: `let b = ${diffVersion}` },
          ],
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({ ok: true, content: `let b = ${diffVersion}\n`, revision: `r${diffVersion}` })
      }
      return jsonResponse({})
    }))

    // Before observer connects, header status must NOT falsely claim "실시간"
    const view = render(html`
      <${KeeperCodeSidePanel} keeper=${keeper} onClose=${vi.fn()} onFocusComposer=${vi.fn()} />
    `)
    const fileRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/b.ml"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(fileRow)
    await waitFor(() => {
      expect(view.getByTestId('files-change-lines').textContent).toContain('let b = 1')
    })
    expect(view.getByTestId('code-panel-live-status').textContent).toBe('스냅샷')
    expect(view.getByTestId('code-panel-live-status').getAttribute('data-status')).toBe('snapshot')

    // Connect observer -> status becomes "실시간"
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => {
      expect(observerConnected.value).toBe(true)
      expect(view.getByTestId('code-panel-live-status').textContent).toBe('실시간')
    })

    const viewerBody = view.getByTestId('code-panel-viewer-body')
    viewerBody.scrollTop = 185

    const pushFrame = (payload: object) => {
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(payload)}\n\n`))
    }

    // Transient HTTP 503 during auto-refresh must retain diff content, file list, and scrollTop
    failMode = '503'
    pushFrame({
      type: 'workspace_dataset_changed',
      dataset: 'dashboard_observation',
      topic: 'keeper_runtime_trace',
      scope: ['keeper', 'beta-dev'],
    })

    await waitFor(() => {
      expect(view.getByTestId('code-panel-retained-note').textContent).toContain(RETAINED_VALUE_NOTE)
    }, { timeout: 2_000 })
    expect(view.getByTestId('code-panel-live-status').getAttribute('data-status')).toBe('error')
    expect(view.getByTestId('code-panel-live-status').textContent).toBe('갱신 실패')
    expect(view.getByTestId('files-change-lines').textContent).toContain('let b = 1')
    expect(view.container.querySelector('[data-changed-path="repo/b.ml"]')).not.toBeNull()
    expect(view.getByTestId('code-panel-viewer-body')).toBe(viewerBody)
    expect(viewerBody.scrollTop).toBe(185)

    // Subsequent successful auto-refresh clears RETAINED_VALUE_NOTE and restores "실시간"
    failMode = 'ok'
    diffVersion = 2
    pushFrame({
      type: 'keeper_turn_succeeded',
      name: 'beta-dev',
      elapsed_ms: 210,
      ts_unix: 1_800_000_100,
    })

    await waitFor(() => {
      expect(view.getByTestId('files-change-lines').textContent).toContain('let b = 2')
      expect(view.queryByTestId('code-panel-retained-note')).toBeNull()
      expect(view.getByTestId('code-panel-live-status').textContent).toBe('실시간')
    }, { timeout: 2_000 })
    expect(viewerBody.scrollTop).toBe(185)

    // The source alone fails while the diff is shown: no note is on screen, so the status names it
    failMode = 'source 503'
    pushFrame({
      type: 'keeper_turn_succeeded',
      name: 'beta-dev',
      elapsed_ms: 210,
      ts_unix: 1_800_000_200,
    })
    await waitFor(() => {
      expect(view.getByTestId('code-panel-live-status').textContent).toBe('원문 갱신 실패')
    }, { timeout: 2_000 })
    expect(view.queryByTestId('code-panel-retained-note')).toBeNull()

    // Non-retryable HTTP 403 immediately surfaces failure (does NOT retain stale value)
    failMode = '403'
    pushFrame({
      type: 'keeper_turn_changed',
      name: 'beta-dev',
    })
    await waitFor(() => {
      expect(view.getByTestId('files-change-failed')).toBeTruthy()
      expect(view.getByTestId('code-panel-live-status').textContent).toBe('읽기 실패')
    }, { timeout: 2_000 })

    await act(async () => {
      stopObserverStream()
      await stream
    })
  })

  it('highlights Ide_memo in KeeperFilesTab and adds to chat draft without jumping, offering explicit chat navigation', async () => {
    const keeper = makeRosterKeeper({ name: 'ocaml-dev' })
    const listing: KeeperListing = {
      rows: [keeper],
      observerInstance: null,
      hasCandleProjection: false,
      readOrder: 1,
    }
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok(listing),
      { ttlMs: 60_000, reason: 'manual' },
    )

    // Seed existing unsent draft for this keeper
    const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
    expect(scope).not.toBeNull()
    const draft = keeperChatDraft(scope)
    typeMessage(draft, '기존 파일 메모')

    const sourceWithMemo = [
      'let init () = ()',
      '(* masc(ocaml-dev) question: should this guard abort? *)',
      'let finish () = 1',
    ].join('\n')

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/git/checkouts') return jsonResponse({ folders: [], complete: true })
      if (url.pathname === '/api/v1/workspace/children') {
        return jsonResponse([{ path: 'lib/run.ml', label: 'run.ml', hasChildren: false }])
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({ ok: true, content: sourceWithMemo, revision: 'rev-files-1' })
      }
      if (url.pathname === '/api/v1/git/log') {
        return jsonResponse({ ok: true, commits: [] })
      }
      return jsonResponse({ ok: false }, 404)
    }))

    navigate('/keepers/ocaml-dev/files')
    const view = render(html`<${KeeperFilesTab} keeperName="ocaml-dev" />`)
    const fileBtn = await waitFor(() => {
      const el = view.container.querySelector('[data-path="lib/run.ml"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(fileBtn)

    await waitFor(() => {
      expect(view.getByTestId('ide-memo-bar').textContent).toContain('L2 · 질문 · @ocaml-dev')
    })
    expect(view.container.querySelector('.rich-code-row[data-ide-memo-kind="question"]')).not.toBeNull()

    // Non-jumping add-to-draft: stays on Files tab and shows confirmation OUTSIDE scrolling file pane (ahead of sidebar)
    fireEvent.click(view.getByTestId('ide-memo-steer-btn'))
    expect(draft.text.peek()).toBe(
      '기존 파일 메모\n\n[lib/run.ml:2] (question · ocaml-dev): should this guard abort?\n→ ',
    )
    expect(draft.focusOnOpen).toBe(true)
    expect(currentRoute.peek().path).toBe('/keepers/ocaml-dev/files')
    const confirmNotice = view.getByTestId('files-draft-added-notice')
    expect(confirmNotice.textContent).toContain('lib/run.ml:2')
    const filePaneEl = view.container.querySelector('.kp-files-file-pane')!
    const leftColEl = view.container.querySelector('.kp-files-left')!
    expect(filePaneEl.contains(confirmNotice)).toBe(false)
    expect(confirmNotice.compareDocumentPosition(leftColEl) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()

    // Single-line quick add (+) gives immediate inline ✓ feedback without jumping
    const quickBtns = view.getAllByTestId('code-line-steer-btn')
    fireEvent.click(quickBtns[0]!)
    expect(quickBtns[0]!.getAttribute('data-added')).toBe('true')
    expect(quickBtns[0]!.textContent).toBe('✓')

    // Multi-line batch add from arbitrary code lines ALSO stays on Files tab and preserves draft
    const lineSelectBtns = view.getAllByTestId('code-line-select-btn')
    fireEvent.click(lineSelectBtns[0]!)
    fireEvent.click(lineSelectBtns[2]!)
    expect(view.getByTestId('code-line-batch-bar').textContent).toContain('선택 2줄')
    fireEvent.click(view.getByTestId('code-line-batch-steer-btn'))

    expect(currentRoute.peek().path).toBe('/keepers/ocaml-dev/files')
    expect(draft.text.peek()).toContain('[lib/run.ml:1 rev:rev-files-1] let init () = ()')
    expect(draft.text.peek()).toContain('[lib/run.ml:3 rev:rev-files-1] let finish () = 1')

    // Explicit jump button moves to Chat tab
    fireEvent.click(view.getByTestId('files-draft-go-chat'))
    expect(currentRoute.peek().path).toBe('/keepers/ocaml-dev/chat')
  })

  it('supports arbitrary code/diff line batch steer with diff anchor, read-only canSteer notice, and lazy Symbol/Grep drawer jump', async () => {
    const keeper = makeRosterKeeper({ name: 'ide-bot' })
    const onFocusComposer = vi.fn()

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/git/checkouts') {
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'feat/1c', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [{ path: 'repo/src/guard.ts', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        return jsonResponse({
          has_changes: true,
          anchor: { kind: 'uncommitted', file_revision: '1122334455667788' },
          unified: [
            { kind: 'hunk', oldStart: 1, oldCount: 2, newStart: 1, newCount: 2 },
            { kind: 'delete', oldLine: 1, newLine: null, text: 'export const x = 1' },
            { kind: 'add', oldLine: null, newLine: 1, text: 'export const x = 2' },
            { kind: 'context', oldLine: 2, newLine: 2, text: 'export const y = 3' },
          ],
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        const p = url.searchParams.get('path')
        if (p === 'repo/src/target.ts') {
          return jsonResponse({
            ok: true,
            content: 'const a = 1\nexport function targetSymbol() {}\n',
            revision: 'target-rev-99',
          })
        }
        return jsonResponse({
          ok: true,
          content: 'export const x = 2\nexport const y = 3\n',
          revision: '1122334455667788',
        })
      }
      if (url.pathname === '/api/v1/lsp/symbol-lookup') {
        return jsonResponse({
          ok: true,
          data: {
            symbol: 'targetSymbol',
            path: null,
            definitions: [
              { path: 'repo/src/target.ts', line: 2, declaration: 'export function targetSymbol()', comment: null },
            ],
            other_places: [],
            truncated: false,
            definitions_complete: true,
            notes: [],
          },
        })
      }
      return jsonResponse({})
    }))

    const scope = keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())
    expect(scope).not.toBeNull()
    const draft = keeperChatDraft(scope)
    typeMessage(draft, '기존 리뷰 메모')

    const view = render(html`
      <${KeeperCodeSidePanel} keeper=${keeper} onClose=${vi.fn()} onFocusComposer=${onFocusComposer} />
    `)
    const changedRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/src/guard.ts"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(changedRow)
    await waitFor(() => expect(view.getByTestId('files-change-lines')).toBeTruthy())

    // Multi-line batch steer on diff includes anchor + old/new lines
    const diffSelects = view.getAllByTestId('diff-line-select-btn')
    fireEvent.click(diffSelects[0]!)
    fireEvent.click(diffSelects[1]!)
    fireEvent.click(view.getByTestId('diff-line-batch-steer-btn'))

    expect(draft.text.peek()).toBe([
      '기존 리뷰 메모',
      '',
      '[repo/src/guard.ts:1 diff:uncommitted rev:112233445566 old:1] - export const x = 1',
      '[repo/src/guard.ts:1 diff:uncommitted rev:112233445566 new:1] + export const x = 2',
      '→ ',
    ].join('\n'))
    expect(onFocusComposer).toHaveBeenCalledTimes(1)

    // Lazy Symbol/Grep drawer renders outside scrolling panel body, focuses input, and jumps to target file & line
    fireEvent.click(view.getByTestId('code-panel-symbol-grep-toggle'))
    const queryInput = await view.findByTestId('symgrep-query-input')
    const drawerSlot = view.getByTestId('code-panel-symbol-grep-slot')
    expect(view.container.querySelector('.kp-code-panel-body')!.contains(drawerSlot)).toBe(false)
    expect(document.activeElement).toBe(queryInput)
    fireEvent.change(queryInput, { target: { value: 'targetSymbol' } })
    fireEvent.submit(view.getByTestId('symgrep-form'))
    const defHit = await view.findByTestId('symbol-def-item')
    fireEvent.click(defHit)

    await waitFor(() => {
      expect(view.getByTestId('code-panel-open-path').textContent).toBe('repo/src/target.ts')
      expect(view.container.querySelector('.rich-code-row.is-marked[data-row="1"]')).not.toBeNull()
    })

    // Closing drawer restores focus to the Symbol/Grep toggle button
    fireEvent.click(view.getByTestId('symgrep-close-btn'))
    expect(view.queryByTestId('code-panel-symbol-grep-slot')).toBeNull()
    expect(document.activeElement).toBe(view.getByTestId('code-panel-symbol-grep-toggle'))
    view.unmount()

    // Admin inspecting ANOTHER person's Person Keeper can view code, cannot steer -> honest read-only notice
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
    const otherPersonKeeper = makeRosterKeeper({
      name: 'other-personal',
      ownership: { kind: 'person', ownerAccountId: 'other-user-9' },
    })
    const readOnlyView = render(html`
      <${KeeperCodeSidePanel} keeper=${otherPersonKeeper} onClose=${vi.fn()} onFocusComposer=${vi.fn()} />
    `)
    const roRow = await waitFor(() => {
      const el = readOnlyView.container.querySelector('[data-changed-path="repo/src/guard.ts"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(roRow)
    const notice = await readOnlyView.findByTestId('ide-steer-readonly-notice')
    expect(notice.textContent).toContain('읽기 전용')
    expect(readOnlyView.queryByTestId('diff-line-steer-btn')).toBeNull()
    expect(readOnlyView.queryByTestId('diff-line-select-btn')).toBeNull()
  })

  it('keeps HighlightedCodeBlock and UnifiedDiffView untouched when ideMemos is omitted', () => {
    const codeView = render(html`
      <${HighlightedCodeBlock}
        source=${'// masc(alpha) decision: hidden unless opt-in'}
        rawLang="ts"
      />
    `)
    expect(codeView.queryByTestId('ide-memo-bar')).toBeNull()
    expect(codeView.queryByTestId('ide-memo-inline')).toBeNull()
    expect(codeView.container.querySelector('[data-ide-memo-kind]')).toBeNull()
    codeView.unmount()

    const diffView = render(html`
      <${UnifiedDiffView}
        diffText=${'@@ -1,1 +1,1 @@\n-// masc(alpha): old\n+// masc(alpha): new'}
        language="ts"
      />
    `)
    expect(diffView.queryByTestId('ide-memo-bar')).toBeNull()
    expect(diffView.queryByTestId('ide-memo-inline')).toBeNull()
    expect(diffView.container.querySelector('[data-ide-memo-kind]')).toBeNull()
  })

  it('clears diff and source line selection & checkmarks immediately when switching between byte-identical changed files in KeeperCodeSidePanel', async () => {
    const keeper = makeRosterKeeper({ name: 'ide-bot' })
    const identicalSource = 'export const x = 2\nexport const y = 3\n'
    const identicalUnified = [
      { kind: 'hunk', oldStart: 1, oldCount: 2, newStart: 1, newCount: 2 },
      { kind: 'delete', oldLine: 1, newLine: null, text: 'export const x = 1' },
      { kind: 'add', oldLine: null, newLine: 1, text: 'export const x = 2' },
      { kind: 'context', oldLine: 2, newLine: 2, text: 'export const y = 3' },
    ]

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/git/checkouts') {
        return jsonResponse({
          folders: [{ path: 'repo', state: 'branch', branch: 'feat/a3', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return jsonResponse({
          root: 'repo',
          uncommitted: {
            files: [
              { path: 'repo/src/one.ts', change: 'modified' },
              { path: 'repo/src/two.ts', change: 'modified' },
            ],
            total: 2,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      if (url.pathname === '/api/v1/git/diff') {
        return jsonResponse({
          has_changes: true,
          anchor: { kind: 'uncommitted', file_revision: 'same-rev' },
          unified: identicalUnified,
        })
      }
      if (url.pathname === '/api/v1/workspace/file') {
        return jsonResponse({ ok: true, content: identicalSource, revision: 'same-rev' })
      }
      return jsonResponse({})
    }))

    const view = render(html`
      <${KeeperCodeSidePanel} keeper=${keeper} onClose=${vi.fn()} onFocusComposer=${vi.fn()} />
    `)
    const oneRow = await waitFor(() => {
      const el = view.container.querySelector('[data-changed-path="repo/src/one.ts"]')
      expect(el).not.toBeNull()
      return el!
    })
    fireEvent.click(oneRow)
    await waitFor(() => expect(view.getByTestId('files-change-lines')).toBeTruthy())

    // 1. Diff mode: select row & click quick-steer on one.ts, then switch to byte-identical two.ts
    fireEvent.click(view.getAllByTestId('diff-line-select-btn')[0]!)
    fireEvent.click(view.getAllByTestId('diff-line-steer-btn')[0]!)
    expect(view.getByTestId('diff-line-batch-bar')).toBeTruthy()
    expect(view.getAllByTestId('diff-line-steer-btn')[0]!.getAttribute('data-added')).toBe('true')

    fireEvent.click(view.container.querySelector('[data-changed-path="repo/src/two.ts"]')!)
    await waitFor(() => expect(view.getByTestId('code-panel-open-path').textContent).toBe('repo/src/two.ts'))
    await waitFor(() => expect(view.getByTestId('files-change-lines')).toBeTruthy())
    expect(view.queryByTestId('diff-line-batch-bar')).toBeNull()
    expect(view.getAllByTestId('diff-line-steer-btn')[0]!.getAttribute('data-added')).toBeNull()

    // 2. Source mode: select line & click quick-steer on two.ts, then switch back to byte-identical one.ts
    fireEvent.click(view.getByTestId('code-panel-mode-source'))
    await waitFor(() => expect(view.getAllByTestId('code-line-select-btn').length).toBeGreaterThan(0))
    fireEvent.click(view.getAllByTestId('code-line-select-btn')[0]!)
    fireEvent.click(view.getAllByTestId('code-line-steer-btn')[0]!)
    expect(view.getByTestId('code-line-batch-bar')).toBeTruthy()
    expect(view.getAllByTestId('code-line-steer-btn')[0]!.getAttribute('data-added')).toBe('true')

    fireEvent.click(view.container.querySelector('[data-changed-path="repo/src/one.ts"]')!)
    await waitFor(() => expect(view.getByTestId('code-panel-open-path').textContent).toBe('repo/src/one.ts'))
    fireEvent.click(view.getByTestId('code-panel-mode-source'))
    await waitFor(() => expect(view.getAllByTestId('code-line-select-btn').length).toBeGreaterThan(0))
    expect(view.queryByTestId('code-line-batch-bar')).toBeNull()
    expect(view.getAllByTestId('code-line-steer-btn')[0]!.getAttribute('data-added')).toBeNull()
  })
})
