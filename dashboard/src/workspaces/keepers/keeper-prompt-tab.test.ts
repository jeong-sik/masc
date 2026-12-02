// @vitest-environment jsdom

import { html } from 'htm/preact'
import { render } from 'preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { KeeperPromptTab, KeeperPromptView } from './keeper-prompt-tab'
import { PROMPT_CAPTURE_INDEX_SCHEMA, PROMPT_CAPTURE_SCHEMA, PROMPT_DIFF_SCHEMA } from './prompt-capture-wire'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

const SYSTEM_7 = 'write well.\n\n\ngoal-v2.\n'
const SYSTEM_6 = 'write well.\n\n\ngoal-v1.\n'

const span = (source: unknown, bytes: number) => ({
  source, offset: 0, bytes, sha256: 'a'.repeat(64), subpartition: { status: 'not_applicable' },
})

const sysPartition = (sha: string) => ({
  carrier: 'system_prompt',
  scope: 'canonical_issued_system_prompt_before_transport_projection',
  partition: {
    schema: 'masc.logical-context-partition.v2',
    scope: 'assembled_raw_utf8_before_message_or_ipc_encoding',
    bytes: 23,
    sha256: sha,
    spans: [
      span({ kind: 'unattributed', reason: 'existing_prefix' }, 12),
      span({ kind: 'unattributed', reason: 'separator' }, 2),
      span({ kind: 'block', block: 'active_goals' }, 9),
    ],
  },
})

