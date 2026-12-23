import { afterEach, describe, expect, it, vi } from 'vitest'

import { parseGraphqlRequest } from '../test-support/graphql-request'
import {
  gqlDashboardGateData,
  gqlDashboardGateHitl,
  gqlDashboardGatePendingItem,
  gqlDashboardGateResolvedItem,
  gqlDashboardGateRule,
} from '../test-support/gate-graphql'

import { fetchDashboardExecutionTrust } from './dashboard-execution'
import {
  deleteGateApprovalRule,
  fetchDashboardGate,
  resolveGateApproval,
  setGateMode,
} from './dashboard-gate'
import {
  fetchKeeperTurnRecords,
  fetchKeeperTurnTranscript,
  parseMemoryOsFactCategory,
} from './dashboard-turn-records'
import {
  fetchTelemetry,
  fetchTelemetrySummary,
} from './dashboard-telemetry'
import {
  fetchRuntimeTomlConfig,
  previewRuntimeTomlConfig,
  saveRuntimeTomlConfig,
} from './dashboard-runtime'

afterEach(() => {
  vi.unstubAllGlobals()
})

describe('fetchDashboardExecutionTrust', () => {
  it('requests the dedicated execution trust surface and preserves coverage gaps', async () => {
    const rawResponse = {
      generated_at: '2026-05-14T00:00:00Z',
      source: 'execution_receipt',
      producer: 'keeper_agent_run.execution_receipt',
      durable_store: '.masc/keepers/*/execution-receipts',
      dashboard_surface: '/api/v1/dashboard/execution-trust',
      dashboard_surface_envelope: {
        schema: 'masc.dashboard_surface.v1',
        schema_version: 1,
        surface: '/api/v1/dashboard/execution-trust',
        source: 'execution_receipt',
        generated_at_iso: '2026-05-14T00:00:00Z',
        cache: {
          state: 'request_cache',
          key: 'execution-trust:default',
          ttl_s: 15,
          stale: true,
          stale_reason: 'execution_receipt_append_failed',
          latest_age_s: null,
          health: 'coverage_gap',
        },
      },
      freshness_slo_s: 900,
      entry_count: 0,
      total: 0,
      keepers: [],
      health: 'coverage_gap',
      stale_reason: 'execution_receipt_append_failed',
      coverage_gap_count: 1,
      active_coverage_gap_count: 1,
      coverage_gaps: [
        {
          schema: 'masc.telemetry_coverage_gap.v1',
          source: 'execution_receipt',
          producer: 'keeper_agent_run.execution_receipt',
          durable_store: '.masc/keepers/*/execution-receipts',
          dashboard_surface: '/api/v1/dashboard/execution-trust',
          stale_reason: 'execution_receipt_append_failed',
          keeper_name: 'sangsu',
          trace_id: 'trace-exec-gap',
        },
      ],
    }

    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify(rawResponse), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardExecutionTrust()

    expect(fetchMock.mock.calls[0]?.[0]).toBe('/api/v1/dashboard/execution-trust')
    expect(result.coverage_gap_count).toBe(1)
    expect(result.active_coverage_gap_count).toBe(1)
    expect(result.dashboard_surface_envelope).toMatchObject({
      schema: 'masc.dashboard_surface.v1',
      surface: '/api/v1/dashboard/execution-trust',
      source: 'execution_receipt',
      cache: {
        state: 'request_cache',
        key: 'execution-trust:default',
        stale_reason: 'execution_receipt_append_failed',
      },
    })
    expect(result.coverage_gaps?.[0]).toMatchObject({
      producer: 'keeper_agent_run.execution_receipt',
      durable_store: '.masc/keepers/*/execution-receipts',
      dashboard_surface: '/api/v1/dashboard/execution-trust',
      stale_reason: 'execution_receipt_append_failed',
      keeper_name: 'sangsu',
      trace_id: 'trace-exec-gap',
    })
  })
})

describe('parseMemoryOsFactCategory (SSOT mirror of category_of_string)', () => {
  it('accepts familiar categories and new canonical names', () => {
    const known = [
      'code_change',
      'fact',
      'preference',
      'blocker',
      'goal',
      'constraint',
      'validated_approach',
      'lesson',
    ] as const
    for (const token of known) {
      expect(parseMemoryOsFactCategory(token)).toEqual({ tag: token })
    }
    expect(parseMemoryOsFactCategory('  FACT ')).toBeNull()
    expect(parseMemoryOsFactCategory('Speculation')).toBeNull()
    expect(parseMemoryOsFactCategory('architecture_decision')).toEqual({ tag: 'custom', name: 'architecture_decision' })
    expect(parseMemoryOsFactCategory('ephemeral')).toEqual({ tag: 'custom', name: 'ephemeral' })
    expect(parseMemoryOsFactCategory('')).toBeNull()
    for (const malformed of ['_topic', 'topic_', 'two__words', 'topic-name', 'topic\n', '1topic']) {
      expect(parseMemoryOsFactCategory(malformed)).toBeNull()
    }
  })
})

