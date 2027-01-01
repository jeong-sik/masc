import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

export function emptyTurnRecords(keeper = 'albini') {
  return {
    keeper,
    count: 0,
    skipped_rows: 0,
    source: 'turn_record',
    producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
    durable_store: `.masc/keepers/${keeper}/turn-records`,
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
    memory_os: {
      keeper,
      snapshot_store: `.masc/keepers/${keeper}.memory-current.json`,
      recall_enabled: true,
      revision: 0,
      updated_at: null,
      update_source: null,
      read_errors: [],
      facts: { shown: 0, current: 0, items: [] },
      change: { added: [], removed: [], retained: 0, invalidated: [] },
    },
    entries: [],
  }
}

export function measuredTurns(keeper = 'albini') {
  const writerRow = JSON.parse(readFileSync(
    resolve(import.meta.dirname, '../api/fixtures/turn-record-writer.jsonl'), 'utf8',
  ).split('\n')[0]!) as Record<string, unknown>
  const entries = [7, 6].map(turn => ({
    diff_vs_prev: null,
    record: {
      ...writerRow, keeper, turn_ref_status: 'unique' as const, trace_id: 'trace-one', absolute_turn: turn,
      turn_ref: `trace-one#${turn}`, ts: 1_800_000_000 + turn,
      runtime_profile: 'runtime-a', selected_model: 'example-model', context_window: 400_000, provider_context_window: 380_000,
      request_runtime_profile: null, request_body_bytes: null, request_observations: [], input_components: null,
      transmitted_atoms: null, model_input_measurement: null, model_input_front: null, response_observed_model_input: null,
      usage_scope: 'per_request', input_provenance: 'measured_request',
      input_tokens: 187_087, output_tokens: 294, cache_read_input_tokens: turn === 7 ? 186_601 : 0,
      cache_creation_input_tokens: turn === 7 ? 0 : undefined,
      // The last request carried no recall. The first-round capture did.
      blocks: [],
    },
  }))
  const ts = entries[0]!.record.ts
  return {
    ...emptyTurnRecords(keeper), count: entries.length, entries, health: 'ok', stale_reason: null,
    latest_ts_unix: ts, latest_ts_iso: new Date(ts * 1000).toISOString().replace('.000Z', 'Z'), latest_age_s: 0,
  }
}
