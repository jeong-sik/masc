// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { resourceCache } from '../core/resource-cache'
import { h } from '../lib/html'
import { ok } from '../lib/result'
import { entityPath, ROUTE } from '../routes/paths'
import { currentRoute, resetRouterForTests, routeAddress } from '../routes/router'
import { makePlayerSession, makeSignedInSession } from '../test-support/auth-session'
import { keeperRosterSources } from '../core/observer'
import { keeperRosterRows } from '../test-support/keeper-rows'
import type { KeeperListing } from '../workspaces/keepers/keeper-roster-read'
import { CommandPalette } from './command-palette'
import { parsePaletteQuery } from './command-palette-entities'
import {
  GLOBAL_SEARCH_DEBOUNCE_MS,
  GLOBAL_SEARCH_SCOPED_LIMIT,
  GLOBAL_SEARCH_UNIFIED_LIMIT,
  buildGlobalSearchCommands,
  globalSearchBoardCommentPath,
  globalSearchFilePath,
  mergeGlobalSearchMatches,
  type GlobalSearchPayload,
} from './command-palette-global-search'
import { readPaletteMru } from './command-palette-mru'
import { commandPaletteOpen, resetShellStateForTests } from './shell-state'

const ADMIN = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
const PLAYER = makePlayerSession()

function parseGraphqlRequest(
  input: RequestInfo | URL,
  init?: RequestInit,
): {
  readonly operationName: string | null
  readonly variables: Record<string, unknown>
} {
  const url = new URL(String(input), window.location.origin)
  if (url.pathname !== '/graphql') {
    return { operationName: null, variables: {} }
  }
  const opParam = url.searchParams.get('operationName')
  const varsParam = url.searchParams.get('variables')
  if (opParam || varsParam) {
    let variables: Record<string, unknown> = {}
    if (varsParam) {
      try {
        variables = JSON.parse(varsParam) as Record<string, unknown>
      } catch {
        variables = {}
      }
    }
    return { operationName: opParam, variables }
  }
  if (typeof init?.body === 'string' && init.body.trim().startsWith('{')) {
    try {
      const body = JSON.parse(init.body) as {
        operationName?: string
        variables?: Record<string, unknown>
      }
      return {
        operationName: body.operationName ?? null,
        variables: body.variables ?? {},
      }
    } catch {
      return { operationName: null, variables: {} }
    }
  }
  return { operationName: null, variables: {} }
}

function emptyGlobalSearchPayload(
  overrides: Partial<GlobalSearchPayload> = {},
): GlobalSearchPayload {
  return {
    query: 'q',
    limitPerBucket: GLOBAL_SEARCH_UNIFIED_LIMIT,
    scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
    totalHitCount: 0,
    buckets: [],
    degradedBuckets: [],
    unsearchedSandboxes: [],
    ...overrides,
  }
}

function fullSevenHitPayload(query = 'scheduler'): GlobalSearchPayload {
  return {
    query,
    limitPerBucket: GLOBAL_SEARCH_UNIFIED_LIMIT,
    scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
    totalHitCount: 7,
    buckets: [
      {
        scope: 'BOARD_POSTS',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchBoardPostHit',
          nodeId: 'BoardPost:bp-101',
          postId: 'bp-101',
          title: 'Scheduler rollout notes',
          snippet: 'Verified scheduler retry backoff in staging',
          author: 'sangsu',
          hearth: 'ops',
          visibility: 'INTERNAL',
          replyCount: 4,
          updatedAt: '2026-12-31T10:00:00Z',
        }],
      },
      {
        scope: 'BOARD_COMMENTS',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchBoardCommentHit',
          nodeId: 'BoardComment:bc-55',
          commentId: 'bc-55',
          postId: 'bp-101',
          postTitle: 'Scheduler rollout notes',
          offset: 2,
          author: 'dreamer',
          snippet: 'Scheduler jitter prevented thundering herd',
          createdAt: '2026-12-31T10:15:00Z',
        }],
      },
      {
        scope: 'WIKI',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchWikiHit',
          nodeId: 'WikiPage:scheduler-design',
          slug: 'scheduler-design',
          title: 'Scheduler Architecture',
          summary: 'Bounded scheduler queues',
          snippet: 'The scheduler assigns fibers fairly',
          snippetLine: 42,
          score: 0.95,
          updated: '2026-12-31T09:00:00Z',
          tags: ['runtime', 'scheduler'],
        }],
      },
      {
        scope: 'TASKS',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchTaskHit',
          nodeId: 'Task:task-88',
          taskId: 'task-88',
          title: 'Audit scheduler cancellation',
          snippet: 'Ensure Eio.Cancel propagates in scheduler loop',
          status: 'IN_PROGRESS',
          priority: 1,
          assignee: 'sangsu',
          updatedAt: '2026-12-31T08:00:00Z',
        }],
      },
      {
        scope: 'GOALS',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchGoalHit',
          nodeId: 'Goal:goal-12',
          goalId: 'goal-12',
          title: 'Reliable scheduler failover',
          snippet: 'Zero dropped jobs across restarts',
          phase: 'EXECUTING',
          priority: 1,
          updatedAt: '2026-12-31T07:00:00Z',
        }],
      },
      {
        scope: 'FILES',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchFileHit',
          repositoryId: 'repo-masc',
          repositoryName: 'masc',
          path: 'lib/scheduler/loop.ml',
          matchedLine: 118,
          snippet: 'let run_scheduler ~clock ~sw =',
          matchKind: 'CONTENT',
        }],
      },
      {
        scope: 'MEMOS',
        status: 'OK',
        hitCount: 1,
        truncated: false,
        searchedRootCount: 1,
        unsearchedSandboxCount: 0,
        hits: [{
          __typename: 'GlobalSearchMemoHit',
          repositoryId: 'repo-masc',
          repositoryName: 'masc',
          path: 'lib/scheduler/loop.ml',
          memoLine: 121,
          author: 'sangsu',
          kind: 'DECISION',
          text: 'Keep scheduler poll interval fixed without exponential backoff',
        }],
      },
    ],
    degradedBuckets: [],
    unsearchedSandboxes: [],
  }
}