describe('decodeMemoryOsFact via fetchKeeperTurnRecords', () => {
  const memoryId = (digit: string) => `sha256:${digit.repeat(64)}`

  function turnRecordsPayload() {
    const first = {
      memory_id: memoryId('a'),
      claim: 'retention D0 = signup day',
      category: 'constraint',
      first_seen: 1_789_000_000,
      current: true,
      basis: { kind: 'observed' },
    }
    const second = {
      memory_id: memoryId('b'),
      claim: 'provider observation',
      category: 'fact',
      first_seen: 1_789_100_000,
      current: true,
      basis: {
        kind: 'derived',
        derivations: [{ rule_id: 'provider_rule', premise_ids: [memoryId('a')] }],
      },
    }
    return {
      keeper: 'keeper-alpha',
      count: 0,
      skipped_rows: 0,
      source: 'turn_record',
      producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
      durable_store: '.masc/keepers/keeper-alpha/turn-records',
      dashboard_surface: '/api/v1/keepers/:name/turn-records',
      freshness_slo_s: 300,
      live_turn_in_progress: false,
      live_turn_started_at_unix: null,
      live_turn_last_progress_at_unix: null,
      latest_ts_unix: null,
      latest_ts_iso: null,
      latest_age_s: null,
      health: 'empty',
      stale_reason: 'no_entries',
      entries: [],
      memory_os: {
        keeper: 'keeper-alpha',
        snapshot_store: '.masc/keepers/keeper-alpha.memory-current.json',
        recall_enabled: true,
        revision: 1,
        updated_at: 1_789_000_000,
        update_source: {
          kind: 'librarian',
          trace_id: 't-1',
        },
        read_errors: [],
        facts: {
          shown: 2,
          current: 2,
          items: [first, second],
        },
        change: { added: [first, second], removed: [], retained: 0, invalidated: [] },
      },
    }
  }

  function stubTurnRecords(payload: unknown): void {
    const fetchMock = vi.fn().mockImplementation(() => Promise.resolve(
      new Response(JSON.stringify(payload), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    vi.stubGlobal('fetch', fetchMock)
  }

  it('decodes the exact current fact, provenance, and selection-policy contract', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.update_source.kind = 'explicit_retract'
    stubTurnRecords(payload)

    const result = await fetchKeeperTurnRecords('keeper-alpha')
    expect(result.memory_os.update_source?.kind).toBe('explicit_retract')
    const items = result.memory_os.facts.items
    expect(items).toHaveLength(2)

    const [first, second] = items
    expect(first?.claim).toBe('retention D0 = signup day')
    expect(first?.category).toEqual({ tag: 'constraint' })

    expect(second?.category).toEqual({ tag: 'fact' })
  })

  it('keeps distinct dynamic names including custom through the API', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.facts.items[0]!.category = 'custom'
    payload.memory_os.facts.items[1]!.category = 'architecture_decision'
    stubTurnRecords(payload)
    const result = await fetchKeeperTurnRecords('keeper-alpha')
    expect(result.memory_os.facts.items.map(fact => fact.category)).toEqual([
      { tag: 'custom', name: 'custom' },
      { tag: 'custom', name: 'architecture_decision' },
    ])
  })

  it('rejects a delta whose dynamic category differs from its current fact', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.facts.items[0]!.category = 'architecture_decision'
    payload.memory_os.change.added[0] = {
      ...payload.memory_os.change.added[0]!, category: 'deployment_recovery',
    }
    stubTurnRecords(payload)
    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('closes a reverse-ordered derived chain with the worklist projection', async () => {
    const payload = turnRecordsPayload()
    const indexedMemoryId = (index: number) => `sha256:${index.toString(16).padStart(64, '0')}`
    const root = {
      memory_id: indexedMemoryId(0),
      claim: 'chain root',
      category: 'fact',
      first_seen: 1_789_000_000,
      current: true,
      basis: { kind: 'observed' },
    }
    const forward: Array<Record<string, unknown>> = [root]
    let premiseId = root.memory_id
    const chainLength = 256
    for (let index = 1; index <= chainLength; index += 1) {
      const conclusion = {
        memory_id: indexedMemoryId(index),
        claim: `chain conclusion ${index}`,
        category: 'fact',
        first_seen: 1_789_000_000 + index,
        current: true,
        basis: {
          kind: 'derived',
          derivations: [{
            rule_id: `chain_rule_${index}`,
            premise_ids: [premiseId],
          }],
        },
      }
      forward.push(conclusion)
      premiseId = conclusion.memory_id
    }
    const reverseTopological = [...forward].reverse()
    Object.assign(payload.memory_os.facts, {
      shown: reverseTopological.length,
      current: reverseTopological.length,
      items: reverseTopological,
    })
    Object.assign(payload.memory_os.change, {
      added: reverseTopological,
      removed: [],
      retained: 0,
      invalidated: [],
    })
    stubTurnRecords(payload)

    const result = await fetchKeeperTurnRecords('keeper-alpha')
    expect(result.memory_os.facts.items).toHaveLength(chainLength + 1)
  })

  it('preserves exact persisted claim bytes instead of trimming them', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.facts.items[0]!.claim = '  exact claim bytes  '
    stubTurnRecords(payload)

    const result = await fetchKeeperTurnRecords('keeper-alpha')

    expect(result.memory_os.facts.items[0]?.claim).toBe('  exact claim bytes  ')
  })

  // decodeMemoryOsSnapshot closes the memory_os key set with hasExactKeys, so an
  // unexpected key is rejected before its name is ever read. One case covers the
  // arm; naming retired fields one per test asserted the same comparison N times.
  it('rejects a memory_os projection carrying any key outside the closed set', async () => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os, { unexpected_key: 1 })
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects keeper identity drift across the response and Memory OS projection', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.keeper = 'other-keeper'
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects inconsistent fact counts instead of rendering a misleading store total', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.facts.shown = 3
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects an added fact that is not the exact current payload', async () => {
    const payload = turnRecordsPayload()
    payload.memory_os.change.added[1] = {
      ...payload.memory_os.change.added[1]!,
      claim: 'forged delta claim',
    }
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects duplicate removed identities in one exact delta', async () => {
    const payload = turnRecordsPayload()
    const removed = {
      ...payload.memory_os.facts.items[0]!,
      category: 'lesson',
      current: false,
    }
    Object.assign(payload.memory_os.change, { removed: [removed, removed] })
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it.each([
    'claim_kind',
    'salience',
    'uses',
    'confidence',
    'access_count',
    'last_accessed',
  ])('rejects retired fact field %s instead of silently stripping it', async (field) => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os.facts.items[0]!, { [field]: 'retired' })
    stubTurnRecords(payload)
    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it.each(['Speculation', '  FACT ', 'topic\n', 'two__words'])(
    'rejects non-canonical category token %s',
    async (category) => {
      const payload = turnRecordsPayload()
      payload.memory_os.facts.items[0]!.category = category
      stubTurnRecords(payload)
      await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
        '유효하지 않은 keeper turn record payload',
      )
    },
  )

  it('rejects an empty claim instead of rendering a blank fact', async () => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os.facts.items[0]!, { claim: '' })
    stubTurnRecords(payload)
    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it.each([
    `sha256:${'a'.repeat(63)}`,
    `sha256:${'a'.repeat(65)}`,
    `sha256:${'A'.repeat(64)}`,
    `sha256:${'a'.repeat(64)}\n`,
  ])('rejects non-canonical memory identity %s', async (memoryId) => {
    const payload = turnRecordsPayload()
    payload.memory_os.facts.items[0]!.memory_id = memoryId
    payload.memory_os.change.added[0]!.memory_id = memoryId
    stubTurnRecords(payload)
    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects removed fact provenance', async () => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os.facts.items[0]!, {
      source: { trace_id: 'retired', turn: 1 },
    })
    stubTurnRecords(payload)
    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects the removed first-seen ISO projection', async () => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os.facts.items[0]!, {
      first_seen_iso: '2026-09-10T00:26:40Z',
    })
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

  it('rejects removed validity fields', async () => {
    const payload = turnRecordsPayload()
    Object.assign(payload.memory_os.facts.items[1]!, {
      valid_until: 1_789_900_000,
      valid_until_iso: '2026-09-20T10:26:40Z',
      current: true,
    })
    stubTurnRecords(payload)

    await expect(fetchKeeperTurnRecords('keeper-alpha')).rejects.toThrow(
      '유효하지 않은 keeper turn record payload',
    )
  })

})

