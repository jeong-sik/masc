// @vitest-environment jsdom

import { emptyTurnRecords, measuredTurns } from '../../test-support/keeper-prompt-turns'
import {
  parseProviderInputManifestGql,
  parseProviderInputPartGql,
  providerInputManifestRelayData,
  providerInputManifestRelayNotFound,
  providerInputManifestRelayUnavailable,
  providerInputPartRelayData,
  providerInputPartRelayNotFound,
  providerInputPartRelayUnavailable,
} from '../../test-support/turn-diagnostics-graphql'
import { html } from '../../lib/html'
import * as observer from '../../core/observer'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { ROUTE } from '../../routes/paths'
import { KeeperPromptTab } from './keeper-prompt-tab'
import { PROMPT_CAPTURE_INDEX_SCHEMA, PROMPT_CAPTURE_SCHEMA, PROMPT_DIFF_SCHEMA } from './prompt-capture-wire'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

async function flushUi(ms = 25): Promise<void> {
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, ms)) })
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
  system_prompt: {
    status: 'changed', from_bytes: 23, to_bytes: 23, delta_bytes: 0, common_prefix_bytes: 20,
    from_sha256: 'e'.repeat(64), to_sha256: 'b'.repeat(64), added_lines: 1, removed_lines: 1, hunks: [],
  },
  assembled: {
    status: 'changed', from_bytes: 6, to_bytes: 19, delta_bytes: 13, common_prefix_bytes: 0,
    from_sha256: 'f'.repeat(64), to_sha256: 'c'.repeat(64), added_lines: 2, removed_lines: 1, hunks: [],
  },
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

const CAPTURE_7 = '/api/v1/keepers/albini/prompt-capture?turn_ref=trace-one%237'
const CAPTURE_6 = '/api/v1/keepers/albini/prompt-capture?turn_ref=trace-one%236'
const DIFF_6_7 = '/api/v1/keepers/albini/prompt-diff?from=trace-one%236&to=trace-one%237'
const PROVIDER_7 = '/api/v1/keepers/albini/provider-input?turn_ref=trace-one%237&reply_evidence=1'
const PART_ZERO = '/api/v1/keepers/albini/provider-input/part?turn_ref=trace-one%237&index=0'

// Drive the same observer callbacks as a notice burst. Advance the shared
// coalescing delay, leaving HTTP promises under each scenario's control.
function turnNotices() {
  const listeners = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  return async (...keepers: string[]) => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => {
        const frames = keepers.map(name => observer.observerFrame('message', JSON.stringify({
          type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
          topic: 'keeper_turns', scope: ['keeper', name],
        })))
        resourceCache.invalidateTopics(new Set(frames.flatMap(frame => observer.extractObserverTopics(frame))))
        for (const frame of frames) for (const listen of listeners) listen(frame)
        await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS)
      })
    } finally {
      vi.useRealTimers()
    }
  }
}

const INDEX = '/api/v1/keepers/albini/prompt-captures?limit=60'
const RECORDS = '/api/v1/keepers/albini/turn-records?keeperInputPreparation=promptCaptureId&limit=60'
const resolvedTurn = {
  state: 'measured', scope: 'conversation_delta', position: 'fresh', runtime_id: 'runtime-a',
  turn_boundary: 'aligned', input_tokens: 668_816, cache_read_input_tokens: 547_559, cache_creation_input_tokens: 0,
  first_request: { input_tokens: 128_277, cache_read_input_tokens: 18_176, cache_creation_input_tokens: 0 },
}

function settledIndex() {
  const index = indexTwoTurns()
  return { ...index, entries: index.entries.map(entry => entry.absolute_turn === 7
    ? { ...entry, client_cache: resolvedTurn }
    : entry) }
}

function settledRecords() {
  const page = measuredTurns()
  const record = page.entries[0]!.record
  record.input_tokens = 139_421
  record.cache_read_input_tokens = 136_353
  return page
}

