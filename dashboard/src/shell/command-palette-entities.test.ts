// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { commitLocalUpdate } from 'relay-runtime'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { keeperRosterSources } from '../core/observer'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../core/relay-environment'
import { resourceCache } from '../core/resource-cache'
import { h } from '../lib/html'
import { ok } from '../lib/result'
import { entityPath, keeperPath, ROUTE } from '../routes/paths'
import { currentRoute, resetRouterForTests, routeAddress } from '../routes/router'
import { makePlayerSession, makeSignedInSession } from '../test-support/auth-session'
import { keeperRosterRows } from '../test-support/keeper-rows'
import { SANDBOXES_KEY } from '../workspaces/infra/sandbox-fleet-read'
import type { SandboxFleetRead } from '../workspaces/infra/sandboxes-model'
import type { KeeperListing } from '../workspaces/keepers/keeper-roster-read'
import { PUBLISHED_ARTIFACTS_LIST_KEY, type ArtifactListBundle } from '../workspaces/knowledge/artifact-observations'
import { executionKey, planningKey, type ExecutionTasks, type PlanningTasks } from '../workspaces/work/task-sources'
import { CommandPalette } from './command-palette'
import {
  buildLiveEntityCommands,
  createPaletteSearchIndex,
  parsePaletteQuery,
  UNPREFIXED_FILL_DEBOUNCE_MS,
  type LiveEntitySnapshot,
} from './command-palette-entities'
import {
  CMDK_MRU_MAX_STORED,
  CMDK_MRU_STORAGE_KEY,
  parsePaletteMruIds,
  readPaletteMru,
  recordPaletteMru,
  resolveMruCommands,
} from './command-palette-mru'
import { commandPaletteOpen, resetShellStateForTests, shellToasts } from './shell-state'

const ADMIN = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
const WORKER = makeSignedInSession({ role: 'worker', accountId: 'worker-1' })
const PLAYER = makePlayerSession()

const [runningKeeper, pausedKeeper, otherPersonKeeper] = keeperRosterRows([
  { name: 'sangsu', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' }, runtime_id: 'claude-sonnet' },
  { name: 'dreamer', phase: 'paused', paused: true, keepalive_running: false, ownership: { kind: 'operator' } },
  { name: 'alice-bot', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'person', ownerAccountId: 'alice-99' } },
])

