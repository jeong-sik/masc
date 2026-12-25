import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { act, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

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
import { decodeWorldDiff } from './types'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests, setTimeWindow } from '../../core/time-window'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { resetRouterForTests, resolveRoute } from '../../routes/router'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { isWorldMemoryGraphql, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
  parseGqlVariables,
} from '../../test-support/published-artifacts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { viewportWidth } from '../../shell/shell-state'
import {
  KnowledgeWorkspace,
  buildMemoryFlowSeries,
  buildMemoryRecoveryPayload,
  buildWorldMemoryDiffUrl,
  foldSuccessionChains,
  partitionReactions,
  preloadKnowledgeSubroute,
  type BoardPostItem,
} from './index'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(normalizeWikiGraphqlFixture(body)), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function gqlBoardHearths(hearths: readonly { name: string; count: number }[] = []): Response {
  return jsonResponse({ data: { boardHearths: hearths } })
}

function gqlBoardSubBoards(
  subBoards: readonly {
    subBoardId: string
    slug: string
    name: string
    description: string
    access: 'OPEN' | 'MEMBERS_ONLY' | 'OWNER_ONLY'
    postCount: number
  }[] = [],
): Response {
  return jsonResponse({
    data: {
      boardSubBoards: {
        __typename: 'BoardSubBoardsReady',
        subBoards,
      },
    },
  })
}

function gqlBoardSubBoardsUnavailable(detail: string): Response {
  return jsonResponse({
    data: {
      boardSubBoards: {
        __typename: 'BoardSubBoardsUnavailable',
        detail,
      },
    },
  })
}

function gqlBoardPostRow(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    postId: 'post-default',
    author: 'sangsu',
    title: 'Post Title',
    body: 'Post body',
    origin: null,
    hearth: null,
    postKind: 'HUMAN',
    visibility: 'PUBLIC',
    audience: null,
    pinned: false,
    votes: 0,
    currentVote: null,
    replyCount: 0,
    createdAtIso: '2026-11-24T05:00:00Z',
    updatedAtIso: '2026-11-24T05:00:00Z',
    reactions: [],
    supportedReactionEmojis: [],
    attachments: [],
    metaJson: null,
    closed: null,
    successionChainRootId: null, chainDepth: 0, isSignal: true,
    ...overrides,
  }
}

function gqlBoardPosts(
  posts: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  return jsonResponse({
    data: {
      boardPosts: {
        hasMore: false,
        filteredOutCount: 0,
        signalScanTruncated: false,
        posts,
        ...overrides,
      },
    },
  })
}

function gqlBoardCommentRow(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    commentId: 'cmt-default',
    postId: 'post-default',
    parentId: null,
    author: 'keeper',
    content: '',
    createdAtIso: '2026-11-25T01:00:00Z',
    votes: 0,
    currentVote: null,
    reactions: [],
    attachments: [],
    audience: null,
    ...overrides,
  }
}

function gqlBoardPostFound(
  post: Record<string, unknown>,
  comments: readonly Record<string, unknown>[] = [],
  opts: {
    readonly commentPage?: { offset: number; returned: number; total: number; nextOffset: number | null }
    readonly commentContext?: readonly Record<string, unknown>[]
  } = {},
): Response {
  const commentPage = opts.commentPage ?? {
    offset: 0,
    returned: comments.length,
    total: comments.length,
    nextOffset: null,
  }
  return jsonResponse({
    data: {
      boardPost: {
        __typename: 'BoardPostFound',
        post,
        comments,
        commentPage,
        commentContext: (opts.commentContext ?? []).map((comment) => ({ comment })),
      },
    },
  })
}

function gqlBoardPostNotFound(postId: string): Response {
  return jsonResponse({
    data: {
      boardPost: {
        __typename: 'BoardPostNotFound',
        postId,
      },
    },
  })
}

function gqlBoardPostInvalidPage(detail: string): Response {
  return jsonResponse({
    data: {
      boardPost: {
        __typename: 'BoardPostInvalidPage',
        detail,
      },
    },
  })
}

function gqlBoardPostUnavailable(detail: string): Response {
  return jsonResponse({
    data: {
      boardPost: {
        __typename: 'BoardPostUnavailable',
        detail,
      },
    },
  })
}

function gqlWikiRow(slug: string, overrides: Record<string, unknown> = {}) {
  return {
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title: `Title of ${slug}`,
    summary: '',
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
    ...overrides,
  }
}

function gqlWikiIndex(
  pages: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  const tagNames = [...new Set(pages.flatMap((page) => Array.isArray(page.tags) ? page.tags as string[] : []))]
  return jsonResponse({
    data: {
      wikiIndex: {
        pagesTotal: pages.length,
        pagesReadable: pages.length,
        pagesUnreadable: 0,
        pages: {
          totalCount: pages.length,
          edges: pages.map((node) => ({ cursor: `cursor-${String(node.slug)}`, node })),
          pageInfo: {
            hasNextPage: false,
            hasPreviousPage: false,
            startCursor: pages.length > 0 ? `cursor-${String(pages[0]?.slug)}` : null,
            endCursor: pages.length > 0 ? `cursor-${String(pages[pages.length - 1]?.slug)}` : null,
          },
        },
        tags: tagNames.map((tag) => ({ tag, count: pages.filter((page) => Array.isArray(page.tags) && (page.tags as string[]).includes(tag)).length })),
        sources: ['DIRECT_EXPERIENCE', 'RESEARCH', 'EXPERIMENT', 'OBSERVATION'].map((source) => ({
          source,
          count: pages.filter((page) => page.source === source).length,
        })),
        unreadablePages: [],
        lint: gqlWikiIndexLint(),
        ...overrides,
      },
    },
  })
}

function gqlWikiPage(slug: string, overrides: Record<string, unknown> = {}): Response {
  const {
    bodyMarkdown,
    outgoingLinks,
    embeds,
    backlinks,
    lintFindings,
    detail,
    ...common
  } = overrides
  return jsonResponse({
    data: {
      wikiPage: {
        id: btoa(`WikiPage:${slug}`),
        slug,
        file: `${slug}.md`,
        title: `Title of ${slug}`,
        summary: '',
        source: 'OBSERVATION',
        author: 'librarian',
        created: '2026-11-20T00:00:00Z',
        updated: '2026-11-24T05:00:00Z',
        revision: 1,
        tags: [],
        sha256: `sha-${slug}`,
        ...common,
        detail: {
          bodyMarkdown: bodyMarkdown ?? `Body of ${slug}`,
          outgoingLinks: outgoingLinks ?? [],
          embeds: embeds ?? [],
          backlinks: backlinks ?? [],
          lintFindings: lintFindings ?? [],
          ...(detail as Record<string, unknown> | undefined),
        },
      },
    },
  })
}

function gqlWikiIndexLint(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    totalFindings: 0,
    logHoleSuppressed: false,
    orphans: [],
    counts: [],
    duplicateTitleCandidates: [],
    findings: [],
    ...overrides,
  }
}

function gqlWikiLint(overrides: Record<string, unknown> = {}): Response {
  return jsonResponse({
    data: {
      wikiLint: {
        pagesTotal: 0,
        pagesUnreadable: 0,
        logHoleSuppressed: false,
        logUnknownAction: 0,
        logUnreadableLine: 0,
        counts: [],
        duplicateTitleCandidates: [],
        findings: [],
        ...overrides,
      },
    },
  })
}

function gqlWikiLog(
  entries: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  return jsonResponse({
    data: {
      wikiLog: {
        totalLines: entries.length,
        unknownAction: 0,
        unreadableLine: 0,
        limit: 100,
        entries,
        ...overrides,
      },
    },
  })
}

function gqlWikiSearch(
  results: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  return jsonResponse({
    data: {
      wikiSearch: {
        query: '',
        limit: 30,
        results,
        ...overrides,
      },
    },
  })
}

