// @vitest-environment jsdom

import { useState } from 'react'
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  activeWorkspaceId,
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  selectWorkspace,
} from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
  parseGqlVariables,
} from '../../test-support/published-artifacts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { forgetArtifactEdits, keepArtifactEdits, unsavedArtifactEdits } from './artifact-unsaved-edits'
import { ArtifactsTab } from './artifacts-tab'
import { WikiTab } from './wiki-tab'
import {
  DocumentTabs,
  MAX_PERSISTED_DOCUMENT_TABS,
  boundDocumentTabIds,
  decodePersistedDocumentTabs,
  documentTabScopeFromSession,
  documentTabShortcutAction,
  documentTabsStorageKey,
  nextActiveTabAfterClose,
  pruneDocumentTabIds,
  readPersistedDocumentTabs,
  reorderDocumentTabs,
  writePersistedDocumentTabs,
  type DocumentTabItem,
  type DocumentTabScope,
} from './document-tabs'

const originalFetch = globalThis.fetch

function clearAllArtifactEdits(): void {
  for (const id of [...unsavedArtifactEdits().keys()]) {
    forgetArtifactEdits(id)
  }
}

beforeEach(() => {
  sessionStorage.clear()
  clearAllArtifactEdits()
})

afterEach(() => {
  cleanup()
  sessionStorage.clear()
  clearAllArtifactEdits()
  globalThis.fetch = originalFetch
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  resetObserverStateForTests()
})

