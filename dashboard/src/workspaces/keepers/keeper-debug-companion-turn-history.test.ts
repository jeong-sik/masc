// @vitest-environment jsdom

import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { html } from '../../lib/html'
import { emptyTurnRecords } from '../../test-support/keeper-prompt-turns'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isKeeperMemoryInternalsGqlUrl, keeperMemoryInternalsFromLegacy } from '../../test-support/keeper-memory-graphql'
import { toolCallsRead, toolCallsReply } from '../../test-support/tool-calls-graphql'
import {
  parseProviderInputManifestGql,
  parseTurnRecordGql,
  providerInputManifestRelayData,
  providerInputManifestRelayUnavailable,
  turnRecordRelayData,
  turnRecordRelayNotFound,
} from '../../test-support/turn-diagnostics-graphql'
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
  entries: turns.map((turn) => {
    const detail = makeCapture(turn, `turn-${turn}-ctx`)
    return {
      turn_ref: `trace-cmp#${turn}`,
      trace_id: 'trace-cmp',
      absolute_turn: turn,
      captured_at: 1_790_000_000 + turn * 60,
      block_count: 1,
      total_block_bytes: detail.assembled_bytes,
      assembled_bytes: detail.assembled_bytes,
      has_assembled: true,
      system_prompt_bytes: 0,
      has_system_prompt: false,
      blocks: detail.blocks.map(({ id, bytes, sha256, destination }) => ({ id, bytes, sha256, destination })),
    }
  }),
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

