import { describe, expect, it } from 'vitest'
import { checkedPromptRecord, checkedReading, historyCacheReader, rememberCacheCheck } from './prompt-cache-checks'
import { PROMPT_CAPTURE_SCHEMA, type PromptCapture, type PromptCaptureIndexEntry } from './prompt-capture-wire'
import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import {
  buildTurnCacheHitSeries,
  computeTurnCacheHit,
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
  indexTurnCacheHitsByRef,
  measuredCacheCounts,
  turnCacheHitPillTone,
} from './turn-cache-hit'

function makeRecord(overrides: Partial<TurnRecordEntry> = {}): TurnRecordEntry {
  return {
    keeper: 'code-reviewer',
    agent_name: 'keeper-code-reviewer-agent',
    turn_ref: 'trace-1#10',
    turn_ref_status: 'unique',
    trace_id: 'trace-1',
    absolute_turn: 10,
    ts: 1_800_000_000,
    turn_kind: 'direct',
    usage_scope: 'per_request',
    input_provenance: 'measured_request',
    runtime_profile: 'anthropic.claude-sonnet',
    request_runtime_profile: 'anthropic.claude-sonnet',
    request_body_bytes: 12_000,
    input_components: null,
    response_observed_model_input: null,
    execution_ids: [],
    input_tokens: 100_000,
    output_tokens: 2_500,
    cache_read_input_tokens: 80_000,
    cache_creation_input_tokens: 10_000,
    request_latency_ms: 1240,
    blocks: [],
    request_observations: [],
    raw_trace_run_ref: null,
    ...overrides,
  }
}

const A = 'a'.repeat(64)
const B = 'b'.repeat(64)
const settled = {
  state: 'measured', scope: 'client_turn', runtime_id: 'anthropic.claude-sonnet',
  input_tokens: 100, cache_read_input_tokens: 80, cache_creation_input_tokens: 0,
} as const

type Reading = Pick<PromptCapture, 'client_cache' | 'request_cache'>
function comparison(
  id: string | undefined, listed: Reading = { client_cache: settled }, detail: Reading = listed,
): [PromptCaptureIndexEntry, PromptCapture] {
  const common = {
    turn_ref: 'trace-1#10', trace_id: 'trace-1', absolute_turn: 10, captured_at: 1_799_999_999,
    capture_id: id, blocks: [], assembled_bytes: 0,
  }
  return [
    { ...common, ...listed, block_count: 0, total_block_bytes: 0, has_assembled: false,
      system_prompt_bytes: 0, has_system_prompt: false },
    { ...common, ...detail, schema: PROMPT_CAPTURE_SCHEMA, keeper: 'code-reviewer', assembled: null,
      system_prompt: null, system_prompt_partition: null },
  ]
}

function disputed(id?: string) {
  return comparison(id, { client_cache: { ...settled, cache_read_input_tokens: 100 } }, { client_cache: settled })
}