describe('fetchKeeperTurnTranscript', () => {
  it('encodes the turn_ref join key and decodes operator/keeper lines (RFC-0233 §7)', async () => {
    const fetchMock = vi.fn().mockImplementation(() => Promise.resolve(
      new Response(JSON.stringify({
        keeper: 'keeper-alpha',
        turn_ref: 'trace-xyz#3',
        found: true,
        source: 'keeper_chat_store',
        schema: 'masc.keeper.turn-transcript.v2',
        user: [{ role: 'user', content: 'request A', ts: 10 }],
        assistant: [
          { role: 'assistant', content: 'reply A', ts: 11 },
          { role: 'request_failure', content: 'failed', ts: 12 },
        ],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchKeeperTurnTranscript('keeper-alpha', 'trace-xyz#3')

    // The '#' must be percent-encoded so it reaches the server as a query value.
    expect(fetchMock.mock.calls[0]?.[0]).toBe(
      '/api/v1/keepers/keeper-alpha/turn-transcript?turn_ref=trace-xyz%233',
    )
    expect(result.found).toBe(true)
    expect(result.user[0]?.content).toBe('request A')
    expect(result.assistant[0]?.content).toBe('reply A')
    expect(result.assistant[1]?.role).toBe('request_failure')
  })

  it('decodes explicit absence (found=false) without fabricating lines', async () => {
    const fetchMock = vi.fn().mockImplementation(() => Promise.resolve(
      new Response(JSON.stringify({
        keeper: 'keeper-alpha',
        turn_ref: 'trace-xyz#99',
        found: false,
        source: 'keeper_chat_store',
        schema: 'masc.keeper.turn-transcript.v2',
        user: [],
        assistant: [],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchKeeperTurnTranscript('keeper-alpha', 'trace-xyz#99')

    expect(result.found).toBe(false)
    expect(result.user).toEqual([])
    expect(result.assistant).toEqual([])
  })
  const invalidTranscripts: Array<[string, Record<string, unknown>]> = [
    ['unversioned history', { schema: undefined }],
    ['foreign keeper', { keeper: 'another-keeper' }],
    ['foreign turn', { turn_ref: 'another-trace#3' }],
    ['contradictory absence', { found: true }],
    ['malformed line', { found: true, assistant: [{ role: 'assistant', content: 12, ts: 1 }] }],
    ['wrong-side line', { found: true, user: [{ role: 'assistant', content: 'wrong side', ts: 1 }] }],
    ['non-numeric timestamp', { found: true, assistant: [{ role: 'assistant', content: 'text', ts: '1' }] }],
  ]
  it.each(invalidTranscripts)('refuses %s instead of returning a repaired transcript', async (_label, overrides) => {
    const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({
      schema: 'masc.keeper.turn-transcript.v2', keeper: 'keeper-alpha', turn_ref: 'trace-xyz#3',
      source: 'keeper_chat_store', found: false, user: [], assistant: [], ...overrides,
    }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
    vi.stubGlobal('fetch', fetchMock)
    await expect(fetchKeeperTurnTranscript('keeper-alpha', 'trace-xyz#3')).rejects.toThrow(
      '유효하지 않은 keeper turn transcript payload',
    )
  })
})

describe('fetchTelemetrySummary', () => {
  it('preserves telemetry envelope metadata', async () => {
    const rawResponse = {
      generated_at: '2026-05-14T00:00:00Z',
      generated_at_iso: '2026-05-14T00:00:00Z',
      dashboard_surface: '/api/v1/dashboard/telemetry',
      source: 'telemetry_unified',
      retention: { window_days: 7 },
      query: { source: 'tool_metric', n: 100 },
      count: 1,
      offset: 0,
      total_matching_entries: 2,
      truncated: true,
      entries: [
        {
          source: 'tool_metric',
          ts_unix: 1_775_709_000,
          tool_name: 'mcp__masc__masc_status',
        },
      ],
    }

    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify(rawResponse), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchTelemetry({ source: 'tool_metric', n: 100 })

    expect(fetchMock.mock.calls[0]?.[0]).toBe('/api/v1/dashboard/telemetry?source=tool_metric&n=100')
    expect(result.dashboard_surface).toBe('/api/v1/dashboard/telemetry')
    expect(result.source).toBe('telemetry_unified')
    expect(result.retention).toMatchObject({ window_days: 7 })
    expect(result.query).toMatchObject({ source: 'tool_metric', n: 100 })
    expect(result.offset).toBe(0)
    expect(result.total_matching_entries).toBe(2)
    expect(result.truncated).toBe(true)
  })

  it('preserves per-source coverage gap rows', async () => {
    const rawResponse = {
      generated_at: '2026-05-14T00:00:00Z',
      total_entries: 0,
      sources: [
        {
          source: 'agent_event',
          entry_count: 0,
          health: 'coverage_gap',
          stale_reason: 'append_failed',
          coverage_gaps: [
            {
              schema: 'masc.telemetry_coverage_gap.v1',
              source: 'agent_event',
              producer: 'telemetry_eio',
              durable_store: '.masc/telemetry',
              dashboard_surface: '/api/v1/dashboard/telemetry/summary',
              stale_reason: 'append_failed',
              error: 'disk full',
            },
          ],
        },
      ],
    }

    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify(rawResponse), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchTelemetrySummary()

    expect(fetchMock.mock.calls[0]?.[0]).toBe('/api/v1/dashboard/telemetry/summary')
    expect(result.sources[0]?.coverage_gap_count).toBe(1)
    expect(result.sources[0]?.coverage_gaps?.[0]).toMatchObject({
      producer: 'telemetry_eio',
      durable_store: '.masc/telemetry',
      dashboard_surface: '/api/v1/dashboard/telemetry/summary',
      stale_reason: 'append_failed',
      error: 'disk full',
    })
  })
})

describe('fetchDashboardGate', () => {
  const gateHitl = gqlDashboardGateHitl()

  function gqlGateResponse(
    overrides: Parameters<typeof gqlDashboardGateData>[0] = {},
  ): Response {
    return new Response(
      JSON.stringify({ data: gqlDashboardGateData({ hitl: gateHitl, ...overrides }) }),
      {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      },
    )
  }

  function currentResolvedRow(overrides: Record<string, unknown> = {}) {
    return gqlDashboardGateResolvedItem(overrides)
  }

  it('requests a forced Gate snapshot when asked', async () => {
    const fetchMock = vi.fn().mockResolvedValue(gqlGateResponse())
    vi.stubGlobal('fetch', fetchMock)

    await fetchDashboardGate({ force: true })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    const parsed = parseGraphqlRequest(
      fetchMock.mock.calls[0]![0] as RequestInfo | URL,
      fetchMock.mock.calls[0]![1] as RequestInit | undefined,
    )
    expect(parsed).toEqual({
      op: 'DashboardGateQuery',
      vars: { force: true, limit: null, windowMinutes: null },
    })
  })

  it('keeps the Gate snapshot when a resolved row carries an unknown key', async () => {
    // #31695: an exact-key gate on this read-only projection turned one
    // unrecognized field into a blank open-Gate count.  A key the client does
    // not know yet is what a rolling deploy looks like; the row must still
    // decode.
    const fetchMock = vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [
            { ...currentResolvedRow({ approvalId: 'appr-future' }), field_this_client_does_not_know: ['x'] },
          ],
          page: {
            returned: 1,
            matched: 1,
            limit: 20,
            windowMinutes: 1440,
            truncated: false,
            scanExhausted: false,
          },
        },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardGate()

    expect(result.recent_resolved).toHaveLength(1)
    expect(result.recent_resolved?.[0]?.id).toBe('appr-future')
    expect(result.recent_resolved_violations).toEqual([])
  })

  it('salvages the valid resolved rows and reports the undecodable one', async () => {
    // #26094 taught approval_queue this; recent_resolved threw the whole
    // snapshot away instead.  One bad row must cost one row, not the screen.
    const fetchMock = vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [
            currentResolvedRow({ approvalId: 'appr-good' }),
            currentResolvedRow({
              approvalId: 'appr-bad',
              keeperName: 'keeper-b',
              toolName: 'fs_write',
              decisionSource: 'NOT_A_SOURCE',
            }),
          ],
          page: {
            returned: 2,
            matched: 2,
            limit: 20,
            windowMinutes: 1440,
            truncated: false,
            scanExhausted: false,
          },
        },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardGate()

    expect(result.recent_resolved?.map(row => row.id)).toEqual(['appr-good'])
    expect(result.recent_resolved_violations).toEqual([
      { index: 1, id: 'appr-bad', keeper_name: 'keeper-b', tool_name: 'fs_write' },
    ])
  })

  it('normalizes resolved approval history separately from pending queue items', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [
            currentResolvedRow({
              approvalId: 'appr-done',
              keeperName: 'keeper-a',
              toolName: 'fs_write',
              decision: 'reject:operator denied',
              decisionKind: 'REJECT',
              decisionReason: 'operator denied',
              resolvedAt: 1_782_522_123,
            }),
            currentResolvedRow({
              approvalId: 'appr-approved',
              keeperName: 'keeper-a',
              toolName: 'shell_exec',
              decision: 'approve',
              decisionKind: 'APPROVE',
              actor: null,
              resolvedAt: 1_782_522_183,
            }),
          ],
          page: {
            returned: 2,
            matched: 2,
            limit: 20,
            windowMinutes: 1440,
            truncated: false,
            scanExhausted: false,
          },
        },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardGate()

    expect(result.recent_resolved).toEqual([
      expect.objectContaining({
        id: 'appr-done',
        keeper_name: 'keeper-a',
        tool_name: 'fs_write',
        decision: 'reject',
        decision_raw: 'reject:operator denied',
        decision_reason: 'operator denied',
        resolved_at: '2026-06-27T01:02:03.000Z',
      }),
      expect.objectContaining({
        id: 'appr-approved',
        keeper_name: 'keeper-a',
        tool_name: 'shell_exec',
        decision: 'approve',
        decision_raw: 'approve',
        decision_reason: null,
        actor: null,
        resolved_at: '2026-06-27T01:03:03.000Z',
      }),
    ])
    expect(result.recent_resolved?.[0]).not.toHaveProperty('requested_at')
  })

  it('derives the immutable Always rule timestamp from its canonical numeric field', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      gqlGateResponse({
        approvalRules: {
          __typename: 'DashboardGateApprovalRulesReady',
          rules: [
            gqlDashboardGateRule({
              ruleId: 'rule-1',
              keeperName: 'keeper-a',
              toolName: 'fs_write',
              requestFingerprint: 'a'.repeat(64),
              createdAt: 1_783_123_200,
              createdBy: 'operator',
              sourceApprovalId: 'appr-1',
              expiresAt: null,
            }),
          ],
        },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardGate()

    expect(result.approval_rules).toEqual([
      expect.objectContaining({
        request_fingerprint: 'a'.repeat(64),
        created_at: 1_783_123_200,
        expires_at: null,
      }),
    ])
  })

  it('preserves approval rule-store unavailability', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      gqlGateResponse({
        approvalRules: {
          __typename: 'DashboardGateApprovalRulesUnavailable',
          error: 'approval rules store unreadable',
        },
      }),
    ))

    const result = await fetchDashboardGate()

    expect(result.approval_rules_state).toEqual({
      state: 'unavailable',
      error: 'approval rules store unreadable',
    })
  })

  it('rejects a malformed approval rule instead of dropping it', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      gqlGateResponse({
        approvalRules: {
          __typename: 'DashboardGateApprovalRulesReady',
          rules: [
            gqlDashboardGateRule({
              ruleId: 'rule-invalid',
              keeperName: 'keeper-a',
              toolName: 'fs_write',
              requestFingerprint: 'not-a-sha256',
              createdAt: 1_783_123_200,
              createdBy: null,
              sourceApprovalId: null,
              expiresAt: null,
            }),
          ],
        },
      }),
    ))

    await expect(fetchDashboardGate()).rejects.toThrow('approval_rules contains an invalid rule')
  })

  // Rows, bounds, and availability form one exact current snapshot contract.
  function gateResponseWithPage(page: unknown) {
    return vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [],
          page,
        },
      }),
    )
  }

  it('normalizes a complete resolved-history page', async () => {
    vi.stubGlobal('fetch', gateResponseWithPage({
      returned: 0,
      matched: 0,
      limit: 20,
      windowMinutes: 1440,
      truncated: false,
      scanExhausted: false,
    }))

    const result = await fetchDashboardGate()

    expect(result.recent_resolved_page).toEqual({
      returned: 0,
      matched: 0,
      limit: 20,
      window_minutes: 1440,
      truncated: false,
      scan_exhausted: false,
    })
  })

  it('rejects a partial resolved-history page', async () => {
    vi.stubGlobal('fetch', gateResponseWithPage({
      returned: 20,
      matched: 149,
      limit: 20,
      // windowMinutes and the two flags are missing: an older server, or drift.
    }))

    await expect(fetchDashboardGate()).rejects.toThrow('ready recent_resolved_page is invalid')
  })

  it('rejects an absent resolved-history page', async () => {
    vi.stubGlobal('fetch', gateResponseWithPage(null))

    await expect(fetchDashboardGate()).rejects.toThrow('ready recent_resolved_page is invalid')
  })

  it('rejects a resolved-history page with a nonsensical window', async () => {
    vi.stubGlobal('fetch', gateResponseWithPage({
      returned: 1,
      matched: 1,
      limit: 20,
      windowMinutes: 0,
      truncated: false,
      scanExhausted: false,
    }))

    await expect(fetchDashboardGate()).rejects.toThrow('ready recent_resolved_page is invalid')
  })

  it('preserves resolved-history storage unavailability', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedUnavailable',
          stage: 'LIST_RECENT_RESOLVED',
          error: 'audit JSONL unreadable',
        },
      }),
    ))

    const result = await fetchDashboardGate()

    expect(result.recent_resolved).toBeNull()
    expect(result.recent_resolved_state).toEqual({
      state: 'unavailable',
      stage: 'list_recent_resolved',
      error: 'audit JSONL unreadable',
    })
  })

  it('preserves typed unavailable queue state without fabricating an empty ready queue', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      gqlGateResponse({
        approvalQueue: {
          __typename: 'DashboardGateApprovalQueueUnavailable',
          code: 'reset_required',
          title: 'Gate durable queue unavailable · runtime reset required',
          operatorDetail: 'pending store requires reset',
          severity: 'bad',
          icon: '!',
        },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchDashboardGate()

    expect(result.approval_queue).toBeNull()
    expect(result.approval_queue_state).toEqual({
      state: 'unavailable',
      code: 'reset_required',
      title: 'Gate durable queue unavailable · runtime reset required',
      operator_detail: 'pending store requires reset',
      severity: 'bad',
      icon: '!',
    })
  })

  it('does not retry structured computation timeouts', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        error: 'computation_timeout',
        message: 'Dashboard Gate timed out after 30s',
      }), {
        status: 504,
        statusText: 'Gateway Timeout',
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    await expect(fetchDashboardGate()).rejects.toMatchObject({
      name: 'ApiRequestError',
      status: 504,
      errorCode: 'computation_timeout',
    })
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('quarantines a contract-violating queue row instead of blanking the queue (#26094)', async () => {
    const validItem = gqlDashboardGatePendingItem({
      approvalId: 'appr-valid',
      keeperName: 'keeper-a',
      toolName: 'shell_exec',
      inputHash: 'a'.repeat(64),
      sequence: 3,
      requestedAt: 1_782_522_100,
      waitingSec: 30,
      phase: 'QUEUED',
    })
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      gqlGateResponse({
        approvalQueue: {
          __typename: 'DashboardGateApprovalQueueReady',
          items: [
            validItem,
            gqlDashboardGatePendingItem({
              approvalId: 'appr-drifted',
              keeperName: 'keeper-b',
              toolName: 'fs_write',
              inputHash: 'b'.repeat(64),
              sequence: 4,
              phase: 'QUEUED',
              summaryStatus: { __typename: 'DashboardGateSummaryFailed', reason: '' },
            }),
          ],
        },
      }),
    ))

    const result = await fetchDashboardGate()

    expect(result.approval_queue).toHaveLength(1)
    expect(result.approval_queue?.[0]?.id).toBe('appr-valid')
    expect(result.approval_queue_violations).toEqual([
      { index: 1, id: 'appr-drifted', keeper_name: 'keeper-b', tool_name: 'fs_write' },
    ])
  })

  it('carries judge evidence on resolved rows', async () => {
    const judgeSummary = {
      summaryVersion: 2,
      generatedAt: 1_782_522_120,
      modelRunId: 'run-1',
      contextSummary: 'Keeper requested a read-only listing.',
      keyQuestions: ['Is the path inside the sandbox?'],
      judgment: 'APPROVE',
      rationale: 'Read-only and scoped.',
    }
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      gqlGateResponse({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [
            currentResolvedRow({
              approvalId: 'appr-judged',
              keeperName: 'keeper-a',
              toolName: 'shell_exec',
              decision: 'approve',
              decisionKind: 'APPROVE',
              decisionSource: 'AUTO_JUDGE',
              resolvedAt: 1_782_522_183,
              summaryStatus: {
                __typename: 'DashboardGateSummaryAvailable',
                summary: judgeSummary,
              },
              exactAttempt: {
                __typename: 'DashboardGateExactAttemptBound',
                approvalId: 'appr-judged',
                inputHash: 'a'.repeat(64),
                sequence: 7,
                slotId: 'glm-coding.glm-5-turbo',
                callId: 'call-1',
                planFingerprint: 'plan-1',
                requestBodySha256: 'c'.repeat(64),
                status: 'COMPLETED',
                quarantineCause: null,
              },
            }),
          ],
          page: {
            returned: 1,
            matched: 1,
            limit: 20,
            windowMinutes: 1440,
            truncated: false,
            scanExhausted: false,
          },
        },
      }),
    ))

    const result = await fetchDashboardGate()

    const judged = result.recent_resolved?.find(item => item.id === 'appr-judged')
    expect(judged?.summary_status?.status).toBe('available')
    expect(
      judged?.summary_status?.status === 'available'
        ? judged.summary_status.summary.context_summary
        : null,
    ).toBe('Keeper requested a read-only listing.')
    expect(
      judged?.exact_attempt?.state === 'bound' ? judged.exact_attempt.slot_id : null,
    ).toBe('glm-coding.glm-5-turbo')
  })

  it('parses the closed judge_lane variant and rejects shapes outside it', async () => {
    const snapshot = (judgeLane: Record<string, unknown>) =>
      gqlGateResponse({
        hitl: gqlDashboardGateHitl({
          gateMode: { __typename: 'DashboardGateModeReady', mode: 'AUTO_JUDGE', configured: false },
          externalGateMode: { __typename: 'DashboardGateModeReady', mode: 'MANUAL', configured: false },
          judgeLane,
        }),
      })

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(snapshot({
      __typename: 'DashboardGateJudgeLaneAvailable',
      laneId: 'hitl_auto_judge',
      slots: ['glm-coding.glm-5-turbo', 'ollama_cloud.deepseek-v4-flash'],
    })))
    expect((await fetchDashboardGate()).hitl?.judge_lane).toEqual({
      status: 'available',
      lane_id: 'hitl_auto_judge',
      slots: ['glm-coding.glm-5-turbo', 'ollama_cloud.deepseek-v4-flash'],
    })

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(snapshot({
      __typename: 'DashboardGateJudgeLaneUnavailable',
      laneId: 'hitl_auto_judge',
      reason: 'registry_not_published',
    })))
    expect((await fetchDashboardGate()).hitl?.judge_lane).toEqual({
      status: 'unavailable',
      lane_id: 'hitl_auto_judge',
      reason: 'registry_not_published',
    })

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(snapshot({
      __typename: 'DashboardGateJudgeLaneAvailable',
      laneId: 'hitl_auto_judge',
      slots: [],
    })))
    await expect(fetchDashboardGate()).rejects.toThrow('hitl.judge_lane.slots is invalid')
  })
})

