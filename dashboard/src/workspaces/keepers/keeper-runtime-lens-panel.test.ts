// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import {
  authSession,
  bumpSessionEpoch,
  currentSessionEpoch,
  resetAuthStateForTests,
} from '../../core/auth'
import {
  keeperRosterSources, markStreamGap, rereadMountedViews, resetObserverStateForTests,
} from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { ok } from '../../lib/result'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import type {
  EventBusSummary,
  LinkedArtifacts,
  RuntimeLens,
  SourceOutcomes,
} from '../../api/keeper-runtime-trace'
import {
  KeeperAutonomyRecoveryStrip,
  KeeperRuntimeLensPanel,
} from './keeper-runtime-lens-panel'
import { KeeperRuntimeTrace } from './keeper-runtime-trace'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import type { KeeperListing } from './keeper-roster-read'
import { makeRosterKeeper } from './keeper-screens.test-fixture'

function makeRuntimeLens(overrides: Partial<RuntimeLens> = {}): RuntimeLens {
  return {
    turnClock: {
      traceId: 'tr-1',
      keeperTurnId: 4,
      maxAgentCoreTurnCount: 2,
      terminalEventPresent: true,
      terminalEvent: 'turn_finished',
    },
    axes: {
      lifecycle: {
        turnStartedCount: 1,
        phaseGateDecidedCount: 1,
        preDispatchBlockedCount: 0,
        receiptAppendedCount: 1,
        turnFinishedCount: 1,
        terminalStatus: 'finished',
      },
      providerLane: {
        resolved: true,
        status: 'ok',
        resolvedLane: 'anthropic/claude',
      },
      configDrift: {
        present: true,
        status: 'ok',
        error: null,
        hasLiveOverride: false,
        runtimeOverride: false,
        overrideFields: [],
        defaultRuntimeId: null,
        liveRuntimeId: null,
      },
      context: {
        contextInjectedCount: 1,
        eventBusCorrelatedCount: 1,
        checkpointLoadedCount: 1,
        checkpointSavedCount: 1,
      },
    },
    swimlanes: {
      keeper: {
        lane: 'keeper',
        label: 'Keeper',
        eventCount: 2,
        terminalStatus: 'finished',
        completeness: 'complete',
        gapCodes: [],
        gapBadge: null,
        events: [{ event: 'turn_started', count: 1 }, { event: 'turn_finished', count: 1 }],
        dagEdges: [],
      },
      masc_policy_runtime: {
        lane: 'masc_policy_runtime',
        label: 'MASC Runtime',
        eventCount: 1,
        terminalStatus: 'resolved',
        completeness: 'complete',
        gapCodes: [],
        gapBadge: null,
        events: [{ event: 'runtime_routed', count: 1 }],
        dagEdges: [],
      },
      agent_core_agent: {
        lane: 'agent_core_agent',
        label: 'AGENT_CORE',
        eventCount: 1,
        terminalStatus: 'checkpoint_saved',
        completeness: 'complete',
        gapCodes: [],
        gapBadge: null,
        events: [{ event: 'checkpoint_saved', count: 1 }],
        dagEdges: [],
      },
      tool_runtime: {
        lane: 'tool_runtime',
        label: 'Tool Runtime',
        eventCount: 1,
        terminalStatus: 'settled',
        completeness: 'complete',
        gapCodes: [],
        gapBadge: null,
        events: [{ event: 'tool_call_recorded', count: 1 }],
        dagEdges: [],
      },
      memory_context: {
        lane: 'memory_context',
        label: 'Memory/Context/Checkpoint',
        eventCount: 1,
        terminalStatus: 'context',
        completeness: 'incomplete',
        gapCodes: ['context_digest_missing'],
        gapBadge: 'context_digest_missing',
        events: [{ event: 'context_injected', count: 1 }],
        dagEdges: [],
      },
    },
    toolCoverage: {
      scope: 'selected_turn',
      keeperTurnId: 4,
      truncated: false,
      unattributed: 0,
      directCalls: 1,
      duplicateExecution: false,
      ledgerFrom: 1735600000,
    },
    clockEdges: [
      {
        edgeId: 'e-start',
        lane: 'keeper',
        event: 'turn_started',
        status: 'ok',
        observedAt: '2026-12-31T00:00:00.000Z',
        sourceClock: 'keeper_runtime_manifest',
        startedAt: '2026-12-31T00:00:00.000Z',
        finishedAt: null,
        toolBatchId: null,
        executionId: null,
        batchIndex: null,
        batchSize: null,
        plannedIndex: null,
        directCall: false,
        checkpointId: null,
        eventBusCorrelationId: null,
        causalityVerified: true,
        causalityDriven: false,
      },
      {
        edgeId: 'e-tool',
        lane: 'tool_runtime',
        event: 'tool_call_recorded',
        status: 'succeeded',
        observedAt: '2026-12-31T00:00:00.500Z',
        sourceClock: 'wall',
        startedAt: null,
        finishedAt: null,
        toolBatchId: 'batch-1',
        executionId: 'exec-1',
        batchIndex: 0,
        batchSize: 1,
        plannedIndex: 0,
        directCall: false,
        checkpointId: null,
        eventBusCorrelationId: null,
        causalityVerified: false,
        causalityDriven: false,
      },
      {
        edgeId: 'e-finish',
        lane: 'keeper',
        event: 'turn_finished',
        status: 'ok',
        observedAt: '2026-12-31T00:00:01.200Z',
        sourceClock: 'keeper_runtime_manifest',
        startedAt: null,
        finishedAt: '2026-12-31T00:00:01.200Z',
        toolBatchId: null,
        executionId: null,
        batchIndex: null,
        batchSize: null,
        plannedIndex: null,
        directCall: false,
        checkpointId: null,
        eventBusCorrelationId: null,
        causalityVerified: true,
        causalityDriven: false,
      },
    ],
    clockGroups: [],
    gaps: [
      {
        code: { kind: 'known', code: 'context_digest_missing' },
        severity: 'warn',
        lane: 'memory_context',
        detail: 'context_injected row lacks context_digest',
      },
    ],
    ...overrides,
  }
}