async function selectWikiView(container: HTMLElement, view: string) {
  await vi.waitFor(() => {
    const selector = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')
    expect(selector).not.toBeNull()
    selector!.value = view
    selector!.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

async function flushUi(rounds = 6): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
  }
}

describe('workspaces/knowledge', () => {
  it('keeps the world diff when its retrieval history cannot be observed', () => {
    const counts = { added: 2 }
    const unavailable = decodeWorldDiff({
      counts,
      retrieval_heat: { status: 'incomplete', failed_event_sources: 1 },
    })
    expect(unavailable).toMatchObject({
      ok: true, value: { counts: { added: 2 }, retrievalHeat: null },
    })
    const complete = decodeWorldDiff({
      counts,
      retrieval_heat: { status: 'complete', hot: 0, warm: 0, cold: 0, never_retrieved: 2, total_events: 0 },
    })
    expect(complete).toMatchObject({
      ok: true, value: { retrievalHeat: { neverRetrieved: 2, totalEvents: 0 } },
    })
  })

  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  const readState = () => container.querySelector<HTMLElement>('[data-testid="read-state"]')
  const rereadButton = () => readState()!.querySelector('button')!
  const hearthSelect = () => container.querySelector<HTMLSelectElement>('select.kn-hearth-select')!
  const pickHearth = async (name: string) => {
    await act(async () => {
      hearthSelect().value = name
      hearthSelect().dispatchEvent(new Event('change', { bubbles: true }))
    })
    await flushUi()
  }

  beforeAll(async () => {
    await Promise.all([
      preloadKnowledgeSubroute('wiki'),
      preloadKnowledgeSubroute('artifacts'),
      preloadKnowledgeSubroute('memory'),
    ])
  })

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
      width: 600,
      height: 480,
      top: 0,
      left: 0,
      bottom: 480,
      right: 600,
      x: 0,
      y: 0,
      toJSON() {
        return {}
      },
    } as DOMRect)
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests('24h')
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  it('Board enforces Signal-only default, folds Succession Chains, collapses zero-count emojis behind [+☺], and bounds DOM < 1,200 on 250 posts', async () => {
    const p1: BoardPostItem = {
      id: 'p-old', title: 'Old Spec', body: 'v1', author: 'sangsu', originatingTurn: null, keeperAuthored: false, hearth: 'arch', postKind: 'direct',
      visibility: 'internal', pinned: false, votes: 2, currentVote: null, commentCount: 0,
      createdAt: '2026-11-23T00:00:00Z', updatedAt: '2026-11-23T00:00:00Z', tags: [],
      reactions: [], supportedReactionEmojis: ['👍', '🔥', '👀'], attachments: [], typedMedia: [],
      closed: { closedBy: 'sangsu', closedAt: '2026-11-24T00:00:00Z', successorId: 'p-new', summary: 'Superseded by v2' },
      successionChainRootId: 'p-old', chainDepth: 0, isSignal: true,
    }
    const p2: BoardPostItem = {
      ...p1, id: 'p-new', title: 'New Spec', body: 'v2', closed: null, chainDepth: 1,
      reactions: [
        { emoji: '👍', count: 3, reacted: true },
        { emoji: '🔥', count: 0, reacted: false },
        { emoji: '👀', count: 0, reacted: false },
      ],
    }
    const other: BoardPostItem = { ...p1, id: 'p-other', title: 'Another Spec' }
    const single: BoardPostItem = { ...p2, id: 'p-single', successionChainRootId: null, chainDepth: 0 }
    const folded = foldSuccessionChains([p1, single, p2, other])
    expect(folded.map((entry) => entry.head.id)).toEqual(['p-single', 'p-new'])
    expect(folded[1]!.predecessors.map((x) => x.id)).toEqual(['p-old', 'p-other'])

    // A closed post older than the ones the server reads chains from has no chain; its successor may have one.
    const beforeChains: BoardPostItem = { ...p1, id: 'p-older', successionChainRootId: null, closed: { ...p1.closed!, successorId: 'p-old' } }
    const joined = foldSuccessionChains([p2, p1, beforeChains])
    expect(joined.map((entry) => [entry.head.id, entry.predecessors.map((x) => x.id)])).toEqual([['p-new', ['p-old', 'p-older']]])
    const ring = ['p-a', 'p-b'].map((id, i): BoardPostItem =>
      ({ ...beforeChains, id, closed: { ...p1.closed!, successorId: i === 0 ? 'p-b' : 'p-a' } }))
    expect(foldSuccessionChains(ring).map((entry) => entry.head.id)).toEqual(['p-a', 'p-b'])

    const parts = partitionReactions(p2.reactions, p2.supportedReactionEmojis)
    expect(parts.active.map((r) => r.emoji)).toEqual(['👍'])
    expect(parts.collapsedZero).toEqual(['🔥', '👀'])

    // Render 250 posts to verify VirtualList DOM bound & zero-count emoji collapse
    const rawPosts = Array.from({ length: 250 }, (_, i) => gqlBoardPostRow({
      postId: `post-${i}`,
      title: i === 0 ? 'Approved task rollout summary' : i === 1 ? 'Other feed traffic' : `Post #${i}`,
      body: `Body for post ${i}`,
      author: 'code-reviewer-sister',
      origin: i === 0 ? { turnRef: null, source: 'masc_board_post' } : null,
      hearth: 'engineering',
      postKind: 'HUMAN',
      successionChainRootId: null, chainDepth: 0, isSignal: i !== 1,
      votes: 4,
      replyCount: 0,
      createdAtIso: '2026-11-24T05:00:00Z',
      updatedAtIso: '2026-11-24T05:00:00Z',
      reactions: [
        { emoji: '👍', count: 4, reacted: false },
        { emoji: '🔥', count: 0, reacted: false },
        { emoji: '🎉', count: 0, reacted: false },
        { emoji: '👀', count: 0, reacted: false },
      ],
      supportedReactionEmojis: ['👍', '🔥', '🎉', '👀'],
    }))

    const manyHearths = [
      { name: 'engineering', count: 250 },
      ...Array.from({ length: 12 }, (_, idx) => ({ name: `topic-${idx + 1}`, count: 20 - idx })),
    ]
    const reactCalls: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths(manyHearths)
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts(rawPosts)
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-0') {
        return gqlBoardPostFound(rawPosts[0]!, [])
      }
      if (url === '/api/v1/board/reactions' && init?.method === 'POST') {
        reactCalls.push(JSON.parse(String(init.body)))
        return jsonResponse({ target_type: 'post', target_id: 'post-0', user_id: 'op', emoji: '🔥', reacted: true, summary: [] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    expect(container.textContent).toContain('Approved task rollout summary')
    expect(container.textContent).not.toContain('Other feed traffic')

    const authored = [...container.querySelectorAll('.kn-badge')]
      .filter((badge) => badge.textContent === 'Keeper 작성')
    expect(authored).toHaveLength(1)
    expect(authored.filter((badge) => badge.closest('.kn-board-row'))).toHaveLength(0)

    // DOM bound < 1,200 nodes even with 250 posts!
    const totalDomNodes = container.querySelectorAll('*').length
    expect(totalDomNodes).toBeLessThan(1200)

    // Zero-count emojis are collapsed behind [+☺] trigger (only 👍 is inline!)
    const reactionBar = container.querySelector('.kn-reactions')!
    expect(reactionBar.textContent).toContain('👍')
    expect(reactionBar.textContent).toContain('+☺')
    expect(reactionBar.textContent).not.toContain('🔥')
    expect(reactionBar.textContent).not.toContain('🎉')

    // Clicking [+☺] reveals collapsed emojis and sends reaction POST
    const triggerBtn = reactionBar.querySelector('button[aria-label="반응 추가"]') as HTMLButtonElement
    triggerBtn.click()
    await flushUi(2)
    expect(container.querySelector('.kn-react-picker')!.textContent).toContain('🔥')
    triggerBtn.focus()
    triggerBtn.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await flushUi(2)
    expect(container.querySelector('.kn-react-picker')).toBeNull()
    expect(document.activeElement).toBe(triggerBtn)
    expect(reactCalls).toEqual([])

    triggerBtn.click()
    await flushUi(2)
    const fireBtn = [...container.querySelectorAll('.kn-react-picker button')].find((b) =>
      b.textContent?.trim() === '🔥',
    ) as HTMLButtonElement
    fireBtn.click()
    await flushUi()
    expect(reactCalls).toEqual([{ target_type: 'post', target_id: 'post-0', emoji: '🔥' }])
  })

  it('opens a legacy Board deep link even when the post is outside the current feed', async () => {
    const post = gqlBoardPostRow({ postId: 'archived-1', title: 'Archived post title', body: 'Direct lookup', author: 'librarian' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') {
        return gqlBoardPosts([gqlBoardPostRow({ postId: 'feed-1', title: 'Recent feed post', body: 'Direct lookup', author: 'librarian' })])
      }
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'archived-1') {
        return gqlBoardPostFound(post, [])
      }
      return jsonResponse({})
    }) as typeof fetch

    const route = resolveRoute('#board?post=archived-1')
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute=${route.subroute} entityId=${route.entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    expect(container.querySelector('h2.kn-heading')?.textContent).toBe('Archived post title')
  })

  it('lists every Hearth, and keeps a picked Hearth that leaves the list', async () => {
    const post = gqlBoardPostRow({ postId: 'post-a', title: 'Post A', body: 'Body A', author: 'sangsu', hearth: 'arch', votes: 1, replyCount: 0, createdAtIso: '2026-11-24T05:00:00Z' })
    const hearths = [
      { name: 'eng', count: 30 },
      ...Array.from({ length: 6 }, (_, idx) => ({ name: `topic-${idx + 1}`, count: 20 - idx })),
      { name: 'arch', count: 1 },
    ]
    const label = (h: { name: string; count: number }) => `${h.name}:#${h.name} (${h.count})`
    let hearthReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') {
        hearthReads += 1
        return gqlBoardHearths(hearthReads === 1 ? hearths : hearths.filter((h) => h.name !== 'arch'))
      }
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    const options = () => [...hearthSelect().options].map((option) => `${option.value}:${option.textContent!.trim()}`)
    expect(options()).toEqual([':전체 Hearth', ...hearths.map(label)])

    await pickHearth('arch')
    expect(hearthReads).toBe(2)
    expect(options()).toEqual([':전체 Hearth', 'arch:arch', ...hearths.filter((h) => h.name !== 'arch').map(label)])
    expect(hearthSelect().value).toBe('arch')

    await pickHearth('')
    expect(hearthSelect().value).toBe('')
  })

  it.each([false, true])('a phone says the 200 cap in its search, and keeps the feed note for a skipped scan only (skipped: %s)', async (skipped) => {
    const width = viewportWidth.value
    try {
      const post = gqlBoardPostRow({ postId: 'post-a', title: 'Post A', body: 'Body A', author: 'sangsu', hearth: 'arch', votes: 1, replyCount: 0, createdAtIso: '2026-11-24T05:00:00Z' })
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const gql = parseGraphqlRequest(input, init)
        if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
        if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
        if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post], { hasMore: true, filteredOutCount: 14, signalScanTruncated: skipped })
        return jsonResponse({})
      }) as typeof fetch
      const note = () => container.querySelector('[role="note"]')?.textContent ?? null

      viewportWidth.value = 428
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(container.textContent).toContain('Post A')
      if (skipped) expect(note()).toContain('신호 필터가 오래된 글 일부를 건너뛰었을 수 있습니다.')
      else expect(note()).toBeNull()
      const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
      expect(search.placeholder).toBe('최근 200건에서 검색…')
      // A search that finds nothing says where it looked.
      await act(async () => { fireEvent.input(search, { target: { value: 'no such post' } }) })
      await flushUi()
      expect(container.textContent).toContain('최근 200건 안에 맞는 글이 없습니다.')
      await act(async () => { fireEvent.input(search, { target: { value: '' } }) })

      await act(async () => { viewportWidth.value = 1440 })
      expect(container.querySelector<HTMLInputElement>('input[type="search"]')!.placeholder).toBe('제목, 본문, 작성자 검색…')
      expect(note()).toContain(skipped ? '신호 필터가 오래된 글 일부를 건너뛰었을 수 있습니다.' : '200건까지만 표시합니다.')
      expect(note()).toContain('숨긴 글 14건')
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  it('the Board search keeps the posts that hold every word, in any order and in any field', async () => {
    const posts = [
      gqlBoardPostRow({ postId: 'both', title: 'Deploy finished', body: 'The report is below' }),
      gqlBoardPostRow({ postId: 'one', title: 'Deploy planned', body: 'Not started' }),
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts(posts)
      return jsonResponse({})
    }) as typeof fetch
    const titles = () => [...container.querySelectorAll('.kn-board-row .kn-row-title')].map((title) => title.textContent?.trim())

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    expect(titles()).toEqual(['Deploy finished', 'Deploy planned'])

    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    await act(async () => { fireEvent.input(search, { target: { value: 'report deploy' } }) })
    await flushUi()
    expect(titles()).toEqual(['Deploy finished'])
  })

  it.each([false, true])('shows absence for a Board deep link with BoardPostNotFound (cached post: %s)', async (cachedPost) => {
    const post = gqlBoardPostRow({ postId: 'post-missing', title: 'Stale Board title', body: 'Stale content', author: 'librarian' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts(cachedPost ? [post] : [])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-missing') return gqlBoardPostNotFound('post-missing')
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId="post-missing" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    expect(container.textContent).toContain('게시글을 찾지 못했습니다.')
    expect(container.querySelector('h2.kn-heading')).toBeNull()
    expect(container.textContent).not.toContain('게시글 상세/댓글 조회 실패')
  })

  it('Board resets reply draft and parent reply target when switching posts and supports Cmd+Enter reply submit', async () => {
    const commentPosts: unknown[] = []
    const detailReads: string[] = []
    let settleReply!: (response: Response) => void
    const pendingReply = new Promise<Response>((resolve) => { settleReply = resolve })
    const postA = gqlBoardPostRow({ postId: 'post-a', title: 'Post A', body: 'Body A', author: 'sangsu', hearth: 'arch', votes: 1, replyCount: 1, createdAtIso: '2026-11-24T05:00:00Z' })
    const postB = gqlBoardPostRow({ postId: 'post-b', title: 'Post B', body: 'Body B', author: 'dreamer', hearth: 'arch', votes: 1, replyCount: 0, createdAtIso: '2026-11-24T05:01:00Z' })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/tools/masc_board_comment' && init?.method === 'POST') {
        commentPosts.push(JSON.parse(String(init.body)))
        return pendingReply
      }
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([postA, postB])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-a') {
        detailReads.push('post-a')
        return gqlBoardPostFound(postA, [
          gqlBoardCommentRow({ commentId: 'cmt-a1', postId: 'post-a', author: 'sangsu', content: 'First comment', createdAtIso: '2026-11-24T05:05:00Z', votes: 0 }),
        ])
      }
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-b') {
        detailReads.push('post-b')
        return gqlBoardPostFound(postB, [])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    // Click 답글 on Post A's comment and type a draft
    const replyTargetBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === '답글') as HTMLButtonElement
    replyTargetBtn.click()
    await flushUi(2)
    expect(container.textContent).toContain('cmt-a1')

    const textarea = container.querySelector('textarea.kn-textarea--reply') as HTMLTextAreaElement
    textarea.value = 'Draft for post A'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)

    // Switch to Post B -> replyParentId and replyText MUST reset cleanly
    const postBBtn = [...container.querySelectorAll('button.kn-board-row')].find((b) => b.textContent?.includes('Post B')) as HTMLButtonElement
    postBBtn.click()
    await flushUi()

    expect(container.textContent).not.toContain('cmt-a1')
    const textareaAfter = container.querySelector('textarea.kn-textarea--reply') as HTMLTextAreaElement
    expect(textareaAfter.value).toBe('')

    // Submit reply on Post B with Cmd+Enter (and verify IME composing Cmd+Enter is ignored)
    textareaAfter.value = 'Reply on Post B'
    textareaAfter.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    textareaAfter.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', metaKey: true, isComposing: true, bubbles: true }))
    await flushUi(2)
    expect(commentPosts).toHaveLength(0)

    textareaAfter.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true }))
    await flushUi()
    expect(commentPosts).toEqual([{ post_id: 'post-b', author: 'acct-admin-1', content: 'Reply on Post B' }])

    const postARow = [...container.querySelectorAll<HTMLButtonElement>('button.kn-board-row')].find((btn) => btn.textContent?.includes('Post A'))!
    postARow.click()
    await flushUi()
    const newDraft = container.querySelector<HTMLTextAreaElement>('textarea.kn-textarea--reply')!
    newDraft.value = 'Keep this new draft'
    newDraft.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    const readsBeforeReceipt = detailReads.length
    settleReply(jsonResponse({ ok: true, message: JSON.stringify({ id: 'c-b', post_id: 'post-b' }) }, 201))
    await flushUi()
    expect(newDraft.value).toBe('Keep this new draft')
    expect(detailReads).toHaveLength(readsBeforeReceipt)
  })

  it('Board keeps the open post and the reply being typed when the new list does not hold the post', async () => {
    const postA = gqlBoardPostRow({ postId: 'post-a', title: 'Post A', body: 'Body A' })
    const postB = gqlBoardPostRow({ postId: 'post-b', title: 'Post B', body: 'Body B' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts(gql.vars.sortBy === 'HOT' ? [postA] : [postA, postB])
      if (gql?.op === 'BoardTabPostQuery') return gqlBoardPostFound(gql.vars.id === 'post-b' ? postB : postA, [])
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const rows = () => [...container.querySelectorAll<HTMLButtonElement>('button.kn-board-row')]
    fireEvent.click(rows().find((row) => row.textContent?.includes('Post B'))!)
    await flushUi()
    fireEvent.input(container.querySelector('textarea.kn-textarea--reply')!, { target: { value: 'Reply to post B' } })
    await flushUi(2)

    fireEvent.change(container.querySelector('select[aria-label="정렬 기준"]')!, { target: { value: 'hot' } })
    await flushUi()
    expect(rows().map((row) => row.textContent)).toEqual([expect.stringContaining('Post A')])
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body B')
    expect(container.querySelector<HTMLTextAreaElement>('textarea.kn-textarea--reply')!.value).toBe('Reply to post B')
  })

  it('Board lets Workers post/comment/vote/react using session.accountId while hiding Admin Pin/Delete and reacting to observer updates', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-worker-42' })
    const fetchedUrls: string[] = []
    const votePayloads: Record<string, unknown>[] = []
    const post = gqlBoardPostRow({
      postId: 'ma-post-1',
      title: 'Unified RBAC Design Sync',
      body: 'Member writable board post',
      author: 'sangsu',
      hearth: 'architecture',
      postKind: 'HUMAN',
      votes: 3,
      replyCount: 1,
      supportedReactionEmojis: ['👍', '🔥'],
      createdAtIso: '2026-11-24T05:00:00Z',
    })
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const reconnectListeners = new Set<() => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (url === '/api/v1/tools/masc_board_vote' && init?.method === 'POST') {
        votePayloads.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ ok: true })
      }
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([{ name: 'architecture', count: 1 }])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'ma-post-1') {
        return gqlBoardPostFound(post, [
          gqlBoardCommentRow({
            commentId: 'ma-comment-1',
            postId: 'ma-post-1',
            author: 'minsu',
            content: 'Member visible reply',
            votes: 7,
            reactions: [{ emoji: '👍', count: 2, reacted: false }],
            createdAtIso: '2026-11-24T06:00:00Z',
          }),
        ])
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)

    expect(fetchedUrls.some((u) => graphqlOperation(u) === 'BoardTabPostsQuery')).toBe(true)
    expect(fetchedUrls.some((u) => graphqlOperation(u) === 'BoardTabSubBoardsQuery')).toBe(true)
    expect(fetchedUrls.some((u) => graphqlOperation(u) === 'BoardTabPostQuery')).toBe(true)
    expect(fetchedUrls.some((u) => u.startsWith('/api/v1/board/'))).toBe(false)
    expect(fetchedUrls.some((u) => u.startsWith('/api/v1/board?'))).toBe(false)
    expect(container.textContent).toContain('Unified RBAC Design Sync')
    expect(container.textContent).toContain('#architecture')
    expect(container.textContent).toContain('Member visible reply')
    expect(container.textContent).not.toContain('읽기 전용입니다')
    const buttons = [...container.querySelectorAll('button')].map((b) => (b.textContent ?? '').trim())
    expect(buttons.includes('+ 새 글')).toBe(true)
    expect(buttons.includes('답글')).toBe(true)
    expect(container.querySelector('form.kn-reply-form')).not.toBeNull()
    expect(container.querySelector<HTMLButtonElement>('.kn-comment .kn-reactions .btn-ghost')?.disabled).toBe(false)
    // Worker cannot see Admin-only Pin/Delete controls
    expect(buttons.some((t) => t === '고정' || t === '삭제')).toBe(false)

    // Voting sends session.accountId as voter (never hardcoded 'operator')
    const upvoteBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '▲ 3')!
    upvoteBtn.click()
    await flushUi(8)
    expect(votePayloads).toEqual([{ post_id: 'ma-post-1', direction: 'up', voter: 'acct-worker-42' }])

    // Observer board_changed event re-reads the open post
    const detailReads = () => fetchedUrls.filter((u) => graphqlOperation(u) === 'BoardTabPostQuery').length
    const before = detailReads()
    for (const listener of listeners) {
      listener({
        event: 'message',
        id: null,
        data: { jsonrpc: '2.0', method: 'notifications/board', params: { type: 'board_changed', event_type: 'board.changed' } },
        raw: '',
      })
    }
    await vi.waitFor(() => { expect(detailReads()).toBeGreaterThan(before) }, { timeout: 2000 })

    // Reconnect reads the open post again too
    const beforeReconnect = detailReads()
    for (const listener of reconnectListeners) listener()
    await vi.waitFor(() => { expect(detailReads()).toBeGreaterThan(beforeReconnect) }, { timeout: 2000 })

    // Player makes zero board fetches and sees no write controls
    fetchedUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    expect(fetchedUrls).toEqual([])
    expect(container.querySelector('form.kn-reply-form')).toBeNull()
  })

  it('asks before an Admin deletes a Board post, and deletes it only when asked again', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-1' })
    const deletes: Record<string, unknown>[] = []
    const post = gqlBoardPostRow({
      postId: 'del-post-1',
      title: 'Post to delete',
      body: 'A post an Admin removes',
      author: 'sangsu',
      hearth: 'architecture',
      postKind: 'HUMAN',
      votes: 0,
      replyCount: 0,
      createdAtIso: '2026-11-24T05:00:00Z',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/dashboard/board/delete' && init?.method === 'POST') {
        deletes.push(JSON.parse(String(init.body)) as Record<string, unknown>)
        return jsonResponse({ ok: true, post_id: 'del-post-1', applied: true, persistence: 'durable' })
      }
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([{ name: 'architecture', count: 1 }])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'del-post-1') return gqlBoardPostFound(post, [])
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    const confirm = () => container.querySelector<HTMLElement>('[data-testid="board-delete-confirm"]')
    const pressIn = (root: ParentNode | null, name: string) =>
      [...(root?.querySelectorAll<HTMLButtonElement>('button') ?? [])].find((b) => b.textContent?.trim() === name)!.click()
    const actions = () => container.querySelector('.kn-section-head .kn-actions')

    // The first press only asks, and a cancel leaves the post alone.
    pressIn(actions(), '삭제')
    await flushUi(2)
    expect(confirm()?.textContent).toContain('되돌릴 수 없습니다')
    expect(deletes).toEqual([])
    expect(document.activeElement?.textContent?.trim()).toBe('취소')
    pressIn(confirm(), '취소')
    await flushUi(2)
    expect(confirm()).toBeNull()
    expect(deletes).toEqual([])
    // The focus goes back to the button that asked.
    expect(document.activeElement?.textContent?.trim()).toBe('삭제')

    // Asked again and confirmed, the post is deleted once.
    pressIn(actions(), '삭제')
    await flushUi(2)
    pressIn(confirm(), '삭제 확인')
    await flushUi(6)
    expect(deletes).toEqual([{ post_id: 'del-post-1' }])
    expect(confirm()).toBeNull()
  })

  it('a failed hearth or sub-board read keeps the posts and names each failure', async () => {
    const post = gqlBoardPostRow({
      postId: 'filter-post-1',
      title: 'Filter Post',
      body: 'Visible despite a failed filter read',
      author: 'sangsu',
      hearth: 'architecture',
      postKind: 'HUMAN',
      votes: 1,
      replyCount: 0,
      createdAtIso: '2026-11-24T05:00:00Z',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return jsonResponse({ error: 'source temporarily unavailable' }, 503)
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoardsUnavailable('sub-board store offline')
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'filter-post-1') return gqlBoardPostFound(post, [])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)

    expect(container.textContent).toContain('Filter Post')
    expect(container.textContent).toContain('Hearth 목록 조회 실패')
    expect(container.textContent).toContain('Sub-board 목록 조회 실패: sub-board store offline')
  })

  it('keeps the way back to all hearths when the hearth list fails under a selected hearth', async () => {
    let hearthsUp = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') {
        return hearthsUp
          ? gqlBoardHearths([{ name: 'architecture', count: 1 }])
          : jsonResponse({ error: 'source temporarily unavailable' }, 503)
      }
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([])
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)
    hearthsUp = false
    await pickHearth('architecture')
    await vi.waitFor(() => { expect(container.textContent).toContain('Hearth 목록 조회 실패') }, { timeout: 2000 })
    await pickHearth('')
    expect(hearthSelect().value).toBe('')
  })

  it('lists no post of the last filter under one that could not be read', async () => {
    // Of the Hearth picked below: the feed drops a post of another one by itself.
    const post = gqlBoardPostRow({
      postId: 'read-before', title: 'Post read before', body: 'Body', author: 'sangsu',
      hearth: 'architecture', votes: 1, replyCount: 0, createdAtIso: '2026-11-24T05:00:00Z',
    })
    // Set, a read of the unreachable Hearth waits for it before it fails.
    let held: Promise<void> | null = null
    let unreachableReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([{ name: 'architecture', count: 1 }])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostQuery') return gqlBoardPostFound(post, [])
      if (gql?.op === 'BoardTabPostsQuery') {
        if (gql.vars.hearth !== 'architecture') return gqlBoardPosts([post])
        unreachableReads += 1
        await held
        return jsonResponse({ error: 'posts are out of reach' }, 503)
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch
    const rows = () => [...container.querySelectorAll('.kn-row-btn')].filter((row) => row.textContent?.includes('Post read before'))

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)
    expect(rows()).toHaveLength(1)

    await pickHearth('architecture')
    await vi.waitFor(() => { expect(readState()?.textContent).toContain('게시글 조회 불가') }, { timeout: 2000 })
    expect(readState()?.textContent).not.toContain('마지막 조회 결과')
    expect(rows()).toHaveLength(0)

    // Nor while it is read again, nor once that read fails too.
    let release = () => {}
    held = new Promise<void>((resolve) => { release = resolve })
    const readsBefore = unreachableReads
    await act(async () => { rereadButton().click() })
    await vi.waitFor(() => { expect(unreachableReads).toBeGreaterThan(readsBefore) }, { timeout: 2000 })
    await flushUi(4)
    expect(rows()).toHaveLength(0)
    expect(hearthSelect().value).toBe('architecture')
    release()
    await vi.waitFor(() => { expect(readState()?.textContent).toContain('게시글 조회 불가') }, { timeout: 2000 })
    expect(rows()).toHaveLength(0)

    await pickHearth('')
    await vi.waitFor(() => { expect(rows()).toHaveLength(1) }, { timeout: 2000 })
  })

  it('Artifacts reads a published document for a signed-in worker member', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const artifact = {
      id: 'artifact-0123456789abcdef0123456789abcdef',
      revision: 1,
      title: 'Shared Runbook',
      summary: 'published for the workspace',
      format: 'markdown',
      author: 'sangsu',
      created_at: '2026-11-26T00:00:00Z',
      body: { _blob: { sha256: 'e'.repeat(64), bytes: 32 } },
      task_id: null,
      goal_id: null,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [artifact], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artifact.id) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact, content: 'Member readable runbook body', revisions: [] }))
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)

    expect(container.querySelector('[data-testid="artifacts-admin-locked"]')).toBeNull()
    expect(container.textContent).toContain('Shared Runbook')
    expect(container.textContent).toContain('Member readable runbook body')
  })

  it('shows Wiki lint and revision-log failures and recovers on retry', async () => {
    let lintDenied = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabLintQuery' && lintDenied) return jsonResponse({ error: 'lint denied' }, 403)
      if (gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery') return gqlWikiIndex([])
      if (gql?.op === 'WikiLogPanelQuery') {
        return jsonResponse({ error: 'journal unavailable' }, 404)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    lintDenied = true
    observer.rereadMountedViews()
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('lint denied')
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')

    lintDenied = false
    rereadButton().click()
    await flushUi()
    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(container.textContent).toContain('Lint 경고가 없습니다')

    await selectWikiView(container, 'log')
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('journal unavailable')
    expect(container.textContent).not.toContain('로그 불러오는 중…')
  })

  it('shows an index absence as a Lint error instead of loading forever', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'wiki index unavailable' }, 404)) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
    })
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
  })

  it('retires a successful Lint report when its refresh is absent', async () => {
    let removed = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabLintQuery' && removed) return jsonResponse({ error: 'wiki index removed' }, 404)
      if (gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery') return gqlWikiIndex([])
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    expect(container.textContent).toContain('Lint 경고가 없습니다')
    removed = true
    observer.rereadMountedViews()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index removed')
    })
    expect(container.textContent).not.toContain('Lint 경고가 없습니다')
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
  })

  it('keeps a valid Lint report when an earlier Pages search fails late', async () => {
    let finishSearch!: (response: Response) => void
    const searchResponse = new Promise<Response>((resolve) => { finishSearch = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') return searchResponse
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) return gqlWikiIndex([])
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    search.value = 'late'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(2)

    await selectWikiView(container, 'lint')
    await flushUi()
    expect(container.textContent).toContain('Lint 경고가 없습니다')
    finishSearch(jsonResponse({ error: 'search unavailable' }, 503))
    await flushUi()

    await vi.waitFor(() => {
      expect(container.textContent).toContain('Lint 경고가 없습니다')
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })
    expect(container.textContent).not.toContain('Lint 보고서 조회 실패')
    expect(container.textContent).not.toContain('Wiki 검색 실패')
  })

  it('keeps an index absence visible when an earlier Pages search succeeds late', async () => {
    let finishSearch!: (response: Response) => void
    const searchResponse = new Promise<Response>((resolve) => { finishSearch = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') return searchResponse
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) return jsonResponse({ error: 'wiki index unavailable' }, 404)
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    search.value = 'late'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(2)

    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
    })
    finishSearch(gqlWikiSearch([]))
    await flushUi()

    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
      expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
    })
  })

  const duplicateTitleCandidates = [
    { pageA: 'study-ai', titleA: '스터디 — AI 트랙 진도표', pageB: 'study-ml', titleB: '스터디 — ML 트랙 진도표', reason: 'near_duplicate_title' },
    { pageA: 'study-ai', titleA: '스터디 — AI 트랙 진도표', pageB: 'study-rocq', titleB: '스터디 — Rocq 트랙 진도표', reason: 'near_duplicate_title' },
    { pageA: 'study-ml', titleA: '스터디 — ML 트랙 진도표', pageB: 'study-rocq', titleB: '스터디 — Rocq 트랙 진도표', reason: 'near_duplicate_title' },
  ]

  async function mountWikiLint(overrides: Record<string, unknown>): Promise<readonly string[]> {
    const operations: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op) operations.push(gql.op)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        const findings = Array.isArray(overrides.findings) ? overrides.findings.length : 0
        return gqlWikiIndex([], { lint: gqlWikiIndexLint({ totalFindings: findings, ...overrides }) })
      }
      if (gql?.op === 'WikiTabLintQuery') return gqlWikiLint(overrides)
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    return operations
  }

  it('separates informational lint and similar-title candidates from warning badges', async () => {
    const operations = await mountWikiLint({
      counts: [{ kind: 'UNSUPPORTED_LINK', count: 1 }, { kind: 'BROKEN_LINK', count: 1 }],
      duplicateTitleCandidates,
      findings: [
        { kind: 'UNSUPPORTED_LINK', subject: 'study-rocq', page: 'study-rocq', file: null, line: 5, target: '/dashboard#/knowledge/artifacts/artifact-5f2b45304b09a29c0148aea108a73d20', form: 'anchor', reason: null },
        { kind: 'BROKEN_LINK', subject: 'page-a', page: 'page-a', file: null, line: 8, target: 'gone.md', form: null, reason: null },
      ],
    })

    const master = container.querySelector('.md-master')!
    expect(master.querySelector('.kn-chips [title="unsupported_link"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-chips [title="duplicate_title_candidates"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-chips [title="broken_link"]')?.className).toContain('kn-badge--warn')
    expect(master.querySelector('.kn-card-row [title="unsupported_link"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-card-row [title="broken_link"]')?.className).toContain('kn-badge--warn')
    expect(master.querySelector('.kn-notice--info')?.textContent).toContain('중복 제목 후보 3쌍')
    expect(master.querySelector('.kn-notice--warn')).toBeNull()
    expect(operations).toContain('WikiTabLintQuery')
  })

  it('shows similar-title candidates without a contradictory empty-warning notice', async () => {
    const operations = await mountWikiLint({ duplicateTitleCandidates })

    const master = container.querySelector('.md-master')!
    expect(master.querySelector('.kn-notice--info')?.textContent).toContain('중복 제목 후보 3쌍')
    expect(master.querySelector('.kn-notice--warn')).toBeNull()
    expect(master.textContent).not.toContain('Lint 경고가 없습니다')
    expect(operations).toContain('WikiTabLintQuery')
  })

  it('Wiki aborts stale detail fetch on rapid selection switch so an earlier slow response never overwrites current selection', async () => {
    let resolveSlowA!: (resp: Response) => void
    const abortedSignals: string[] = []

    const makePageResponse = (slug: string, title: string, body: string) =>
      gqlWikiPage(slug, { title, summary: `${slug} summary`, bodyMarkdown: body })

    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return Promise.resolve(gqlWikiIndex([
          gqlWikiRow('page-a', { title: 'Page A', updated: '2026-11-24T05:01:00Z', sha256: 'sha-a' }),
          gqlWikiRow('page-b', { title: 'Page B', updated: '2026-11-24T05:00:00Z', sha256: 'sha-b' }),
        ]))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        init?.signal?.addEventListener('abort', () => abortedSignals.push('page-a'))
        return new Promise<Response>((resolve) => {
          resolveSlowA = resolve
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') {
        return Promise.resolve(makePageResponse('page-b', 'Page B', 'Fresh Body B'))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    // Switch immediately to Page B while Page A request is still pending
    const pageBBtn = [...container.querySelectorAll('button.kn-row-btn')].find((b) =>
      b.textContent?.includes('Page B'),
    ) as HTMLButtonElement
    expect(pageBBtn).toBeDefined()
    pageBBtn.click()
    await flushUi(4)

    expect(abortedSignals).toContain('page-a')
    expect(container.textContent).toContain('Fresh Body B')

    // Late resolution of Page A must NOT overwrite Page B
    resolveSlowA(makePageResponse('page-a', 'Page A', 'STALE BODY A'))
    await flushUi(4)
    expect(container.textContent).toContain('Fresh Body B')
    expect(container.textContent).not.toContain('STALE BODY A')
  })

  it('Librarian Wiki recovers from a CAS conflict with the returned page and local diff', async () => {
    const putBodies: unknown[] = []
    let putCount = 0
    let pageVersion = 1

    const makePage = (rev: number, sha: string, body: string) => ({
      id: btoa('WikiPage:arch-notes'),
      slug: 'arch-notes',
      file: 'arch-notes.md',
      title: 'Architecture Notes',
      summary: 'Core invariants',
      source: 'OBSERVATION',
      author: 'librarian',
      created: '2026-11-20T00:00:00Z',
      updated: '2026-11-24T05:00:00Z',
      revision: rev,
      tags: ['core'],
      sha256: sha,
      detail: { bodyMarkdown: body, outgoingLinks: [], embeds: [], backlinks: [], lintFindings: [] },
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabSaveMutation') {
        putCount += 1
        putBodies.push(gql.vars.input)
        if (putCount === 1) {
          pageVersion = 2
          return jsonResponse({
            data: {
              saveWikiPage: {
                __typename: 'SaveWikiPageConflict',
                message: 'expected_sha256 mismatch',
                currentPage: makePage(2, 'sha-v2', 'Line 1\nServer Updated Line 2'),
              },
            },
          })
        }
        return jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              slug: 'arch-notes',
              revision: 3,
              sha256: 'sha-v3',
              warnings: [],
              missingMediaRefs: [],
              savedPage: makePage(3, 'sha-v3', 'Line 1\nMy Local Line 2'),
            },
          },
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'arch-notes') {
        const page = pageVersion === 1
          ? makePage(1, 'sha-v1', 'Line 1\nOriginal Line 2')
          : makePage(2, 'sha-v2', 'Line 1\nServer Updated Line 2')
        return jsonResponse({ data: { wikiPage: page } })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('arch-notes', {
            title: 'Architecture Notes',
            summary: 'Core invariants',
            tags: ['core'],
            sourcesCount: 1,
            sha256: 'sha-v1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    // Enter CAS Editor
    const editBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === '편집',
    ) as HTMLButtonElement
    editBtn.click()
    await flushUi(2)

    const textarea = container.querySelector('textarea[aria-label="Markdown 본문 편집기"]') as HTMLTextAreaElement
    textarea.value = 'Line 1\nMy Local Line 2'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)

    // First mutation sends the original CAS values and returns the latest page in the same response.
    const saveBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === '저장',
    ) as HTMLButtonElement
    saveBtn.click()
    await flushUi()

    expect(putBodies[0]).toMatchObject({
      expectedSha256: 'sha-v1',
      expectedRevision: 1,
      body: 'Line 1\nMy Local Line 2',
    })

    // Conflict recovery UI shows diff between server v2 and local draft
    expect(container.querySelector('.kn-conflict-box')).not.toBeNull()
    expect(container.querySelector('.kn-diff-box')!.textContent).toContain('Server Updated Line 2')
    expect(container.querySelector('.kn-diff-box')!.textContent).toContain('My Local Line 2')

    // Click "Rebase & Retry" -> sends new expected_sha256: 'sha-v2', expected_revision: 2
    const rebaseBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.includes('Rebase & Retry'),
    ) as HTMLButtonElement
    rebaseBtn.click()
    await flushUi()

    expect(putBodies[1]).toMatchObject({
      expectedSha256: 'sha-v2',
      expectedRevision: 2,
      body: 'Line 1\nMy Local Line 2',
    })
  })

  it('Lean Artifacts renders HTML inside strict sandbox="" iframe with SHA-256 display', async () => {
    const sha = 'a'.repeat(64)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [
            {
              id: 'artifact-0123456789abcdef0123456789abcdef',
              revision: 2,
              title: 'Benchmark Report',
              summary: 'Latency chart',
              format: 'html',
              author: 'sangsu',
              created_at: '2026-11-24T05:00:00Z',
              body: { _blob: { sha256: sha, bytes: 1024 } },
              task_id: null,
              goal_id: null,
            },
          ],
          diagnostics: [],
        }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: {
            id: 'artifact-0123456789abcdef0123456789abcdef',
            revision: 2,
            title: 'Benchmark Report',
            summary: 'Latency chart',
            format: 'html',
            author: 'sangsu',
            created_at: '2026-11-24T05:00:00Z',
            body: { _blob: { sha256: sha, bytes: 1024 } },
            task_id: null,
            goal_id: null,
          },
          content: '<h1>Report</h1><script>alert(1)</script>',
          revisions: [],
        }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    const iframe = container.querySelector('iframe.kn-artifact-frame') as HTMLIFrameElement
    expect(iframe).not.toBeNull()
    expect(iframe.getAttribute('sandbox')).toBe('')
    const shaEl = container.querySelector('[data-testid="artifact-sha256"]')
    expect(shaEl).not.toBeNull()
    expect(shaEl?.textContent).toContain(sha)
    expect(container.querySelector('[data-testid="artifact-sha-copy"]')).toBeNull()
    // Secondary actions (SHA-256 복사, 메타데이터) folded into ⋯ PopoverMenu
    container.querySelector<HTMLButtonElement>('[data-testid="artifact-detail-actions"]')!.click()
    await flushUi()
    expect(container.querySelector('[data-testid="artifact-action-copy-sha"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="artifact-action-metadata"]')).not.toBeNull()
  })

  it('uses the World window end count and keeps dated changes when totals are unavailable', () => {
    const ticks = [
      { rev: 1, fact_id: 'a', recorded_at: '2026-12-01T01:00:00Z', op: 'added' },
      { rev: 2, fact_id: 'b', recorded_at: '2026-12-01T03:00:00Z', op: 'added' },
    ]
    const flow = (range: Record<string, unknown>, revisions = ticks, missing = 0) => {
      const decoded = decodeWorldDiff({
        source: 'world_memory_db', observed_rev: 3,
        range: { window: '24h', from_unix: Date.UTC(2026, 11, 1) / 1000, to_unix: Date.UTC(2026, 11, 2) / 1000, ...range },
        history: { missing_evidence: missing }, unparseable_timestamps: 0,
        counts: { total_claims_now: 3, incomplete_batches: 0, aborted_batches: 0 },
        revisions,
      })
      if (!decoded.ok) throw new Error(decoded.error)
      return buildMemoryFlowSeries(decoded.value)
    }
    expect(flow({ end_total: 2 }).netTotal).toEqual([1, 2])
    expect(flow({ end_total: 0 }, [ticks[0]!, { ...ticks[1]!, op: 'retracted' }]).netTotal).toEqual([1, 0])
    for (const range of [{}, { end_total: null }, { end_total: -1 }, { end_total: 1.5 }, { end_total: '2' }]) {
      expect(flow(range).netTotal).toBeNull()
      expect(flow(range).added).toEqual([1, 1])
    }
    expect(flow({ end_total: 2 }, ticks, 1).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, recorded_at: '' }]).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, rev: 1 }]).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, op: 'unknown' }]).netTotal).toBeNull()
    expect(flow({ end_total: 1 }).netTotal).toBeNull()
    expect(flow({ end_total: 2, from_unix: null }).netTotal).toBeNull()
    expect(flow({ end_total: 2, to_unix: Date.UTC(2026, 11, 1, 2) / 1000 }).netTotal).toBeNull()
    expect(flow({ end_total: 2, from_unix: Date.UTC(2026, 11, 1, 1) / 1000 + 0.75 }).netTotal).toEqual([1, 2])
    // A zero net change within one bucket can hide an impossible interim balance.
    const sameBucket = flow({ end_total: 0 }, [
      { ...ticks[0]!, op: 'retracted' }, { ...ticks[1]!, recorded_at: '2026-12-01T01:00:05Z' },
    ])
    expect(sameBucket.netTotal).toBeNull()
    expect(sameBucket.added).toEqual([1])
    expect(sameBucket.retracted).toEqual([-1])
  })

  it('World Memory passes scope=world synced to timeWindow, shows read-only conflicts, and executes Librarian recovery acts', async () => {
    // 1. Always includes scope=world
    expect(buildWorldMemoryDiffUrl('24h')).toBe('/api/v1/memory/diff?scope=world&window=24h')
    expect(buildWorldMemoryDiffUrl('30d')).toBe('/api/v1/memory/diff?scope=world&window=30d')

    // 2. All 5 Librarian Recovery Act payloads
    expect(buildMemoryRecoveryPayload({ action: 'resume' })).toEqual({ ok: true, value: { action: 'resume' } })
    expect(buildMemoryRecoveryPayload({ action: 'adopt', observed: 'abc123' })).toEqual({ ok: true, value: { action: 'adopt', observed: 'abc123' } })
    expect(buildMemoryRecoveryPayload({ action: 'restart_reading', observed: 'log-1' })).toEqual({ ok: true, value: { action: 'restart_reading', observed: 'log-1' } })
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, store: 'ordinary', at: 0 })).toEqual({
      ok: true,
      value: { action: 'skip_item', target: { kind: 'head_item', turn_log: 'log-1', line: 42, store: 'ordinary', at: 0 } },
    })
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, store: 'ordinary' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, at: 0 }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: '', line: 0 }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: Number.NaN }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: '1e3' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: '0x10' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: ' 42 ', store: 'ordinary', at: '0' })).toEqual({
      ok: true,
      value: { action: 'skip_item', target: { kind: 'head_item', turn_log: 'log-1', line: 42, store: 'ordinary', at: 0 } },
    })
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: 128 })).toEqual({
      ok: true,
      value: { action: 'skip_line', offset: 128 },
    })

    // 3. Memory Flow series builder
    const flow = buildMemoryFlowSeries({
      window: '24h', rangeEndTotal: 12,
      rangeStartSec: Date.UTC(2026, 10, 24) / 1000, rangeEndSec: Date.UTC(2026, 10, 25) / 1000,
      counts: { totalClaimsNow: 12, added: 2, updated: 0, retracted: 1, incompleteBatches: 0, abortedBatches: 0 },
      retrievalHeat: { hot: 2, warm: 3, cold: 1, neverRetrieved: 6, totalEvents: 10 },
      revisions: [
        { rev: 1, batchId: 'b1', factId: 'f1', recordedAt: '2026-11-24T01:00:00Z', op: 'added' },
        { rev: 2, batchId: 'b1', factId: 'f2', recordedAt: '2026-11-24T01:10:00Z', op: 'added' },
        { rev: 3, batchId: 'b2', factId: 'f3', recordedAt: '2026-11-24T03:00:00Z', op: 'retracted' },
      ],
      added: [],
      updated: [],
      retracted: [],
    })
    expect(flow.added).toEqual([2, 0])
    expect(flow.retracted).toEqual([0, -1])
    expect(flow.netTotal).toEqual([13, 12])

    // 4. Mounted World Memory UI integration: scope=world sync + conflicts read-only + 1-click recovery act
    const fetchedUrls: string[] = []
    const actPosts: { url: string; body: unknown }[] = []
    let failSevenDayRead!: (response: Response) => void
    let worldAvailable = true

    const mvccWorld = {
      schema_version: 1,
      instance_id: 'inst-1',
      generated_at_unix: 1732430000,
      data: {
        source: 'world_memory_db',
        ledger_state: 'available',
        inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 1, facts_count: 4, conflicts_count: 1, excluded_count: 0 },
        world_mvcc: { digest_revision: 19, digest_sha256: 'dig-1', edges_count: 8, index_count: 4, canonical_count: 3, wiki_count: 2, artifact_count: 1, resource_count: 0 },
        claims: [
          { claim_id: 'c-1', claim: 'main is squash-only', stage: 'canonical', supporting_keepers: ['sangsu'], support_count: 3, has_source_bound: true },
        ],
        active_conflicts: [
          {
            conflict_id: 'cf-1',
            description: 'Competing port numbers',
            member_count: 2,
            competing_claims: [
              { store_kind: 'source_bound', keeper_id: 'sangsu', path: 'docs/a.md', claim_sha256: 'aaa111', resolved: false, claim: 'Port is 8935' },
              { store_kind: 'ordinary', keeper_id: 'dreamer', path: null, claim_sha256: 'bbb222', resolved: false, claim: 'Port is 8080' },
            ],
          },
        ],
        briefing: { status: 'current', text: 'System healthy.', source_ids_count: 1 },
        recent_batches: { status: 'available', error: null, last_committed_seq: 10, committed_changes_count: 2, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
        librarian_writers: {
          writers: 'running',
          error: 1,
          warn: 0,
          keepers: [
            {
              keeper: 'sangsu',
              row: {
                state: 'stopped',
                stop: 'snapshot_mismatch',
                available_acts: ['resume', 'adopt'],
                snapshot_file: { sha: 'snapsha999', bytes: 2048 },
              },
            },
          ],
        },
      },
    }

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isWorldMemoryGraphql(input)) {
        return worldAvailable
          ? jsonResponse(worldMemoryGraphqlBody(mvccWorld))
          : jsonResponse({ error: 'world unavailable' }, 500)
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        if (url.includes('window=7d')) return new Promise(resolve => { failSevenDayRead = resolve })
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            scope: { kind: 'world' },
            range: { window: url.includes('7d') ? '7d' : '24h', from_rev: 1, to_rev: 3, from_unix: null, to_unix: null },
            counts: { total_claims_now: 1, added: 1, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 0, cold: 0, never_retrieved: 0, total_events: 1, unreadable_event_lines: 0 },
            revisions: [],
            added: [{ fact_id: 'c-1' }],
            updated: [],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      if (url === '/api/v1/keepers/sangsu/memory/act' && init?.method === 'POST') {
        actPosts.push({ url, body: JSON.parse(String(init.body)) })
        return jsonResponse({ outcome: 'acted', store: 'open' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    within(container).getByText('관계와 상세', { selector: 'button' }).click()
    await flushUi()
    expect(fetchedUrls).toContain('/api/v1/memory/diff?scope=world&window=24h')
    expect(container.textContent).toContain('main is squash-only')

    // Changing global timeWindow automatically re-fetches /api/v1/memory/diff?scope=world&window=7d
    setTimeWindow('7d')
    await flushUi()
    expect(fetchedUrls).toContain('/api/v1/memory/diff?scope=world&window=7d')
    expect(fetchedUrls.filter(url => isWorldMemoryGraphql(url))).toHaveLength(1)
    expect(readState()?.textContent).toContain('불러오는 중')
    expect(container.textContent).not.toContain('+1 / ~0 / -0')
    expect(container.textContent).toContain('main is squash-only')
    failSevenDayRead(jsonResponse({ error: 'diff unavailable' }, 500))
    await vi.waitFor(() => expect(readState()?.textContent).toContain('diff unavailable'))
    expect(container.textContent).toContain('main is squash-only')
    setTimeWindow('24h')
    await flushUi()
    expect(container.textContent).toContain('+1 / ~0 / -0')
    expect(readState()).toBeNull()

    worldAvailable = false
    observer.rereadMountedViews()
    await vi.waitFor(() => expect(readState()?.textContent).toContain('공유 기억 조회 불가'))
    expect(container.textContent).toContain('+1 / ~0 / -0')
    worldAvailable = true
    rereadButton().click()
    await vi.waitFor(() => expect(readState()).toBeNull())
    expect(container.textContent).toContain('main is squash-only')

    // Active Conflicts tab shows side-by-side claims + honest read-only notice
    const conflictsTab = [...container.querySelectorAll('button[role="tab"]')].find((b) =>
      b.textContent?.includes('충돌'),
    ) as HTMLButtonElement
    conflictsTab.click()
    await flushUi(2)
    expect(container.textContent).toContain('읽기 전용 충돌 비교')
    expect(container.textContent).toContain('Port is 8935')
    expect(container.textContent).toContain('Port is 8080')

    // Librarian Writers tab: 1-click resume & adopt fire exact POST /api/v1/keepers/sangsu/memory/act
    const writersTab = [...container.querySelectorAll('button[role="tab"]')].find((b) =>
      b.textContent?.includes('Librarian Writers'),
    ) as HTMLButtonElement
    writersTab.click()
    await flushUi(2)

    const resumeBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'resume') as HTMLButtonElement
    resumeBtn.click()
    await flushUi()
    expect(actPosts[0]).toEqual({ url: '/api/v1/keepers/sangsu/memory/act', body: { action: 'resume' } })

    const adoptBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'adopt') as HTMLButtonElement
    adoptBtn.click()
    await flushUi()
    expect(actPosts[1]).toEqual({
      url: '/api/v1/keepers/sangsu/memory/act',
      body: { action: 'adopt', observed: 'snapsha999' },
    })
  })

  it('keeps the submitted reply and its ancestors visible after a paginated refresh and its Board observer echo', async () => {
    const postId = 'p-thread'
    const post = gqlBoardPostRow({ postId, title: 'Paged thread', body: 'Thread body', author: 'keeper' })
    const originalDecision = 'Original deployment condition'
    const parentEvidence = 'Captured signature check'
    const comments = Array.from({ length: 40 }, (_, i) => gqlBoardCommentRow({
      commentId: `c-${i + 1}`,
      postId,
      parentId: i === 39 ? 'c-1' : null,
      author: 'keeper',
      content: i === 0 ? originalDecision : i === 39 ? parentEvidence : `existing row ${i + 1}`,
      createdAtIso: '2026-11-25T01:00:00Z',
    }))
    const newest = gqlBoardCommentRow({ ...comments[0]!, commentId: 'c-new', parentId: 'c-40', content: 'New nested reply' })
    const expectedContext = [originalDecision, parentEvidence, 'New nested reply']
    const reads: Record<string, unknown>[] = []
    const scrolled: HTMLElement[] = []
    vi.spyOn(HTMLElement.prototype, 'scrollIntoView').mockImplementation(function (this: HTMLElement) {
      scrolled.push(this)
    })
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://local')
      if (url.pathname === '/api/v1/tools/masc_board_comment') {
        expect(JSON.parse(String(init?.body))).toMatchObject({
          post_id: postId, content: 'New nested reply', parent_id: 'c-40',
        })
        // An earlier record arrives while replying, moving the parent past the first page.
        comments.unshift(gqlBoardCommentRow({
          ...comments[0]!,
          commentId: 'c-prior',
          content: 'An earlier update',
          createdAtIso: '2026-11-25T00:59:00Z',
        }))
        comments.push(newest)
        return jsonResponse({ ok: true, message: JSON.stringify({
          id: 'c-new', post_id: postId, comment_offset: 41, comments_total: 42,
        }) }, 201)
      }
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === postId) {
        reads.push(gql.vars)
        const offset = Number(gql.vars.commentOffset ?? 0)
        const rows = comments.slice(offset, offset + 40)
        const focusId = typeof gql.vars.commentFocus === 'string' ? gql.vars.commentFocus : null
        const focused = focusId ? comments.find((c) => c.commentId === focusId) : undefined
        const parent = focused ? comments.find((c) => c.commentId === focused.parentId) : undefined
        return gqlBoardPostFound(post, rows, {
          commentContext: focused && parent ? [...rows, parent, focused] : rows,
          commentPage: {
            offset,
            returned: rows.length,
            total: comments.length,
            nextOffset: offset + rows.length < comments.length ? offset + rows.length : null,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId=${postId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    expect(container.querySelectorAll('.kn-comment')).toHaveLength(40)
    const parentRow = [...container.querySelectorAll('.kn-comment')].find((row) => row.textContent?.includes(parentEvidence))
    const replyButton = [...parentRow!.querySelectorAll<HTMLButtonElement>('button')].find((button) => button.textContent?.trim() === '답글')
    replyButton!.click()
    await flushUi()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea.kn-textarea--reply')!
    textarea.value = 'New nested reply'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true }))
    await flushUi()
    const visibleReply = () => [...container.querySelectorAll('.kn-comment')].filter((row) => row.textContent?.includes('New nested reply'))
    const replyContext = () => [...container.querySelectorAll('.kn-comment')]
      .map((row) => expectedContext.find((text) => row.textContent?.includes(text)))
      .filter(Boolean)
    expect(visibleReply()).toHaveLength(1)
    expect(scrolled).toContain(visibleReply()[0])
    expect(reads.at(-1)?.commentOffset).toBe(0)
    expect(reads.at(-1)?.includeContext).toBe(true)
    expect(container.querySelector('[aria-label="댓글 스레드"] h3')?.textContent?.trim()).toBe('Comments (40 / 42)')
    expect(replyContext()).toEqual(expectedContext)
    const readCount = reads.length
    for (const listener of listeners) listener({ event: 'board_comment', id: null, data: { post_id: postId }, raw: '' })
    await vi.waitFor(() => { expect(reads.length).toBeGreaterThan(readCount) }, { timeout: 2000 })
    await flushUi()
    expect(reads.at(-1)?.commentFocus).toBe('c-new')
    expect(visibleReply()).toHaveLength(1)
    const more = [...container.querySelectorAll<HTMLButtonElement>('button')].find((button) => button.textContent?.includes('댓글 더 불러오기'))
    more!.click()
    await flushUi()
    expect(reads.at(-1)?.commentOffset).toBe(40)
    expect(reads.at(-1)?.includeContext).toBe(false)
    expect(replyContext()).toEqual(expectedContext)
    expect(container.querySelector('.kn-comment[aria-current="location"]')).toBe(visibleReply()[0])
  })

  it('requests and shows a cited Board comment outside the first page', async () => {
    const postId = 'source-post'
    const post = gqlBoardPostRow({ postId, title: 'Source post', body: 'Source', author: 'keeper' })
    const comment = gqlBoardCommentRow({ commentId: 'older-reply', postId, parentId: null, author: 'keeper', content: 'Cited evidence' })
    const reads: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === postId) {
        const focus = typeof gql.vars.commentFocus === 'string' ? gql.vars.commentFocus : null
        if (focus) reads.push(focus)
        return gqlBoardPostFound(post, [], {
          commentContext: focus === 'older-reply' ? [comment] : [],
          commentPage: { offset: 0, returned: 0, total: 41, nextOffset: 40 },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    resetRouterForTests(`/knowledge/board/${postId}?comment=older-reply`)
    try {
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId=${postId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(container.querySelector('.kn-comment')?.textContent).toContain('Cited evidence'))
      expect(reads).toContain('older-reply')
    } finally {
      resetRouterForTests()
    }
  })

  it('BoardTab renders @audience targets, feed truncation/filtered notice, and comment_page load-more pagination', async () => {
    const postRequests: Record<string, unknown>[] = []
    const audPost = gqlBoardPostRow({
      postId: 'post-aud',
      title: 'Audience Thread',
      body: 'Body',
      author: 'sangsu',
      hearth: 'ops',
      postKind: 'HUMAN',
      audience: { __typename: 'BoardAudienceTargets', targets: ['code-reviewer'] },
      createdAtIso: '2026-11-25T00:00:00Z',
      updatedAtIso: '2026-11-25T01:00:00Z',
      replyCount: 2,
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([{ name: 'ops', count: 1 }])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-aud') {
        postRequests.push(gql.vars)
        if (gql.vars.commentOffset === 1) {
          return gqlBoardPostFound(audPost, [
            gqlBoardCommentRow({
              commentId: 'c-2',
              postId: 'post-aud',
              author: 'code-reviewer',
              content: 'Second page comment',
              createdAtIso: '2026-11-25T01:00:00Z',
              audience: { __typename: 'BoardAudienceTargets', targets: ['sangsu'] },
            }),
          ], {
            commentPage: { offset: 1, returned: 1, total: 2, nextOffset: null },
          })
        }
        expect(gql.vars.commentOffset).toBe(0)
        return gqlBoardPostFound(audPost, [
          gqlBoardCommentRow({
            commentId: 'c-1',
            postId: 'post-aud',
            author: 'dreamer',
            content: 'First page comment',
            createdAtIso: '2026-11-25T00:30:00Z',
          }),
        ], {
          commentPage: { offset: 0, returned: 1, total: 2, nextOffset: 1 },
        })
      }
      if (gql?.op === 'BoardTabPostsQuery') {
        expect(gql.vars.signalOnly).toBe(true)
        expect(gql.vars.excludeSystem).toBe(true)
        return gqlBoardPosts([audPost], {
          hasMore: true,
          filteredOutCount: 14,
          signalScanTruncated: true,
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    expect(container.textContent).toContain('@code-reviewer')
    expect(container.textContent).toContain('신호 필터가 오래된 글 일부를 건너뛰었을 수 있습니다.')
    expect(container.textContent).toContain('숨긴 글 14건')
    expect(container.textContent).toContain('First page comment')

    const loadMoreBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.includes('댓글 더 불러오기 (1 / 2)'),
    ) as HTMLButtonElement | undefined
    expect(loadMoreBtn).toBeDefined()
    loadMoreBtn!.click()
    await flushUi(4)

    expect(postRequests.some((v) => v.commentOffset === 1)).toBe(true)
    expect(container.textContent).toContain('Second page comment')
    expect(container.textContent).toContain('@sangsu')
  })

  it('BoardTab preserves loaded comment range 0-79 across SSE refresh and prevents gapped load-more cursor skips', async () => {
    const postId = 'p-paged-race'
    const post = gqlBoardPostRow({ postId, title: 'Race Post', body: 'Body', author: 'keeper' })
    const allComments = Array.from({ length: 120 }, (_, i) => gqlBoardCommentRow({
      commentId: `cm-${i}`,
      postId,
      parentId: null,
      author: 'keeper',
      content: `Comment #${i}`,
      createdAtIso: '2026-11-25T01:00:00Z',
    }))
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })

    // Enforce the real OCaml server contract (Board_types.Limits.max_comment_page_limit = 100):
    // reject commentLimit outside 1..100 via BoardPostInvalidPage and slice by the requested limit.
    // Also hold an offset=80 load-more response across an overlapping SSE refresh.
    let holdOffset80 = false
    let releaseOffset80!: () => void
    const requestedOffsets: number[] = []
    const requestedLimits: number[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === postId) {
        const offset = Number(gql.vars.commentOffset ?? 0)
        const limitRaw = gql.vars.commentLimit
        const limit = limitRaw == null ? 20 : Number(limitRaw)
        if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
          return gqlBoardPostInvalidPage(`comment_limit must be between 1 and 100 (got ${String(limitRaw)})`)
        }
        requestedOffsets.push(offset)
        requestedLimits.push(limit)
        const respond = () => {
          const rows = allComments.slice(offset, offset + limit)
          return gqlBoardPostFound(post, rows, {
            commentPage: {
              offset,
              returned: rows.length,
              total: allComments.length,
              nextOffset: offset + rows.length < allComments.length ? offset + rows.length : null,
            },
          })
        }
        if (offset === 80 && holdOffset80) {
          holdOffset80 = false
          return new Promise<Response>((resolve) => {
            releaseOffset80 = () => resolve(respond())
          })
        }
        return respond()
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId=${postId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    expect(container.textContent).toContain('댓글 더 불러오기 (40 / 120)')

    // Load page 2 (40..79) -> now 80 comments loaded
    const moreBtn1 = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
      b.textContent?.includes('댓글 더 불러오기 (40 / 120)'),
    )!
    moreBtn1.click()
    await flushUi(6)
    expect(container.textContent).toContain('댓글 더 불러오기 (80 / 120)')

    // Start loading page 3 (80..119) AND fire an overlapping board_comment SSE refresh
    holdOffset80 = true
    const moreBtn2 = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
      b.textContent?.includes('댓글 더 불러오기 (80 / 120)'),
    )!
    moreBtn2.click()
    await flushUi(2)
    expect(requestedOffsets).toContain(80)

    for (const listener of listeners) {
      listener({ event: 'board_comment', id: null, data: { post_id: postId }, raw: '' })
    }
    // Wait for the 450ms SSE debounce + multi-page refresh (0..39 + 40..79) to complete
    await vi.waitFor(
      () => {
        expect(container.textContent).toContain('댓글 더 불러오기 (80 / 120)')
      },
      { timeout: 2500 },
    )
    // Now release the stale overlapping offset=80 response (it was aborted / stale seq):
    // loaded range MUST stay contiguous at 80 / 120 (never drop 40-79 or jump to 120 with a gap!).
    releaseOffset80()
    await flushUi(6)
    expect(container.textContent).toContain('댓글 더 불러오기 (80 / 120)')
    expect(container.textContent).toContain('Comment #79')
    expect(requestedLimits.length).toBeGreaterThan(0)
    expect(requestedLimits.every((l) => l >= 1 && l <= 100)).toBe(true)
  })

  it('BoardTab preserves >400 loaded comments across SSE refresh within server comment_limit <= 100 and retains existing comments on continuation failure', async () => {
    const postId = 'p-deep-thread'
    const post = gqlBoardPostRow({ postId, title: 'Deep Thread', body: 'Body', author: 'keeper' })
    const allComments = Array.from({ length: 480 }, (_, i) => gqlBoardCommentRow({
      commentId: `deep-${i}`,
      postId,
      parentId: null,
      author: 'keeper',
      content: `DeepComment #${i}`,
      createdAtIso: '2026-11-25T01:00:00Z',
    }))
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })

    let failOffset40 = false
    const requestedLimits: number[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === postId) {
        const offset = Number(gql.vars.commentOffset ?? 0)
        const limitRaw = gql.vars.commentLimit
        const limit = limitRaw == null ? 20 : Number(limitRaw)
        if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
          return gqlBoardPostInvalidPage(`comment_limit must be between 1 and 100 (got ${String(limitRaw)})`)
        }
        requestedLimits.push(limit)
        if (offset === 40 && failOffset40) {
          return gqlBoardPostUnavailable('temporary 503 on page 2')
        }
        const rows = allComments.slice(offset, offset + limit)
        return gqlBoardPostFound(post, rows, {
          commentPage: {
            offset,
            returned: rows.length,
            total: allComments.length,
            nextOffset: offset + rows.length < allComments.length ? offset + rows.length : null,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId=${postId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    // Load 10 extra pages (total 440 / 480 comments > server 100 limit and > previous 400 cap!)
    for (let loaded = 40; loaded < 440; loaded += 40) {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.includes(`댓글 더 불러오기 (${loaded} / 480)`),
      )!
      btn.click()
      await flushUi(3)
    }
    expect(container.textContent).toContain('댓글 더 불러오기 (440 / 480)')
    expect(container.textContent).toContain('DeepComment #439')

    // 1. SSE refresh succeeds across all 11 pages with every request comment_limit <= 100 -> preserves all 440 comments & reading window!
    const requestsBeforeRefresh = requestedLimits.length
    for (const listener of listeners) {
      listener({ event: 'board_comment', id: null, data: { post_id: postId }, raw: '' })
    }
    await vi.waitFor(
      () => {
        expect(requestedLimits.length).toBeGreaterThanOrEqual(requestsBeforeRefresh + 11)
        expect(container.textContent).toContain('댓글 더 불러오기 (440 / 480)')
        expect(container.textContent).toContain('DeepComment #439')
      },
      { timeout: 3000 },
    )
    const refreshLimits = requestedLimits.slice(requestsBeforeRefresh)
    expect(refreshLimits).toHaveLength(11)
    expect(refreshLimits.every((l) => l >= 1 && l <= 100)).toBe(true)

    // 2. SSE refresh encounters BoardPostUnavailable on continuation page (offset=40) -> preserves 440 comments & surfaces error alert!
    failOffset40 = true
    for (const listener of listeners) {
      listener({ event: 'board_comment', id: null, data: { post_id: postId }, raw: '' })
    }
    await vi.waitFor(
      () => {
        expect(container.textContent).toContain('게시글 상세/댓글 조회 실패: temporary 503 on page 2')
      },
      { timeout: 3000 },
    )
    expect(container.textContent).toContain('댓글 더 불러오기 (440 / 480)')
    expect(container.textContent).toContain('DeepComment #439')
  })

  it('BoardTab recovers missed comments in the open post detail on observer reconnect and resync without board_comment frames', async () => {
    const postId = 'p-reconnect'
    const post = gqlBoardPostRow({ postId, title: 'Reconnect Thread', body: 'Body', author: 'keeper' })
    const comments = [
      gqlBoardCommentRow({ commentId: 'rc-1', postId, parentId: null, author: 'keeper', content: 'Before disconnect #1', createdAtIso: '2026-11-25T01:00:00Z' }),
      gqlBoardCommentRow({ commentId: 'rc-2', postId, parentId: null, author: 'keeper', content: 'Before disconnect #2', createdAtIso: '2026-11-25T01:01:00Z' }),
    ]
    const reconnectListeners = new Set<() => void>()
    const resyncListeners = new Set<(reason: string) => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.add(listener)
      return () => { resyncListeners.delete(listener) }
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === postId) {
        const offset = Number(gql.vars.commentOffset ?? 0)
        const limitRaw = gql.vars.commentLimit
        const limit = limitRaw == null ? 20 : Number(limitRaw)
        if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
          return gqlBoardPostInvalidPage('Limit_out_of_bounds')
        }
        const rows = comments.slice(offset, offset + limit)
        return gqlBoardPostFound(post, rows, {
          commentPage: {
            offset,
            returned: rows.length,
            total: comments.length,
            nextOffset: offset + rows.length < comments.length ? offset + rows.length : null,
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId=${postId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    expect(container.textContent).toContain('Before disconnect #2')
    expect(container.textContent).not.toContain('Added while disconnected')

    // 1. Comment added while disconnected; no board_comment frame arrives, only reconnect
    comments.push(gqlBoardCommentRow({
      commentId: 'rc-3',
      postId,
      parentId: null,
      author: 'keeper',
      content: 'Added while disconnected',
      createdAtIso: '2026-11-25T01:02:00Z',
    }))
    for (const listener of reconnectListeners) listener()
    await vi.waitFor(
      () => {
        expect(container.textContent).toContain('Added while disconnected')
      },
      { timeout: 2000 },
    )

    // 2. Another comment added across a stream gap; only observer_resync_required fires
    comments.push(gqlBoardCommentRow({
      commentId: 'rc-4',
      postId,
      parentId: null,
      author: 'keeper',
      content: 'Recovered via observer resync',
      createdAtIso: '2026-11-25T01:03:00Z',
    }))
    for (const listener of resyncListeners) listener('stream_gap')
    await vi.waitFor(
      () => {
        expect(container.textContent).toContain('Recovered via observer resync')
      },
      { timeout: 2000 },
    )
  })

  it('BoardTab maps metaJson typed media, broadcast audience, sub-boards, unsafe attachment rejection, and BoardPostInvalidPage on load-more', async () => {
    const safeSha = 'b'.repeat(64)
    const audioSha = 'c'.repeat(64)
    const post = gqlBoardPostRow({
      postId: 'post-media',
      title: 'Media & Union Parity',
      body: 'Audio and image check',
      author: 'composer-keeper',
      hearth: 'music',
      audience: { __typename: 'BoardAudienceBroadcast', broadcast: true },
      attachments: [
        {
          attachmentId: `att_${safeSha}`,
          sha256: safeSha,
          url: `/api/v1/attachments/att_${safeSha}`,
          mimeType: 'image/png',
          kind: 'IMAGE',
          bytes: 1024,
          width: 320,
          height: 180,
          filename: 'cover.png',
          origin: 'MODEL_GENERATED',
          createdAtUnix: 1_764_205_200,
          retention: 'permanent',
        },
        {
          attachmentId: 'att_evil',
          sha256: 'd'.repeat(64),
          url: 'https://evil.example/leak.png',
          mimeType: 'image/png',
          kind: 'IMAGE',
          bytes: 512,
          width: 100,
          height: 100,
          filename: 'leak.png',
          origin: 'USER_UPLOAD',
          createdAtUnix: 1_764_205_200,
          retention: 'permanent',
        },
      ],
      metaJson: JSON.stringify({
        attachments: [
          {
            kind: 'audio',
            name: 'Nocturne Draft',
            artifact: {
              _blob: {
                sha256: audioSha,
                bytes: 45_000,
                mime: 'audio/mpeg',
                preview: '[audio]',
              },
            },
          },
        ],
      }),
      replyCount: 2,
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([{ name: 'music', count: 1 }])
      if (gql?.op === 'BoardTabSubBoardsQuery') {
        return gqlBoardSubBoards([
          {
            subBoardId: 'sb-1',
            slug: 'music',
            name: 'Music Room',
            description: 'Audio drafts',
            access: 'MEMBERS_ONLY',
            postCount: 1,
          },
        ])
      }
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-media') {
        if (Number(gql.vars.commentOffset ?? 0) === 1) {
          return gqlBoardPostInvalidPage('comment_offset 1 is past the end of thread')
        }
        return gqlBoardPostFound(post, [
          gqlBoardCommentRow({
            commentId: 'c-media-1',
            postId: 'post-media',
            author: 'reviewer',
            content: 'Sounds clean',
          }),
        ], {
          commentPage: { offset: 0, returned: 1, total: 2, nextOffset: 1 },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId="post-media" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    // Broadcast audience rendered; safe same-origin attachment rendered while evil external URL rejected
    expect(container.textContent).toContain('@broadcast')
    expect(container.querySelector(`[data-attachment-id="att_${safeSha}"]`)).not.toBeNull()
    expect(container.querySelector('[data-attachment-id="att_evil"]')).toBeNull()
    // metaJson typed audio media rendered via BoardTypedMediaList
    expect(container.textContent).toContain('Nocturne Draft')
    // Sub-board from BoardSubBoardsReady rendered as `/music` chip
    expect(container.textContent).toContain('/music')

    // Load-more returning BoardPostInvalidPage surfaces detail error while keeping current comment
    const moreBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
      b.textContent?.includes('댓글 더 불러오기 (1 / 2)'),
    )!
    moreBtn.click()
    await flushUi(4)
    expect(container.textContent).toContain('추가 댓글 조회 실패: comment_offset 1 is past the end of thread')
    expect(container.textContent).toContain('Sounds clean')
  })

  it('keeps Wiki filters and links compact and shares the Memory time window', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('design-notes', {
            title: 'Design Notes',
            summary: 'Summary',
            author: 'sangsu',
            created: '2026-11-25T00:00:00Z',
            updated: '2026-11-26T00:00:00Z',
            tags: ['ux', 'dashboard'],
            backlinkCount: 1,
            outgoingLinkCount: 1,
            sourcesCount: 1,
            sha256: 'sha-design',
          }),
        ])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'design-notes') {
        return gqlWikiPage('design-notes', {
          title: 'Design Notes',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ux'],
          sha256: 'sha-design',
          bodyMarkdown: '# Hello Wiki',
          backlinks: ['overview'],
          outgoingLinks: [{ kind: 'PAGE', shape: null, target: 'architecture', text: 'Architecture', raw: 'architecture.md', line: 3, exists: true }],
        })
      }
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            source_kind: 'world_memory_db',
            inventory: { ledger_sha256: 'sha-world', claims_count: 1, facts_count: 1, conflicts_count: 0, excluded_count: 0 },
            claims: [],
            active_conflicts: [],
            briefing: { status: 'current', text: 'Briefing', source_ids_count: 1 },
            writers: { mode: 'running', error_count: 0, warn_count: 0, rows: [] },
          },
        }))
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            range: { window: '24h', from_rev: 1, to_rev: 2, from_unix: null, to_unix: null },
            counts: { added: 1, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 0, cold: 0, never_retrieved: 0, total_events: 1, unreadable_event_lines: 0 },
            added: [{ claim_id: 'c-1', claim: 'Compact UI saves vertical space' }],
            updated: [],
            retracted: [],
            ticks: [],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    const filters = container.querySelector<HTMLDetailsElement>('.kn-wiki-filters')!
    expect(filters.open).toBe(false)
    filters.querySelector('summary')!.click()
    const tagFilter = filters.querySelector<HTMLSelectElement>('[data-testid="wiki-tag-filter"]')!
    expect([...tagFilter.options].map(option => option.value)).toContain('ux')
    const linksDisclosure = await vi.waitFor(() => {
      const links = container.querySelector<HTMLDetailsElement>('[data-testid="wiki-links-disclosure"]')
      expect(links).not.toBeNull()
      return links!
    })
    expect(linksDisclosure?.open).toBe(false)
    expect(linksDisclosure?.querySelector('summary')?.textContent).toContain('Backlinks 1 · Outgoing 1')

    // Memory tab collapses Temporal Diff raw JSON
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    // One switch on screen picks the period, in the list and in the details.
    const periodSwitches = () => [...container.querySelectorAll('[data-testid="period-switch"]')].filter((el) => !el.closest('[hidden]'))
    expect(periodSwitches()).toHaveLength(1)
    within(container).getByText('관계와 상세', { selector: 'button' }).click()
    await flushUi()
    expect(periodSwitches()).toHaveLength(1)
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    diffTab.click()
    await flushUi()
    const diffEntry = container.querySelector<HTMLDetailsElement>('[data-testid="memory-diff-entry"]')
    expect(diffEntry).not.toBeNull()
    expect(diffEntry?.open).toBe(false)
    expect(diffEntry?.querySelector('summary')?.textContent).toContain('Compact UI saves vertical space')
  })

  it('Wiki pane switch: "+ 새 페이지" shows the editor, the second time as the first', async () => {
    globalThis.fetch = vi.fn(async () => gqlWikiIndex([])) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const paneButtons = () => [...container.querySelectorAll<HTMLButtonElement>('.md-switch-btn')]
    const newPage = () => [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '+ 새 페이지')!

    // No page yet: the list, and no detail to switch to.
    expect(paneButtons().map((b) => b.textContent)).toEqual(['Wiki 인덱스', 'Wiki 본문'])
    expect(shownPane()).toBe('master')
    expect(paneButtons()[1]!.disabled).toBe(true)

    newPage().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail textarea')).not.toBeNull()

    paneButtons()[0]!.click()
    await flushUi(2)
    expect(shownPane()).toBe('master')

    // The new page is what is selected already: the button still shows it.
    newPage().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    // Given up, it leaves the reader where it was asked for.
    const cancel = [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')].find((b) => b.textContent?.trim() === '취소')!
    cancel.click()
    await flushUi(2)
    expect(shownPane()).toBe('master')
  })

  it('Wiki pane switch: a new page given up shows the list, not the page that was selected before it', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([gqlWikiRow('page-a', { title: 'Page A' })])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        return gqlWikiPage('page-a', { title: 'Page A', bodyMarkdown: 'Body of page-a' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const buttonNamed = (scope: string, label: string) =>
      [...container.querySelectorAll<HTMLButtonElement>(`${scope} button`)].find((b) => b.textContent?.trim() === label)!

    // The first page is selected on load. Nobody picked it.
    expect(shownPane()).toBe('master')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of page-a')

    buttonNamed('.md-master', '+ 새 페이지').click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    buttonNamed('.md-detail', '취소').click()
    await flushUi(2)
    expect(shownPane()).toBe('master')

    // Giving up an edit of the page is not leaving it.
    container.querySelector<HTMLButtonElement>('.md-master [role="listitem"] button')!.click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
    buttonNamed('.md-detail', '편집').click()
    await flushUi(2)
    buttonNamed('.md-detail', '취소').click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
  })

  it('Board opens on the detail pane for a link to a post, where a post that cannot be read says so', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([])
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-gone') {
        return gqlBoardPostUnavailable('Board read failed')
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId="post-gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail [role="alert"]')?.textContent).toContain('게시글 상세/댓글 조회 실패: Board read failed')
    expect(container.querySelector('.md-detail')?.textContent).not.toContain('게시글을 찾지 못했습니다.')
  })

  it('Wiki opens on the detail for a link to one page', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('page-a', { title: 'Page A' }),
          gqlWikiRow('page-b', { title: 'Page B' }),
        ])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') {
        return gqlWikiPage('page-b', {
          title: 'Page B',
          bodyMarkdown: 'Body of the linked page',
          backlinks: ['page-a'],
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        return gqlWikiPage('page-a', {
          title: 'Page A',
          bodyMarkdown: 'Body of the page that links to it',
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-b" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')

    // As it is first drawn, before anything is read: the page, on its way.
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Wiki 페이지 불러오는 중…')

    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of the linked page')

    // A backlink followed from the page is read where the page was.
    container.querySelector<HTMLButtonElement>('.md-detail .kn-chips .btn-ghost')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of the page that links to it')
  })

  it('Artifacts opens on the detail for a link to one artifact', async () => {
    const artifact = (id: string, title: string) => ({
      id, revision: 1, title, summary: '', format: 'markdown', author: 'sangsu',
      created_at: '2026-11-24T05:00:00Z', body: { _blob: { sha256: 'b'.repeat(64), bytes: 64 } },
      task_id: null, goal_id: null,
    })
    const first = artifact(`artifact-${'1'.repeat(32)}`, 'First report')
    const linked = artifact(`artifact-${'2'.repeat(32)}`, 'Linked report')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [first, linked], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === linked.id) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: linked, content: 'Text of the linked report', revisions: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${linked.id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    // As it is first drawn, before anything is read: the artifact, on its way.
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('산출물 본문 불러오는 중…')

    await flushUi()
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Linked report')
  })

  it('reads World Memory again when the observer says earlier reads may be behind', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const reconnectListeners = new Set<() => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    })
    const frameListeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    })
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1732430000 }
    // Bodies that decode, so the reads hold values and a re-read must get past the cache.
    const world = { ...envelope, data: {
      source: 'world_memory_db',
      ledger_state: 'available',
      inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 1, facts_count: 1, conflicts_count: 0, excluded_count: 0 },
      world_mvcc: { digest_revision: 1, digest_sha256: 'dig-1', edges_count: 0, index_count: 1, canonical_count: 1, wiki_count: 0, artifact_count: 0, resource_count: 0 },
      claims: [{ claim_id: 'c-1', claim: 'main is squash-only', stage: 'canonical', supporting_keepers: ['sangsu'], support_count: 1, has_source_bound: true }],
      active_conflicts: [],
      briefing: { status: 'current', text: 'System healthy.', source_ids_count: 1 },
      recent_batches: { status: 'available', error: null, last_committed_seq: 1, committed_changes_count: 0, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
      librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
    } }
    const diff = { ...envelope, data: {
      scope: { kind: 'world' },
      range: { window: '24h', from_rev: 1, to_rev: 1, from_unix: null, to_unix: null },
      counts: { total_claims_now: 1, added: 0, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
      retrieval_heat: { status: 'complete', hot: 0, warm: 0, cold: 0, never_retrieved: 1, total_events: 0, unreadable_event_lines: 0 },
      revisions: [], added: [], updated: [], retracted: [], unparseable_timestamps: 0,
    } }
    const fetchedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody(world))
      if (url.startsWith('/api/v1/memory/diff')) return jsonResponse(diff)
      return jsonResponse({})
    }) as typeof fetch
    const worldReads = () => fetchedUrls.filter(url => isWorldMemoryGraphql(url)).length
    const reads = (path: string) => fetchedUrls.filter(url => url.startsWith(path)).length

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([1, 1])
    expect(container.textContent).not.toContain('조회 실패')
    expect(reconnectListeners.size).toBeGreaterThan(0)

    // What the observer does on a stream that may have left readers behind.
    resourceCache.invalidateAll()
    for (const listener of reconnectListeners) listener()
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([2, 2])

    // The server names the shared memory twice at once. One more read answers both.
    resourceCache.invalidateTopic('world_memory')
    for (let i = 0; i < 2; i++) {
      for (const listener of frameListeners) {
        listener({ event: 'message', id: null, data: { type: 'workspace_dataset_changed', dataset: 'world_memory' }, raw: '' })
      }
    }
    await vi.waitFor(() => expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([3, 3]))
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([3, 3])
  })

  describe('a link to one item, and the list read again', () => {
    const wikiFetch = (slugs: readonly string[]) => vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex(slugs.map((slug) => gqlWikiRow(slug, { title: `Title of ${slug}` })))
      }
      if (gql?.op === 'WikiPageDetailQuery' && typeof gql.vars.slug === 'string') {
        return slugs.includes(gql.vars.slug)
          ? gqlWikiPage(gql.vars.slug, { title: `Title of ${gql.vars.slug}` })
          : jsonResponse({ errors: [{ message: 'no such page' }] })
      }
      if (gql?.op === 'WikiTabLinkedPageQuery' && typeof gql.vars.slug === 'string') {
        return jsonResponse({
          data: {
            wikiPages: slugs.includes(gql.vars.slug) ? [gqlWikiRow(gql.vars.slug)] : [null],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    const artifact = (digit: string, title: string) => ({
      id: `artifact-${digit.repeat(32)}`, revision: 1, title, summary: '', format: 'markdown', author: 'sangsu',
      created_at: '2026-11-24T05:00:00Z', body: { _blob: { sha256: 'b'.repeat(64), bytes: 64 } },
      task_id: null, goal_id: null,
    })
    const artifactFetch = (artifacts: readonly ReturnType<typeof artifact>[]) => vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts, diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const id = parseGqlVariables(url).artifactId
        const found = artifacts.find((one) => one.id === id)
        if (found) return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: found, content: `Text of ${found.title}`, revisions: [] }))
        if (typeof id === 'string') {
          return jsonResponse({
            data: { publishedArtifact: { __typename: 'PublishedArtifactNotFound', artifactId: id } },
          })
        }
      }
      return jsonResponse({})
    }) as typeof fetch
    const detail = () => container.querySelector('.md-detail')!
    const selectedRows = () => [...container.querySelectorAll('.kn-row-btn[data-selected="true"]')]

    it('Wiki says a linked page is not in the list, and shows no other page in its place', async () => {
      globalThis.fetch = wikiFetch(['page-a'])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()

      expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
      const absent = detail().querySelector('[data-testid="linked-item-absent"]')
      expect(absent?.textContent?.replace(/\s+/g, ' ').trim()).toBe('이 링크가 가리키는 Wiki 페이지(page-gone)가 목록에 없습니다.')
      // Why the page could not be read stays beside it.
      expect(detail().querySelector('[role="alert"]')).not.toBeNull()
      expect(detail().textContent).not.toContain('Body of page-a')
      expect(selectedRows()).toHaveLength(0)
    })

    it('Wiki keeps the page picked after a link when the index is read again', async () => {
      globalThis.fetch = wikiFetch(['page-a', 'page-b'])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-b" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(detail().textContent).toContain('Body of page-b')

      const rowOfA = [...container.querySelectorAll<HTMLButtonElement>('button.kn-row-btn')]
        .find((button) => button.textContent?.includes('Title of page-a'))!
      rowOfA.click()
      await flushUi()
      expect(detail().textContent).toContain('Body of page-a')

      observer.rereadMountedViews()
      await flushUi()
      expect(detail().textContent).toContain('Body of page-a')
      expect(selectedRows().map((row) => row.textContent)).toEqual([expect.stringContaining('Title of page-a')])
    })

    it('Artifacts says a linked artifact is not in the list, and shows no other in its place', async () => {
      const first = artifact('1', 'First report')
      const gone = `artifact-${'9'.repeat(32)}`
      globalThis.fetch = artifactFetch([first])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${gone} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()

      expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
      const absent = detail().querySelector('[data-testid="linked-item-absent"]')
      expect(absent?.textContent?.replace(/\s+/g, ' ').trim()).toBe(`이 링크가 가리키는 산출물(${gone})가 목록에 없습니다.`)
      expect(detail().querySelector('[role="alert"]')).not.toBeNull()
      expect(detail().textContent).not.toContain('First report')
      expect(selectedRows()).toHaveLength(0)
    })

    it('Artifacts keeps the artifact picked after a link when the list is read again', async () => {
      const first = artifact('1', 'First report')
      const linked = artifact('2', 'Linked report')
      globalThis.fetch = artifactFetch([first, linked])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${linked.id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(detail().textContent).toContain('Text of Linked report')

      const rowOfFirst = [...container.querySelectorAll<HTMLButtonElement>('button.kn-row-btn')]
        .find((button) => button.textContent?.includes('First report'))!
      rowOfFirst.click()
      await flushUi()
      expect(detail().textContent).toContain('Text of First report')

      observer.rereadMountedViews()
      await flushUi()
      expect(detail().textContent).toContain('Text of First report')
      expect(selectedRows().map((row) => row.textContent)).toEqual([expect.stringContaining('First report')])
    })
  })

  it('Wiki pane switch: a search result, a lint finding and a log entry each show their page, picked again or not', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') {
        return gqlWikiSearch([
          {
            slug: 'page-b',
            title: 'Page B',
            summary: '',
            source: 'OBSERVATION',
            updated: '2026-11-24T05:00:00Z',
            revision: 1,
            tags: [],
            score: 1,
            matchTier: 'WHOLE_QUERY',
            snippets: [],
          },
        ], { query: 'b' })
      }
      if (gql?.op === 'WikiLogPanelQuery') {
        return gqlWikiLog([
          { idx: 0, writtenAt: 1732430000, action: 'updated', revision: 1, page: 'page-b', author: 'librarian', note: null },
        ])
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex(
          [gqlWikiRow('page-a', { title: 'Page A' }), gqlWikiRow('page-b', { title: 'Page B' })],
          { lint: gqlWikiIndexLint({
            totalFindings: 1,
            counts: [{ kind: 'BROKEN_LINK', count: 1 }],
            findings: [{ kind: 'BROKEN_LINK', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: 'Link to a page that is not there' }],
          }) },
        )
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') return gqlWikiPage('page-a', { title: 'Page A' })
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') return gqlWikiPage('page-b', { title: 'Page B' })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const toList = async () => {
      container.querySelector<HTMLButtonElement>('.md-switch-btn')!.click()
      await flushUi(2)
      expect(shownPane()).toBe('master')
    }
    const detailText = () => container.querySelector('.md-detail')!.textContent

    expect(shownPane()).toBe('master')

    const search = container.querySelector<HTMLInputElement>('.md-master input[type="search"]')!
    search.value = 'b'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi()
    const result = () => container.querySelector<HTMLButtonElement>('.kn-search-results .kn-row-btn')!
    result().click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-b')

    // The page of the result is the selected one now: picking it again shows it again.
    await toList()
    result().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    await toList()
    await selectWikiView(container, 'lint')
    await flushUi()
    container.querySelector<HTMLButtonElement>('.md-master .kn-card-row')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-a')

    await toList()
    await selectWikiView(container, 'log')
    await flushUi()
    container.querySelector<HTMLButtonElement>('.md-master .kn-card-row')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-b')
  })

  it('hides Wiki create/edit controls for non-admin workers and hides create hint on empty index', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'ops-runbook') {
        return gqlWikiPage('ops-runbook', {
          title: 'Ops Runbook',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ops'],
          sha256: 'sha-1',
          bodyMarkdown: 'Read-only body',
        })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('ops-runbook', {
            title: 'Ops Runbook',
            summary: 'Summary',
            author: 'sangsu',
            tags: ['ops'],
            updated: '2026-11-26T00:00:00Z',
            sha256: 'sha-1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    expect(container.textContent).toContain('Ops Runbook')
    const writeButtons = [...container.querySelectorAll('button')].filter((b) =>
      b.textContent?.includes('+ 새 페이지') || b.textContent?.trim() === '편집',
    )
    expect(writeButtons).toHaveLength(0)

    // Empty index hides "+ 새 페이지" hint for workers
    render(null, { container })
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = vi.fn(async () => gqlWikiIndex([])) as typeof fetch
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)
    expect(container.textContent).toContain('등록된 Wiki 페이지가 없습니다.')
    expect(container.textContent).not.toContain('+ 새 페이지')
  })

  it('surfaces explicit decode errors for malformed non-array Wiki payloads instead of showing empty states', async () => {
    let indexAttempts = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabIndexQuery') {
        indexAttempts += 1
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0, pagesReadable: 0, pagesUnreadable: 0,
              pages: indexAttempts === 1 ? 'oops' : [],
              unreadablePages: [],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      if (gql?.op === 'WikiTabLintQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0, pagesReadable: 0, pagesUnreadable: 0,
              pages: [],
              unreadablePages: [],
              lint: gqlWikiIndexLint({ findings: { bad: true } }),
            },
          },
        })
      }
      if (gql?.op === 'WikiLogPanelQuery') {
        return jsonResponse({
          data: {
            wikiLog: { totalLines: 0, unknownAction: 0, unreadableLine: 0, limit: 100, entries: 'not-an-array' },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const indexAlert = container.querySelector('[role="alert"]')
      expect(indexAlert?.textContent).toContain('pages')
    })
    expect(container.textContent).not.toContain('등록된 Wiki 페이지가 없습니다.')

    rereadButton().click()
    await flushUi()
    await selectWikiView(container, 'lint')
    observer.rereadMountedViews()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Lint 보고서 조회 불가')
      expect(container.textContent).toContain('findings')
    })
    expect(container.textContent).not.toContain('Lint 경고가 없습니다')

    await selectWikiView(container, 'log')
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Wiki 로그 조회 불가')
      expect(container.textContent).toContain('entries')
    })
    expect(container.textContent).not.toContain('기록된 Wiki 로그가 없습니다.')
  })

  it('rejects non-object Wiki search items', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') {
        return jsonResponse({
          data: {
            wikiSearch: { query: 'ops', limit: 30, results: ['oops'] },
          },
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'ops-runbook') {
        return gqlWikiPage('ops-runbook', {
          title: 'Ops Runbook',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ops'],
          sha256: 'sha-1',
          bodyMarkdown: 'Good body',
        })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('ops-runbook', {
            title: 'Ops Runbook',
            summary: 'Summary',
            tags: ['ops'],
            updated: '2026-11-26T00:00:00Z',
            sha256: 'sha-1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Good body')
    })

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"]')!
    searchInput.value = 'ops'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(5)
    const searchForm = searchInput.closest('form')!
    searchForm.querySelector<HTMLButtonElement>('button[type="submit"]')!.click()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Wiki 검색 실패')
    })
  })

  it('surfaces a null Wiki index page as a decode error', async () => {
    // Wiki index pages: [null] must surface explicit decode alert instead of crashing or coercing to empty
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlRequest(input, init)?.op === 'WikiTabIndexQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 1,
              pagesReadable: 1,
              pagesUnreadable: 0,
              pages: [null],
              unreadablePages: [],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert?.textContent).toContain('pages[0]')
    })
  })

  it('enforces unified RBAC across Artifacts, Memory, and Board moderation for Admin, Worker, and Player', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse({ error: { code: 'not_found', message: 'not found' } }, 404)
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 2,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: { scope: 'world', window: '24h', buckets: [], summary: { promoted: 0, retracted: 0, net_total: 0 } },
        })
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [], diagnostics: [] }))
      }
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') {
        return gqlBoardPosts([
          gqlBoardPostRow({
            postId: 'post-rbac-1',
            title: 'Worker read post',
            body: 'Hello board',
            author: 'sangsu',
            hearth: 'ops',
            createdAtIso: '2026-11-26T00:00:00Z',
            replyCount: 0,
          }),
        ])
      }
      if (gql?.op === 'BoardTabPostQuery' && gql.vars.id === 'post-rbac-1') {
        return gqlBoardPostFound(
          gqlBoardPostRow({
            postId: 'post-rbac-1',
            title: 'Worker read post',
            body: 'Hello board',
            author: 'sangsu',
            hearth: 'ops',
            createdAtIso: '2026-11-26T00:00:00Z',
            replyCount: 0,
          }),
          [],
        )
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    // 1. Admin: Artifacts reads GraphQL PublishedArtifactsListQuery; Memory reads GraphQL WorldMemory without legacy fallback
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    expect(seenUrls.some((u) => isPublishedArtifactsListGqlUrl(u))).toBe(true)

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    expect(seenUrls.some((u) => isWorldMemoryGraphql(u))).toBe(true)

    // 2. Worker: Board hides Pin & Delete (CanAdmin) while allowing member reads/writes, and reads Artifacts
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'worker' })
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" entityId="post-rbac-1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    const buttons = [...container.querySelectorAll('button')].map((b) => b.textContent ?? '')
    expect(buttons.some((t) => t.includes('고정') || t.includes('삭제'))).toBe(false)

    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls.some((u) => isPublishedArtifactsListGqlUrl(u))).toBe(true)

    // 3. Player: denied Artifacts, Memory, and Wiki (0 fetches)
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(container.querySelector('[data-testid="artifacts-admin-locked"]')).not.toBeNull()
    expect(seenUrls).toEqual([])

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls).toEqual([])

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="index" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls).toEqual([])
  })

  it('wires data-shortcut-search and IME-safe KeyJ/KeyK/Enter navigation on BoardTab, WikiTab, and ArtifactsTab', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const post1 = gqlBoardPostRow({ postId: 'p-nav-1', title: 'First post', body: 'One', author: 'alpha', hearth: 'ops', createdAtIso: '2026-11-26T00:00:00Z', replyCount: 0 })
    const post2 = gqlBoardPostRow({ postId: 'p-nav-2', title: 'Second post', body: 'Two', author: 'beta', hearth: 'ops', createdAtIso: '2026-11-26T00:01:00Z', replyCount: 0 })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
      if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
      if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts([post1, post2])
      if (gql?.op === 'BoardTabPostQuery') {
        const picked = gql.vars.id === 'p-nav-2' ? post2 : post1
        return gqlBoardPostFound(picked, [])
      }
      if (graphqlOperation(url, init) === 'WikiTabIndexQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0,
              pagesReadable: 0,
              pagesUnreadable: 0,
              pages: [],
              unreadablePages: [],
              tags: [],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [], diagnostics: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.kn-board-row').length).toBe(2)
    })
    expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    const boardSearch = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!

    // "/" focuses the Board search input, then blur back to body.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(boardSearch)
    act(() => boardSearch.blur())

    // Composing IME keydown must be ignored.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', isComposing: true, bubbles: true, cancelable: true }))
    })
    expect(container.querySelectorAll('.kn-board-row')[0]?.getAttribute('data-selected')).toBe('true')

    // Non-composing Korean IME KeyJ moves cursor to row 2 without changing selection yet.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    expect(container.querySelectorAll('.kn-board-row')[1]?.getAttribute('data-kbd-cursor')).toBe('true')
    expect(container.querySelectorAll('.kn-board-row')[0]?.getAttribute('data-selected')).toBe('true')

    // Enter on an interactive control must NOT be hijacked.
    const filterSummary = document.createElement('summary')
    container.appendChild(filterSummary)
    const enterOnSummary = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    act(() => {
      filterSummary.dispatchEvent(enterOnSummary)
    })
    expect(enterOnSummary.defaultPrevented).toBe(false)
    expect(container.querySelectorAll('.kn-board-row')[0]?.getAttribute('data-selected')).toBe('true')
    filterSummary.remove()

    // Enter on non-interactive body selects the cursor row.
    act(() => {
      document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.kn-board-row')[1]?.getAttribute('data-selected')).toBe('true')
    })

    // WikiTab tags WikiSearchResults search input.
    render(null, { container })
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    })

    // ArtifactsTab marks its search input with data-shortcut-search="true".
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    })
  })

  it('mounts and focuses offscreen BoardTab rows via VirtualList on repeated KeyJ/KeyK', async () => {
    const viewportSpy = vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('vlist') ? 240 : 0
    })
    try {
      authSession.value = makeSignedInSession({ role: 'admin' })
      const posts = Array.from({ length: 60 }, (_, i) => gqlBoardPostRow({
        postId: `p-virt-${i}`,
        title: `Post ${i}`,
        body: `Body ${i}`,
        author: 'alpha',
        hearth: 'ops',
        createdAtIso: new Date(Date.UTC(2026, 10, 26, 0, i, 0)).toISOString(),
        replyCount: 0,
      }))
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const gql = parseGraphqlRequest(input, init)
        if (gql?.op === 'BoardTabHearthsQuery') return gqlBoardHearths([])
        if (gql?.op === 'BoardTabSubBoardsQuery') return gqlBoardSubBoards([])
        if (gql?.op === 'BoardTabPostsQuery') return gqlBoardPosts(posts)
        if (gql?.op === 'BoardTabPostQuery') {
          const picked = posts.find((p) => p.postId === gql.vars.id) ?? posts[0]!
          return gqlBoardPostFound(picked, [])
        }
        return jsonResponse({})
      }) as typeof fetch

      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="board" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => {
        expect(container.querySelectorAll('.vlist-row').length).toBeGreaterThan(0)
      })
      const rowButton = (index: number) =>
        container.querySelector<HTMLButtonElement>(`.vlist-row[data-index="${index}"] > button`)
      expect(rowButton(20)).toBeNull()

      // First KeyJ enters the VirtualList through navRef.focusIndex; subsequent KeyJ presses
      // route through VirtualList.onRowKeyDown and mount row 20 even though it started unmounted.
      for (let step = 0; step < 20; step++) {
        act(() => {
          const target = document.activeElement instanceof HTMLButtonElement ? document.activeElement : window
          target.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
        })
      }
      await vi.waitFor(() => {
        expect(rowButton(20)).not.toBeNull()
        expect(document.activeElement).toBe(rowButton(20))
      })
      expect(rowButton(20)?.getAttribute('data-kbd-cursor')).toBe('true')
      expect(container.querySelectorAll('.vlist-row').length).toBeLessThan(35)

      act(() => {
        document.activeElement?.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅏ', code: 'KeyK', bubbles: true, cancelable: true }))
      })
      await vi.waitFor(() => {
        expect(document.activeElement).toBe(rowButton(19))
      })
    } finally {
      viewportSpy.mockRestore()
    }
  })
})