describe('Gate mutation audit receipts', () => {
  it.each([
    [[], 'stable-rule', 3000],
    [[], null, null],
    [[{ event: 'rule_created', recorded: true }], 'stable-rule', 2000],
    [[{ event: 'rule_renewed', recorded: true }], 'stable-rule', 3000],
  ] as const)('decodes committed redelivery receipts %j', async (receipts, ruleId, expiry) => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true, id: 'appr-retry', decision: 'approve',
        rule_id: ruleId, rule_expires_at: expiry, audit_receipts: receipts,
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    await expect(resolveGateApproval('appr-retry', {
      decision: 'approve', rememberRule: true,
    })).resolves.toMatchObject({ rule_id: ruleId, rule_expires_at: expiry, audit_receipts: receipts })
  })

  it.each([
    ['rule_created', 2000],
    ['rule_renewed', 3000],
    ['rule_renewed', null],
  ] as const)('decodes %s with committed expiry %s', async (event, expiry) => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'appr-renewal',
        decision: 'approve',
        rule_id: 'stable-rule',
        rule_expires_at: expiry,
        audit_receipts: [
          { event, recorded: true },
          { event: 'resolved', recorded: true },
        ],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    await expect(resolveGateApproval('appr-renewal', {
      decision: 'approve', rememberRule: true,
    })).resolves.toMatchObject({
      rule_id: 'stable-rule', rule_expires_at: expiry,
      audit_receipts: [{ event }, { event: 'resolved' }],
    })
  })

  it.each([undefined, '3000', {}, []])('rejects malformed expiry readback %s', async expiry => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true, id: 'appr-renewal', decision: 'approve',
        rule_id: 'stable-rule', rule_expires_at: expiry,
        audit_receipts: [{ event: 'resolved', recorded: true }],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    await expect(resolveGateApproval('appr-renewal', {
      decision: 'approve', rememberRule: true,
    })).rejects.toMatchObject({ errorCode: 'protocol_drift' })
  })

  it('rejects a finite expiry with no remembered rule', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true, id: 'appr-renewal', decision: 'approve',
        rule_id: null, rule_expires_at: 3000,
        audit_receipts: [{ event: 'resolved', recorded: true }],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    await expect(resolveGateApproval('appr-renewal', {
      decision: 'approve', rememberRule: true,
    })).rejects.toMatchObject({ errorCode: 'protocol_drift' })
  })

  it('rejects a nonfinite numeric expiry readback', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response('{' +
        '"ok":true,"id":"appr-renewal","decision":"approve",' +
        '"rule_id":"stable-rule","rule_expires_at":1e999,' +
        '"audit_receipts":[{"event":"resolved","recorded":true}]}',
      { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    await expect(resolveGateApproval('appr-renewal', {
      decision: 'approve', rememberRule: true,
    })).rejects.toMatchObject({ errorCode: 'protocol_drift' })
  })

  it('keeps a committed resolution successful while decoding failed audit writes', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'appr-audit',
        decision: 'approve',
        rule_id: null,
        rule_expires_at: null,
        audit_receipts: [{
          event: 'resolved',
          recorded: false,
          stage: 'append',
          detail: 'audit append unavailable',
        }],
      }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    ))

    await expect(resolveGateApproval('appr-audit', {
      decision: 'approve',
      rememberRule: false,
    })).resolves.toMatchObject({
      ok: true,
      audit_receipts: [{ recorded: false, stage: 'append' }],
    })
  })

  it('rejects a committed resolution response that hides its audit receipt', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'appr-audit',
        decision: 'approve',
        rule_id: null,
        rule_expires_at: null,
      }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    ))

    await expect(resolveGateApproval('appr-audit', {
      decision: 'approve',
      rememberRule: false,
    })).rejects.toMatchObject({
      name: 'ApiRequestError',
      errorCode: 'protocol_drift',
    })
  })

  it('decodes a committed rule deletion with its exact failed audit stage', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'rule-audit',
        audit: {
          event: 'rule_deleted',
          recorded: false,
          stage: 'store_create',
          detail: 'audit store unavailable',
        },
      }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    ))

    await expect(deleteGateApprovalRule('rule-audit')).resolves.toMatchObject({
      ok: true,
      audit: { recorded: false, stage: 'store_create' },
    })
  })

  it('rejects a resolution receipt for an unrelated mutation', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'appr-audit',
        decision: 'approve',
        rule_id: null,
        rule_expires_at: null,
        audit_receipts: [{ event: 'pending', recorded: true }],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))

    await expect(resolveGateApproval('appr-audit', {
      decision: 'approve',
      rememberRule: false,
    })).rejects.toMatchObject({ errorCode: 'protocol_drift' })
  })

  it('rejects a rule deletion receipt for an unrelated mutation', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'rule-audit',
        audit: { event: 'resolved', recorded: true },
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))

    await expect(deleteGateApprovalRule('rule-audit'))
      .rejects.toMatchObject({ errorCode: 'protocol_drift' })
  })

  it('preserves a recorded resolution receipt with cleanup failure evidence', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        id: 'appr-cleanup',
        decision: 'approve',
        rule_id: null,
        rule_expires_at: null,
        audit_receipts: [{
          event: 'resolved',
          recorded: true,
          cleanup_failure: {
            stage: 'append_cleanup',
            detail: 'descriptor cleanup failed',
          },
        }],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))

    await expect(resolveGateApproval('appr-cleanup', {
      decision: 'approve',
      rememberRule: false,
    })).resolves.toMatchObject({
      audit_receipts: [{
        recorded: true,
        cleanup_failure: { stage: 'append_cleanup' },
      }],
    })
  })
})