function emptyNonGlobalGraphqlResponse(operationName: string | null): Response {
  if (operationName === 'WikiTabIndexQuery') {
    return Response.json({
      data: {
        wikiIndex: {
          pagesTotal: 0,
          pagesReadable: 0,
          pagesUnreadable: 0,
          pages: {
            totalCount: 0,
            edges: [],
            pageInfo: { endCursor: null, hasNextPage: false },
          },
          tags: [],
          sources: [],
          lint: { totalFindings: 0 },
        },
      },
    })
  }
  return Response.json({
    data: {
      boardPosts: { edges: [], unreadableSources: [] },
      publishedArtifacts: {
        __typename: 'PublishedArtifactsListing',
        publishedArtifacts: [],
        diagnostics: [],
      },
    },
  })
}

describe('CommandPalette Query.globalSearch integration', () => {
  beforeEach(() => {
    localStorage.clear()
    bumpSessionEpoch()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetShellStateForTests()
    resetAuthStateForTests()
    resetRouterForTests(ROUTE.lanes)
    authSession.value = ADMIN
  })

  afterEach(() => {
    commandPaletteOpen.value = false
    cleanup()
    localStorage.clear()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetShellStateForTests()
    resetAuthStateForTests()
    resetRouterForTests()
    vi.useRealTimers()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('parses :file and ~memo prefixes without conflicting with @, #, !, or >', () => {
    expect(parsePaletteQuery(':file')).toEqual({ scope: 'files', term: '', hasPrefix: true, prefix: ':file' })
    expect(parsePaletteQuery(':file lib/auth.ml')).toEqual({ scope: 'files', term: 'lib/auth.ml', hasPrefix: true, prefix: ':file' })
    expect(parsePaletteQuery('  :FILE   router.ts  ')).toEqual({ scope: 'files', term: 'router.ts', hasPrefix: true, prefix: ':file' })
    expect(parsePaletteQuery('~memo')).toEqual({ scope: 'memos', term: '', hasPrefix: true, prefix: '~memo' })
    expect(parsePaletteQuery('~memo decision retry')).toEqual({ scope: 'memos', term: 'decision retry', hasPrefix: true, prefix: '~memo' })
    expect(parsePaletteQuery(':filename')).toEqual({ scope: 'all', term: ':filename', hasPrefix: false, prefix: null })
    expect(parsePaletteQuery('~memory')).toEqual({ scope: 'all', term: '~memory', hasPrefix: false, prefix: null })
    expect(parsePaletteQuery('@sangsu')).toEqual({ scope: 'keepers', term: 'sangsu', hasPrefix: true, prefix: '@' })
    expect(parsePaletteQuery('#task-1')).toEqual({ scope: 'tasks', term: 'task-1', hasPrefix: true, prefix: '#' })
    expect(parsePaletteQuery('!goal-1')).toEqual({ scope: 'goals', term: 'goal-1', hasPrefix: true, prefix: '!' })
    expect(parsePaletteQuery('> theme')).toEqual({ scope: 'commands', term: 'theme', hasPrefix: true, prefix: '>' })
  })

  it('performs ZERO network fetches when closed, on empty open, on empty :file / ~memo prefixes, or for non-members', async () => {
    vi.useFakeTimers()
    const fetchSpy = vi.fn(async () => Response.json({ data: {} }))
    vi.stubGlobal('fetch', fetchSpy)

    // Closed palette: 0 fetches
    commandPaletteOpen.value = false
    const { container, rerender } = render(h(CommandPalette, {}))
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()

    // Open with empty query: 0 fetches
    await act(async () => { commandPaletteOpen.value = true })
    rerender(h(CommandPalette, {}))
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()

    // Empty :file prefix and ~memo prefix: 0 fetches + clear prompt text
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    fireEvent.input(input, { target: { value: ':file ' } })
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(container.querySelector('.ap-cmdk-empty')?.textContent).toContain('파일 이름이나 코드 내용')

    fireEvent.input(input, { target: { value: '~memo ' } })
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(container.querySelector('.ap-cmdk-empty')?.textContent).toContain('파일 메모(~memo)')

    // Clicking :file chip with empty term: 0 fetches
    fireEvent.click(container.querySelector('[data-palette-scope="files"]')!)
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()

    // Typing a `:file` or `~memo` term immediately enters loading during the 140ms debounce
    // (zero fetches before debounce AND zero false "일치하는 명령이 없습니다." flash!)
    fireEvent.input(input, { target: { value: ':file auth.ml' } })
    await act(async () => { vi.advanceTimersByTime(GLOBAL_SEARCH_DEBOUNCE_MS - 40) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(container.querySelector('.ap-cmdk-loading')).not.toBeNull()
    expect(container.querySelector('.ap-cmdk-empty')?.textContent).toBe('항목을 불러오는 중…')

    fireEvent.input(input, { target: { value: '~memo retry' } })
    await act(async () => { vi.advanceTimersByTime(GLOBAL_SEARCH_DEBOUNCE_MS - 40) })
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(container.querySelector('.ap-cmdk-loading')).not.toBeNull()
    expect(container.querySelector('.ap-cmdk-empty')?.textContent).toBe('항목을 불러오는 중…')

    // Non-member player typing :file query: 0 fetches
    await act(async () => { authSession.value = PLAYER })
    rerender(h(CommandPalette, {}))
    fireEvent.input(container.querySelector<HTMLInputElement>('.ap-cmdk-input')!, { target: { value: ':file secret.ml' } })
    await act(async () => { vi.advanceTimersByTime(400) })
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('renders live GlobalSearchRelayQuery hits across all 7 hit types and navigates accurately on selection', async () => {
    const globalSearchCalls: Record<string, unknown>[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { operationName, variables } = parseGraphqlRequest(input, init)
      if (operationName === 'GlobalSearchRelayQuery') {
        globalSearchCalls.push(variables)
        return Response.json({ data: { globalSearch: fullSevenHitPayload('scheduler') } })
      }
      return emptyNonGlobalGraphqlResponse(operationName)
    }))

    const cases: readonly { readonly id: string; readonly expectedRoute: string; readonly recordMru: boolean }[] = [
      { id: 'board:bp-101', expectedRoute: entityPath(ROUTE.knowledgeBoard, 'bp-101'), recordMru: true },
      { id: 'board-comment:bp-101:bc-55', expectedRoute: globalSearchBoardCommentPath('bp-101', 'bc-55'), recordMru: false },
      { id: 'wiki:scheduler-design', expectedRoute: entityPath(ROUTE.knowledgeWiki, 'scheduler-design'), recordMru: true },
      { id: 'task:task-88', expectedRoute: entityPath(ROUTE.workTasks, 'task-88'), recordMru: true },
      { id: 'goal:goal-12', expectedRoute: entityPath(ROUTE.workGoals, 'goal-12'), recordMru: true },
      { id: 'file:repo-masc:lib/scheduler/loop.ml:118', expectedRoute: globalSearchFilePath('repo-masc', 'lib/scheduler/loop.ml', 118), recordMru: false },
      { id: 'memo:repo-masc:lib/scheduler/loop.ml:121:DECISION:sangsu', expectedRoute: globalSearchFilePath('repo-masc', 'lib/scheduler/loop.ml', 121, 'decision'), recordMru: false },
    ]

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))

    for (const tc of cases) {
      if (!commandPaletteOpen.peek()) {
        await act(async () => { commandPaletteOpen.value = true })
      }
      const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
      await act(async () => {
        fireEvent.input(input, { target: { value: 'scheduler' } })
      })

      const row = await waitFor(() => {
        const el = container.querySelector(`[data-command-id="${tc.id}"]`)
        expect(el).not.toBeNull()
        return el!
      })

      if (tc.id === 'file:repo-masc:lib/scheduler/loop.ml:118') {
        expect(container.querySelector('[data-palette-section="files"]')).not.toBeNull()
      }
      if (tc.id.startsWith('memo:')) {
        expect(container.querySelector('[data-palette-section="memos"]')).not.toBeNull()
        expect(row.textContent).toContain('결정')
      }

      fireEvent.click(row)
      expect(routeAddress(currentRoute.peek())).toBe(tc.expectedRoute)
      expect(commandPaletteOpen.peek()).toBe(false)
      if (tc.recordMru) {
        expect(readPaletteMru()[0]).toBe(tc.id)
      } else {
        expect(readPaletteMru()).not.toContain(tc.id)
      }
    }

    expect(globalSearchCalls[0]).toEqual({
      query: 'scheduler',
      scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
      limitPerBucket: GLOBAL_SEARCH_UNIFIED_LIMIT,
    })
  })

  it('scopes GlobalSearchRelayQuery cleanly for :file and ~memo prefixes without triggering unrelated local reads', async () => {
    const requests: { readonly op: string | null; readonly url: string; readonly variables: Record<string, unknown> }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const { operationName, variables } = parseGraphqlRequest(input, init)
      requests.push({ op: operationName, url, variables })
      if (operationName === 'GlobalSearchRelayQuery') {
        const scopes = Array.isArray(variables.scopes) ? variables.scopes : []
        if (scopes.includes('FILES')) {
          return Response.json({
            data: {
              globalSearch: emptyGlobalSearchPayload({
                query: String(variables.query ?? ''),
                limitPerBucket: GLOBAL_SEARCH_SCOPED_LIMIT,
                scopes: ['FILES'],
                totalHitCount: 1,
                buckets: [{
                  scope: 'FILES',
                  status: 'OK',
                  hitCount: 1,
                  truncated: false,
                  searchedRootCount: 1,
                  unsearchedSandboxCount: 0,
                  hits: [{
                    __typename: 'GlobalSearchFileHit',
                    repositoryId: 'repo-masc',
                    repositoryName: 'masc',
                    path: 'dashboard/src/shell/command-palette.ts',
                    matchedLine: null,
                    snippet: '',
                    matchKind: 'PATH',
                  }],
                }],
              }),
            },
          })
        }
        return Response.json({
          data: {
            globalSearch: emptyGlobalSearchPayload({
              query: String(variables.query ?? ''),
              limitPerBucket: GLOBAL_SEARCH_SCOPED_LIMIT,
              scopes: ['MEMOS'],
              totalHitCount: 1,
              buckets: [{
                scope: 'MEMOS',
                status: 'OK',
                hitCount: 1,
                truncated: false,
                searchedRootCount: 1,
                unsearchedSandboxCount: 0,
                hits: [{
                  __typename: 'GlobalSearchMemoHit',
                  repositoryId: 'repo-masc',
                  repositoryName: 'masc',
                  path: 'lib/search/global_search.ml',
                  memoLine: 44,
                  author: 'dreamer',
                  kind: 'QUESTION',
                  text: 'Should binary files skip before read?',
                }],
              }],
            }),
          },
        })
      }
      return emptyNonGlobalGraphqlResponse(operationName)
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // `:file` prefix sends ONLY GlobalSearchRelayQuery(scopes: ['FILES']) — zero unrelated local fetches
    await act(async () => {
      fireEvent.input(input, { target: { value: ':file command-palette.ts' } })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-command-id="file:repo-masc:dashboard/src/shell/command-palette.ts:0"]')).not.toBeNull()
    })
    expect(requests.every((r) => r.op === 'GlobalSearchRelayQuery')).toBe(true)
    expect(requests.at(-1)?.variables).toEqual({
      query: 'command-palette.ts',
      scopes: ['FILES'],
      limitPerBucket: GLOBAL_SEARCH_SCOPED_LIMIT,
    })

    // `~memo` prefix sends ONLY GlobalSearchRelayQuery(scopes: ['MEMOS'])
    requests.length = 0
    await act(async () => {
      fireEvent.input(input, { target: { value: '~memo binary' } })
    })
    await waitFor(() => {
      const memoEl = container.querySelector('[data-command-id="memo:repo-masc:lib/search/global_search.ml:44:QUESTION:dreamer"]')
      expect(memoEl).not.toBeNull()
      expect(memoEl?.textContent).toContain('질문')
    })
    expect(requests.every((r) => r.op === 'GlobalSearchRelayQuery')).toBe(true)
    expect(requests.at(-1)?.variables).toEqual({
      query: 'binary',
      scopes: ['MEMOS'],
      limitPerBucket: GLOBAL_SEARCH_SCOPED_LIMIT,
    })
  })

  it('renders unsearchedSandboxes explicitly as "찾아보지 않음" (distinct from empty matches) and shows degradedBuckets + error retry', async () => {
    let attempts = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { operationName } = parseGraphqlRequest(input, init)
      if (operationName === 'GlobalSearchRelayQuery') {
        attempts += 1
        if (attempts === 1) {
          return Response.json({
            data: {
              globalSearch: emptyGlobalSearchPayload({
                query: 'secret-token',
                scopes: ['FILES'],
                totalHitCount: 0,
                buckets: [{
                  scope: 'FILES',
                  status: 'DEGRADED',
                  hitCount: 0,
                  truncated: false,
                  searchedRootCount: 1,
                  unsearchedSandboxCount: 2,
                  hits: [],
                }],
                degradedBuckets: [
                  {
                    scope: 'FILES',
                    reason: 'SANDBOX_UNSEARCHED',
                    message: '2 sandbox(es) were not searched',
                  },
                  {
                    scope: 'FILES',
                    reason: 'FILE_CAP_REACHED',
                    message: 'Scanned 2000 files and stopped at file cap',
                  },
                  {
                    scope: 'BOARD_POSTS',
                    reason: 'UNAUTHORIZED',
                    message: 'Direct board posts require workspace member access',
                  },
                ],
                unsearchedSandboxes: [
                  {
                    keeper: 'sangsu',
                    backend: 'MICRO_VM',
                    reason: 'STOPPED_VM_NOT_BOOTED',
                    message: 'microVM is stopped and was not booted for search',
                  },
                  {
                    keeper: 'dreamer',
                    backend: 'DOCKER',
                    reason: 'HOST_ONLY_MODE',
                    message: 'Docker sandbox skipped in host-checkout search mode',
                  },
                ],
              }),
            },
          })
        }
        if (attempts === 2) {
          return new Response(JSON.stringify({ errors: [{ message: 'global search upstream timeout' }] }), {
            status: 200,
            headers: { 'content-type': 'application/json' },
          })
        }
        return Response.json({
          data: {
            globalSearch: emptyGlobalSearchPayload({
              query: 'recovered',
              scopes: ['FILES'],
              totalHitCount: 1,
              buckets: [{
                scope: 'FILES',
                status: 'OK',
                hitCount: 1,
                truncated: false,
                searchedRootCount: 1,
                unsearchedSandboxCount: 0,
                hits: [{
                  __typename: 'GlobalSearchFileHit',
                  repositoryId: 'repo-masc',
                  repositoryName: 'masc',
                  path: 'lib/recovered.ml',
                  matchedLine: 9,
                  snippet: 'let recovered = true',
                  matchKind: 'CONTENT',
                }],
              }],
            }),
          },
        })
      }
      return emptyNonGlobalGraphqlResponse(operationName)
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // Attempt 1: 0 matches + degradedBuckets + 2 unsearchedSandboxes
    await act(async () => {
      fireEvent.input(input, { target: { value: ':file secret-token' } })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="cmdk-unsearched-sandboxes"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="cmdk-degraded-buckets"]')).not.toBeNull()
    })

    const unsearchedBanner = container.querySelector('[data-testid="cmdk-unsearched-sandboxes"]')!
    expect(unsearchedBanner.textContent).toContain('찾아보지 않음')
    expect(unsearchedBanner.textContent).toContain('샌드박스 2곳은 찾아보지 않았습니다')
    // Collapsed by default: zero per-keeper chip flood until user expands
    expect(unsearchedBanner.querySelectorAll('[data-unsearched-keeper]')).toHaveLength(0)

    const toggle = container.querySelector<HTMLButtonElement>('[data-testid="cmdk-unsearched-toggle"]')!
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    const expandedList = container.querySelector('[data-testid="cmdk-unsearched-list"]')!
    expect(expandedList.classList.contains('is-scrollable')).toBe(true)
    expect(expandedList.textContent).toContain('sangsu')
    expect(expandedList.textContent).toContain('microVM')
    expect(expandedList.textContent).toContain('꺼진 VM은 켜지 않음')
    expect(expandedList.textContent).toContain('dreamer')
    expect(expandedList.textContent).toContain('Docker')
    expect(expandedList.textContent).toContain('호스트 체크아웃만 검색')

    const degradedBanner = container.querySelector('[data-testid="cmdk-degraded-buckets"]')!
    expect(degradedBanner.textContent).toContain('파일 수 상한 도달')
    expect(degradedBanner.textContent).toContain('권한 없음')
    expect(degradedBanner.querySelector('[data-degraded-reason="SANDBOX_UNSEARCHED"]')).toBeNull()

    // Empty state MUST NOT silently say "일치하는 명령이 없습니다." when sandboxes were unsearched
    const emptyText = container.querySelector('.ap-cmdk-empty')?.textContent ?? ''
    expect(emptyText).toContain('샌드박스 2곳은 찾아보지 않았습니다')
    expect(emptyText).not.toBe('일치하는 명령이 없습니다.')

    // Attempt 2: GraphQL error surfaces in honest error banner + retry button recovers on Attempt 3
    await act(async () => {
      fireEvent.input(input, { target: { value: ':file recovered' } })
    })
    await waitFor(() => {
      const errBar = container.querySelector('[data-testid="cmdk-entity-error"]')
      expect(errBar).not.toBeNull()
      expect(errBar?.textContent).toContain('통합 검색')
      expect(errBar?.textContent).toContain('global search upstream timeout')
    })

    await act(async () => {
      fireEvent.click(container.querySelector('.ap-cmdk-retry')!)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-command-id="file:repo-masc:lib/recovered.ml:9"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="cmdk-entity-error"]')).toBeNull()
    })
    expect(attempts).toBe(3)
  })

  it('aborts superseded GlobalSearch requests, discards stale/epoch-mismatched responses, preserves ID-pinned selection, and guards Korean IME keys', async () => {
    const [alphaKeeper, betaKeeper] = keeperRosterRows([
      { name: 'alpha-keeper', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
      { name: 'alpha-second', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
    ])
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok({
        rows: [alphaKeeper!, betaKeeper!],
        observerInstance: 'obs-1',
        hasCandleProjection: false,
        readOrder: 1,
      }),
    )

    const signals: AbortSignal[] = []
    const resolvers: ((res: Response) => void)[] = []
    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const { operationName } = parseGraphqlRequest(input, init)
      if (operationName === 'GlobalSearchRelayQuery') {
        if (init?.signal) signals.push(init.signal)
        return new Promise<Response>((resolve) => {
          resolvers.push(resolve)
        })
      }
      return Promise.resolve(emptyNonGlobalGraphqlResponse(operationName))
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // 1. Type 'alpha' -> arrow down to second local keeper ('keeper:alpha-second') while GlobalSearch #1 fires
    await act(async () => {
      fireEvent.input(input, { target: { value: 'alpha' } })
    })
    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    const pinnedBefore = container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')
    expect(pinnedBefore).not.toBeNull()

    await waitFor(() => expect(resolvers).toHaveLength(1))

    // 2. Type 'alpha-x' while request #1 is still pending -> request #1's AbortSignal MUST abort
    await act(async () => {
      fireEvent.input(input, { target: { value: 'alpha-x' } })
    })
    expect(signals[0]?.aborted).toBe(true)

    await waitFor(() => expect(resolvers).toHaveLength(2))

    // Resolve stale request #1 LATE -> MUST be discarded (never rendered!)
    await act(async () => {
      resolvers[0]!(Response.json({
        data: {
          globalSearch: emptyGlobalSearchPayload({
            query: 'alpha',
            totalHitCount: 1,
            buckets: [{
              scope: 'FILES',
              status: 'OK',
              hitCount: 1,
              truncated: false,
              searchedRootCount: 1,
              unsearchedSandboxCount: 0,
              hits: [{
                __typename: 'GlobalSearchFileHit',
                repositoryId: 'repo-masc',
                repositoryName: 'masc',
                path: 'stale/old.ml',
                matchedLine: 1,
                snippet: 'stale response',
                matchKind: 'CONTENT',
              }],
            }],
          }),
        },
      }))
      await Promise.resolve()
    })
    expect(container.querySelector('[data-command-id="file:repo-masc:stale/old.ml:1"]')).toBeNull()

    // Resolve current request #2 -> renders fresh hit AND Korean IME composing Enter/Escape do NOT fire
    await act(async () => {
      resolvers[1]!(Response.json({
        data: {
          globalSearch: emptyGlobalSearchPayload({
            query: 'alpha-x',
            totalHitCount: 1,
            buckets: [{
              scope: 'FILES',
              status: 'OK',
              hitCount: 1,
              truncated: false,
              searchedRootCount: 1,
              unsearchedSandboxCount: 0,
              hits: [{
                __typename: 'GlobalSearchFileHit',
                repositoryId: 'repo-masc',
                repositoryName: 'masc',
                path: 'fresh/new.ml',
                matchedLine: 7,
                snippet: 'fresh response',
                matchKind: 'CONTENT',
              }],
            }],
          }),
        },
      }))
      await Promise.resolve()
    })

    await waitFor(() => {
      expect(container.querySelector('[data-command-id="file:repo-masc:fresh/new.ml:7"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-command-id="file:repo-masc:stale/old.ml:1"]')).toBeNull()

    // Korean IME Enter & Escape must NOT execute the hit or close the palette
    const routeBeforeIme = routeAddress(currentRoute.peek())
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Enter', isComposing: true })
      fireEvent.keyDown(input, { key: 'Enter', keyCode: 229 })
      fireEvent.keyDown(input, { key: 'Escape', isComposing: true })
      fireEvent.keyDown(input, { key: 'Escape', keyCode: 229 })
    })
    expect(commandPaletteOpen.peek()).toBe(true)
    expect(routeAddress(currentRoute.peek())).toBe(routeBeforeIme)

    // 3. Re-test ID-pinned selection stability when live GlobalSearch results arrive on the same query
    await act(async () => {
      fireEvent.input(input, { target: { value: 'alpha' } })
    })
    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    const pinnedId = container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')
    expect(pinnedId).not.toBeNull()

    await waitFor(() => expect(resolvers).toHaveLength(3))
    await act(async () => {
      resolvers[2]!(Response.json({
        data: {
          globalSearch: emptyGlobalSearchPayload({
            query: 'alpha',
            totalHitCount: 1,
            buckets: [{
              scope: 'FILES',
              status: 'OK',
              hitCount: 1,
              truncated: false,
              searchedRootCount: 1,
              unsearchedSandboxCount: 0,
              hits: [{
                __typename: 'GlobalSearchFileHit',
                repositoryId: 'repo-masc',
                repositoryName: 'masc',
                path: 'lib/alpha.ml',
                matchedLine: 3,
                snippet: 'let alpha = 1',
                matchKind: 'CONTENT',
              }],
            }],
          }),
        },
      }))
      await Promise.resolve()
    })
    await waitFor(() => {
      expect(container.querySelector('[data-command-id="file:repo-masc:lib/alpha.ml:3"]')).not.toBeNull()
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe(pinnedId)

    // 4. sessionEpoch bump aborts in-flight request and discards late payload
    await act(async () => {
      fireEvent.input(input, { target: { value: ':file epoch-check' } })
    })
    await waitFor(() => expect(resolvers).toHaveLength(4))
    const epochSignal = signals[3]
    await act(async () => {
      bumpSessionEpoch()
    })
    expect(epochSignal?.aborted).toBe(true)
    await act(async () => {
      resolvers[3]!(Response.json({
        data: {
          globalSearch: emptyGlobalSearchPayload({
            query: 'epoch-check',
            totalHitCount: 1,
            buckets: [{
              scope: 'FILES',
              status: 'OK',
              hitCount: 1,
              truncated: false,
              searchedRootCount: 1,
              unsearchedSandboxCount: 0,
              hits: [{
                __typename: 'GlobalSearchFileHit',
                repositoryId: 'repo-masc',
                repositoryName: 'masc',
                path: 'leaked/after-epoch.ml',
                matchedLine: 1,
                snippet: 'must not appear',
                matchKind: 'CONTENT',
              }],
            }],
          }),
        },
      }))
      await Promise.resolve()
    })
    expect(container.querySelector('[data-command-id="file:repo-masc:leaked/after-epoch.ml:1"]')).toBeNull()
    expect(GLOBAL_SEARCH_DEBOUNCE_MS).toBeGreaterThan(0)
  })

  it('keeps large unsearchedSandbox rosters (67 Keepers) collapsed into a single summary bar until toggled and resets on reopen', async () => {
    const manySandboxes = Array.from({ length: 67 }, (_, idx) => ({
      keeper: `keeper-${String(idx + 1).padStart(2, '0')}`,
      backend: (idx % 2 === 0 ? 'MICRO_VM' : 'DOCKER') as 'MICRO_VM' | 'DOCKER',
      reason: (idx % 2 === 0 ? 'STOPPED_VM_NOT_BOOTED' : 'HOST_ONLY_MODE') as 'STOPPED_VM_NOT_BOOTED' | 'HOST_ONLY_MODE',
      message: idx % 2 === 0 ? 'stopped microVM not booted' : 'host-only mode',
    }))

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { operationName } = parseGraphqlRequest(input, init)
      if (operationName === 'GlobalSearchRelayQuery') {
        return Response.json({
          data: {
            globalSearch: emptyGlobalSearchPayload({
              query: 'router',
              scopes: ['FILES'],
              totalHitCount: 1,
              buckets: [{
                scope: 'FILES',
                status: 'OK',
                hitCount: 1,
                truncated: false,
                searchedRootCount: 1,
                unsearchedSandboxCount: 67,
                hits: [{
                  __typename: 'GlobalSearchFileHit',
                  repositoryId: 'repo-masc',
                  repositoryName: 'masc',
                  path: 'dashboard/src/routes/router.ts',
                  matchedLine: 14,
                  snippet: 'export function resolveRoute',
                  matchKind: 'CONTENT',
                }],
              }],
              degradedBuckets: [{
                scope: 'FILES',
                reason: 'SANDBOX_UNSEARCHED',
                message: '67 sandbox(es) were not searched',
              }],
              unsearchedSandboxes: manySandboxes,
            }),
          },
        })
      }
      return emptyNonGlobalGraphqlResponse(operationName)
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    await act(async () => {
      fireEvent.input(input, { target: { value: ':file router' } })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="cmdk-unsearched-sandboxes"]')).not.toBeNull()
      expect(container.querySelector('[data-command-id="file:repo-masc:dashboard/src/routes/router.ts:14"]')).not.toBeNull()
    })

    // Default collapsed: 1 compact summary line, 0 per-keeper chips mounted
    const banner = container.querySelector('[data-testid="cmdk-unsearched-sandboxes"]')!
    expect(banner.getAttribute('data-expanded')).toBe('false')
    expect(banner.textContent).toContain('찾아보지 않음')
    expect(banner.textContent).toContain('샌드박스 67곳은 찾아보지 않았습니다')
    expect(banner.querySelectorAll('[data-unsearched-keeper]')).toHaveLength(0)
    expect(container.querySelector('[data-testid="cmdk-unsearched-list"]')).toBeNull()

    // Expanding shows all 67 keepers inside a bounded scrollable container with per-keeper reasons
    const toggle = container.querySelector<HTMLButtonElement>('[data-testid="cmdk-unsearched-toggle"]')!
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(banner.getAttribute('data-expanded')).toBe('true')
    const list = container.querySelector('[data-testid="cmdk-unsearched-list"]')!
    expect(list.classList.contains('is-scrollable')).toBe(true)
    expect(list.querySelectorAll('[data-unsearched-keeper]')).toHaveLength(67)
    expect(list.textContent).toContain('keeper-01')
    expect(list.textContent).toContain('keeper-67')
    expect(list.textContent).toContain('꺼진 VM은 켜지 않음')
    expect(list.textContent).toContain('호스트 체크아웃만 검색')

    // Collapsing hides per-keeper chips again
    fireEvent.click(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="cmdk-unsearched-list"]')).toBeNull()

    // Re-expand, close palette, reopen -> toggle state resets cleanly to collapsed
    fireEvent.click(toggle)
    expect(container.querySelector('[data-testid="cmdk-unsearched-list"]')).not.toBeNull()
    await act(async () => { commandPaletteOpen.value = false })
    await act(async () => { commandPaletteOpen.value = true })
    const input2 = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    await act(async () => {
      fireEvent.input(input2, { target: { value: ':file router' } })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="cmdk-unsearched-sandboxes"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="cmdk-unsearched-toggle"]')?.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="cmdk-unsearched-list"]')).toBeNull()
  })

  it('fairly allocates server-only hits round-robin across all 7 categories (and Board comments under Board·Wiki) so no section is starved behind 40 local rows', () => {
    // 1. 40 local rows + 7 server buckets × 8 hits each = 56 server-only hits
    const localMatches = Array.from({ length: 40 }, (_, i) => ({
      item: {
        id: `keeper:k-${i}`,
        label: `keeper-match-${i}`,
        category: 'Keeper',
        group: 'Keeper' as const,
        run: () => {},
      },
      labelRanges: [] as [number, number][],
      score: i,
    }))

    const saturatedPayload: GlobalSearchPayload = {
      query: 'match',
      limitPerBucket: 8,
      scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
      totalHitCount: 56,
      buckets: [
        {
          scope: 'BOARD_POSTS',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchBoardPostHit' as const,
            nodeId: `BoardPost:p-${i}`,
            postId: `p-${i}`,
            title: `Match Post ${i}`,
            snippet: 'match body',
            author: 'sangsu',
            hearth: 'ops',
            visibility: 'INTERNAL' as const,
            replyCount: 1,
            updatedAt: '2026-12-31T00:00:00Z',
          })),
        },
        {
          scope: 'BOARD_COMMENTS',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchBoardCommentHit' as const,
            nodeId: `BoardComment:c-${i}`,
            commentId: `c-${i}`,
            postId: `p-${i}`,
            postTitle: `Match Post ${i}`,
            offset: i,
            author: 'dreamer',
            snippet: `match comment ${i}`,
            createdAt: '2026-12-31T00:00:00Z',
          })),
        },
        {
          scope: 'WIKI',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchWikiHit' as const,
            nodeId: `WikiPage:w-${i}`,
            slug: `wiki-match-${i}`,
            title: `Match Wiki ${i}`,
            summary: 'match summary',
            snippet: 'match wiki snippet',
            snippetLine: 3,
            score: 0.9,
            updated: '2026-12-31T00:00:00Z',
            tags: ['match'],
          })),
        },
        {
          scope: 'TASKS',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchTaskHit' as const,
            nodeId: `Task:t-${i}`,
            taskId: `t-${i}`,
            title: `Match Task ${i}`,
            snippet: 'match task',
            status: 'IN_PROGRESS' as const,
            priority: 1,
            assignee: 'sangsu',
            updatedAt: '2026-12-31T00:00:00Z',
          })),
        },
        {
          scope: 'GOALS',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchGoalHit' as const,
            nodeId: `Goal:g-${i}`,
            goalId: `g-${i}`,
            title: `Match Goal ${i}`,
            snippet: 'match goal',
            phase: 'EXECUTING' as const,
            priority: 1,
            updatedAt: '2026-12-31T00:00:00Z',
          })),
        },
        {
          scope: 'FILES',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchFileHit' as const,
            repositoryId: 'repo-masc',
            repositoryName: 'masc',
            path: `lib/match_${i}.ml`,
            matchedLine: 10 + i,
            snippet: `let match_${i} = true`,
            matchKind: 'CONTENT' as const,
          })),
        },
        {
          scope: 'MEMOS',
          status: 'OK',
          hitCount: 8,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 8 }, (_, i) => ({
            __typename: 'GlobalSearchMemoHit' as const,
            repositoryId: 'repo-masc',
            repositoryName: 'masc',
            path: `lib/match_${i}.ml`,
            memoLine: 20 + i,
            author: 'sangsu',
            kind: 'DECISION' as const,
            text: `Memo match decision ${i}`,
          })),
        },
      ],
      degradedBuckets: [],
      unsearchedSandboxes: [],
    }

    const serverCmds = buildGlobalSearchCommands(ADMIN, saturatedPayload)
    const { matches, extraTotal } = mergeGlobalSearchMatches(localMatches, serverCmds, 'match')

    expect(matches).toHaveLength(60)
    expect(extraTotal).toBe(56)
    expect((localMatches.length + extraTotal) - matches.length).toBe(36)

    const ids = matches.map((m) => m.item.id)
    expect(ids.filter((id) => id.startsWith('board:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('board-comment:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('wiki:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('task:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('goal:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('file:')).length).toBeGreaterThanOrEqual(2)
    expect(ids.filter((id) => id.startsWith('memo:')).length).toBeGreaterThanOrEqual(2)

    // 2. Board·Wiki scope with saturated local + server posts MUST NOT starve BoardComment hits
    const knowledgeLocal = Array.from({ length: 40 }, (_, i) => ({
      item: {
        id: `board:local-${i}`,
        label: `Local Post ${i}`,
        category: 'Board',
        group: 'Board' as const,
        run: () => {},
      },
      labelRanges: [] as [number, number][],
      score: i,
    }))
    const knowledgeServer = buildGlobalSearchCommands(ADMIN, {
      query: 'post',
      limitPerBucket: 20,
      scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI'],
      totalHitCount: 40,
      buckets: [
        {
          scope: 'BOARD_POSTS',
          status: 'OK',
          hitCount: 20,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 20 }, (_, i) => ({
            __typename: 'GlobalSearchBoardPostHit' as const,
            nodeId: `BoardPost:sp-${i}`,
            postId: `sp-${i}`,
            title: `Server Post ${i}`,
            snippet: 'post body',
            author: 'sangsu',
            hearth: null,
            visibility: 'INTERNAL' as const,
            replyCount: 0,
            updatedAt: '2026-12-31T00:00:00Z',
          })),
        },
        {
          scope: 'BOARD_COMMENTS',
          status: 'OK',
          hitCount: 20,
          truncated: false,
          searchedRootCount: 1,
          unsearchedSandboxCount: 0,
          hits: Array.from({ length: 20 }, (_, i) => ({
            __typename: 'GlobalSearchBoardCommentHit' as const,
            nodeId: `BoardComment:sc-${i}`,
            commentId: `sc-${i}`,
            postId: `sp-${i}`,
            postTitle: `Server Post ${i}`,
            offset: i,
            author: 'dreamer',
            snippet: `Server comment ${i}`,
            createdAt: '2026-12-31T00:00:00Z',
          })),
        },
      ],
      degradedBuckets: [],
      unsearchedSandboxes: [],
    })
    const knowledgeMerged = mergeGlobalSearchMatches(knowledgeLocal, knowledgeServer, 'post')
    expect(knowledgeMerged.matches).toHaveLength(60)
    const commentHits = knowledgeMerged.matches.filter((m) => m.item.id.startsWith('board-comment:'))
    const postHits = knowledgeMerged.matches.filter((m) => m.item.id.startsWith('board:sp-'))
    expect(commentHits).toHaveLength(10)
    expect(postHits).toHaveLength(10)
  })
})