describe('KeeperDebugCompanion multi-turn prompt & provider history', () => {
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('loads /prompt-captures + /prompt-capture instead of /last-prompt and switches historical turns', async () => {
    const requested: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requested.push(url)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([9, 8]))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%239')) return jsonResponse(makeCapture(9, 'turn-9-ctx'))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%238')) return jsonResponse(makeCapture(8, 'turn-8-ctx'))
      const pi = parseProviderInputManifestGql(input, init)
      if (pi?.turnRef === 'trace-cmp#9') return jsonResponse(providerInputManifestRelayData('albini', pi.turnRef, makeProviderManifest(9)))
      if (pi?.turnRef === 'trace-cmp#8') return jsonResponse(providerInputManifestRelayData('albini', pi.turnRef, makeProviderManifest(8)))
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'missing', current_error: null, history: [], history_errors: [] })
      if (isKeeperMemoryInternalsGqlUrl(url)) return jsonResponse(keeperMemoryInternalsFromLegacy({ compaction: { epoch_count: 1 } }, 'albini'))
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))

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

  it('tells checkpoints being read, checkpoints that could not be read, and older ones left out apart', async () => {
    const openContext = (checkpoints: Response | Promise<Response>) => {
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([]))
        if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
        if (url.includes('/checkpoints')) return checkpoints
        if (isKeeperMemoryInternalsGqlUrl(url)) return jsonResponse(keeperMemoryInternalsFromLegacy({ compaction: { epoch_count: 1 } }, 'albini'))
        return jsonResponse({ entries: [], turns: [] })
      }) as typeof fetch
      const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
      fireEvent.click(view.getAllByRole('tab')[1]!)
      return { line: () => view.getByText(/History:/).textContent ?? '', unmount: view.unmount }
    }

    let answer: (response: Response) => void = () => undefined
    const read = openContext(new Promise<Response>((resolve) => { answer = resolve }))
    expect(read.line()).toContain('History: …')
    answer(jsonResponse({ error: 'store unavailable' }, 503))
    await waitFor(() => expect(read.line()).toContain('History: —'))
    read.unmount()

    const partial = openContext(jsonResponse({
      current: null,
      current_status: 'unavailable',
      current_error: { kind: 'superseded_version', expected: 3, found: 2 },
      history: [],
      history_errors: [{ kind: 'unreadable', detail: 'a' }, { kind: 'unreadable', detail: 'b' }],
    }))
    await waitFor(() => expect(partial.line()).toContain('expected 3, found 2'))
    expect(partial.line()).toContain('History: 0')
    expect(partial.line()).toMatch(/2개/)
    partial.unmount()
  })

  it('drops only the records whose refresh failed and shows them again on a successful read', async () => {
    let failing: 'KeeperToolCallsReadRecentQuery' | '/raw-traces' | '/checkpoints' | null = null
    const checkpoint = { snapshot_id: 'snapshot-27', message_count: 27, created_at: 100 }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (failing && url.includes(failing)) return jsonResponse({ error: 'read failed' }, 500)
      const calls = toolCallsRead(url)
      if (calls) return toolCallsReply(calls, { calls: [{ tool: 'inspect-note', executionId: 'call-9' }] })
      if (url.includes('/raw-traces')) return jsonResponse({ turns: [{ file: 'trace-42.jsonl' }] })
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([]))
      if (url.includes('/checkpoints')) return jsonResponse({
        current: checkpoint, current_status: 'available', current_error: null, history: [checkpoint], history_errors: [],
      })
      if (isKeeperMemoryInternalsGqlUrl(url)) return jsonResponse(keeperMemoryInternalsFromLegacy({ compaction: { epoch_count: 1 } }, 'albini'))
      throw new Error(`Unexpected request: ${url}`)
    }) as typeof fetch
    const inspect = vi.fn()
    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${inspect} />`)
    const [traceTab, contextTab] = view.getAllByRole('tab')
    const tool = { name: /inspect-note/ }
    const trace = { name: /trace-42\.jsonl/ }
    await view.findByRole('button', tool)
    expect(view.getByRole('button', trace)).toBeTruthy()

    failing = 'KeeperToolCallsReadRecentQuery'
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await waitFor(() => expect(view.queryByRole('button', tool)).toBeNull())
    expect(view.getByRole('button', trace)).toBeTruthy()

    fireEvent.click(contextTab!)
    await view.findByText(/snapshot-27/)
    failing = '/raw-traces'
    fireEvent.click(traceTab!)
    fireEvent.click(await view.findByRole('button', tool))
    expect(view.queryByRole('button', trace)).toBeNull()
    expect(inspect).toHaveBeenCalledWith(expect.objectContaining({ data: expect.objectContaining({ execution_id: 'call-9' }) }))

    failing = '/checkpoints'
    fireEvent.click(contextTab!)
    await waitFor(() => expect(view.queryByText(/snapshot-27/)).toBeNull())
    view.unmount()
  })

  it.each([
    { label: 'legacy last request', exact: false, scope: 'per_request', keep: false },
    { label: 'receipted turn total', exact: true, scope: 'turn_total', keep: false },
    { label: 'receipted last request', exact: true, scope: 'per_request', keep: true },
  ])('applies a disputed settlement to the chart, average and trace pills for $label', async ({ exact, scope, keep }) => {
    const fixture = JSON.parse(readFileSync(
      resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8',
    ).split('\n')[0]!) as Record<string, unknown>
    const entries = [9, 8].map(turn => ({
      diff_vs_prev: null,
      record: {
        ...fixture, keeper: 'albini', turn_ref_status: 'unique', trace_id: 'trace-cmp', turn_ref: `trace-cmp#${turn}`,
        absolute_turn: turn, ts: 1_800_000_000 + turn, runtime_profile: 'runtime-a',
        usage_scope: turn === 9 ? scope : 'per_request', input_provenance: 'measured_request',
        prompt_capture_id: turn === 9 && exact ? SHA_A : undefined,
        input_tokens: 100, output_tokens: 5, cache_read_input_tokens: turn === 9 ? 100 : 20,
        cache_creation_input_tokens: 0,
      },
    }))
    const cache = (n: number) => ({
      state: 'measured', scope: 'client_turn', capture_link: 'exact', runtime_id: 'runtime-a',
      input_tokens: 100, cache_read_input_tokens: n, cache_creation_input_tokens: 0,
    })
    let detail: 'conflict' | 'mismatch' | 'pending' | 'paired' = 'conflict'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/turn-records')) {
        const ts = entries[0]!.record.ts
        return jsonResponse({
          ...emptyTurnRecords(), count: 2, health: 'ok', stale_reason: null, entries,
          latest_ts_unix: ts, latest_age_s: 5,
          latest_ts_iso: new Date(ts * 1000).toISOString().replace('.000Z', 'Z'),
        })
      }
      if (url.pathname.endsWith('/prompt-captures')) {
        const page = makeIndex([9, 8])
        return jsonResponse({ ...page, entries: page.entries.map(entry => entry.absolute_turn === 9
          ? { ...entry, capture_id: SHA_A, client_cache: cache(100) } : entry) })
      }
      if (url.pathname.endsWith('/prompt-capture')) {
        const ref = url.searchParams.get('turn_ref')
        return jsonResponse(ref === 'trace-cmp#8' ? makeCapture(8, 'turn-8-ctx')
          : {
              ...makeCapture(9, 'turn-9-ctx'), capture_id: detail === 'mismatch' ? SHA_B : SHA_A,
              client_cache: detail === 'pending' ? { state: 'unreported' } : cache(detail === 'paired' ? 100 : 80),
            })
      }
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch
    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    const selectTab = (name: string) => fireEvent.click(view.getByRole('tab', { name }))
    const choose = (turn: number) => {
      const select = view.getByTestId('companion-turn-select') as HTMLSelectElement
      select.value = `trace-cmp#${turn}`
      fireEvent(select, new Event('change', { bubbles: true }))
    }
    const average = () => view.container.querySelector('[aria-label="최근 60턴 캐시 적중률 (%)"]')?.textContent
    selectTab('컨텍스트')
    await waitFor(() => expect(view.getByTestId('keeper-cache-panel').dataset.cacheRange).toBe('conflict'))
    expect(Boolean(view.getByTestId('keeper-cache-panel').querySelector('[data-request="last"]'))).toBe(keep)
    expect(average()).toContain(keep ? '60% (2턴)' : '20% (1턴)')
    expect(average()).not.toContain('100%')
    choose(8)
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #8'))
    expect(average()).toContain(keep ? '60% (2턴)' : '20% (1턴)')
    selectTab('실행 추적')
    await waitFor(() => {
      const hits = view.getAllByTestId('companion-turn-cache-hit')
      expect(hits).toHaveLength(keep ? 2 : 1)
      expect(hits.some(el => el.textContent?.includes('100%'))).toBe(keep)
    })
    // An unrelated capture can mask a dispute, then a matching body
    // may arrive without its settlement. Neither event resolves it.
    detail = 'mismatch'
    selectTab('컨텍스트')
    await view.findByTestId('companion-turn-select')
    choose(9)
    await view.findByText(/서로 다른 준비본/)
    expect(average()).toContain('20% (1턴)')
    choose(8)
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #8'))
    detail = 'pending'
    choose(9)
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #9'))
    expect(view.getByTestId('keeper-cache-panel').dataset.cacheRange).toBe('conflict')
    expect(average()).toContain(keep ? '60% (2턴)' : '20% (1턴)')
    selectTab('실행 추적')
    await waitFor(() => expect(view.getAllByTestId('companion-turn-cache-hit')).toHaveLength(keep ? 2 : 1))

    detail = 'paired'
    selectTab('컨텍스트')
    await view.findByTestId('companion-turn-select')
    choose(9)
    await waitFor(() => expect(view.getByTestId('keeper-cache-panel').dataset.cacheRange).toBe('aggregate'))
    selectTab('실행 추적')
    await waitFor(() => expect(view.getAllByTestId('companion-turn-cache-hit')).toHaveLength(2))
    view.unmount()
  })

  it('keeps the cache bar on the captured turn when the recent window differs or fails', async () => {
    const base = JSON.parse(readFileSync(
      resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8',
    ).split('\n')[0]!) as Record<string, unknown>
    const row = (turn: number, read: number) => ({
      diff_vs_prev: null,
      record: {
        ...base, keeper: 'albini', turn_ref_status: 'unique', trace_id: 'trace-cmp', turn_ref: `trace-cmp#${turn}`,
        absolute_turn: turn, ts: 1_800_000_000 + turn,
        usage_scope: 'per_request', input_provenance: 'measured_request',
        input_tokens: 100, output_tokens: 5, cache_read_input_tokens: read, cache_creation_input_tokens: 0,
      },
    })
    const recent = row(10, 80)
    const lookups: string[] = []
    let windowFailed = false
    let preparedAgain = false
    let staleBody = false
    let conflictingReading = false
    const cache = (read: number) => conflictingReading ? {
      state: 'measured', scope: 'client_turn', capture_link: 'exact', runtime_id: 'runtime-a',
      input_tokens: 100, cache_read_input_tokens: read, cache_creation_input_tokens: 0,
    } : undefined
    let staleProvider = false
    let recordId: string | undefined
    let issue: 'duplicate' | 'unverified' | undefined
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      const captured = windowFailed ? 11 : 9
      const pi = parseProviderInputManifestGql(input, init)
      if (pi) {
        if (url.searchParams.get('keeperInputPreparation') !== 'promptCaptureId') return jsonResponse({}, 400)
        const manifest = makeProviderManifest(captured)
        return jsonResponse(providerInputManifestRelayData(pi.keeper, pi.turnRef, {
          ...manifest, captured_at: manifest.captured_at + 1,
          prompt_capture_id: staleProvider ? SHA_B : SHA_A,
          wire: { ...manifest.wire, capture_id: staleProvider ? SHA_A : 'trace-run' },
        }))
      }
      const tr = parseTurnRecordGql(input, init)
      if (tr) {
        lookups.push(tr.turnRef)
        return tr.turnRef === 'trace-cmp#9'
          ? jsonResponse(turnRecordRelayData('albini', tr.turnRef, {
              ...row(9, 35).record, prompt_capture_issue: issue,
              prompt_capture_id: url.searchParams.get('keeperInputPreparation') === 'promptCaptureId'
                ? recordId : undefined,
            }))
          : jsonResponse(turnRecordRelayNotFound('albini', tr.turnRef, 'absent'))
      }
      if (url.pathname.endsWith('/prompt-captures')) {
        const page = makeIndex([captured])
        if (preparedAgain && !windowFailed) page.entries[0]!.captured_at = recent.record.ts + 1
        return jsonResponse({ ...page, entries: page.entries.map(entry => ({
          ...entry, capture_id: SHA_A, client_cache: cache(100),
        })) })
      }
      if (url.pathname.endsWith('/prompt-capture')) {
        return jsonResponse({ ...makeCapture(captured, `turn-${captured}-ctx`), capture_id: staleBody ? SHA_B : SHA_A, client_cache: cache(80) })
      }
      if (url.pathname.endsWith('/turn-records')) {
        if (windowFailed) return jsonResponse({ error: { message: 'unavailable' } }, 503)
        return jsonResponse({
          ...emptyTurnRecords(), count: 1, health: 'ok', stale_reason: null,
          latest_ts_unix: recent.record.ts, latest_age_s: 5,
          latest_ts_iso: new Date(recent.record.ts * 1000).toISOString().replace('.000Z', 'Z'),
          entries: [recent],
        })
      }
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch
    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #9'))
    await waitFor(() => {
      const panel = view.getByTestId('keeper-cache-panel')
      expect(panel.dataset.turnRef).toBe('trace-cmp#9')
      const meter = panel.querySelector<SVGSVGElement>('[role="meter"]')
      expect(Number(meter?.getAttribute('aria-valuenow'))).toBe(35)
      expect(Number(meter?.getAttribute('aria-valuemax'))).toBe(100)
      expect(Number(meter?.querySelector('rect')?.getAttribute('width'))).toBe(35)
    })
    expect(lookups).toEqual(['trace-cmp#9'])

    await view.findByTestId('companion-provider-summary')
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    staleProvider = true
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await view.findByText(/선택한 준비본과 제공자 입력의 연결/)
    expect(view.queryByTestId('companion-provider-summary')).toBeNull()
    expect(view.getByTestId('companion-prompt-summary')).toBeTruthy()
    await view.findByTestId('keeper-cache-panel')
    staleProvider = false
    // Same clock, turn and blocks, but the detail comes from another attempt.
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    staleBody = true
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await view.findByText(/서로 다른 준비본/)
    expect(view.queryByTestId('keeper-cache-panel')).toBeNull()
    expect(view.queryByTestId('companion-prompt-summary')).toBeNull()
    expect(view.queryByTestId('companion-provider-summary')).toBeNull()
    await waitFor(() => expect(lookups).toEqual(['trace-cmp#9', 'trace-cmp#9', 'trace-cmp#9']))

    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    staleBody = false
    preparedAgain = true
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(lookups).toEqual(['trace-cmp#9', 'trace-cmp#9', 'trace-cmp#9', 'trace-cmp#9']))
    await waitFor(() => expect(view.queryByTestId('keeper-cache-panel')).toBeNull())

    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    windowFailed = true
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #11'))
    await waitFor(() => expect(lookups).toContain('trace-cmp#11'))
    expect(view.queryByTestId('keeper-cache-panel')).toBeNull()
    expect(lookups).toEqual(['trace-cmp#9', 'trace-cmp#9', 'trace-cmp#9', 'trace-cmp#9', 'trace-cmp#11'])

    // No individual record is available. Neither of the two measurements
    // can speak for the other, but the verified prompt is still readable.
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    conflictingReading = true
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('keeper-cache-panel').dataset.cacheRange).toBe('conflict'))
    expect(view.getByTestId('keeper-cache-panel').querySelector('[role="meter"]')).toBeNull()
    expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #11')
    conflictingReading = false

    // Same turn, same time and same counters. Only the handoff receipt differs.
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    preparedAgain = false
    windowFailed = false
    recordId = SHA_B
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await view.findByText(/개별 요청 수치를 제외/)
    expect(view.getByTestId('keeper-cache-panel').querySelector('[role="meter"]')).toBeNull()
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    recordId = SHA_A
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('keeper-cache-panel')
      .querySelector('[role="meter"]')?.getAttribute('aria-valuenow')).toBe('35'))
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    issue = 'duplicate'
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await view.findByText(/하나로 특정할 수 없어/)
    expect(view.getByTestId('keeper-cache-panel').querySelector('[role="meter"]')).toBeNull()
    view.unmount()
  })

  it('auto-follows a newer turn when returning to Context without an explicit user selection', async () => {
    let availableTurns: number[] = [9, 8]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex(availableTurns))
      const capMatch = url.match(/prompt-capture\?turn_ref=trace-cmp%23(\d+)/)
      if (capMatch) {
        const n = Number(capMatch[1])
        return jsonResponse(makeCapture(n, `turn-${n}-ctx`))
      }
      const pi = parseProviderInputManifestGql(input, init)
      if (pi) {
        const m = pi.turnRef.match(/^trace-cmp#(\d+)$/)
        if (m) return jsonResponse(providerInputManifestRelayData(pi.keeper, pi.turnRef, makeProviderManifest(Number(m[1]))))
      }
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'missing', current_error: null, history: [], history_errors: [] })
      if (isKeeperMemoryInternalsGqlUrl(url)) return jsonResponse(keeperMemoryInternalsFromLegacy({ compaction: { epoch_count: 1 } }, 'albini'))
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #9'))
    expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-9')

    // Switch to Trace while turn #10 lands, then return to Context -> must follow #10.
    fireEvent.click(view.getByRole('tab', { name: '실행 추적' }))
    availableTurns = [10, 9, 8]
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))

    await waitFor(() => expect(view.getByTestId('companion-prompt-summary').textContent).toContain('Turn #10'))
    await waitFor(() => expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-10'))
    expect((view.getByTestId('companion-turn-select') as HTMLSelectElement).value).toBe('trace-cmp#10')
    view.unmount()
  })

  it('clears previous turn prompt and provider summaries when switching to a turn whose read fails with 500', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/prompt-captures')) return jsonResponse(makeIndex([9, 8]))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%239')) return jsonResponse(makeCapture(9, 'turn-9-ctx'))
      if (url.includes('/prompt-capture?turn_ref=trace-cmp%238')) return jsonResponse({ error: 'store unavailable' }, 503)
      const pi = parseProviderInputManifestGql(input, init)
      if (pi?.turnRef === 'trace-cmp#9') return jsonResponse(providerInputManifestRelayData(pi.keeper, pi.turnRef, makeProviderManifest(9)))
      if (pi?.turnRef === 'trace-cmp#8') return jsonResponse(providerInputManifestRelayUnavailable(pi.keeper, pi.turnRef, 'internal error'))
      if (url.includes('/turn-records')) return jsonResponse(emptyTurnRecords())
      if (url.includes('/checkpoints')) return jsonResponse({ current: null, current_status: 'missing', current_error: null, history: [], history_errors: [] })
      if (isKeeperMemoryInternalsGqlUrl(url)) return jsonResponse(keeperMemoryInternalsFromLegacy({ compaction: { epoch_count: 1 } }, 'albini'))
      return jsonResponse({ entries: [], turns: [] })
    }) as typeof fetch

    const view = render(html`<${KeeperDebugCompanion} keeperName="albini" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(view.getByTestId('companion-provider-summary').textContent).toContain('claude-turn-9'))

    const select = view.getByTestId('companion-turn-select') as HTMLSelectElement
    select.value = 'trace-cmp#8'
    fireEvent(select, new Event('change', { bubbles: true }))

    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('제공자 입력'))
    expect(view.queryByTestId('companion-provider-summary')).toBeNull()
    expect(view.queryByTestId('companion-prompt-summary')).toBeNull()
    expect(view.container.textContent).not.toContain('claude-turn-9')
    view.unmount()
  })
})