describe('setGateMode', () => {
  const completedResponse = {
    ok: true,
    mode: 'auto_judge',
    previous_mode: 'manual',
    actor: 'operator',
    changed_at: '2026-07-12T00:00:00Z',
    recovery_status: 'completed',
    recovery_error: null,
    started: 1,
    queued: 1,
    recovery_failure_count: 0,
    recovery_failures: [],
    recovery_blockers: [],
  } as const

  it('posts the exact non-hierarchical Gate mode contract', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify(completedResponse), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await setGateMode('auto_judge')

    expect(fetchMock.mock.calls[0]?.[0]).toBe('/api/v1/dashboard/gate/mode')
    const init = fetchMock.mock.calls[0]?.[1] as RequestInit
    expect(init.method).toBe('POST')
    expect(JSON.parse(String(init.body))).toEqual({ mode: 'auto_judge' })
    expect(result).toMatchObject({
      recovery_status: 'completed',
      recovery_error: null,
      started: 1,
      queued: 1,
    })
  })

  it.each([
    {
      label: 'partial owner recovery',
      requestedMode: 'auto_judge' as const,
      response: {
        ...completedResponse,
        recovery_status: 'partial',
        recovery_failure_count: 1,
        recovery_failures: [{
          keeper_name: 'keeper-a',
          approval_id: 'approval-a',
          operator_detail: 'worker unavailable',
        }],
        recovery_blockers: [{
          keeper_name: 'keeper-a',
          kind: 'start_failed',
          approval_ids: ['approval-a'],
          reason: 'worker unavailable',
        }],
      },
    },
    {
      label: 'completed recovery with a blocked owner',
      requestedMode: 'auto_judge' as const,
      response: {
        ...completedResponse,
        started: 0,
        recovery_blockers: [{
          keeper_name: 'keeper-b',
          kind: 'owner_at_capacity',
          approval_ids: ['approval-b'],
          reason: null,
        }],
      },
    },
    {
      label: 'failed recovery',
      requestedMode: 'auto_judge' as const,
      response: {
        ...completedResponse,
        recovery_status: 'failed',
        recovery_error: 'judge worker unavailable',
        started: 0,
        queued: 0,
      },
    },
    {
      label: 'always allow with a waiting outside-text review',
      requestedMode: 'always_allow' as const,
      response: { ...completedResponse, mode: 'always_allow' },
    },
    {
      label: 'manual mode without recovery',
      requestedMode: 'manual' as const,
      response: {
        ...completedResponse,
        mode: 'manual',
        recovery_status: 'not_requested',
        recovery_error: null,
        started: 0,
        queued: 0,
        replaced_read_error: 'replaced invalid persisted mode',
      },
    },
  ])('decodes $label', async ({ requestedMode, response }) => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify(response), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    ))

    await expect(setGateMode(requestedMode)).resolves.toMatchObject(response)
  })

  it.each([
    ['non-object', null],
    ['unsuccessful envelope', { ...completedResponse, ok: false }],
    ['requested mode mismatch', { ...completedResponse, mode: 'manual' }],
    ['unknown recovery status', { ...completedResponse, recovery_status: 'pending' }],
    ['completed recovery with error', { ...completedResponse, recovery_error: 'unexpected' }],
    ['failed recovery without error', {
      ...completedResponse,
      recovery_status: 'failed',
      started: 0,
      queued: 0,
    }],
    ['partial recovery without owner failure', {
      ...completedResponse,
      recovery_status: 'partial',
    }],
    ['owner failure count mismatch', {
      ...completedResponse,
      recovery_status: 'partial',
      recovery_failure_count: 1,
    }],
    ['owner failure with unknown field', {
      ...completedResponse,
      recovery_status: 'partial',
      recovery_failure_count: 1,
      recovery_failures: [{
        keeper_name: 'keeper-a',
        approval_id: null,
        operator_detail: 'queue unavailable',
        extra: true,
      }],
    }],
    ['blocker with unknown kind', {
      ...completedResponse,
      recovery_blockers: [{
        keeper_name: 'keeper-a',
        kind: 'fifo_head',
        approval_ids: [],
        reason: null,
      }],
    }],
    ['start_failed blocker without reason', {
      ...completedResponse,
      recovery_blockers: [{
        keeper_name: 'keeper-a',
        kind: 'start_failed',
        approval_ids: ['approval-a'],
        reason: null,
      }],
    }],
    ['missing recovery_blockers', (() => {
      const { recovery_blockers: _omitted, ...rest } = completedResponse
      return rest
    })()],
    ['negative count', { ...completedResponse, started: -1 }],
    ['non-zero not-requested outcome', {
      ...completedResponse,
      recovery_status: 'not_requested',
    }],
    ['unknown field', { ...completedResponse, legacy_status: 'ok' }],
  ])('rejects protocol drift: %s', async (_label, response) => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(
      new Response(JSON.stringify(response), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    ))

    await expect(setGateMode('auto_judge')).rejects.toMatchObject({
      name: 'ApiRequestError',
      errorCode: 'protocol_drift',
    })
  })
})

