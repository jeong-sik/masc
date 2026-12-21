import { act, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
} from '../../test-support/published-artifacts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { isWorldMemoryGraphql, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import { KnowledgeWorkspace } from './index'
import { AtlasIndex } from './memory-atlas-index'
import type { GraphClusterBox } from './memory-graph-model'
import { emptyWorldMemoryScope, WorldMemoryScopePanel } from './world-memory-scope'

vi.mock('uplot', () => {
  class MockUPlot {
    width = 480
    constructor(_opts: unknown, _data: unknown, mount?: HTMLElement) {
      if (mount) {
        const el = document.createElement('div')
        el.className = 'uplot-mock'
        mount.appendChild(el)
      }
    }
    setData(): void {}
    setSize(): void {}
    destroy(): void {}
    static sync(key: string) {
      return { key }
    }
  }
  return { default: MockUPlot }
})

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(normalizeWikiGraphqlFixture(body)), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function parseGraphqlOp(
  input: RequestInfo | URL,
  init?: RequestInit,
): { op: string; vars: Record<string, unknown> } | null {
  const raw = String(input)
  if (!raw.startsWith('/graphql')) return null
  if (typeof init?.body === 'string' && init.body) {
    try {
      const body = JSON.parse(init.body) as { operationName?: unknown; variables?: unknown }
      return {
        op: typeof body.operationName === 'string' ? body.operationName : '',
        vars: body.variables && typeof body.variables === 'object' ? (body.variables as Record<string, unknown>) : {},
      }
    } catch {
      return { op: '', vars: {} }
    }
  }
  const u = new URL(raw, 'http://local')
  let vars: Record<string, unknown> = {}
  const varsRaw = u.searchParams.get('variables')
  if (varsRaw) {
    try {
      const parsed = JSON.parse(varsRaw) as unknown
      if (parsed && typeof parsed === 'object') vars = parsed as Record<string, unknown>
    } catch {
      vars = {}
    }
  }
  return { op: u.searchParams.get('operationName') ?? '', vars }
}

function gqlBoardPostRow(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    postId: 'post-default',
    author: 'alpha',
    title: 'Post Title',
    body: 'Post body',
    origin: null,
    hearth: 'ops',
    postKind: 'HUMAN',
    visibility: 'PUBLIC',
    audience: null,
    pinned: false,
    votes: 0,
    currentVote: null,
    replyCount: 0,
    createdAtIso: '2026-11-26T00:00:00Z',
    updatedAtIso: '2026-11-26T00:00:00Z',
    reactions: [],
    supportedReactionEmojis: [],
    attachments: [],
    metaJson: null,
    closed: null,
    isSignal: true,
    ...overrides,
  }
}

function makeWikiPage(index: number): Record<string, unknown> {
  const slug = `page-${String(index).padStart(2, '0')}`
  return {
    slug,
    title: `Wiki Page ${index}`,
    summary: `Summary ${index}`,
    source: 'OBSERVATION',
    updated: '2026-11-26T00:00:00Z',
    revision: 1,
    tags: [],
    backlinkCount: 0,
    sha256: `sha-${index}`,
    bodyMarkdown: `# Wiki Page ${index}`,
    outgoingLinks: [],
    embeds: [],
    backlinks: [],
    lintFindings: [],
  }
}

function makeArtifact(index: number) {
  const id = `art-${String(index).padStart(2, '0')}`
  return {
    id,
    revision: 1,
    title: `Artifact ${index}`,
    summary: `Summary ${index}`,
    format: 'markdown',
    author: 'alpha',
    created_at: '2026-11-26T00:00:00Z',
    bytes: 128,
    body: { _blob: { sha256: `sha-art-${index}`, bytes: 128 } },
    task_id: null,
    goal_id: null,
  }
}

function dispatchEscape(target: Element, init: KeyboardEventInit = {}): KeyboardEvent {
  const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true, ...init })
  act(() => {
    target.dispatchEvent(event)
  })
  return event
}