describe('turn-cache-hit', () => {
  it('retains the timestamp of a disputed turn without contributing a point or weight', () => {
    const dispute = makeRecord({ cache_read_input_tokens: 100_000, cache_creation_input_tokens: 0 })
    const next = makeRecord({ turn_ref: 'trace-2#10', trace_id: 'trace-2', ts: dispute.ts + 1 })
    const checks = rememberCacheCheck(new Map(), ...disputed())
    const records = [dispute, next]
    const series = buildTurnCacheHitSeries(records, historyCacheReader(records, null, checks))
    expect(series.data).toEqual([[dispute.ts, next.ts], [null, 80]])
    expect(series.averages).toEqual([{ scope: 'per_request', sampleCount: 1, avgHitPct: 80 }])
  })

  it.each([
    { label: 'impossible reads', client_cache: { ...settled, cache_read_input_tokens: 101 } },
    { label: 'overlapping writes', client_cache: { ...settled, cache_creation_input_tokens: 21 } },
    { label: 'unknown runtime', client_cache: { ...settled, runtime_id: ' ' } },
    { label: 'negative exclusions', client_cache: { ...settled, excluded_attempts: -1 } },
    { label: 'first request exceeds total', client_cache: { ...settled,
      first_request: { input_tokens: 90, cache_read_input_tokens: 81 } } },
    { label: 'no room for second request', request_cache: {
      ...settled, scope: 'request_series' as const, request_count: 2, first_request: settled,
    } },
  ])('keeps a dispute when both observations report $label', ({ label: _label, ...reading }) => {
    const initial = rememberCacheCheck(new Map(), ...disputed(A))
    const [index, body] = comparison(A, reading)
    const checks = rememberCacheCheck(initial, index, body)
    const record = makeRecord({ cache_read_input_tokens: 100_000, cache_creation_input_tokens: 0 })
    expect(checkedReading(index, body, index.turn_ref, checks)?.state).toBe('measurement_conflict')
    expect(checkedReading(index, null, index.turn_ref, checks)?.state).toBe('measurement_conflict')
    const read = historyCacheReader([record], [index], checks)
    expect(read(record)).toBeNull()
    expect(buildTurnCacheHitSeries([record], read).averages).toEqual([])
    const [valid, corrected] = comparison(A)
    const restored = rememberCacheCheck(checks, valid, corrected)
    // The old 100% request exceeds this corrected aggregate. Only a
    // request that fits the actual settlement is eligible again.
    expect(historyCacheReader([record], [valid], restored)(record)).toBeNull()
    const fits = makeRecord({ input_tokens: 100, cache_read_input_tokens: 80, cache_creation_input_tokens: 0 })
    expect(historyCacheReader([fits], [valid], restored)(fits)?.hitPct).toBe(80)
  })

  it('does not pick an attempt by order, counter presence, or recency on an uncaptured turn', () => {
    const older = makeRecord({ prompt_capture_id: A })
    const newer = makeRecord({ prompt_capture_id: B, ts: older.ts + 1, cache_read_input_tokens: 0 })
    const empty = makeRecord({ usage_scope: 'unavailable', cache_read_input_tokens: undefined })
    const good = makeRecord({ turn_ref: 'trace-2#10', trace_id: 'trace-2' })
    for (const attempts of [[older, newer], [newer, older], [older, empty], [empty, newer, older]]) {
      const records = [...attempts, good]
      const rows = records.map(record => ({ record, diff_vs_prev: null }))
      const chat = indexTurnCacheHitsByRef(rows)
      const read = historyCacheReader(records, null, new Map())
      expect(chat.get(good.turn_ref)?.hitPct).toBe(80)
      expect(read(good)?.hitPct).toBe(80)
      expect(chat.has(older.turn_ref)).toBe(false)
      for (const record of attempts) expect(read(record)).toBeNull()
      expect(checkedPromptRecord(null, rows.slice(0, -1), new Map()).link).toBe('ambiguous')
    }
    const [index] = comparison(B, {})
    const captured = historyCacheReader([older, newer], [index], new Map())
    expect(captured(older)).toBeNull()
    expect(captured(newer)?.hitPct).toBe(0)
  })

  it.each(['duplicate', 'unverified'] as const)('honors a %s receipt even with only one row on this page', issue => {
    const record = makeRecord({ prompt_capture_id: A, prompt_capture_issue: issue })
    const rows = [{ record, diff_vs_prev: null }]
    expect(indexTurnCacheHitsByRef(rows).has(record.turn_ref)).toBe(false)
    expect(historyCacheReader([record], null, new Map())(record)).toBeNull()
    expect(checkedPromptRecord(null, rows, new Map()).row).toBeNull()
  })

  it.each(['multiple', 'unverified', undefined] as const)(
    'never treats one visible row as proof of a unique turn (%s)', status => {
      const record = makeRecord({
        turn_ref_status: status, prompt_capture_id: A, cache_read_input_tokens: 100_000, cache_creation_input_tokens: 0,
      })
      const good = makeRecord({ turn_ref: 'trace-2#10', trace_id: 'trace-2' })
      const rows = [record, good].map(record => ({ record, diff_vs_prev: null }))
      const chat = indexTurnCacheHitsByRef(rows)
      expect(chat.has(record.turn_ref)).toBe(false)
      expect(chat.get(good.turn_ref)?.hitPct).toBe(80)
      const standalone = historyCacheReader([record, good], null, new Map())
      expect(standalone(record)).toBeNull()
      expect(standalone(good)?.hitPct).toBe(80)

      // Receipt A is unique even when another retained attempt used B.
      const [index] = comparison(A, {})
      expect(checkedPromptRecord(index, [rows[0]!], new Map()).link).toBe('exact')
      expect(historyCacheReader([record], [index], new Map())(record)?.hitPct).toBe(100)
      const legacy = { ...record, prompt_capture_id: undefined }
      expect(checkedPromptRecord(index, [{ record: legacy }], new Map()).row).toBeNull()
    },
  )

  it('does not chart an earlier positive request after a measured zero settlement', () => {
    const [entry, body] = comparison(A, {
      client_cache: { ...settled, input_tokens: 0, cache_read_input_tokens: 0 },
    })
    const prior = rememberCacheCheck(new Map(), ...disputed(A))
    const checks = rememberCacheCheck(prior, entry, body)
    expect(checkedReading(entry, body, entry.turn_ref, checks)?.state).toBe('paired')
    const record = makeRecord()
    expect(historyCacheReader([record], [entry], checks)(record)).toBeNull()
  })

  it('keeps disputes by preparation while accepting a separately receipted turn total', () => {
    const [a, aBody] = comparison(A)
    const [b, bBody] = comparison(B)
    const initial = rememberCacheCheck(new Map(), ...disputed(A))
    const checks = rememberCacheCheck(initial, b, bBody)
    const exact = makeRecord({
      usage_scope: 'turn_total', prompt_capture_id: B,
      input_tokens: 100, cache_read_input_tokens: 80, cache_creation_input_tokens: 0,
    })
    const legacy = makeRecord()
    const read = historyCacheReader([exact, legacy], [b], checks)
    expect(read(exact)?.hitPct).toBe(80)
    expect(read(legacy)).toBeNull()
    expect(checkedPromptRecord(b, [{ record: legacy }], checks).row).toBeNull()
    expect(buildTurnCacheHitSeries([exact], read).averages)
      .toEqual([{ scope: 'turn_total', sampleCount: 1, avgHitPct: 80 }])
    expect(checkedReading(a, null, a.turn_ref, checks)?.state).toBe('measurement_conflict')

    const both = rememberCacheCheck(checks, ...disputed(B))
    const correctedA = rememberCacheCheck(both, a, aBody)
    expect(historyCacheReader([exact], [b], correctedA)(exact)).toBeNull()
    expect(checkedReading(b, null, b.turn_ref, correctedA)?.state).toBe('measurement_conflict')
    const correctedB = rememberCacheCheck(correctedA, b, bBody)
    expect(historyCacheReader([exact], [b], correctedB)(exact)?.hitPct).toBe(80)
  })

  it('computes honest per-turn cache hit for per_request and turn_total, including providers omitting cache_creation', () => {
    const reqHit = computeTurnCacheHit(makeRecord())
    expect(reqHit).toEqual({
      hitPct: 80,
      scope: 'per_request',
      cacheRead: 80_000,
      cacheCreate: 10_000,
      uncachedInput: 10_000,
      inputTokens: 100_000,
      outputTokens: 2_500,
      latencyMs: 1240,
    })
    expect(formatTurnCacheHitChipLabel(reqHit!)).toContain('80%')
    expect(formatTurnCacheHitTooltip(reqHit!)).toContain('80%')
    expect(formatTurnCacheHitTooltip(reqHit!)).toContain('Read 80,000 / Input 100,000')

    // Official-client turn_total (Claude Code / Codex) reports weighted cache hit across sub-requests
    const turnTotalHit = computeTurnCacheHit(makeRecord({
      usage_scope: 'turn_total',
      input_provenance: undefined,
      input_tokens: 200_000,
      cache_read_input_tokens: 150_000,
      cache_creation_input_tokens: undefined,
    }))
    expect(turnTotalHit).toMatchObject({
      hitPct: 75,
      scope: 'turn_total',
      cacheRead: 150_000,
      cacheCreate: null,
      uncachedInput: null,
      inputTokens: 200_000,
    })
    expect(formatTurnCacheHitChipLabel(turnTotalHit!)).toBe('Cache 75% · 턴')
    expect(formatTurnCacheHitTooltip(turnTotalHit!)).toContain('75%')
  })

  it('keeps partial hits distinct from both endpoints in the timeline and weighted series', () => {
    const partial = makeRecord({ input_tokens: 187_087, cache_read_input_tokens: 186_601, cache_creation_input_tokens: 0 })
    const high = makeRecord({ input_tokens: 100_000, cache_read_input_tokens: 99_999, cache_creation_input_tokens: 0 })
    const low = makeRecord({ input_tokens: 100_000, cache_read_input_tokens: 1 })
    const full = makeRecord({ input_tokens: 100_000, cache_read_input_tokens: 100_000, cache_creation_input_tokens: 0 })
    const hit = computeTurnCacheHit(partial)!
    expect(hit.hitPct).toBeCloseTo(99.74023, 5)
    expect(hit.uncachedInput).toBe(486)
    expect(formatTurnCacheHitChipLabel(hit)).toContain('99.74%')
    expect(formatTurnCacheHitTooltip(computeTurnCacheHit(high)!)).toContain('>99.99%')
    expect(formatTurnCacheHitChipLabel(computeTurnCacheHit(low)!)).toContain('<0.01%')
    expect(formatTurnCacheHitChipLabel(computeTurnCacheHit(full)!)).toContain('100%')
    const series = buildTurnCacheHitSeries([partial, high, full])
    expect(series.data[1]?.[0]).toBe(hit.hitPct)
    expect(series.averages[0]?.avgHitPct).toBeLessThan(100)
    expect(series.averages[0]?.avgHitPct).toBeGreaterThan(hit.hitPct)
  })

  it('retains reported zero counts without inventing a ratio or missing writes', () => {
    const zero = makeRecord({ input_tokens: 0, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 })
    expect(measuredCacheCounts(zero)?.uncachedInput).toBe(0)
    expect(computeTurnCacheHit(zero)).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ cache_creation_input_tokens: undefined, output_tokens: undefined })))
      .toMatchObject({ hitPct: 80, cacheCreate: null, uncachedInput: null, outputTokens: null })
    expect(computeTurnCacheHit(makeRecord({ input_tokens: undefined }))).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ cache_read_input_tokens: 1.5 }))).toBeNull()
  })

  it('returns null for cumulative/unavailable scopes, zero input, missing cache_read, or contradictory counts', () => {
    expect(computeTurnCacheHit(null)).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ usage_scope: 'conversation_cumulative' }))).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ usage_scope: 'unavailable' }))).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ input_tokens: 0, cache_read_input_tokens: 0 }))).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ cache_read_input_tokens: undefined }))).toBeNull()
    expect(computeTurnCacheHit(makeRecord({ cache_creation_input_tokens: -1 }))).toBeNull()
    // Contradictory: cache_read exceeds input
    expect(computeTurnCacheHit(makeRecord({ input_tokens: 50_000, cache_read_input_tokens: 60_000 }))).toBeNull()
    // Contradictory: cache_read + cache_create exceeds input
    expect(computeTurnCacheHit(makeRecord({
      input_tokens: 50_000,
      cache_read_input_tokens: 40_000,
      cache_creation_input_tokens: 20_000,
    }))).toBeNull()
  })

  it('only pairs cache reads with measured input, including explicit zero reads', () => {
    const recorded = makeRecord({ cache_read_input_tokens: 0, cache_creation_input_tokens: undefined })
    const other = (['context_estimate', 'agent_held_context'] as const).flatMap(input_provenance =>
      (['per_request', 'turn_total'] as const).map(usage_scope =>
        makeRecord({ usage_scope, input_provenance, input_tokens: 200_000 })))
    other.push(makeRecord({ input_provenance: undefined }))
    for (const r of other) expect(computeTurnCacheHit(r)).toBeNull()
    expect(computeTurnCacheHit(recorded)?.hitPct).toBe(0)
    const series = buildTurnCacheHitSeries([recorded, ...other])
    expect(series.averages).toEqual([{ scope: 'per_request', sampleCount: 1, avgHitPct: 0 }])
  })

  it('classifies tone bands and builds 60-turn cache hit series with weighted average', () => {
    expect(turnCacheHitPillTone(85)).toBe('ok')
    expect(turnCacheHitPillTone(70)).toBe('ok')
    expect(turnCacheHitPillTone(50)).toBe('info')
    expect(turnCacheHitPillTone(12)).toBe('warn')

    const built = buildTurnCacheHitSeries([
      makeRecord({ absolute_turn: 2, ts: 1_800_000_200, input_tokens: 100_000, cache_read_input_tokens: 90_000, cache_creation_input_tokens: 0 }),
      makeRecord({ absolute_turn: 1, ts: 1_800_000_100, input_tokens: 100_000, cache_read_input_tokens: 50_000, cache_creation_input_tokens: 0 }),
      makeRecord({ absolute_turn: 3, ts: 1_800_000_300, usage_scope: 'unavailable', cache_read_input_tokens: undefined }),
      makeRecord({ absolute_turn: 0, ts: 0, input_tokens: 100_000, cache_read_input_tokens: 10_000 }),
    ])
    expect(built.data).toEqual([
      [1_800_000_100, 1_800_000_200, 1_800_000_300],
      [50, 90, null],
    ])
    expect(built.averages).toEqual([{ scope: 'per_request', sampleCount: 2, avgHitPct: 70 }])

    // Post-reset turns (lower absolute_turn with newer ts) stay chronologically ordered,
    // duplicate timestamps are nudged strictly ascending, and every scope aggregates
    // the cache-read and inclusive-input totals before dividing.
    const mixed = buildTurnCacheHitSeries([
      makeRecord({ absolute_turn: 99, ts: 1_800_000_100, usage_scope: 'per_request', input_tokens: 10_000, cache_read_input_tokens: 2_000, cache_creation_input_tokens: 0 }),
      makeRecord({ absolute_turn: 1, ts: 1_800_000_200, usage_scope: 'turn_total', input_provenance: undefined, input_tokens: 1_000_000, cache_read_input_tokens: 800_000, cache_creation_input_tokens: undefined }),
      makeRecord({ absolute_turn: 2, ts: 1_800_000_200, usage_scope: 'turn_total', input_tokens: 1_000_000, cache_read_input_tokens: 800_000, cache_creation_input_tokens: undefined }),
    ])
    expect(mixed.data[0]).toEqual([1_800_000_100, 1_800_000_200, 1_800_000_200.001])
    expect(mixed.data[1]).toEqual([20, 80, 80])
    expect(mixed.averages).toEqual([
      { scope: 'per_request', sampleCount: 1, avgHitPct: 20 },
      { scope: 'turn_total', sampleCount: 2, avgHitPct: 80 },
    ])

    const rounding = buildTurnCacheHitSeries([
      makeRecord({ absolute_turn: 1, ts: 1_800_000_100, input_tokens: 1, cache_read_input_tokens: 1, cache_creation_input_tokens: 0 }),
      makeRecord({ absolute_turn: 2, ts: 1_800_000_200, input_tokens: 8, cache_read_input_tokens: 1, cache_creation_input_tokens: 0 }),
    ])
    expect(rounding.data[1]).toEqual([100, 12.5])
    expect(rounding.averages[0]?.avgHitPct).toBeCloseTo(22.22222222, 7)

    expect(buildTurnCacheHitSeries([
      makeRecord({ usage_scope: 'conversation_cumulative' }),
    ])).toEqual({ data: [[], []], averages: [] })

    const indexed = indexTurnCacheHitsByRef([
      { diff_vs_prev: null, record: makeRecord({ turn_ref: 'trace-1#10', cache_read_input_tokens: 82_000 }) },
      { diff_vs_prev: null, record: makeRecord({ turn_ref: 'trace-1#11', usage_scope: 'unavailable' }) },
    ])
    expect(indexed.get('trace-1#10')?.hitPct).toBe(82)
    expect(indexed.has('trace-1#11')).toBe(false)
  })
})
