import { describe, expect, it } from 'vitest'
import { parseSlotMatrix, parseSlotObservations } from './exact-slot-observations'
import { httpBinding, slotMatrix, slotObservation, slotState } from './fixtures/exact-slot-observations'

describe('passive exact-slot observations', () => {
  it('retains usage on the rejected attempt and distinguishes zero from an absent report', () => {
    const usage = { input_tokens: 17, output_tokens: 4, cache_creation_input_tokens: 0, cache_read_input_tokens: 3 }
    const state = parseSlotObservations({ state: 'available', observations: [
      slotObservation({ outcome: ['Semantic_rejected'], usage }),
      slotObservation({ slot_id: 'B', call_id: 'call-B', outcome: ['Accepted'],
        usage: { ...usage, input_tokens: 0, output_tokens: 0, cache_read_input_tokens: 0, cost_usd: 0 } }),
      slotObservation({ slot_id: 'C', call_id: 'call-C' }),
      slotObservation({ slot_id: 'D', call_id: 'call-D', usage: { ...usage, output_tokens: -1 } }),
    ] })
    if (state.state !== 'available') throw new Error('expected all four recorded visits')
    expect(state.observations.map(visit => visit.slotId)).toEqual(['A', 'B', 'C', 'D'])
    expect(state.observations.map(visit => visit.usage)).toEqual([
      { inputTokens: 17, outputTokens: 4, cacheCreationInputTokens: 0, cacheReadInputTokens: 3 },
      { inputTokens: 0, outputTokens: 0, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, costUsd: 0 },
      null,
      null,
    ])
    for (const bad of [{ call_id: null, usage }, { generation_dispatched: false, usage }]) {
      expect(parseSlotObservations({ state: 'available', observations: [slotObservation(bad)] }).state).toBe('unavailable')
    }
  })

  it('keeps predecessor refusal and successor acceptance with their original bindings and times', () => {
    const state = parseSlotMatrix(slotMatrix(), 0, 'board_attention_exact')
    expect(state.state).toBe('available')
    if (state.state !== 'available') throw new Error('fixture should decode')
    const [a, b, unknown, cli] = state.slots
    expect(a?.currentBinding?.endpoint).toBe('https://new.invalid/v1/responses')
    expect(a?.lastFailure?.observation.binding).toMatchObject({ kind: 'http',
      value: { endpoint: 'https://old.invalid/v1/responses' } })
    expect(a?.lastFailure?.observation.outcome).toEqual({ kind: 'execution_failed',
      cause: 'Provider_refused / Rate_limited', httpStatus: 429 })
    expect(a?.lastFailure?.observation.startedAt).toBe(10)
    expect(b?.lastSuccess?.observation.outcome.kind).toBe('accepted')
    expect(b?.lastSuccess?.observation.startedAt).toBe(12)
    expect(unknown?.lastObservation).toBeNull()
    expect(cli?.slotId).toBe(a?.slotId)
    expect(cli?.transport).toBe('official_client')
  })
  it('keeps missing metadata unknown and isolates unreadable metadata', () => {
    expect(parseSlotObservations(undefined)).toEqual({ state: 'unobserved' })
    expect(parseSlotMatrix(undefined, undefined, undefined)).toEqual({ state: 'unobserved' })
    expect(parseSlotObservations({ state: 'available', observations: [{}] }).state).toBe('unavailable')
    expect(parseSlotMatrix([slotState({ ordering_scope: 'run_started_at' })], 0, 'board_attention_exact').state).toBe('unavailable')
  })
  it('refuses dated success/failure with no measured return and mismatched slot provenance', () => {
    const undated = { run_id: 'run', observation: slotObservation({ started_at: null, finished_at: null }) }
    expect(parseSlotMatrix([slotState({ last_failure: undated })], 0, 'board_attention_exact').state).toBe('unavailable')
    const other = { run_id: 'run', observation: slotObservation({ slot_id: 'other' }) }
    expect(parseSlotMatrix([slotState({ last_observation: other })], 0, 'board_attention_exact').state).toBe('unavailable')
    const otherOwner = { run_id: 'run', observation: slotObservation({ lane_key: 'other-installation/grade' }) }
    expect(parseSlotMatrix([slotState({ last_observation: otherOwner })], 0, 'board_attention_exact').state).toBe('unavailable')
    expect(parseSlotMatrix([slotState()], 0, 'other-installation/grade').state).toBe('unavailable')
    expect(parseSlotMatrix([slotState(), slotState()], 0, 'board_attention_exact').state).toBe('unavailable')
  })
  it('never exposes credentials from an invalid endpoint through the decoder error', () => {
    const state = parseSlotObservations({ state: 'available', observations: [slotObservation({
      binding: ['Http', httpBinding('https://user:secret@host.invalid/path?token=secret#secret')],
    })] })
    expect(state.state).toBe('unavailable')
    expect(JSON.stringify(state)).not.toContain('secret')
  })
  it('decodes a slot the walk passed while every seat was held', () => {
    const state = parseSlotObservations({ state: 'available', observations: [slotObservation({
      started_at: null, finished_at: null, call_id: null, phase: ['Prepared'], generation_dispatched: false,
      outcome: ['Admission_rejected', ['Seats_full']] })] })
    expect(state).toMatchObject({ state: 'available',
      observations: [{ outcome: { kind: 'admission_rejected', cause: 'Seats_full' } }] })
  })
  it('keeps the call that answered when an official-client slot rested until a stated time', () => {
    const rested = (until: number) => slotObservation({
      slot_id: 'cli', binding: ['Official_client'], call_id: null, flow_id: null, visit_ordinal: null,
      phase: ['Prepared'], generation_dispatched: false, started_at: null, finished_at: null,
      outcome: ['Cli_failed', { runtime_id: 'cli', cause: ['Held', { until }] }] })
    const read = (until: number) => parseSlotObservations({ state: 'available',
      observations: [rested(until), slotObservation({ slot_id: 'B', outcome: ['Accepted'] })] })
    expect(read(1_800_000_000.5)).toMatchObject({ state: 'available', observations: [
      { slotId: 'cli', generationDispatched: false, outcome: { kind: 'cli_failed', cause: 'Held' } },
      { slotId: 'B', outcome: { kind: 'accepted' } }] })
    expect(read(0).state).toBe('unavailable')
  })
  it('decodes a connection that did not open apart from a network failure after sending', () => {
    const failure = (cause: unknown[]) => parseSlotObservations({ state: 'available', observations: [
      slotObservation({ outcome: ['Execution_failed', ['Completion_failed', { sent: false, cause }]] })] })
    expect(failure(['Connection_not_opened', ['Dns_failure']])).toMatchObject({ state: 'available',
      observations: [{ outcome: { kind: 'execution_failed', cause: 'Completion_failed / Connection_not_opened / Dns_failure' } }] })
    expect(failure(['Network_failure', ['Connection_reset']])).toMatchObject({ state: 'available',
      observations: [{ outcome: { cause: 'Completion_failed / Network_failure / Connection_reset' } }] })
    expect(failure(['Connection_not_opened', ['Not_a_kind']]).state).toBe('unavailable')
  })
  it('decodes official-client causes without treating client invocation as a provider address', () => {
    const state = parseSlotObservations({ state: 'available', observations: [slotObservation({
      binding: ['Official_client'], outcome: ['Cli_failed', { runtime_id: 'A',
        cause: ['Native_failed', ['Codex']] }],
    })] })
    expect(state).toMatchObject({ state: 'available', observations: [{ binding: { kind: 'official_client' },
      outcome: { kind: 'cli_failed', cause: 'Native_failed / Codex' } }] })
  })
  it('decodes a connect that found no route as its own network failure', () => {
    const state = parseSlotObservations({ state: 'available', observations: [slotObservation({
      outcome: ['Execution_failed', ['Completion_failed', { sent: false,
        cause: ['Network_failure', ['Unreachable']] }]],
    })] })
    expect(state).toMatchObject({ state: 'available', observations: [{
      outcome: { kind: 'execution_failed', cause: 'Completion_failed / Network_failure / Unreachable' } }] })
  })
})