describe('DocumentTabs (overflow-tabs)', () => {
  const sampleTabs: readonly DocumentTabItem[] = [
    { id: 'doc-1', kind: 'wiki', title: 'Architecture', dirty: false },
    { id: 'doc-2', kind: 'wiki', title: 'Roadmap', dirty: true },
    { id: 'doc-3', kind: 'wiki', title: 'Runbook', dirty: false },
  ]

  it('shows dirty dot and requires inline confirmation before closing a dirty tab', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const view = render(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-2"
        onSelect=${onSelect}
        onClose=${onClose}
      />
    `)

    expect(view.queryByTestId('doc-tab-dirty-doc-2')).not.toBeNull()
    expect(view.queryByTestId('doc-tab-dirty-doc-1')).toBeNull()

    // Closing clean tab closes immediately
    fireEvent.click(view.getByTestId('doc-tab-close-doc-1'))
    expect(onClose).toHaveBeenCalledWith('doc-1')
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()

    // Closing dirty tab opens accessible inline alertdialog instead of closing immediately
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    expect(onClose).toHaveBeenCalledTimes(1)
    expect(view.queryByTestId('doc-tab-close-confirm')).not.toBeNull()

    // Confirming closes the dirty tab
    fireEvent.click(view.getByTestId('doc-tab-close-confirm-btn'))
    expect(onClose).toHaveBeenCalledWith('doc-2')
  })

  it('moves focus to the surviving neighbor tab when closing a focused clean tab via Alt+W or Delete', async () => {
    function ControlledCleanTabs() {
      const [tabs, setTabs] = useState<readonly DocumentTabItem[]>([
        { id: 'doc-1', kind: 'wiki', title: 'One', dirty: false },
        { id: 'doc-2', kind: 'wiki', title: 'Two', dirty: false },
        { id: 'doc-3', kind: 'wiki', title: 'Three', dirty: false },
      ])
      const [activeId, setActiveId] = useState<string | null>('doc-1')
      return html`
        <${DocumentTabs}
          tabs=${tabs}
          activeId=${activeId}
          onSelect=${setActiveId}
          onClose=${(id: string) => {
            setTabs((prev) => {
              const next = prev.filter((t) => t.id !== id)
              if (activeId === id) setActiveId(next[0]?.id ?? null)
              return next
            })
          }}
        />
      `
    }

    const view = render(html`<${ControlledCleanTabs} />`)
    const tab1 = view.getByTestId('doc-tab-doc-1')
    tab1.focus()
    expect(document.activeElement).toBe(tab1)

    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
    await waitFor(() => {
      expect(view.queryByTestId('doc-tab-doc-1')).toBeNull()
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-2'))
    })

    fireEvent.keyDown(view.getByTestId('doc-tab-doc-2'), { key: 'Delete' })
    await waitFor(() => {
      expect(view.queryByTestId('doc-tab-doc-2')).toBeNull()
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-3'))
    })
  })

  it('supports ARIA keyboard navigation, Alt+Arrow reorder, and overflow menu', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const onReorder = vi.fn()
    const view = render(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-1"
        maxVisible=${2}
        onSelect=${onSelect}
        onClose=${onClose}
        onReorder=${onReorder}
      />
    `)

    expect(view.queryByTestId('doc-tabs-overflow-trigger')).not.toBeNull()
    const firstTab = view.getByTestId('doc-tab-doc-1')
    fireEvent.keyDown(firstTab, { key: 'ArrowRight' })
    expect(onSelect).toHaveBeenCalledWith('doc-2')

    fireEvent.keyDown(firstTab, { key: 'ArrowRight', altKey: true })
    expect(onReorder).toHaveBeenCalledWith(0, 1)
    expect(reorderDocumentTabs(['a', 'b', 'c'], 0, 2)).toEqual(['b', 'c', 'a'])
  })

  it('restores focus to the tab close button on Escape/cancel and moves focus to a surviving tab on confirm close', async () => {
    function ControlledTabs() {
      const [tabs, setTabs] = useState<readonly DocumentTabItem[]>(sampleTabs)
      const [activeId, setActiveId] = useState<string | null>('doc-2')
      return html`
        <${DocumentTabs}
          tabs=${tabs}
          activeId=${activeId}
          onSelect=${setActiveId}
          onClose=${(id: string) => {
            setTabs((prev) => prev.filter((t) => t.id !== id))
          }}
        />
      `
    }

    const view = render(html`<${ControlledTabs} />`)

    // Open dirty-tab alertdialog and dismiss via Escape -> focus returns to that tab's close button
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    const dialog = view.getByTestId('doc-tab-close-confirm')
    const cancelBtn = view.getByTestId('doc-tab-close-cancel')
    expect(document.activeElement).toBe(cancelBtn)

    fireEvent.keyDown(dialog, { key: 'Escape' })
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-close-doc-2'))
    })

    // Open again and dismiss via cancel button -> focus returns to that tab's close button
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    fireEvent.click(view.getByTestId('doc-tab-close-cancel'))
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-close-doc-2'))
    })

    // Open again and confirm close -> focus moves to surviving neighbor tab (doc-3), not document.body
    fireEvent.click(view.getByTestId('doc-tab-close-doc-2'))
    fireEvent.click(view.getByTestId('doc-tab-close-confirm-btn'))
    expect(view.queryByTestId('doc-tab-doc-2')).toBeNull()
    await waitFor(() => {
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-3'))
    })
  })

  it('cycles open tabs with Alt+[/Alt+] (including overflow and macOS Option codes) and guards dirty tabs on Alt+W', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const view = render(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-1"
        maxVisible=${2}
        onSelect=${onSelect}
        onClose=${onClose}
      />
    `)

    // Alt+] cycles forward from doc-1 -> doc-2
    fireEvent.keyDown(window, { key: ']', code: 'BracketRight', altKey: true })
    expect(onSelect).toHaveBeenLastCalledWith('doc-2')

    // Alt+[ wraps backward from doc-1 -> doc-3 (overflow tab) even with macOS Option glyph
    fireEvent.keyDown(window, { key: '“', code: 'BracketLeft', altKey: true })
    expect(onSelect).toHaveBeenLastCalledWith('doc-3')

    // Alt+W on clean active tab closes immediately (also works with macOS Option+W glyph '∑')
    fireEvent.keyDown(window, { key: '∑', code: 'KeyW', altKey: true })
    expect(onClose).toHaveBeenCalledWith('doc-1')
    expect(view.queryByTestId('doc-tab-close-confirm')).toBeNull()

    // Alt+W on dirty active tab NEVER closes silently; opens inline alertdialog guard
    view.rerender(html`
      <${DocumentTabs}
        tabs=${sampleTabs}
        activeId="doc-2"
        maxVisible=${2}
        onSelect=${onSelect}
        onClose=${onClose}
      />
    `)
    onClose.mockClear()
    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
    expect(onClose).not.toHaveBeenCalled()
    expect(view.queryByTestId('doc-tab-close-confirm')).not.toBeNull()

    // While the alertdialog guard is open, Alt+[ / Alt+] / Alt+W are ignored
    onSelect.mockClear()
    fireEvent.keyDown(window, { key: ']', code: 'BracketRight', altKey: true })
    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
    expect(onSelect).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    // Confirming closes the dirty tab
    fireEvent.click(view.getByTestId('doc-tab-close-confirm-btn'))
    expect(onClose).toHaveBeenCalledWith('doc-2')
  })

  it('moves focus to the surviving neighbor tab when closing a focused clean tab via Alt+W or Delete', async () => {
    function ControlledCleanTabs() {
      const [tabs, setTabs] = useState<readonly DocumentTabItem[]>([
        { id: 'doc-1', kind: 'wiki', title: 'One', dirty: false },
        { id: 'doc-2', kind: 'wiki', title: 'Two', dirty: false },
        { id: 'doc-3', kind: 'wiki', title: 'Three', dirty: false },
      ])
      const [activeId, setActiveId] = useState<string | null>('doc-1')
      return html`
        <${DocumentTabs}
          tabs=${tabs}
          activeId=${activeId}
          onSelect=${setActiveId}
          onClose=${(id: string) => {
            setTabs((prev) => {
              const next = prev.filter((t) => t.id !== id)
              if (activeId === id) setActiveId(next[0]?.id ?? null)
              return next
            })
          }}
        />
      `
    }

    const view = render(html`<${ControlledCleanTabs} />`)
    const tab1 = view.getByTestId('doc-tab-doc-1')
    tab1.focus()
    expect(document.activeElement).toBe(tab1)

    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
    await waitFor(() => {
      expect(view.queryByTestId('doc-tab-doc-1')).toBeNull()
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-2'))
    })

    fireEvent.keyDown(view.getByTestId('doc-tab-doc-2'), { key: 'Delete' })
    await waitFor(() => {
      expect(view.queryByTestId('doc-tab-doc-2')).toBeNull()
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-doc-3'))
    })
  })

  it('ignores Alt+[/Alt+]/Alt+W during IME composition, inside editable controls, on repeat Alt+W, or when a modal/dialog is open', () => {
    const onSelect = vi.fn()
    const onClose = vi.fn()
    const view = render(html`
      <div>
        <${DocumentTabs}
          tabs=${sampleTabs}
          activeId="doc-1"
          onSelect=${onSelect}
          onClose=${onClose}
        />
        <input data-testid="test-input" />
        <textarea data-testid="test-textarea" />
        <div data-testid="test-editable" contentEditable="true" suppressContentEditableWarning=${true}>
          <span data-testid="test-editable-child">text</span>
        </div>
      </div>
    `)

    // IME composing (both isComposing and legacy keyCode 229)
    fireEvent.keyDown(window, { key: ']', code: 'BracketRight', altKey: true, isComposing: true })
    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true, keyCode: 229 })
    expect(onSelect).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    // Repeat Alt+W ignored
    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true, repeat: true })
    expect(onClose).not.toHaveBeenCalled()

    // Editable targets ignored
    for (const testId of ['test-input', 'test-textarea', 'test-editable', 'test-editable-child']) {
      const target = view.getByTestId(testId)
      fireEvent.keyDown(target, { key: ']', code: 'BracketRight', altKey: true })
      fireEvent.keyDown(target, { key: '[', code: 'BracketLeft', altKey: true })
      fireEvent.keyDown(target, { key: 'w', code: 'KeyW', altKey: true })
    }
    expect(onSelect).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    // Modal dialog open -> ignored
    const modal = document.createElement('div')
    modal.setAttribute('role', 'dialog')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    try {
      fireEvent.keyDown(window, { key: ']', code: 'BracketRight', altKey: true })
      fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
      expect(onSelect).not.toHaveBeenCalled()
      expect(onClose).not.toHaveBeenCalled()
      expect(
        documentTabShortcutAction(new KeyboardEvent('keydown', { key: '[', code: 'BracketLeft', altKey: true })),
      ).toBeNull()
    } finally {
      modal.remove()
    }
  })
})

describe('DocumentTabs sessionStorage persistence helpers', () => {
  it('strictly decodes persisted JSON, rejects malformed/mixed payloads, and bounds to max 8', () => {
    expect(decodePersistedDocumentTabs(null)).toBeNull()
    expect(decodePersistedDocumentTabs('')).toBeNull()
    expect(decodePersistedDocumentTabs('{bad json')).toBeNull()
    expect(decodePersistedDocumentTabs('null')).toBeNull()
    expect(decodePersistedDocumentTabs('{"ids":["a"]}')).toBeNull()
    expect(decodePersistedDocumentTabs('[1, "a"]')).toBeNull()
    expect(decodePersistedDocumentTabs('["", "a"]')).toBeNull()
    expect(decodePersistedDocumentTabs('["  ", "a"]')).toBeNull()
    expect(decodePersistedDocumentTabs('[" untrimmed "]')).toBeNull()

    expect(decodePersistedDocumentTabs('["a","b","a"]')).toEqual(['a', 'b'])

    const twelve = Array.from({ length: 12 }, (_, idx) => `doc-${idx + 1}`)
    expect(decodePersistedDocumentTabs(JSON.stringify(twelve))).toEqual(twelve.slice(-MAX_PERSISTED_DOCUMENT_TABS))

    // boundDocumentTabIds preserves priority keepIds while capping to max 8
    const keepFirst = boundDocumentTabIds(twelve, {
      max: MAX_PERSISTED_DOCUMENT_TABS,
      keepIds: new Set(['doc-1', 'doc-2']),
    })
    expect(keepFirst).toHaveLength(MAX_PERSISTED_DOCUMENT_TABS)
    expect(keepFirst).toContain('doc-1')
    expect(keepFirst).toContain('doc-2')
  })

  it('isolates sessionStorage keys by [workspaceId, reportedWorkspaceId, accountId, kind] (zero cross-account reload bleed) and removes empty keys', () => {
    const scopeWikiA: DocumentTabScope = { workspaceId: 'ws-a', reportedWorkspaceId: 'srv-1', accountId: 'acc-1', kind: 'wiki' }
    const scopeWikiB: DocumentTabScope = { workspaceId: 'ws-b', reportedWorkspaceId: 'srv-1', accountId: 'acc-1', kind: 'wiki' }
    const scopeOtherAccount: DocumentTabScope = { workspaceId: 'ws-a', reportedWorkspaceId: 'srv-1', accountId: 'acc-2', kind: 'wiki' }
    const scopeOtherBackend: DocumentTabScope = { workspaceId: 'ws-a', reportedWorkspaceId: 'srv-2', accountId: 'acc-1', kind: 'wiki' }
    const scopeArtA: DocumentTabScope = { workspaceId: 'ws-a', reportedWorkspaceId: 'srv-1', accountId: 'acc-1', kind: 'artifact' }

    writePersistedDocumentTabs(scopeWikiA, ['page-1', 'page-2'])
    writePersistedDocumentTabs(scopeWikiB, ['page-9'])
    writePersistedDocumentTabs(scopeArtA, ['art-1'])

    expect(readPersistedDocumentTabs(scopeWikiA)).toEqual(['page-1', 'page-2'])
    expect(readPersistedDocumentTabs(scopeWikiB)).toEqual(['page-9'])
    expect(readPersistedDocumentTabs(scopeOtherAccount)).toEqual([])
    expect(readPersistedDocumentTabs(scopeOtherBackend)).toEqual([])
    expect(readPersistedDocumentTabs(scopeArtA)).toEqual(['art-1'])

    // Unauthorized/non-member sessions fail closed to null scope
    expect(documentTabScopeFromSession({ kind: 'probing' }, 'wiki')).toBeNull()
    expect(documentTabScopeFromSession(makeSignedOutSession(), 'wiki')).toBeNull()
    expect(documentTabScopeFromSession(makePlayerSession(), 'wiki')).toBeNull()
    expect(readPersistedDocumentTabs(null)).toEqual([])

    // Corrupting one key returns [] without affecting other scopes
    sessionStorage.setItem(documentTabsStorageKey(scopeWikiB), '{"corrupt":true}')
    expect(readPersistedDocumentTabs(scopeWikiB)).toEqual([])
    expect(readPersistedDocumentTabs(scopeWikiA)).toEqual(['page-1', 'page-2'])

    // Empty write deletes the storage entry cleanly
    writePersistedDocumentTabs(scopeWikiA, [])
    expect(sessionStorage.getItem(documentTabsStorageKey(scopeWikiA))).toBeNull()

    // pruneDocumentTabIds preserves referential equality when nothing is pruned
    const open = ['a', 'b', 'c']
    expect(pruneDocumentTabIds(open, new Set(['a', 'b', 'c']))).toBe(open)
    expect(pruneDocumentTabIds(open, new Set(['a']), new Set(['c']))).toEqual(['a', 'c'])

    // nextActiveTabAfterClose aligns selected document with DocumentTabs focus restoration
    expect(nextActiveTabAfterClose(['a', 'b', 'c'], 'a')).toBe('b')
    expect(nextActiveTabAfterClose(['a', 'b', 'c'], 'b')).toBe('c')
    expect(nextActiveTabAfterClose(['a', 'b', 'c'], 'c')).toBe('b')
    expect(nextActiveTabAfterClose(['a'], 'a')).toBeNull()
  })
})

function makeWikiPageFixture(slug: string, title: string) {
  return {
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title,
    summary: `Summary for ${slug}`,
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-20T00:00:00Z',
    updated: '2026-11-24T05:00:00Z',
    revision: 1,
    tags: [],
    backlinkCount: 0,
    outgoingLinkCount: 0,
    sourcesCount: 0,
    hearsayCount: 0,
    sha256: `sha-${slug}`,
  }
}

function makeWikiDetailFixture(slug: string) {
  return {
    ...makeWikiPageFixture(slug, slug),
    detail: {
      bodyMarkdown: `# ${slug}`,
      outgoingLinks: [],
      embeds: [],
      backlinks: [],
      lintFindings: [],
    },
  }
}