const LINKED_ARTIFACTS: LinkedArtifacts = {
  receipts: [
    {
      kind: 'execution_receipt',
      path: '/var/masc/receipt-4.json',
      present: true,
      fileStat: { sizeBytes: 2048, mtime: 1735600001 },
    },
  ],
  checkpoints: [
    {
      kind: 'agent_core_checkpoint',
      path: '/var/masc/checkpoint-4.json',
      present: true,
      fileStat: { sizeBytes: 4096, mtime: 1735600002 },
    },
  ],
  toolCallLogs: [
    {
      kind: 'tool_call_log',
      path: '/var/masc/tool-calls.jsonl',
      present: false,
      fileStat: null,
    },
  ],
}

const OBSERVED_OUTCOMES: SourceOutcomes = {
  state: 'observed',
  schema: 'masc.keeper.turn-source-outcomes/v1',
  observedAt: 1735600005,
  coverage: {
    state: 'read',
    rowsInspected: 5,
    invalidJsonRows: 0,
    invalidLedgerRows: 0,
    storageError: false,
  },
  sources: [
    {
      stimulusId: 'stim-board-1',
      sourceSnapshotRef: 'b'.repeat(64),
      admittedRevision: '19',
      receipts: [
        {
          transitionId: 'tx-1',
          eventId: 'ev-1',
          appliedAt: 1735600004,
          kind: { kind: 'known', code: 'ack_turn_completed' },
        },
      ],
    },
  ],
}

const EVENT_BUS: EventBusSummary = {
  correlatedCount: 2,
  correlationIds: ['corr-abc'],
  runIds: ['run-xyz'],
}

