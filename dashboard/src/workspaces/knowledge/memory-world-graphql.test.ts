// @vitest-environment jsdom
import { graphqlOperation } from '../../test-support/graphql-request'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { html } from '../../lib/html'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { MemoryTab } from './memory-tab'

vi.mock('pele/lazy', () => ({
  renderAsync: vi.fn(async () => ({
    svg: '<svg xmlns="http://www.w3.org/2000/svg"><text>world</text></svg>',
    type: 'flowchart',
  })),
}))

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const EMPTY_DIFF = {
  schema_version: 1,
  instance_id: 'inst-1',
  generated_at_unix: 1_796_200_000,
  data: {
    scope: { kind: 'world' },
    range: { window: '24h', from_rev: 1, to_rev: 42, from_unix: null, to_unix: null },
    counts: { total_claims_now: 2, added: 0, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
    revisions: [],
    added: [],
    updated: [],
    retracted: [],
  },
}

describe('MemoryTab via Query.worldMemory (Relay GraphQL)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests()
    resetRouterForTests('/knowledge/memory')
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('loads Query.worldMemory with indexCount, digest counts, claim facets/revision/proposals, edge createdSeq, writers, and WorldMemoryLogAvailable', async () => {
    const requested: string[] = []
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      requested.push(String(input))
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'MemoryTabWorldMemoryQuery') {
        return jsonResponse({
          data: {
            worldMemory: {
              state: 'AVAILABLE',
              indexCount: 7,
              digest: {
                sha256: 'abcdef1234567890',
                text: 'World digest summary.',
                factCount: 2,
                digestRevision: 15,
                canonicalCount: 1,
                wikiCount: 3,
                artifactCount: 2,
                resourceCount: 1,
              },
              claims: [
                {
                  claimId: 'wf-1',
                  claim: 'GraphQL world memory claim',
                  stage: 'CANONICAL',
                  supportingKeepers: ['atlas', 'beta'],
                  supportCount: 2,
                  category: 'constraint',
                  scope: 'workspace',
                  facets: ['graphql', 'relay'],
                  revision: 5,
                  proposals: [
                    { keeperId: 'atlas', sourceFactIds: ['kf-1'] },
                    { keeperId: 'beta', sourceFactIds: ['kf-2', 'kf-3'] },
                  ],
                },
                {
                  claimId: 'wf-2',
                  claim: 'Single-keeper consolidated claim',
                  stage: 'CONSOLIDATED',
                  supportingKeepers: ['atlas'],
                  supportCount: 1,
                  category: 'fact',
                  scope: 'workspace',
                  facets: ['ops'],
                  revision: 2,
                  proposals: [{ keeperId: 'atlas', sourceFactIds: ['kf-9'] }],
                },
              ],
              edges: [
                {
                  fromFactId: 'wf-2',
                  toFactId: 'wf-1',
                  kind: 'REFINES',
                  reason: 'Adds operational detail',
                  createdSeq: 41,
                },
                // Self-loop should be ignored, matching REST decoder semantics
                {
                  fromFactId: 'wf-1',
                  toFactId: 'wf-1',
                  kind: 'REFINES',
                  reason: 'ignored self loop',
                  createdSeq: 42,
                },
              ],
              conflicts: [
                {
                  fromFactId: 'wf-1',
                  toFactId: 'wf-2',
                  reason: 'Scope disagreement',
                  members: [
                    {
                      claimId: 'wf-1',
                      claim: 'GraphQL world memory claim',
                      stage: 'CANONICAL',
                      supportingKeepers: ['atlas', 'beta'],
                      category: 'constraint',
                    },
                    {
                      claimId: 'wf-2',
                      claim: 'A competing claim',
                      stage: 'WORKING',
                      supportingKeepers: [],
                      category: 'constraint',
                    },
                  ],
                },
              ],
              writers: {
                errorCount: 1,
                warnCount: 2,
                keepers: [
                  {
                    keeper: 'atlas',
                    state: 'STOPPED',
                    stopReason: 'log_diverged',
                    availableActs: ['RESUME', 'ADOPT'],
                    snapshotFile: { kind: 'PRESENT', sha: '1122334455667788', bytes: 4096 },
                  },
                  {
                    keeper: 'beta',
                    state: 'IDLE',
                    stopReason: null,
                    availableActs: [],
                    snapshotFile: { kind: 'ABSENT', sha: null, bytes: null },
                  },
                ],
              },
              log: {
                __typename: 'WorldMemoryLogAvailable',
                lastCommittedSeq: 42,
              },
            },
          },
        })
      }
      if (url.pathname === '/api/v1/memory/diff') {
        return jsonResponse(EMPTY_DIFF)
      }
      return jsonResponse({}, 404)
    }))

    const view = render(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const diveBtn = await view.findByRole('button', { name: '관계와 상세' })
    fireEvent.click(diveBtn)

    await vi.waitFor(() => {
      expect(view.container.textContent).toContain('GraphQL world memory claim')
    })

    // Verify GraphQL read happened (and zero REST /api/v1/memory/world calls)
    expect(requested.some((u) => u.includes('/api/v1/memory/world'))).toBe(false)
    expect(requested.some((u) => graphqlOperation(u) === 'MemoryTabWorldMemoryQuery')).toBe(true)

    fireEvent.click(await view.findByRole('tab', { name: '충돌' }))
    const comparison = await view.findByRole('region', { name: 'Side-by-Side Active Conflicts Inspector' })
    expect(comparison.querySelectorAll('article')).toHaveLength(2)
    expect(comparison.textContent).toContain('A competing claim')
    expect(comparison.textContent).not.toContain('해결됨')

    // Verify cached bundle preserves all MVCC, provenance, edge, conflict, log, and writer details
    const cached = resourceCache.observe<{
      readonly world: {
        readonly observedRev?: number
        readonly activeConflicts: readonly { readonly competingClaims: readonly {
          readonly claimId: string
          readonly supportingKeepers: readonly string[]
        }[] }[]
        readonly worldMvcc: {
          readonly digestRevision: number | null
          readonly indexCount: number
          readonly canonicalCount: number
          readonly wikiCount: number
          readonly artifactCount: number
          readonly resourceCount: number
        } | null
        readonly claims: readonly {
          readonly claimId: string
          readonly facets: readonly string[]
          readonly revision: number | null
          readonly provenance?: unknown
        }[]
        readonly writers: readonly {
          readonly keeper: string
          readonly state: string
          readonly stopReason: string | null
          readonly availableActs: readonly string[]
          readonly snapshotSha: string | null
          readonly snapshotBytes: number | null
          readonly snapshotFault: string | null
        }[]
      }
      readonly edges: readonly { readonly fromFactId: string; readonly toFactId: string; readonly createdSeq: number | null }[]
    }>('kn:memory:world').value
    expect(cached.kind).toBe('value')
    if (cached.kind !== 'value') return
    expect(cached.data.world.observedRev).toBe(42)
    expect(cached.data.world.activeConflicts[0]?.competingClaims).toMatchObject([
      { claimId: 'wf-1', supportingKeepers: ['atlas', 'beta'] },
      { claimId: 'wf-2', supportingKeepers: [] },
    ])
    expect(cached.data.world.worldMvcc).toMatchObject({
      digestRevision: 15,
      indexCount: 7,
      canonicalCount: 1,
      wikiCount: 3,
      artifactCount: 2,
      resourceCount: 1,
    })
    expect(cached.data.world.claims[0]).toMatchObject({
      claimId: 'wf-1',
      facets: ['graphql', 'relay'],
      revision: 5,
      provenance: {
        kind: 'proposed_by_keepers',
        proposals: [
          { keeperId: 'atlas', sourceFactIds: ['kf-1'] },
          { keeperId: 'beta', sourceFactIds: ['kf-2', 'kf-3'] },
        ],
      },
    })
    expect(cached.data.world.claims[1]).toMatchObject({
      claimId: 'wf-2',
      provenance: { kind: 'proposed_by', keeperId: 'atlas', sourceFactIds: ['kf-9'] },
    })
    expect(cached.data.edges).toEqual([
      expect.objectContaining({ fromFactId: 'wf-2', toFactId: 'wf-1', createdSeq: 41 }),
    ])
    expect(cached.data.world.writers).toEqual([
      {
        keeper: 'atlas',
        state: 'stopped',
        stopReason: 'log_diverged',
        availableActs: ['resume', 'adopt'],
        snapshotSha: '1122334455667788',
        snapshotBytes: 4096,
        snapshotFault: null,
      },
      {
        keeper: 'beta',
        state: 'idle',
        stopReason: null,
        availableActs: [],
        snapshotSha: null,
        snapshotBytes: null,
        snapshotFault: 'absent',
      },
    ])
  })

  it.each([true, false])('reads Curator conflicts on demand after the first World read fails (history available=%s)', async historyAvailable => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const entry = { id: 'conflict-1', text: 'The opening times differ.' }
    const readLedger = vi.fn(() => jsonResponse({
      data: { workspaceMemoryLedger: { status: 'AVAILABLE', conflicts: [entry] } },
    }))
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      const operation = graphqlOperation(input, init)
      if (operation === 'MemoryTabWorldMemoryQuery') {
        return jsonResponse({ data: null, errors: [{ message: 'world memory db unavailable: locked' }] })
      }
      if (operation === 'CuratorConflictsQuery') return readLedger()
      if (new URL(String(input), window.location.origin).pathname === '/api/v1/memory/diff') {
        return historyAvailable ? jsonResponse(EMPTY_DIFF) : jsonResponse({ error: 'history unavailable' }, 500)
      }
      return jsonResponse({}, 404)
    }))

    const view = render(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => {
      expect(resourceCache.observe('kn:memory:world').value.kind).toBe('failed')
      expect(resourceCache.observe('kn:memory:diff:24h').value.kind).toBe(historyAvailable ? 'value' : 'failed')
    })
    fireEvent.click(view.getByRole('button', { name: '관계와 상세' }))
    fireEvent.click(await view.findByRole('tab', { name: '충돌' }))
    const panel = within(await view.findByRole('tabpanel', { name: '충돌' }))
    expect(readLedger).not.toHaveBeenCalled()
    fireEvent.click(panel.getByRole('button', { name: '분류 읽기' }))
    const card = await panel.findByRole('article')
    expect(readLedger).toHaveBeenCalledTimes(1)
    expect(card.textContent).toContain(entry.id)
    expect(card.textContent).toContain(entry.text)
    expect(panel.getByText('현재 충돌 목록을 확인할 수 없습니다.')).toBeTruthy()
    expect(panel.queryByText('현재 충돌로 연결된 공개 기억이 없습니다.')).toBeNull()
  })

  it('handles MISSING ledger state, WorldMemoryLogUnavailable, and GraphQL errors honestly', async () => {
    let mode: 'missing' | 'log_unavailable' | 'graphql_error' = 'missing'
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'MemoryTabWorldMemoryQuery') {
        if (mode === 'graphql_error') {
          return jsonResponse({ data: null, errors: [{ message: 'world memory db unavailable: locked' }] })
        }
        if (mode === 'log_unavailable') {
          return jsonResponse({
            data: {
              worldMemory: {
                state: 'AVAILABLE',
                indexCount: 0,
                digest: null,
                claims: [],
                edges: [],
                conflicts: [],
                writers: null,
                log: { __typename: 'WorldMemoryLogUnavailable', error: 'log table locked' },
              },
            },
          })
        }
        return jsonResponse({
          data: {
            worldMemory: {
              state: 'MISSING',
              indexCount: 0,
              digest: null,
              claims: [],
              edges: [],
              conflicts: [],
              writers: null,
              log: null,
            },
          },
        })
      }
      if (url.pathname === '/api/v1/memory/diff') {
        return jsonResponse(EMPTY_DIFF)
      }
      return jsonResponse({}, 404)
    }))

    const view = render(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => {
      const obs = resourceCache.observe<{ readonly world: { readonly ledgerState: string; readonly worldMvcc: unknown; readonly writersMode: string } }>('kn:memory:world').value
      expect(obs.kind).toBe('value')
      if (obs.kind === 'value') {
        expect(obs.data.world.ledgerState).toBe('missing')
        expect(obs.data.world.worldMvcc).toBeNull()
        expect(obs.data.world.writersMode).toBe('none_in_process')
      }
    })

    fireEvent.click(await view.findByRole('button', { name: '관계와 상세' }))
    fireEvent.click(await view.findByRole('tab', { name: '충돌' }))
    const missing = await view.findByText('공유 기억 저장소가 없습니다.')
    expect(missing.closest('[role="region"]')?.textContent).not.toContain('0건')

    mode = 'log_unavailable'
    rereadMountedViews()
    await vi.waitFor(() => {
      const obs = resourceCache.observe<{ readonly world: { readonly ledgerState: string; readonly observedRev?: number } }>('kn:memory:world').value
      expect(obs.kind).toBe('value')
      if (obs.kind === 'value') {
        expect(obs.data.world.ledgerState).toBe('available')
        expect(obs.data.world.observedRev).toBeUndefined()
      }
    })

    await view.findByText('현재 충돌로 연결된 공개 기억이 없습니다.')
    mode = 'graphql_error'
    rereadMountedViews()
    await vi.waitFor(() => {
      expect(view.container.textContent).toContain('world memory db unavailable: locked')
      expect(view.queryByText('현재 충돌로 연결된 공개 기억이 없습니다.')).toBeNull()
    })
  })
})