function makeArtifactFixture(id: string, title: string) {
  return {
    id,
    revision: 1,
    title,
    summary: `Summary ${title}`,
    format: 'markdown' as const,
    author: 'sangsu',
    created_at: '2026-11-27T05:00:00Z',
    body: { _blob: { sha256: 'a'.repeat(64), bytes: 256 } },
    task_id: null,
    goal_id: null,
  }
}

describe('WikiTab & ArtifactsTab persistence, authoritative pruning, and epoch isolation', () => {
  function setupWikiFetch(options: {
    readonly pages: readonly ReturnType<typeof makeWikiPageFixture>[]
    readonly hasNextPage?: boolean
    readonly pagesUnreadable?: number
    readonly pagesTotal?: number
  }) {
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const op = graphqlOperation(url, init)
      if (op === 'WikiTabIndexQuery') {
        const normalized = normalizeWikiGraphqlFixture({
          data: {
            wikiIndex: {
              pagesTotal: options.pagesTotal ?? options.pages.length,
              pagesReadable: options.pages.length,
              pagesUnreadable: options.pagesUnreadable ?? 0,
              pages: options.pages,
              lint: { totalFindings: 0 },
            },
          },
        }) as { data: { wikiIndex: { pages: { pageInfo: { hasNextPage: boolean } } } } }
        if (options.hasNextPage) {
          normalized.data.wikiIndex.pages.pageInfo.hasNextPage = true
        }
        return new Response(JSON.stringify(normalized), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      if (op === 'WikiPageDetailQuery') {
        const parsed = typeof init?.body === 'string'
          ? (JSON.parse(init.body) as { variables?: { slug?: string } }).variables ?? {}
          : parseGqlVariables(url)
        const slug = typeof parsed.slug === 'string' ? parsed.slug : options.pages[0]?.slug ?? 'missing'
        return new Response(JSON.stringify(normalizeWikiGraphqlFixture({
          data: { wikiPage: makeWikiDetailFixture(slug) },
        })), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      return new Response(JSON.stringify({ data: {} }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    }) as typeof fetch
  }

  // The tabs are stored by an effect that runs after the strip is drawn, so a check that follows
  // a change on screen waits for the stored value too.
  it('persists WikiTab openSlugs across reload for same account, prunes removed docs only on authoritative non-truncated index, and isolates accounts/workspaces/backends', async () => {
    resetAuthStateForTests()
    const sessionA = makeSignedInSession({ accountId: 'acc-alpha', role: 'admin', workspaceId: 'ws-alpha' })
    authSession.value = sessionA
    activeWorkspaceId.value = 'ws-alpha'
    bumpSessionEpoch()
    const scopeA = documentTabScopeFromSession(sessionA, 'wiki')!

    // Seed persisted tabs including one deleted doc ('removed-page')
    writePersistedDocumentTabs(scopeA, ['page-a', 'removed-page', 'page-b'])

    // 1. Truncated index (hasNextPage: true) MUST NOT prune 'removed-page'
    setupWikiFetch({
      pages: [makeWikiPageFixture('page-a', 'Page A'), makeWikiPageFixture('page-b', 'Page B')],
      hasNextPage: true,
      pagesTotal: 3,
    })
    const truncatedView = render(html`
      <${RoutedScreen} screen=${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(truncatedView.queryByTestId('doc-tab-page-a')).not.toBeNull()
      expect(truncatedView.queryByTestId('doc-tab-removed-page')).not.toBeNull()
      expect(truncatedView.queryByTestId('doc-tab-page-b')).not.toBeNull()
    })
    expect(readPersistedDocumentTabs(scopeA)).toContain('removed-page')
    truncatedView.unmount()

    // 2. Authoritative non-truncated index MUST prune 'removed-page' and keep surviving tabs
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    setupWikiFetch({
      pages: [makeWikiPageFixture('page-a', 'Page A'), makeWikiPageFixture('page-b', 'Page B')],
      hasNextPage: false,
      pagesUnreadable: 0,
      pagesTotal: 2,
    })
    const authView = render(html`
      <${RoutedScreen} screen=${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(authView.queryByTestId('doc-tab-page-a')).not.toBeNull()
      expect(authView.queryByTestId('doc-tab-page-b')).not.toBeNull()
      expect(authView.queryByTestId('doc-tab-removed-page')).toBeNull()
    })
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeA)).toEqual(['page-a', 'page-b'])
    })

    // 3. Alt+] cycles from page-a -> page-b; Alt+W closes page-b
    fireEvent.keyDown(window, { key: ']', code: 'BracketRight', altKey: true })
    await waitFor(() => {
      expect(authView.getByTestId('doc-tab-page-b').getAttribute('aria-selected')).toBe('true')
    })
    fireEvent.keyDown(window, { key: 'w', code: 'KeyW', altKey: true })
    await waitFor(() => {
      expect(authView.queryByTestId('doc-tab-page-b')).toBeNull()
    })
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeA)).toEqual(['page-a'])
    })

    // 4. Switching workspace MUST NOT bleed ws-alpha tabs into ws-beta
    await act(async () => {
      selectWorkspace('ws-beta')
    })
    const scopeWsBeta: DocumentTabScope = { workspaceId: 'ws-beta', reportedWorkspaceId: '', accountId: 'acc-alpha', kind: 'wiki' }
    await waitFor(() => {
      expect(authView.queryByTestId('doc-tab-page-a')).not.toBeNull()
    })
    expect(readPersistedDocumentTabs(scopeA)).toEqual(['page-a'])
    expect(readPersistedDocumentTabs(scopeWsBeta)).not.toContain('page-b')
    authView.unmount()

    // 5. Simulated F5 reload (epoch resets to 1): Account B at same epoch & workspace MUST NOT read Account A's tabs!
    writePersistedDocumentTabs(scopeA, ['page-a', 'page-b'])
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    const sessionB = makeSignedInSession({ accountId: 'acc-beta', role: 'admin', workspaceId: 'ws-alpha' })
    authSession.value = sessionB
    activeWorkspaceId.value = 'ws-alpha'
    const scopeB = documentTabScopeFromSession(sessionB, 'wiki')!
    const accBView = render(html`
      <${RoutedScreen} screen=${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(accBView.queryByTestId('doc-tab-page-a')).not.toBeNull()
    })
    expect(accBView.queryByTestId('doc-tab-page-b')).toBeNull()
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeB)).toEqual(['page-a'])
    })
    expect(readPersistedDocumentTabs(scopeA)).toEqual(['page-a', 'page-b'])
    accBView.unmount()
  })

  it('preserves all 8 persisted WikiTab tabs (u1..u8) without auto-selecting or evicting for an unrelated top page auto1, and keeps >8 live tabs in overflow while bounding storage to 8', async () => {
    resetAuthStateForTests()
    const session = makeSignedInSession({ accountId: 'acc-wiki-8', role: 'admin', workspaceId: 'ws-wiki-8' })
    authSession.value = session
    activeWorkspaceId.value = 'ws-wiki-8'
    bumpSessionEpoch()
    const scope = documentTabScopeFromSession(session, 'wiki')!

    const userSlugs = Array.from({ length: 8 }, (_, idx) => `u${idx + 1}`)
    writePersistedDocumentTabs(scope, userSlugs)

    setupWikiFetch({
      pages: [
        makeWikiPageFixture('auto1', 'Auto First Page'),
        ...userSlugs.map((slug, idx) => makeWikiPageFixture(slug, `User Page ${idx + 1}`)),
      ],
      hasNextPage: false,
      pagesUnreadable: 0,
      pagesTotal: 9,
    })

    const view = render(html`
      <${RoutedScreen} screen=${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(view.getByTestId('doc-tab-u1').getAttribute('aria-selected')).toBe('true')
    })

    // auto1 was NOT auto-selected or appended; all 8 restored tabs u1..u8 remain intact in storage & UI
    expect(view.queryByTestId('doc-tab-auto1')).toBeNull()
    expect(view.getByTestId('doc-tabs-overflow-trigger').textContent).toContain('+2')
    expect(readPersistedDocumentTabs(scope)).toEqual(userSlugs)

    // Clicking auto1 explicitly opens it as a 9th live tab without evicting u1 from live tabs,
    // while sessionStorage remains bounded to max 8
    fireEvent.click(view.getByRole('button', { name: /Auto First Page/ }))
    await waitFor(() => {
      expect(view.getByTestId('doc-tab-auto1').getAttribute('aria-selected')).toBe('true')
    })
    expect(view.getByTestId('doc-tab-u1')).toBeTruthy()
    expect(view.getByTestId('doc-tabs-overflow-trigger').textContent).toContain('+3')
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scope)).toHaveLength(MAX_PERSISTED_DOCUMENT_TABS)
      expect(readPersistedDocumentTabs(scope)).toContain('auto1')
    })

    // Closing a focused tab beside the overflow: the page that opens and the focused tab are the same one
    fireEvent.click(view.getByTestId('doc-tab-u1'))
    fireEvent.click(await view.findByTestId('doc-tab-u6'))
    await waitFor(() => {
      expect(view.getByTestId('doc-tab-u6').getAttribute('aria-selected')).toBe('true')
    })
    view.getByTestId('doc-tab-u6').focus()
    fireEvent.keyDown(view.getByTestId('doc-tab-u6'), { key: 'Delete' })
    await waitFor(() => {
      expect(view.queryByTestId('doc-tab-u6')).toBeNull()
      expect(view.getByTestId('doc-tab-u7').getAttribute('aria-selected')).toBe('true')
      expect(document.activeElement).toBe(view.getByTestId('doc-tab-u7'))
    })
    view.unmount()

    // None of the restored pages is in the list, which is read in part or lacks pages the server
    // could not read: a restored tab still opens
    for (const missing of [{ hasNextPage: true }, { pagesUnreadable: 8 }]) {
      resetRelayEnvironmentForTest()
      resourceCache.clearAll()
      writePersistedDocumentTabs(scope, userSlugs)
      setupWikiFetch({ pages: [makeWikiPageFixture('auto1', 'Auto First Page')], pagesTotal: 9, ...missing })
      const partView = render(html`
        <${RoutedScreen} screen=${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)
      await partView.findByRole('button', { name: /Auto First Page/ })
      await waitFor(() => {
        expect(partView.getByTestId('doc-tab-u1').getAttribute('aria-selected')).toBe('true')
      })
      expect(partView.queryByTestId('doc-tab-auto1')).toBeNull()
      expect(readPersistedDocumentTabs(scope)).toEqual(userSlugs)
      partView.unmount()
    }
  })

  it('preserves all 8 persisted ArtifactsTab tabs (u1..u8) without auto-selecting or evicting for an unrelated top artifact auto1', async () => {
    resetAuthStateForTests()
    const session = makeSignedInSession({ accountId: 'acc-art-8', role: 'admin', workspaceId: 'ws-art-8' })
    authSession.value = session
    activeWorkspaceId.value = 'ws-art-8'
    bumpSessionEpoch()
    const scope = documentTabScopeFromSession(session, 'artifact')!

    const autoId = `artifact-${'0'.repeat(32)}`
    const userIds = Array.from({ length: 8 }, (_, idx) => `artifact-${String(idx + 1).repeat(32)}`)
    const allArtifacts = [
      makeArtifactFixture(autoId, 'Auto First Artifact'),
      ...userIds.map((id, idx) => makeArtifactFixture(id, `User Artifact ${idx + 1}`)),
    ]
    writePersistedDocumentTabs(scope, userIds)

    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return new Response(JSON.stringify(makePublishedArtifactsListingGqlEnvelope({
          artifacts: allArtifacts,
          diagnostics: [],
        })), { status: 200, headers: { 'content-type': 'application/json' } })
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const id = String(parseGqlVariables(url).artifactId ?? userIds[0])
        const found = allArtifacts.find((a) => a.id === id) ?? allArtifacts[0]!
        return new Response(JSON.stringify(makePublishedArtifactDocumentGqlEnvelope({
          artifact: found,
          content: `# ${found.title}`,
          revisions: [],
        })), { status: 200, headers: { 'content-type': 'application/json' } })
      }
      return new Response(JSON.stringify({ checks: [], diagnostics: [] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    }) as typeof fetch

    // 1. Cold mount (list loads asynchronously): selects u1, never evicts u1 for auto1
    const coldView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(coldView.getByTestId(`doc-tab-${userIds[0]}`).getAttribute('aria-selected')).toBe('true')
    })
    expect(coldView.queryByTestId(`doc-tab-${autoId}`)).toBeNull()
    expect(coldView.getByTestId('doc-tabs-overflow-trigger').textContent).toContain('+2')
    expect(readPersistedDocumentTabs(scope)).toEqual(userIds)
    coldView.unmount()

    // 2. Warm remount (list already cached in resourceCache): still selects u1 and preserves u1..u8
    const warmView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(warmView.getByTestId(`doc-tab-${userIds[0]}`).getAttribute('aria-selected')).toBe('true')
    })
    expect(warmView.queryByTestId(`doc-tab-${autoId}`)).toBeNull()
    expect(readPersistedDocumentTabs(scope)).toEqual(userIds)
    warmView.unmount()
  })

  it('persists ArtifactsTab openTabIds, skips pruning when diagnostics exist, prunes on authoritative index, isolates accounts, and preserves freshly opened tabs', async () => {
    resetAuthStateForTests()
    const sessionA = makeSignedInSession({ accountId: 'acc-art-a', role: 'admin', workspaceId: 'ws-art' })
    authSession.value = sessionA
    activeWorkspaceId.value = 'ws-art'
    bumpSessionEpoch()
    const scopeA = documentTabScopeFromSession(sessionA, 'artifact')!

    const artA = `artifact-${'1'.repeat(32)}`
    const artB = `artifact-${'2'.repeat(32)}`
    const artGone = `artifact-${'9'.repeat(32)}`
    writePersistedDocumentTabs(scopeA, [artA, artGone, artB])

    let diagnostics: Array<{ readonly file: string; readonly error: string }> = [
      { file: 'corrupt.json', error: 'unreadable' },
    ]
    let allArtifacts = [makeArtifactFixture(artA, 'Alpha Report'), makeArtifactFixture(artB, 'Beta Report')]
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return new Response(JSON.stringify(makePublishedArtifactsListingGqlEnvelope({
          artifacts: allArtifacts,
          diagnostics,
        })), { status: 200, headers: { 'content-type': 'application/json' } })
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const id = String(parseGqlVariables(url).artifactId ?? artA)
        const found = allArtifacts.find((a) => a.id === id) ?? allArtifacts[0]!
        return new Response(JSON.stringify(makePublishedArtifactDocumentGqlEnvelope({
          artifact: found,
          content: `# ${found.title}`,
          revisions: [],
        })), { status: 200, headers: { 'content-type': 'application/json' } })
      }
      return new Response(JSON.stringify({ checks: [], diagnostics: [] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    }) as typeof fetch

    // 1. With diagnostics > 0 (non-authoritative list), artGone MUST NOT be pruned
    const diagView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(diagView.queryByTestId(`doc-tab-${artA}`)).not.toBeNull()
      expect(diagView.queryByTestId(`doc-tab-${artGone}`)).not.toBeNull()
      expect(diagView.queryByTestId(`doc-tab-${artB}`)).not.toBeNull()
    })
    expect(readPersistedDocumentTabs(scopeA)).toContain(artGone)
    diagView.unmount()

    // 2. With diagnostics = [] (authoritative list), artGone MUST be pruned
    resourceCache.clearAll()
    diagnostics = []
    const authView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(authView.queryByTestId(`doc-tab-${artA}`)).not.toBeNull()
      expect(authView.queryByTestId(`doc-tab-${artB}`)).not.toBeNull()
      expect(authView.queryByTestId(`doc-tab-${artGone}`)).toBeNull()
    })
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeA)).toEqual([artA, artB])
    })

    // 3. Switching account while mounted MUST NOT bleed acc-art-a's tabs into acc-art-b's sessionStorage
    const sessionB = makeSignedInSession({ accountId: 'acc-art-b', role: 'admin', workspaceId: 'ws-art' })
    const scopeB = documentTabScopeFromSession(sessionB, 'artifact')!
    await act(async () => {
      authSession.value = sessionB
      bumpSessionEpoch()
    })
    await waitFor(() => {
      expect(authView.queryByTestId(`doc-tab-${artA}`)).not.toBeNull()
      expect(authView.queryByTestId(`doc-tab-${artB}`)).toBeNull()
    })
    expect(readPersistedDocumentTabs(scopeA)).toEqual([artA, artB])
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeB)).toEqual([artA])
    })
    authView.unmount()

    // 4. P1-1 regression: seeding ONLY [artGone] (no entityId/drafts) + authoritative [artA, artB]
    //    must prune artGone while keeping auto-selected artA open in DocumentTabs (no clobber!)
    resourceCache.clearAll()
    writePersistedDocumentTabs(scopeA, [artGone])
    authSession.value = sessionA
    bumpSessionEpoch()
    const onlyGoneView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(onlyGoneView.queryByTestId('document-tabs')).not.toBeNull()
      expect(onlyGoneView.queryByTestId(`doc-tab-${artA}`)).not.toBeNull()
      expect(onlyGoneView.queryByTestId(`doc-tab-${artGone}`)).toBeNull()
    })
    await waitFor(() => {
      expect(readPersistedDocumentTabs(scopeA)).toEqual([artA])
    })
    onlyGoneView.unmount()

    // 5. P1-2 regression: with 8 unsaved dirty artifact drafts, opening a 9th clean artifact
    //    MUST keep the newly clicked 9th tab visible and active (never dropped by stale selectedIdRef)
    resourceCache.clearAll()
    const nineArtifacts = Array.from({ length: 9 }, (_, idx) =>
      makeArtifactFixture(`artifact-${String(idx + 1).repeat(32)}`, `Doc ${idx + 1}`),
    )
    allArtifacts = nineArtifacts
    for (let idx = 0; idx < 8; idx += 1) {
      keepArtifactEdits(nineArtifacts[idx]!.id, { b1: { text: `draft ${idx + 1}`, baseRev: 1 } })
    }
    const art9 = nineArtifacts[8]!
    writePersistedDocumentTabs(scopeA, nineArtifacts.slice(0, 8).map((a) => a.id))
    const nineView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    const doc9Row = await nineView.findByRole('button', { name: /Doc 9/ })
    fireEvent.click(doc9Row)
    await waitFor(() => {
      expect(nineView.getByTestId(`doc-tab-${art9.id}`).getAttribute('aria-selected')).toBe('true')
    })
    nineView.unmount()
    clearAllArtifactEdits()

    // 6. Unauthorized player session writes zero tab entries to sessionStorage
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    bumpSessionEpoch()
    const playerView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artA} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect(playerView.queryByTestId('artifacts-admin-locked')).not.toBeNull()
    })
    expect(documentTabScopeFromSession(authSession.value, 'artifact')).toBeNull()
    playerView.unmount()
  })
})