describe('runtime.toml raw config API', () => {
  function isUnknownRecord(value: unknown): value is Record<string, unknown> {
    return typeof value === 'object' && value !== null && !Array.isArray(value)
  }

  function applicationRecord(payload: Record<string, unknown>): Record<string, unknown> {
    if (!isUnknownRecord(payload.application)) {
      throw new Error('committed fixture application is not an object')
    }
    return payload.application
  }

  function committedPayload(payload: Record<string, unknown>): Record<string, unknown> {
    const application = isUnknownRecord(payload.application) ? payload.application : {}
    const sourceRevision = 'a'.repeat(64)
    return {
      ...payload,
      source_revision: sourceRevision,
      state: 'committed',
      commit: {
        source_revision: sourceRevision,
        order: '7',
        durability: 'durable',
        durability_detail: null,
        warnings: [],
        ignored_legacy_keys: [],
      },
      application: {
        operation: 'test_write',
        routing: { status: 'applied', requires_restart: false, applied_at: null },
        keeper_overlay: {
          status: 'not_configured',
          requires_restart: false,
          applied_at: null,
          configured_count: 0,
          pending_keys: [],
          applied_keys: [],
          preempted_keys: [],
        },
        exact_output_registry: { status: 'applied', requires_restart: false },
        ...application,
        skills: {
          state: 'published',
          input_source_revision: sourceRevision,
          snapshot_revision: 'skill-snapshot-revision',
          catalog_revision: 'skill-catalog-revision',
          config_state: 'configured',
        },
      },
    }
  }

  it('fetches and normalizes the raw runtime.toml source via Query.runtimeConfigRaw', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        data: {
          runtimeConfigRaw: {
            path: '/tmp/.masc/config/runtime.toml',
            sourceText: '[runtime]\ndefault = "runpod_mtp.qwen"\n',
            sourceRevision: 'a'.repeat(64),
          },
        },
      }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await fetchRuntimeTomlConfig()

    const url = new URL(String(fetchMock.mock.calls[0]?.[0]), 'http://localhost')
    expect(url.pathname).toBe('/graphql')
    expect(url.searchParams.get('operationName')).toBe('dashboardRuntimeConfigRawQuery')
    expect(result.path).toBe('/tmp/.masc/config/runtime.toml')
    expect(result.file_name).toBe('runtime.toml')
    expect(result.source_text).toContain('[runtime]')
    expect(result.source_revision).toBe('a'.repeat(64))
  })

  it('posts the full raw TOML source through source_text', async () => {
    const sourceText = '[runtime]\ndefault = "openai.gpt"\n'
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify(committedPayload({
        ok: true,
        path: '/tmp/.masc/config/runtime.toml',
        file_name: 'runtime.toml',
        source_text: sourceText,
        application: {
          operation: 'raw_save',
          routing: { status: 'applied', requires_restart: false, applied_at: '2026-08-11T00:00:00Z' },
          keeper_overlay: {
            status: 'pending_restart',
            requires_restart: true,
            applied_at: null,
            configured_count: 1,
            pending_keys: ['turn.temperature'],
            applied_keys: [],
            preempted_keys: [],
          },
        },
      })), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const result = await saveRuntimeTomlConfig(sourceText, 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })

    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(url).toBe('/api/v1/runtime/config/raw')
    expect(init.method).toBe('POST')
    expect(JSON.parse(init.body as string)).toEqual({ source_text: sourceText, expected_source_revision: 'a'.repeat(64), expected_source_path: '/synthetic/runtime.toml' })
    expect(result.application?.routing.status).toBe('applied')
    expect(result.application?.keeper_overlay.status).toBe('pending_restart')
    expect(result.state).toBe('committed')
    expect(result.commit).toEqual({
      source_revision: 'a'.repeat(64),
      order: '7',
      durability: 'durable',
        durability_detail: null,
      warnings: [],
      ignored_legacy_keys: [],
    })
    expect(result.application.skills).toMatchObject({
      state: 'published',
      snapshot_revision: 'skill-snapshot-revision',
      catalog_revision: 'skill-catalog-revision',
    })
    expect(result.source_text).toBe(sourceText)
  })

  it('rejects a write response that drops the Skill application receipt', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({
      ok: true,
      state: 'committed',
      path: '/tmp/.masc/config/runtime.toml',
      source_text: '[runtime]\n',
      source_revision: 'a'.repeat(64),
      commit: {
        source_revision: 'a'.repeat(64),
        order: '8',
        durability: 'durable',
        durability_detail: null,
        warnings: [],
        ignored_legacy_keys: [],
      },
      application: {
        operation: 'raw_save',
        routing: { status: 'applied', requires_restart: false, applied_at: null },
        keeper_overlay: {
          status: 'not_configured',
          requires_restart: false,
          applied_at: null,
          configured_count: 0,
          pending_keys: [],
          applied_keys: [],
          preempted_keys: [],
        },
      },
    }), { status: 200, headers: { 'Content-Type': 'application/json' } })))

    await expect(saveRuntimeTomlConfig('[runtime]\n', 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })).rejects.toThrow(/적용 영수증/)
  })

  it.each([
    [{ status: 'unpublished', requires_restart: false, reason: 'verifier_exact has no usable slot' }, 'unpublished'],
    [{ status: 'unpublished', requires_restart: false, reason: null }, 'unpublished'],
    [{ status: 'kept', requires_restart: false, next_boot_publishes: false, reason: 'catalog read failed' }, 'kept'],
    [{ status: 'kept', requires_restart: false, reason: 'catalog read failed' }, undefined],
    [{ status: 'applied', requires_restart: false }, 'applied'],
    [{ status: 'applied', requires_restart: false, targets: 'runtime_bindings' }, undefined],
    [{ status: 'kept', requires_restart: false }, undefined],
    [{ status: 'applied', requires_restart: true }, undefined],
    [{ status: 'unpublished', requires_restart: false }, undefined],
    [{ status: 'future', requires_restart: false }, undefined],
  ] as const)(
    'decodes the exact-output registry row %o only when status and restart agree',
    async (exactOutputRegistry, expected) => {
      const payload = committedPayload({
        ok: true,
        path: '/tmp/.masc/config/runtime.toml',
        file_name: 'runtime.toml',
        source_text: '[runtime]\n',
        application: { exact_output_registry: exactOutputRegistry },
      })
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify(payload), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })))

      if (expected === undefined) {
        await expect(saveRuntimeTomlConfig('[runtime]\n', 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })).rejects.toThrow(/적용 영수증/)
      } else {
        const result = await saveRuntimeTomlConfig('[runtime]\n', 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })
        expect(result.application.exact_output_registry.status).toBe(expected)
      }
    },
  )

  it.each(['routing', 'keeper_overlay', 'exact_output_registry'] as const)(
    'rejects a committed write response without %s application evidence',
    async (missingField) => {
      const payload = committedPayload({
        ok: true,
        path: '/tmp/.masc/config/runtime.toml',
        file_name: 'runtime.toml',
        source_text: '[runtime]\n',
      })
      const application = applicationRecord(payload)
      delete application[missingField]
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify(payload), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })))

      await expect(saveRuntimeTomlConfig('[runtime]\n', 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })).rejects.toThrow(/적용 영수증/)
    },
  )

  it.each([
    {
      label: 'published source revision',
      skills: {
        state: 'published',
        input_source_revision: 'different-source-revision',
        snapshot_revision: 'skill-snapshot-revision',
        catalog_revision: 'skill-catalog-revision',
        config_state: 'configured',
      },
    },
    {
      label: 'superseded commit order',
      skills: { state: 'superseded', commit_order: '6', applied_order: '9' },
    },
    {
      label: 'retired source revision',
      skills: { state: 'workspace_retired', input_source_revision: null },
    },
    {
      label: 'open config state',
      skills: {
        state: 'published',
        input_source_revision: 'a'.repeat(64),
        snapshot_revision: 'skill-snapshot-revision',
        catalog_revision: 'skill-catalog-revision',
        config_state: 'future',
      },
    },
  ])('rejects a causally or structurally inconsistent $label receipt', async ({ skills }) => {
    const payload = committedPayload({
      ok: true,
      path: '/tmp/.masc/config/runtime.toml',
      file_name: 'runtime.toml',
      source_text: '[runtime]\n',
    })
    const application = applicationRecord(payload)
    application.skills = skills
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify(payload), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    })))

    await expect(saveRuntimeTomlConfig('[runtime]\n', 'a'.repeat(64), { expectedSourcePath: '/synthetic/runtime.toml' })).rejects.toThrow(/적용 영수증/)
  })

  it('rechecks workspace admission before sending a preview', async () => {
    const fetchMock = vi.fn(); vi.stubGlobal('fetch', fetchMock)
    await expect(previewRuntimeTomlConfig('[runtime]\n', {
      beforeDispatch: () => { throw new Error('workspace changed') },
    })).rejects.toThrow('workspace changed')
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('previews Keeper setting validation before raw save', async () => {
    const sourceText = '[keeper_settings]\nschema_version = 1\n[turn]\ntemperatur = 0.4\n'
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({
        ok: true,
        can_save: false,
        validation: {
          valid: false,
          schema_version: 1,
          current_schema_version: 1,
          forward_schema: false,
          issues: [{
            key: 'turn.temperatur',
            kind: 'unknown_key',
            severity: 'error',
            detail: 'unknown Keeper runtime setting',
          }],
        },
        keeper_setting_schema: { authority: 'Keeper_runtime_setting_registry' },
      }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const preview = await previewRuntimeTomlConfig(sourceText)

    expect(fetchMock.mock.calls[0]?.[0]).toBe('/api/v1/runtime/config/raw/preview')
    expect(preview.can_save).toBe(false)
    expect(preview.validation.issues[0]?.kind).toBe('unknown_key')
  })
})
