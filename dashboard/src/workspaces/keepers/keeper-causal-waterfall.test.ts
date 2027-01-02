// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { keeperCausalWaterfallPath } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation, graphqlVariables } from '../../test-support/graphql-request'
import type { KeeperCausalWaterfallRelayQuery$data } from '../../__generated__/KeeperCausalWaterfallRelayQuery.graphql'
import {
  CAUSAL_WATERFALL_TRUNCATED_NOTICE,
  formatCausalWaterfallError,
  layoutCausalWaterfall,
  resolveCausalJumpAction,
} from './keeper-causal-waterfall-model'
import {
  DEFAULT_CAUSAL_SCOPE_NOTICE,
  type CausalWaterfallData,
} from './keeper-causal-waterfall-relay'
import { KeeperCausalWaterfall } from './keeper-causal-waterfall'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KeeperChatTab } from './keeper-chat-tab'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

type RawWaterfall = KeeperCausalWaterfallRelayQuery$data['causalWaterfall']

function makeWaterfallPayload(overrides: Partial<RawWaterfall> = {}): RawWaterfall {
  return {
    rootId: 'n-root',
    scopeNotice: '현재 권한 범위 내 이벤트만 표시',
    truncated: false,
    nodes: [
      {
        id: 'n-root',
        depth: 0,
        keeper: 'alpha',
        kind: 'TURN',
        turnRef: 'tr1#10',
        recordedAt: 1_795_000_100,
        requestLatencyMs: 420,
        patchId: null,
        cableId: null,
        verificationId: null,
        gap: null,
      },
    ],
    edges: [],
    ...overrides,
  }
}

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

