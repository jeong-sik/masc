// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { html } from '../../lib/html'
import { render, fireEvent, waitFor, within } from '@testing-library/react'
import { authSession } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { toolCallsRead, toolCallsReply } from '../../test-support/tool-calls-graphql'
import {
  parseProviderInputManifestGql,
  parseProviderInputPartGql,
  parseTurnRecordGql,
  providerInputManifestRelayData,
  providerInputPartRelayData,
  turnRecordRelayData,
  turnRecordRelayNotFound,
} from '../../test-support/turn-diagnostics-graphql'
import { fetchKeeperPromptCaptureApi } from './keeper-prompt-api'
import { fetchKeeperProviderInputApi, fetchKeeperTurnRecordsApi } from './keeper-turn-evidence-api'
import { buildContextFillSeries, KeeperDebugCompanion } from './keeper-debug-companion'
import { buildTurnCacheHitSeries } from './turn-cache-hit'
import { KeeperChatTab } from './keeper-chat-tab'
import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the debug companion', () => {
  setUpKeeperScreens()

  it('compares only adjacent compatible context readings', () => {
    const sampleRecord: TurnRecordEntry = {
      request_observations: [],
      execution_ids: [],
      keeper: 'code-reviewer-sister',
      agent_name: 'keeper-code-reviewer-sister-agent',
      trace_id: 'tr1',
      absolute_turn: 10,
      turn_ref: 'tr1#10',
      turn_kind: 'direct',
      runtime_profile: 'default',
      usage_scope: 'per_request',
      input_provenance: 'measured_request',
      input_components: [],
      request_runtime_profile: null,
      request_body_bytes: null,
      response_observed_model_input: null,
      input_tokens: 100_000,
      cache_read_input_tokens: 70_000,
      cache_creation_input_tokens: 10_000,
      output_tokens: 5_000,
      context_window: 200_000,
      ts: 1_700_000_000,
      blocks: [],
      raw_trace_run_ref: null,
    }
    // input_tokens (100k) already includes cached tokens (70k + 10k) — must NOT double-count to 180k (90%)!
    const series = buildContextFillSeries([
      { ...sampleRecord, absolute_turn: 1, ts: 100, input_tokens: 100_000, cache_read_input_tokens: 70_000, cache_creation_input_tokens: 10_000 },
      { ...sampleRecord, absolute_turn: 2, ts: 200, input_tokens: 40_000, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 },
    ])
    expect(series.data[1]).toEqual([50, 20])
    expect(series.fillDropTurns).toEqual([2])

    const from = { ...sampleRecord, absolute_turn: 1, ts: 100, input_tokens: 114_000 }
    const to = { ...sampleRecord, absolute_turn: 2, ts: 200, input_tokens: 64_000 }
    expect(buildContextFillSeries([from, to]).fillDropTurns).toEqual([2])
    expect(buildContextFillSeries([from, { ...to, input_tokens: 64_001 }]).fillDropTurns).toEqual([])

    const full = { ...sampleRecord, absolute_turn: 1, ts: 100, input_tokens: 180_000 }
    const smaller = { ...sampleRecord, absolute_turn: 2, ts: 200, input_tokens: 50_000 }
    for (const changed of [
      { trace_id: 'after-reset' },
      { runtime_profile: 'another-client' },
      { request_runtime_profile: 'a-fallback' },
      { selected_model: 'another-model' },
      { context_window: 400_000 },
      { provider_context_window: 200_000 },
      { input_provenance: 'agent_held_context' as const },
      { absolute_turn: 5 },
    ]) {
      expect(buildContextFillSeries([full, { ...smaller, ...changed }]).fillDropTurns).toEqual([])
    }
    const reset = [
      { ...smaller, ts: 300, trace_id: 'next', absolute_turn: 1 },
      { ...full, ts: 100, absolute_turn: 98 },
      { ...full, ts: 100, absolute_turn: 99 },
    ]
    const fill = buildContextFillSeries(reset)
    expect(fill.data[0]).toEqual([100, 100.001, 300])
    expect(fill.data[0]).toEqual(buildTurnCacheHitSeries(reset).data[0])
    expect(fill.data[1]).toEqual([90, 90, 25])
    expect(fill.fillDropTurns).toEqual([])

    // A turn total sums every request of its turn (an ACP turn written before
    // #54872), and an input above its window is no fill either. Both are gaps,
    // never points at the ceiling or evidence of a drop over a gap.
    const gaps = buildContextFillSeries([
      { ...sampleRecord, absolute_turn: 1, ts: 100, input_tokens: 100_000 },
      { ...sampleRecord, absolute_turn: 2, ts: 200, usage_scope: 'turn_total', input_tokens: 900_000 },
      { ...sampleRecord, absolute_turn: 3, ts: 300, input_tokens: 300_000 },
      { ...sampleRecord, absolute_turn: 4, ts: 400, input_tokens: 20_000 },
    ])
    expect(gaps.data[1]).toEqual([50, null, null, 10])
    expect(gaps.fillDropTurns).toEqual([])

    // An ACP Keeper on a build before #54872 writes only turn totals: no turn
    // is a fill, so the chart gets no points and shows its empty label.
    const totals = buildContextFillSeries([
      { ...sampleRecord, absolute_turn: 1, ts: 100, usage_scope: 'turn_total', input_tokens: 1_897_206 },
      { ...sampleRecord, absolute_turn: 2, ts: 200, usage_scope: 'turn_total', input_tokens: 7_520_731 },
    ])
    expect(totals.data).toEqual([[], []])
    expect(totals.fillDropTurns).toEqual([])

    // Rows with invalid/zero ts must be excluded instead of plotting absolute_turn onto the Unix time axis
    const filteredTs = buildContextFillSeries([
      { ...sampleRecord, absolute_turn: 1, ts: 0, input_tokens: 100_000 },
      { ...sampleRecord, absolute_turn: 2, ts: 1_700_000_000, input_tokens: 80_000 },
    ])
    expect(filteredTs.data).toEqual([[1_700_000_000], [40]])
  })

  it('loads Debug Companion traces only when opened, even in a wide chat', async ({ onTestFinished }) => {
    const originalWidth = window.innerWidth
    vi.stubGlobal('innerWidth', 1365)
    onTestFinished(() => { vi.stubGlobal('innerWidth', originalWidth) })
    const traceReads: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const path = new URL(String(input), window.location.href).pathname
      const endpoint = path.split('/').at(-1)
      const calls = toolCallsRead(input)
      if (endpoint === 'turn-records' || endpoint === 'raw-traces') traceReads.push(endpoint)
      if (calls) {
        traceReads.push('tool calls')
        return toolCallsReply(calls)
      }
      const body = path.endsWith('/chat/history/page')
        ? { messages: [], has_more: false, next_cursor: null }
        : {}
      return Response.json(body)
    })
    vi.stubGlobal('fetch', mockFetch)
    const view = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(mockFetch.mock.calls.some(([url]) => String(url).includes('/chat/history/page'))).toBe(true)
    })
    expect(view.getByRole('button', { name: /Debug 열기/ })).toBeTruthy()
    expect(traceReads).toEqual([])

    fireEvent.keyDown(window, { key: '.', metaKey: true })
    expect(await view.findByRole('tab', { name: '실행 추적' })).toBeTruthy()
    await waitFor(() => expect([...traceReads].sort()).toEqual(['raw-traces', 'tool calls', 'turn-records']))

    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(view.queryByRole('tab', { name: '실행 추적' })).toBeNull()
  })

  it('reads debug companion turn records with the turn inspector decoder', async () => {
    // Unmodified writer output; the OCaml codec suite reads the same file.
    const record = JSON.parse(readFileSync(
      resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8',
    ).split('\n')[0]!) as Record<string, unknown>
    const keeper = String(record.keeper)
    const ts = Number(record.ts)
    const canonical = {
      keeper, count: 1, skipped_rows: 0, source: 'turn_record',
      producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
      durable_store: `.masc/keepers/${keeper}/turn-records`,
      dashboard_surface: '/api/v1/keepers/:name/turn-records',
      freshness_slo_s: 300, live_turn_in_progress: false,
      live_turn_started_at_unix: null, live_turn_last_progress_at_unix: null,
      latest_ts_unix: ts, latest_ts_iso: new Date(Math.floor(ts) * 1000).toISOString().replace('.000Z', 'Z'),
      latest_age_s: 10, health: 'ok', stale_reason: null,
      memory_os: {
        keeper, snapshot_store: `.masc/keepers/${keeper}.memory-current.json`, recall_enabled: true,
        revision: 0, updated_at: null, update_source: null, read_errors: [],
        facts: { shown: 0, current: 0, items: [] },
        change: { added: [], removed: [], retained: 0, invalidated: [] },
      },
      entries: [{ record, diff_vs_prev: null }],
    }
    // The shape the companion's own decoder used to accept: no usage scope,
    // no provenance, and unknown values filled in.
    const lenient = {
      keeper, count: 1, live_turn_in_progress: false, health: 'ok',
      entries: [{
        record: { trace_id: 'tr1', absolute_turn: 2, turn_ref: 'tr1#2', turn_kind: 'direct', runtime_profile: 'default', ts: 100, blocks: [], raw_trace_run_ref: null },
        diff_vs_prev: null,
      }],
    }
    let body: unknown = canonical
    vi.stubGlobal('fetch', vi.fn(async () =>
      new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })))

    const read = await fetchKeeperTurnRecordsApi(keeper, 60)
    expect(read.ok).toBe(true)
    if (read.ok) {
      expect(read.value.entries[0]?.record.usage_scope).toBe('per_request')
      expect(read.value.entries[0]?.record.input_tokens).toBe(18000)
    }

    body = lenient
    const drift = await fetchKeeperTurnRecordsApi(keeper, 60)
    expect(drift.ok).toBe(false)
    if (!drift.ok) expect(drift.error).toMatchObject({ kind: 'decode', code: 'schema_drift' })
  })

  it('reads the debug companion turn prompt capture and provider input as the server writes them', async () => {
    // `handle_prompt_capture_get` and `manifest_to_json`: the manifest's wire is
    // written field by field, so its phase is the constructor name as a string.
    const promptCapture = {
      schema: 'masc.prompt-capture.v1',
      keeper: 'albini', dashboard_surface: '/api/v1/keepers/:name/prompt-capture',
      turn_ref: 'tr1#2', captured_at: 1795000000.25, trace_id: 'tr1', absolute_turn: 2,
      blocks: [{
        id: 'dynamic_context', bytes: 5,
        sha256: '18505bf38d38c7f14a82945bdef1b5ba570e7cc275a41dd4844745943d23d547',
        destination: 'extra_context', text: 'now.\n',
      }],
      assembled: 'now.\n', assembled_bytes: 5, system_prompt: null, system_prompt_partition: null,
    }
    const manifest = {
      dashboard_surface: '/api/v1/keepers/:name/provider-input', schema: 'masc.provider-input-manifest.v1',
      keeper: 'albini', trace_id: 'tr1', absolute_turn: 2, turn_ref: 'tr1#2', runtime_profile: 'local',
      captured_at: 1795000000.5,
      wire: {
        phase: 'Pre_dispatch_serialization', capture_id: null, provider: 'openai-compatible', model: 'm',
        http_codec: 'responses', stream: true, body_bytes: 2048, body_sha256: 'a'.repeat(64),
      },
      parts: [{ index: 0, kind: 'message', role: 'user', bytes: 12, sha256: 'b'.repeat(64) }],
    }
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const pi = parseProviderInputManifestGql(input, init)
      const body = url.includes('/prompt-capture?')
        ? promptCapture
        : pi
          ? providerInputManifestRelayData(pi.keeper, pi.turnRef, manifest)
          : {}
      return new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    const prompt = await fetchKeeperPromptCaptureApi('albini', 'tr1#2')
    expect(prompt.ok && prompt.value.blocks.map(b => b.id)).toEqual(['dynamic_context'])
    const input = await fetchKeeperProviderInputApi('albini', 'tr1#2')
    expect(input.ok && [input.value.wire.provider, input.value.wire.model, input.value.wire.bodyBytes, input.value.parts.length])
      .toEqual(['openai-compatible', 'm', 2048, 1])
  })

  it('opens the selected answer’s bound model input and only shows confirmed automatic memory', async () => {
    const keeper = makeRosterKeeper()
    const sourceTurn = JSON.parse(readFileSync(
      resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8',
    ).split('\n')[0]!) as Record<string, unknown>
    const memoryId = 'sha256:' + 'c'.repeat(64)
    const factVersion = 'sha256:' + 'd'.repeat(64)
    const automaticMemoryId = 'sha256:' + 'e'.repeat(64)
    const automaticFactVersion = 'sha256:' + 'f'.repeat(64)
    const retrievalId = '019abc01-e34a-7500-b8d9-94de1ca1c79a'
    const toolResult = {
      query: 'tolerance', source: 'current', retrieval_id: retrievalId,
      matches: [{
        memory_id: memoryId,
        text: 'Current tolerance is 9121µs.',
        store: 'current_memory_snapshot',
        fact_version: factVersion,
      }],
    }
    const text = JSON.stringify({
      role: 'tool',
      content_blocks: [{
        type: 'tool_result',
        content: JSON.stringify(toolResult),
        tool_result_json: toolResult,
      }],
    })
    const part = { index: 0, kind: 'message', role: 'tool', bytes: new TextEncoder().encode(text).length, sha256: 'a'.repeat(64) }
    const automaticContext = 'The automatic context remembers the relay tolerance.'
    const automaticContextText = JSON.stringify({ role: 'user', content_blocks: [{ type: 'text', text: automaticContext }] })
    const automaticContextPart = {
      index: 1, kind: 'message', role: 'user', bytes: new TextEncoder().encode(automaticContextText).length, sha256: '3'.repeat(64),
    }
    const otherUserPart = { index: 2, kind: 'message', role: 'user', bytes: 23, sha256: '4'.repeat(64) }
    const requestBodyBytes = 123_456
    const requestBodySha256 = 'b'.repeat(64)
    const observedTurns: string[] = []
    const observedReplyIds: string[] = []
    const readParts: { replyId: string | null; turnRef: string; index: number }[] = []
    const readFormationOrigins: (string | null)[] = []
    const readFormationReplyIds: (string | null)[] = []
    const exactTurnReads: string[] = []
    let mapping: 'merged' | 'omitted' | 'unknown' = 'merged'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      const reply = (data: unknown) => new Response(JSON.stringify(data), { headers: { 'Content-Type': 'application/json' } })
      if (url.pathname.endsWith('/chat/history/page')) {
        return reply({
          messages: [
            { id: 'prior-bound', role: 'assistant', content: 'Prior bound reply', ts: 1_800_000_050, turn_ref: 'trace#0' },
            { id: 'old', role: 'assistant', content: 'Earlier reply', ts: 1_800_000_100, turn_ref: 'trace#1' },
            { id: 'middle', role: 'assistant', kind: 'tool_call', content: 'Tool-only row', ts: 1_800_000_150, turn_ref: 'trace#2' },
            { id: 'same-turn', role: 'assistant', content: 'A different reply for the same turn',
              ts: 1_800_000_180, turn_ref: 'trace#2',
              delivery_key: { kind: 'operation', operation_id: 'op-older-reply' }, transcript_slot: { kind: 'terminal_result' } },
            { id: 'new', role: 'assistant', content: '9121µs', ts: 1_800_000_200, turn_ref: 'trace#2',
              delivery_key: { kind: 'operation', operation_id: 'op-new-reply' }, transcript_slot: { kind: 'terminal_result' } },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.pathname.endsWith('/chat/operations')) return reply(queuedOperations())
      const replyId = url.searchParams.get('reply_id')
      const piGql = parseProviderInputManifestGql(input, init)
      const partGql = parseProviderInputPartGql(input, init)
      const trGql = parseTurnRecordGql(input, init)
      const turnRef = piGql?.turnRef ?? partGql?.turnRef ?? trGql?.turnRef ?? url.searchParams.get('turn_ref') ?? (replyId === null ? '' : 'trace#2')
      const exactManifest = url.pathname.endsWith('/reply-evidence')
      if (exactManifest || piGql !== null) {
        if (exactManifest) observedReplyIds.push(replyId ?? '')
        else observedTurns.push(turnRef)
        const replyEvidence = exactManifest || piGql?.includeReplyEvidence === true
        const manifest = {
          dashboard_surface: '/api/v1/keepers/:name/provider-input',
          schema: 'masc.provider-input-manifest.v1',
          keeper: keeper.name,
          trace_id: 'trace',
          absolute_turn: Number(turnRef.split('#')[1]),
          turn_ref: turnRef,
          runtime_profile: 'local',
          captured_at: 1_800_000_175,
          wire: {
            phase: 'Pre_dispatch_serialization', capture_id: 'capture', provider: exactManifest ? 'anthropic' : 'ollama',
            model: exactManifest ? 'claude-fixture' : 'unbound-old-model',
            http_codec: 'anthropic-messages', stream: false, body_bytes: requestBodyBytes, body_sha256: requestBodySha256,
          },
          parts: [part, automaticContextPart, otherUserPart],
          ...(replyEvidence && turnRef === 'trace#0'
            ? { reply_request: { node_id: 'provider-request-prior' } }
            : {}),
          ...(replyEvidence && turnRef === 'trace#2' ? {
            reply_request: { node_id: 'provider-request-3' },
            ...(exactManifest && mapping !== 'unknown' ? { wire_message_rows: [mapping === 'omitted' ? [0] : [0, 1]] } : {}),
            automatic_memory_digest: {
              part_index: 1,
              snapshot_revision: 23,
              facts: [{ memory_id: automaticMemoryId, fact_version: automaticFactVersion }],
            },
          } : {}),
        }
        if (!exactManifest) return reply(providerInputManifestRelayData(keeper.name, turnRef, manifest))
        const base = { schema: 'masc.keeper-reply-evidence.v1', keeper: keeper.name, reply_id: replyId, turn_ref: turnRef }
        return reply(replyId === 'new'
          ? { ...base, status: 'captured', manifest }
          : { ...base, status: 'storage_failed' })
      }
      if (url.pathname.endsWith('/reply-evidence/part') || partGql !== null) {
        const index = partGql !== null ? partGql.index : Number(url.searchParams.get('index'))
        readParts.push({ replyId, turnRef, index })
        const content = {
          dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
          schema: 'masc.provider-input-part.v1',
          keeper: keeper.name, turn_ref: turnRef,
          ...(index === automaticContextPart.index
            ? { part: automaticContextPart, text: automaticContextText }
            : { part, text }),
        }
        if (partGql !== null) return reply(providerInputPartRelayData(keeper.name, turnRef, content))
        return reply({ schema: 'masc.keeper-reply-evidence-part.v1', keeper: keeper.name, reply_id: replyId, turn_ref: turnRef, content })
      }
      if (url.pathname.endsWith('/provider-input/memory-formation')) {
        const origin = url.searchParams.get('origin')
        readFormationOrigins.push(origin)
        readFormationReplyIds.push(replyId)
        const binding = replyId === null ? {} : { reply_id: replyId }
        if (origin === 'automatic_digest') return reply({
          ...binding, schema: 'masc.reply-automatic-memory-formation.v1', turn_ref: turnRef,
          part_index: Number(url.searchParams.get('index')), snapshot_revision: 23,
          facts: [{
            memory_id: automaticMemoryId, fact_version: automaticFactVersion,
            claim: 'Retained automatic relay tolerance', status: 'complete',
            events: [{ kind: 'recorded', at_unix: 1_800_000_100, turn_refs: ['trace#1'] }],
          }],
        })
        return reply({
          ...binding, schema: 'masc.reply-memory-formation.v1', retrieval_id: retrievalId, memory_id: memoryId,
          fact_version: factVersion, status: 'complete',
          events: [{ kind: 'recorded', at_unix: 1_800_000_100, turn_refs: ['trace#1'] }],
        })
      }
      if (trGql !== null && trGql.turnRef === 'trace#1') {
        exactTurnReads.push(turnRef)
        return reply(turnRecordRelayData(keeper.name, turnRef, {
          ...sourceTurn, turn_ref_status: 'unique', keeper: keeper.name, trace_id: 'trace', absolute_turn: 1, turn_ref: turnRef,
          usage_scope: 'per_request', input_tokens: 100_000, output_tokens: 1_000,
          cache_read_input_tokens: 85_000, cache_creation_input_tokens: undefined,
        }))
      }
      return reply({ rows: [] })
    }))

    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const [priorBound, old, sameTurn, latest] = await chat.findAllByTestId('chat-reply-evidence')
    expect(chat.getAllByTestId('chat-reply-evidence')).toHaveLength(4)
    expect(observedTurns).toEqual([])

    fireEvent.click(old!)
    const unbound = await chat.findByTestId('keeper-reply-evidence-unbound')
    expect(unbound.parentElement?.textContent).not.toContain('unbound-old-model')
    expect(readParts).toEqual([])

    fireEvent.click(priorBound!)
    const prior = await chat.findByTestId('keeper-reply-evidence-confirmed')
    expect(prior.textContent).toContain('provider-request-prior')
    expect(prior.textContent).not.toContain('자동 기억')

    fireEvent.click(sameTurn!)
    expect(await chat.findByText('이 답변의 요청 입력을 보관하지 못했습니다.')).toBeTruthy()
    expect(observedReplyIds).toEqual(['same-turn'])
    expect(observedTurns).toEqual(['trace#1', 'trace#0'])

    fireEvent.click(latest!)
    const confirmed = await chat.findByTestId('keeper-reply-evidence-confirmed')
    expect(confirmed.textContent).toContain('claude-fixture')
    const observedRequest = within(confirmed).getByRole('region', { name: '이 답변을 생성한 요청' })
    expect(within(observedRequest).getByText('기록 시각').querySelector('time')?.dateTime)
      .toBe(new Date(1_800_000_175 * 1000).toISOString())
    const requestSummary = within(observedRequest).getByText('요청 기록', { selector: 'summary' })
    const requestDetails = requestSummary.closest('details')!
    expect(requestDetails.open).toBe(false)
    fireEvent.click(requestSummary)
    expect(requestDetails.open).toBe(true)
    expect(within(requestDetails).getByText('전송 직전에 직렬화된 요청 본문을 관측했습니다.')).toBeTruthy()
    expect(within(requestDetails).getByText('provider-request-3')).toBeTruthy()
    expect(within(requestDetails).getByText('123,456 바이트')).toBeTruthy()
    expect(within(requestDetails).getByText(requestBodySha256)).toBeTruthy()
    expect(confirmed.textContent).not.toContain(automaticMemoryId)
    expect(confirmed.textContent).not.toContain(automaticFactVersion)
    expect(within(confirmed).queryByRole('button', { name: '근거 대화' })).toBeNull()
    const pane = chat.getByTestId('keeper-reply-evidence')
    expect(pane.querySelector('blockquote')?.textContent).toBe('9121µs')
    expect(Array.from(pane.querySelectorAll('time'), (element) => element.dateTime)).toEqual([
      new Date(1_800_000_200 * 1000).toISOString(),
      new Date(1_800_000_175 * 1000).toISOString(),
    ])
    expect(observedTurns).toEqual(['trace#1', 'trace#0'])
    expect(observedReplyIds).toEqual(['same-turn', 'new'])
    expect(readParts).toEqual([])
    expect(readFormationOrigins).toEqual([])
    expect(within(confirmed).queryByRole('list', { name: '저장된 입력 순서' })).toBeNull()
    expect(within(confirmed).getByText('제공자 요청 메시지')).toBeTruthy()
    expect(within(confirmed).queryByRole('list', { name: '실제 요청 메시지 순서' })).toBeNull()
    const inputOverview = within(confirmed).getByRole('list', { name: '입력 유형별 바로 열기' })
    expect(within(inputOverview).getAllByRole('button').map((button) => button.getAttribute('aria-label')))
      .toEqual(['도구 결과 1개 · 입력 01 열기', '자동 기억 포함 1개 · 입력 02 형성 보기', '사용자 역할 메시지 1개 · 입력 03 열기'])
    const memory = within(confirmed).getByRole('region', { name: '보관 입력에서 확인한 기억' })
    const rowLink = within(memory).getByRole('button', { name: '자동 기억 · 요청 메시지 1 보기' })
    fireEvent.click(rowLink)
    const sourceRow = await within(confirmed).findByRole('listitem', { name: '요청 메시지 01' })
    const sourceInput = within(sourceRow).getByRole('button', { name: '입력 02 · 자동 기억' })
    await waitFor(() => expect(document.activeElement).toBe(sourceInput))
    expect(sourceInput.getAttribute('aria-current')).toBe('true')
    expect(readParts).toEqual([])
    expect(readFormationOrigins).toEqual([])
    const automaticFormation = within(memory).getByRole('button', { name: '형성 기록' })
    const memoryJump = within(inputOverview).getByRole('button', { name: '자동 기억 포함 1개 · 입력 02 형성 보기' })
    fireEvent.click(memoryJump)
    expect(await within(memory).findByRole('list', { name: '자동 기억의 형성 기록' })).toBeTruthy()
    expect(within(memory).getByText('Retained automatic relay tolerance')).toBeTruthy()
    expect(document.activeElement).toBe(automaticFormation)
    expect(memoryJump.getAttribute('aria-current')).toBe('true')
    expect(within(confirmed).queryByRole('list', { name: '저장된 입력 순서' })).toBeNull()
    expect(readFormationOrigins).toEqual(['automatic_digest'])
    expect(readParts).toEqual([])

    fireEvent.click(within(memory).getByRole('button', { name: '자동 기억 · 입력 02' }))
    const [details, automaticDetails, userDetails] = await within(confirmed).findAllByTestId<HTMLDetailsElement>('keeper-prompt-part')
    const automaticSummary = automaticDetails?.querySelector('summary')?.textContent
    expect(automaticSummary).toContain('자동 기억이 포함된 컨텍스트')
    expect(automaticSummary).toContain('1개 · 스냅샷 버전 23')
    expect(userDetails?.querySelector('summary')?.textContent).toContain('사용자 역할 메시지')
    await within(automaticDetails!).findByText(automaticContext)
    expect(document.activeElement).toBe(automaticDetails?.querySelector('summary'))
    expect(readParts).toEqual([{ replyId: 'new', turnRef: 'trace#2', index: 1 }])
    expect(details?.open).toBe(false)
    expect(userDetails?.open).toBe(false)
    expect(within(automaticDetails!).queryByRole('button', { name: '근거 대화' })).toBeNull()
    expect(within(automaticDetails!).queryByRole('button', { name: '형성 기록' })).toBeNull()
    fireEvent.click(within(automaticDetails!).getByRole('button', { name: '요청 메시지 01에서 보기' }))
    const wireOrder = await within(confirmed).findByRole('list', { name: '실제 요청 메시지 순서' })
    const wireRow = within(wireOrder).getByRole('listitem', { name: '요청 메시지 01' })
    expect(document.activeElement).toBe(within(wireRow).getByRole('button', { name: '입력 02 · 자동 기억' }))
    expect(within(wireRow).getByText('보관 입력 2개가 합쳐짐')).toBeTruthy()
    expect(within(confirmed).getByText('보관 메시지 1개는 요청 메시지에서 생략됐습니다.')).toBeTruthy()
    expect(within(wireRow).getByRole('button', { name: '입력 01 · 도구 결과' })).toBeTruthy()
    fireEvent.click(within(wireRow).getByRole('button', { name: '입력 02 · 자동 기억' }))
    await waitFor(() => expect(document.activeElement).toBe(automaticDetails?.querySelector('summary')))
    expect(readParts).toEqual([{ replyId: 'new', turnRef: 'trace#2', index: 1 }])
    fireEvent.click(within(automaticDetails!).getByRole('button', { name: '자동 기억 형성 보기' }))
    await waitFor(() => expect(document.activeElement).toBe(automaticFormation))
    expect(readFormationOrigins).toEqual(['automatic_digest'])
    expect(details).toBeDefined()
    details!.open = true
    await within(details!).findByText('Current tolerance is 9121µs.')
    const raw = details!.querySelector<HTMLDetailsElement>('.kpt-input-original')
    expect(raw?.open).toBe(false)
    expect(raw?.querySelector('pre')?.textContent).toBe(text)
    expect(readParts).toEqual([{ replyId: 'new', turnRef: 'trace#2', index: 1 }, { replyId: 'new', turnRef: 'trace#2', index: 0 }])

    fireEvent.keyDown(pane.querySelector('h2')!, { key: 'Escape' })
    expect(chat.queryByTestId('keeper-reply-evidence')).toBeNull()
    expect(document.activeElement).toBe(latest)
    fireEvent.click(latest!)
    const reopened = await chat.findByTestId('keeper-reply-evidence-confirmed')
    fireEvent.click(within(reopened).getByRole('button', { name: '도구 결과 1개 · 입력 01 열기' }))
    const [reopenedPart] = await within(reopened).findAllByTestId<HTMLDetailsElement>('keeper-prompt-part')
    expect(document.activeElement).toBe(reopenedPart?.querySelector('summary'))
    fireEvent.click(await within(reopenedPart!).findByRole('button', { name: '형성 기록' }))
    fireEvent.click(await within(reopenedPart!).findByRole('button', { name: '근거 대화' }))
    expect(readFormationOrigins).toEqual(['automatic_digest', null])
    expect(readFormationReplyIds).toEqual(['new', 'new'])
    const context = await chat.findByRole('tab', { name: '컨텍스트' })
    expect(context.getAttribute('aria-selected')).toBe('true')
    expect(chat.queryByTestId('keeper-reply-evidence')).toBeNull()
    await waitFor(() => {
      expect(exactTurnReads).toEqual(['trace#1'])
      expect((chat.getByTestId('companion-turn-select') as HTMLSelectElement).value).toBe('trace#1')
      expect(chat.getByTestId('keeper-cache-panel').dataset.turnRef).toBe('trace#1')
    })
    chat.unmount()

    mapping = 'omitted'
    const omittedChat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click((await omittedChat.findAllByTestId('chat-reply-evidence')).at(-1)!)
    const omitted = within(await omittedChat.findByTestId('keeper-reply-evidence-confirmed'))
    expect(omitted.queryByRole('region', { name: '보관 입력에서 확인한 기억' })).toBeNull()
    const archivedAutomatic = omitted.getByRole('button', { name: '요청 메시지에서 제외된 자동 기억 1개 · 입력 02 열기' })
    fireEvent.click(archivedAutomatic)
    const omittedPart = (await omitted.findAllByTestId('keeper-prompt-part'))[1]!
    await within(omittedPart).findByText('요청 메시지에 포함되지 않음')
    expect(within(omittedPart).queryByRole('button', { name: '자동 기억 형성 보기' })).toBeNull()
    await within(omittedPart).findByText(automaticContext)
    omittedChat.unmount()

    mapping = 'unknown'
    const archiveChat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click((await archiveChat.findAllByTestId('chat-reply-evidence')).at(-1)!)
    const archive = within(await archiveChat.findByTestId('keeper-reply-evidence-confirmed'))
    const record = within(archive.getByRole('region', { name: '보관 입력에서 확인한 기억' }))
    expect(record.getByText(/이 입력의 위치를 확인할 수 없습니다/)).toBeTruthy()
    expect(record.queryByRole('button', { name: /요청 메시지/ })).toBeNull()
    fireEvent.click(record.getByRole('button', { name: '자동 기억 · 입력 02' }))
    const saved = (await archive.findAllByTestId('keeper-prompt-part'))[1]!
    await within(saved).findByText(automaticContext)
    expect(within(saved).getByText('이 요청의 위치 기록 없음')).toBeTruthy()
    fireEvent.click(within(saved).getByRole('button', { name: '자동 기억 형성 보기' }))
    await record.findByRole('list', { name: '자동 기억의 형성 기록' })
    expect(readFormationReplyIds.at(-1)).toBe('new')
    archiveChat.unmount()
    const readBeforeWorker = [...observedTurns]

    authSession.value = makeSignedInSession({ role: 'worker' })
    const workerChat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await workerChat.findByText('Earlier reply')
    expect(workerChat.queryByTestId('chat-reply-evidence')).toBeNull()
    expect(observedTurns).toEqual(readBeforeWorker)
  })

  it('renders honest per-turn cache hit pills in KeeperChatTab, hides unavailable scopes, and opens Debug Context on click', async () => {
    const keeper = makeRosterKeeper()
    const baseRecord = JSON.parse(readFileSync(
      resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8',
    ).split('\n')[0]!) as Record<string, unknown>
    const ts1 = 1_800_000_100
    const ts2 = 1_800_000_200
    const ts3 = 1_800_000_300
    // Server returns /turn-records newest-first (entries[0] = #3) so clicking #1 genuinely tests non-latest deep-linking
    const entries = [
      {
        diff_vs_prev: null,
        record: {
          ...baseRecord,
          turn_ref_status: 'unique',
          keeper: keeper.name,
          turn_ref: 'trace-c#3',
          trace_id: 'trace-c',
          absolute_turn: 3,
          ts: ts3,
          usage_scope: 'unavailable',
          input_tokens: undefined,
          output_tokens: undefined,
          cache_read_input_tokens: undefined,
          cache_creation_input_tokens: undefined,
        },
      },
      {
        diff_vs_prev: null,
        record: {
          ...baseRecord,
          turn_ref_status: 'unique',
          keeper: keeper.name,
          turn_ref: 'trace-c#2',
          trace_id: 'trace-c',
          absolute_turn: 2,
          ts: ts2,
          usage_scope: 'turn_total',
          input_tokens: 200_000,
          output_tokens: 2_000,
          cache_read_input_tokens: 120_000,
          cache_creation_input_tokens: undefined,
          request_latency_ms: 1400,
        },
      },
      {
        diff_vs_prev: null,
        record: {
          ...baseRecord,
          turn_ref_status: 'unique',
          keeper: keeper.name,
          turn_ref: 'trace-c#1',
          trace_id: 'trace-c',
          absolute_turn: 1,
          ts: ts1,
          usage_scope: 'per_request',
          input_provenance: 'measured_request',
          input_tokens: 100_000,
          output_tokens: 1_000,
          cache_read_input_tokens: 85_000,
          cache_creation_input_tokens: 5_000,
          request_latency_ms: 900,
        },
      },
    ]
    const canonicalTurns = {
      keeper: keeper.name,
      count: entries.length,
      skipped_rows: 0,
      source: 'turn_record',
      producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
      durable_store: `.masc/keepers/${keeper.name}/turn-records`,
      dashboard_surface: '/api/v1/keepers/:name/turn-records',
      freshness_slo_s: 300,
      live_turn_in_progress: false,
      live_turn_started_at_unix: null,
      live_turn_last_progress_at_unix: null,
      latest_ts_unix: ts3,
      latest_ts_iso: new Date(ts3 * 1000).toISOString().replace('.000Z', 'Z'),
      latest_age_s: 5,
      health: 'ok',
      stale_reason: null,
      memory_os: {
        keeper: keeper.name,
        snapshot_store: `.masc/keepers/${keeper.name}.memory-current.json`,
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
    const requestedEndpoints: string[] = []
    const requestedTurnRecordLookups: Array<{ keeper: string; turnRef: string }> = []
    let oldestOutsideWindow = false
    let oldestRetained = true
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedEndpoints.push(url)
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
      const trGql = parseTurnRecordGql(input, init)
      if (trGql) {
        requestedTurnRecordLookups.push(trGql)
        if (trGql.turnRef === 'trace-c#1') {
          if (!oldestRetained) return json(turnRecordRelayNotFound(trGql.keeper, trGql.turnRef, 'Turn record absent'))
          return json(turnRecordRelayData(trGql.keeper, trGql.turnRef, entries[2]!.record))
        }
      }
      if (url.includes('/chat/history/page')) {
        return json({
          messages: [
            { id: 'm-1', role: 'assistant', content: 'Cached per-request answer', ts: ts1, turn_ref: 'trace-c#1' },
            { id: 'm-2', role: 'assistant', content: 'Turn-total answer', ts: ts2, turn_ref: 'trace-c#2' },
            { id: 'm-3', role: 'assistant', content: 'Unavailable usage answer', ts: ts3, turn_ref: 'trace-c#3' },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/turn-records')) {
        return oldestOutsideWindow
          ? json({ ...canonicalTurns, count: 2, entries: entries.slice(0, 2) })
          : json(canonicalTurns)
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(chat.container.textContent).toContain('Unavailable usage answer'))
    // Hidden by default until toggled in 표시 ▾ menu
    expect(requestedEndpoints.some(url => url.includes('/turn-records'))).toBe(false)
    expect(chat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')).toHaveLength(0)
    fireEvent.click(chat.getByTestId('chat-display-menu'))
    fireEvent.click(await chat.findByTestId('chat-toggle-cache-hit'))
    await waitFor(() => {
      const pills = [...chat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')]
      expect(pills).toHaveLength(2)
      expect(pills[0]!.textContent).toContain('85%')
      expect(pills[0]!.getAttribute('aria-label')).toContain('85%')
      expect(pills[0]!.querySelector('.kp-pill')?.getAttribute('data-tone')).toBe('ok')
      expect(pills[1]!.textContent?.trim()).toBe('Cache 60% · 턴')
    })

    // The companion's later recent read no longer includes the exact turn named by the badge.
    oldestOutsideWindow = true
    fireEvent.click(chat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')[0]!)
    const contextTab = await chat.findByRole('tab', { name: '컨텍스트' })
    await waitFor(() => {
      expect(contextTab.getAttribute('aria-selected')).toBe('true')
      const meter = within(chat.getByTestId('keeper-cache-panel')).getByRole('meter')
      expect(Number(meter.getAttribute('aria-valuenow'))).toBe(85_000)
      expect(Number(meter.getAttribute('aria-valuemax'))).toBe(100_000)
    })
    expect(requestedTurnRecordLookups).toContainEqual({ keeper: keeper.name, turnRef: 'trace-c#1' })
    expect(requestedEndpoints.some((u) => toolCallsRead(u) !== null || u.includes('/raw-traces'))).toBe(false)

    // Closing and reopening via ⌘. opens the default Trace tab (not hijacked by stale focusTurn)
    fireEvent.click(chat.getByRole('button', { name: '닫기' }))
    expect(chat.queryByRole('tab', { name: '컨텍스트' })).toBeNull()
    fireEvent.keyDown(window, { key: '.', metaKey: true })
    const traceTab = await chat.findByRole('tab', { name: '실행 추적' })
    await waitFor(() => expect(traceTab.getAttribute('aria-selected')).toBe('true'))
    chat.unmount()

    // Worker session preserves selected non-latest turn #1 on deep-link (not wiped by !canAdminDebug)
    authSession.value = makeSignedInSession({ role: 'worker' })
    oldestOutsideWindow = false
    const workerChat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(workerChat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')).toHaveLength(2))
    oldestOutsideWindow = true
    fireEvent.click(workerChat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')[0]!)
    await waitFor(() => {
      expect(workerChat.getByRole('tab', { name: '컨텍스트' }).getAttribute('aria-selected')).toBe('true')
      expect(workerChat.getByTestId('keeper-cache-panel').dataset.turnRef).toBe('trace-c#1')
    })
    oldestRetained = false
    fireEvent.click(workerChat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')[0]!)
    await waitFor(() => {
      expect(workerChat.container.textContent).toContain('선택한 턴 기록이 없습니다')
      expect(workerChat.queryByTestId('keeper-cache-panel')).toBeNull()
    })
    workerChat.unmount()
  })

  it('aborts superseded raw trace loads and ignores late responses across clicks and tab switches', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const rawTraceRequests: Array<{
      readonly file: string
      readonly signal: AbortSignal | undefined
      readonly resolve: (res: Response) => void
    }> = []
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.href)
      if (url.pathname.endsWith('/raw-traces')) {
        return json({
          turns: [
            { file: 'trace-a.jsonl', trace_id: 'tr-a', bytes: 2048, census: { state: 'whole_file', records: 12 }, modified_at: 100 },
            { file: 'trace-b.jsonl', trace_id: 'tr-b', bytes: 4096, census: { state: 'whole_file', records: 24 }, modified_at: 200 },
          ],
        })
      }
      if (url.pathname.endsWith('/raw-trace')) {
        const file = url.searchParams.get('file') ?? ''
        return new Promise<Response>((resolve) => {
          rawTraceRequests.push({ file, signal: init?.signal ?? undefined, resolve })
        })
      }
      if (url.pathname.endsWith('/turn-records')) {
        return json({
          keeper: 'sangsu', count: 0, skipped_rows: 0, source: 'turn_record',
          live_turn_in_progress: false, health: 'ok', entries: [],
        })
      }
      const calls = toolCallsRead(url)
      if (calls) return toolCallsReply(calls)
      if (url.pathname.endsWith('/prompt-captures')) return json({ entries: [] })
      if (url.pathname.endsWith('/checkpoints')) {
        return json({ keeper: 'sangsu', trace_id: '', current_status: 'missing', current_error: null, current: null, history: [], history_errors: [] })
      }
      return json({})
    }))

    const onInspect = vi.fn()
    const view = render(html`
      <${KeeperDebugCompanion}
        keeperName="sangsu"
        ownership=${{ kind: 'operator' }}
        onClose=${vi.fn()}
        onInspect=${onInspect}
      />
    `)

    const btnA = await view.findByRole('button', { name: /trace-a\.jsonl/ })
    const btnB = view.getByRole('button', { name: /trace-b\.jsonl/ })

    // 1. Click slow trace-a.jsonl, then click fast trace-b.jsonl -> trace-a aborted & late A does not hijack drawer
    fireEvent.click(btnA)
    await waitFor(() => expect(rawTraceRequests).toHaveLength(1))
    expect(rawTraceRequests[0]!.file).toBe('trace-a.jsonl')

    fireEvent.click(btnB)
    await waitFor(() => expect(rawTraceRequests).toHaveLength(2))
    expect(rawTraceRequests[1]!.file).toBe('trace-b.jsonl')
    expect(rawTraceRequests[0]!.signal?.aborted).toBe(true)

    rawTraceRequests[1]!.resolve(json({ file: 'trace-b.jsonl', lines: ['b1'] }))
    await waitFor(() => expect(onInspect).toHaveBeenCalledTimes(1))
    expect(onInspect).toHaveBeenLastCalledWith(expect.objectContaining({
      title: 'Raw Trace · trace-b.jsonl',
      kind: 'raw_trace',
    }))

    rawTraceRequests[0]!.resolve(json({ file: 'trace-a.jsonl', lines: ['a1'] }))
    await new Promise((r) => setTimeout(r, 0))
    expect(onInspect).toHaveBeenCalledTimes(1)

    // 2. Click trace-a.jsonl, then switch to Context tab before it resolves -> aborted & onInspect not called
    fireEvent.click(btnA)
    await waitFor(() => expect(rawTraceRequests).toHaveLength(3))
    fireEvent.click(view.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(rawTraceRequests[2]!.signal?.aborted).toBe(true))

    rawTraceRequests[2]!.resolve(json({ file: 'trace-a.jsonl', lines: ['a2'] }))
    await new Promise((r) => setTimeout(r, 0))
    expect(onInspect).toHaveBeenCalledTimes(1)
  })
})