function seedWarmCaches(): void {
  const listing: KeeperListing = {
    rows: [runningKeeper!, pausedKeeper!, otherPersonKeeper!],
    observerInstance: 'obs-1',
    hasCandleProjection: false,
    readOrder: 1,
  }
  void resourceCache.fetch<KeeperListing>(keeperRosterSources.listing, async () => ok(listing))

  const exec: ExecutionTasks = {
    tasks: [{
      id: 'task-42',
      title: 'Fix parser edge case',
      description: null,
      criteria: null,
      priority: 1,
      status: 'InProgress',
      assignee: 'sangsu',
      goalId: 'goal-7',
      verificationId: null,
      createdAt: null,
      updatedAt: null,
      cancelledBy: null,
      cancelReason: null,
      unansweredRejection: null,
      flawRejections: { kind: 'read', rows: [] },
      handoff: { kind: 'absent' },
    }],
    omitted: 0,
    unreadable: 0,
    retained: false,
  }
  void resourceCache.fetch<ExecutionTasks>(executionKey, async () => ok(exec))

  const plan: PlanningTasks = {
    tasks: [],
    goals: [{ id: 'goal-7', title: 'Ship Live Command Palette', phase: 'Executing' }],
  }
  void resourceCache.fetch<PlanningTasks>(planningKey, async () => ok(plan))

  void resourceCache.fetch('shell:notifications:board', async () => ok({
    posts: [{
      postId: 'post-99',
      title: 'Release notes draft',
      author: 'sangsu',
      replyCount: 3,
      createdAtIso: '2026-12-31T00:00:00Z',
      postKind: 'HUMAN_POST',
    }],
    countsReplies: true,
  }))

  const artifacts: ArtifactListBundle = {
    artifacts: [{
      id: 'art-12',
      revision: 2,
      title: 'Architecture Blueprint',
      summary: 'Phase 1 spec',
      format: 'markdown',
      author: 'sangsu',
      createdAt: '2026-12-31T00:00:00Z',
      sha256: 'abc',
      bytes: 2048,
      taskId: 'task-42',
      goalId: 'goal-7',
    }],
    diagnostics: [],
  }
  void resourceCache.fetch<ArtifactListBundle>(PUBLISHED_ARTIFACTS_LIST_KEY, async () => ok(artifacts))

  const sandboxFleet: SandboxFleetRead = {
    probe: { kind: { kind: 'known', code: 'fresh' }, measuredAt: 1700000000, error: null },
    shim: { status: { kind: 'known', code: 'matched' }, buildIdentity: 'b1', shimIdentity: null, serverIdentity: null, detail: null },
    guests: [{
      keeper: 'sangsu',
      guestName: 'vm-sangsu',
      presence: { kind: 'known', code: 'running' },
      socket: null,
      shim: null,
      backend: { kind: 'known', code: 'apple_container' },
      network: { kind: 'known', code: 'policy' },
      cpus: 2,
      memoryMib: 2048,
    }],
    pools: [{
      name: 'gpu-pool-1',
      channel: 'SHELL',
      host: '10.0.0.5',
      port: 22,
      user: 'masc',
      remoteRoot: '/srv/masc',
      note: null,
      maxSessions: 4,
      reachability: { status: { kind: 'known', code: 'reachable' }, rttMs: 8, detail: null },
      shim: { kind: 'not_asked' },
      keepers: ['sangsu'],
      lastDispatch: { kind: 'unseen' },
      keeperDispatches: [],
    }],
    shimsNotPlaced: [],
    unbound: [],
    docker: [{ keeper: 'dreamer', network: { kind: 'known', code: 'none' } }],
    volumeGc: null,
    volumeGcRaw: null,
    cleanup: { pass: null, results: [] },
    hostStorage: null,
    unobserved: [],
  }
  void resourceCache.fetch<SandboxFleetRead>(SANDBOXES_KEY, async () => ok(sandboxFleet))

  // Warm Relay store with a Wiki page synchronously (no network call)
  const env = getRelayEnvironment()
  commitLocalUpdate(env, (store) => {
    const root = store.getRoot()
    const wikiIndex = store.create('client:wikiIndex', 'WikiIndex')
    const conn = store.create('client:wikiConn', 'WikiPageConnection')
    const edge = store.create('client:wikiEdge:0', 'WikiPageEdge')
    const node = store.create('wiki:design-notes', 'WikiPage')
    node.setValue('wiki:design-notes', 'id')
    node.setValue('design-notes', 'slug')
    node.setValue('Design Notes', 'title')
    node.setValue('Live palette architecture', 'summary')
    node.setValue('RESEARCH', 'source')
    node.setValue('2026-12-31T00:00:00Z', 'updated')
    node.setValue(4, 'revision')
    node.setValue(['cmdk', 'ui'], 'tags')
    node.setValue(2, 'backlinkCount')
    edge.setLinkedRecord(node, 'node')
    conn.setLinkedRecords([edge], 'edges')
    conn.setValue(1, 'totalCount')
    wikiIndex.setLinkedRecord(conn, '__WikiPageList_pages_connection', {
      sort: 'UPDATED',
      source: null,
      tag: null,
    })
    root.setLinkedRecord(wikiIndex, 'wikiIndex')
  })
}