interface Answers {
  readonly index?: (url: string) => Response | Promise<Response>
  readonly capture7?: () => Response | Promise<Response>
  readonly capture6?: () => Response
  readonly diff?: () => Response
  readonly providerInput?: (url: string) => Response | Promise<Response>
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
    turnRecords = () => jsonResponse(emptyTurnRecords()),
  } = answers
  const reads: string[] = []
  async function wrapProviderManifestResponse(
    res: Response,
    keeper: string,
    turnRef: string,
  ): Promise<Response> {
    if (res.status === 404) return jsonResponse(providerInputManifestRelayNotFound(keeper, turnRef))
    if (res.status === 503) return jsonResponse(providerInputManifestRelayUnavailable(keeper, turnRef))
    if (!res.ok) return res
    const body = await res.json() as Record<string, unknown>
    if ('data' in body || 'errors' in body) return jsonResponse(body)
    return jsonResponse(providerInputManifestRelayData(keeper, turnRef, body))
  }
  async function wrapProviderPartResponse(
    res: Response,
    keeper: string,
    turnRef: string,
  ): Promise<Response> {
    if (res.status === 404) return jsonResponse(providerInputPartRelayNotFound(keeper, turnRef))
    if (res.status === 503) return jsonResponse(providerInputPartRelayUnavailable(keeper, turnRef))
    if (!res.ok) return res
    const body = await res.json() as Record<string, unknown>
    if ('data' in body || 'errors' in body) return jsonResponse(body)
    return jsonResponse(providerInputPartRelayData(keeper, turnRef, body))
  }
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const piGql = parseProviderInputManifestGql(input, init)
    if (piGql) {
      const legacyUrl = `/api/v1/keepers/${encodeURIComponent(piGql.keeper)}/provider-input?turn_ref=${encodeURIComponent(piGql.turnRef)}${piGql.includeReplyEvidence ? '&reply_evidence=1' : ''}`
      reads.push(legacyUrl)
      return wrapProviderManifestResponse(await providerInput(legacyUrl), piGql.keeper, piGql.turnRef)
    }
    const partGql = parseProviderInputPartGql(input, init)
    if (partGql) {
      const legacyUrl = `/api/v1/keepers/${encodeURIComponent(partGql.keeper)}/provider-input/part?turn_ref=${encodeURIComponent(partGql.turnRef)}&index=${partGql.index}${partGql.includeReplyEvidence ? '&reply_evidence=1' : ''}`
      reads.push(legacyUrl)
      return wrapProviderPartResponse(await partZero(legacyUrl), partGql.keeper, partGql.turnRef)
    }
    const url = String(input)
    reads.push(url)
    if (url.startsWith('/api/v1/keepers/albini/prompt-captures?')) return index(url)
    if (url === CAPTURE_7) return cap7()
    if (url === CAPTURE_6) return cap6()
    if (url === DIFF_6_7) return diff()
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
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const mount = () => render(html`<${KeeperPromptTab} keeperName="albini" ownership=${{ kind: 'operator' }} />`, { container })
  const click = (selector: string) => {
    const el = container.querySelector<HTMLElement>(selector)
    expect(el).not.toBeNull()
    fireEvent.click(el!)
  }
  const textOf = (testid: string) => container.querySelector(`[data-testid="${testid}"]`)?.textContent ?? ''

  it.each([
    { label: 'one match', ids: ['a'], linked: true },
    { label: 'the match before a later retry', ids: ['a', 'b'], linked: true },
    { label: 'the match after an earlier retry', ids: ['b', 'a'], linked: true },
    { label: 'another attempt', ids: ['b'], linked: false },
    { label: 'failed capture', ids: [null], linked: false },
    { label: 'two conflicting claims', ids: ['a', 'a'], linked: false },
  ])('keeps the settled sum and selects individual readings by receipt for $label', async ({ ids, linked }) => {
    const capture_id = 'a'.repeat(64)
    const page = settledIndex()
    const turns = settledRecords()
    const selected = turns.entries[0]!
    const entries = ids.map((id, index) => ({
      ...selected,
      record: {
        ...selected.record, prompt_capture_id: id?.repeat(64) ?? null,
        request_latency_ms: id === 'a' ? 1234 : 5678,
        cache_read_input_tokens: selected.record.cache_read_input_tokens - index,
      },
    }))
    const server = serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row =>
        row.absolute_turn === 7 ? { ...row, capture_id } : row) }),
      turnRecords: () => jsonResponse({ ...turns, count: entries.length, entries }),
      capture7: () => jsonResponse(capture7({ capture_id })),
    })
    mount()
    const chip = () => container.querySelector('[data-turn-ref="trace-one#7"]')?.textContent
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559'))
    expect(server.count(RECORDS)).toBe(1)
    expect(chip()).not.toContain('5678ms')
    expect(chip()?.includes('1234ms')).toBe(linked)
    expect(Boolean(container.querySelector('[data-request="last"]'))).toBe(linked)
    expect(Boolean(container.querySelector('[role="progressbar"]'))).toBe(linked)
    if (!linked) expect(textOf('keeper-cache-panel')).toContain('개별 요청 수치를 제외')
  })

  it.each([
    { label: 'read count', detail: { ...resolvedTurn, cache_read_input_tokens: 543_210 }, exact: true },
    { label: 'zero vs positive writes', detail: { ...resolvedTurn, cache_creation_input_tokens: 1 }, exact: false },
    { label: 'input count', detail: { ...resolvedTurn, input_tokens: 700_000 }, exact: false },
    { label: 'runtime', detail: { ...resolvedTurn, runtime_id: 'runtime-b' }, exact: true },
    { label: 'scope', detail: { ...resolvedTurn, scope: 'client_turn' }, exact: true },
    { label: 'boundary', detail: { ...resolvedTurn, turn_boundary: 'unverified' }, exact: false },
    { label: 'first request', detail: { ...resolvedTurn, first_request: {
      ...resolvedTurn.first_request, cache_read_input_tokens: 18_177,
    } }, exact: true },
    { label: 'explicit rejection', detail: { state: 'unresolved', reason: 'counter_regressed' }, exact: false },
  ])('withholds contradictory $label from the card and panel without losing the body', async ({ detail, exact }) => {
    const page = settledIndex()
    const turns = settledRecords()
    const capture_id = 'a'.repeat(64)
    let resolveBody!: (value: Response) => void
    const body = new Promise<Response>(resolve => { resolveBody = resolve })
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row => row.absolute_turn === 7
        ? { ...row, capture_id, client_cache: { ...resolvedTurn, capture_link: 'exact' } } : row) }),
      capture7: () => body,
      turnRecords: () => jsonResponse({ ...turns, entries: turns.entries.map(entry => ({
        ...entry, record: { ...entry.record, prompt_capture_id: exact && entry.record.absolute_turn === 7 ? capture_id : undefined },
      })) }),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559'))
    resolveBody(jsonResponse(capture7({
      capture_id, client_cache: detail.state === 'measured' ? { ...detail, capture_link: 'exact' } : detail,
    })))
    const panel = () => container.querySelector('[data-testid="keeper-cache-panel"]')
    await waitFor(() => expect(panel()?.getAttribute('data-cache-range')).toBe('conflict'))
    expect(panel()?.querySelector('[role="meter"]')).toBeNull()
    expect(panel()?.querySelector('[data-request="first"]')).toBeNull()
    expect(panel()?.querySelector('[role="note"]')).not.toBeNull()
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull()
    const last = panel()?.querySelector<HTMLDataElement>('[data-request="last"] data')
    if (exact) expect(Number(last?.value)).toBeCloseTo(100 * 136353 / 139421, 6)
    else expect(last).toBeNull()
  })

  it.each([
    { label: 'contradictory decisions', before: 'held', after: 'whole', conflict: false, expected: undefined },
    { label: 'same decisions in a different order', before: 'held', after: 'held', conflict: false, expected: 'held' },
    { label: 'only detail has a receipt', before: undefined, after: 'partial', conflict: false, expected: 'partial' },
    { label: 'only index has a receipt', before: 'whole', after: undefined, conflict: false, expected: 'whole' },
    { label: 'same decisions with different sums', before: 'held', after: 'held', conflict: true, expected: 'held' },
  ])('checks block delivery independently of the aggregate for $label', async ({ before, after, conflict, expected }) => {
    const page = indexTwoTurns()
    const capture_id = '1'.repeat(64)
    const reading = (action: string | undefined, reverse: boolean) => {
      const blocks = [{ id: 'dynamic_context', action: 'whole' }, { id: 'memory_os_recall', action }]
      return {
        ...resolvedTurn, capture_link: 'exact', position: 'resumed',
        cache_read_input_tokens: reverse && conflict ? 543_210 : resolvedTurn.cache_read_input_tokens,
        codex_resume: action && { system_refresh: 'none', blocks: reverse ? blocks.reverse() : blocks },
      }
    }
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row => row.absolute_turn === 7
        ? { ...row, capture_id, client_cache: reading(before, false) } : row) }),
      capture7: () => jsonResponse(capture7({ capture_id, client_cache: reading(after, true) })),
      turnRecords: () => jsonResponse(settledRecords()),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    const panel = container.querySelector('[data-testid="keeper-cache-panel"]')
    expect(panel?.getAttribute('data-cache-range')).toBe(conflict ? 'conflict' : 'aggregate')
    const meter = panel?.querySelector('[role="meter"]')
    if (conflict) expect(meter).toBeNull()
    else expect(meter?.getAttribute('aria-valuenow')).toBe('547559')
    const receipt = panel?.querySelector<HTMLElement>('[data-block="memory_os_recall"]')
    expect(receipt?.dataset.action).toBe(expected)
    if (!expected) expect(panel?.querySelector('[role="note"]')).not.toBeNull()
  })

  it('waits for agreement on the disputed preparation after a different body and a pending read', async () => {
    const page = settledIndex()
    const capture_id = 'a'.repeat(64)
    const reading = { ...resolvedTurn, capture_link: 'exact' }
    let body = capture7({ capture_id, client_cache: { ...reading, cache_read_input_tokens: 543_210 } })
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row => row.absolute_turn === 7
        ? { ...row, capture_id, client_cache: reading } : row) }),
      capture7: () => jsonResponse(body),
      turnRecords: () => jsonResponse(settledRecords()),
    })
    mount()
    const panel = () => container.querySelector('[data-testid="keeper-cache-panel"]')
    const badge = () => container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')
    await waitFor(() => expect(panel()?.getAttribute('data-cache-range')).toBe('conflict'))
    body = capture7({ capture_id: 'b'.repeat(64), client_cache: reading })
    click('.refresh-btn')
    await waitFor(() => expect(container.textContent).toContain('조회 중 캡처가 바뀌었습니다'))
    expect(badge()).toBeNull()
    body = capture7({ capture_id, client_cache: { state: 'unreported' } })
    click('.refresh-btn')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    expect(panel()?.getAttribute('data-cache-range')).toBe('conflict')
    expect(panel()?.querySelector('[role="meter"]')).toBeNull()
    expect(badge()).toBeNull()
    body = capture7({ capture_id, client_cache: reading })
    click('.refresh-btn')
    await waitFor(() => expect(panel()?.getAttribute('data-cache-range')).toBe('aggregate'))
    expect(panel()?.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559')
    expect(badge()).not.toBeNull()
  })

  it('distinguishes a missing optional count from a contradictory measurement', async () => {
    const reading = { ...resolvedTurn, cache_creation_input_tokens: undefined }
    serve({
      index: () => jsonResponse(settledIndex()),
      capture7: () => jsonResponse(capture7({ client_cache: reading })),
      turnRecords: () => jsonResponse(settledRecords()),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    const meter = container.querySelector('[data-testid="keeper-cache-panel"] [role="meter"]')
    expect(meter?.getAttribute('aria-valuenow')).toBe('547559')
    expect(meter?.getAttribute('aria-valuemax')).toBe('668816')
  })

  it('identifies latency as turn-level history even without a cache ratio', async () => {
    const turns = measuredTurns()
    Object.assign(turns.entries[0]!.record, {
      request_latency_ms: 935, cache_read_input_tokens: undefined, cache_creation_input_tokens: undefined,
    })
    serve({ turnRecords: () => jsonResponse(turns) })
    mount()
    await waitFor(() => expect(textOf('keeper-record-origin')).toContain('턴 번호만 일치'))
    const chip = container.querySelector('[data-turn-ref="trace-one#7"]')
    expect(chip?.textContent).toContain('935ms')
    expect(chip?.textContent).toContain('턴 기준')
    expect(chip?.querySelector('[data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    expect(container.querySelector('[role="meter"]')).toBeNull()
  })

  it('does not revive a completed request from another preparation while the new one is pending', async () => {
    const capture_id = 'a'.repeat(64)
    const page = indexTwoTurns()
    const turns = measuredTurns()
    Object.assign(turns.entries[0]!.record, { prompt_capture_id: 'b'.repeat(64), request_latency_ms: 5678 })
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row =>
        row.absolute_turn === 7 ? { ...row, capture_id, client_cache: { state: 'unreported' } } : row) }),
      capture7: () => jsonResponse(capture7({ capture_id })),
      turnRecords: () => jsonResponse(turns),
    })
    mount()
    await waitFor(() => expect(textOf('keeper-cache-panel')).toContain('개별 요청 수치를 제외'))
    const chip = container.querySelector('[data-turn-ref="trace-one#7"]')
    expect(chip?.textContent).not.toContain('5678ms')
    expect(chip?.querySelector('[data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    expect(container.querySelector('[role="meter"]')).toBeNull()
  })

  it.each(['unreported', 'unreadable'])('recovers the same preparation’s measured total after an %s index read', async state => {
    let sendIndex!: (value: Response) => void
    const index = new Promise<Response>(resolve => { sendIndex = resolve })
    let complete!: (value: Response) => void
    const pending = new Promise<Response>(resolve => { complete = resolve })
    const turns = measuredTurns()
    const server = serve({ index: () => index, turnRecords: () => jsonResponse(turns), capture7: () => pending })
    mount()
    const meter = () => container.querySelector<SVGSVGElement>('[role="meter"]')
    const client = () => container.querySelector<HTMLDataElement>('[data-testid="keeper-cache-panel"] data')
    await waitFor(() => expect(meter()?.getAttribute('aria-valuenow')).toBe('186601'))
    expect(meter()?.getAttribute('aria-valuemax')).toBe('187087')
    expect(meter()?.getAttribute('aria-valuetext')).toContain('99.74%')
    expect(textOf('keeper-prompt-turn-cache-hit')).toContain('99.74%')
    expect(textOf('keeper-cache-panel')).toContain('486')
    // The bar and label must both use the inclusive input count, excluding output.
    const rects = [...meter()!.querySelectorAll('rect')]
    expect(rects.reduce((sum, part) => sum + Number(part.getAttribute('width')), 0)).toBe(187_087)
    expect(container.querySelector('[data-testid="keeper-prompt-turn-uncaptured"]')).toBeNull()
    expect(server.count(CAPTURE_7)).toBe(0)
    const pendingIndex = indexTwoTurns()
    sendIndex(jsonResponse({ ...pendingIndex, entries: pendingIndex.entries.map(entry => ({
      ...entry, client_cache: { state },
    })) }))
    await waitFor(() => expect(textOf('keeper-prompt-context-strip')).toContain('14 B'))
    const readNote = () => container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')
    expect(client()).toBeNull()
    expect(readNote()).not.toBeNull()
    expect(meter()?.getAttribute('aria-valuenow')).toBe('186601')
    expect(meter()?.getAttribute('aria-valuemax')).toBe('187087')
    complete(jsonResponse(capture7({
      client_cache: {
        state: 'measured', scope: 'conversation_delta', runtime_id: 'runtime-a',
        position: 'resumed', turn_boundary: 'aligned',
        first_request: { input_tokens: 172_764, cache_read_input_tokens: 158_783 },
        input_tokens: 3_077_585, cache_read_input_tokens: 3_049_233,
      },
    })))
    await waitFor(() => expect(Number(client()?.value)).toBeCloseTo(99.078758, 5))
    expect(readNote()).toBeNull()
    expect(meter()?.getAttribute('aria-valuenow')).toBe('3049233')
    expect(meter()?.getAttribute('aria-valuemax')).toBe('3077585')
    expect(Number(container.querySelector<HTMLDataElement>(
      '[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]',
    )?.value)).toBeCloseTo(99.078758, 5)
    expect(Number(container.querySelector<HTMLDataElement>('[data-request="last"] data')?.value)).toBeCloseTo(99.740228, 5)

    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(meter()?.getAttribute('aria-valuenow')).toBe('0'))
    expect(client()).toBeNull()
    expect(Number(container.querySelector<HTMLDataElement>(
      '[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]',
    )?.value)).toBeCloseTo(99.078758, 5)
    expect(textOf('keeper-prompt-context-strip')).not.toContain('14 B')
    click('[data-turn-ref="trace-one#7"]')
    await waitFor(() => expect(Number(client()?.value)).toBeCloseTo(99.078758, 5))
    expect(server.count(CAPTURE_7)).toBe(1)
  })

  it('follows the selected Keeper from a capture through separate settlement and record writes', async () => {
    const changed = turnNotices()
    let settled = false
    let recorded = false
    const server = serve({
      index: () => jsonResponse(settled ? settledIndex() : indexTwoTurns()),
      turnRecords: () => jsonResponse(recorded ? settledRecords() : emptyTurnRecords()),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    const chip = () => container.querySelector<HTMLDataElement>(
      '[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')
    const meter = () => container.querySelector('[role="meter"]')
    expect(chip()).toBeNull()
    settled = true
    await changed('another-keeper')
    expect(server.count(INDEX)).toBe(1)
    expect(server.count(RECORDS)).toBe(1)
    await changed('albini', 'another-keeper', 'albini')
    await waitFor(() => expect(meter()?.getAttribute('aria-valuenow')).toBe('547559'))
    expect(server.count(INDEX)).toBe(2)
    expect(server.count(RECORDS)).toBe(2)
    expect(Number(chip()?.value)).toBeCloseTo(547_559 / 668_816 * 100)
    expect(meter()?.getAttribute('aria-valuemax')).toBe('668816')
    expect(Number(container.querySelector<HTMLDataElement>('[data-request="first"] data')?.value))
      .toBeCloseTo(18_176 / 128_277 * 100)
    expect(container.querySelector('[data-request="last"]')).toBeNull()
    expect(container.querySelector('[role="progressbar"]')).toBeNull()
    recorded = true
    await changed('albini')
    await waitFor(() => expect(Number(container.querySelector<HTMLDataElement>('[data-request="last"] data')?.value))
      .toBeCloseTo(136_353 / 139_421 * 100))
    expect(container.querySelector('[role="progressbar"]')).not.toBeNull()
    expect(meter()?.getAttribute('aria-valuenow')).toBe('547559')
    expect(server.count(CAPTURE_7)).toBe(1)
    expect(server.count(CAPTURE_6)).toBe(0)
    expect(server.count(PROVIDER_7)).toBe(2)
  })

  it('pins an opened block, follows again on request and never substitutes a different turn for a missing selection', async () => {
    const changed = turnNotices()
    const page = indexTwoTurns()
    const older = page.entries.slice(1)
    let entries = older
    const server = serve({
      index: () => jsonResponse({ ...page, entries, count: entries.length }),
      providerInput: () => jsonResponse({ error: 'not captured' }, 404),
    })
    mount()
    const follow = '[data-testid="keeper-prompt-follow"]'
    const follows = () => container.querySelector<HTMLInputElement>(follow)?.checked
    const selected = () => container.querySelector<HTMLElement>('[role="option"][aria-selected="true"]')?.dataset.turnRef
    const block = '[data-testid="keeper-prompt-block"] summary'
    await waitFor(() => expect(container.querySelector(block)).not.toBeNull())
    expect(follows()).toBe(true)
    click(block)
    expect(follows()).toBe(false)
    entries = page.entries
    await changed('albini')
    await waitFor(() => expect(container.querySelector('[data-turn-ref="trace-one#7"]')).not.toBeNull())
    expect(selected()).toBe('trace-one#6')
    expect(container.querySelector('[data-testid="keeper-prompt-block"] details')?.hasAttribute('open')).toBe(true)
    expect(server.count(CAPTURE_7)).toBe(0)
    click(follow)
    await waitFor(() => expect(selected()).toBe('trace-one#7'))
    expect(follows()).toBe(true)
    click('[data-view="system"]')
    await waitFor(() => expect(textOf('keeper-prompt-system')).toBe(SYSTEM_7))
    expect(follows()).toBe(false)
    entries = older
    await changed('albini')
    await waitFor(() => expect(selected()).toBeUndefined())
    expect(container.querySelector('[data-testid="keeper-prompt-system"]')).toBeNull()
    expect(container.querySelector('[role="status"]')).not.toBeNull()
    click(follow)
    await waitFor(() => expect(textOf('keeper-prompt-system')).toBe(SYSTEM_6))
    entries = page.entries
    await changed('albini')
    await waitFor(() => expect(textOf('keeper-prompt-system')).toBe(SYSTEM_7))
    expect(server.count(CAPTURE_7)).toBe(1)
  })

  it('never replaces a missing explicit comparison with the new automatic predecessor', async () => {
    const changed = turnNotices()
    const page = indexTwoTurns()
    const server = serve({ index: () => jsonResponse(page) })
    mount()
    const base = () => container.querySelector<HTMLSelectElement>('[data-testid="keeper-prompt-compare-select"]')
    await waitFor(() => expect(base()).not.toBeNull())
    fireEvent.change(base()!, { target: { value: 'trace-one#6' } })
    expect(container.querySelector<HTMLInputElement>('[data-testid="keeper-prompt-follow"]')?.checked).toBe(false)
    click('[data-view="diff"]')
    const diff = () => container.querySelector('[data-testid="keeper-prompt-diff-view"]')
    await waitFor(() => expect(diff()).not.toBeNull())
    const prior = page.entries[1]!
    page.entries[1] = { ...prior, absolute_turn: 5, turn_ref: 'trace-one#5' }
    await changed('albini')
    await waitFor(() => expect(diff()).toBeNull())
    expect(base()?.value).toBe('trace-one#6')
    expect(container.querySelector('[data-testid="keeper-prompt-missing-base"] button')).toBeNull()
    expect(server.reads.filter(url => url.includes('/prompt-diff?'))).toEqual([DIFF_6_7])
    page.entries[1] = prior
    await changed('albini')
    await waitFor(() => expect(diff()).not.toBeNull())
    expect(server.count(DIFF_6_7)).toBe(1)
  })

  it.each(['turn', 'base'] as const)('restores the same %s from its out-of-window notice', async which => {
    const changed = turnNotices()
    const initial = indexTwoTurns()
    const latest = initial.entries[0]!
    const arrivals = Array.from({ length: 59 }, (_, offset) => {
      const absolute_turn = 66 - offset
      return { ...latest, absolute_turn, turn_ref: 'trace-one#' + absolute_turn,
        captured_at: latest.captured_at + absolute_turn }
    })
    let advanced = false
    const server = serve({
      index: (url) => {
        const limit = Number(url.split('limit=')[1])
        const entries = advanced ? [...arrivals, ...initial.entries].slice(0, limit) : initial.entries
        return jsonResponse({ ...initial, entries, count: entries.length })
      },
      providerInput: () => jsonResponse({ error: 'not captured' }, 404),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    const base = () => container.querySelector<HTMLSelectElement>('[data-testid="keeper-prompt-compare-select"]')
    if (which === 'turn') {
      click('[data-turn-ref="trace-one#6"]')
      click('[data-view="system"]')
    } else {
      fireEvent.change(base()!, { target: { value: 'trace-one#6' } })
      click('[data-view="diff"]')
    }
    const detail = () => container.querySelector(which === 'turn'
      ? '[data-testid="keeper-prompt-system"]' : '[data-testid="keeper-prompt-diff-view"]')
    await waitFor(() => expect(detail()).not.toBeNull())
    advanced = true
    await changed('albini')
    const restore = `[data-testid="keeper-prompt-missing-${which}"] button`
    await waitFor(() => expect(container.querySelector(restore)).not.toBeNull())
    expect(detail()).toBeNull()
    click(restore)
    await waitFor(() => expect(detail()).not.toBeNull())
    expect(server.count('/api/v1/keepers/albini/prompt-captures?limit=180')).toBe(1)
    expect(container.querySelector('[data-testid="keeper-prompt-follow"]:checked')).toBeNull()
    const selected = container.querySelector<HTMLElement>('[role="option"][aria-selected="true"]')
    if (which === 'turn') {
      expect(selected?.dataset.turnRef).toBe('trace-one#6')
      expect(detail()?.textContent).toBe(SYSTEM_6)
      expect(server.count(CAPTURE_6)).toBe(1)
    } else {
      expect(selected?.dataset.turnRef).toBe('trace-one#7')
      expect(base()?.value).toBe('trace-one#6')
      expect(server.count(DIFF_6_7)).toBe(1)
    }
  })

  it('retries visible transient details once per notice burst, leaving successful reads alone', async () => {
    const changed = turnNotices()
    let busy = true
    const detail = (value: unknown) => busy ? jsonResponse({ error: 'busy' }, 503) : jsonResponse(value)
    const server = serve({
      capture7: () => detail(capture7()),
      providerInput: () => detail(manifest7),
      diff: () => detail(diff6To7),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelectorAll('[role="alert"]')).toHaveLength(2))
    const reads = () => [CAPTURE_7, PROVIDER_7, DIFF_6_7].map(server.count)
    busy = false
    await changed('another-keeper')
    expect(reads()).toEqual([1, 1, 1])
    await changed('albini', 'albini')
    await waitFor(() => {
      expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).not.toBeNull()
      expect(textOf('keeper-prompt-flow-provider')).toContain('model-seven')
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })
    await changed('albini')
    expect(reads()).toEqual([2, 2, 2])
    expect(server.count(CAPTURE_6)).toBe(0)
  })

  it('does not automatically retry denied input, an absent capture or a hidden diff', async () => {
    const changed = turnNotices()
    const server = serve({
      capture7: () => jsonResponse({ error: 'gone' }, 404),
      providerInput: () => jsonResponse({ error: 'forbidden' }, 403),
      diff: () => jsonResponse({ error: 'busy' }, 503),
    })
    mount()
    await waitFor(() => expect(server.count(PROVIDER_7)).toBe(1))
    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    click('[data-view="blocks"]')
    await changed('albini')
    expect(server.count(INDEX)).toBe(2)
    expect([CAPTURE_7, PROVIDER_7, DIFF_6_7].map(server.count)).toEqual([1, 1, 1])
  })

  it('refreshes after a notice during the first read, retaining the chosen comparison through a transient failure', async () => {
    const changed = turnNotices()
    let release!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    let initial = true
    let unavailable = false
    const server = serve({
      index: () => {
        if (initial) { initial = false; return pending }
        if (unavailable) return jsonResponse({ error: 'busy' }, 503)
        return jsonResponse(settledIndex())
      },
      turnRecords: () => jsonResponse(settledRecords()),
    })
    mount()
    await waitFor(() => expect(server.count(INDEX)).toBe(1))
    await changed('albini', 'albini')
    expect(server.count(INDEX)).toBe(1)
    release(jsonResponse(indexTwoTurns()))
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559'))
    expect(server.count(INDEX)).toBe(2)
    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).not.toBeNull())
    unavailable = true
    await changed('albini')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-refresh-error"]')).not.toBeNull())
    expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559')
    expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).not.toBeNull()
    unavailable = false
    await changed('albini')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-refresh-error"]')).toBeNull())
    expect(server.count(DIFF_6_7)).toBe(1)
    expect(server.count(CAPTURE_7)).toBe(1)
  })

  it.each([
    ['matching receipt', 'a'.repeat(64), true],
    ['newer request from another preparation', 'b'.repeat(64), false],
    ['failed prompt capture', null, false],
    ['unlinked historical request', undefined, false],
  ] as const)('uses the explicit preparation link for %s', async (_, promptId, linked) => {
    const page = indexTwoTurns()
    const capture_id = 'a'.repeat(64)
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(row => ({ ...row, capture_id })) }),
      capture7: () => jsonResponse(capture7({ capture_id })),
      providerInput: () => jsonResponse({
        ...manifest7, captured_at: capture7().captured_at + 10, prompt_capture_id: promptId,
        // A tracing id can be unrelated on a valid link or collide with a stale id.
        wire: { ...manifest7.wire, capture_id: linked ? 'raw-run' : capture_id },
      }),
    })
    mount()
    await waitFor(() => expect(textOf('keeper-prompt-flow-provider'))
      .toContain(linked ? 'model-seven' : '연결을 확인할 수 없습니다'))
    click('[data-view="provider"]')
    if (linked) await waitFor(() => expect(container.textContent).toContain('model-seven'))
    else {
      expect(container.querySelector('[data-testid="keeper-prompt-provider-absent"]')).not.toBeNull()
      expect(container.textContent).not.toContain('model-seven')
    }
  })

  it('drops the previous attempt and its provider request when a retry reuses the turn reference', async () => {
    const changed = turnNotices()
    const initial = settledRecords()
    const retryAt = initial.entries[0]!.record.ts + 1
    let retried = false
    const server = serve({
      index: () => {
        const page = settledIndex()
        if (!retried) return jsonResponse(page)
        return jsonResponse({ ...page, entries: page.entries.map(entry => entry.absolute_turn === 7
          ? { ...entry, captured_at: retryAt, client_cache: { state: 'unreported' } } : entry) })
      },
      capture7: () => jsonResponse(retried ? capture7({ captured_at: retryAt }) : capture7()),
      turnRecords: () => jsonResponse(initial),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('547559'))
    click('[data-view="provider"]')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-part"]')).not.toBeNull())
    const previousReads = server.count(PROVIDER_7)
    retried = true
    await changed('albini')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-provider-absent"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="keeper-prompt-part"]')).toBeNull()
    expect(container.querySelector('[role="meter"]')).toBeNull()
    expect(server.count(CAPTURE_7)).toBe(2)
    expect(server.count(PROVIDER_7)).toBe(previousReads + 1)
  })

  it('loads a retried preparation while the previous body and provider request are still in flight', async () => {
    const changed = turnNotices()
    const original = capture7()
    const at = original.captured_at + 10
    let oldBody!: (response: Response) => void
    let oldProvider!: (response: Response) => void
    const pendingBody = new Promise<Response>(resolve => { oldBody = resolve })
    const pendingProvider = new Promise<Response>(resolve => { oldProvider = resolve })
    let replaced = false
    const server = serve({
      index: () => {
        const page = indexTwoTurns()
        if (replaced) page.entries[0]!.captured_at = at
        return jsonResponse(page)
      },
      capture7: () => replaced
        ? jsonResponse(capture7({ captured_at: at, client_cache: resolvedTurn }))
        : pendingBody,
      providerInput: () => replaced
        ? jsonResponse({ ...manifest7, captured_at: at, wire: { ...manifest7.wire, model: 'new-request' } })
        : pendingProvider,
    })
    mount()
    await waitFor(() => {
      expect(server.count(CAPTURE_7)).toBe(1)
      expect(server.count(PROVIDER_7)).toBe(1)
    })
    replaced = true
    await changed('albini')
    const meter = () => container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')
    await waitFor(() => {
      expect(meter()).toBe('547559')
      expect(textOf('keeper-prompt-flow-provider')).toContain('new-request')
    })
    await act(async () => {
      oldProvider(jsonResponse(manifest7))
      oldBody(jsonResponse(original))
    })
    expect(meter()).toBe('547559')
    expect(textOf('keeper-prompt-flow-provider')).toContain('new-request')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it.each(['index', 'records'] as const)('withdraws both histories until the denied %s read succeeds again', async side => {
    const changed = turnNotices()
    let release!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    let interrupted: Response | Promise<Response> | undefined
    const server = serve({
      index: () => side === 'index' && interrupted ? interrupted : jsonResponse(settledIndex()),
      turnRecords: () => side === 'records' && interrupted ? interrupted : jsonResponse(settledRecords()),
    })
    mount()
    const meter = () => container.querySelector('[role="meter"]')
    const blocks = () => container.querySelector('[data-testid="keeper-prompt-block"]')
    const hidden = () => {
      expect(blocks()).toBeNull()
      expect(meter()).toBeNull()
      expect(container.querySelector('[data-testid="keeper-prompt-turn-chip"]')).toBeNull()
      expect(container.querySelector('[data-testid="keeper-prompt-refresh-error"]')).toBeNull()
    }
    await waitFor(() => {
      expect(meter()).not.toBeNull()
      expect(blocks()).not.toBeNull()
    })
    interrupted = jsonResponse({ error: 'denied' }, 403)
    await changed('albini')
    await waitFor(hidden)

    // One half of the timeline still answers. Neither a pending retry nor
    // a temporary error from the other half restores a private reading.
    interrupted = pending
    await changed('albini')
    expect(server.count(INDEX)).toBe(3)
    expect(server.count(RECORDS)).toBe(3)
    hidden()
    await act(async () => { release(jsonResponse({ error: 'busy' }, 503)) })
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    hidden()
    interrupted = undefined
    await changed('albini')
    await waitFor(() => {
      expect(meter()?.getAttribute('aria-valuenow')).toBe('547559')
      expect(blocks()).not.toBeNull()
    })
  })

  it.each([undefined, 'resumed', 'fresh'] as const)('rejects an echoed last request with zero input increase (position %s)', async position => {
    const page = indexTwoTurns()
    serve({
      turnRecords: () => jsonResponse(measuredTurns()),
      index: () => jsonResponse({ ...page, entries: page.entries.map(entry => ({
        ...entry, client_cache: {
          state: 'measured', scope: 'conversation_delta', runtime_id: 'runtime-a', position,
          ...(position === 'resumed' ? { codex_resume: { system_refresh: 'full', blocks: [] } } : {}),
          input_tokens: entry.absolute_turn === 7 ? 0 : 100,
          cache_read_input_tokens: entry.absolute_turn === 7 ? 0 : 20,
        },
      })) }),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')).not.toBeNull())
    expect(container.querySelector('[role="meter"]')).toBeNull()
    expect(container.querySelector('[role="progressbar"]')).toBeNull()
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    expect(Boolean(container.querySelector('[data-codex-resume="full"]'))).toBe(position === 'resumed')
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('20'))
    expect(container.querySelector('[data-request="last"]')).toBeNull()
  })

  it.each([
    { turn_boundary: 'discontinuous', first_request: null },
    { turn_boundary: 'unverified', first_request: null },
    { turn_boundary: undefined, first_request: { input_tokens: 20_000, cache_read_input_tokens: 10_000 } },
    { turn_boundary: 'aligned', first_request: null },
  ])('keeps session spend and delivery without a turn badge for $turn_boundary', async evidence => {
    const page = indexTwoTurns()
    const turns = measuredTurns()
    const record = turns.entries[0]!.record
    record.input_tokens = 251_771
    record.cache_read_input_tokens = 218_140
    const session = {
      state: 'measured', scope: 'conversation_delta', runtime_id: record.runtime_profile, position: 'resumed',
      input_tokens: 469_914, cache_read_input_tokens: 435_929, ...evidence,
      codex_resume: { system_refresh: 'none', blocks: [{ id: 'dynamic_context', action: 'held' }] },
    }
    serve({
      turnRecords: () => jsonResponse(turns),
      index: () => jsonResponse({ ...page, entries: page.entries.map(entry => entry.absolute_turn === 7
        ? { ...entry, client_cache: session } : entry) }),
      capture7: () => jsonResponse(capture7({ client_cache: session })),
    })
    mount()
    await waitFor(() => {
      const panel = container.querySelector('[data-cache-range="session"]')
      const meter = panel?.querySelector('[role="meter"]')
      expect(meter?.getAttribute('aria-valuemax')).toBe('469914')
      expect(meter?.getAttribute('aria-valuenow')).toBe('435929')
      expect(panel?.querySelector('[data-codex-resume="none"] [data-action="held"]')).not.toBeNull()
      expect(panel?.querySelector('[role="note"]')).not.toBeNull()
      expect(panel?.querySelector('[data-request]')).toBeNull()
      const chip = container.querySelector('[data-turn-ref="trace-one#7"][role="option"]')
      expect(chip).not.toBeNull()
      expect(chip?.querySelector('[data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    })
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('0'))
    expect(container.querySelector('[data-codex-resume]')).toBeNull()
  })

  it('refreshes a late client total without replacing the selected request or counting writes as hits', async () => {
    let settled = false
    const turns = measuredTurns()
    const final = turns.entries[0]!.record
    final.input_tokens = 51_906
    final.cache_read_input_tokens = 51_175
    final.cache_creation_input_tokens = 729
    serve({
      turnRecords: () => jsonResponse(turns),
      capture7: () => jsonResponse(capture7({
        client_cache: settled ? {
          state: 'measured', scope: 'client_turn', runtime_id: final.runtime_profile,
          input_tokens: 988_277, cache_read_input_tokens: 67_893, cache_creation_input_tokens: 920_378,
          excluded_attempts: 2, excluded_readings: 0,
          claude_code_delivery: { mode: 'resume', compacted: true,
            blocks: [{ id: 'memory_os_recall', action: 'held' }] },
        } : { state: 'unresolved', reason: 'counter_regressed' },
      })),
    })
    mount()
    const note = () => container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')
    await waitFor(() => expect(note()).not.toBeNull())
    expect(container.querySelector('[data-testid="keeper-cache-panel"] data')).toBeNull()
    expect(container.querySelector('[data-claude-mode]')).toBeNull()
    settled = true
    click('.refresh-btn')
    await waitFor(() => {
      const client = container.querySelector<HTMLDataElement>('[data-testid="keeper-cache-panel"] data')
      expect(Number(client?.value)).toBeCloseTo(6.869835, 5)
      expect(note()).not.toBeNull()
      const meter = container.querySelector('[role="meter"]')
      expect(Number(meter?.getAttribute('aria-valuemax'))).toBe(988_277)
      expect(Number(meter?.getAttribute('aria-valuenow'))).toBe(67_893)
      expect(Number(meter?.querySelector('.kpt-cache-create')?.getAttribute('width'))).toBe(920_378)
      expect(Number(meter?.querySelector('.kpt-cache-uncached')?.getAttribute('width'))).toBe(6)
      expect(Number(container.querySelector<HTMLDataElement>('[data-request="last"] data')?.value)).toBeCloseTo(98.591685, 5)
      const delivery = container.querySelector('[data-claude-mode="resume"]')
      expect(delivery?.querySelector<HTMLElement>('[data-block="memory_os_recall"]')?.dataset.action).toBe('held')
      expect(delivery?.querySelector('[data-claude-compaction="observed"]')).not.toBeNull()
      expect(container.querySelector('[data-codex-resume]')).toBeNull()
    })
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector('[data-claude-mode]')).toBeNull())
  })

  it('keeps the start reason on its fresh session even when the first request has a cache read', async () => {
    const turns = measuredTurns()
    const delta = {
      state: 'measured', scope: 'conversation_delta', runtime_id: 'runtime-a',
      turn_boundary: 'aligned', input_tokens: 600_000, cache_read_input_tokens: 250_000,
      first_request: { input_tokens: 100_000, cache_read_input_tokens: 20_000 },
    }
    const page = indexTwoTurns()
    serve({
      turnRecords: () => jsonResponse(turns),
      index: () => jsonResponse({ ...page, entries: page.entries.map(entry => ({
        ...entry, client_cache: entry.absolute_turn === 7
          ? { ...delta, position: 'fresh', codex_start: 'binding_changed' }
          : { ...delta, position: 'resumed', codex_resume: {
            system_refresh: 'observations', blocks: [{ id: 'dynamic_context', action: 'held' }],
          } },
      })) }),
    })
    mount()
    const reason = () => container.querySelector<HTMLElement>('[data-codex-start]')?.dataset.codexStart
    const meter = () => container.querySelector<SVGSVGElement>('[role="meter"]')
    await waitFor(() => expect(reason()).toBe('binding_changed'))
    expect(Number(meter()?.getAttribute('aria-valuenow'))).toBe(250_000)
    expect(Number(container.querySelector<HTMLDataElement>('[data-request="first"] data')?.value)).toBe(20)
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector<HTMLElement>(
      '[data-testid="keeper-cache-panel"]',
    )?.dataset.turnRef).toBe('trace-one#6'))
    expect(reason()).toBeUndefined()
    expect(Number(meter()?.getAttribute('aria-valuemax'))).toBe(600_000)
    const delivery = container.querySelector<HTMLDetailsElement>('[data-codex-resume]')
    expect(delivery?.dataset.codexResume).toBe('observations')
    expect(delivery?.querySelector<HTMLElement>('[data-block="dynamic_context"]')?.dataset.action).toBe('held')
    click('[data-turn-ref="trace-one#7"]')
    await waitFor(() => expect(reason()).toBe('binding_changed'))
    expect(container.querySelector('[data-codex-resume]')).toBeNull()
  })

  it('uses complete request sums while the body loads and keeps held context out of an ACP client total', async () => {
    const index = indexTwoTurns()
    const series = {
      state: 'measured', scope: 'request_series', runtime_id: 'runtime-a', request_count: 2,
      input_tokens: 287_087, cache_read_input_tokens: 186_601, cache_creation_input_tokens: null,
      first_request: { input_tokens: 100_000, cache_read_input_tokens: 0, cache_creation_input_tokens: null },
    }
    const client = {
      state: 'measured', scope: 'client_turn', runtime_id: 'runtime-a',
      input_tokens: 344_110, cache_read_input_tokens: 184_552,
    }
    const turns = measuredTurns()
    const old = turns.entries[1]!
    let complete!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { complete = resolve })
    const server = serve({
      index: () => jsonResponse({
        ...index, entries: index.entries.map((entry, i) =>
          i === 0 ? { ...entry, request_cache: series } : { ...entry, client_cache: client }),
      }),
      turnRecords: () => jsonResponse({ ...turns, entries: [turns.entries[0], {
        ...old, record: { ...old.record, input_provenance: 'agent_held_context',
          input_tokens: 173_142, cache_read_input_tokens: undefined, output_tokens: undefined },
      }] }),
      capture7: () => pending,
    })
    mount()
    const meter = () => container.querySelector('[role="meter"]')
    await waitFor(() => expect(meter()?.getAttribute('aria-valuemax')).toBe('287087'))
    expect(meter()?.querySelector('.kpt-cache-create')).toBeNull()
    expect(container.querySelector<HTMLDataElement>('[data-request="first"] data')?.value).toBe('0')
    expect(server.count(CAPTURE_6)).toBe(0)
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(meter()?.getAttribute('aria-valuemax')).toBe('344110'))
    expect(meter()?.getAttribute('aria-valuenow')).toBe('184552')
    expect(container.querySelector('[data-request]')).toBeNull()
    complete(jsonResponse(capture7({ request_cache: series })))
    await waitFor(() => expect(server.count(CAPTURE_6)).toBe(1))
    expect(meter()?.getAttribute('aria-valuemax')).toBe('344110')
  })

  it('keeps the settled sum when a separately loaded last request cannot follow the first one', async () => {
    const changed = turnNotices()
    const page = indexTwoTurns()
    const usage = (input: number, read: number, write: number) => ({
      input_tokens: input, cache_read_input_tokens: read, cache_creation_input_tokens: write,
    })
    const series = {
      state: 'measured', scope: 'request_series', runtime_id: 'runtime-a', request_count: 2,
      ...usage(300, 240, 20), first_request: usage(100, 60, 10),
    }
    const turns = measuredTurns()
    const record = turns.entries[0]!.record
    const single = { input_tokens: 187_087, cache_read_input_tokens: 0 }
    // Each of these readings fits 300 / 240 / 20 by itself.
    // After the first request exactly 200 / 180 / 10 remains.
    Object.assign(record, usage(200, 190, 10))
    serve({
      index: () => jsonResponse({ ...page, entries: [
        { ...page.entries[0], request_cache: series },
        { ...page.entries[1], request_cache: { ...series, ...single, cache_creation_input_tokens: null,
          request_count: 1, first_request: single } },
      ] }),
      turnRecords: () => jsonResponse(turns),
    })
    mount()
    const last = () => container.querySelector<HTMLDataElement>('[data-request="last"] data')
    const first = () => container.querySelector<HTMLDataElement>('[data-request="first"] data')
    const verifyTotal = () => {
      expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('240')
      expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuemax')).toBe('300')
      expect(Number(container.querySelector<HTMLDataElement>('[data-testid="keeper-prompt-turn-cache-hit"]')?.value)).toBe(80)
    }
    await waitFor(() => expect(Number(first()?.value)).toBe(60))
    verifyTotal()
    expect(last()).toBeNull()
    expect(container.querySelector('[role="progressbar"]')).toBeNull()
    expect(container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')).not.toBeNull()
    Object.assign(record, usage(200, 180, 10))
    await changed('albini')
    await waitFor(() => expect(Number(last()?.value)).toBe(90))
    verifyTotal()
    expect(container.querySelector('[role="progressbar"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')).toBeNull()
    Object.assign(record, usage(200, 180, 11))
    await changed('albini')
    await waitFor(() => expect(last()).toBeNull())
    expect(container.querySelector('[role="progressbar"]')).toBeNull()
    verifyTotal()
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector<HTMLDataElement>('[data-testid="keeper-cache-panel"] data')?.value).toBe('0'))
    expect(container.querySelector('[role="progressbar"]')).not.toBeNull()
    expect(first()).toBeNull()
    expect(last()).toBeNull()
    expect(container.querySelector('[data-testid="keeper-cache-panel"] [role="note"]')).toBeNull()
  })

  it.each(['index', 'detail'] as const)('does not borrow the last request after a skipped capture in %s', async side => {
    const page = indexTwoTurns()
    const capture_id = '1'.repeat(64)
    const unmatched = { state: 'capture_unmatched' }
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(entry => entry.absolute_turn === 7
        ? { ...entry, capture_id, client_cache: side === 'index' ? unmatched : resolvedTurn } : entry) }),
      capture7: () => jsonResponse(capture7({ capture_id,
        client_cache: side === 'detail' ? unmatched : resolvedTurn })),
      turnRecords: () => jsonResponse(measuredTurns()),
    })
    mount()
    await waitFor(() => {
      expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="keeper-cache-panel"]')?.getAttribute('data-cache-range')).toBe('unmatched')
    })
    expect(container.querySelector('[data-testid="keeper-cache-panel"] data')).toBeNull()
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    expect(container.querySelector('[data-testid="keeper-prompt-context-strip"] [role="progressbar"]')).toBeNull()
  })

  it.each(['body', 'comparison'] as const)('rejects a %s for another preparation at the same timestamp', async side => {
    const page = indexTwoTurns()
    const first = '1'.repeat(64)
    const other = '2'.repeat(64)
    serve({
      index: () => jsonResponse({ ...page, entries: page.entries.map(entry => ({
        ...entry, capture_id: first, client_cache: resolvedTurn,
      })) }),
      capture7: () => jsonResponse(capture7({ capture_id: side === 'body' ? other : first })),
      turnRecords: () => jsonResponse(measuredTurns()),
      diff: () => jsonResponse({ ...diff6To7, from_capture_id: first, to_capture_id: other }),
    })
    mount()
    if (side === 'comparison') {
      await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
      click('[data-view="diff"]')
    }
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    if (side === 'body') {
      expect(container.querySelector('[data-testid="keeper-prompt-block"]')).toBeNull()
      expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    } else {
      expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).toBeNull()
    }
  })

  it('does not attach a completed record to a newer preparation of the same turn', async () => {
    const turns = measuredTurns()
    turns.entries[0]!.record.ts = capture7().captured_at - 1
    serve({ turnRecords: () => jsonResponse(turns) })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="keeper-cache-panel"]')).toBeNull()
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
  })

  it('retires the old cache reading if the new preparation arrives only in the body', async () => {
    const turns = measuredTurns()
    const older = turns.entries[0]!.record
    serve({
      turnRecords: () => jsonResponse(turns),
      capture7: () => jsonResponse(capture7({ captured_at: older.ts + 1 })),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    const panel = container.querySelector('[data-testid="keeper-cache-panel"]')
    expect(panel?.getAttribute('data-cache-range')).toBe('unmatched')
    expect(panel?.querySelector('[role="meter"]')).toBeNull()
    expect(panel?.querySelector('[role="note"]')?.textContent).toContain('연결할 수 없어')
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('0'))
    expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
  })

  it.each([
    ['capture time', { captured_at: capture7().captured_at + 1 }],
    ['block order', { blocks: capture7().blocks.reverse() }],
    ['missing System', { system_prompt: null, system_prompt_partition: null }],
    ['missing extra context', { assembled: null, assembled_bytes: 0 }],
    ['known block location', { blocks: capture7().blocks.map(b => ({ ...b, destination: 'extra_context' })) }],
    ['block identity', { blocks: capture7().blocks.map(b => ({ ...b, sha256: 'e'.repeat(64) })) }],
  ] as const)('does not combine a superseded capture with a retry after a change in %s', async (_, change) => {
    serve({
      turnRecords: () => jsonResponse(measuredTurns()),
      capture7: () => jsonResponse(capture7(change)),
    })
    mount()
    await waitFor(() => {
      expect(container.querySelector('[role="alert"]')).not.toBeNull()
      expect(container.querySelector('[data-turn-ref="trace-one#7"] [data-testid="keeper-prompt-turn-cache-hit"]')).toBeNull()
      expect(container.querySelector('[data-testid="keeper-cache-panel"] [role="meter"]')).toBeNull()
      expect(container.querySelector('[data-testid="keeper-prompt-context-strip"] [role="progressbar"]')).toBeNull()
    })
    expect(container.querySelector('[data-testid="keeper-prompt-block"]')).toBeNull()
  })

  it('rejects a comparison from another trace and a client measurement from a different runtime', async () => {
    const server = serve({
      turnRecords: () => jsonResponse(measuredTurns()),
      capture7: () => jsonResponse(capture7({
        client_cache: {
          state: 'measured', scope: 'client_turn', runtime_id: 'runtime-b',
          input_tokens: 50, cache_read_input_tokens: 50,
        },
      })),
      diff: () => jsonResponse({ ...diff6To7, to_turn_ref: 'other#7' }),
    })
    mount()
    await waitFor(() => {
      expect(container.querySelector('[role="meter"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="keeper-cache-panel"] data')).toBeNull()
    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(server.count(DIFF_6_7)).toBe(1)
    expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).toBeNull()
  })

  it('does not put unresolved blocks under the extra-context filter', async () => {
    const index = indexTwoTurns()
    const entry = index.entries[0]!
    for (const b of entry.blocks) b.destination = 'unverified'
    const capture = capture7()
    for (const b of capture.blocks) b.destination = 'unverified'
    serve({ index: () => jsonResponse(index), capture7: () => jsonResponse(capture) })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-filter-unverified"]')).not.toBeNull())
    click('[data-testid="keeper-prompt-filter-extra"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(0)
    click('[data-testid="keeper-prompt-filter-unverified"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(4)
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(3))
    expect(container.querySelector('[data-testid="keeper-prompt-filter-unverified"]')).toBeNull()
  })

  it('accepts a matching body that can verify a placement the index could not', async () => {
    const index = indexTwoTurns()
    for (const b of index.entries[0]!.blocks) b.destination = 'unverified'
    serve({ index: () => jsonResponse(index) })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-filter-extra"]')).not.toBeNull())
    click('[data-testid="keeper-prompt-filter-extra"]')
    await flushUi()
    expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(2)
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('lists blocks in assembly order, lets operators scrub historical turns, and filters memory blocks', async () => {
    const server = serve()
    mount()
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-block"]')).toHaveLength(4))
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
    expect(container.querySelector('[data-testid="keeper-prompt-filter-memory"]')?.getAttribute('aria-pressed')).toBe('true')

    // Scrub to historical turn #6 via timeline chip
    click('[data-turn-ref="trace-one#6"]')
    await waitFor(() => expect(server.reads).toContain(CAPTURE_6))
    click('[data-view="assembled"]')
    await flushUi()
    expect(container.querySelector('[data-testid="keeper-prompt-assembled"]')?.textContent).toBe('then.\n')
  })

  it('can open the current constitution alongside the unmodified system input of a past turn', async () => {
    serve()
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-block"]')).not.toBeNull())
    click('[data-turn-ref="trace-one#6"]')
    click('[data-view="system"]')
    await waitFor(() => expect(textOf('keeper-prompt-system')).toBe(SYSTEM_6))
    const link = container.querySelector(`a[href="#${ROUTE.knowledgeConstitution}"]`)
    expect(link?.getAttribute('target')).toBe('_blank')
    expect(container.querySelector('[data-testid="keeper-prompt-system"]')?.contains(link)).toBe(false)
    click('[data-view="blocks"]')
    expect(link?.isConnected).toBe(false)
  })

  it('fetches and renders structural + line-level prompt diff on the diff tab', async () => {
    const server = serve()
    mount()
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))
    expect(server.reads).not.toContain(DIFF_6_7)

    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-diff-view"]')).not.toBeNull())
    expect(server.count(DIFF_6_7)).toBe(1)
    const prefix = (carrier: string) => container.querySelector<HTMLDataElement>(`[data-carrier="${carrier}"] data`)?.value
    expect(Number(prefix('system_prompt'))).toBe(new TextEncoder().encode('write well.\n\n\ngoal-v').length)
    expect(Number(prefix('assembled'))).toBe(0)
    expect(server.count(CAPTURE_6)).toBe(0)
    expect(textOf('keeper-prompt-diff-view')).toContain('goal-v1.')
    expect(textOf('keeper-prompt-diff-view')).toContain('goal-v2.')
    expect(textOf('keeper-prompt-diff-view')).toContain('recalled fact')
  })

  it('reports whole-text equality and keeps a legacy unmeasured prefix unknown', async () => {
    serve({ diff: () => jsonResponse({
      ...diff6To7,
      system_prompt: { status: 'same', bytes: 23, sha256: 'b'.repeat(64) },
      assembled: { ...diff6To7.assembled, common_prefix_bytes: undefined },
    }) })
    mount()
    await waitFor(() => expect(container.querySelector('[data-view="diff"]')).not.toBeNull())
    click('[data-view="diff"]')
    await waitFor(() => expect(container.querySelector('[data-carrier="assembled"]')).not.toBeNull())
    expect(container.querySelector('[data-carrier="assembled"] data')).toBeNull()
    expect(Number(container.querySelector<HTMLDataElement>('[data-carrier="system_prompt"] data')?.value)).toBe(23)
  })

  it('only compares across a Keeper reset when the operator selects that trace', async () => {
    const index = indexTwoTurns()
    const prior = index.entries[1]!
    prior.trace_id = 'before-reset'
    prior.turn_ref = 'before-reset#6'
    const server = serve({ index: () => jsonResponse(index) })
    mount()
    const base = await waitFor(() => {
      const select = container.querySelector<HTMLSelectElement>('[data-testid="keeper-prompt-compare-select"]')
      expect(select).not.toBeNull()
      return select!
    })
    click('[data-view="diff"]')
    expect(server.reads.some(url => url.includes('/prompt-diff?'))).toBe(false)
    fireEvent.change(base, { target: { value: prior.turn_ref } })
    await waitFor(() => expect(server.reads).toContain(
      '/api/v1/keepers/albini/prompt-diff?from=before-reset%236&to=trace-one%237',
    ))
  })

  it('supports keyboard arrow scrubbing on the timeline listbox', async () => {
    const server = serve()
    mount()
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(2))
    const timeline = container.querySelector<HTMLElement>('[data-testid="keeper-prompt-timeline"]')!
    fireEvent.keyDown(timeline, { key: 'ArrowRight' })
    await waitFor(() => expect(server.reads).toContain(CAPTURE_6))
  })

  it('reads provider input parts lazily on open and retries after failure', async () => {
    let fail = true
    const server = serve({
      partZero: () => (fail ? jsonResponse({ error: 'blob store unavailable' }, 503) : jsonResponse(partZeroAnswer)),
    })
    mount()
    await waitFor(() => expect(server.reads).toContain(PROVIDER_7))
    click('[data-view="provider"]')
    const first = await waitFor(() => {
      const found = container.querySelector<HTMLDetailsElement>('[data-testid="keeper-prompt-part"]')
      expect(found).not.toBeNull()
      return found!
    })
    expect(server.reads).not.toContain(PART_ZERO)
    first.open = true
    await waitFor(() => expect(first.querySelector('.ap-error')?.textContent).toContain('읽지 못했습니다'))
    expect(server.count(PART_ZERO)).toBe(1)
    fail = false
    first.open = false
    await flushUi()
    first.open = true
    await waitFor(() => expect(first.querySelector('pre')?.textContent).toBe(SYSTEM_7))
    expect(server.count(PART_ZERO)).toBe(2)
  })

  it('shows empty state when no turns are captured and surfaces decode errors loudly', async () => {
    serve({ index: () => jsonResponse({ schema: PROMPT_CAPTURE_INDEX_SCHEMA, keeper: 'albini', count: 0, skipped_rows: 0, entries: [] }) })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).not.toBeNull())

    render(null, { container })
    resourceCache.clearAll()
    serve({ capture7: () => jsonResponse(capture7({ blocks: [{ id: 'unknown_block', bytes: 1, text: 'x' }] })) })
    mount()
    await waitFor(() => expect(container.querySelector('.ap-error[role="alert"]')?.textContent).toContain('프롬프트를 읽지 못했습니다'))
    expect(container.querySelector('[data-testid="keeper-prompt-block"]')).toBeNull()
  })

  it('sends zero requests for a session without the admin permission', async () => {
    authSession.value = makePlayerSession()
    const server = serve()
    mount()
    await flushUi()
    expect(container.querySelector('[data-testid="keeper-prompt-admin-locked"]')).not.toBeNull()
    expect(server.reads).toEqual([])
  })

  it('surfaces the absent reason directly when /prompt-captures returns 404 and turn-records are empty', async () => {
    serve({
      index: () => jsonResponse({ error: 'not found' }, 404),
      turnRecords: () => jsonResponse(emptyTurnRecords()),
    })
    mount()
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).not.toBeNull())
    const text = textOf('keeper-prompt-not-captured').trim()
    expect(text).toBe('아직 조립한 턴이 없습니다: not found')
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
      turnRecords: () => jsonResponse(emptyTurnRecords()),
      providerInput: () => jsonResponse({ error: 'not found' }, 404),
    })

    mount()
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60))
    expect(textOf('keeper-prompt-load-more')).toContain('180턴')

    // Expanding 60 -> 180 fails with 503: must keep 60 turns, keep nextLimit (180), and show expand error
    click('[data-testid="keeper-prompt-load-more"]')
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-expand-error"]')).not.toBeNull())
    expect(textOf('keeper-prompt-expand-error')).toContain('180턴')
    expect(textOf('keeper-prompt-expand-error')).toContain('capture store overloaded')
    expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(60)
    expect(textOf('keeper-prompt-load-more')).toContain('180턴')

    // Retrying via Load More after 503 clears expands to 180 and clears expand error
    fail180 = false
    click('[data-testid="keeper-prompt-load-more"]')
    await waitFor(() => expect(container.querySelectorAll('[data-testid="keeper-prompt-turn-chip"]')).toHaveLength(180))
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
    await waitFor(() => expect(container.querySelector('[data-testid="keeper-prompt-turns-error"]')).not.toBeNull())
    expect(textOf('keeper-prompt-turns-error')).toContain('턴 기록(/turn-records)을 읽지 못했습니다')
    expect(textOf('keeper-prompt-turns-error')).toContain('turn store crashed')
    expect(container.querySelector('[data-testid="keeper-prompt-not-captured"]')).toBeNull()
  })
})