describe('keeper-causal-waterfall-model', () => {
  it('lays out bidirectional upstream->root->downstream chains and preserves unattached nodes', () => {
    const data: CausalWaterfallData = {
      rootId: 'n-root',
      scopeNotice: DEFAULT_CAUSAL_SCOPE_NOTICE,
      truncated: false,
      nodes: [
        {
          id: 'n-parent',
          depth: 1,
          keeper: 'lead',
          kind: 'TURN',
          turnRef: 'tr-lead#1',
          recordedAt: 1_795_000_000,
          requestLatencyMs: 120,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-root',
          depth: 0,
          keeper: 'worker',
          kind: 'TURN',
          turnRef: 'tr-worker#2',
          recordedAt: 1_795_000_050,
          requestLatencyMs: 310,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-verify',
          depth: 1,
          keeper: 'worker',
          kind: 'VERIFICATION',
          turnRef: null,
          recordedAt: 1_795_000_090,
          requestLatencyMs: null,
          patchId: null,
          cableId: null,
          verificationId: 'ver-9',
          gap: null,
        },
        {
          id: 'n-orphan',
          depth: 2,
          keeper: 'worker',
          kind: 'GAP',
          turnRef: 'tr-worker#0',
          recordedAt: null,
          requestLatencyMs: null,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: 'MISSING',
        },
      ],
      edges: [
        { parentId: 'n-parent', childId: 'n-root', kind: 'DELEGATION' },
        { parentId: 'n-root', childId: 'n-verify', kind: 'VERIFICATION_SUBMISSION' },
      ],
    }

    const layout = layoutCausalWaterfall(data)
    expect(layout.hasCycle).toBe(false)
    expect(layout.hasUnattached).toBe(true)
    expect(layout.rows.map((r) => ({ id: r.node.id, indent: r.indent, isRoot: r.isRoot, edge: r.incomingEdge, unattached: r.unattached }))).toEqual([
      { id: 'n-parent', indent: 0, isRoot: false, edge: null, unattached: false },
      { id: 'n-root', indent: 1, isRoot: true, edge: 'DELEGATION', unattached: false },
      { id: 'n-verify', indent: 2, isRoot: false, edge: 'VERIFICATION_SUBMISSION', unattached: false },
      { id: 'n-orphan', indent: 0, isRoot: false, edge: null, unattached: true },
    ])
  })

  it('handles directed cycles and self-loops deterministically without infinite recursion', () => {
    const data: CausalWaterfallData = {
      rootId: 'n-a',
      scopeNotice: DEFAULT_CAUSAL_SCOPE_NOTICE,
      truncated: false,
      nodes: [
        {
          id: 'n-a',
          depth: 0,
          keeper: 'alpha',
          kind: 'TURN',
          turnRef: 'tr#1',
          recordedAt: 1_795_000_010,
          requestLatencyMs: 100,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-b',
          depth: 1,
          keeper: 'beta',
          kind: 'TURN',
          turnRef: 'tr#2',
          recordedAt: 1_795_000_020,
          requestLatencyMs: 150,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
      ],
      edges: [
        { parentId: 'n-a', childId: 'n-b', kind: 'DELEGATION' },
        { parentId: 'n-b', childId: 'n-a', kind: 'DELEGATE_COMPLETION' },
        { parentId: 'n-a', childId: 'n-a', kind: 'PATCHBAY_WAKE' },
      ],
    }

    const layout = layoutCausalWaterfall(data)
    expect(layout.hasCycle).toBe(true)
    expect(layout.rows.map((r) => r.node.id)).toEqual(['n-a', 'n-b'])
    expect(layout.rows[0]!.extraRefs).toEqual([
      expect.objectContaining({ targetId: 'n-a', kind: 'PATCHBAY_WAKE', isCycle: true }),
    ])
    expect(layout.rows[1]!.extraRefs).toEqual([
      expect.objectContaining({ targetId: 'n-a', kind: 'DELEGATE_COMPLETION', isCycle: true }),
    ])
  })

  it('permits jumps ONLY to TURN nodes belonging to the current or explicitly visible Keepers', () => {
    const visible = new Set(['alpha', 'beta'])
    const baseTurn = {
      id: 'n-1',
      depth: 1,
      keeper: 'beta',
      kind: 'TURN' as const,
      turnRef: 'tr-b#3',
      recordedAt: 1_795_000_000,
      requestLatencyMs: 50,
      patchId: null,
      cableId: null,
      verificationId: null,
      gap: null,
    }

    expect(resolveCausalJumpAction(baseTurn, 'alpha', 'tr-a#1', visible)).toEqual({
      kind: 'other_keeper',
      keeper: 'beta',
      turnRef: 'tr-b#3',
    })
    expect(
      resolveCausalJumpAction({ ...baseTurn, keeper: 'private-peer' }, 'alpha', 'tr-a#1', visible),
    ).toEqual({ kind: 'none' })
    expect(
      resolveCausalJumpAction({ ...baseTurn, keeper: 'alpha', turnRef: 'tr-a#2' }, 'alpha', 'tr-a#1', visible),
    ).toEqual({ kind: 'same_keeper', turnRef: 'tr-a#2' })
    expect(
      resolveCausalJumpAction({ ...baseTurn, keeper: 'alpha', turnRef: 'tr-a#1' }, 'alpha', 'tr-a#1', visible),
    ).toEqual({ kind: 'none' })
    expect(
      resolveCausalJumpAction({ ...baseTurn, kind: 'GAP', gap: 'MISSING' }, 'alpha', 'tr-a#1', visible),
    ).toEqual({ kind: 'none' })
  })

  it('sanitizes internal error messages and stack traces', () => {
    const msg = formatCausalWaterfallError({
      kind: 'server',
      status: 500,
      code: 'graphql_error',
      message: 'Sys_error("/secret/.masc/keepers/bob/turn_records.jsonl: Permission denied") at lib/causal.ml:88',
      retryable: true,
    })
    expect(msg).not.toContain('Sys_error')
    expect(msg).not.toContain('/secret/')
    expect(msg).not.toContain('bob')
  })
})

describe('KeeperCausalWaterfall component', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ accountId: 'acct-1', role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('renders fixed count-independent scopeNotice, GAP (MISSING & UNREADABLE), truncated notice, and visible-only Keeper jumps', async () => {
    const payload = makeWaterfallPayload({
      scopeNotice: '   ',
      truncated: true,
      nodes: [
        {
          id: 'n-root',
          depth: 0,
          keeper: 'alpha',
          kind: 'TURN',
          turnRef: 'tr-a#10',
          recordedAt: 1_795_000_100,
          requestLatencyMs: 350,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-pb',
          depth: 1,
          keeper: 'beta',
          kind: 'PATCHBAY_PASSAGE',
          turnRef: null,
          recordedAt: 1_795_000_110,
          requestLatencyMs: null,
          patchId: 'patch-7',
          cableId: 'cable-3',
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-visible-peer',
          depth: 2,
          keeper: 'beta',
          kind: 'TURN',
          turnRef: 'tr-b#4',
          recordedAt: 1_795_000_120,
          requestLatencyMs: 1200,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-unlisted-peer',
          depth: 1,
          keeper: 'unlisted-keeper',
          kind: 'TURN',
          turnRef: 'tr-u#9',
          recordedAt: 1_795_000_125,
          requestLatencyMs: 90,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: null,
        },
        {
          id: 'n-gap-missing',
          depth: 1,
          keeper: 'alpha',
          kind: 'GAP',
          turnRef: 'tr-a#9',
          recordedAt: null,
          requestLatencyMs: null,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: 'MISSING',
        },
        {
          id: 'n-gap-unreadable',
          depth: 1,
          keeper: 'alpha',
          kind: 'GAP',
          turnRef: 'tr-a#8',
          recordedAt: null,
          requestLatencyMs: null,
          patchId: null,
          cableId: null,
          verificationId: null,
          gap: 'UNREADABLE',
        },
      ],
      edges: [
        { parentId: 'n-root', childId: 'n-pb', kind: 'PATCHBAY_DELIVERY' },
        { parentId: 'n-pb', childId: 'n-visible-peer', kind: 'PATCHBAY_WAKE' },
        { parentId: 'n-root', childId: 'n-unlisted-peer', kind: 'DELEGATION' },
        { parentId: 'n-root', childId: 'n-gap-missing', kind: 'DELEGATION' },
        { parentId: 'n-root', childId: 'n-gap-unreadable', kind: 'VERIFICATION_FOLLOWUP' },
      ],
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'KeeperCausalWaterfallRelayQuery') {
        return Response.json({ data: { causalWaterfall: payload } })
      }
      return new Response(null, { status: 404 })
    }))

    const onOpenKeeperTurn = vi.fn()
    const view = render(html`
      <${KeeperCausalWaterfall}
        keeperName="alpha"
        turnRef="tr-a#10"
        visibleKeepers=${new Set(['alpha', 'beta'])}
        canRead=${true}
        onOpenKeeperTurn=${onOpenKeeperTurn}
      />
    `)

    await waitFor(() => {
      expect(view.getAllByTestId('causal-waterfall-node')).toHaveLength(6)
    })

    // Fixed count-independent scopeNotice fallback
    expect(view.getByTestId('causal-waterfall-scope-notice').textContent?.trim()).toBe(DEFAULT_CAUSAL_SCOPE_NOTICE)
    // Truncated notice
    expect(view.getByTestId('causal-waterfall-truncated').textContent?.trim()).toBe(CAUSAL_WATERFALL_TRUNCATED_NOTICE)

    // GAP nodes distinguish MISSING vs UNREADABLE
    const missingNode = view.container.querySelector<HTMLElement>('[data-node-id="n-gap-missing"]')!
    const unreadableNode = view.container.querySelector<HTMLElement>('[data-node-id="n-gap-unreadable"]')!
    expect(within(missingNode).getByTestId('causal-waterfall-gap-detail').textContent).toContain('MISSING')
    expect(within(unreadableNode).getByTestId('causal-waterfall-gap-detail').textContent).toContain('UNREADABLE')

    // Patchbay metadata
    const pbNode = view.container.querySelector<HTMLElement>('[data-node-id="n-pb"]')!
    expect(within(pbNode).getByTestId('causal-waterfall-patch-id').textContent).toContain('patch-7')
    expect(within(pbNode).getByTestId('causal-waterfall-cable-id').textContent).toContain('cable-3')
    expect(within(pbNode).getByTestId('causal-waterfall-edge-kind').textContent?.trim()).toBe('Patchbay 전달')

    // Visible peer has a jump button; unlisted peer has NO button/link
    const visiblePeerNode = view.container.querySelector<HTMLElement>('[data-node-id="n-visible-peer"]')!
    const jumpBtn = within(visiblePeerNode).getByTestId('causal-waterfall-jump-keeper')
    fireEvent.click(jumpBtn)
    expect(onOpenKeeperTurn).toHaveBeenCalledWith('beta', 'tr-b#4')

    const unlistedPeerNode = view.container.querySelector<HTMLElement>('[data-node-id="n-unlisted-peer"]')!
    expect(within(unlistedPeerNode).queryByRole('button')).toBeNull()
    expect(within(unlistedPeerNode).queryByRole('link')).toBeNull()
  })

  it('discards stale responses when switching (keeper, turnRef) or sessionEpoch / account', async () => {
    const slowFirst = deferred<Response>()
    const fastSecond = deferred<Response>()
    const postEpochSwitch = deferred<Response>()
    let callCount = 0

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) !== 'KeeperCausalWaterfallRelayQuery') {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      callCount += 1
      if (callCount === 1) return slowFirst.promise
      if (callCount === 2) return fastSecond.promise
      return postEpochSwitch.promise
    }))

    const view = render(html`
      <${KeeperCausalWaterfall}
        keeperName="alpha"
        turnRef="tr#1"
        canRead=${true}
      />
    `)

    await waitFor(() => expect(callCount).toBe(1))

    // Switch turnRef before first request finishes
    view.rerender(html`
      <${KeeperCausalWaterfall}
        keeperName="alpha"
        turnRef="tr#2"
        canRead=${true}
      />
    `)

    await waitFor(() => expect(callCount).toBe(2))

    // Resolve second request first
    await act(async () => {
      fastSecond.resolve(Response.json({
        data: {
          causalWaterfall: makeWaterfallPayload({
            rootId: 'n-second',
            nodes: [{
              id: 'n-second',
              depth: 0,
              keeper: 'alpha',
              kind: 'TURN',
              turnRef: 'tr#2',
              recordedAt: 1_795_000_200,
              requestLatencyMs: 200,
              patchId: null,
              cableId: null,
              verificationId: null,
              gap: null,
            }],
          }),
        },
      }))
    })

    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain('tr#2')
    })

    // Late resolution of first request MUST NOT overwrite tr#2
    await act(async () => {
      slowFirst.resolve(Response.json({
        data: {
          causalWaterfall: makeWaterfallPayload({
            rootId: 'n-stale-first',
            nodes: [{
              id: 'n-stale-first',
              depth: 0,
              keeper: 'alpha',
              kind: 'TURN',
              turnRef: 'tr#1',
              recordedAt: 1_795_000_100,
              requestLatencyMs: 100,
              patchId: null,
              cableId: null,
              verificationId: null,
              gap: null,
            }],
          }),
        },
      }))
      await Promise.resolve()
    })

    expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain('tr#2')
    expect(view.container.textContent).not.toContain('tr#1')

    // Now simulate account / sessionEpoch switch: prior data must vanish immediately
    await act(async () => {
      authSession.value = makeSignedInSession({ accountId: 'acct-2', role: 'worker' })
      bumpSessionEpoch()
    })

    await waitFor(() => expect(callCount).toBe(3))
    expect(view.container.textContent).not.toContain('tr#2')
    expect(view.getByTestId('causal-waterfall-loading')).toBeTruthy()

    await act(async () => {
      postEpochSwitch.resolve(Response.json({
        data: {
          causalWaterfall: makeWaterfallPayload({
            rootId: 'n-epoch-2',
            nodes: [{
              id: 'n-epoch-2',
              depth: 0,
              keeper: 'alpha',
              kind: 'TURN',
              turnRef: 'tr#2-acct2',
              recordedAt: 1_795_000_300,
              requestLatencyMs: 95,
              patchId: null,
              cableId: null,
              verificationId: null,
              gap: null,
            }],
          }),
        },
      }))
    })

    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain('tr#2-acct2')
    })
  })

  it('shows honest locked/empty/error states without speculative fetches or raw stack traces', async () => {
    const fetchSpy = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'KeeperCausalWaterfallRelayQuery') {
        return Response.json({
          data: null,
          errors: [{ message: 'Internal failure at /var/private/keepers/secret.ml line 42' }],
        })
      }
      return new Response(null, { status: 404 })
    })
    vi.stubGlobal('fetch', fetchSpy)

    // Locked -> zero fetch
    authSession.value = makePlayerSession()
    const locked = render(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef="tr#1" canRead=${false} />
    `)
    expect(locked.getByTestId('causal-waterfall-locked')).toBeTruthy()
    expect(fetchSpy).not.toHaveBeenCalled()
    locked.unmount()

    // Empty turnRef -> zero fetch
    authSession.value = makeSignedInSession({ role: 'admin' })
    const empty = render(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef=${null} canRead=${true} />
    `)
    expect(empty.getByTestId('causal-waterfall-no-turn')).toBeTruthy()
    expect(empty.getByTestId('causal-waterfall-scope-notice').textContent?.trim()).toBe(DEFAULT_CAUSAL_SCOPE_NOTICE)
    expect(fetchSpy).not.toHaveBeenCalled()
    empty.unmount()

    // Server error -> sanitized honest alert without raw path
    const errored = render(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef="tr#1" canRead=${true} />
    `)
    await waitFor(() => {
      expect(errored.getByTestId('causal-waterfall-error')).toBeTruthy()
    })
    const errorText = errored.getByTestId('causal-waterfall-error').textContent ?? ''
    expect(errorText).not.toContain('/var/private/')
    expect(errorText).not.toContain('secret.ml')
  })
})

describe('Causal Waterfall deep-link integration via KeeperChatTab', () => {
  setUpKeeperScreens()

  it('deep-links directly to (keeper, turnRef) on the Causal Waterfall tab and strips debug params cleanly', async () => {
    resetRouterForTests('/keepers')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const observedVars: Array<Record<string, unknown> | null> = []

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op === 'KeeperCausalWaterfallRelayQuery') {
        observedVars.push(graphqlVariables(input, init))
        return Response.json({
          data: {
            causalWaterfall: makeWaterfallPayload({
              rootId: 'n-deep',
              nodes: [{
                id: 'n-deep',
                depth: 0,
                keeper: 'scout',
                kind: 'TURN',
                turnRef: 'tr-ide#42',
                recordedAt: 1_795_000_500,
                requestLatencyMs: 250,
                patchId: null,
                cableId: null,
                verificationId: null,
                gap: null,
              }],
            }),
          },
        })
      }
      return Response.json({ messages: [], entries: [], rows: [], has_more: false, next_cursor: null })
    }))

    navigate(`${keeperCausalWaterfallPath('scout', 'tr-ide#42')}&chatPicture=ink`)
    const keeper = makeRosterKeeper({ name: 'scout' })
    const view = render(html`
      <${KeeperChatTab}
        keeper=${keeper}
        visibleKeepers=${new Set(['scout'])}
        onInspect=${vi.fn()}
        onMutated=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain('tr-ide#42')
    })

    expect(observedVars).toContainEqual(
      expect.objectContaining({ keeper: 'scout', turnRef: 'tr-ide#42' }),
    )
    expect(currentRoute.peek().query).toEqual({ chatPicture: 'ink' })
  })

  it('loads the Causal Waterfall lazily inside KeeperDebugCompanion when switching to the 인과 흐름 tab', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const causalCalls: Array<Record<string, unknown> | null> = []
    const record = JSON.parse(
      readFileSync(resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8').split('\n')[0]!,
    ) as Record<string, unknown>
    const keeperName = String(record.keeper)
    const turnRef = String(record.turn_ref)
    const ts = Number(record.ts)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (graphqlOperation(input, init) === 'KeeperCausalWaterfallRelayQuery') {
        causalCalls.push(graphqlVariables(input, init))
        return Response.json({
          data: {
            causalWaterfall: makeWaterfallPayload({
              rootId: 'n-tab',
              nodes: [{
                id: 'n-tab',
                depth: 0,
                keeper: keeperName,
                kind: 'TURN',
                turnRef,
                recordedAt: ts,
                requestLatencyMs: 180,
                patchId: null,
                cableId: null,
                verificationId: null,
                gap: null,
              }],
            }),
          },
        })
      }
      if (url.includes('/turn-records')) {
        return Response.json({
          keeper: keeperName,
          count: 1,
          skipped_rows: 0,
          source: 'turn_record',
          producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
          durable_store: `.masc/keepers/${keeperName}/turn-records`,
          dashboard_surface: '/api/v1/keepers/:name/turn-records',
          freshness_slo_s: 300,
          live_turn_in_progress: false,
          live_turn_started_at_unix: null,
          live_turn_last_progress_at_unix: null,
          latest_ts_unix: ts,
          latest_ts_iso: new Date(Math.floor(ts) * 1000).toISOString().replace('.000Z', 'Z'),
          latest_age_s: 10,
          health: 'ok',
          stale_reason: null,
          memory_os: {
            keeper: keeperName,
            snapshot_store: `.masc/keepers/${keeperName}.memory-current.json`,
            recall_enabled: true,
            revision: 0,
            updated_at: null,
            update_source: null,
            read_errors: [],
            facts: { shown: 0, current: 0, items: [] },
            change: { added: [], removed: [], retained: 0, invalidated: [] },
          },
          entries: [{ record, diff_vs_prev: null }],
        })
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`
      <${KeeperDebugCompanion}
        keeperName=${keeperName}
        ownership=${{ kind: 'operator' }}
        visibleKeepers=${new Set([keeperName])}
        onClose=${vi.fn()}
        onInspect=${vi.fn()}
      />
    `)

    // Does not query causalWaterfall before switching to 인과 흐름 tab
    await waitFor(() => expect(view.getByRole('tab', { name: '인과 흐름' })).toBeTruthy())
    expect(causalCalls).toHaveLength(0)

    fireEvent.click(view.getByRole('tab', { name: '인과 흐름' }))

    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain(turnRef)
    })
    expect(causalCalls).toContainEqual(
      expect.objectContaining({ keeper: keeperName, turnRef }),
    )
  })

  it('surfaces /turn-records loading and failure honestly on the 인과 흐름 tab and recovers on retry', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const record = JSON.parse(
      readFileSync(resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8').split('\n')[0]!,
    ) as Record<string, unknown>
    const keeperName = String(record.keeper)
    const turnRef = String(record.turn_ref)
    const ts = Number(record.ts)

    const firstTurnRecords = deferred<Response>()
    let turnRecordCalls = 0
    let causalCalls = 0

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (graphqlOperation(input, init) === 'KeeperCausalWaterfallRelayQuery') {
        causalCalls += 1
        return Promise.resolve(Response.json({
          data: {
            causalWaterfall: makeWaterfallPayload({
              rootId: 'n-retry',
              nodes: [{
                id: 'n-retry',
                depth: 0,
                keeper: keeperName,
                kind: 'TURN',
                turnRef,
                recordedAt: ts,
                requestLatencyMs: 210,
                patchId: null,
                cableId: null,
                verificationId: null,
                gap: null,
              }],
            }),
          },
        }))
      }
      if (url.includes('/turn-records')) {
        turnRecordCalls += 1
        if (turnRecordCalls === 1) return firstTurnRecords.promise
        return Promise.resolve(Response.json({
          keeper: keeperName,
          count: 1,
          skipped_rows: 0,
          source: 'turn_record',
          producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
          durable_store: `.masc/keepers/${keeperName}/turn-records`,
          dashboard_surface: '/api/v1/keepers/:name/turn-records',
          freshness_slo_s: 300,
          live_turn_in_progress: false,
          live_turn_started_at_unix: null,
          live_turn_last_progress_at_unix: null,
          latest_ts_unix: ts,
          latest_ts_iso: new Date(Math.floor(ts) * 1000).toISOString().replace('.000Z', 'Z'),
          latest_age_s: 10,
          health: 'ok',
          stale_reason: null,
          memory_os: {
            keeper: keeperName,
            snapshot_store: `.masc/keepers/${keeperName}.memory-current.json`,
            recall_enabled: true,
            revision: 0,
            updated_at: null,
            update_source: null,
            read_errors: [],
            facts: { shown: 0, current: 0, items: [] },
            change: { added: [], removed: [], retained: 0, invalidated: [] },
          },
          entries: [{ record, diff_vs_prev: null }],
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    const view = render(html`
      <${KeeperDebugCompanion}
        keeperName=${keeperName}
        ownership=${{ kind: 'operator' }}
        visibleKeepers=${new Set([keeperName])}
        focusTurn=${{ turnRef: null, tab: 'causal', seq: 1 }}
        onClose=${vi.fn()}
        onInspect=${vi.fn()}
      />
    `)

    // While /turn-records is pending, render loading (never no-turn placeholder)
    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-loading')).toBeTruthy()
    })
    expect(view.queryByTestId('causal-waterfall-no-turn')).toBeNull()

    // Fail /turn-records with internal 500 error -> must show sanitized alert + enabled refresh
    await act(async () => {
      firstTurnRecords.resolve(new Response(JSON.stringify({ error: 'EIO /secret/keepers/turn_records.jsonl' }), {
        status: 500,
        headers: { 'content-type': 'application/json' },
      }))
    })

    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-error')).toBeTruthy()
    })
    expect(view.queryByTestId('causal-waterfall-no-turn')).toBeNull()
    expect(view.getByTestId('causal-waterfall-error').textContent).not.toContain('/secret/keepers/')

    const refreshBtn = view.getByTestId('causal-waterfall-refresh') as HTMLButtonElement
    expect(refreshBtn.disabled).toBe(false)

    // Clicking Refresh retries /turn-records and then loads the Causal Waterfall
    fireEvent.click(refreshBtn)
    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain(turnRef)
    })
    expect(turnRecordCalls).toBe(2)
    expect(causalCalls).toBe(1)
  })

  it('shows loading on settled turnRef switch without blank frame and reports unexpected non-controller abort', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const secondRead = deferred<Response>()
    let calls = 0

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) !== 'KeeperCausalWaterfallRelayQuery') {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      calls += 1
      if (calls === 1) {
        return Promise.resolve(Response.json({
          data: {
            causalWaterfall: makeWaterfallPayload({
              rootId: 'n-settled-1',
              nodes: [{
                id: 'n-settled-1',
                depth: 0,
                keeper: 'alpha',
                kind: 'TURN',
                turnRef: 'tr#settled-1',
                recordedAt: 1_795_000_100,
                requestLatencyMs: 120,
                patchId: null,
                cableId: null,
                verificationId: null,
                gap: null,
              }],
            }),
          },
        }))
      }
      if (calls === 2) return secondRead.promise
      return Promise.reject(new DOMException('unexpected abort', 'AbortError'))
    }))

    const view = render(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef="tr#settled-1" canRead=${true} />
    `)
    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-turn-ref').textContent).toContain('tr#settled-1')
    })

    // Switch turnRef after settled response -> immediately displays loading (never blank)
    view.rerender(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef="tr#settled-2" canRead=${true} />
    `)
    expect(view.getByTestId('causal-waterfall-loading')).toBeTruthy()
    await waitFor(() => expect(calls).toBe(2))

    // Switch to tr#aborted whose fetch rejects with non-controller AbortError -> honest error alert
    view.rerender(html`
      <${KeeperCausalWaterfall} keeperName="alpha" turnRef="tr#aborted" canRead=${true} />
    `)
    await waitFor(() => {
      expect(view.getByTestId('causal-waterfall-error')).toBeTruthy()
    })
    expect((view.getByTestId('causal-waterfall-refresh') as HTMLButtonElement).disabled).toBe(false)
  })
})