describe('Knowledge keyboard Home/End navigation and IME-safe Escape parity', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  let viewportSpy: ReturnType<typeof vi.spyOn>
  let scrollHeightSpy: ReturnType<typeof vi.spyOn>

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests()
    resetRouterForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    viewportSpy = vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('vlist') ? 240 : 0
    })
    // happy-dom does not compute scrollHeight from child inline height, which causes
    // @tanstack/virtual-core getMaxScrollOffset() to clamp scrollToIndex(last) to 0.
    scrollHeightSpy = vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (!this.classList.contains('vlist')) return 0
      const inner = this.firstElementChild instanceof HTMLElement ? this.firstElementChild : null
      return parseFloat(inner?.style.height ?? '') || 0
    })
  })

  afterEach(() => {
    scrollHeightSpy.mockRestore()
    viewportSpy.mockRestore()
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests()
    resetRouterForTests()
    resourceCache.clearAll()
  })

  it('supports Home/End jumping and scrolling on BoardTab plus 2-step IME-safe Escape on 게시판 검색', async () => {
    const posts = Array.from({ length: 40 }, (_, i) => gqlBoardPostRow({
      postId: `p-${i}`,
      title: `Board Post ${i}`,
      body: `Body ${i}`,
      createdAtIso: new Date(Date.UTC(2026, 10, 26, 0, i, 0)).toISOString(),
    }))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlOp(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return jsonResponse({ data: { boardHearths: [] } })
      if (gql?.op === 'BoardTabSubBoardsQuery') {
        return jsonResponse({ data: { boardSubBoards: { __typename: 'BoardSubBoardsReady', subBoards: [] } } })
      }
      if (gql?.op === 'BoardTabPostsQuery') {
        return jsonResponse({
          data: { boardPosts: { hasMore: false, filteredOutCount: 0, signalScanTruncated: false, posts } },
        })
      }
      if (gql?.op === 'BoardTabPostQuery') {
        const picked = posts.find((p) => p.postId === gql.vars.id) ?? posts[0]!
        return jsonResponse({
          data: {
            boardPost: {
              __typename: 'BoardPostFound',
              post: picked,
              comments: [],
              commentPage: { offset: 0, returned: 0, total: 0, nextOffset: null },
              commentContext: [],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.vlist-row').length).toBeGreaterThan(0)
    })
    const vlist = container.querySelector<HTMLElement>('.vlist')!
    expect(vlist.scrollTop).toBe(0)

    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      const lastBtn = container.querySelector<HTMLButtonElement>('.vlist-row[data-index="39"] > button')
      expect(lastBtn?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBeGreaterThan(0)

    // Blur back outside `.vlist` before verifying window Home jump.
    act(() => {
      if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      const firstBtn = container.querySelector<HTMLButtonElement>('.vlist-row[data-index="0"] > button')
      expect(firstBtn?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBe(0)

    // 2-step IME-safe Escape on 게시판 검색
    const search = container.querySelector<HTMLInputElement>('input[aria-label="게시판 검색"]')!
    search.focus()
    fireEvent.input(search, { target: { value: 'Board Post 5' } })
    expect(search.value).toBe('Board Post 5')

    const composingEsc = dispatchEscape(search, { isComposing: true })
    expect(composingEsc.defaultPrevented).toBe(false)
    expect(search.value).toBe('Board Post 5')
    expect(document.activeElement).toBe(search)

    const clearEsc = dispatchEscape(search)
    expect(clearEsc.defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)

    dispatchEscape(search)
    expect(document.activeElement).not.toBe(search)
  })

  it('supports Home/End, external-focus guard, and 2-step Escape on ArtifactsTab', async () => {
    const artifacts = Array.from({ length: 40 }, (_, i) => makeArtifact(i))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts, diagnostics: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: artifacts[0],
          content: '# Artifact 0',
          revisions: [],
        }))
      }
      return jsonResponse({ checks: [] })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.vlist-row').length).toBeGreaterThan(0)
    })
    const vlist = container.querySelector<HTMLElement>('.vlist')!
    const search = container.querySelector<HTMLInputElement>('input[aria-label="아티팩트 검색"]')!

    // Focus coming from outside `.vlist` must not overwrite kbdCursorIndex.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.vlist-row[data-index="1"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    const row0Btn = container.querySelector<HTMLButtonElement>('.vlist-row[data-index="0"] > button')!
    act(() => {
      fireEvent.focus(row0Btn, { relatedTarget: search })
    })
    expect(container.querySelector('.vlist-row[data-index="1"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    // In-list focus transfer syncs kbdCursorIndex.
    const row1Btn = container.querySelector<HTMLButtonElement>('.vlist-row[data-index="1"] > button')!
    act(() => {
      fireEvent.focus(row0Btn, { relatedTarget: row1Btn })
    })
    expect(row0Btn.getAttribute('data-kbd-cursor')).toBe('true')

    act(() => {
      search.focus()
      search.blur()
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.vlist-row[data-index="39"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBeGreaterThan(0)

    act(() => {
      if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.vlist-row[data-index="0"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBe(0)

    search.focus()
    fireEvent.input(search, { target: { value: 'Artifact 12' } })
    expect(dispatchEscape(search, { keyCode: 229 }).defaultPrevented).toBe(false)
    expect(search.value).toBe('Artifact 12')

    expect(dispatchEscape(search).defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)

    dispatchEscape(search)
    expect(document.activeElement).not.toBe(search)
  })

  it('supports Home/End on WikiTab and 2-step IME-safe Escape on Wiki 검색', async () => {
    const pages = Array.from({ length: 40 }, (_, i) => makeWikiPage(i))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlOp(input, init)
      if (gql?.op === 'WikiTabIndexQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: pages.length,
              pagesReadable: pages.length,
              pagesUnreadable: 0,
              pages,
              unreadablePages: [],
              tags: [],
              lint: {
                totalFindings: 0,
                logHoleSuppressed: false,
                orphans: [],
                counts: [],
                duplicateTitleCandidates: [],
                findings: [],
              },
            },
          },
        })
      }
      if (gql?.op === 'WikiPageDetailQuery') {
        return jsonResponse({ data: { wikiPage: pages[0] } })
      }
      if (gql?.op === 'WikiSearchQuery') {
        return jsonResponse({
          data: {
            wikiSearch: {
              query: String(gql.vars.query ?? ''),
              limit: 30,
              results: [{
                score: 1,
                matchTier: 'WHOLE_QUERY',
                snippets: [{ line: 1, text: 'match snippet' }],
                page: pages[0],
              }],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.vlist-row').length).toBeGreaterThan(0)
    })
    const vlist = container.querySelector<HTMLElement>('.vlist')!

    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.vlist-row[data-index="39"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBeGreaterThan(0)

    act(() => {
      if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.vlist-row[data-index="0"] > button')?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    expect(vlist.scrollTop).toBe(0)

    // Submit a wiki search, verify IME Escape ignored, 1st Escape clears & closes results, 2nd Escape blurs.
    const search = container.querySelector<HTMLInputElement>('input[aria-label="Wiki 검색"]')!
    search.focus()
    fireEvent.input(search, { target: { value: 'Wiki Page 0' } })
    fireEvent.submit(search.closest('form')!)
    await vi.waitFor(() => {
      expect(container.querySelector('.kn-search-results')).not.toBeNull()
    })

    expect(dispatchEscape(search, { isComposing: true }).defaultPrevented).toBe(false)
    expect(search.value).toBe('Wiki Page 0')
    expect(container.querySelector('.kn-search-results')).not.toBeNull()

    expect(dispatchEscape(search).defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    await vi.waitFor(() => {
      expect(container.querySelector('.kn-search-results')).toBeNull()
    })
    expect(document.activeElement).toBe(search)

    dispatchEscape(search)
    expect(document.activeElement).not.toBe(search)
  })

  it('supports 2-step IME-safe Escape on MemoryTab Claim 검색', async () => {
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_796_200_000 }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          ...envelope,
          data: {
            source: 'world_memory_db',
            ledger_state: 'available',
            claims: [{
              claim_id: 'claim-1',
              claim: 'Alpha fact',
              category: 'fact',
              stage: 'canonical',
              supporting_keepers: ['alpha'],
            }],
          },
        }))
      }
      return jsonResponse({ ...envelope, data: { range: { window: '24h' }, revisions: [] } })
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    fireEvent.click(await within(container).findByRole('button', { name: 'Dive · 관계와 상세' }))
    const search = await within(container).findByRole('searchbox', { name: 'Claim 검색' }) as HTMLInputElement
    search.focus()
    fireEvent.input(search, { target: { value: 'Alpha' } })
    expect(search.value).toBe('Alpha')

    expect(dispatchEscape(search, { isComposing: true }).defaultPrevented).toBe(false)
    expect(search.value).toBe('Alpha')
    expect(document.activeElement).toBe(search)

    expect(dispatchEscape(search).defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)

    dispatchEscape(search)
    expect(document.activeElement).not.toBe(search)
  })

  it('clears AtlasIndex search on first Escape without closing, then bubbles empty Escape to parent', () => {
    const clusters: GraphClusterBox[] = Array.from({ length: 8 }, (_, i) => ({
      id: `c-${i}`,
      label: `Cluster ${i}`,
      subtitle: `Sub ${i}`,
      tone: 'ok',
      pendingMolt: false,
      x: 0,
      y: 0,
      w: 100,
      h: 100,
      nodeIds: [`n-${i}`],
    }))
    const onParentEscape = vi.fn()
    render(html`
      <div onKeyDown=${(e: KeyboardEvent) => { if (isDismissEscape(e)) onParentEscape() }}>
        <${AtlasIndex} clusters=${clusters} onEnter=${vi.fn()} onShowMap=${vi.fn()} />
      </div>
    `, { container })

    const search = container.querySelector<HTMLInputElement>('input.mg-atlas-index-search')!
    search.focus()
    fireEvent.input(search, { target: { value: 'Cluster 7' } })
    expect(container.querySelectorAll('.mg-atlas-index-item')).toHaveLength(1)

    // Composing Escape is ignored.
    expect(dispatchEscape(search, { isComposing: true }).defaultPrevented).toBe(false)
    expect(search.value).toBe('Cluster 7')
    expect(onParentEscape).toHaveBeenCalledTimes(0)

    // 1st Escape clears query and stops propagation so parent stays open.
    expect(dispatchEscape(search).defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    expect(onParentEscape).toHaveBeenCalledTimes(0)

    // 2nd Escape on empty query bubbles to parent handler.
    const bubbleEsc = dispatchEscape(search)
    expect(bubbleEsc.defaultPrevented).toBe(false)
    expect(onParentEscape).toHaveBeenCalledTimes(1)
  })

  it('clears WorldMemoryScopePanel search on first Escape without closing, then bubbles empty Escape to close picker', () => {
    const bundles = Array.from({ length: 10 }, (_, i) => ({
      id: `bundle-${i}`,
      label: `Bundle ${String(i).padStart(2, '0')}`,
      nodeCount: 1,
    }))
    const keepers = [{ id: 'alpha', claimCount: 10 }]

    render(html`
      <${WorldMemoryScopePanel}
        scope=${emptyWorldMemoryScope}
        onChange=${vi.fn()}
        categories=${[{ category: 'fact', count: 10 }]}
        bundles=${bundles}
        keepers=${keepers}
        projection=${null}
      />
    `, { container })

    const trigger = container.querySelector<HTMLButtonElement>('[data-testid="world-scope-bundles"]')!
    fireEvent.click(trigger)
    const search = container.querySelector<HTMLInputElement>('input.mg-search-input')!
    search.focus()
    fireEvent.input(search, { target: { value: 'Bundle 09' } })
    expect(search.value).toBe('Bundle 09')

    // Composing Escape is ignored.
    dispatchEscape(search, { isComposing: true })
    expect(search.value).toBe('Bundle 09')
    expect(container.querySelector('[data-testid="world-scope-bundles-choices"]')).not.toBeNull()

    // 1st Escape clears query without closing picker.
    const firstEsc = dispatchEscape(search)
    expect(firstEsc.defaultPrevented).toBe(true)
    expect(search.value).toBe('')
    expect(container.querySelector('[data-testid="world-scope-bundles-choices"]')).not.toBeNull()

    // 2nd Escape on empty query bubbles to picker handler, closes picker, restores focus to trigger.
    dispatchEscape(search)
    expect(container.querySelector('[data-testid="world-scope-bundles-choices"]')).toBeNull()
    expect(document.activeElement).toBe(trigger)
  })
})
