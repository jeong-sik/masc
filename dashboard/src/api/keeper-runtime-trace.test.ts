import { describe, expect, it } from 'vitest'
import {
  decodeKeeperTraceResponse,
  RUNTIME_LENS_GAP_CODES,
  RUNTIME_LENS_LANES,
  type TraceTurn,
} from './keeper-runtime-trace'
import {
  boardAttentionEntryFor,
  boardAttentionKey,
  decodeKeeperBoardAttention,
} from './keeper-board-attention'
import type { KeeperBoardAttentionQuery } from '../__generated__/KeeperBoardAttentionQuery.graphql'

const SCOPE: TraceTurn = { keeper: 'sangsu', trace: 'tr-100', turn: 7 }

function makeFullWirePayload(overrides: Record<string, unknown> = {}) {
  return {
    keeper: SCOPE.keeper,
    trace_id: SCOPE.trace,
    turn_id: SCOPE.turn,
    older_cursor: 'cursor-1',
    health: 'ok',
    stale_reason: null,
    turn_identity: {
      requested_keeper_turn_id: SCOPE.turn,
      manifest_keeper_turn_ids: [SCOPE.turn],
      receipt_turn_counts: [SCOPE.turn],
      max_agent_core_turn_count: 3,
      provider_lane_resolved_count: 1,
      runtime_completed_count: 1,
      runtime_failed_count: 0,
      checkpoint_saved_count: 1,
      event_bus_correlated_count: 1,
      receipt_appended_count: 1,
      turn_finished_count: 1,
    },
    event_bus: {
      event_bus_correlated_count: 2,
      correlation_ids: ['corr-1'],
      run_ids: ['run-1'],
    },
    runtime_lens: {
      turn_clock: {
        trace_id: SCOPE.trace,
        keeper_turn_id: SCOPE.turn,
        max_agent_core_turn_count: 3,
        terminal_event_present: true,
        terminal_event: 'turn_finished',
      },
      axes: {
        lifecycle: {
          turn_started_count: 1,
          phase_gate_decided_count: 1,
          pre_dispatch_blocked_count: 0,
          receipt_appended_count: 1,
          turn_finished_count: 1,
          terminal_status: 'finished',
        },
        provider_lane: {
          resolved: true,
          status: 'ok',
          resolved_lane: 'anthropic/claude-opus',
        },
        config_drift: {
          present: true,
          status: 'ok',
          error: null,
          has_live_override: false,
          runtime_override: false,
          override_fields: [],
          default_runtime_id: null,
          live_runtime_id: null,
        },
        context: {
          context_injected_count: 1,
          event_bus_correlated_count: 1,
          checkpoint_loaded_count: 1,
          checkpoint_saved_count: 1,
        },
      },
      swimlanes: {
        keeper: {
          lane: 'keeper',
          label: 'Keeper',
          event_count: 3,
          terminal_status: 'finished',
          completeness: 'complete',
          gap_codes: [],
          gap_badge: null,
          events: [
            { event: 'turn_started', count: 1 },
            { event: 'receipt_appended', count: 1 },
            { event: 'turn_finished', count: 1 },
          ],
          dag_edges: [{ parent_event_id: 'e-1', event_id: 'e-2' }],
        },
        masc_policy_runtime: {
          lane: 'masc_policy_runtime',
          label: 'MASC Runtime',
          event_count: 2,
          terminal_status: 'ok',
          completeness: 'complete',
          gap_codes: [],
          gap_badge: null,
          events: [{ event: 'runtime_routed', count: 1 }, { event: 'provider_lane_resolved', count: 1 }],
          dag_edges: [],
        },
        agent_core_agent: {
          lane: 'agent_core_agent',
          label: 'AGENT_CORE',
          event_count: 2,
          terminal_status: 'checkpoint_saved',
          completeness: 'not_applicable',
          gap_codes: [],
          gap_badge: null,
          events: [{ event: 'checkpoint_loaded', count: 1 }, { event: 'checkpoint_saved', count: 1 }],
          dag_edges: [],
        },
        tool_runtime: {
          lane: 'tool_runtime',
          label: 'Tool Runtime',
          event_count: 2,
          terminal_status: 'settled',
          completeness: 'complete',
          gap_codes: [],
          gap_badge: null,
          events: [{ event: 'tool_call_recorded', count: 2 }],
          dag_edges: [],
        },
        memory_context: {
          lane: 'memory_context',
          label: 'Memory/Context/Checkpoint',
          event_count: 2,
          terminal_status: 'checkpoint_saved',
          completeness: 'mandatory_present',
          gap_codes: ['context_digest_missing'],
          gap_badge: 'context_digest_missing',
          events: [{ event: 'context_injected', count: 1 }, { event: 'event_bus_correlated', count: 1 }],
          dag_edges: [],
        },
      },
      tool_coverage: {
        scope: 'selected_turn',
        keeper_turn_id: SCOPE.turn,
        truncated: false,
        unattributed: 0,
        direct_calls: 1,
        duplicate_execution: false,
        ledger_from: 1735600000.5,
      },
      clock_edges: [
        {
          edge_id: 'e-1',
          lane: 'keeper',
          event: 'turn_started',
          status: 'ok',
          observed_at: '2026-12-31T00:00:00.000Z',
          source_clock: 'keeper_runtime_manifest',
          started_at: '2026-12-31T00:00:00.000Z',
          finished_at: null,
          tool_batch_id: null,
          checkpoint_id: null,
          event_bus_correlation_id: null,
          causality_verified: true,
          causality_driven: false,
        },
        {
          edge_id: 'batch-1:exec-1',
          lane: 'tool_runtime',
          trace_id: SCOPE.trace,
          keeper_turn_id: SCOPE.turn,
          agent_core_turn_count: 1,
          observed_at: '2026-12-31T00:00:00.400Z',
          source_clock: 'wall',
          tool_batch_id: 'batch-1',
          execution_id: 'exec-1',
          batch_index: 0,
          batch_size: 1,
          planned_index: 0,
          event: 'tool_call_recorded',
          status: 'succeeded',
          causality_verified: false,
          causality_driven: false,
        },
        {
          edge_id: 'direct:exec-2',
          lane: 'tool_runtime',
          trace_id: SCOPE.trace,
          keeper_turn_id: SCOPE.turn,
          agent_core_turn_count: null,
          observed_at: '2026-12-31T00:00:00.700Z',
          source_clock: 'wall',
          tool_batch_id: null,
          execution_id: 'exec-2',
          event: 'tool_call_recorded',
          direct_call: true,
          status: 'succeeded',
          causality_verified: false,
          causality_driven: false,
        },
      ],
      clock_groups: [
        {
          group_type: 'turn',
          group_id: 'tr-100:keeper-7',
          edge_count: 1,
          edge_ids: ['e-1'],
          lanes: ['keeper'],
          events: ['turn_started'],
          statuses: ['ok'],
          first_observed_at: '2026-12-31T00:00:00.000Z',
          last_observed_at: '2026-12-31T00:00:00.000Z',
          closed: false,
          terminal_events: [],
          parent_event_ids: [],
          caused_by: [],
          event_bus_event_count: 0,
          event_bus_payload_kinds: [],
        },
        {
          group_type: 'tool_batch',
          group_id: 'batch-1',
          edge_count: 1,
          expected_count: 1,
          edge_ids: ['batch-1:exec-1'],
          execution_ids: ['exec-1'],
          lanes: ['tool_runtime'],
          events: ['tool_call_recorded'],
          statuses: ['succeeded'],
          first_observed_at: '2026-12-31T00:00:00.400Z',
          last_observed_at: '2026-12-31T00:00:00.400Z',
          closed: true,
          terminal_events: ['tool_call_recorded'],
          parent_event_ids: [],
          caused_by: [],
          event_bus_event_count: 0,
          event_bus_payload_kinds: [],
        },
      ],
      gaps: [
        {
          code: 'context_digest_missing',
          severity: 'warn',
          lane: 'memory_context',
          detail: 'context_injected row lacks context_digest',
        },
        {
          code: 'future_server_gap_code',
          severity: 'info',
          lane: 'keeper',
          detail: null,
        },
      ],
    },
    linked_artifacts: {
      receipts: [
        {
          kind: 'execution_receipt',
          path: '/tmp/receipt-7.json',
          present: true,
          file_stat: { size_bytes: 2048, mtime: 1735600001.25 },
        },
      ],
      checkpoints: [
        {
          kind: 'agent_core_checkpoint',
          path: '/tmp/ckpt-7.json',
          present: false,
          file_stat: null,
        },
      ],
      tool_call_logs: [
        {
          kind: 'tool_call_log',
          path: '/tmp/tool-calls.jsonl',
          present: true,
          file_stat: { size_bytes: 8192, mtime: 1735600002.5 },
        },
      ],
    },
    source_outcomes: {
      schema: 'masc.keeper.turn-source-outcomes/v1',
      observed_at: 1735600003.5,
      state: 'observed',
      coverage: {
        state: 'read',
        rows_inspected: 12,
        invalid_json_rows: 0,
        invalid_ledger_rows: 0,
        storage_error: false,
      },
      sources: [
        {
          stimulus_id: 'stim-1',
          source_snapshot_ref: 'a'.repeat(64),
          admitted_revision: '42',
          receipts: [
            {
              transition_id: 'tx-1',
              event_id: 'ev-1',
              applied_at: 1735600002.0,
              kind: 'ack_turn_completed',
            },
            {
              transition_id: 'tx-2',
              event_id: 'ev-2',
              applied_at: 1735600002.5,
              kind: 'future_receipt_kind',
            },
          ],
        },
      ],
    },
    manifest_rows: [
      {
        keeper_name: SCOPE.keeper,
        trace_id: SCOPE.trace,
        keeper_turn_id: SCOPE.turn,
        ts: '2026-12-31T00:00:00.000Z',
        event: 'turn_started',
        status: 'ok',
      },
    ],
    ...overrides,
  }
}