const TRACE_WIRE = {
  keeper: 'sangsu',
  trace_id: 'tr-1',
  turn_id: 4,
  health: 'ok',
  manifest_total_rows_exact: true,
  stale_reason: null,
  older_cursor: null,
  manifest_rows: [
    { keeper_name: 'sangsu', trace_id: 'tr-1', keeper_turn_id: 4, ts: '2026-12-31T00:00:00.000Z', event: 'turn_started', status: 'ok' },
  ],
  runtime_lens: {
    turn_clock: { trace_id: 'tr-1', keeper_turn_id: 4, max_agent_core_turn_count: 1, terminal_event_present: true, terminal_event: 'turn_finished' },
    axes: {
      lifecycle: { turn_started_count: 1, phase_gate_decided_count: 1, pre_dispatch_blocked_count: 0, receipt_appended_count: 1, turn_finished_count: 1, terminal_status: 'finished' },
      provider_lane: { resolved: true, status: 'ok', resolved_lane: 'local' },
      config_drift: { present: true, status: 'ok', error: null, has_live_override: false, runtime_override: false, override_fields: [], default_runtime_id: null, live_runtime_id: null },
      context: { context_injected_count: 1, event_bus_correlated_count: 0, checkpoint_loaded_count: 0, checkpoint_saved_count: 0 },
    },
    swimlanes: {
      keeper: { lane: 'keeper', label: 'Keeper', event_count: 1, terminal_status: 'finished', completeness: 'complete', gap_codes: [], gap_badge: null, events: [], dag_edges: [] },
      masc_policy_runtime: { lane: 'masc_policy_runtime', label: 'MASC Runtime', event_count: 0, terminal_status: 'empty', completeness: 'not_observed', gap_codes: [], gap_badge: null, events: [], dag_edges: [] },
      agent_core_agent: { lane: 'agent_core_agent', label: 'AGENT_CORE', event_count: 0, terminal_status: 'empty', completeness: 'not_applicable', gap_codes: [], gap_badge: null, events: [], dag_edges: [] },
      tool_runtime: { lane: 'tool_runtime', label: 'Tool Runtime', event_count: 0, terminal_status: 'not_observed', completeness: 'not_observed', gap_codes: [], gap_badge: null, events: [], dag_edges: [] },
      memory_context: { lane: 'memory_context', label: 'Memory/Context/Checkpoint', event_count: 0, terminal_status: 'empty', completeness: 'incomplete', gap_codes: [], gap_badge: null, events: [], dag_edges: [] },
    },
    tool_coverage: null,
    clock_edges: [],
    clock_groups: [],
    gaps: [],
  },
}

beforeEach(() => {
  resetObserverStateForTests()
  resetAuthStateForTests()
  resourceCache.clearAll()
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resetObserverStateForTests()
  resetAuthStateForTests()
})

