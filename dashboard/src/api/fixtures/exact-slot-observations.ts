// Synthetic wire fixtures for the frozen historical binding/current route boundary.
export function slotObservation(overrides: Record<string, unknown> = {}) {
  return { slot_id: 'A', lane_key: 'board_attention_exact', binding: ['Http', httpBinding('https://old.invalid/v1/responses')],
    call_id: 'call-A', flow_id: 'flow-1', visit_ordinal: 0, plan_fingerprint: 'a'.repeat(64),
    request_body_sha256: 'b'.repeat(64), catalog_generation: 'generation-1',
    catalog_evidence: 'c'.repeat(64), target_identity: 'd'.repeat(64),
    phase: ['Terminal'], generation_dispatched: true, started_at: 10, finished_at: 11,
    outcome: ['Execution_failed', ['Provider_refused', { http_status: 429, refusal: ['Rate_limited'] }]],
    ...overrides }
}
export function httpBinding(endpoint: string) {
  return { provider_id: 'provider-1', model_id: 'model-1', provider_kind: 'openai_compat', endpoint }
}
