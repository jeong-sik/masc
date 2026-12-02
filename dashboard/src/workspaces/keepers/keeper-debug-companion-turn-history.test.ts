// @vitest-environment jsdom

import { html } from 'htm/preact'
import { fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { PROMPT_CAPTURE_INDEX_SCHEMA, PROMPT_CAPTURE_SCHEMA } from './prompt-capture-wire'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const SHA_A = 'a'.repeat(64)
const SHA_B = 'b'.repeat(64)

const makeCapture = (turn: number, text: string) => ({
  schema: PROMPT_CAPTURE_SCHEMA,
  keeper: 'albini',
  turn_ref: `trace-cmp#${turn}`,
  trace_id: 'trace-cmp',
  absolute_turn: turn,
  captured_at: 1_790_000_000 + turn * 60,
  blocks: [{ id: 'dynamic_context', bytes: text.length, sha256: turn % 2 === 1 ? SHA_B : SHA_A, destination: 'extra_context', text }],
  assembled: text,
  assembled_bytes: text.length,
  system_prompt: null,
  system_prompt_partition: null,
})

const makeIndex = (turns: readonly number[]) => ({
  schema: PROMPT_CAPTURE_INDEX_SCHEMA,
  keeper: 'albini',
  count: turns.length,
  skipped_rows: 0,
  entries: turns.map((turn) => ({
    turn_ref: `trace-cmp#${turn}`,
    trace_id: 'trace-cmp',
    absolute_turn: turn,
    captured_at: 1_790_000_000 + turn * 60,
    block_count: 1,
    total_block_bytes: 10,
    assembled_bytes: 10,
    has_assembled: true,
    system_prompt_bytes: 0,
    has_system_prompt: false,
    blocks: [{ id: 'dynamic_context', bytes: 10, sha256: turn % 2 === 1 ? SHA_B : SHA_A, destination: 'extra_context' }],
  })),
})

const makeProviderManifest = (turn: number) => ({
  dashboard_surface: '/api/v1/keepers/:name/provider-input',
  schema: 'masc.provider-input-manifest.v1',
  keeper: 'albini',
  trace_id: 'trace-cmp',
  absolute_turn: turn,
  turn_ref: `trace-cmp#${turn}`,
  runtime_profile: 'local',
  captured_at: 1_790_000_000 + turn * 60,
  wire: {
    phase: 'Pre_dispatch_serialization',
    capture_id: `cap-${turn}`,
    provider: 'anthropic',
    model: `claude-turn-${turn}`,
    http_codec: 'messages',
    stream: true,
    body_bytes: turn * 1000,
    body_sha256: SHA_A,
  },
  parts: [{ index: 0, kind: 'message', role: 'user', bytes: 40, sha256: SHA_A }],
})

const emptyTurnRecords = () => ({
  keeper: 'albini',
  count: 0,
  skipped_rows: 0,
  source: 'turn_record',
  producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
  durable_store: '.masc/keepers/albini/turn-records',
  dashboard_surface: '/api/v1/keepers/:name/turn-records',
  freshness_slo_s: 300,
  live_turn_in_progress: false,
  live_turn_started_at_unix: null,
  live_turn_last_progress_at_unix: null,
  latest_ts_unix: null,
  latest_ts_iso: null,
  latest_age_s: null,
  health: 'ok',
  stale_reason: null,
  memory_os: {
    keeper: 'albini',
    snapshot_store: '.masc/keepers/albini.memory-current.json',
    recall_enabled: true,
    revision: 0,
    updated_at: null,
    update_source: null,
    read_errors: [],
    facts: { shown: 0, current: 0, items: [] },
    change: { added: [], removed: [], retained: 0, invalidated: [] },
  },
  entries: [],
})

describe('KeeperDebugCompanion multi-turn prompt & provider history', () => {
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      canTokenRead: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
    }
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('loads /prompt-captures + /prompt-capture instead of /last-prompt and switches historical turns', async () => {
    const requested: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([9, 8]))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%239')) return jsonResponse(makeCapture(9, 'turn-9-ctx'))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%238')) return jsonResponse(makeCapture(8, 'turn-8-ctx'))
      if (url.includes('/provider-input?turn_ref=trace-cmp%239')) return jsonResponse(makeProviderManifest(9))
      if (url.includes('/provider-input?turn_ref=trace-cmp%238')) return jsonResponse(makeProviderManifest(8))
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'none', history: [] })
      if (url.includes('/memory-os-internals')) return jsonResponse({ compaction: { epoch_count: 1 } })
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: 'Context' }))

    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #9'))
    expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-9')
    expect(requested.some((u) => u.includes('/last-prompt'))).toBe(false)

    const select = view.getByTestId('companion-turn-select') as HTMLSelectElement
    select.value = 'trace-cmp#8'
    fireEvent(select, new Event('change', { bubbles: true }))

    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #8'))
    await waitFor(() => expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-8'))
    view.unmount()
  })

  it('auto-follows a newer turn when returning to Context without an explicit user selection', async () => {
    let availableTurns: number[] = [9, 8]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex(availableTurns))
      const capMatch = url.match(/prompt-capture\?turn_ref=trace-cmp%23(\d+)/)
      if (capMatch) {
        const n = Number(capMatch[1])
        return jsonResponse(makeCapture(n, `turn-${n}-ctx`))
      }
      const piMatch = url.match(/provider-input\?turn_ref=trace-cmp%23(\d+)/)
      if (piMatch) return jsonResponse(makeProviderManifest(Number(piMatch[1])))
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'none', history: [] })
      if (url.includes('/memory-os-internals')) return jsonResponse({ compaction: { epoch_count: 1 } })
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: 'Context' }))
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #9'))
    expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-9')

    // Switch to Trace while turn #10 lands, then return to Context -> must follow #10.
    fireEvent.click(view.getByRole('tab', { name: 'Trace' }))
    availableTurns = [10, 9, 8]
    fireEvent.click(view.getByRole('tab', { name: 'Context' }))

    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #10'))
    await waitFor(() => expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-10'))
    expect((view.getByTestId('companion-turn-select') as HTMLSelectElement).value).toBe('trace-cmp#10')
    view.unmount()
  })

  it('clears previous turn prompt and provider summaries when switching to a turn whose read fails with 500', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([9, 8]))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%239')) return jsonResponse(makeCapture(9, 'turn-9-ctx'))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%238')) return jsonResponse({ error: 'store unavailable' }, 503)
      if (url.includes('/provider-input?turn_ref=trace-cmp%239')) return jsonResponse(makeProviderManifest(9))
      if (url.includes('/provider-input?turn_ref=trace-cmp%238')) return jsonResponse({ error: 'internal error' }, 500)
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'none', history: [] })
      if (url.includes('/memory-os-internals')) return jsonResponse({ compaction: { epoch_count: 1 } })
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: 'Context' }))
    await waitFor(() => expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-9'))

    const select = view.getByTestId('companion-turn-select') as HTMLSelectElement
    select.value = 'trace-cmp#8'
    fireEvent(select, new Event('change', { bubbles: true }))

    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('Provider 입력'))
    expect(view.queryByTestId('companion-provider-summary')).toBeNull()
    expect(view.queryByTestId('companion-prompt-summary')).toBeNull()
    expect(view.container.textContent).not.toContain('claude-turn-9')
    view.unmount()
  })

  it('sorts newer trace-reset turns (lower absolute_turn, newer timestamp) ahead of older high-numbered traces', async () => {
    const oldTraceRow = {
      record: {
        keeper: 'albini',
        agent_name: 'keeper-albini-agent',
        turn_kind: 'autonomous',
        request_observations: [],
        raw_trace_run_ref: null,
        trace_id: 'trace-old',
        absolute_turn: 50,
        turn_ref: 'trace-old#50',
        ts: 1_790_000_100,
        runtime_profile: 'local',
        selected_model: 'claude-turn-50',
        finish_reason: 'completed',
        execution_ids: ['exec-50'],
        blocks: [],
        input_components: [],
        request_runtime_profile: null,
        request_body_bytes: null,
        usage_scope: 'per_request',
        response_observed_model_input: null,
        transmitted_atoms: null,
        total_atoms: null,
        model_input_measurement: null,
        model_input_front: null,
      },
      diff_vs_prev: null,
    }
    const newTraceIndex = {
      schema: PROMPT_CAPTURE_INDEX_SCHEMA,
      keeper: 'albini',
      count: 1,
      skipped_rows: 0,
      entries: [
        {
          turn_ref: 'trace-new#1',
          trace_id: 'trace-new',
          absolute_turn: 1,
          captured_at: 1_790_000_900,
          block_count: 1,
          total_block_bytes: 12,
          assembled_bytes: 12,
          has_assembled: true,
          system_prompt_bytes: 0,
          has_system_prompt: false,
          blocks: [{ id: 'dynamic_context', bytes: 12, sha256: SHA_B, destination: 'extra_context' }],
        },
      ],
    }
    const newTraceCapture = {
      ...makeCapture(1, 'trace-new-ctx'),
      turn_ref: 'trace-new#1',
      trace_id: 'trace-new',
      captured_at: 1_790_000_900,
    }
    const newTraceProvider = {
      ...makeProviderManifest(1),
      turn_ref: 'trace-new#1',
      trace_id: 'trace-new',
      captured_at: 1_790_000_900,
    }

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/prompt-captures')) return jsonResponse(newTraceIndex)
      if (url.includes('/prompt-capture?turn_ref=trace-new%231')) return jsonResponse(newTraceCapture)
      if (url.includes('/provider-input?turn_ref=trace-new%231')) return jsonResponse(newTraceProvider)
      if (url.includes('/turn-records')) {
        return jsonResponse({
          ...emptyTurnRecords(),
          count: 1,
          latest_ts_unix: 1_790_000_100,
          latest_ts_iso: new Date(1_790_000_100 * 1000).toISOString().replace('.000Z', 'Z'),
          latest_age_s: 10,
          entries: [oldTraceRow],
        })
      }
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'none', history: [] })
      if (url.includes('/memory-os-internals')) return jsonResponse({ compaction: { epoch_count: 1 } })
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: 'Context' }))

    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #1'))
    const select = view.getByTestId('companion-turn-select') as HTMLSelectElement
    const optionValues = Array.from(select.options).map((o) => o.value)
    expect(optionValues).toEqual(['trace-new#1', 'trace-old#50'])
    expect(select.value).toBe('trace-new#1')
    view.unmount()
  })
})