const capture7 = (overrides: Record<string, unknown> = {}) => ({
  schema: PROMPT_CAPTURE_SCHEMA,
  keeper: 'albini',
  turn_ref: 'trace-one#7',
  dashboard_surface: '/api/v1/keepers/:name/prompt-capture',
  captured_at: 1_788_220_100.125,
  trace_id: 'trace-one',
  absolute_turn: 7,
  blocks: [
    { id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt', text: 'write well.\n' },
    { id: 'active_goals', bytes: 9, sha256: 'b'.repeat(64), destination: 'system_prompt', text: 'goal-v2.\n' },
    { id: 'memory_os_recall', bytes: 14, sha256: 'c'.repeat(64), destination: 'extra_context', text: 'recalled fact\n' },
    { id: 'dynamic_context', bytes: 5, sha256: 'd'.repeat(64), destination: 'extra_context', text: 'now.\n' },
  ],
  assembled: 'recalled fact\nnow.\n',
  assembled_bytes: 19,
  system_prompt: SYSTEM_7,
  system_prompt_partition: sysPartition('b'.repeat(64)),
  ...overrides,
})

const capture6 = () => ({
  schema: PROMPT_CAPTURE_SCHEMA,
  keeper: 'albini',
  turn_ref: 'trace-one#6',
  dashboard_surface: '/api/v1/keepers/:name/prompt-capture',
  captured_at: 1_788_220_000.125,
  trace_id: 'trace-one',
  absolute_turn: 6,
  blocks: [
    { id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt', text: 'write well.\n' },
    { id: 'active_goals', bytes: 9, sha256: 'e'.repeat(64), destination: 'system_prompt', text: 'goal-v1.\n' },
    { id: 'dynamic_context', bytes: 6, sha256: 'f'.repeat(64), destination: 'extra_context', text: 'then.\n' },
  ],
  assembled: 'then.\n',
  assembled_bytes: 6,
  system_prompt: SYSTEM_6,
  system_prompt_partition: sysPartition('e'.repeat(64)),
})

const indexTwoTurns = () => ({
  schema: PROMPT_CAPTURE_INDEX_SCHEMA,
  keeper: 'albini',
  count: 2,
  skipped_rows: 0,
  entries: [
    {
      turn_ref: 'trace-one#7',
      trace_id: 'trace-one',
      absolute_turn: 7,
      captured_at: 1_788_220_100.125,
      block_count: 4,
      total_block_bytes: 40,
      assembled_bytes: 19,
      has_assembled: true,
      system_prompt_bytes: 23,
      has_system_prompt: true,
      blocks: capture7().blocks.map((b) => ({ id: b.id, bytes: b.bytes, sha256: b.sha256, destination: b.destination })),
    },
    {
      turn_ref: 'trace-one#6',
      trace_id: 'trace-one',
      absolute_turn: 6,
      captured_at: 1_788_220_000.125,
      block_count: 3,
      total_block_bytes: 27,
      assembled_bytes: 6,
      has_assembled: true,
      system_prompt_bytes: 23,
      has_system_prompt: true,
      blocks: capture6().blocks.map((b) => ({ id: b.id, bytes: b.bytes, sha256: b.sha256, destination: b.destination })),
    },
  ],
})

const diff6To7 = {
  schema: PROMPT_DIFF_SCHEMA,
  keeper: 'albini',
  from_turn_ref: 'trace-one#6',
  to_turn_ref: 'trace-one#7',
  from_captured_at: 1_788_220_000.125,
  to_captured_at: 1_788_220_100.125,
  summary: {
    from_total_bytes: 27,
    to_total_bytes: 40,
    delta_bytes: 13,
    blocks_added: 1,
    blocks_removed: 0,
    blocks_changed: 2,
    blocks_unchanged: 1,
  },
  blocks: [
    { status: 'unchanged', id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt' },
    {
      status: 'changed',
      id: 'active_goals',
      from_bytes: 9,
      to_bytes: 9,
      delta_bytes: 0,
      from_sha256: 'e'.repeat(64),
      to_sha256: 'b'.repeat(64),
      from_destination: 'system_prompt',
      to_destination: 'system_prompt',
      added_lines: 1,
      removed_lines: 1,
      hunks: [
        {
          old_start: 1,
          old_count: 1,
          new_start: 1,
          new_count: 1,
          lines: [
            { kind: 'removed', old_line: 1, text: 'goal-v1.' },
            { kind: 'added', new_line: 1, text: 'goal-v2.' },
          ],
        },
      ],
    },
    {
      status: 'added',
      id: 'memory_os_recall',
      to_bytes: 14,
      to_sha256: 'c'.repeat(64),
      to_destination: 'extra_context',
      added_lines: 1,
      hunks: [
        {
          old_start: 0,
          old_count: 0,
          new_start: 1,
          new_count: 1,
          lines: [{ kind: 'added', new_line: 1, text: 'recalled fact' }],
        },
      ],
    },
    {
      status: 'changed',
      id: 'dynamic_context',
      from_bytes: 6,
      to_bytes: 5,
      delta_bytes: -1,
      from_sha256: 'f'.repeat(64),
      to_sha256: 'd'.repeat(64),
      from_destination: 'extra_context',
      to_destination: 'extra_context',
      added_lines: 1,
      removed_lines: 1,
      hunks: [
        {
          old_start: 1,
          old_count: 1,
          new_start: 1,
          new_count: 1,
          lines: [
            { kind: 'removed', old_line: 1, text: 'then.' },
            { kind: 'added', new_line: 1, text: 'now.' },
          ],
        },
      ],
    },
  ],
  system_prompt: { status: 'same', bytes: 23, sha256: 'b'.repeat(64) },
  assembled: { status: 'same', bytes: 19, sha256: 'c'.repeat(64) },
}

const manifest7 = {
  dashboard_surface: '/api/v1/keepers/:name/provider-input',
  schema: 'masc.provider-input-manifest.v1',
  keeper: 'albini',
  trace_id: 'trace-one',
  absolute_turn: 7,
  turn_ref: 'trace-one#7',
  runtime_profile: 'local',
  captured_at: 1_788_220_100.125,
  wire: {
    phase: 'Pre_dispatch_serialization',
    capture_id: 'capture-7',
    provider: 'openai-compatible',
    model: 'model-seven',
    http_codec: 'responses',
    stream: true,
    body_bytes: 8192,
    body_sha256: 'a'.repeat(64),
  },
  parts: [
    { index: 0, kind: 'system_prompt', bytes: new TextEncoder().encode(SYSTEM_7).length, sha256: 'b'.repeat(64) },
    { index: 1, kind: 'message', role: 'user', bytes: 42, sha256: 'c'.repeat(64) },
  ],
}

const partZeroAnswer = {
  dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
  schema: 'masc.provider-input-part.v1',
  keeper: 'albini',
  turn_ref: 'trace-one#7',
  part: manifest7.parts[0],
  text: SYSTEM_7,
}

const CAPTURES_INDEX = '/api/v1/keepers/albini/prompt-captures?limit=60'
const CAPTURE_7 = '/api/v1/keepers/albini/prompt-capture?turn_ref=trace-one%237'
const CAPTURE_6 = '/api/v1/keepers/albini/prompt-capture?turn_ref=trace-one%236'
const DIFF_6_7 = '/api/v1/keepers/albini/prompt-diff?from=trace-one%236&to=trace-one%237'
const PROVIDER_7 = '/api/v1/keepers/albini/provider-input?turn_ref=trace-one%237'
const PART_ZERO = '/api/v1/keepers/albini/provider-input/part?turn_ref=trace-one%237&index=0'

function makeTurnRecordRow(opts: {
  readonly turn: number
  readonly traceId?: string
  readonly ts: number
  readonly blocks?: readonly { readonly block: string; readonly bytes: number; readonly digest: string }[]
  readonly diffVsPrev?: {
    readonly added: readonly { readonly block: string; readonly bytes: number; readonly digest: string }[]
    readonly removed: readonly { readonly block: string; readonly bytes: number; readonly digest: string }[]
    readonly changed: readonly {
      readonly prev: { readonly block: string; readonly bytes: number; readonly digest: string }
      readonly next: { readonly block: string; readonly bytes: number; readonly digest: string }
    }[]
  } | null
}) {
  const traceId = opts.traceId ?? 'trace-one'
  return {
    record: {
      keeper: 'albini',
      agent_name: 'keeper-albini-agent',
      turn_kind: 'autonomous',
      request_observations: [],
      raw_trace_run_ref: null,
      trace_id: traceId,
      absolute_turn: opts.turn,
      turn_ref: `${traceId}#${opts.turn}`,
      ts: opts.ts,
      runtime_profile: 'local',
      selected_model: 'model-past',
      finish_reason: 'completed',
      execution_ids: [`exec-${opts.turn}`],
      blocks: opts.blocks ?? [],
      input_components: [],
      request_runtime_profile: null,
      request_body_bytes: null,
      usage_scope: 'per_request',
      response_observed_model_input: null,
      transmitted_atoms: null,
      total_atoms: null,
      model_input_measurement: null,
      model_input_front: null,
      input_tokens: 1200,
      output_tokens: 240,
      context_window: 10_000,
      request_latency_ms: 420,
    },
    diff_vs_prev: opts.diffVsPrev ?? null,
  }
}

function canonicalTurnRecords(entries: readonly ReturnType<typeof makeTurnRecordRow>[]) {
  const latestTs = entries[0]?.record.ts ?? null
  return {
    keeper: 'albini',
    count: entries.length,
    skipped_rows: 0,
    source: 'turn_record',
    producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
    durable_store: '.masc/keepers/albini/turn-records',
    dashboard_surface: '/api/v1/keepers/:name/turn-records',
    freshness_slo_s: 300,
    live_turn_in_progress: false,
    live_turn_started_at_unix: null,
    live_turn_last_progress_at_unix: null,
    latest_ts_unix: latestTs,
    latest_ts_iso: latestTs !== null ? new Date(Math.floor(latestTs) * 1000).toISOString().replace('.000Z', 'Z') : null,
    latest_age_s: latestTs !== null ? 10 : null,
    health: entries.length === 0 ? 'empty' : 'ok',
    stale_reason: entries.length === 0 ? 'no_entries' : null,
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
    entries,
  }
}

interface Answers {
  readonly index?: (url: string) => Response | Promise<Response>
  readonly capture7?: () => Response
  readonly capture6?: () => Response
  readonly diff?: () => Response
  readonly providerInput?: (url: string) => Response
  readonly partZero?: (url: string) => Response
  readonly turnRecords?: (url: string) => Response | Promise<Response>
}

function serve(answers: Answers = {}) {
  const {
    index = () => jsonResponse(indexTwoTurns()),
    capture7: cap7 = () => jsonResponse(capture7()),
    capture6: cap6 = () => jsonResponse(capture6()),
    diff = () => jsonResponse(diff6To7),
    providerInput = () => jsonResponse(manifest7),
    partZero = () => jsonResponse(partZeroAnswer),
    turnRecords = () => jsonResponse(canonicalTurnRecords([])),
  } = answers
  const reads: string[] = []
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    reads.push(url)
    if (url.startsWith('/api/v1/keepers/albini/prompt-captures?')) return index(url)
    if (url === CAPTURE_7) return cap7()
    if (url === CAPTURE_6) return cap6()
    if (url === DIFF_6_7) return diff()
    if (url.startsWith('/api/v1/keepers/albini/provider-input?')) return providerInput(url)
    if (url.startsWith('/api/v1/keepers/albini/provider-input/part?')) return partZero(url)
    if (url.startsWith('/api/v1/keepers/albini/turn-records')) return turnRecords(url)
    return jsonResponse({ error: 'not served' }, 404)
  }) as typeof fetch
  return { reads, count: (url: string) => reads.filter((r) => r === url).length }
}

describe('Keeper → Prompt Time-Machine', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: false,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
    }
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const mount = () => render(html`<${KeeperPromptTab} keeperName="albini" />`, container)
  const click = (selector: string) => {
    const el = container.querySelector<HTMLElement>(selector)
    expect(el).not.toBeNull()
    el!.click()
  }
  const textOf = (testid: string) => container.querySelector(`[data-testid="${testid}"]`)?.textContent ?? ''

  it('lists blocks in assembly order, lets operators scrub historical turns, and filters memory blocks', async () => {
    const server = serve()
    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(4))
    const titles = Array.from(container.querySelectorAll('[data-testid="keeper-prompt-block"] strong')).map((n) => n.textContent)
    expect(titles).toEqual(['1. Keeper 지시문', '2. 진행 중 Goal', '3. Memory 회상', '4. 턴 맥락'])
    const destinations = Array.from(container.querySelectorAll('[data-testid="keeper-prompt-block-destination"]')).map((n) => n.textContent?.trim())
    expect(destinations).toEqual(['→ System prompt', '→ System prompt', '→ 추가 맥락', '→ 추가 맥락'])
    expect(textOf('keeper-prompt-flow-system-blocks')).toContain('블록 2개')
    expect(textOf('keeper-prompt-flow-extra-blocks')).toContain('블록 2개')

    // Quick memory filter isolates memory_os_recall
    click('[data-testid="keeper-prompt-filter-memory"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(1)

    // Scrub to historical turn #6 via timeline chip
    click('[data-turn-ref="trace-one#6"]')
    await vi.waitFor(() => expect(server.reads).toContain(CAPTURE_6))
    click('[data-view="assembled"]')
    await flushUi()
    expect(container.querySelector('[data-testid="keeper-prompt-assembled"]')?.textContent).toBe('then.\n')
  })

  it('fetches and renders structural + line-level prompt diff on the diff tab', async () => {
    const server = serve()
    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))
    expect(server.reads).not.toContain(DIFF_6_7)

    click('[data-view="diff"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).not.toBeNull())
    expect(server.count(DIFF_6_7)).toBe(1)
    expect(textOf('keeper-prompt-diff-view')).toContain('goal-v1.')
    expect(textOf('keeper-prompt-diff-view')).toContain('goal-v2.')
    expect(textOf('keeper-prompt-diff-view')).toContain('recalled fact')
  })

  it('supports keyboard arrow scrubbing on the timeline listbox', async () => {
    const server = serve()
    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))
    const timeline = container.querySelector<HTMLElement>('[data-testid="keeper-prompt-timeline"]')!
    timeline.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
    await vi.waitFor(() => expect(server.reads).toContain(CAPTURE_6))
  })

  it('reads provider input parts lazily on open and retries after failure', async () => {
    let fail = true
    const server = serve({
      partZero: () => (fail ? jsonResponse({ error: 'blob store unavailable' }, 503) : jsonResponse(partZeroAnswer)),
    })
    mount()
    await vi.waitFor(() => expect(server.reads).toContain(PROVIDER_7))
    click('[data-view="provider"]')
    const first = await vi.waitFor(() => {
      const found = container.querySelector<HTMLDetailsElement>('[data-testid="keeper-prompt-part"]')
      expect(found).not.toBeNull()
      return found!
    })
    expect(server.reads).not.toContain(PART_ZERO)
    first.open = true
    await vi.waitFor(() => expect(first.querySelector('.ap-error')?.textContent).toContain('읽지 못했어요'))
    expect(server.count(PART_ZERO)).toBe(1)
    fail = false
    first.open = false
    await flushUi()
    first.open = true
    await vi.waitFor(() => expect(first.querySelector('pre')?.textContent).toBe(SYSTEM_7))
    expect(server.count(PART_ZERO)).toBe(2)
  })

  it('shows empty state when no turns are captured and surfaces decode errors loudly', async () => {
    serve({ index: () => jsonResponse({ schema: PROMPT_CAPTURE_INDEX_SCHEMA, keeper: 'albini', count: 0, skipped_rows: 0, entries: [] }) })
    mount()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).not.toBeNull())

    render(null, container)
    resourceCache.clearAll()
    serve({ capture7: () => jsonResponse(capture7({ blocks: [{ id: 'unknown_block', bytes: 1, text: 'x' }] })) })
    mount()
    await vi.waitFor(() => expect(container.querySelector('.ap-error[role="alert"]')?.textContent).toContain('프롬프트를 읽지 못했어요'))
    expect(container.querySelector('[data-testid="keeper-prompt-block"]')).toBeNull()
  })

  it('sends zero requests for a session without the admin permission', async () => {
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
      role: 'player',
      canTokenAdmin: false,
    }
    const server = serve()
    mount()
    await flushUi()
    expect(container.querySelector('[data-testid="keeper-prompt-admin-locked"]')).not.toBeNull()
    expect(server.reads).toEqual([])
  })

  it('renders turn-records timeline with diff chips when /prompt-captures returns 404 or empty without flashing not-captured', async () => {
    const pastRow5 = makeTurnRecordRow({
      turn: 5,
      ts: 1_788_219_500,
      blocks: [
        { block: 'keeper_instructions', bytes: 200, digest: '1'.repeat(64) },
        { block: 'memory_os_recall', bytes: 64, digest: '2'.repeat(64) },
        { block: 'dynamic_context', bytes: 90, digest: '3'.repeat(64) },
      ],
      diffVsPrev: {
        added: [{ block: 'memory_os_recall', bytes: 64, digest: '2'.repeat(64) }],
        removed: [{ block: 'operator_note', bytes: 18, digest: '4'.repeat(64) }],
        changed: [
          {
            prev: { block: 'dynamic_context', bytes: 80, digest: '5'.repeat(64) },
            next: { block: 'dynamic_context', bytes: 90, digest: '3'.repeat(64) },
          },
        ],
      },
    })
    const pastRow4 = makeTurnRecordRow({
      turn: 4,
      ts: 1_788_219_400,
      blocks: [
        { block: 'keeper_instructions', bytes: 200, digest: '1'.repeat(64) },
        { block: 'dynamic_context', bytes: 80, digest: '5'.repeat(64) },
      ],
      diffVsPrev: { added: [], removed: [], changed: [] },
    })

    // Case A: 404 not found from older server while /turn-records resolves asynchronously
    let releaseTurns!: () => void
    const turnsGate = new Promise<void>((resolve) => { releaseTurns = resolve })
    const server = serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: async () => {
        await turnsGate
        return jsonResponse(canonicalTurnRecords([pastRow5, pastRow4]))
      },
      providerInput: () => jsonResponse({ error: 'not found' }, 404),
    })
    mount()
    await vi.waitFor(() => expect(server.reads).toContain(CAPTURES_INDEX))
    // While /turn-records is still loading, must NOT prematurely show not-captured
    expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).toBeNull()

    releaseTurns()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))
    expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).toBeNull()

    const chips = container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')
    expect(chips[0]?.textContent).toContain('+1')
    expect(chips[0]?.textContent).toContain('-1')
    expect(chips[0]?.textContent).toContain('~1')
    expect(chips[1]?.textContent).toContain('동일')
    expect(textOf('keeper-prompt-context-strip')).toContain('1개 · 64 B')
    expect(container.querySelector('[data-testid="keeper-prompt-composition"]')).not.toBeNull()

    // Manual refresh must NOT send stray /prompt-capture calls for uncaptured turns
    const refreshBtn = container.querySelector<HTMLButtonElement>('.kp-card-head button')
    expect(refreshBtn).not.toBeNull()
    refreshBtn!.click()
    await flushUi(40)
    expect(server.reads.some((u) => u.includes('/prompt-capture?'))).toBe(false)

    // Case B: 200 empty entries from /prompt-captures + populated /turn-records
    render(null, container)
    resourceCache.clearAll()
    serve({
      index: () => jsonResponse({ schema: PROMPT_CAPTURE_INDEX_SCHEMA, keeper: 'albini', count: 0, skipped_rows: 0, entries: [] }),
      turnRecords: () => jsonResponse(canonicalTurnRecords([pastRow5])),
      providerInput: () => jsonResponse({ error: 'not found' }, 404),
    })
    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(1))
    expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).toBeNull()
  })

  it('supports pre-capture past turn blocks, filter coercion, complete diff fallback, system prompt restoration, and assembled jump', async () => {
    const pastRow5 = makeTurnRecordRow({
      turn: 5,
      ts: 1_788_219_500,
      blocks: [
        { block: 'keeper_instructions', bytes: 200, digest: '111111111111' + 'a'.repeat(52) },
        { block: 'memory_os_recall', bytes: 64, digest: '222222222222' + 'b'.repeat(52) },
        { block: 'dynamic_context', bytes: 90, digest: '333333333333' + 'c'.repeat(52) },
      ],
      diffVsPrev: {
        added: [{ block: 'memory_os_recall', bytes: 64, digest: '222222222222' + 'b'.repeat(52) }],
        removed: [{ block: 'operator_note', bytes: 18, digest: '444444444444' + 'd'.repeat(52) }],
        changed: [
          {
            prev: { block: 'dynamic_context', bytes: 80, digest: '555555555555' + 'e'.repeat(52) },
            next: { block: 'dynamic_context', bytes: 90, digest: '333333333333' + 'c'.repeat(52) },
          },
        ],
      },
    })
    const pastRow4 = makeTurnRecordRow({
      turn: 4,
      ts: 1_788_219_400,
      blocks: [{ block: 'keeper_instructions', bytes: 200, digest: '111111111111' + 'a'.repeat(52) }],
      diffVsPrev: { added: [], removed: [], changed: [] },
    })

    const SYSTEM_5 = 'Restored system prompt from provider input part #0.'
    const manifest5 = {
      ...manifest7,
      absolute_turn: 5,
      turn_ref: 'trace-one#5',
      captured_at: 1_788_219_500,
      parts: [
        { index: 0, kind: 'system_prompt', bytes: SYSTEM_5.length, sha256: '9'.repeat(64) },
        { index: 1, kind: 'message', role: 'user', bytes: 32, sha256: '8'.repeat(64) },
      ],
    }
    const part5Url = '/api/v1/keepers/albini/provider-input/part?turn_ref=trace-one%235&index=0'
    let failPart5 = true

    const server = serve({
      turnRecords: () => jsonResponse(canonicalTurnRecords([pastRow5, pastRow4])),
      providerInput: (url) => {
        if (url.includes('turn_ref=trace-one%235')) return jsonResponse(manifest5)
        if (url.includes('turn_ref=trace-one%234')) return jsonResponse({ error: 'no provider input' }, 404)
        return jsonResponse(manifest7)
      },
      partZero: (url) => {
        if (url === part5Url) {
          return failPart5
            ? jsonResponse({ error: 'part store busy' }, 503)
            : jsonResponse({
                dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
                schema: 'masc.provider-input-part.v1',
                keeper: 'albini',
                turn_ref: 'trace-one#5',
                part: manifest5.parts[0],
                text: SYSTEM_5,
              })
        }
        return jsonResponse(partZeroAnswer)
      },
    })

    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(4))

    // Select 'system' filter on captured turn #7, then scrub to uncaptured turn #5:
    // TurnRecordBlocks must coerce unsupported 'system' filter back to 'all'.
    const systemFilterBtn = Array.from(container.querySelectorAll<HTMLButtonElement>('.kpt-filter-pill')).find(
      (btn) => btn.textContent?.trim() === 'System prompt',
    )
    expect(systemFilterBtn).not.toBeUndefined()
    systemFilterBtn!.click()
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(2)

    click('[data-turn-ref="trace-one#5"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-record-block"]')).toHaveLength(3))
    expect(textOf('keeper-prompt-record-blocks')).toContain('111111111111')
    expect(textOf('keeper-prompt-record-blocks')).toContain('추가됨 +64 B')
    expect(textOf('keeper-prompt-record-blocks')).toContain('변경됨 +10 B')

    // Memory filter & changed filter on TurnRecordBlocks
    click('[data-testid="keeper-prompt-filter-memory"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-record-block"]')).toHaveLength(1)
    click('[data-testid="keeper-prompt-filter-changed"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-record-block"]')).toHaveLength(2)

    // Diff fallback renders added, removed, and changed cards
    click('[data-view="diff"]')
    await flushUi()
    const fallbackCards = container.querySelectorAll('[data-testid="keeper-prompt-diff-fallback-block"]')
    expect(Array.from(fallbackCards).map((el) => el.getAttribute('data-status'))).toEqual(['added', 'removed', 'changed'])
    expect(textOf('keeper-prompt-diff-fallback')).toContain('추가됨 +64 B')
    expect(textOf('keeper-prompt-diff-fallback')).toContain('제거됨 -18 B')
    expect(textOf('keeper-prompt-diff-fallback')).toContain('변경됨 80 B → 90 B (+10 B)')

    // Equal fallback message on turn #4 (all 3 arrays empty)
    click('[data-turn-ref="trace-one#4"]')
    await flushUi()
    expect(textOf('keeper-prompt-diff-fallback')).toContain('직전 턴과 모든 프롬프트 블록 다이제스트가 동일해요.')

    // System prompt restoration via /provider-input/part with failure + retry + cache hit
    click('[data-turn-ref="trace-one#5"]')
    click('[data-view="system"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-system-fallback-retry"]')).not.toBeNull())
    expect(server.count(part5Url)).toBe(1)

    failPart5 = false
    click('[data-testid="keeper-prompt-system-fallback-retry"]')
    await vi.waitFor(() => expect(textOf('keeper-prompt-system-fallback')).toBe(SYSTEM_5))
    expect(server.count(part5Url)).toBe(2)

    // Switching to #4 and back to #5 hits the local cache without re-fetching part #0
    click('[data-turn-ref="trace-one#4"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-system-fallback-absent"]')).not.toBeNull())
    click('[data-turn-ref="trace-one#5"]')
    await vi.waitFor(() => expect(textOf('keeper-prompt-system-fallback')).toBe(SYSTEM_5))
    expect(server.count(part5Url)).toBe(2)

    // Assembled tab shows uncaptured explanation and quick jump to Provider 요청
    click('[data-view="assembled"]')
    await flushUi()
    expect(container.querySelector('[data-testid="keeper-prompt-assembled-uncaptured"]')).not.toBeNull()
    click('[data-testid="keeper-prompt-open-provider"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-part"]')).toHaveLength(2))
  })

  it('expands past turn window across 60 -> 180 -> 500 via load-more button and hides at 500', async () => {
    const makeRows = (count: number) =>
      Array.from({ length: count }, (_, idx) =>
        makeTurnRecordRow({
          turn: 500 - idx,
          ts: 1_788_220_000 - idx * 10,
          blocks: [{ block: 'keeper_instructions', bytes: 100, digest: 'a'.repeat(64) }],
        }),
      )

    const server = serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: (url) => {
        const match = url.match(/limit=(\d+)/)
        const lim = match ? Number(match[1]) : 60
        return jsonResponse(canonicalTurnRecords(makeRows(lim)))
      },
      providerInput: () => jsonResponse({ error: 'not found' }, 404),
    })

    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60))
    expect(textOf('keeper-prompt-load-more')).toContain('180턴')
    expect(server.reads).toContain('/api/v1/keepers/albini/turn-records?limit=60')

    click('[data-testid="keeper-prompt-load-more"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(180))
    expect(textOf('keeper-prompt-load-more')).toContain('500턴')
    expect(server.reads).toContain('/api/v1/keepers/albini/prompt-captures?limit=180')
    expect(server.reads).toContain('/api/v1/keepers/albini/turn-records?limit=180')

    click('[data-testid="keeper-prompt-load-more"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(500))
    expect(server.reads).toContain('/api/v1/keepers/albini/prompt-captures?limit=500')
    expect(server.reads).toContain('/api/v1/keepers/albini/turn-records?limit=500')
    expect(container.querySelector('[data-testid="keeper-prompt-load-more"]')).toBeNull()
  })

  it('shows clear server-build diagnostic instead of ": not found" when both /prompt-captures 404s and turn-records are empty', async () => {
    serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: () => jsonResponse(canonicalTurnRecords([])),
    })
    mount()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).not.toBeNull())
    const text = textOf('keeper-prompt-not-captured').trim()
    expect(text).toBe('아직 조립한 턴이 없거나 실행 중인 서버 빌드가 /prompt-captures 경로를 지원하지 않아요.')
    expect(text).not.toContain(': not found')
  })

  it('retains loaded 60-turn captured timeline and nextLimit when expanding to 180 fails with 503, then recovers on retry', async () => {
    const makeCapturedIndex = (count: number) => ({
      schema: PROMPT_CAPTURE_INDEX_SCHEMA,
      keeper: 'albini',
      count,
      skipped_rows: 0,
      entries: Array.from({ length: count }, (_, idx) => {
        const turn = 200 - idx
        return {
          turn_ref: `trace-one#${turn}`,
          trace_id: 'trace-one',
          absolute_turn: turn,
          captured_at: 1_788_220_000 - idx * 10,
          block_count: 1,
          total_block_bytes: 12,
          assembled_bytes: 0,
          has_assembled: false,
          system_prompt_bytes: 12,
          has_system_prompt: true,
          blocks: [{ id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt' }],
        }
      }),
    })

    let fail180 = true
    const server = serve({
      index: (url) => {
        const match = url.match(/limit=(\d+)/)
        const lim = match ? Number(match[1]) : 60
        if (lim === 180 && fail180) return jsonResponse({ error: 'capture store overloaded' }, 503)
        return jsonResponse(makeCapturedIndex(lim))
      },
      turnRecords: () => jsonResponse(canonicalTurnRecords([])),
      providerInput: () => jsonResponse({ error: 'not found' }, 404),
    })

    mount()
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60))
    expect(textOf('keeper-prompt-load-more')).toContain('180턴')

    // Expanding 60 -> 180 fails with 503: must keep 60 turns, keep nextLimit (180), and show expand error
    click('[data-testid="keeper-prompt-load-more"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-expand-error"]')).not.toBeNull())
    expect(textOf('keeper-prompt-expand-error')).toContain('180턴')
    expect(textOf('keeper-prompt-expand-error')).toContain('capture store overloaded')
    expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60)
    expect(textOf('keeper-prompt-load-more')).toContain('180턴')

    // Retrying via Load More after 503 clears expands to 180 and clears expand error
    fail180 = false
    click('[data-testid="keeper-prompt-load-more"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(180))
    expect(container.querySelector('[data-testid="keeper-prompt-expand-error"]')).toBeNull()
    expect(textOf('keeper-prompt-load-more')).toContain('500턴')
    expect(server.count('/api/v1/keepers/albini/prompt-captures?limit=180')).toBe(2)
  })

  it('surfaces /turn-records 500 error instead of rendering false not-captured banner when /prompt-captures returns 404', async () => {
    serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: () => jsonResponse({ error: 'turn store crashed' }, 500),
    })

    mount()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-turns-error"]')).not.toBeNull())
    expect(textOf('keeper-prompt-turns-error')).toContain('턴 기록(/turn-records)을 읽지 못했어요')
    expect(textOf('keeper-prompt-turns-error')).toContain('turn store crashed')
    expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).toBeNull()
  })

  it('resets expanded limit and view back to 60 and blocks when keeperName changes on a mounted KeeperPromptView', async () => {
    const makeRows = (keeper: string, count: number) =>
      Array.from({ length: count }, (_, idx) => {
        const row = makeTurnRecordRow({
          turn: 200 - idx,
          ts: 1_788_220_000 - idx * 10,
          blocks: [{ block: 'keeper_instructions', bytes: 100, digest: 'a'.repeat(64) }],
        })
        return { ...row, record: { ...row.record, keeper, agent_name: `keeper-${keeper}-agent` } }
      })

    const reads: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      reads.push(url)
      const keeperMatch = url.match(/\/api\/v1\/keepers\/([^/]+)\//)
      const keeper = keeperMatch ? keeperMatch[1]! : 'albini'
      if (url.includes('/prompt-captures?')) return jsonResponse({ error: 'not found' }, 404)
      if (url.includes('/turn-records')) {
        const limMatch = url.match(/limit=(\d+)/)
        const lim = limMatch ? Number(limMatch[1]) : 60
        const rows = makeRows(keeper, keeper === 'albini' ? lim : 2)
        return jsonResponse({
          ...canonicalTurnRecords(rows),
          keeper,
          durable_store: `.masc/keepers/${keeper}/turn-records`,
          memory_os: {
            ...canonicalTurnRecords(rows).memory_os,
            keeper,
            snapshot_store: `.masc/keepers/${keeper}.memory-current.json`,
          },
        })
      }
      return jsonResponse({ error: 'not found' }, 404)
    }) as typeof fetch

    // Mount KeeperPromptView directly without changing key to verify internal defensive reset
    render(html`<${KeeperPromptView} keeperName="albini" />`, container)
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60))

    click('[data-view="diff"]')
    click('[data-testid="keeper-prompt-load-more"]')
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(180))
    expect(reads).toContain('/api/v1/keepers/albini/turn-records?limit=180')

    // Switch keeperName on the same mounted KeeperPromptView instance
    render(html`<${KeeperPromptView} keeperName="sangsu" />`, container)
    await vi.waitFor(() => expect(reads).toContain('/api/v1/keepers/sangsu/prompt-captures?limit=60'))
    await vi.waitFor(() => expect(reads).toContain('/api/v1/keepers/sangsu/turn-records?limit=60'))
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))

    // Must never fire stray ?limit=180 queries for sangsu, and view resets to blocks
    expect(reads.some((u) => u.includes('/keepers/sangsu/') && u.includes('limit=180'))).toBe(false)
    expect(container.querySelector('[data-view="blocks"]')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('displays per-turn Cache XX% badges on TurnTimeline chips for both per_request and turn_total scopes', async () => {
    const reqRow = makeTurnRecordRow({
      turn: 12,
      ts: 1_788_220_100,
      blocks: [{ block: 'keeper_instructions', bytes: 100, digest: 'a'.repeat(64) }],
    })
    const turnTotalRow = makeTurnRecordRow({
      turn: 11,
      ts: 1_788_220_050,
      blocks: [{ block: 'keeper_instructions', bytes: 100, digest: 'a'.repeat(64) }],
    })
    const rows = [
      {
        ...reqRow,
        record: {
          ...reqRow.record,
          usage_scope: 'per_request',
          input_tokens: 100_000,
          cache_read_input_tokens: 84_000,
          cache_creation_input_tokens: 6_000,
        },
      },
      {
        ...turnTotalRow,
        record: {
          ...turnTotalRow.record,
          usage_scope: 'turn_total',
          input_tokens: 200_000,
          cache_read_input_tokens: 120_000,
        },
      },
    ]

    serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: () => jsonResponse(canonicalTurnRecords(rows)),
    })

    render(html`<${KeeperPromptTab} keeperName="albini" />`, container)
    await vi.waitFor(() => {
      const badges = [...container.querySelectorAll('[data-testid="keeper-prompt-turn-cache-hit"]')]
      expect(badges).toHaveLength(2)
      expect(badges[0]!.textContent?.trim()).toBe('Cache 84%')
      expect(badges[1]!.textContent?.trim()).toBe('Cache 60% · 턴')
    })
  })
})