describe('KeeperRuntimeLensPanel', () => {
  it('renders all 5 swimlanes, proportional timeline span, typed gaps, linked artifacts, source outcomes, and event bus', () => {
    const onInspect = vi.fn()
    const onSelectTab = vi.fn()
    const view = render(html`
      <${KeeperRuntimeLensPanel}
        keeper="sangsu"
        turn=${4}
        rowsRead=${2}
        rowsExact=${true}
        health=${{ kind: 'known', code: 'ok' }}
        staleReason=${null}
        runtimeLens=${makeRuntimeLens()}
        linkedArtifacts=${LINKED_ARTIFACTS}
        sourceOutcomes=${OBSERVED_OUTCOMES}
        eventBus=${EVENT_BUS}
        onInspect=${onInspect}
        onSelectTab=${onSelectTab}
      />
    `)

    expect(view.getByTestId('runtime-lens-lane-keeper')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-lane-masc_policy_runtime')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-lane-agent_core_agent')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-lane-tool_runtime')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-lane-memory_context')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-clock-span').textContent).toContain('1.20s')

    const gapCards = view.getAllByTestId('runtime-lens-gap-card')
    expect(gapCards).toHaveLength(1)
    expect(gapCards[0]?.textContent).toContain('컨텍스트 다이제스트 누락')
    expect(gapCards[0]?.textContent).toContain('context_digest_missing')
    expect(gapCards[0]?.textContent).toContain('context_injected row lacks context_digest')

    // Linked artifacts: receipt inspects, checkpoint switches tab, missing log is disabled warn badge
    const artifacts = view.getByTestId('runtime-lens-artifacts')
    expect(artifacts.textContent).toContain('2.0 KB')
    expect(artifacts.textContent).toContain('4.0 KB')
    fireEvent.click(within(artifacts).getByRole('button', { name: '상세 보기' }))
    expect(onInspect).toHaveBeenCalledWith(expect.objectContaining({
      kind: 'execution_receipt',
      itemId: '/var/masc/receipt-4.json',
    }))
    fireEvent.click(within(artifacts).getByRole('button', { name: '컨텍스트 탭' }))
    expect(onSelectTab).toHaveBeenCalledWith('context')
    const missingBtn = within(artifacts).getByRole('button', { name: '파일 없음' }) as HTMLButtonElement
    expect(missingBtn.disabled).toBe(true)

    // Source outcomes & Event Bus
    const outcomes = view.getByTestId('runtime-lens-source-outcomes')
    expect(outcomes.textContent).toContain('전체 확인')
    expect(outcomes.textContent).toContain('stim-board-1')
    expect(outcomes.textContent).toContain('턴 완료 확인')

    const bus = view.getByTestId('runtime-lens-event-bus')
    expect(bus.textContent).toContain('corr:corr-abc')
    expect(bus.textContent).toContain('run:run-xyz')
  })

  it('does not call a partial turn clean and gives the reason when source_outcomes is unavailable', () => {
    const view = render(html`
      <${KeeperRuntimeLensPanel}
        keeper="sangsu"
        turn=${4}
        rowsRead=${2}
        rowsExact=${true}
        health=${{ kind: 'known', code: 'partial' }}
        staleReason=${{ kind: 'known', code: 'no_matching_receipt_rows' }}
        runtimeLens=${makeRuntimeLens({ gaps: [] })}
        linkedArtifacts=${null}
        sourceOutcomes=${{
          state: 'unavailable',
          schema: 'masc.keeper.turn-source-outcomes/v1',
          observedAt: 1735600005,
          reason: { kind: 'known', code: 'intake_not_recorded' },
        }}
        eventBus=${null}
      />
    `)

    expect(view.queryByTestId('runtime-lens-gaps-clean')).toBeNull()
    expect(view.getByTestId('runtime-lens-gaps-unconfirmed').textContent).toContain('확인하지 못함')
    expect(view.getByTestId('runtime-lens-source-outcomes').textContent).toContain('입력 소스 미기록')
    expect(view.getByTestId('runtime-lens-source-outcomes').textContent).toContain('intake_not_recorded')
  })

  it('mounts inside KeeperRuntimeTrace without requiring optional onInspect/onSelectTab callbacks', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify(TRACE_WIRE), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    })))

    const view = render(html`<${KeeperRuntimeTrace} keeper="sangsu" trace="tr-1" turn=${4} epoch=${currentSessionEpoch()} />`)
    expect(await view.findByTestId('runtime-lens-panel')).toBeTruthy()
    expect(view.getByTestId('runtime-lens-gaps-clean').textContent).toBe('누락된 실행 단계 없음')
    expect(view.getByText(/turn_started/)).toBeTruthy()
  })

  it.each([
    ['the manifest could not be read', { health: 'partial', stale_reason: 'manifest_read_failed', manifest_total_rows_exact: false, manifest_rows: [] }, '확인하지 못함'],
    ['the turn has no rows', { health: 'empty', stale_reason: 'no_manifest_rows', manifest_rows: [] }, '확인하지 못함'],
    ['an older page has no rows of the turn', { health: 'partial', stale_reason: 'manifest_scan_incomplete', manifest_total_rows_exact: false, older_cursor: 'older', manifest_rows: [] }, '확인하지 못함'],
    ['only part of the turn was read', { manifest_total_rows_exact: false, older_cursor: 'older' }, '이 구간만 확인함'],
  ])('does not report zero gaps as clean when %s', async (_case, overrides, text) => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ ...TRACE_WIRE, ...overrides }), {
      status: 200, headers: { 'Content-Type': 'application/json' },
    })))
    const view = render(html`<${KeeperRuntimeTrace} keeper="sangsu" trace="tr-1" turn=${4} epoch=${currentSessionEpoch()} />`)
    expect((await view.findByTestId('runtime-lens-gaps-unconfirmed')).textContent).toContain(text)
    expect(view.queryByTestId('runtime-lens-gaps-clean')).toBeNull()
  })

  it('keeps each page\'s own bars and gap basis when edge ids repeat across pages', async () => {
    const edge = (id: string, status: string, second: number) => ({
      edge_id: id, lane: 'masc_policy_runtime', event: `runtime_${status}`, status,
      observed_at: `2026-12-31T00:00:0${second}.000Z`, source_clock: 'keeper_runtime_manifest',
      started_at: null, finished_at: null, tool_batch_id: null, execution_id: null, batch_index: null,
      batch_size: null, planned_index: null, direct_call: false, checkpoint_id: null,
      event_bus_correlation_id: null, causality_verified: false, causality_driven: false,
    })
    const pageOf = (older: string | null, edges: unknown[], gaps: unknown[]) => ({
      ...TRACE_WIRE, manifest_total_rows_exact: false, older_cursor: older,
      runtime_lens: { ...TRACE_WIRE.runtime_lens, clock_edges: edges, gaps },
    })
    const repeated = 'tr-1:keeper-4:runtime_failed'
    const latest = pageOf('older', [edge('a1', 'completed', 5), edge('a2', 'completed', 6)], [])
    const earlier = pageOf(null,
      [edge('b0', 'routed', 0), edge(repeated, 'failed', 1), edge(repeated, 'failed', 2), edge(repeated, 'failed', 3)],
      [{ code: 'missing_turn_finished', severity: 'warn', lane: 'keeper', detail: null }])
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => new Response(
      JSON.stringify(new URL(String(input), 'http://fixture.invalid').searchParams.has('cursor') ? earlier : latest),
      { status: 200, headers: { 'Content-Type': 'application/json' } },
    )))
    const view = render(html`<${KeeperRuntimeTrace} keeper="sangsu" trace="tr-1" turn=${4} epoch=${currentSessionEpoch()} />`)
    const tones = () => [...view.getByTestId('runtime-lens-lane-masc_policy_runtime').querySelectorAll('.krl-track-bar')]
      .map(bar => bar.getAttribute('data-tone'))
    await view.findByTestId('runtime-lens-panel')
    expect(tones()).toEqual(['ok', 'ok'])

    fireEvent.click(view.getByRole('button', { name: '이전 기록' }))
    expect((await view.findByTestId('runtime-lens-gaps-basis')).textContent).toContain('일부만 읽었습니다')
    expect(tones()).toEqual(['info', 'bad', 'bad', 'bad'])

    fireEvent.click(view.getByRole('button', { name: '다음 기록' }))
    expect(tones()).toEqual(['ok', 'ok'])
  })
})

