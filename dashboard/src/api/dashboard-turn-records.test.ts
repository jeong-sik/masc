import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { TURN_USAGE_SCOPES, decodeTurnRecordsResponse } from './dashboard-turn-records'

function payload(...entries: { record: Record<string, unknown>; diff_vs_prev: null }[]) {
  return {
    keeper: 'sangsu',
    count: entries.length,
    skipped_rows: 0,
    source: 'turn_record',
    producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
    durable_store: '.masc/keepers/sangsu/turn-records',
    dashboard_surface: '/api/v1/keepers/:name/turn-records',
    freshness_slo_s: 300,
    live_turn_in_progress: false,
    live_turn_started_at_unix: null,
    live_turn_last_progress_at_unix: null,
    latest_ts_unix: 1_700_000_000,
    latest_ts_iso: '2023-11-14T22:13:20Z',
    latest_age_s: 10,
    health: 'ok',
    stale_reason: null,
    memory_os: {
      keeper: 'sangsu',
      snapshot_store: '.masc/keepers/sangsu.memory-current.json',
      recall_enabled: true,
      revision: 0,
      updated_at: null,
      update_source: null,
      read_errors: [],
      facts: { shown: 0, current: 0, items: [] },
      change: { added: [], removed: [], retained: 0, invalidated: [] },
    },
    entries,
  }
}

// Unmodified rows emitted by Keeper_turn_record_writer.write on eefb26c6,
// then read from its temporary Dated_jsonl store. Synthetic fixture only:
// the marker is not evidence that a tool blob was stored or retrieved.
const writerRows: Record<string, unknown>[] = readFileSync(
  resolve(__dirname, 'fixtures/turn-record-writer.jsonl'),
  'utf8',
).trim().split('\n').map(line => JSON.parse(line) as Record<string, unknown>)

// Only the surrounding HTTP metadata is synthetic; record is unchanged.
function writerPayload(record: Record<string, unknown>) {
  const raw = payload({ record, diff_vs_prev: null })
  raw.keeper = String(record.keeper)
  raw.durable_store = `.masc/keepers/${raw.keeper}/turn-records`
  raw.latest_ts_unix = Number(record.ts)
  raw.latest_ts_iso = new Date(Math.floor(raw.latest_ts_unix) * 1000).toISOString().replace('.000Z', 'Z')
  raw.memory_os.keeper = raw.keeper
  raw.memory_os.snapshot_store = `.masc/keepers/${raw.keeper}.memory-current.json`
  return raw
}

describe('keeper turn record response', () => {
  it('distinguishes an absent, unavailable and issued preparation and rejects malformed IDs', () => {
    const read = (link: Record<string, unknown>) =>
      decodeTurnRecordsResponse(writerPayload({ ...writerRows[0]!, ...link }))?.entries[0]?.record
    expect(read({})).not.toHaveProperty('turn_ref_status')
    for (const state of ['unique', 'multiple', 'unverified']) {
      expect(read({ turn_ref_status: state })?.turn_ref_status).toBe(state)
    }
    for (const value of [null, 1, false, 'once', {}, ['unique']]) {
      expect(read({ turn_ref_status: value })).toBeUndefined()
    }
    expect(read({})).not.toHaveProperty('prompt_capture_id')
    expect(read({ prompt_capture_id: null })?.prompt_capture_id).toBeNull()
    const id = 'a'.repeat(64)
    expect(read({ prompt_capture_id: id })?.prompt_capture_id).toBe(id)
    for (const issue of ['duplicate', 'unverified']) {
      expect(read({ prompt_capture_id: id, prompt_capture_issue: issue })?.prompt_capture_issue).toBe(issue)
      expect(read({ prompt_capture_issue: issue })).toBeUndefined()
    }
    expect(read({ prompt_capture_id: id, prompt_capture_issue: false })).toBeUndefined()
    for (const value of ['', id.toUpperCase(), id.slice(1), 0, false, {}, [id]]) {
      expect(read({ prompt_capture_id: value })).toBeUndefined()
    }
  })

  it('accepts exactly the usage scopes covered by the shared writer fixture', () => {
    // The OCaml codec test pins this fixture to the generated Runtime_usage_scope.all.
    expect(new Set(TURN_USAGE_SCOPES)).toEqual(new Set(writerRows.map(row => row.usage_scope)))
  })

  it.each(writerRows)('accepts the actual writer row with usage scope $usage_scope', record => {
    const raw = writerPayload(record)
    const response = decodeTurnRecordsResponse(raw)!
    expect(response.entries).toHaveLength(1)
    expect(response.entries[0]?.record).toMatchObject({
      turn_ref: record.turn_ref,
      usage_scope: record.usage_scope,
    })
    expect(response.entries[0]?.record.tool_surface_ref).toBe(record.tool_surface_ref)
    expect(response.entries[0]?.record.response_observed_model_input)
      .toEqual(record.response_observed_model_input)
    expect(response.entries[0]?.record).not.toHaveProperty('generation')
  })

  it.each([0, 4])('accepts a start from the handoff list that carried %i atoms', transmitted_atoms => {
    const response_observed_model_input = {
      runtime_profile: 'vibe_acp',
      transmitted_atoms,
      model_input_measurement: 'durable_shape',
      model_input_front: { kind: 'handoff_list' },
    }
    const raw = writerPayload({ ...writerRows[0], response_observed_model_input })
    const response = decodeTurnRecordsResponse(raw)!
    expect(response.entries[0]?.record.response_observed_model_input)
      .toEqual(response_observed_model_input)
  })

  it('accepts turn records carrying a closed causal_origin and rejects malformed ones', () => {
    const withCausalOrigin = writerPayload({
      ...writerRows[0],
      causal_origin: {
        kind: 'delegated_turn',
        parent_keeper: 'leader',
        origin_turn_ref: 'trace-parent#5',
        operation_id: 'kmsg-1',
      },
    })
    const decoded = decodeTurnRecordsResponse(withCausalOrigin)
    expect(decoded).not.toBeNull()
    expect(decoded?.entries).toHaveLength(1)
    expect(decoded?.entries[0]?.record.turn_ref).toBe(writerRows[0]?.turn_ref)

    const withInvalidKind = writerPayload({
      ...writerRows[0],
      causal_origin: { kind: 'unknown_trigger' },
    })
    expect(decodeTurnRecordsResponse(withInvalidKind)).toBeNull()
  })

  it('surfaces a current-only window containing only incompatible rows', () => {
    const response = decodeTurnRecordsResponse({
      ...payload(),
      skipped_rows: 12,
      latest_ts_unix: null,
      latest_ts_iso: null,
      latest_age_s: null,
      health: 'incompatible',
      stale_reason: 'incompatible_rows',
    })!

    expect(response).toMatchObject({
      count: 0,
      skipped_rows: 12,
      health: 'incompatible',
      stale_reason: 'incompatible_rows',
      entries: [],
    })
  })
})

describe('turn-records health: live vs ok (masc#28720)', () => {
  it("accepts a keeper's first turn: live with no records yet", () => {
    const response = decodeTurnRecordsResponse({
      ...payload(),
      latest_ts_unix: null,
      latest_ts_iso: null,
      latest_age_s: null,
      live_turn_in_progress: true,
      live_turn_started_at_unix: 1_700_000_100,
      live_turn_last_progress_at_unix: 1_700_000_200,
      health: 'live',
    })!
    expect(response.health).toBe('live')
    expect(response.entries.length).toBe(0)
  })
})