describe('keeper-runtime-trace strict wire decoder', () => {
  it('decodes full canonical OCaml runtime-trace payload including manifest, batch tool, and direct tool edges', () => {
    const decoded = decodeKeeperTraceResponse(makeFullWirePayload(), SCOPE, null)

    expect(decoded.health).toEqual({ kind: 'known', code: 'ok' })
    expect(decoded.staleReason).toBeNull()
    expect(decoded.older).toBe('cursor-1')
    expect(decoded.turnIdentity?.maxAgentCoreTurnCount).toBe(3)
    expect(decoded.eventBus).toEqual({
      correlatedCount: 2,
      correlationIds: ['corr-1'],
      runIds: ['run-1'],
    })

    expect(decoded.runtimeLens).not.toBeNull()
    const lens = decoded.runtimeLens!
    expect(Object.keys(lens.swimlanes)).toEqual([...RUNTIME_LENS_LANES])
    expect(lens.swimlanes.keeper.completeness).toBe('complete')
    expect(lens.swimlanes.agent_core_agent.completeness).toBe('not_applicable')
    expect(lens.swimlanes.memory_context.completeness).toBe('mandatory_present')
    expect(lens.toolCoverage).toEqual({
      scope: 'selected_turn',
      keeperTurnId: 7,
      truncated: false,
      unattributed: 0,
      directCalls: 1,
      duplicateExecution: false,
      ledgerFrom: 1735600000.5,
    })

    expect(lens.clockEdges).toHaveLength(3)
    expect(lens.clockEdges[0]).toMatchObject({
      edgeId: 'e-1',
      lane: 'keeper',
      startedAt: '2026-12-31T00:00:00.000Z',
      finishedAt: null,
      directCall: false,
      executionId: null,
    })
    expect(lens.clockEdges[1]).toMatchObject({
      edgeId: 'batch-1:exec-1',
      lane: 'tool_runtime',
      toolBatchId: 'batch-1',
      executionId: 'exec-1',
      batchIndex: 0,
      batchSize: 1,
      plannedIndex: 0,
      directCall: false,
    })
    expect(lens.clockEdges[2]).toMatchObject({
      edgeId: 'direct:exec-2',
      lane: 'tool_runtime',
      toolBatchId: null,
      executionId: 'exec-2',
      directCall: true,
    })

    expect(lens.clockGroups).toHaveLength(2)
    expect(lens.clockGroups[0]?.groupType).toEqual({ kind: 'known', code: 'turn' })
    expect(lens.clockGroups[1]).toMatchObject({
      groupType: { kind: 'known', code: 'tool_batch' },
      expectedCount: 1,
      executionIds: ['exec-1'],
      closed: true,
    })

    expect(lens.gaps).toEqual([
      {
        code: { kind: 'known', code: 'context_digest_missing' },
        severity: 'warn',
        lane: 'memory_context',
        detail: 'context_injected row lacks context_digest',
      },
      {
        code: { kind: 'unknown', raw: 'future_server_gap_code' },
        severity: 'info',
        lane: 'keeper',
        detail: null,
      },
    ])

    expect(decoded.linkedArtifacts).toEqual({
      receipts: [
        {
          kind: 'execution_receipt',
          path: '/tmp/receipt-7.json',
          present: true,
          fileStat: { sizeBytes: 2048, mtime: 1735600001.25 },
        },
      ],
      checkpoints: [
        {
          kind: 'agent_core_checkpoint',
          path: '/tmp/ckpt-7.json',
          present: false,
          fileStat: null,
        },
      ],
      toolCallLogs: [
        {
          kind: 'tool_call_log',
          path: '/tmp/tool-calls.jsonl',
          present: true,
          fileStat: { sizeBytes: 8192, mtime: 1735600002.5 },
        },
      ],
    })

    expect(decoded.sourceOutcomes).toEqual({
      state: 'observed',
      schema: 'masc.keeper.turn-source-outcomes/v1',
      observedAt: 1735600003.5,
      coverage: {
        state: 'read',
        rowsInspected: 12,
        invalidJsonRows: 0,
        invalidLedgerRows: 0,
        storageError: false,
      },
      sources: [
        {
          stimulusId: 'stim-1',
          sourceSnapshotRef: 'a'.repeat(64),
          admittedRevision: '42',
          receipts: [
            {
              transitionId: 'tx-1',
              eventId: 'ev-1',
              appliedAt: 1735600002.0,
              kind: { kind: 'known', code: 'ack_turn_completed' },
            },
            {
              transitionId: 'tx-2',
              eventId: 'ev-2',
              appliedAt: 1735600002.5,
              kind: { kind: 'unknown', raw: 'future_receipt_kind' },
            },
          ],
        },
      ],
    })
  })

  it('decodes all 21 real OCaml runtime-lens gap codes as known codes', () => {
    expect(RUNTIME_LENS_GAP_CODES).toHaveLength(21)
    const base = makeFullWirePayload()
    const gaps = RUNTIME_LENS_GAP_CODES.map((code) => ({
      code,
      severity: 'warn',
      lane: 'keeper',
      detail: null,
    }))
    const decoded = decodeKeeperTraceResponse(
      { ...base, runtime_lens: { ...base.runtime_lens, gaps } },
      SCOPE,
      null,
    )
    expect(decoded.runtimeLens?.gaps.every((g) => g.code.kind === 'known')).toBe(true)
  })

  it('decodes unavailable source_outcomes and preserves backward compatibility when optional rich sections are omitted', () => {
    const minimal = decodeKeeperTraceResponse(
      {
        keeper: SCOPE.keeper,
        trace_id: SCOPE.trace,
        turn_id: SCOPE.turn,
        health: 'partial',
        older_cursor: null,
        manifest_rows: [],
      },
      SCOPE,
      null,
    )
    expect(minimal.health).toEqual({ kind: 'known', code: 'partial' })
    expect(minimal.runtimeLens).toBeNull()
    expect(minimal.linkedArtifacts).toBeNull()
    expect(minimal.sourceOutcomes).toBeNull()
    expect(minimal.eventBus).toBeNull()
    expect(minimal.turnIdentity).toBeNull()
    expect(minimal.staleReason).toBeNull()

    const unavailable = decodeKeeperTraceResponse(
      makeFullWirePayload({
        health: 'future_health_state',
        stale_reason: 'missing_turn_finished',
        source_outcomes: {
          schema: 'masc.keeper.turn-source-outcomes/v1',
          observed_at: 1735600010.0,
          state: 'unavailable',
          reason: 'intake_not_recorded',
        },
      }),
      SCOPE,
      null,
    )
    expect(unavailable.health).toEqual({ kind: 'unknown', raw: 'future_health_state' })
    expect(unavailable.staleReason).toEqual({ kind: 'known', code: 'missing_turn_finished' })
    expect(unavailable.sourceOutcomes).toEqual({
      state: 'unavailable',
      schema: 'masc.keeper.turn-source-outcomes/v1',
      observedAt: 1735600010.0,
      reason: { kind: 'known', code: 'intake_not_recorded' },
    })
  })

  it('throws on schema drift in present rich sections (zero silent defaults)', () => {
    const base = makeFullWirePayload()

    // Present runtime_lens as null is drift
    expect(() => decodeKeeperTraceResponse({ ...base, runtime_lens: null }, SCOPE, null)).toThrow()

    // Unknown swimlane completeness
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          runtime_lens: {
            ...base.runtime_lens,
            swimlanes: {
              ...base.runtime_lens.swimlanes,
              keeper: { ...base.runtime_lens.swimlanes.keeper, completeness: 'almost_done' },
            },
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Swimlane key/lane mismatch
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          runtime_lens: {
            ...base.runtime_lens,
            swimlanes: {
              ...base.runtime_lens.swimlanes,
              keeper: { ...base.runtime_lens.swimlanes.keeper, lane: 'tool_runtime' },
            },
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Unknown gap severity
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          runtime_lens: {
            ...base.runtime_lens,
            gaps: [{ code: 'receipt_missing', severity: 'critical', lane: 'keeper', detail: null }],
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Wrong clock_edge field type
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          runtime_lens: {
            ...base.runtime_lens,
            clock_edges: [{ ...base.runtime_lens.clock_edges[1], batch_index: 'zero' }],
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Wrong linked_artifact kind in bucket
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          linked_artifacts: {
            ...base.linked_artifacts,
            receipts: [{ ...base.linked_artifacts.checkpoints[0] }],
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Unknown source_outcomes state
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          source_outcomes: {
            schema: 'masc.keeper.turn-source-outcomes/v1',
            observed_at: 1,
            state: 'pending',
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()

    // Unknown source_outcomes coverage state
    expect(() =>
      decodeKeeperTraceResponse(
        {
          ...base,
          source_outcomes: {
            ...base.source_outcomes,
            coverage: { ...base.source_outcomes.coverage, state: 'stale' },
          },
        },
        SCOPE,
        null,
      ),
    ).toThrow()
  })
})

describe('keeper-board-attention strict decoder', () => {
  it('decodes waiting, failed, all 7 held reasons, and both ledger read errors', () => {
    const raw: KeeperBoardAttentionQuery['response']['keeperBoardAttention'] = {
      keepers: [
        {
          keeperName: 'sangsu',
          waiting: { count: 2, oldestCreatedAt: 1735600000 },
          failed: { count: 1, latestFailedAt: 1735600010 },
          held: [
            { reason: 'CANDIDATE_MEMBERSHIP_CONFLICT', count: 1, latestBlockedAt: 1 },
            { reason: 'DURABLE_PARTITION_INVARIANT', count: 1, latestBlockedAt: 2 },
            { reason: 'EXACT_FLOW_REPLAYED', count: 1, latestBlockedAt: 3 },
            { reason: 'EXACT_FLOW_BOOKKEEPING_FAILED', count: 1, latestBlockedAt: 4 },
            { reason: 'EXACT_COMPLETION_FAILED', count: 1, latestBlockedAt: 5 },
            { reason: 'UNEXPECTED_WORKER_FAILURE', count: 1, latestBlockedAt: 6 },
            { reason: 'EXACT_EXECUTION_QUARANTINED', count: 2, latestBlockedAt: 7 },
          ],
        },
      ],
      errors: [
        { __typename: 'KeeperBoardAttentionLedgerUnavailable', keeperName: 'sangsu', ledger: 'CANDIDATE' },
        { __typename: 'KeeperBoardAttentionRowsUnreadable', keeperName: 'sangsu', ledger: 'PARTITION', rows: 3 },
      ],
    }

    const res = decodeKeeperBoardAttention(raw, 'sangsu')
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(boardAttentionKey('sangsu')).toBe('keepers:board-attention:sangsu')
    const entry = boardAttentionEntryFor(res.value, 'sangsu')
    expect(entry?.waiting).toEqual({ count: 2, oldestCreatedAt: 1735600000 })
    expect(entry?.failed).toEqual({ count: 1, latestFailedAt: 1735600010 })
    expect(entry?.held.map((h) => h.reason)).toEqual([
      'candidate_membership_conflict',
      'durable_partition_invariant',
      'exact_flow_replayed',
      'exact_flow_bookkeeping_failed',
      'exact_completion_failed',
      'unexpected_worker_failure',
      'exact_execution_quarantined',
    ])
    expect(res.value.errors).toEqual([
      { kind: 'ledger_unavailable', keeperName: 'sangsu', ledger: 'candidate' },
      { kind: 'rows_unreadable', keeperName: 'sangsu', ledger: 'partition', rows: 3 },
    ])
  })

  it('rejects ambiguous or incomplete evidence even when the first row appears clear', () => {
    const mine = { keeperName: 'sangsu', waiting: null, failed: null, held: [] }
    const held = { reason: 'EXACT_FLOW_REPLAYED', count: 1, latestBlockedAt: 1 } as const
    for (const keepers of [
      [mine, { ...mine, held: [held] }],
      [{ ...mine, keeperName: ' sangsu ' }],
      [{ ...mine, waiting: undefined }],
      [{ ...mine, failed: undefined }],
      [{ ...mine, waiting: { count: 0, oldestCreatedAt: 1 } }],
      [{ ...mine, held: [held, held] }],
    ]) {
      expect(decodeKeeperBoardAttention({ keepers, errors: [] }, 'sangsu').ok).toBe(false)
    }
  })

  it('rejects unknown GraphQL enum/union variants and invalid counts', () => {
    const unknownHeld: KeeperBoardAttentionQuery['response']['keeperBoardAttention'] = {
      keepers: [
        {
          keeperName: 'sangsu',
          waiting: null,
          failed: null,
          held: [{ reason: '%future added value', count: 1, latestBlockedAt: 1 }],
        },
      ],
      errors: [],
    }
    expect(decodeKeeperBoardAttention(unknownHeld, 'sangsu').ok).toBe(false)

    const unknownError: KeeperBoardAttentionQuery['response']['keeperBoardAttention'] = {
      keepers: [],
      errors: [{ __typename: '%other' }],
    }
    expect(decodeKeeperBoardAttention(unknownError, 'sangsu').ok).toBe(false)

    const negativeCount: KeeperBoardAttentionQuery['response']['keeperBoardAttention'] = {
      keepers: [
        {
          keeperName: 'sangsu',
          waiting: { count: -1, oldestCreatedAt: 1 },
          failed: null,
          held: [],
        },
      ],
      errors: [],
    }
    expect(decodeKeeperBoardAttention(negativeCount, 'sangsu').ok).toBe(false)
  })
})
