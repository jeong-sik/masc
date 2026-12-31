// @vitest-environment jsdom

import { act, cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { KeeperBoardAttentionQuery } from '../../__generated__/KeeperBoardAttentionQuery.graphql'
import { boardAttentionKey } from '../../api/keeper-board-attention'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  type AuthSession,
} from '../../core/auth'
import * as observer from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import {
  isKeeperSandboxGqlUrl,
  keeperSandboxFoundGqlBody,
} from '../../test-support/sandboxes-graphql'
import {
  BOARD_ATTENTION_HELD_REASON_LABELS,
  KeeperBoardAttentionCard,
} from './keeper-board-attention-card'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import type { KeeperOwnership } from './types'

type AttentionWire = KeeperBoardAttentionQuery['response']['keeperBoardAttention']

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function attentionEnvelope(payload: AttentionWire) {
  return { data: { keeperBoardAttention: payload } }
}

const originalFetch = globalThis.fetch

beforeEach(() => {
  resetAuthStateForTests()
  observer.resetObserverStateForTests()
  resourceCache.clearAll()
})

afterEach(() => {
  cleanup()
  globalThis.fetch = originalFetch
  vi.restoreAllMocks()
  resourceCache.clearAll()
  observer.resetObserverStateForTests()
  resetAuthStateForTests()
})