describe('CommandPalette live entities, prefixes & MRU', () => {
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

  it('parses @, #, !, and > scope prefixes cleanly', () => {
    expect(parsePaletteQuery('@sangsu')).toEqual({ scope: 'keepers', term: 'sangsu', hasPrefix: true, prefix: '@' })
    expect(parsePaletteQuery('#task-42')).toEqual({ scope: 'tasks', term: 'task-42', hasPrefix: true, prefix: '#' })
    expect(parsePaletteQuery('!goal-7')).toEqual({ scope: 'goals', term: 'goal-7', hasPrefix: true, prefix: '!' })
    expect(parsePaletteQuery('> 테마')).toEqual({ scope: 'commands', term: '테마', hasPrefix: true, prefix: '>' })
    expect(parsePaletteQuery('  sandbox  ')).toEqual({ scope: 'all', term: 'sandbox', hasPrefix: false, prefix: null })
  })

  it('enforces MRU bounds, strict JSON decoding, and RBAC filtering', () => {
    expect(parsePaletteMruIds('not-json')).toEqual([])
    expect(parsePaletteMruIds('{"a":1}')).toEqual([])
    expect(parsePaletteMruIds('[1, "route:lanes"]')).toEqual([])

    for (let i = 0; i < 15; i += 1) {
      recordPaletteMru(`cmd:${i}`)
    }
    const stored = readPaletteMru()
    expect(stored).toHaveLength(CMDK_MRU_MAX_STORED)
    expect(stored[0]).toBe('cmd:14')
    expect(localStorage.getItem(CMDK_MRU_STORAGE_KEY)).toBe(JSON.stringify(stored))

    // Ephemeral settings search is never stored
    recordPaletteMru('setting:search')
    expect(readPaletteMru()).not.toContain('setting:search')

    // Resolution drops locked commands and caps at 5
    const catalog = [
      { id: 'cmd:14', locked: true },
      { id: 'cmd:13', locked: false },
      { id: 'cmd:12', locked: false },
      { id: 'cmd:11', locked: false },
      { id: 'cmd:10', locked: false },
      { id: 'cmd:9', locked: false },
      { id: 'cmd:8', locked: false },
    ]
    expect(resolveMruCommands(stored, catalog).map((c) => c.id)).toEqual([
      'cmd:13', 'cmd:12', 'cmd:11', 'cmd:10', 'cmd:9',
    ])

    // Throwing storage degrades silently
    const brokenStorage = {
      getItem: () => { throw new Error('quota') },
      setItem: () => { throw new Error('quota') },
    }
    expect(readPaletteMru(brokenStorage)).toEqual([])
    expect(recordPaletteMru('cmd:ok', brokenStorage)).toEqual(['cmd:ok'])
  })

  it('reads already-warm caches synchronously with ZERO network fetches on empty open', async () => {
    seedWarmCaches()
    await act(async () => { await Promise.resolve() })

    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{}', { status: 200 }))
    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))

    expect(fetchSpy).not.toHaveBeenCalled()
    expect(container.querySelector('[data-command-id="keeper:sangsu"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="goal:goal-7"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="task:task-42"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="board:post-99"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="wiki:design-notes"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="artifact:art-12"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="sandbox:guest:vm-sangsu"]')).not.toBeNull()
    expect(container.querySelector('[data-palette-section="keepers"]')).not.toBeNull()
    expect(container.querySelector('[data-palette-section="goals_tasks"]')).not.toBeNull()
    expect(container.querySelector('[data-palette-section="knowledge"]')).not.toBeNull()
    expect(container.querySelector('[data-palette-section="sandboxes"]')).not.toBeNull()

    // Clicking a task navigates to its entityPath and records MRU
    fireEvent.click(container.querySelector('[data-command-id="task:task-42"]')!)
    expect(routeAddress(currentRoute.peek())).toBe(entityPath(ROUTE.workTasks, 'task-42'))
    expect(readPaletteMru()[0]).toBe('task:task-42')
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('triggers lazy background fill ONLY on prefix, scope chip, or debounced query', async () => {
    vi.useFakeTimers()
    const requestedUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      requestedUrls.push(String(input))
      return new Response(JSON.stringify({ data: {} }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))

    // Empty open: 0 fetches even after waiting past debounce
    await act(async () => { vi.advanceTimersByTime(300) })
    expect(requestedUrls).toHaveLength(0)

    // Unprefixed query: 0 fetches before 40ms debounce, fetches after 40ms
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    fireEvent.input(input, { target: { value: 'sang' } })
    await act(async () => { vi.advanceTimersByTime(UNPREFIXED_FILL_DEBOUNCE_MS - 15) })
    expect(requestedUrls).toHaveLength(0)
    await act(async () => { vi.advanceTimersByTime(25) })
    expect(requestedUrls.length).toBeGreaterThan(0)
  })

  it('surfaces Keeper instant actions in @ scope, suppresses settingsSearch, and runs real pause/resume', async () => {
    seedWarmCaches()
    await act(async () => { await Promise.resolve() })

    const mutations: { readonly path: string; readonly body: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/graphql') {
        return Response.json({
          data: {
            dashboardShell: {
              paths: {
                effectiveBasePath: '/srv/masc',
                effectiveMascRoot: '/srv/masc/.masc',
              },
            },
          },
        })
      }
      if (url.pathname === '/api/v1/keepers/sangsu/directive') {
        mutations.push({ path: url.pathname, body: JSON.parse(String(init?.body ?? '{}')) })
        return Response.json({
          ok: true,
          action: 'pause',
          name: 'sangsu',
          committed: true,
          projection: 'paused',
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
    }))

    commandPaletteOpen.value = true
    const { container } = render(h(CommandPalette, {}))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    fireEvent.input(input, { target: { value: '@sangsu' } })
    // Prefix scope suppresses settingsSearchCommand
    expect(container.querySelector('[data-command-id="setting:search"]')).toBeNull()
    expect(container.querySelector('[data-command-id="keeper:sangsu"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="keeper-action:sangsu:files"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="keeper-action:sangsu:debug"]')).not.toBeNull()
    expect(container.querySelector('[data-command-id="keeper-action:sangsu:pause"]')).not.toBeNull()

    // Debug action navigates to ?panel=debug
    fireEvent.click(container.querySelector('[data-command-id="keeper-action:sangsu:debug"]')!)
    expect(routeAddress(currentRoute.peek())).toBe(`${keeperPath('sangsu', 'chat')}?panel=debug`)

    // Re-open and run real pause action
    await act(async () => { commandPaletteOpen.value = true })
    const input2 = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    fireEvent.input(input2, { target: { value: '@sangsu' } })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-command-id="keeper-action:sangsu:pause"]')!)
    })
    await waitFor(() => expect(mutations).toHaveLength(1))
    expect(mutations[0]).toEqual({
      path: '/api/v1/keepers/sangsu/directive',
      body: {
        action: 'pause',
        expected_workspace: { base_path: '/srv/masc', masc_root: '/srv/masc/.masc' },
      },
    })
    expect(shellToasts.value.some((t) => t.message.includes('sangsu 일시정지'))).toBe(true)
  })

  it('enforces RBAC: hides Sandboxes & operator lifecycle for workers and hides all live entities for players', async () => {
    seedWarmCaches()
    await act(async () => { await Promise.resolve() })

    const snapshot: LiveEntitySnapshot = {
      keepers: [runningKeeper!, pausedKeeper!, otherPersonKeeper!],
      tasks: [],
      goals: [{ id: 'goal-7', title: 'Goal 7', phase: 'Executing' }],
      boardPosts: [],
      artifacts: [],
      wikiPages: [],
      sandboxFleet: {
        probe: { kind: { kind: 'known', code: 'fresh' }, measuredAt: 1, error: null },
        shim: { status: { kind: 'known', code: 'matched' }, buildIdentity: null, shimIdentity: null, serverIdentity: null, detail: null },
        guests: [],
        pools: [],
        shimsNotPlaced: [],
        unbound: [],
        docker: [{ keeper: 'sangsu', network: { kind: 'known', code: 'none' } }],
        volumeGc: null,
        volumeGcRaw: null,
        cleanup: { pass: null, results: [] },
        hostStorage: null,
        unobserved: [],
      },
    }

    // Worker: sees operator keeper chat & goals, NO sandboxes, NO operator pause/resume, NO other person keeper private actions
    const workerCmds = buildLiveEntityCommands(WORKER, snapshot).all
    expect(workerCmds.some((c) => c.id === 'keeper:sangsu' && !c.locked)).toBe(true)
    expect(workerCmds.some((c) => c.id === 'keeper:alice-bot' && c.locked)).toBe(true)
    expect(workerCmds.some((c) => c.id === 'keeper-action:sangsu:pause')).toBe(false)
    expect(workerCmds.some((c) => c.id === 'keeper-action:dreamer:resume')).toBe(false)
    expect(workerCmds.some((c) => c.id.startsWith('sandbox:'))).toBe(false)

    // Admin: sees paused keeper's resume action and sandbox
    const adminCmds = buildLiveEntityCommands(ADMIN, snapshot).all
    expect(adminCmds.some((c) => c.id === 'keeper-action:dreamer:resume')).toBe(true)
    expect(adminCmds.some((c) => c.id === 'sandbox:docker:sangsu')).toBe(true)
    // Even admin cannot access another person's personal keeper
    expect(adminCmds.some((c) => c.id === 'keeper:alice-bot' && c.locked)).toBe(true)
    expect(adminCmds.some((c) => c.id === 'keeper-action:alice-bot:files')).toBe(false)

    // Player: 0 live entities and 0 fetches even when typing
    expect(buildLiveEntityCommands(PLAYER, snapshot).all).toEqual([])
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{}', { status: 200 }))
    authSession.value = PLAYER
    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))
    expect(container.querySelector('[data-palette-scope="sandboxes"]')).toBeNull()
    await act(async () => {
      fireEvent.input(container.querySelector('.ap-cmdk-input')!, { target: { value: '@sangsu' } })
    })
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('pins MRU items under 최근 사용 on empty open and drops restricted items after role downgrade', async () => {
    recordPaletteMru('route:obs-sandboxes')
    recordPaletteMru('route:work-tasks')

    commandPaletteOpen.value = true
    const { container, rerender } = await act(async () => render(h(CommandPalette, {})))
    expect(container.querySelector('[data-palette-section="recent"]')).not.toBeNull()
    expect(container.querySelector('#ap-cmdk-opt-0')?.getAttribute('data-command-id')).toBe('route:work-tasks')
    expect(container.querySelector('#ap-cmdk-opt-1')?.getAttribute('data-command-id')).toBe('route:obs-sandboxes')

    // Downgrade to worker: admin-only obs-sandboxes must drop out of 최근 사용
    await act(async () => {
      authSession.value = WORKER
      rerender(h(CommandPalette, {}))
    })
    const recentOpts = [...container.querySelectorAll('[role="option"]')].slice(0, 2)
    expect(recentOpts[0]?.getAttribute('data-command-id')).toBe('route:work-tasks')
    expect(recentOpts[1]?.getAttribute('data-command-id')).not.toBe('route:obs-sandboxes')
  })

  it('keeps in-flight WikiTabIndexQuery alive and clears loading when typing a second character mid-flight', async () => {
    let resolveWiki!: (response: Response) => void
    const wikiPending = new Promise<Response>((resolve) => { resolveWiki = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      const bodyText = typeof init?.body === 'string' ? init.body : ''
      const isGlobalSearch = url.search.includes('GlobalSearchRelayQuery') || bodyText.includes('GlobalSearchRelayQuery')
      if (isGlobalSearch) {
        return Response.json({
          data: {
            globalSearch: {
              query: 'q',
              limitPerBucket: 8,
              scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
              totalHitCount: 0,
              buckets: [],
              degradedBuckets: [],
              unsearchedSandboxes: [],
            },
          },
        })
      }
      const isWiki = url.search.includes('WikiTabIndexQuery') || bodyText.includes('WikiTabIndexQuery')
      if (isWiki) return wikiPending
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
    }))

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // Type 'a' and wait past 120ms debounce so WikiTabIndexQuery is in-flight
    await act(async () => {
      fireEvent.input(input, { target: { value: 'a' } })
    })
    await waitFor(() => expect(container.querySelector('.ap-cmdk-loading')).not.toBeNull())

    // Type 'ab' while WikiTabIndexQuery is still pending — must NOT abort Wiki or stick loading
    await act(async () => {
      fireEvent.input(input, { target: { value: 'ab' } })
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 150))
    })

    await act(async () => {
      resolveWiki(Response.json({
        data: {
          wikiIndex: {
            pagesTotal: 1,
            pagesReadable: 1,
            pagesUnreadable: 0,
            pages: {
              totalCount: 1,
              edges: [{
                cursor: 'c1',
                node: {
                  id: 'wiki:ab-guide',
                  slug: 'ab-guide',
                  title: 'AB Testing Guide',
                  summary: 'Experiment notes',
                  source: 'RESEARCH',
                  updated: '2026-12-31T00:00:00Z',
                  revision: 1,
                  tags: ['ab'],
                  backlinkCount: 0,
                  __typename: 'WikiPage',
                },
              }],
              pageInfo: { endCursor: 'c1', hasNextPage: false },
            },
            tags: [],
            sources: [],
            lint: { totalFindings: 0 },
          },
        },
      }))
      await Promise.resolve()
    })

    await waitFor(() => {
      expect(container.querySelector('[data-command-id="wiki:ab-guide"]')).not.toBeNull()
      expect(container.querySelector('.ap-cmdk-loading')).toBeNull()
    })
  })

  it('surfaces live read failures honestly and retries failed buckets without locking them out', async () => {
    let wikiAttempts = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      const bodyText = typeof init?.body === 'string' ? init.body : ''
      const isGlobalSearch = url.search.includes('GlobalSearchRelayQuery') || bodyText.includes('GlobalSearchRelayQuery')
      if (isGlobalSearch) {
        return Response.json({
          data: {
            globalSearch: {
              query: 'q',
              limitPerBucket: 8,
              scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
              totalHitCount: 0,
              buckets: [],
              degradedBuckets: [],
              unsearchedSandboxes: [],
            },
          },
        })
      }
      const isWiki = url.search.includes('WikiTabIndexQuery') || bodyText.includes('WikiTabIndexQuery')
      if (isWiki) {
        wikiAttempts += 1
        if (wikiAttempts === 1) {
          return new Response(JSON.stringify({ error: 'wiki upstream down' }), {
            status: 503,
            headers: { 'content-type': 'application/json' },
          })
        }
        return Response.json({
          data: {
            wikiIndex: {
              pagesTotal: 1,
              pagesReadable: 1,
              pagesUnreadable: 0,
              pages: {
                totalCount: 1,
                edges: [{
                  cursor: 'c1',
                  node: {
                    id: 'wiki:recovered',
                    slug: 'recovered',
                    title: 'Recovered Wiki Doc',
                    summary: '',
                    source: 'RESEARCH',
                    updated: '2026-12-31T00:00:00Z',
                    revision: 1,
                    tags: [],
                    backlinkCount: 0,
                    __typename: 'WikiPage',
                  },
                }],
                pageInfo: { endCursor: 'c1', hasNextPage: false },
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
    }))

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))

    // Click Board·Wiki chip -> triggers immediate fill -> Wiki fails 503
    await act(async () => {
      fireEvent.click(container.querySelector('[data-palette-scope="knowledge"]')!)
    })

    await waitFor(() => {
      const errBar = container.querySelector('[data-testid="cmdk-entity-error"]')
      expect(errBar).not.toBeNull()
      expect(errBar?.textContent).toContain('Wiki')
    })
    expect(container.querySelector('.ap-cmdk-empty')?.textContent).not.toBe('일치하는 명령이 없습니다.')

    // Clicking retry re-fetches Wiki and clears the error banner
    await act(async () => {
      fireEvent.click(container.querySelector('.ap-cmdk-retry')!)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-command-id="wiki:recovered"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="cmdk-entity-error"]')).toBeNull()
    })
    expect(wikiAttempts).toBe(2)
  })

  it('tracks selection by command id and never executes a replacement command when the selected item disappears', async () => {
    const [alpha, beta] = keeperRosterRows([
      { name: 'alpha-k', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
      { name: 'beta-k', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
    ])
    const publishKeepers = async (rows: typeof alpha[]) => {
      resourceCache.invalidateKey(keeperRosterSources.listing)
      await resourceCache.fetch<KeeperListing>(
        keeperRosterSources.listing,
        async () => ok({
          rows: rows.filter((r): r is NonNullable<typeof r> => r !== undefined),
          observerInstance: 'obs-1',
          hasCandleProjection: false,
          readOrder: 1,
        }),
        { reason: 'manual' },
      )
    }
    await publishKeepers([alpha, beta])

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // Filter to @ scope so alpha-k is selected at index 0
    await act(async () => {
      fireEvent.input(input, { target: { value: '@' } })
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('keeper:alpha-k')

    // Case 1: New keeper prepends before alpha-k -> selection follows keeper:alpha-k instead of executing the new index 0
    const [aardvark] = keeperRosterRows([
      { name: 'aardvark-k', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
    ])
    await act(async () => {
      await publishKeepers([aardvark, alpha, beta])
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('keeper:alpha-k')

    // Case 2: alpha-k disappears completely -> NO replacement item becomes selected and Enter is a safe no-op
    await act(async () => {
      await publishKeepers([beta])
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')).toBeNull()
    expect(input.getAttribute('aria-activedescendant')).toBeNull()
    const beforeRoute = routeAddress(currentRoute.peek())
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Enter' })
    })
    expect(commandPaletteOpen.value).toBe(true)
    expect(routeAddress(currentRoute.peek())).toBe(beforeRoute)

    // ArrowDown explicitly selects the new first row (keeper:beta-k)
    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('keeper:beta-k')
  })

  it('caps rendered DOM rows on large rosters (67 Keepers + 200 Tasks) with a muted overflow hint and fast pre-indexed search', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ data: {} }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    })))
    const manyKeepers = keeperRosterRows(
      Array.from({ length: 67 }, (_, i) => ({
        name: i === 0 ? 'sangsu' : `keeper-ops-${String(i).padStart(2, '0')}`,
        phase: 'running',
        paused: false,
        keepalive_running: true,
        ownership: { kind: 'operator' as const },
        runtime_id: 'claude-sonnet-4-6',
      })),
    )
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok({
        rows: manyKeepers,
        observerInstance: 'obs-1',
        hasCandleProjection: false,
        readOrder: 1,
      }),
    )
    await resourceCache.fetch<ExecutionTasks>(
      executionKey,
      async () => ok({
        tasks: Array.from({ length: 200 }, (_, i) => ({
          id: `task-${String(i + 1).padStart(3, '0')}`,
          title: `대시보드 속도 최적화 작업 #${i + 1}`,
          description: null,
          criteria: null,
          priority: 1,
          status: 'InProgress' as const,
          assignee: 'sangsu',
          goalId: null,
          verificationId: null,
          createdAt: null,
          updatedAt: null,
          cancelledBy: null,
          cancelReason: null,
          unansweredRejection: null,
          flawRejections: { kind: 'read' as const, rows: [] },
          handoff: { kind: 'absent' as const },
        })),
        omitted: 0,
        unreadable: 0,
        retained: false,
      }),
    )

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))

    // Empty open caps DOM rows well below 60 even with 267+ live entities and surfaces overflow hint
    const emptyRows = container.querySelectorAll('.ap-cmdk-item')
    expect(emptyRows.length).toBeLessThanOrEqual(50)
    expect(container.querySelector('[data-testid="cmdk-more-hint"]')?.textContent).toContain('더 있음')
    expect(container.querySelector('[data-palette-section="keepers"] .ap-cmdk-section-count')?.textContent).toBe('6 / 67')

    // Scoped browsing (`@` Keepers) caps at 40 primary Keepers without 4x action repetition
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    await act(async () => {
      fireEvent.input(input, { target: { value: '@' } })
    })
    const keeperRows = container.querySelectorAll('.ap-cmdk-item')
    expect(keeperRows.length).toBe(40)
    expect(container.querySelector('[data-testid="cmdk-more-hint"]')?.textContent).toContain('+27개 더 있음')

    // Pre-indexed search finds exact Korean & Keeper hits accurately and reports totalMatched
    const entitySet = buildLiveEntityCommands(ADMIN, {
      keepers: manyKeepers,
      tasks: Array.from({ length: 200 }, (_, i) => ({
        id: `task-${String(i + 1).padStart(3, '0')}`,
        title: `대시보드 속도 최적화 작업 #${i + 1}`,
        description: null,
        criteria: null,
        priority: 1,
        status: 'InProgress',
        assignee: 'sangsu',
        goalId: null,
        verificationId: null,
        createdAt: null,
        updatedAt: null,
        cancelledBy: null,
        cancelReason: null,
        unansweredRejection: null,
        flawRejections: { kind: 'read', rows: [] },
        handoff: { kind: 'absent' },
      })),
      goals: [],
      boardPosts: [],
      artifacts: [],
      wikiPages: [],
      sandboxFleet: null,
    })
    const index = createPaletteSearchIndex(entitySet.all)
    const koResult = index.search('대시보드 속도', 40)
    expect(koResult.matches).toHaveLength(40)
    expect(koResult.totalMatched).toBe(200)
    expect(koResult.matches[0]?.labelRanges.length).toBeGreaterThan(0)

    const keeperResult = index.search('keeper-ops-42', 10)
    expect(keeperResult.matches[0]?.item.id).toBe('keeper:keeper-ops-42')
  })

  it('does zero work and subscribes to zero entity caches while closed', async () => {
    commandPaletteOpen.value = false
    const { container } = await act(async () => render(h(CommandPalette, {})))
    expect(container.querySelector('.ap-cmdk-dialog')).toBeNull()

    // Publishing cache updates while closed must not throw or mount anything
    await act(async () => {
      await resourceCache.fetch<KeeperListing>(
        keeperRosterSources.listing,
        async () => ok({
          rows: [runningKeeper!],
          observerInstance: 'obs-1',
          hasCandleProjection: false,
          readOrder: 1,
        }),
      )
    })
    expect(container.querySelector('.ap-cmdk-dialog')).toBeNull()
  })

  it('clears stale selection on query edits so Backspace never resurrects an earlier arrowed row', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ data: {} }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    })))
    const manyKeepers = keeperRosterRows(
      Array.from({ length: 12 }, (_, i) => ({
        name: `keeper-${String(i + 1).padStart(2, '0')}`,
        phase: 'running',
        paused: false,
        keepalive_running: true,
        ownership: { kind: 'operator' as const },
      })),
    )
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok({
        rows: manyKeepers,
        observerInstance: 'obs-1',
        hasCandleProjection: false,
        readOrder: 1,
      }),
    )

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!

    // Type 'kee' -> arrow down 4 rows
    await act(async () => {
      fireEvent.input(input, { target: { value: 'kee' } })
    })
    const initialFirstId = container.querySelector('#ap-cmdk-opt-0')?.getAttribute('data-command-id')
    expect(initialFirstId).not.toBeNull()

    for (let i = 0; i < 4; i += 1) {
      await act(async () => {
        fireEvent.keyDown(input, { key: 'ArrowDown' })
      })
    }
    const arrowedId = container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')
    expect(arrowedId).not.toBe(initialFirstId)

    // Type 'p' -> Backspace back to 'kee': selection MUST stay at index 0, NOT resurrect arrowedId
    await act(async () => {
      fireEvent.input(input, { target: { value: 'keep' } })
    })
    await act(async () => {
      fireEvent.input(input, { target: { value: 'kee' } })
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe(initialFirstId)
    expect(input.getAttribute('aria-activedescendant')).toBe('ap-cmdk-opt-0')
  })

  it('moves selection from setting:search fallback to real top match on late async fill and preserves wheel scroll', async () => {
    let resolveWiki!: (response: Response) => void
    const wikiPending = new Promise<Response>((resolve) => { resolveWiki = resolve })
    let wikiCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      const bodyText = typeof init?.body === 'string' ? init.body : ''
      const isGlobalSearch = url.search.includes('GlobalSearchRelayQuery') || bodyText.includes('GlobalSearchRelayQuery')
      if (isGlobalSearch) {
        return Response.json({
          data: {
            globalSearch: {
              query: 'q',
              limitPerBucket: 8,
              scopes: ['BOARD_POSTS', 'BOARD_COMMENTS', 'WIKI', 'TASKS', 'GOALS', 'FILES', 'MEMOS'],
              totalHitCount: 0,
              buckets: [],
              degradedBuckets: [],
              unsearchedSandboxes: [],
            },
          },
        })
      }
      const isWiki = url.search.includes('WikiTabIndexQuery') || bodyText.includes('WikiTabIndexQuery')
      if (isWiki) {
        wikiCalls += 1
        if (wikiCalls === 1) return wikiPending
        return Response.json({
          data: {
            wikiIndex: {
              pagesTotal: 2,
              pagesReadable: 2,
              pagesUnreadable: 0,
              pages: {
                totalCount: 2,
                edges: [
                  {
                    cursor: 'c1',
                    node: {
                      id: 'wiki:zq-first',
                      slug: 'zq-first',
                      title: 'zq-unique First Doc',
                      summary: '',
                      source: 'RESEARCH',
                      updated: '2026-12-31T00:00:00Z',
                      revision: 1,
                      tags: [],
                      backlinkCount: 0,
                      __typename: 'WikiPage',
                    },
                  },
                  {
                    cursor: 'c2',
                    node: {
                      id: 'wiki:zq-second',
                      slug: 'zq-second',
                      title: 'zq-unique Second Doc',
                      summary: '',
                      source: 'RESEARCH',
                      updated: '2026-12-31T00:00:00Z',
                      revision: 1,
                      tags: [],
                      backlinkCount: 0,
                      __typename: 'WikiPage',
                    },
                  },
                ],
                pageInfo: { endCursor: 'c2', hasNextPage: false },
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
    }))

    commandPaletteOpen.value = true
    const { container } = await act(async () => render(h(CommandPalette, {})))
    const input = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    const list = container.querySelector<HTMLDivElement>('#ap-cmdk-list')!

    // Type a query that initially only matches the synthetic tail fallback (`setting:search`)
    await act(async () => {
      fireEvent.input(input, { target: { value: 'zq-unique' } })
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('setting:search')

    // Wait past 40ms debounce so WikiTabIndexQuery is in-flight, and simulate wheel scroll
    await waitFor(() => expect(wikiCalls).toBe(1))
    list.scrollTop = 180

    // Resolve Wiki with matching docs: selection MUST move to the top real hit (`wiki:zq-first`), NOT stay stuck on `setting:search`
    // AND wheel scrollTop MUST NOT be clobbered to 0 on the same query.
    await act(async () => {
      resolveWiki(Response.json({
        data: {
          wikiIndex: {
            pagesTotal: 1,
            pagesReadable: 1,
            pagesUnreadable: 0,
            pages: {
              totalCount: 1,
              edges: [{
                cursor: 'c1',
                node: {
                  id: 'wiki:zq-first',
                  slug: 'zq-first',
                  title: 'zq-unique First Doc',
                  summary: '',
                  source: 'RESEARCH',
                  updated: '2026-12-31T00:00:00Z',
                  revision: 1,
                  tags: [],
                  backlinkCount: 0,
                  __typename: 'WikiPage',
                },
              }],
              pageInfo: { endCursor: 'c1', hasNextPage: false },
            },
            tags: [],
            sources: [],
            lint: { totalFindings: 0 },
          },
        },
      }))
      await Promise.resolve()
    })

    await waitFor(() => {
      expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('wiki:zq-first')
    })
    expect(list.scrollTop).toBe(180)

    // Explicit arrow selection that shifts index when async rows prepend MUST scroll into view
    const scrollSpy = vi.fn()
    HTMLElement.prototype.scrollIntoView = scrollSpy
    await act(async () => {
      fireEvent.keyDown(input, { key: 'ArrowDown' })
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('setting:search')
    scrollSpy.mockClear()

    // Prepending a matching keeper shifts explicitly selected `setting:search` from index 1 -> 2 and keeps it scrolled into view
    await act(async () => {
      await resourceCache.fetch<KeeperListing>(
        keeperRosterSources.listing,
        async () => ok({
          rows: keeperRosterRows([
            { name: 'zq-unique-keeper', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
          ]),
          observerInstance: 'obs-1',
          hasCandleProjection: false,
          readOrder: 1,
        }),
        { reason: 'manual' },
      )
    })
    expect(container.querySelector('.ap-cmdk-item.is-selected')?.getAttribute('data-command-id')).toBe('setting:search')
    expect(scrollSpy).toHaveBeenCalledWith({ block: 'nearest' })

    // Re-opening palette and searching MUST refresh Wiki once even though Relay store is already warm
    await act(async () => { commandPaletteOpen.value = false })
    await act(async () => { commandPaletteOpen.value = true })
    const input2 = container.querySelector<HTMLInputElement>('.ap-cmdk-input')!
    await act(async () => {
      fireEvent.input(input2, { target: { value: 'zq-unique' } })
    })
    await waitFor(() => {
      expect(wikiCalls).toBe(2)
      expect(container.querySelector('[data-command-id="wiki:zq-second"]')).not.toBeNull()
    })
  })
})