describe('KeeperAutonomyRecoveryStrip (read-only & RBAC)', () => {
  it('renders real roster recovery fields + read-only board attention badges with zero mutation buttons', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
    bumpSessionEpoch()

    const row = makeRosterKeeper({
      name: 'sangsu',
      activation_mode: 'autonomous',
      phase: 'running',
      paused: false,
      attention: { state: 'retrying' },
      runtime_id: 'anthropic-primary',
      runtime_path_rest: {
        status: 'resting',
        runtime_id: 'anthropic-primary',
        release_at: '2026-12-31T01:00:00Z',
        release_basis: 'rate_limit',
      },
      receipt_disposition: { kind: 'fail_open_next_runtime', reason: 'rate limited' },
      runtime_lane_failures: [
        {
          runtime_id: 'anthropic-primary',
          summary: '429 Too Many Requests',
          fault_kind: 'rate_limit',
          attempt: 1,
          dispatch: 'fallback',
          failure_kind: 'rate_limit',
          failure_detail: 'quota window',
          provider: 'anthropic',
          network_kind: null,
        },
      ],
      next_action: '다음 슬롯으로 자동 전환 대기',
      waiting_summary: {
        state: 'waiting',
        count: 1,
        primary_reason: '보드 판단 후보 대기',
        due_at: null,
        heads: [],
      },
    })
    const listing: KeeperListing = {
      rows: [row],
      observerInstance: 'obs-1',
      hasCandleProjection: false,
      readOrder: 1,
    }
    await resourceCache.fetch<KeeperListing>(
      keeperRosterSources.listing,
      async () => ok(listing),
      { ttlMs: 60_000, reason: 'manual' },
    )

    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      data: {
        keeperBoardAttention: {
          keepers: [
            {
              keeperName: 'sangsu',
              waiting: { count: 3, oldestCreatedAt: 1735600000 },
              failed: { count: 1, latestFailedAt: 1735600010 },
              held: [
                { reason: 'EXACT_EXECUTION_QUARANTINED', count: 2, latestBlockedAt: 1735600020 },
              ],
            },
          ],
          errors: [
            { __typename: 'KeeperBoardAttentionRowsUnreadable', keeperName: 'sangsu', ledger: 'PARTITION', rows: 4 },
          ],
        },
      },
    }), { status: 200, headers: { 'Content-Type': 'application/json' } })))

    const view = render(html`<${KeeperAutonomyRecoveryStrip} keeperName="sangsu" canReadTurns=${true} />`)
    const strip = view.getByTestId('keeper-autonomy-recovery-strip')
    const rosterPills = view.getByTestId('autonomy-roster-pills')

    expect(rosterPills.textContent).toContain('자율 실행')
    expect(rosterPills.textContent).toContain('running')
    expect(rosterPills.textContent).toContain('재시도 중')
    expect(rosterPills.textContent).toContain('anthropic-primary')
    expect(rosterPills.textContent).toContain('경로 휴식')
    expect(rosterPills.textContent).toContain('다음 런타임 전환')
    expect(rosterPills.textContent).toContain('레인 실패 1건')
    expect(rosterPills.textContent).toContain('대기 1건 (waiting)')
    expect(view.getByTestId('autonomy-latest-failover').textContent).toContain('429 Too Many Requests')
    expect(strip.textContent).toContain('다음 슬롯으로 자동 전환 대기')

    expect(await view.findByTestId('board-attention-waiting')).toBeTruthy()
    expect(view.getByTestId('board-attention-waiting').textContent).toContain('보드 대기 3건')
    expect(view.getByTestId('board-attention-failed').textContent).toContain('판단 실패 1건')
    expect(view.getByTestId('board-attention-held').textContent).toContain('정확 실행 격리됨')
    expect(view.getByTestId('board-attention-error').textContent).toContain('파티션 원장 해독 불가 4행')

    // Strictly read-only per constitution <keeper_attention>: zero retry/re-enqueue buttons!
    expect(within(strip).queryAllByRole('button')).toHaveLength(0)
  })

  it('requires an explicit observation of this Keeper and withdraws clear on a lost stream', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    bumpSessionEpoch()
    const other = { keeperName: 'other', waiting: null, failed: null, held: [] }
    const mine = { ...other, keeperName: 'sangsu' }
    const errors = [{ __typename: 'KeeperBoardAttentionLedgerUnavailable', keeperName: 'other', ledger: 'CANDIDATE' }]
    let keepers = [other]
    const fetchSpy = vi.fn(async () => new Response(JSON.stringify({
      data: { keeperBoardAttention: { keepers, errors } },
    }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
    vi.stubGlobal('fetch', fetchSpy)
    const view = render(html`<${KeeperAutonomyRecoveryStrip} keeperName="sangsu" canReadTurns=${true} />`)
    expect(await view.findByTestId('board-attention-unconfirmed')).toBeTruthy()
    expect(view.queryByTestId('board-attention-error')).toBeNull()
    expect(view.queryByTestId('board-attention-clear')).toBeNull()

    keepers = [mine, other]
    act(() => rereadMountedViews())
    expect(await view.findByTestId('board-attention-clear')).toBeTruthy()
    expect(view.queryByTestId('board-attention-error')).toBeNull()
    act(() => markStreamGap('test_disconnect'))
    expect(await view.findByTestId('board-attention-stale')).toBeTruthy()
    expect(view.getByTestId('board-attention-unconfirmed')).toBeTruthy()
    expect(view.queryByTestId('board-attention-clear')).toBeNull()

    view.unmount()
    fetchSpy.mockClear()
    act(() => rereadMountedViews())
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('shows honest non-blocking badge "보드 주의 미확인" when board attention fetch fails', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    bumpSessionEpoch()
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: 'not found' }), {
      status: 404,
      headers: { 'Content-Type': 'application/json' },
    })))

    const view = render(html`<${KeeperAutonomyRecoveryStrip} keeperName="sangsu" canReadTurns=${true} />`)
    const badge = await view.findByTestId('board-attention-unconfirmed')
    expect(badge.textContent).toBe('보드 주의 미확인')
  })

  it('enforces 0 speculative fetches for probing, signed_out, player, and non-owner person keeper', async () => {
    const fetchSpy = vi.fn(async () => new Response('{}', { status: 200 }))
    vi.stubGlobal('fetch', fetchSpy)

    const unauthorizedCases = [
      { session: { kind: 'probing' as const }, ownership: { kind: 'operator' as const } },
      { session: makeSignedOutSession(), ownership: { kind: 'operator' as const } },
      { session: makePlayerSession(), ownership: { kind: 'operator' as const } },
      {
        session: makeSignedInSession({ accountId: 'acc-other', role: 'worker' }),
        ownership: { kind: 'person' as const, ownerAccountId: 'acc-owner' },
      },
    ]

    for (const { session, ownership } of unauthorizedCases) {
      fetchSpy.mockClear()
      authSession.value = session
      bumpSessionEpoch()
      const view = render(html`
        <${KeeperDebugCompanion}
          keeperName="sangsu"
          ownership=${ownership}
          onClose=${vi.fn()}
          onInspect=${vi.fn()}
        />
      `)
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 20))
      })
      expect(fetchSpy).not.toHaveBeenCalled()
      view.unmount()
    }
  })
})