describe('KeeperBoardAttentionCard', () => {
  const deniedMatrix: readonly {
    readonly label: string
    readonly session: AuthSession
    readonly ownership?: KeeperOwnership
    readonly canReadTurns?: boolean
  }[] = [
    { label: 'probing', session: { kind: 'probing' }, ownership: { kind: 'operator' } },
    { label: 'signed_out', session: makeSignedOutSession(), ownership: { kind: 'operator' } },
    { label: 'player', session: makePlayerSession(), ownership: { kind: 'operator' } },
    { label: 'admin + omitted ownership', session: makeSignedInSession({ role: 'admin' }), ownership: undefined },
    { label: 'admin + unknown ownership', session: makeSignedInSession({ role: 'admin' }), ownership: { kind: 'unknown' } },
    { label: 'worker + unknown ownership', session: makeSignedInSession({ role: 'worker' }), ownership: { kind: 'unknown' } },
    {
      label: 'non-owner admin on person keeper',
      session: makeSignedInSession({ accountId: 'acc-admin', role: 'admin' }),
      ownership: { kind: 'person', ownerAccountId: 'acc-alice' },
    },
    {
      label: 'non-owner worker on person keeper',
      session: makeSignedInSession({ accountId: 'acc-bob', role: 'worker' }),
      ownership: { kind: 'person', ownerAccountId: 'acc-alice' },
    },
    {
      label: 'authorized session with canReadTurns=false',
      session: makeSignedInSession({ role: 'admin' }),
      ownership: { kind: 'operator' },
      canReadTurns: false,
    },
  ]

  it.each(deniedMatrix)(
    'fails closed with 0 speculative fetches and renders nothing for $label',
    async ({ session, ownership, canReadTurns }) => {
      authSession.value = session
      bumpSessionEpoch()

      const fetchSpy = vi.fn(async () => jsonResponse(attentionEnvelope({ keepers: [], errors: [] })))
      globalThis.fetch = fetchSpy as typeof fetch

      const view = render(html`
        <${KeeperBoardAttentionCard}
          keeperName="sangsu"
          ownership=${ownership}
          canReadTurns=${canReadTurns}
        />
      `)
      await act(async () => {
        await new Promise((r) => setTimeout(r, 20))
      })

      expect(view.queryByTestId('keeper-board-attention-card')).toBeNull()
      expect(fetchSpy).not.toHaveBeenCalled()
    },
  )

  it('displays loading, clear/empty, and honest read-error states with zero action/retry buttons', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()

    let resolveFirst!: (res: Response) => void
    const firstRead = new Promise<Response>((resolve) => { resolveFirst = resolve })
    globalThis.fetch = vi.fn(async () => firstRead) as typeof fetch

    const view = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)

    // 1. Loading state, 0 buttons
    expect(view.getByTestId('board-attention-loading')).toBeTruthy()
    expect(view.container.querySelectorAll('button')).toHaveLength(0)

    // 2. Empty / clear state when nothing waiting, failed, held, or errored
    await act(async () => {
      resolveFirst(jsonResponse(attentionEnvelope({
        keepers: [{ keeperName: 'sangsu', waiting: null, failed: null, held: [] }],
        errors: [],
      })))
    })
    await waitFor(() => {
      expect(view.queryByTestId('board-attention-empty')).not.toBeNull()
    })
    expect(view.container.querySelectorAll('button')).toHaveLength(0)
    view.unmount()

    // 3. Honest error state when query fails — still 0 buttons (no retry/requeue)
    resourceCache.clearAll()
    bumpSessionEpoch()
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'backend down' }, 503)) as typeof fetch
    const errView = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)
    await waitFor(() => {
      expect(errView.queryByTestId('board-attention-error')).not.toBeNull()
    })
    expect(errView.container.querySelectorAll('button')).toHaveLength(0)
  })

  it('renders waiting, failed, all 7 held reasons with Korean labels, and CANDIDATE/PARTITION ledger errors while isolating other keepers', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-alice', role: 'worker' })
    bumpSessionEpoch()

    const nowSec = Math.floor(Date.now() / 1000)
    const allReasons: AttentionWire['keepers'][number]['held'] = [
      { reason: 'CANDIDATE_MEMBERSHIP_CONFLICT', count: 1, latestBlockedAt: nowSec - 120 },
      { reason: 'DURABLE_PARTITION_INVARIANT', count: 2, latestBlockedAt: nowSec - 240 },
      { reason: 'EXACT_FLOW_REPLAYED', count: 3, latestBlockedAt: nowSec - 360 },
      { reason: 'EXACT_FLOW_BOOKKEEPING_FAILED', count: 4, latestBlockedAt: nowSec - 480 },
      { reason: 'EXACT_COMPLETION_FAILED', count: 5, latestBlockedAt: nowSec - 600 },
      { reason: 'UNEXPECTED_WORKER_FAILURE', count: 6, latestBlockedAt: nowSec - 720 },
      { reason: 'EXACT_EXECUTION_QUARANTINED', count: 7, latestBlockedAt: nowSec - 840 },
    ]

    globalThis.fetch = vi.fn(async () => jsonResponse(attentionEnvelope({
      keepers: [
        {
          keeperName: 'alice-personal',
          waiting: { count: 3, oldestCreatedAt: nowSec - 300 },
          failed: { count: 2, latestFailedAt: nowSec - 60 },
          held: allReasons,
        },
        {
          keeperName: 'other-keeper',
          waiting: { count: 99, oldestCreatedAt: nowSec - 999 },
          failed: null,
          held: [],
        },
      ],
      errors: [
        { __typename: 'KeeperBoardAttentionLedgerUnavailable', keeperName: 'alice-personal', ledger: 'CANDIDATE' },
        { __typename: 'KeeperBoardAttentionRowsUnreadable', keeperName: 'alice-personal', ledger: 'PARTITION', rows: 4 },
        { __typename: 'KeeperBoardAttentionLedgerUnavailable', keeperName: 'other-keeper', ledger: 'PARTITION' },
      ],
    }))) as typeof fetch

    const view = render(html`
      <${KeeperBoardAttentionCard}
        keeperName="alice-personal"
        ownership=${{ kind: 'person', ownerAccountId: 'acc-alice' }}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('board-attention-waiting')).not.toBeNull()
    })

    // Strict read-only: 0 buttons anywhere in card
    expect(view.container.querySelectorAll('button')).toHaveLength(0)
    expect(view.getByTestId('board-attention-waiting').textContent).toContain('3건')
    expect(view.getByTestId('board-attention-failed').textContent).toContain('2건')
    // Must not leak other-keeper's waiting count
    expect(view.container.textContent).not.toContain('99건')

    // All 7 held reasons rendered with crisp Korean labels
    const heldRows = view.getAllByTestId('board-attention-held-row')
    expect(heldRows).toHaveLength(7)
    for (const label of Object.values(BOARD_ATTENTION_HELD_REASON_LABELS)) {
      expect(view.container.textContent).toContain(label)
    }

    // Only alice-personal's 2 ledger diagnostics appear (CANDIDATE unavailable + PARTITION 4 rows unreadable)
    const ledgerErrors = view.getAllByTestId('board-attention-ledger-error')
    expect(ledgerErrors).toHaveLength(2)
    expect(ledgerErrors[0]?.getAttribute('data-ledger')).toBe('candidate')
    expect(ledgerErrors[0]?.textContent).toContain('후보 원장')
    expect(ledgerErrors[1]?.getAttribute('data-ledger')).toBe('partition')
    expect(ledgerErrors[1]?.textContent).toContain('파티션 원장')
    expect(ledgerErrors[1]?.textContent).toContain('4건')
  })

  it('does not claim clear/empty when ledger diagnostics fail even with zero waiting/failed/held counts', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()

    globalThis.fetch = vi.fn(async () => jsonResponse(attentionEnvelope({
      keepers: [{ keeperName: 'sangsu', waiting: null, failed: null, held: [] }],
      errors: [
        { __typename: 'KeeperBoardAttentionLedgerUnavailable', keeperName: 'sangsu', ledger: 'CANDIDATE' },
      ],
    }))) as typeof fetch

    const view = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)
    await waitFor(() => {
      expect(view.queryByTestId('board-attention-ledger-errors')).not.toBeNull()
    })
    expect(view.queryByTestId('board-attention-empty')).toBeNull()
  })

  it('never claims green clear when keepers omits this keeper, and marks stream-lost state honestly', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()

    // 1. Empty keepers array -> unreported (NOT board-attention-empty)
    globalThis.fetch = vi.fn(async () => jsonResponse(attentionEnvelope({
      keepers: [],
      errors: [],
    }))) as typeof fetch
    const emptyKeepersView = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)
    await waitFor(() => {
      expect(emptyKeepersView.queryByTestId('board-attention-unreported')).not.toBeNull()
    })
    expect(emptyKeepersView.queryByTestId('board-attention-empty')).toBeNull()
    expect(emptyKeepersView.container.querySelectorAll('button')).toHaveLength(0)
    emptyKeepersView.unmount()

    // 2. Only another keeper present -> unreported (NOT board-attention-empty)
    resourceCache.clearAll()
    bumpSessionEpoch()
    globalThis.fetch = vi.fn(async () => jsonResponse(attentionEnvelope({
      keepers: [{ keeperName: 'other-keeper', waiting: null, failed: null, held: [] }],
      errors: [],
    }))) as typeof fetch
    const otherKeeperView = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)
    await waitFor(() => {
      expect(otherKeeperView.queryByTestId('board-attention-unreported')).not.toBeNull()
    })
    expect(otherKeeperView.queryByTestId('board-attention-empty')).toBeNull()
    expect(otherKeeperView.container.querySelectorAll('button')).toHaveLength(0)
    otherKeeperView.unmount()

    // 3. Disconnected stream shows honest stream-lost stale pill on retained value
    resourceCache.clearAll()
    bumpSessionEpoch()
    globalThis.fetch = vi.fn(async () => jsonResponse(attentionEnvelope({
      keepers: [{ keeperName: 'sangsu', waiting: null, failed: null, held: [] }],
      errors: [],
    }))) as typeof fetch
    const staleView = render(html`
      <${KeeperBoardAttentionCard} keeperName="sangsu" ownership=${{ kind: 'operator' }} />
    `)
    await waitFor(() => {
      expect(staleView.queryByTestId('board-attention-empty')).not.toBeNull()
    })
    act(() => {
      observer.markStreamGap('test_disconnect')
    })
    await waitFor(() => {
      expect(staleView.getByTestId('board-attention-stale').textContent).toContain('연결 끊김 · 마지막 확인')
    })
    expect(staleView.container.querySelectorAll('button')).toHaveLength(0)
  })

  it('mounts inside KeeperWorkSandboxTab and reacts to keeper_sandbox observer frames (not dead infra_sandboxes)', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()

    const listeners: observer.ObserverListener[] = []
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((fn) => {
      listeners.push(fn)
      return () => {
        const idx = listeners.indexOf(fn)
        if (idx >= 0) listeners.splice(idx, 1)
      }
    })

    let sandboxFetches = 0
    let boardAttentionFetches = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const op = graphqlOperation(url, init)
      if (op === 'KeeperBoardAttentionQuery') {
        boardAttentionFetches += 1
        return jsonResponse(attentionEnvelope({
          keepers: [{
            keeperName: 'sangsu',
            waiting: { count: boardAttentionFetches, oldestCreatedAt: Math.floor(Date.now() / 1000) - 30 },
            failed: null,
            held: [],
          }],
          errors: [],
        }))
      }
      if (isKeeperSandboxGqlUrl(url, 'sangsu')) {
        sandboxFetches += 1
        return jsonResponse(keeperSandboxFoundGqlBody({ keeper: 'sangsu', backend: 'microvm' }))
      }
      if (op === 'KeeperLinkedTasksApiQuery') {
        return jsonResponse({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [],
            },
          },
        })
      }
      return jsonResponse({ entries: [], tools: [], rows: [] })
    }) as typeof fetch

    const view = render(html`
      <${KeeperWorkSandboxTab}
        keeperName="sangsu"
        ownership=${{ kind: 'operator' }}
        onNavigate=${vi.fn()}
        onInspect=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('keeper-board-attention-card')).not.toBeNull()
      expect(view.getByTestId('board-attention-waiting').textContent).toContain('1건')
      expect(sandboxFetches).toBe(1)
    })

    // Dead 'infra_sandboxes' topic MUST NOT refresh KeeperSandbox
    act(() => {
      for (const listener of listeners) {
        listener(observer.observerFrame('message', JSON.stringify({ kind: 'notice', topic: 'infra_sandboxes' })))
      }
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 20))
    })
    expect(sandboxFetches).toBe(1)

    // Real 'keeper_sandbox' ATD topic refreshes KeeperSandbox
    act(() => {
      for (const listener of listeners) {
        listener(observer.observerFrame('message', JSON.stringify({ kind: 'notice', topic: 'keeper_sandbox' })))
      }
    })
    await waitFor(() => {
      expect(sandboxFetches).toBe(2)
    })

    // Board topic invalidation + observer frame refreshes KeeperBoardAttentionCard
    expect(boardAttentionKey('sangsu')).toBe('keepers:board-attention:sangsu')
    act(() => {
      resourceCache.invalidateTopic('board')
      for (const listener of listeners) {
        listener(observer.observerFrame('message', JSON.stringify({ kind: 'notice', topic: 'board' })))
      }
    })
    await waitFor(() => {
      expect(boardAttentionFetches).toBe(2)
      expect(view.getByTestId('board-attention-waiting').textContent).toContain('2건')
    })
  })
})
