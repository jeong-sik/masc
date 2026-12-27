import { graphqlOperation } from '../../test-support/graphql-request'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { observerHeaders } from '../../../fixtures/observer/headers'
// @vitest-environment jsdom

import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { runFinished, runStarted, turnStarted } from '../../test-support/keeper-run-frames'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
  parseKeepersGqlVariables,
} from '../../test-support/keepers-graphql'
import {
  isKeeperMemoryFactsGqlUrl,
  isKeeperMemoryInternalsGqlUrl,
  isKeeperMemoryJournalGqlUrl,
  keeperMemoryFactsFromLegacy,
  keeperMemoryInternalsFromLegacy,
  keeperMemoryKeeper,
  keeperMemoryJournalFromLegacy,
} from '../../test-support/keeper-memory-graphql'
import {
  isKeeperSandboxGqlUrl,
  keeperSandboxForbiddenGqlBody,
  keeperSandboxFoundGqlBody,
  keeperSandboxNotFoundGqlBody,
} from '../../test-support/sandboxes-graphql'
import { isKeeperPathResting } from '../../api/keeper-diagnostics'
import { html } from '../../lib/html'
import { effect } from '@preact/signals-react'
import { act, render, fireEvent, waitFor, cleanup, within } from '@testing-library/react'
import { formatObserved, observedFailed, observedValue, resourceCache } from '../../core/resource-cache'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { keeperRosterSources, observerConnected, resetObserverStateForTests, startObserverStream, subscribeObserverFrames } from '../../core/observer'
import { canFetchPortraitForSession, resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import {
  gqlCandleLedgerReady,
  isKeeperCandleLedgerRead,
} from '../../test-support/candle-graphql'
import {
  gqlScheduledAutomationPageData,
  isScheduledAutomationPageRead,
} from '../../test-support/gate-graphql'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { fetchKeeperPromptCaptureApi } from './keeper-prompt-api'
import { fetchKeeperSandbox } from '../../api/sandboxes-relay'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { decodeHistoryRow, fetchKeeperChatHistoryPageApi } from './chat-history-api'
import { runQueuedChatOperationNext } from './chat-queue-api'
import { decodeChatJournalPage, reconstructJournalReply, recoverCutReplyFromJournal } from './chat-reply-journal'
import { streamKeeperChat } from './chat-stream'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import { buildChatStreamRequestBody, enqueueKeeperChat } from './chat-submit'
import { decodeChatSurface, formatChatSurfaceLabel } from './chat-surface'
import { sanitizeConnectorLabel } from './connector-safe-text'
import { buildPortraitPreviewUrl } from './keeper-items-api'
import { decodeKeeperLinkedTasks } from './keeper-linked-tasks-api'
import {
  fetchKeeperChatControl,
  loadKeeperRoster,
  loadKeeperRosterSource,
  readKeeperRosterSources,
} from './keeper-roster-read'
import {
  filterAndSortRoster,
  formatContextDetail,
  observeRosterContextPct,
} from './keeper-roster-view'
import { APPROVAL_WORDS, decodeToolApprovalModes, toolApprovalModeOf } from './keeper-tool-approval-modes'
import { fetchKeeperProviderInputApi, fetchKeeperTurnRecordsApi } from './keeper-turn-evidence-api'
import { transcribeVoiceAudio } from '../../api/voice-transcribe'
import {
  buildContextFillSeries,
  computePromptCacheSegments,
  KeeperDebugCompanion,
} from './keeper-debug-companion'
import { buildTurnCacheHitSeries } from './turn-cache-hit'
import { releaseAllViewStreams, getActiveViewStreamKey } from '../../core/view-stream-slot'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import { toolResultMarkdownPreview } from './chat-blocks'
import { resolveCopy } from '../../lib/copy'
import { KEEPER_ACTION } from './keeper-action-words'
import { KeeperHeader } from './keeper-header'
import { KeeperMemoryTab, ORDINARY_MEMORY_LABEL, VERIFY_MEMORY_RECOVERY_LABEL } from './keeper-memory-tab'
import { KeeperPortraitCandleTab } from './keeper-portrait-candle-tab'
import { KeeperReadNotice } from './keeper-read'
import { KeeperRoster } from './keeper-roster'
import { REFRESH_BUSY_LABEL } from '../../components/primitives/refresh-button'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperPromptTab } from './keeper-prompt-tab'
import { KeepersWorkspace } from './index'
import type { KeeperRosterItem, KeeperToolCallEntry, TurnActivity } from './types'
import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { formatMilliCandleObserved } from '../../api/keeper-diagnostics'

// EOF changes connection state and which turn the mounted views can display.
async function finishObserver(
  controller: ReadableStreamDefaultController<Uint8Array> | undefined,
  stream: ReturnType<typeof startObserverStream>,
): Promise<void> {
  await act(async () => {
    controller?.close()
    await stream
  })
}

const absentCompaction = {
  present: false,
  epoch_count: 0,
  archived_turns_count: 0,
  anchor_bytes: 0,
  latest_epoch_id: null,
  observations_count: 0,
  archived_epochs_through: null,
  covers_through_turn: null,
  read_error: null,
}

const queuedOperations = (
  sequences: readonly number[] = [],
  messageFor = (sequence: number) => `Pending request ${sequence}`,
) => ({
  schema: 'masc.keeper_chat_operations.list.v1',
  state: 'Queued',
  operations: sequences.map((sequence) => ({
    schema: 'masc.keeper_chat_operation.v1',
    operation_id: `queued-${sequence}`,
    sequence: String(sequence),
    created_at: sequence,
    state: 'Queued',
    input: {
      schema: 'masc.keeper_chat_operation.input.v1',
      message: messageFor(sequence),
      user_blocks: [{ type: 'text', text: messageFor(sequence) }],
      turn_instructions: null,
      surface_context: null,
      attachments: [],
    },
  })),
})

function makeRosterKeeper(overrides: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name: 'code-reviewer-sister',
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.54,
    context_tokens: 108_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 42,
    candle_balance_milli: '12500',
    portrait_equipment: {
      face: 'glasses',
      neck: 'bare_neck',
      head: 'crown',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    },
    chat_control_token: 'ctrl-tok-1',
    active_turn: null,
    ...overrides,
  }
}

describe('Keepers Workspace — Pure Contracts & Parsers', () => {
  it('sorts and filters Keeper Roster across Companies, Attention, and 24h Wall modes', () => {
    const items = [
      makeRosterKeeper({ name: 'zeta-worker', group: 'zeta', turns_24h: 10, health: 'healthy' }),
      makeRosterKeeper({ name: 'alpha-reviewer', group: 'alpha', turns_24h: 95, health: 'healthy' }),
      makeRosterKeeper({
        name: 'beta-fault', group: 'beta', turns_24h: 3, health: 'failing',
        attention: { state: 'blocked', summary: '429' }, runtime_blocker_summary: '429',
      }),
    ]

    expect(filterAndSortRoster(items, 'companies', '').map((k) => k.name)).toEqual([
      'alpha-reviewer',
      'beta-fault',
      'zeta-worker',
    ])
    expect(filterAndSortRoster(items, 'attention', '')[0]!.name).toBe('beta-fault')
    expect(filterAndSortRoster(items, 'wall24h', '')[0]!.name).toBe('alpha-reviewer')
    expect(filterAndSortRoster(items, 'companies', 'fault').map((k) => k.name)).toEqual(['beta-fault'])

    expect(formatObserved(observeRosterContextPct(makeRosterKeeper({ context_ratio: 0 })), (v) => `${v}%`)).toBe('0%')
    expect(formatObserved(observeRosterContextPct(makeRosterKeeper({ context_ratio: null })), (v) => `${v}%`)).toBe('없음')
  })

  it('builds Origin_bare Queue vs Steer (running-turn interrupt target) vs /btw payloads accurately', () => {
    const queued = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Check PR #5',
      operationId: 'op-queue-1',
      mode: { kind: 'queue' },
    })
    expect(queued).toEqual({
      request_id: 'op-queue-1',
      name: 'code-reviewer-sister',
      message: 'Check PR #5',
    })
    expect('channel' in queued).toBe(false)
    expect('admission_intent' in queued).toBe(false)

    const steered = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Pivot to tests',
      operationId: 'op-steer-9',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: { kind: 'operation', operationId: 'exec-running-4' } },
    })
    expect('channel' in steered).toBe(false)
    // The steer targets the RUNNING turn's execution id, never its own request id.
    expect(steered.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: null,
      operation_id: 'exec-running-4',
    })

    const steeredIdle = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Start now',
      operationId: 'op-steer-10',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: null },
    })
    // Nothing running: target is null (server treats it as "no exact interrupt target").
    expect(steeredIdle.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: null,
      operation_id: null,
    })

    const steeredAutonomous = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'The PR already merged',
      operationId: 'op-steer-11',
      mode: { kind: 'steer', controlToken: 'tok-xyz', target: { kind: 'autonomous_turn', interruptToken: 'turn-tok-7' } },
    })
    // An autonomous turn is named by the Owner's turn token, never by an operation.
    expect(steeredAutonomous.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'tok-xyz',
      interrupt_token: 'turn-tok-7',
      operation_id: null,
    })

    const btw = buildChatStreamRequestBody({
      keeper: 'code-reviewer-sister',
      message: 'Which commit?',
      operationId: 'op-btw-2',
      mode: { kind: 'btw' },
    })
    expect(btw.turn_instructions).toContain('/btw')
  })

  it('reconstructs cut-reply chat events respecting Cut_reply monotonic ownership & event_error', () => {
    const recovered = reconstructJournalReply([
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'stale attempt ', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 1 } },
      { kind: 'runtime_attempt_started' },
      // Late superseded chunk from closed (0, 1) must be dropped without wiping attempt 2
      { kind: 'text_delta', text: 'late stale', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 1 } },
      { kind: 'text_delta', text: 'final ', owner: { kind: 'observed_response', contentGeneration: 1, streamScope: 0 } },
      // Older generation chunk arriving after (1, 0) must be dropped without wiping 'final '
      { kind: 'text_delta', text: 'out-of-order', owner: { kind: 'observed_response', contentGeneration: 0, streamScope: 2 } },
      { kind: 'text_delta', text: 'answer', owner: { kind: 'observed_response', contentGeneration: 1, streamScope: 0 } },
      { kind: 'run_finished' },
    ])
    expect(recovered).toEqual({
      text: 'final answer', finished: true, lastRunFinished: true, error: null, executionId: null,
    })

    // Server journal tag `event_error` must decode as error and fail recovery
    const errPage = decodeChatJournalPage(
      {
        has_more: false,
        events: [
          { event: { type: 'run_started' } },
          { event: { type: 'batch_bound', operation_id: 'op-err-1', execution_id: 'op-batch-leader' } },
          { event: { type: 'batch_bound', operation_id: 'other-op', execution_id: 'other-batch' } },
          { event: { type: 'event_error', detail: 'provider_timeout' } },
        ],
      },
      'op-err-1',
    )
    expect(reconstructJournalReply(errPage.events)).toEqual({
      text: '',
      finished: false,
      lastRunFinished: false,
      error: 'provider_timeout',
      executionId: 'op-batch-leader',
    })
  })

  it('reads a journal text row by its response, and one without as server text', () => {
    const page = decodeChatJournalPage(
      {
        has_more: false,
        events: [
          { event: { type: 'text_delta', delta: 'observed', response: { content_generation: 2, stream_scope: 1 } } },
          { event: { type: 'text_delta', delta: 'server' } },
        ],
      },
      'op-owner',
    )
    expect(page.events).toEqual([
      { kind: 'text_delta', text: 'observed', owner: { kind: 'observed_response', contentGeneration: 2, streamScope: 1 } },
      { kind: 'text_delta', text: 'server', owner: { kind: 'server_text' } },
    ])
    // A bare stream_scope is the older journal format, and a response that
    // does not read is no owner: the page is refused, not read as server text.
    for (const event of [
      { type: 'text_delta', delta: 'older', stream_scope: 3 },
      { type: 'text_delta', delta: 'broken', response: { content_generation: 2 } },
      { type: 'text_delta', delta: 'negative', response: { content_generation: -1, stream_scope: 0 } },
    ]) {
      expect(() => decodeChatJournalPage({ has_more: false, events: [{ event }] }, 'op-owner')).toThrow()
    }
  })

  it('recovers the last continuation after a checkpoint turn ends', () => {
    const owner = { kind: 'server_text' as const }
    expect(reconstructJournalReply([
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'checkpoint', owner },
      { kind: 'run_finished' },
      { kind: 'run_started' },
      { kind: 'text_delta', text: 'partial continuation', owner },
      { kind: 'error', detail: 'continuation failed' },
    ])).toEqual({
      text: 'partial continuation', finished: false, lastRunFinished: false, error: 'continuation failed', executionId: null,
    })
  })

  it('computes the request cache bar and compares only adjacent compatible context readings', () => {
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
    const segs = computePromptCacheSegments(sampleRecord)
    expect(segs.cacheRead).toBe(70_000)
    expect(segs.cacheCreate).toBe(10_000)
    expect(segs.uncachedInput).toBe(20_000)
    expect(segs.output).toBe(5_000)
    expect(segs.cacheHitPct).toBe(70)

    const missingCache = computePromptCacheSegments({
      ...sampleRecord,
      cache_read_input_tokens: undefined,
      cache_creation_input_tokens: undefined,
    })
    expect(missingCache).toEqual({
      cacheRead: null,
      cacheCreate: null,
      uncachedInput: null,
      output: 5_000,
      total: null,
      cacheHitPct: null,
    })

    const partialCache = computePromptCacheSegments({
      ...sampleRecord,
      cache_creation_input_tokens: undefined,
    })
    expect(partialCache.cacheRead).toBe(70_000)
    expect(partialCache.cacheCreate).toBeNull()
    expect(partialCache.uncachedInput).toBeNull()
    expect(partialCache.cacheHitPct).toBeNull()

    for (const input_provenance of ['context_estimate', 'agent_held_context', undefined] as const) {
      const segments = computePromptCacheSegments({ ...sampleRecord, input_provenance })
      // Older records remain inspectable even when no denominator is proven.
      expect(segments).toEqual({
        cacheRead: 70_000,
        cacheCreate: 10_000,
        uncachedInput: null,
        output: 5_000,
        total: null,
        cacheHitPct: null,
      })
    }

    for (const usage_scope of ['turn_total', 'conversation_cumulative', 'unavailable'] as const) {
      const scoped = computePromptCacheSegments({ ...sampleRecord, usage_scope })
      expect(scoped.cacheRead).toBe(70_000)
      expect(scoped.cacheCreate).toBe(10_000)
      expect(scoped.uncachedInput).toBeNull()
      expect(scoped.cacheHitPct).toBeNull()
      expect(scoped.total).toBeNull()
    }

    expect(computePromptCacheSegments({ ...sampleRecord, input_tokens: undefined }).cacheHitPct).toBeNull()
    expect(computePromptCacheSegments({ ...sampleRecord, input_tokens: 70_000 }).uncachedInput).toBeNull()
    expect(computePromptCacheSegments({
      ...sampleRecord,
      input_tokens: 0,
      cache_read_input_tokens: 0,
      cache_creation_input_tokens: 0,
      output_tokens: 0,
    })).toEqual({ cacheRead: 0, cacheCreate: 0, uncachedInput: 0, output: 0, total: 0, cacheHitPct: null })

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

  it('builds Portrait preview URLs with the observed equipment and decimal-string Candle values', () => {
    const url = buildPortraitPreviewUrl('code-reviewer-sister', 256, 'crown', {
      face: 'glasses',
      neck: 'bare_neck',
      head: 'bare_head',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    })
    const parsed = new URL(url, 'http://localhost')
    expect(parsed.pathname).toBe('/api/v1/keepers/code-reviewer-sister/portrait.png')
    expect(parsed.searchParams.get('size')).toBe('256')
    expect(parsed.searchParams.get('preview')).toBe('crown')
    expect(parsed.searchParams.has('style')).toBe(false)
    expect(JSON.parse(parsed.searchParams.get('expected_equipment') ?? '{}')).toEqual({
      face: 'glasses',
      neck: 'bare_neck',
      head: 'bare_head',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    })

    expect(formatObserved(formatMilliCandleObserved('987654321000'))).toBe('987,654,321.000')
  })
})

describe('Keepers Workspace — Interactive DOM & API Flows', () => {
  beforeEach(() => {
    bumpSessionEpoch()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    vi.restoreAllMocks()
  })

  it('paints only an opened private memory scene and replaces it after a committed memory change', async () => {
    const keeper = makeRosterKeeper()
    const path = `/api/v1/keepers/${keeper.name}/memory-scenes/chapel`
    const first = 'a'.repeat(64)
    const next = 'b'.repeat(64)
    const reopened = 'e'.repeat(64)
    let captures = 0
    let moment = 1770000000000
    let revision = first
    const ready = new Set<string>()
    const writes: string[] = []
    const reads: string[] = []
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let finish!: () => void
    const waiting = new Promise<void>(resolve => { finish = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: ctrl => { observer = ctrl } }), { headers: observerHeaders })
      }
      const request = new URL(url, 'http://localhost')
      if (request.pathname !== path) return Response.json({})
      if (!request.searchParams.has('moment')) {
        expect(init?.method).not.toBe('POST')
        captures++
        if (captures === 2) { revision = reopened; moment++ }
      } else expect(request.searchParams.get('moment')).toBe(String(moment))
      const timing = { moment, source_revision: revision === first ? first : next, refresh_after_ms: 900000 }
      if (init?.method === 'POST') {
        const submitted = JSON.parse(String(init.body)).revision
        expect(new Headers(init.headers).get('x-masc-csrf-token')).toBe('csrf-keeper-admin')
        writes.push(submitted)
        if (submitted === next) await waiting
        ready.add(submitted)
        return Response.json({ state: 'ready', revision: submitted, ...timing })
      }
      reads.push(revision)
      return Response.json({ state: ready.has(revision) ? 'ready' : 'missing', revision, ...timing })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const props = { keeper, onMutated: vi.fn() }
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} ...${props} />`)
    const memoryCommit = () => observer.enqueue(new TextEncoder().encode('data: {"type":"keeper_memory_health"}\n\n'))
    try {
      expect(reads).toEqual([])
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      const image = await tab.findByRole('img', { name: `${keeper.name} · 예배당` })
      expect(image.getAttribute('src')).toBe(path + '/' + first + '/image?moment=' + moment)
      revision = next
      memoryCommit()
      await waitFor(() => expect(writes).toEqual([first, next]))
      expect(tab.queryByRole('img', { name: `${keeper.name} · 예배당` })).toBeNull()
      memoryCommit()
      await waitFor(() => expect(reads.filter(v => v === next).length).toBeGreaterThan(1))
      expect(writes).toEqual([first, next])
      finish()
      await waitFor(() => expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toBe(path + '/' + next + '/image?moment=' + moment))
      fireEvent.click(tab.getByRole('button', { name: '초상화' }))
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await tab.findByRole('link', { name: '장면 저장' })
      expect(writes).toEqual([first, next, reopened])
      expect(captures).toBe(2)
      const before = reads.length
      tab.rerender(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} ...${props} keeper=${makeRosterKeeper({
        ownership: { kind: 'person', ownerAccountId: 'someone-else' },
      })} />`)
      expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
      expect(tab.queryByRole('button', { name: '예배당' })).toBeNull()
      expect(reads).toHaveLength(before)
    } finally {
      finish()
      await finishObserver(observer, stream)
    }
  })

  it('turns the page at midnight while open and skips moments spent in a hidden tab', async () => {
    vi.useFakeTimers()
    const midnight = Date.UTC(2026, 0, 2)
    vi.setSystemTime(midnight - 1000)
    const keeper = makeRosterKeeper()
    const source = 'f'.repeat(64)
    const captured: number[] = []
    const writes: number[] = []
    const ready = new Set<number>()
    let finish!: () => void
    const waiting = new Promise<void>(resolve => { finish = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (pin === null) captured.push(Date.now())
      const moment = pin === null ? Date.now() : Number(pin)
      const revision = moment.toString(16).padStart(64, '0')
      if (init?.method === 'POST') {
        expect(pin).toBe(String(moment))
        expect(JSON.parse(String(init.body)).revision).toBe(revision)
        writes.push(moment)
        if (moment === midnight) await waiting
        ready.add(moment)
      }
      return Response.json({ state: ready.has(moment) ? 'ready' : 'missing', revision,
        moment, source_revision: source, refresh_after_ms: 900000 - Date.now() % 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    const image = () => tab.queryByRole('img', { name: `${keeper.name} · 예배당` })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight - 1000))
      fireEvent.load(image()!)
      await flush(1000)
      expect(writes).toEqual([midnight - 1000, midnight])
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight - 1000))
      await act(async () => { finish() })
      await flush(0)
      expect(image()?.getAttribute('src')).toContain('moment=' + midnight)
      const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await flush(1800000)
      expect(captured).toEqual([midnight - 1000, midnight])
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(0)
      expect(writes).toEqual([midnight - 1000, midnight, midnight + 1800000])
      expect(image()?.getAttribute('src')).toContain('moment=' + (midnight + 1800000))
    } finally {
      finish()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('lets the viewer retry when a competing painter leaves the same revision missing', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    const reads: (string | null)[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (init?.method === 'POST') {
        expect(pin).toBe(String(moment))
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        return Response.json({ state: 'ready', ...metadata })
      }
      reads.push(pin)
      return Response.json({ state: 'missing', ...metadata })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(3000)
      const retry = tab.getByRole('button', { name: '다시 확인' })
      expect(reads).toEqual([null, String(moment)])
      expect(writes).toEqual([revision])
      expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
      fireEvent.click(retry)
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('keeps a same-edition attempt across a hidden tab and waits for the viewer to retry', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    let answer!: () => void
    const answered = new Promise<void>(resolve => { answer = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) {
          await answered
          return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        }
        return Response.json({ state: 'ready', ...metadata })
      }
      return Response.json({ state: 'missing', ...metadata })
    }))
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false)
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(writes).toEqual([revision])
      // The competing painter's 409 arrives while the tab is hidden; that
      // painter then leaves the same edition missing.
      hidden.mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await act(async () => { answer() })
      await flush(0)
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(3000)
      expect(writes).toEqual([revision])
      fireEvent.click(tab.getByRole('button', { name: '다시 확인' }))
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      answer()
      hidden.mockRestore()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('keeps the retry control of a settled refusal across a hidden tab', async () => {
    vi.useFakeTimers()
    const keeper = makeRosterKeeper()
    const moment = Date.UTC(2026, 0, 2, 9, 0)
    const revision = 'a'.repeat(64)
    const metadata = { moment, revision, source_revision: 'b'.repeat(64), refresh_after_ms: 900000 }
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)).revision)
        if (writes.length === 1) return Response.json({ error: 'provider_account_busy' }, { status: 503 })
        return Response.json({ state: 'ready', ...metadata })
      }
      return Response.json({ state: 'missing', ...metadata })
    }))
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false)
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      expect(writes).toEqual([revision])
      expect(tab.getByText('이미지 생성 계정이 사용 중입니다.')).toBeTruthy()
      hidden.mockReturnValue(true)
      fireEvent(document, new Event('visibilitychange'))
      await flush(0)
      hidden.mockReturnValue(false)
      fireEvent(document, new Event('visibilitychange'))
      await flush(3000)
      expect(writes).toEqual([revision])
      expect(tab.getByText('이미지 생성 계정이 사용 중입니다.')).toBeTruthy()
      fireEvent.click(tab.getByRole('button', { name: '다시 확인' }))
      await flush(0)
      expect(writes).toEqual([revision, revision])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
        .toContain('/' + revision + '/image?moment=' + moment)
    } finally {
      hidden.mockRestore()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it.each(['direct response', 'other client'])('presents a slow painting from %s before catching up to the next quarter', async answer => {
    vi.useFakeTimers()
    const quarter = Date.UTC(2026, 0, 2, 9, 15)
    const first = quarter - 1000
    vi.setSystemTime(first)
    const keeper = makeRosterKeeper()
    const writes: number[] = []
    const captures: number[] = []
    let finishPost!: () => void
    const waiting = new Promise<void>(resolve => { finishPost = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const pin = url.searchParams.get('moment')
      const moment = pin === null ? Date.now() : Number(pin)
      if (pin === null) captures.push(moment)
      if (init?.method === 'POST') {
        writes.push(moment)
        if (moment === first) {
          await waiting
          if (answer === 'other client') return Response.json({ error: 'generation_in_progress' }, { status: 409 })
        }
      }
      return Response.json({ state: writes.includes(moment) ? 'ready' : 'missing',
        revision: moment.toString(16).padStart(64, '0'), moment, source_revision: 'f'.repeat(64),
        refresh_after_ms: Math.max(0, moment + 900000 - moment % 900000 - Date.now()) })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(0)
      await flush(1500)
      expect(captures).toEqual([first])
      await act(async () => { finishPost() })
      await flush(3000)
      const image = tab.getByRole('img', { name: `${keeper.name} · 예배당` })
      expect(image.getAttribute('src')).toContain('moment=' + first)
      await flush(1000)
      expect(writes).toEqual([first])
      fireEvent.load(image)
      await flush(1)
      expect(captures).toHaveLength(2)
      expect(captures[1]).toBeGreaterThan(quarter)
      expect(writes).toEqual(captures)
      expect(image.getAttribute('src')).toContain('moment=' + captures[1])
    } finally {
      finishPost()
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it('recaptures a scene that crosses the quarter during its metadata read', async () => {
    const keeper = makeRosterKeeper()
    const moments: number[] = []
    const writes: string[] = []
    const source = 'c'.repeat(64)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      if (!url.searchParams.has('moment')) moments.push(Date.UTC(2026, 0, 1) + moments.length)
      const moment = moments.at(-1)!
      if (init?.method === 'POST') writes.push(url.search)
      return Response.json({ state: writes.length ? 'ready' : 'missing', revision: source, source_revision: source,
        moment, refresh_after_ms: moments.length === 1 ? 0 : 899999 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '예배당' }))
    await tab.findByRole('link', { name: '장면 저장' })
    expect(moments).toHaveLength(2)
    expect(writes).toEqual(['?moment=' + moments[1]])
  })

  it.each(['generator_unavailable', 'personal_generator_unavailable'])(
    'clears the open scene while %s and captures the present when the model returns', async reason => {
      vi.useFakeTimers()
      const keeper = makeRosterKeeper()
      const revision = 'a'.repeat(64)
      let available = true
      let completed = true
      const reads: (string | null)[] = []
      const writes: string[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = new URL(String(input), 'http://localhost')
        if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
        const pin = url.searchParams.get('moment')
        if (init?.method === 'POST') {
          writes.push(String(pin))
          completed = true
        } else reads.push(pin)
        if (!available) return Response.json({ error: reason }, { status: 503 })
        return Response.json({ state: completed ? 'ready' : 'missing', revision, source_revision: revision,
          moment: Number(pin ?? Date.now()), refresh_after_ms: 1000 })
      }))
      const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
      const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
      try {
        fireEvent.click(tab.getByRole('button', { name: '예배당' }))
        await flush(0)
        const oldImage = tab.getByRole('img', { name: `${keeper.name} · 예배당` })
        fireEvent.load(oldImage)
        available = false
        fireEvent(window, new Event('focus'))
        await flush(0)
        expect(tab.getByText('이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.').getAttribute('role')).toBe('alert')
        expect(tab.queryByRole('link', { name: '장면 저장' })).toBeNull()
        expect(tab.container.querySelector('.kp-portrait-preview')).toBeNull()
        const observations = reads.length
        await flush(3000)
        expect(reads).toHaveLength(observations)
        expect(writes).toEqual([])
        available = true
        completed = false
        fireEvent(window, new Event('focus'))
        await flush(0)
        expect(reads.at(-1)).toBeNull()
        expect(writes).toEqual([String(Date.now())])
        expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src'))
          .toContain('moment=' + Date.now())
      } finally {
        tab.unmount()
        vi.useRealTimers()
      }
    })

  it('captures the next quarter after a configured model temporarily refuses dispatch', async () => {
    vi.useFakeTimers()
    const quarter = Date.UTC(2026, 0, 2, 9, 15)
    vi.setSystemTime(quarter - 1000)
    const keeper = makeRosterKeeper()
    const writes: number[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (!url.pathname.endsWith('/memory-scenes/chapel')) return Response.json({})
      const moment = Number(url.searchParams.get('moment') ?? Date.now())
      const post = init?.method === 'POST'
      if (post) {
        writes.push(moment)
        if (writes.length === 1) return Response.json({ error: 'generator_temporarily_unavailable' }, { status: 503 })
      }
      return Response.json({ state: post ? 'ready' : 'missing', revision: moment.toString(16).padStart(64, '0'),
        moment, source_revision: 'f'.repeat(64), refresh_after_ms: 900000 - moment % 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    const flush = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
    try {
      fireEvent.click(tab.getByRole('button', { name: '예배당' }))
      await flush(999)
      expect(tab.getByText('이미지 생성 모델이 잠시 요청을 받을 수 없습니다.').getAttribute('role')).toBe('alert')
      expect(writes).toEqual([quarter - 1000])
      await flush(1)
      expect(writes).toEqual([quarter - 1000, quarter])
      expect(tab.getByRole('img', { name: `${keeper.name} · 예배당` }).getAttribute('src')).toContain('moment=' + quarter)
    } finally {
      tab.unmount()
      vi.useRealTimers()
    }
  })

  it.each([
    ['network failure', 'ready'], ['network failure', 'missing'],
    ['truncated body', 'ready'], ['truncated body', 'missing'],
    ['wrong moment', 'ready'], ['wrong moment', 'missing'],
  ] as const)('checks the pinned draw after %s when metadata is %s', async (receipt, state) => {
    const keeper = makeRosterKeeper()
    const path = `/api/v1/keepers/${keeper.name}/memory-scenes/chapel`
    const revision = 'a'.repeat(64)
    const moment = 1770000000000
    const reads: (string | null)[] = []
    const writes: (string | null)[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname !== path) return Response.json({})
      const pin = url.searchParams.get('moment')
      if (init?.method === 'POST') {
        writes.push(pin)
        if (receipt === 'truncated body') {
          return new Response('{"state":', { status: 200, headers: { 'Content-Type': 'application/json' } })
        }
        if (receipt === 'wrong moment') {
          return Response.json({ state: 'ready', revision, source_revision: revision, moment: moment + 1, refresh_after_ms: 900000 })
        }
        throw new TypeError('The draw response was lost')
      }
      reads.push(pin)
      return Response.json({ state: writes.length === 0 ? 'missing' : state, revision,
        source_revision: revision, moment, refresh_after_ms: 900000 })
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '예배당' }))
    await waitFor(() => expect(reads).toEqual([null, String(moment)]))
    if (state === 'ready') {
      expect((await tab.findByRole('img', { name: `${keeper.name} · 예배당` })).getAttribute('src'))
        .toBe(`${path}/${revision}/image?moment=${moment}`)
    } else {
      fireEvent.click(await tab.findByRole('button', { name: '다시 확인' }))
      await waitFor(() => expect(reads).toEqual([null, String(moment), String(moment)]))
      await tab.findByText('이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.')
    }
    expect(writes).toEqual([String(moment)])
  })

  it('keeps empty or uncertain memory scenes from dispatching a drawing on refresh', async () => {
    const keeper = makeRosterKeeper()
    const revision = 'c'.repeat(64)
    let metadata: object = { state: 'empty' }
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (!url.includes('/memory-scenes/')) return Response.json({})
      if (init?.method === 'POST') {
        writes.push(url)
        return Response.json({ error: 'generator_unavailable' }, { status: 503 })
      }
      return Response.json(metadata)
    }))
    const tab = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} />`)
    fireEvent.click(tab.getByRole('button', { name: '일식' }))
    await tab.findByText('장면에 담을 기억이 아직 없습니다.')
    const timing = { moment: 1770000000000, source_revision: revision, refresh_after_ms: 900000 }
    metadata = { state: 'outcome_unknown', revision, ...timing }
    fireEvent(window, new Event('focus'))
    fireEvent.click(await tab.findByRole('button', { name: '다시 확인' }))
    await tab.findByText('이미 요청한 그림의 생성 결과를 아직 확인할 수 없습니다.')
    expect(writes).toEqual([])
    metadata = { state: 'missing', revision: 'd'.repeat(64), ...timing }
    fireEvent(window, new Event('focus'))
    await tab.findByText('이 Keeper가 사용할 수 있는 이미지 생성 모델이 없습니다.')
    expect(writes).toHaveLength(1)
  })

  it('reads only the changed Keeper source, coalesces a burst, and reconciles a removed row', async () => {
    const alpha = makeRosterKeeper({ name: 'alpha' })
    const beta = makeRosterKeeper({ name: 'beta' })
    let rows = [alpha, beta]
    let scope = 'workspace-a'
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let release!: () => void
    const holdRow = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }), { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        const name = typeof vars.name === 'string' ? vars.name : null
        requests.push(name ?? (vars.fresh === true ? 'fresh listing' : 'listing'))
        if (name) await holdRow
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: name ? rows.filter(row => row.name === name) : rows }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ keepers: [], rows: [], operations: [], messages: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const emit = (...events: { type: string; name: string }[]) => observer.enqueue(new TextEncoder().encode(
      events.map(event => `data: ${JSON.stringify(event)}\n\n`).join(''),
    ))
    try {
      const heading = () => view.container.querySelector('.kp-hero-name')?.textContent
      await waitFor(() => expect(heading()).toBe('alpha'))
      requests.length = 0
      const rowChange = { type: 'keeper_row_changed', name: 'alpha' }
      emit(rowChange, rowChange)
      await waitFor(() => expect(requests).toEqual(['alpha']))
      emit({ type: 'keeper_waiting_inventory_changed', name: 'beta' })
      await waitFor(() => expect(requests).toEqual(['alpha', 'turns']))
      rows = [{ ...alpha, health: 'refreshed' }, beta]
      release()
      await waitFor(() => expect(view.container.querySelector('.kp-hero')?.textContent).toContain('refreshed'))
      expect(requests).toEqual(['alpha', 'turns'])

      requests.length = 0
      emit(rowChange, { type: 'keeper_row_changed', name: 'beta' })
      await waitFor(() => expect(requests).toEqual(['fresh listing']))
      await waitFor(() => expect(readKeeperRosterSources().roster).toMatchObject({ kind: 'value', stale: false }))
      // Names overlap after the server replaces its workspace. Throw away the
      // old inventory and join the new full list even when the named row exists.
      scope = 'workspace-b'
      rows = [{ ...alpha, health: 'replacement' }, makeRosterKeeper({ name: 'gamma' })]
      requests.length = 0
      emit(rowChange)
      await waitFor(() => expect(view.container.querySelector('.kp-hero')?.textContent).toContain('replacement'))
      await waitFor(() => expect([...requests].sort()).toEqual(['alpha', 'fresh listing', 'turns']))
      rows = [beta]
      requests.length = 0
      emit(rowChange)
      await waitFor(() => expect(heading()).toBeUndefined())
      await waitFor(() => expect([...requests].sort()).toEqual(['alpha', 'fresh listing', 'turns']))
    } finally {
      release()
      await finishObserver(observer, stream)
    }
  })

  it.each(['workspace', 'Candle access'])('recovers a shared row read across remount after %s changes', async (change) => {
    let workspace = 'a'
    let admin = true
    let release!: () => void
    const holdRow = new Promise<void>(resolve => { release = resolve })
    let releaseFull!: () => void
    const holdFull = new Promise<void>(resolve => { releaseFull = resolve })
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }), { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        const name = typeof vars.name === 'string' ? vars.name : null
        const fresh = vars.fresh === true
        requests.push(name ?? (fresh ? 'fresh' : 'full'))
        if (name) await holdRow
        if (fresh) await holdFull
        const alpha = makeRosterKeeper({ name: 'alpha', candle_balance_milli: admin ? '12000' : null })
        const beta = makeRosterKeeper({ name: 'beta', candle_balance_milli: admin ? '34000' : null })
        const rows = workspace === 'a' ? [alpha, beta] : [alpha]
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, ...(admin ? { candle: {} } : {}),
          keepers: name ? rows.filter(row => row.name === name) : rows }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: [
          { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: workspace },
        ] }))
      }
      return Response.json({ keepers: [], rows: [], operations: [], messages: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const mount = () => render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const first = mount()
    try {
      await waitFor(() => expect(first.container.querySelector('.kp-hero-name')?.textContent).toBe('alpha'))
      requests.length = 0
      observer.enqueue(new TextEncoder().encode('data: {"type":"keeper_row_changed","name":"alpha"}\n\n'))
      await waitFor(() => expect(requests).toEqual(['alpha']))
      first.unmount()
      const second = mount()
      await waitFor(() => expect(second.container.querySelector('.kp-hero-name')?.textContent).toBe('alpha'))
      if (change === 'workspace') workspace = 'b'
      else admin = false
      release()
      await waitFor(() => expect(requests).toContain('fresh'))
      expect(readKeeperRosterSources().roster.kind).not.toBe('value')
      releaseFull()
      await waitFor(() => {
        const { roster, turns } = readKeeperRosterSources()
        expect(roster.kind === 'value' && roster.data.observerInstance).toBe(workspace)
        expect(roster.kind === 'value' && roster.data.hasCandleProjection).toBe(admin)
        expect(roster.kind === 'value' && roster.data.rows.map(row => row.candle_balance_milli)).toEqual(
          admin ? ['12000'] : [null, null])
        expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe(workspace)
      })
      expect(requests.filter(request => request === 'fresh')).toHaveLength(1)
    } finally {
      release()
      releaseFull()
      await finishObserver(observer, stream)
    }
  })

  it.each([
    'same', 'replaced', 'failed', 'row unavailable', 'row absent',
  ] as const)('settles the Steer control read before submitting (%s)', async scenario => {
    let workspace = 'old'
    let submitting = false
    let release!: () => void
    const full = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    const writes: Record<string, unknown>[] = []
    const alpha = makeRosterKeeper({ name: 'alpha', chat_control_token: null })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        requests.push('listing')
        if (workspace === 'new') await full
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, keepers: [alpha] }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        if (submitting && scenario === 'failed') return Response.json({}, { status: 503 })
        const status = submitting && scenario === 'row unavailable' ? 'unavailable' : 'ok'
        const rows = submitting && scenario === 'row absent' ? [] : [
          { keeper_name: 'alpha', status, turn: null, chat_control_token: workspace === 'new' ? 'new-token' : null },
        ]
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: rows }))
      }
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return new Response(`data: ${JSON.stringify(runFinished())}\n\n`, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })
    }))
    await loadKeeperRoster('manual')
    const view = render(html`<${KeeperChatTab} keeper=${alpha} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    requests.length = 0
    submitting = true
    if (scenario === 'replaced' || scenario === 'failed') workspace = 'new'
    fireEvent.input(input, { target: { value: 'intent from old workspace' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    try {
      if (scenario === 'replaced') {
        await waitFor(() => expect(requests).toEqual(['turns', 'listing']))
        expect(readKeeperRosterSources().turns.kind).not.toBe('value')
        release()
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        const { roster, turns } = readKeeperRosterSources()
        expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
        expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new-token')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
        expect(requests).toEqual(['turns', 'listing'])
      } else if (scenario === 'same') {
        await waitFor(() => expect(writes).toHaveLength(1))
        expect(writes[0]!.admission_intent).toBeUndefined()
        expect(requests).toEqual(['turns'])
      } else {
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
        expect(requests).toEqual(['turns'])
      }
    } finally {
      release()
    }
  })

  // A cached control token keeps a Steer working when the turn read fails, as
  // it did before the Steer read the turn row. A read that shows the workspace
  // was replaced still stops the old draft.
  it.each(['replaced', 'failed'] as const)('Steer with a cached control token when the turn read is %s', async scenario => {
    let workspace = 'old'
    let submitting = false
    let release!: () => void
    const full = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    const writes: Record<string, unknown>[] = []
    const alpha = makeRosterKeeper({ name: 'alpha', chat_control_token: 'old-token' })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const url = new URL(rawUrl, 'http://localhost')
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        requests.push('listing')
        if (workspace === 'new') await full
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, keepers: [alpha] }))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        requests.push('turns')
        if (submitting && scenario === 'failed') return Response.json({}, { status: 503 })
        const rows = [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: workspace === 'new' ? 'new-token' : 'old-token' }]
        return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: rows }))
      }
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return new Response(`data: ${JSON.stringify(runFinished())}\n\n`, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })
    }))
    await loadKeeperRoster('manual')
    const view = render(html`<${KeeperChatTab} keeper=${alpha} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    requests.length = 0
    submitting = true
    if (scenario === 'replaced') workspace = 'new'
    fireEvent.input(input, { target: { value: 'intent from old workspace' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    try {
      if (scenario === 'replaced') {
        await waitFor(() => expect(requests).toEqual(['turns', 'listing']))
        release()
        await view.findByText('Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        expect(writes).toEqual([])
        expect(input.value).toBe('intent from old workspace')
      } else {
        await waitFor(() => expect(writes).toHaveLength(1))
        expect(writes[0]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'old-token',
          interrupt_token: null,
          operation_id: null,
        })
      }
    } finally {
      release()
      view.unmount()
    }
  })

  it.each([null, 'scoped'])('binds Steer to its initial listing with turns instance %s', async instance => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeKeepersTurnsGqlEnvelope({
      ...(instance ? { observer_instance_id: instance } : {}),
      keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: 'token' }],
    }))))
    const token = await fetchKeeperChatControl('alpha')
    expect(token).toEqual(instance
      ? { ok: false, error: 'workspace_unconfirmed' }
      : { ok: true, value: { controlToken: 'token', autonomousTurnToken: null } })
  })

  it.each([
    ['autonomous', 'turn-tok-1'],
    ['chat_operation', null],
    ['maintenance', null],
    ['unknown_lane', null],
  ] as const)('keeps the Steer turn token only for an autonomous turn (lane %s)', async (lane, expected) => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(makeKeepersTurnsGqlEnvelope({
      keepers: [{
        keeper_name: 'alpha', status: 'ok', chat_control_token: 'token',
        turn: { lane, interrupt_token: 'turn-tok-1', owner_key: 'k', started_at_unix: 1 },
      }],
    }))))
    const control = await fetchKeeperChatControl('alpha')
    expect(control).toEqual(
      lane === 'unknown_lane'
        ? { ok: false, error: 'turns_unread' }
        : { ok: true, value: { controlToken: 'token', autonomousTurnToken: expected } },
    )
  })

  it('settles the newest workspace observed while the replacement listing is still pending', async () => {
    let workspace = 'A'
    let release!: () => void
    const secondListing = new Promise<void>(resolve => { release = resolve })
    const requests: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const listing = isKeepersRosterGqlUrl(String(input), init)
      const instance = workspace
      requests.push((listing ? 'listing ' : 'turns ') + instance)
      if (listing && instance === 'B') await secondListing
      return Response.json(listing
        ? makeKeepersRosterGqlEnvelope({ observer_instance_id: instance, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: instance })] })
        : makeKeepersTurnsGqlEnvelope({ observer_instance_id: instance, keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: instance }] }))
    }))
    await loadKeeperRoster('manual')
    workspace = 'B'
    const recovering = loadKeeperRosterSource('turns', 'manual')
    try {
      await waitFor(() => expect(requests).toContain('listing B'))
      workspace = 'C'
      await loadKeeperRosterSource('turns', 'manual')
      expect(readKeeperRosterSources().roster.kind).not.toBe('value')
    } finally {
      release()
      await recovering
    }
    const { roster, turns } = readKeeperRosterSources()
    expect(roster.kind === 'value' && roster.data.observerInstance).toBe('C')
    expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('C')
    expect(requests).toEqual(['listing A', 'turns A', 'turns B', 'listing B', 'turns C', 'listing C'])
  })

  it('drops a previous workspace roster when a concurrent refresh fails', async () => {
    let workspace = 'old'
    let listingReads = 0
    let turnReads = 0
    let release!: () => void
    const pendingListing = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        listingReads += 1
        if (workspace === 'old') {
          return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: workspace, candle: {},
            keepers: [makeRosterKeeper({ name: 'previous' })] }))
        }
        if (listingReads === 2) await pendingListing
        return Response.json({ error: 'storage unavailable' }, { status: 503 })
      }
      turnReads += 1
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: workspace, keepers: [] }))
    }))

    await loadKeeperRoster('manual')
    workspace = 'new'
    const refresh = loadKeeperRoster('manual')
    try {
      await waitFor(() => expect(turnReads).toBe(2))
    } finally {
      release()
      await refresh
    }

    expect(readKeeperRosterSources().roster.kind).toBe('failed')
  })

  it('keeps a newer workspace roster when a previous workspace turn read settles late', async () => {
    let listingReads = 0
    let release!: () => void
    const previousTurns = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        listingReads += 1
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: 'new',
          keepers: [makeRosterKeeper({ name: 'current' })] }))
      }
      await previousTurns
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'old', keepers: [] }))
    }))

    const turns = loadKeeperRosterSource('turns', 'manual')
    try {
      await loadKeeperRosterSource('listing', 'manual')
    } finally {
      release()
      await turns
    }

    const roster = readKeeperRosterSources().roster
    expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
    expect(listingReads).toBe(1)
  })

  it.each([
    ['listing', 200], ['turns', 200], ['listing', 503], ['turns', 503],
  ] as const)('hides the late old %s on first mount and settles a %i recovery', async (older, status) => {
    const other = older === 'listing' ? 'turns' : 'listing'
    let workspace = 'old'
    const requests = { listing: 0, turns: 0 }
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const source = isKeepersRosterGqlUrl(String(input), init) ? 'listing' : 'turns'
      const instance = workspace
      requests[source] += 1
      if (source === older && requests[source] === 1) await held
      if (source === older && requests[source] === 2 && status === 503) return Response.json({}, { status })
      return Response.json(source === 'listing'
        ? makeKeepersRosterGqlEnvelope({ observer_instance_id: instance, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: instance })] })
        : makeKeepersTurnsGqlEnvelope({ observer_instance_id: instance, keepers: [{ keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: instance }] }))
    }))
    const presented = new Set<string | null>()
    const dispose = effect(() => {
      const { roster, turns } = readKeeperRosterSources()
      if (roster.kind === 'value') presented.add(roster.data.rows[0]!.runtime_id)
      if (turns.kind === 'value') presented.add(turns.data.get('alpha')!.chat_control_token!)
    })
    const oldRead = loadKeeperRosterSource(older, 'manual')
    try {
      await waitFor(() => expect(requests[older]).toBe(1))
      workspace = 'new'
      await loadKeeperRosterSource(other, 'manual')
    } finally {
      release()
      try { await oldRead } finally { dispose() }
    }
    const { roster, turns } = readKeeperRosterSources()
    expect(presented.has('old')).toBe(false)
    if (status === 503) {
      expect((older === 'listing' ? roster : turns).kind).toBe('failed')
    } else {
      expect(roster.kind === 'value' && roster.data.observerInstance).toBe('new')
      expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new')
    }
    expect(requests).toEqual({ [older]: 2, [other]: 1 })
  })

  it.each([
    { delayed: 'listing', previousOwner: 'listing', wantedTurnReads: 1 },
    { delayed: 'listing', previousOwner: 'turns', wantedTurnReads: 2 },
    { delayed: 'turns', previousOwner: 'turns', wantedTurnReads: 2 },
  ])('reconciles first roster reads with delayed $delayed and old $previousOwner', async ({
    delayed, previousOwner, wantedTurnReads,
  }) => {
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    let listingReads = 0
    let turnReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isKeepersRosterGqlUrl(String(input), init)) {
        const initial = ++listingReads === 1
        const scope = initial && previousOwner === 'listing' ? 'old' : 'new'
        if (initial && delayed === 'listing') await held
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: [makeRosterKeeper({ name: 'alpha', runtime_id: scope })] }))
      }
      const initial = ++turnReads === 1
      const scope = initial && previousOwner === 'turns' ? 'old' : 'new'
      if (initial && delayed === 'turns') await held
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: scope, keepers: [
        { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: scope },
      ] }))
    }))
    const read = loadKeeperRoster('manual')
    try {
      const settled = delayed === 'listing' ? keeperRosterSources.turns : keeperRosterSources.listing
      await waitFor(() => expect(resourceCache.peek(settled)?.kind).toBe('value'))
      expect(readKeeperRosterSources().turns.kind).not.toBe('value')
      release()
      await read
      const { roster, turns } = readKeeperRosterSources()
      expect(roster.kind === 'value' && roster.data.rows[0]?.runtime_id).toBe('new')
      expect(turns.kind === 'value' && turns.data.get('alpha')?.chat_control_token).toBe('new')
      expect(listingReads).toBe(2)
      expect(turnReads).toBe(wantedTurnReads)
    } finally {
      release()
    }
  })

  it.each(['listing', 'third'])('stops when recovery reports %s and the turns owner disagrees', async confirmed => {
    let listingReads = 0
    let turnReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const listing = isKeepersRosterGqlUrl(String(input), init)
      if (listing) {
        const scope = ++listingReads === 1 ? 'listing' : confirmed
        return Response.json(makeKeepersRosterGqlEnvelope({ observer_instance_id: scope, keepers: [makeRosterKeeper({ name: 'alpha' })] }))
      }
      turnReads += 1
      return Response.json(makeKeepersTurnsGqlEnvelope({ observer_instance_id: 'turns', keepers: [
        { keeper_name: 'alpha', status: 'ok', turn: null, chat_control_token: 'foreign' },
      ] }))
    }))
    await loadKeeperRoster('manual')
    const { roster, turns } = readKeeperRosterSources()
    expect(roster.kind).toBe(confirmed === 'listing' ? 'value' : 'failed')
    expect(turns.kind).not.toBe('value')
    expect(listingReads).toBe(2)
    expect(turnReads).toBe(confirmed === 'listing' ? 2 : 1)
  })

  it('keeps the same observed turn working during a background reread', async () => {
    const keeper = makeRosterKeeper()
    const turn = {
      keeper_name: keeper.name,
      status: 'ok',
      turn: { owner_key: 'active-turn', lane: 'chat', started_at_unix: Date.now() / 1000 - 25 },
    }
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let releaseTurns!: () => void
    let refreshStarted!: () => void
    const delayedTurns = new Promise<void>(resolve => { releaseTurns = resolve })
    const started = new Promise<void>(resolve => { refreshStarted = resolve })
    let refresh = false
    let running = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(url)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(url)) {
        if (refresh) {
          refreshStarted()
          await delayedTurns
        }
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [running ? turn : { ...turn, turn: null }] }))
      }
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const status = () => view.container.querySelector('.kp-turn-progress-active strong')?.textContent
    await waitFor(() => expect(status()).toBe('작업 중'))

    refresh = true
    let read!: Promise<void>
    try {
      await act(async () => {
        read = loadKeeperRoster('sse')
        await started
      })
      expect(status()).toBe('작업 중')
    } finally {
      await act(async () => {
        releaseTurns()
        await read
      })
    }

    await waitFor(() => expect(status()).toBe('작업 중'))
    await finishObserver(observer, stream)
    await waitFor(() => expect(status()).toBe('마지막 확인'))
    running = false
    await act(async () => { await loadKeeperRoster('sse') })
    await waitFor(() => expect(status()).toBeUndefined())
  })

  it.each([false, true])('handles a superseded turn read (selected Keeper changed: %s)', async selectedChanged => {
    const keeper = makeRosterKeeper()
    const turn = {
      keeper_name: keeper.name,
      status: 'ok',
      turn: { owner_key: 'active-turn', lane: 'chat', started_at_unix: Date.now() / 1000 - 25 },
    }
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const reads = [0, 1].map(() => {
      let release!: () => void
      const promise = new Promise<void>(resolve => { release = resolve })
      return { promise, release }
    })
    let turnReads = 0
    let receivedChanges = 0
    const unsubscribe = subscribeObserverFrames(frame => {
      if (frame.raw.includes('keeper_turn_changed')) receivedChanges += 1
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersRosterGqlUrl(url)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(url)) {
        const read = reads[turnReads - 1]
        turnReads += 1
        if (read) await read.promise
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [turn] }))
      }
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const status = () => view.container.querySelector('.kp-turn-progress-active strong')?.textContent
    const change = (name: string) => observer.enqueue(new TextEncoder().encode(
      `data: ${JSON.stringify({ type: 'keeper_turn_changed', name })}\n\n`,
    ))
    try {
      await waitFor(() => expect(status()).toBe('작업 중'))
      change('another-keeper')
      await waitFor(() => expect(turnReads).toBe(2))
      const initialObservation = readKeeperRosterSources().turns
      change(selectedChanged ? keeper.name : 'another-keeper')
      await waitFor(() => expect(receivedChanges).toBe(2))
      if (selectedChanged) await waitFor(() => expect(status()).toBe('마지막 확인'))
      reads[0]!.release()
      await waitFor(() => {
        const turnObservation = readKeeperRosterSources().turns
        expect(turnObservation.kind === 'value' && turnObservation.stale).toBe(true)
        expect(turnObservation).not.toBe(initialObservation)
        expect(status()).toBe(selectedChanged ? '마지막 확인' : '작업 중')
      })
      await waitFor(() => expect(turnReads).toBe(3))
      expect(status()).toBe(selectedChanged ? '마지막 확인' : '작업 중')
      reads[1]!.release()
      await waitFor(() => {
        const turnObservation = readKeeperRosterSources().turns
        expect(turnObservation.kind === 'value' && !turnObservation.stale).toBe(true)
        expect(status()).toBe('작업 중')
      })
    } finally {
      reads.forEach(read => read.release())
      unsubscribe()
      await finishObserver(observer, stream)
    }
  })

  it('recovers a named Keeper directly from a failed roster read', async () => {
    const keeper = makeRosterKeeper()
    let unavailable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (isKeepersRosterGqlUrl(String(input))) {
        return unavailable ? Response.json({ error: { message: 'Roster is offline' } }, { status: 503 })
          : Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      }
      if (isKeepersTurnsGqlUrl(String(input))) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stage = view.container.querySelector<HTMLElement>('.kp-stage')!
    await waitFor(() => expect(stage.querySelector('[role="alert"]')?.textContent).toContain('Roster is offline'))

    unavailable = false
    const retry = stage.querySelector<HTMLButtonElement>('button')!
    retry.focus()
    fireEvent.click(retry)
    await waitFor(() => expect(stage.querySelector('.kp-textarea')).not.toBeNull())
    expect(document.activeElement).toBe(stage)
  })

  it('keeps Keeper creation available and returns focus to details when the roster is hidden', async () => {
    const keeper = makeRosterKeeper()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (isKeepersRosterGqlUrl(String(input))) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      if (isKeepersTurnsGqlUrl(String(input))) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const opener = view.getByRole('button', { name: 'Keeper 만들기' })
    opener.focus()
    fireEvent.click(opener)
    const dialog = await view.findByRole('dialog', { name: '새 Keeper 만들기' })
    expect(dialog.closest('.kp-roster')).toBeNull()
    expect(dialog.closest('[data-keeper-pane="detail"]')).not.toBeNull()
    const name = within(dialog).getByRole('textbox', { name: '이름' })
    await waitFor(() => expect(document.activeElement).toBe(name))

    // The mobile media query hides the opener while the dialog stays mounted.
    vi.spyOn(opener, 'getClientRects').mockReturnValue(document.createElement('div').getClientRects())
    vi.spyOn(opener, 'focus').mockImplementation(() => {})
    fireEvent.keyDown(name, { key: 'Escape' })
    await waitFor(() => expect(view.queryByRole('dialog', { name: '새 Keeper 만들기' })).toBeNull())
    expect(document.activeElement).toBe(view.getByRole('region', { name: 'Keeper 작업 공간' }))
  })

  it.each([
    'unchanged', 'transient failure', 'partial list', 'membership changed',
    'refused', 'restarted server', 'different owner', 'different selection', 'different account',
  ])('keeps a draft only for the same chat across a paged refresh (%s)', async change => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'member' })
    const keeper = makeRosterKeeper()
    const extra = makeRosterKeeper({ name: 'z-studio' })
    let grown = false
    const file = new File(['%PDF-1.4'], 'note.pdf', { type: 'application/pdf' })
    const id = 'att_' + 'a'.repeat(64)
    let release!: () => void
    const lastPage = new Promise<void>(resolve => { release = resolve })
    let retry = false
    const partial = change === 'partial list'
    const interrupted = partial || change === 'transient failure' || change === 'membership changed'
    let waiting = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const { pathname } = new URL(rawUrl, 'http://localhost')
      if (pathname === '/api/v1/attachments') return Response.json({
        attachment_id: id, url: '/api/v1/attachments/' + id,
        filename: file.name, mime_type: file.type, kind: 'document', bytes: file.size,
      })
      // Every server process is an observer of its own.
      const common = { observer_instance_id: grown && change === 'restarted server' ? 'other' : 'draft' }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        if (!grown && !partial) return Response.json(makeKeepersRosterGqlEnvelope({ ...common, limit: 1, total: 1, truncated: false, keepers: [keeper] }))
        const owner = change === 'different owner'
          ? { ...keeper, ownership: { kind: 'person', owner_account_id: 'member' } } : keeper
        const scope = { ...common, limit: 1, total: 2, roster_revision: 'two' }
        if (vars.offset === undefined || vars.offset === null) return Response.json(makeKeepersRosterGqlEnvelope({
          ...scope, offset: 0, next_offset: 1, truncated: true, keepers: [owner],
        }))
        const last = { ...scope, offset: 1, truncated: false, keepers: [extra] }
        if (!grown) return Response.json(makeKeepersRosterGqlEnvelope({ ...last, keepers: [] }))
        waiting = true
        await lastPage
        if (!retry && change === 'membership changed') return Response.json(makeKeepersRosterGqlEnvelope({ ...last, roster_revision: 'new' }))
        if (!retry && (interrupted || change === 'refused')) {
          return Response.json({ error: 'not available' }, { status: interrupted ? 503 : 403 })
        }
        return Response.json(makeKeepersRosterGqlEnvelope(last))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ ...common, keepers: [] }))
      }
      return Response.json({ ...common, operations: [], messages: [], rows: [], keepers: [] })
    }))
    const panel = (name: string) =>
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    const view = render(panel(keeper.name))
    const composer = () => view.container.querySelector<HTMLTextAreaElement>('.kp-textarea')
    await waitFor(() => expect(composer()).not.toBeNull())
    fireEvent.input(composer()!, { target: { value: 'unsent draft' } })
    fireEvent.drop(view.getByTestId('attachment-composer'), { dataTransfer: { files: [file], types: ['Files'] } })
    await waitFor(() => expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))
    grown = true
    let loading!: Promise<void>
    await act(async () => { loading = loadKeeperRoster('sse') })
    try {
      await waitFor(() => expect(waiting).toBe(true))
      if (!partial) expect(composer()).toBeNull()
      if (change === 'different selection') view.rerender(panel(extra.name))
      if (change === 'different account') {
        act(() => { authSession.value = makeSignedInSession({ role: 'admin', accountId: 'other' }) })
      }
    } finally {
      await act(async () => {
        release()
        await loading
      })
    }
    if (interrupted || change === 'refused') {
      expect(composer()).toBeNull()
      retry = true
      await act(async () => { await loadKeeperRoster('manual') })
    }
    await waitFor(() => expect(composer()).not.toBeNull())
    const kept = !['different owner', 'different selection', 'different account'].includes(change)
    expect(composer()?.value).toBe(kept ? 'unsent draft' : '')
    expect(view.queryByTestId('attachment-chip')?.getAttribute('data-status'))
      .toBe(kept ? 'ready' : undefined)
  })

  it.each(['first', 'continuation', 'first GraphQL', 'continuation GraphQL'])('retains the mounted Keeper chat and draft on a retryable %s page failure', async page => {
    const keeper = makeRosterKeeper()
    let status = 200
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url, init)) {
        const vars = parseKeepersGqlVariables(url, init)
        if (page.startsWith('continuation')) {
          const scope = { observer_instance_id: 'draft', roster_revision: 'same', total: 2, limit: 1 }
          if (vars.offset !== 1) return Response.json(makeKeepersRosterGqlEnvelope({
            ...scope, offset: 0, next_offset: 1, truncated: true, keepers: [keeper],
          }))
          if (status === 200) return Response.json(makeKeepersRosterGqlEnvelope({
            ...scope, offset: 1, truncated: false, keepers: [makeRosterKeeper({ name: 'studio' })],
          }))
        }
        if (status === 503 && page.endsWith('GraphQL')) {
          return Response.json({
            data: null,
            errors: [{ message: 'directory unavailable', path: ['keepers'], extensions: { code: 'KEEPER_ROSTER_UNAVAILABLE' } }],
          })
        }
        return status === 200 ? Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
          : Response.json({ error: 'roster unavailable' }, { status })
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({
          ...(page.startsWith('continuation') ? { observer_instance_id: 'draft' } : {}),
          keepers: [],
        }))
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const composer = () => view.container.querySelector<HTMLTextAreaElement>('.kp-textarea')
    await waitFor(() => expect(composer()).not.toBeNull())
    const first = composer()!
    fireEvent.input(first, { target: { value: 'unsent draft' } })

    status = 503
    await act(async () => { await loadKeeperRoster('sse') })
    expect(view.getByText(/마지막 목록 · 갱신 실패/)).toBeTruthy()
    expect(composer()).toBe(first)
    expect(first.value).toBe('unsent draft')

    status = 200
    await act(async () => { await loadKeeperRoster('sse') })
    expect(view.queryByText(/마지막 목록 · 갱신 실패/)).toBeNull()
    expect(composer()).toBe(first)
    expect(first.value).toBe('unsent draft')

    status = 404
    await act(async () => { await loadKeeperRoster('sse') })
    expect(composer()).toBeNull()
  })

  // #55067: a turn that has waited 9.9 hours read the same as one that just
  // began until the roster row carried its elapsed time.
  it('shows a running turn\'s elapsed time on its roster row', () => {
    const observedAt = 1_795_743_000_000
    const keeper = makeRosterKeeper({
      active_turn: { lane: 'proactive', started_at_unix: (observedAt - 35_602_000) / 1000 },
    })
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(observedAt)
    const row = (turnsObservation: { observedAt: number } | null) => {
      const view = render(
        html`<${KeeperRoster} roster=${observedValue([keeper])} turnsObservation=${turnsObservation} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
      )
      const text = view.container.querySelector('[data-keeper="code-reviewer-sister"]')?.textContent ?? ''
      view.unmount()
      return text
    }
    expect(row({ observedAt })).toContain('9h 53m')
    expect(row(null)).not.toContain('9h 53m')
    vi.useRealTimers()
  })

  it('renders an explicit Markdown preview in the tool inspector and preserves literal logs', async () => {
    const source = `[masc:blob sha256=${'a'.repeat(64)} bytes=64 mime=text/markdown preview="**Report**"]`
    const entry: KeeperToolCallEntry = {
      ts: 100,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'publish_artifact',
      duration_ms: 1,
      outcome: 'succeeded',
      input: null,
      output: source,
    }
    const view = render(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
    expect(view.container.querySelector('.markdown-content strong')?.textContent).toBe('Report')
    expect(view.getByTestId('tool-call-inspector-output').textContent).toBe(source)

    const log = '[WARN]: phase\n  * worker[2]\n'
    view.rerender(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${{ ...entry, output: log }} />`)
    expect(view.container.querySelector('.markdown-content')).toBeNull()
    expect(view.getByTestId('tool-call-inspector-output').textContent).toBe(log)
  })

  it('shows only recorded metadata for a delegation status lookup', () => {
    const entry: KeeperToolCallEntry = {
      ts: 100,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'masc_keeper_delegate_status',
      duration_ms: 12,
      outcome: 'succeeded',
      input: { operation_id: 'delegated-request' },
      output: { state: 'queued' },
    }
    const view = render(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
    const labels = [...view.getByTestId('tool-call-inspector-meta').querySelectorAll('.kp-pill')]
      .map((label) => label.textContent?.trim())
    expect(labels).toEqual(['masc_keeper_delegate_status', 'succeeded', '12ms'])
  })

  it('preserves literal tool output and honors stored Markdown in history', async () => {
    const log = '[WARN]: phase\n  * worker[2]\n\n<log>\n'
    const marker = `[masc:blob sha256=${'a'.repeat(64)} bytes=64 mime=text/markdown preview="**report**"]`
    const results = [log, marker, '{\n  "ok": true\n}']
    const toolCalls = [
      { id: 'log', name: 'shell', result: log },
      { id: 'report', name: 'artifact', result: marker },
      { id: 'json', name: 'status', result: { ok: true } },
    ]
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      messages: [{ id: 'saved', role: 'assistant', content: 'History', tool_calls: toolCalls }],
      has_more: false,
    }), { headers: { 'Content-Type': 'application/json' } })))

    const history = await fetchKeeperChatHistoryPageApi('code-reviewer-sister')
    expect(history.ok && history.value.messages[0]?.toolCalls?.map((tool) => tool.result))
      .toEqual(results)
    expect(results.map(toolResultMarkdownPreview)).toEqual([null, '**report**', null])
  })

  it('keeps stored images and completed images of this attempt while rejecting late frames', async () => {
    const before = `/api/v1/media/${'a'.repeat(64)}`
    const after = `/api/v1/media/${'b'.repeat(64)}`
    const next = `/api/v1/media/${'c'.repeat(64)}`
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      messages: [{
        id: 'saved', role: 'assistant', content: '',
        blocks: [
          { t: 'image', src: after, cap: '보고서' },
          { t: 'image', src: `//example.com${before}` },
        ],
      }],
    }), { headers: { 'Content-Type': 'application/json' } })))
    const history = await fetchKeeperChatHistoryPageApi('code-reviewer-sister')
    const workspaceEpoch = currentSessionEpoch()
    expect(history.ok && history.value.messages[0]?.retainedImages)
      .toEqual([{ path: after, caption: '보고서', workspaceEpoch }])

    const media = (contentGeneration: number, path: string) => ({
      type: 'CUSTOM', name: 'masc.KEEPER_MEDIA_DELTA',
      value: {
        index: 0, media_type: 'image/png', source_type: 'base64', media_ref: path,
        response: { content_generation: contentGeneration, stream_scope: 1 },
      },
    })
    const events = [
      media(1, before),
      { type: 'CUSTOM', name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: {} },
      media(2, after),
      media(1, before),
      { type: 'CUSTOM', name: 'masc.KEEPER_STREAM_MESSAGE_START', value: { content_generation: 3, stream_scope: 2 } },
      media(2, before),
      media(4, next),
      runFinished(),
    ]
    const onRetainedImages = vi.fn()
    await streamKeeperChat({
      keeper: 'code-reviewer-sister', message: 'Draw', operationId: 'op-images', mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => new Response(
        events.map((event) => `data: ${JSON.stringify(event)}\n\n`).join(''),
        { headers: { 'Content-Type': 'text/event-stream' } },
      )),
      callbacks: { onRetainedImages },
    })
    expect(onRetainedImages.mock.calls).toEqual([
      [[{ path: before, workspaceEpoch }]],
      [[{ path: after, workspaceEpoch }]],
      [[{ path: after, workspaceEpoch }, { path: next, workspaceEpoch }]],
    ])
  })

  it('attributes saved user messages to their recorded speakers', async () => {
    const messages = [
      { id: 'external', role: 'user', content: 'External message', ts: 1, speaker_name: ' Minsu ', speaker_id: 'U123', speaker_authority: 'external' },
      { id: 'peer', role: 'user', content: 'Keeper request', ts: 2, speaker_id: 'peer-keeper', speaker_authority: 'keeper' },
      { id: 'owner', role: 'user', content: 'Operator message', ts: 3, speaker_authority: 'owner' },
      { id: 'named', role: 'user', content: 'Named legacy message', ts: 4, speaker_name: 'Mina', speaker_id: 'stable-id' },
      { id: 'unattributed', role: 'user', content: 'Older message', ts: 5 },
      { id: 'agent', role: 'user', content: 'Agent session request', ts: 6, speaker_name: 'codex-session', speaker_id: 'codex-session', speaker_authority: 'agent_session' },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const speakers = Array.from(
        container.querySelectorAll('.kp-msg[data-role="user"] .kp-msg-head > span'),
        (heading) => heading.textContent?.trim(),
      )
      expect(speakers).toEqual([
        'Minsu (외부)',
        'Keeper · peer-keeper',
        'Operator',
        'Mina',
        '사용자',
        'codex-session (에이전트 세션)',
      ])
    })
  })

  it('labels a reply an operator sent on the Keeper\'s account', async () => {
    const messages = [
      { id: 'asked', role: 'user', content: '질문이요', ts: 1, speaker_name: 'Minsu', speaker_id: 'U1', speaker_authority: 'external' },
      { id: 'answer', role: 'assistant', content: '제가 대신 답해요', ts: 2, speaker_authority: 'owner',
        delivery_key: { kind: 'operator_reply', operation_id: 'discord-reply-1' }, transcript_slot: { kind: 'terminal_result' } },
      { id: 'own', role: 'assistant', content: 'Keeper 의 답', ts: 3 },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const keeper = makeRosterKeeper()
    const { container } = render(
      html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const speakers = Array.from(
        container.querySelectorAll('.kp-msg[data-role="assistant"] .kp-msg-head > span'),
        (heading) => heading.textContent?.trim(),
      )
      expect(speakers).toEqual([`Operator 답장 · ${keeper.name} 계정`, keeper.name])
    })
    const evidence = Array.from(container.querySelectorAll('.kp-msg[data-role="assistant"]'),
      (row) => row.querySelector('[data-testid="chat-reply-evidence"]') !== null)
    expect(evidence).toEqual([false, true])
  })

  it('decodes connector locations fail-closed, strips control chars, and renders Discord/Slack/Telegram headers gracefully', async () => {
    // 1. Direct unit checks: full, partial, absent, control-char, and malformed-type rejection
    expect(sanitizeConnectorLabel(' \u001b[31m연구실\u001b[0m \u001b]0;evil\u0007\u202E ops\r\n\u007f ')).toBe('연구실  ops')
    expect(sanitizeConnectorLabel('\u001b[31m\u0000\u001f\r\n\t \u202E')).toBeNull()

    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({
          kind: 'discord',
          guild_id: '100',
          channel_id: '200',
          server_name: '연구실',
          channel_name: 'general',
        })!,
      ),
    ).toBe('Discord · 연구실 · #general')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'discord', channel_id: '200', channel_name: 'general' })!,
      ),
    ).toBe('Discord · #general')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'discord', guild_id: '100', channel_id: '200', server_name: '연구실' })!,
      ),
    ).toBe('Discord · 연구실')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({
          kind: 'discord',
          channel_id: '200',
          server_name: null,
          channel_name: '\u001b[31m\u0000',
        })!,
      ),
    ).toBe('Discord')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'slack', team_id: 'T1', channel_id: 'C1', server_name: 'Acme', channel_name: 'ops' })!,
      ),
    ).toBe('Slack · Acme · #ops')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'slack', channel_id: 'C1', channel_name: 'ops' })!,
      ),
    ).toBe('Slack · #ops')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'gate', label: 'telegram', server_name: '운영팀 그룹' })!,
      ),
    ).toBe('Telegram · 운영팀 그룹')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'gate', label: 'telegram' })!,
      ),
    ).toBe('Telegram')
    expect(formatChatSurfaceLabel(decodeChatSurface({ kind: 'dashboard' })!)).toBeNull()

    // Malformed types fail closed (return null, never coerced)
    expect(decodeChatSurface({ kind: 'discord', channel_id: '200', server_name: 123 })).toBeNull()
    expect(decodeChatSurface({ kind: 'discord', channel_id: '200', channel_name: ['general'] })).toBeNull()
    expect(decodeChatSurface({ kind: 'slack', channel_id: 'C1', server_name: { bad: true } })).toBeNull()
    expect(decodeChatSurface({ kind: 'gate', label: 'telegram', server_name: false })).toBeNull()
    expect(decodeChatSurface({ kind: 'gate', label: 99 })).toBeNull()
    expect(decodeChatSurface({ kind: 'pigeon' })).toBeNull()
    expect(decodeChatSurface('unknown-surface')).toBeNull()
    expect(decodeChatSurface(42)).toBeNull()
    expect(
      decodeHistoryRow({
        id: 'bad-row',
        role: 'user',
        content: 'hi',
        ts: 1,
        speaker_authority: 'external',
        external_message_id: '301',
        surface: { kind: 'discord', channel_id: '200', server_name: 123 },
      })?.surface,
    ).toBeNull()

    // 2. End-to-end KeeperChatTab header pills across full/partial/absent/sanitized rows
    const messages = [
      {
        id: 'd-full',
        role: 'user',
        content: 'Discord full',
        ts: 1,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', guild_id: '100', channel_id: '200', server_name: '연구실', channel_name: 'general' },
      },
      {
        id: 'd-chan',
        role: 'user',
        content: 'Discord channel only',
        ts: 2,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', channel_id: '201', channel_name: '\u001b[31mdev\r\n' },
      },
      {
        id: 'd-bare',
        role: 'user',
        content: 'Discord DM',
        ts: 3,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', channel_id: '202' },
      },
      {
        id: 's-full',
        role: 'user',
        content: 'Slack full',
        ts: 4,
        speaker_name: 'Alice',
        speaker_authority: 'external',
        surface: { kind: 'slack', team_id: 'T1', channel_id: 'C1', server_name: 'Acme', channel_name: 'ops' },
      },
      {
        id: 'tg-group',
        role: 'user',
        content: 'Telegram group',
        ts: 5,
        speaker_name: 'Bob',
        speaker_authority: 'external',
        surface: { kind: 'gate', label: 'telegram', server_name: '운영팀 그룹' },
      },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const pills = Array.from(
        container.querySelectorAll('.kp-msg[data-role="user"] .kp-msg-head .kp-pill[data-tone="info"]'),
        (el) => el.textContent?.trim(),
      )
      expect(pills).toEqual([
        'Discord · 연구실 · #general',
        'Discord · #dev',
        'Discord',
        'Slack · Acme · #ops',
        'Telegram · 운영팀 그룹',
      ])
    })
  })

  it('authorizes native Discord reply in the active Keeper chat from Admin session and shell paths', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-admin-1', role: 'admin', csrfToken: 'csrf-discord-admin' })
    const keeper = makeRosterKeeper()
    const history = [
      {
        id: 'discord-row', role: 'user', content: 'Discord source', ts: 1,
        speaker_authority: 'external', external_message_id: '301',
        surface: { kind: 'discord', guild_id: '100', channel_id: '200', parent_channel_id: '199', thread_id: '200' },
      },
      { id: 'legacy-row', role: 'user', content: 'Legacy Discord source', ts: 2,
        speaker_authority: 'external', surface: 'discord' },
    ]
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'DashboardShellPathsQuery') {
        return Response.json({
          data: {
            dashboardShell: {
              paths: { effectiveBasePath: '/work', effectiveMascRoot: '/work/.masc' },
            },
          },
        })
      }
      if (url.pathname === '/api/v1/keepers/discord/reply') {
        const body = JSON.parse(init?.body as string)
        return Response.json({
          operation_id: body.operation_id, keeper_name: keeper.name, chat_id: 'discord-row',
          channel_id: '200', original_message_id: '301', state: 'delivered', message_id: '302',
        })
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages: history, has_more: false, next_cursor: null })
      }
      return Response.json(queuedOperations())
    })
    vi.stubGlobal('fetch', mockFetch)
    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click(await chat.findByRole('button', { name: 'Discord 답장' }))
    fireEvent.input(await chat.findByRole('textbox', { name: 'Discord 답장 내용' }), { target: { value: '답장' } })
    await waitFor(() => expect(chat.getByRole('button', { name: 'Discord로 보내기' }).hasAttribute('disabled')).toBe(false))
    fireEvent.click(chat.getByRole('button', { name: 'Discord로 보내기' }))
    expect((await chat.findByRole('link', { name: '전송한 메시지 열기' })).getAttribute('href'))
      .toBe('https://discord.com/channels/100/200/302')
    expect(
      mockFetch.mock.calls.filter(([input]) => {
        const u = new URL(String(input), 'http://localhost')
        return u.pathname === '/graphql' && u.searchParams.get('operationName') === 'DashboardShellPathsQuery'
      }),
    ).toHaveLength(1)
    expect(mockFetch.mock.calls.some(([input]) => String(input).includes('/api/v1/dashboard/shell'))).toBe(false)
    const request = mockFetch.mock.calls.find(([input]) => String(input) === '/api/v1/keepers/discord/reply')?.[1]
    expect(new Headers(request?.headers).get('x-masc-csrf-token')).toBe('csrf-discord-admin')
    expect(new Headers(request?.headers).get('authorization')).toBeNull()
    expect(mockFetch.mock.calls.some(([input]) => String(input).includes('/health'))).toBe(false)
    expect(JSON.parse(request?.body as string)).toMatchObject({
      chat_id: 'discord-row', keeper_name: keeper.name, content: '답장',
      expected_workspace: { base_path: '/work', masc_root: '/work/.masc' },
    })
    sessionStorage.clear()
  })

  it('shows requests beyond the first queue page and keeps the previous rows when refresh fails', async () => {
    let queueUnavailable = false
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        const cursor = url.searchParams.get('after_sequence')
        if (queueUnavailable && cursor === '100') return Response.json({ error: 'queue unavailable' }, { status: 503 })
        if (cursor === '101') return Response.json(queuedOperations())
        if (cursor === '100') return Response.json(queuedOperations([101]))
        return Response.json(queuedOperations(Array.from({ length: 100 }, (_, index) => index + 1)))
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    })
    vi.stubGlobal('fetch', mockFetch)
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    // 101 queued operations start collapsed to a 1-line summary bar; expand to inspect all pages
    await chat.findByText('대화 대기열 101건')
    expect(mockFetch.mock.calls.map(([input]) => String(input))).toContain(
      '/api/v1/keepers/code-reviewer-sister/chat/operations?state=queued&after_sequence=100',
    )
    fireEvent.click(chat.getByTestId('chat-queue-toggle'))
    await chat.findByText('Pending request 101')

    queueUnavailable = true
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await chat.findByText('이전에 조회한 대기열입니다.')
    expect(chat.getByText('Pending request 101')).toBeTruthy()
    expect(chat.getAllByRole('button', { name: '취소' }).every(button => button.hasAttribute('disabled'))).toBe(true)

    queueUnavailable = false
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await waitFor(() => {
      expect(chat.getAllByRole('button', { name: '취소' }).every(button => !button.hasAttribute('disabled'))).toBe(true)
    })
    expect(chat.getByText('Pending request 101')).toBeTruthy()
  })

  it('offers a queue retry after an initial read fails without hiding chat history', async () => {
    let queueUnavailable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        return queueUnavailable
          ? Response.json({ error: 'queue unavailable' }, { status: 503 })
          : Response.json(queuedOperations(url.searchParams.has('after_sequence') ? [] : [7]))
      }
      return Response.json({
        messages: [{ id: 'history', role: 'user', content: 'Saved chat history', ts: 1 }],
        has_more: false,
        next_cursor: null,
      })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await chat.findByText('Saved chat history')
    await chat.findByText('대기열을 불러오지 못했습니다.')

    queueUnavailable = false
    fireEvent.click(chat.getByRole('button', { name: '대기열 새로고침' }))
    await chat.findByText('Pending request 7')
    expect(chat.getByText('Saved chat history')).toBeTruthy()
  })

  it('discards queue rows when the workspace session changes with the same Keeper name', async () => {
    let respondToNewWorkspace!: (response: Response) => void
    const nextWorkspace = new Promise<Response>((resolve) => {
      respondToNewWorkspace = resolve
    })
    let changed = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        if (url.searchParams.has('after_sequence')) return Response.json(queuedOperations())
        return changed ? nextWorkspace : Response.json(queuedOperations([1]))
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await chat.findByText('Pending request 1')

    act(() => {
      changed = true
      bumpSessionEpoch()
    })
    await waitFor(() => expect(chat.queryByText('Pending request 1')).toBeNull())
    expect(chat.queryByRole('button', { name: '취소' })).toBeNull()
    respondToNewWorkspace(Response.json(queuedOperations([2])))
    await chat.findByText('Pending request 2')
  })

  it('keeps the previous Keeper queue hidden if the next Keeper read fails in the same session', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/next-keeper/chat/operations')) {
        return Response.json({ error: 'queue unavailable' }, { status: 503 })
      }
      if (url.pathname.endsWith('/chat/operations')) {
        return Response.json(queuedOperations(url.searchParams.has('after_sequence') ? [] : [1]))
      }
      return Response.json({ messages: [], rows: [] })
    }))
    const onInspect = vi.fn()
    const onMutated = vi.fn()
    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${onInspect} onMutated=${onMutated} />`,
    )
    await chat.findByText('Pending request 1')

    const keeper = makeRosterKeeper({ name: 'next-keeper' })
    chat.rerender(html`<${KeeperChatTab} keeper=${keeper} onInspect=${onInspect} onMutated=${onMutated} />`)
    expect(chat.queryByText('Pending request 1')).toBeNull()
    await chat.findByText('대기열을 불러오지 못했습니다.')
    expect(chat.queryByText('Pending request 1')).toBeNull()
    expect(chat.queryByRole('button', { name: '취소' })).toBeNull()
  })

  it('replaces a pending queue read while leaving the concurrent history read in flight', async () => {
    const held = new Map<string, {
      signal: AbortSignal | null | undefined
      respond: (response: Response) => void
    }>()
    let queueCount = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname.endsWith('/chat/operations')) {
        if (url.searchParams.has('after_sequence')) return Response.json(queuedOperations())
        queueCount += 1
        if (queueCount === 1) return Response.json(queuedOperations([1]))
        if (queueCount === 2) return new Promise<Response>((respond) => held.set('queue', { signal: init?.signal, respond }))
        return Response.json(queuedOperations([7]))
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        return new Promise<Response>((respond) => held.set('history', { signal: init?.signal, respond }))
      }
      return Response.json({ rows: [] })
    }))
    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const refreshBtn = await chat.findByRole('button', { name: '대기열 새로고침' })
    fireEvent.click(refreshBtn)
    await waitFor(() => expect(held.size).toBe(2))

    fireEvent.click(refreshBtn)
    await chat.findByText(/Pending request 7/)
    expect(held.get('queue')?.signal?.aborted).toBe(true)
    expect(held.get('history')?.signal?.aborted).toBe(false)

    await act(async () => {
      held.get('queue')?.respond(Response.json(queuedOperations([5])))
      held.get('history')?.respond(Response.json({
        messages: [{ id: 'history', role: 'user', content: 'Saved chat history', ts: 1 }],
      }))
    })
    await chat.findByText('Saved chat history')
    expect(chat.queryByText(/Pending request 5/)).toBeNull()
    expect(chat.getByText(/Pending request 7/)).toBeTruthy()
  })

  it('says that what waits could not be read, and keeps the list from before as such', async () => {
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    const row = { source: 'event_queue_pending', waiting_on: 'board_signal', what: 'Board 알림 대기', next_action: '', since: null, due_at: null }
    const list = (rows: readonly object[]) => Response.json({ total_row_count: rows.length, oldest_age_seconds: null, rows })
    // One row without what it waits on makes the whole list unreadable.
    const answers = [
      () => list([row, { ...row, waiting_on: undefined }]),
      () => list([row]),
      () => Response.json({ error: 'inventory is away' }, { status: 500 }),
      () => Response.json({ error: 'not yours' }, { status: 403 }),
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observer = c } }), { headers: observerHeaders })
      }
      if (url.includes('/waiting-inventory')) return answers.shift()!()
      if (url.includes('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ messages: [], has_more: false, next_cursor: null })
    }))
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const change = () => observer!.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
        type: 'keeper_waiting_inventory_changed', keeper_name: 'code-reviewer-sister', queue_kind: 'event_queue',
      })}\n\n`))
      const problem = () => chat.queryByTestId('chat-waiting-problem')?.textContent?.trim()
      const strip = () => chat.queryByTestId('chat-waiting-strip')

      await waitFor(() => expect(problem()).toMatch(/^기다리는 일을 읽지 못했습니다/))
      expect(strip()).toBeNull()
      change()
      await waitFor(() => expect(strip()?.textContent).toContain('Board 알림 대기'))
      expect(problem()).toBeUndefined()
      change()
      await waitFor(() => expect(problem()).toBe('기다리는 일을 읽지 못했습니다: inventory is away 아래는 그 전에 읽은 목록입니다.'))
      expect(strip()?.textContent).toContain('Board 알림 대기')
      // Who may no longer read the list does not keep it.
      change()
      await waitFor(() => expect(strip()).toBeNull())
      expect(problem()).toBe('기다리는 일을 읽지 못했습니다: not yours')
    } finally {
      await finishObserver(observer, stream)
    }
  })

  it('does not flash an empty queue strip open during background observer queue refreshes', async () => {
    let observerCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    const encoder = new TextEncoder()
    let queueCalls = 0
    let resolveSecondQueue!: (r: Response) => void
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observerCtrl = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/operations')) {
        queueCalls += 1
        if (queueCalls === 1) return Response.json(queuedOperations())
        return new Promise<Response>((resolve) => { resolveSecondQueue = resolve })
      }
      return Response.json({ messages: [], has_more: false, next_cursor: null, rows: [] })
    }))

    // Connect observer BEFORE mounting KeeperChatTab so queueCalls=2 is triggered strictly by the SSE frame.
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      await waitFor(() => expect(queueCalls).toBe(1))
      await waitFor(() => expect(chat.container.querySelector('.kp-queue-strip')).toBeNull())

      observerCtrl!.enqueue(encoder.encode(
        `data: ${JSON.stringify({
          type: 'keeper_waiting_inventory_changed',
          keeper_name: 'code-reviewer-sister',
          queue_kind: 'chat_operation',
        })}\n\n`,
      ))
      await waitFor(() => expect(queueCalls).toBe(2))
      // Queue strip stays closed (0px) while refreshing an empty queue in the background.
      expect(chat.container.querySelector('.kp-queue-strip')).toBeNull()
      resolveSecondQueue(Response.json(queuedOperations()))
      await waitFor(() => expect(chat.container.querySelector('.kp-queue-strip')).toBeNull())
    } finally {
      await finishObserver(observerCtrl, stream)
    }
  })

  it('follows an external chat through queue, live preview, and stored replies across observer reconnect', async () => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let browserSend: ReadableStreamDefaultController<Uint8Array> | undefined
    let browserOperationId: string | undefined
    let holdHistory = false
    const heldHistoryReads: { signal?: AbortSignal | null; release: () => void }[] = []
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown) => new Response(JSON.stringify(data), {
      headers: { 'Content-Type': 'application/json' },
    })
    const stream = (ready: (controller: ReadableStreamDefaultController<Uint8Array>) => void, headers = { 'Content-Type': 'text/event-stream' }) =>
      new Response(new ReadableStream({ start: ready }), {
        headers,
      })
    let queue = queuedOperations()
    const messages: object[] = [{ id: 'before', role: 'assistant', content: 'Stored before opening', ts: 1 }]
    let queueReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return stream((c) => { observer = c }, observerHeaders)
      if (url.includes('/chat/history/page')) {
        const response = json({ messages })
        if (holdHistory) return new Promise<Response>((resolve) => {
          heldHistoryReads.push({ signal: init?.signal, release: () => resolve(response) })
        })
        return response
      }
      if (url.includes('/chat/operations')) {
        queueReads++
        return json(url.includes('after_sequence=') ? queuedOperations() : queue)
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        browserOperationId = JSON.parse(String(init?.body)).request_id
        return stream((c) => { browserSend = c })
      }
      return json({ rows: [] })
    }))

    const initialObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Stored before opening')).toBeTruthy())
    const waitingChange = (keeperName: string) => frame({
      type: 'keeper_waiting_inventory_changed', keeper_name: keeperName, queue_kind: 'chat_operation',
    })
    queue = queuedOperations([2], () => 'TUI request')
    observer!.enqueue(waitingChange('other-keeper'))
    observer!.enqueue(frame({ type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'owner', preview: {
        status_text: 'Processing request', activity: 'tool', text_tail: '', updated_at_unix: 2, revision: 1,
      } },
    }))
    await waitFor(() => expect(view.container.querySelector('.kp-turn-progress-active')).toBeTruthy())
    expect(view.queryByTestId('chat-live-turn-card')).toBeNull()
    expect(view.queryByText('TUI request')).toBeNull()

    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => expect(view.container.textContent).toContain('TUI request'))

    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Browser request' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(browserSend).toBeDefined())
    const beforeQueueChange = queueReads
    queue = queuedOperations()
    messages.push({ id: 'external-reply', role: 'assistant', content: 'Reply from the TUI turn', ts: 4 })
    observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => {
      expect(queueReads).toBeGreaterThan(beforeQueueChange)
      expect(view.queryByText('TUI request')).toBeNull()
      expect(view.queryByText('Reply from the TUI turn')).toBeTruthy()
    })

    const executionId = 'op-batch-leader'
    browserSend!.enqueue(frame({ type: 'CUSTOM', name: 'masc.KEEPER_CHAT_BATCH_BOUND',
      value: { operation_id: browserOperationId, execution_id: executionId },
    }))
    browserSend!.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Shared batch reply' }))
    await waitFor(() => expect(view.queryByText('Shared batch reply')).toBeTruthy())
    messages.push(
      { id: 'browser-user', role: 'user', content: 'Browser request', ts: 5,
        delivery_key: { kind: 'operation', operation_id: browserOperationId },
        transcript_slot: { kind: 'accepted_user' } },
      { id: 'batch-assistant', role: 'assistant', content: 'Shared batch reply', ts: 6,
        delivery_key: { kind: 'operation', operation_id: executionId },
        transcript_slot: { kind: 'terminal_result' } },
      { id: 'another-external', role: 'assistant', content: 'New external reply during batch', ts: 7 },
    )
    observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
    await waitFor(() => {
      expect(view.queryByText('New external reply during batch')).toBeTruthy()
      expect(view.queryAllByText('Shared batch reply')).toHaveLength(1)
      const replies = Array.from(view.container.querySelectorAll('.kp-msg-body'), (body) => body.textContent?.trim())
      expect(replies).toContain('Shared batch reply')
      expect(replies.indexOf('Shared batch reply')).toBeLessThan(replies.indexOf('New external reply during batch'))
    })

    browserSend!.enqueue(frame(runFinished()))
    browserSend!.close()
    await waitFor(() => {
      expect(getActiveViewStreamKey()).toBeNull()
      expect(view.queryAllByText('Shared batch reply')).toHaveLength(1)
      expect(view.queryAllByText('Browser request')).toHaveLength(1)
      const replies = Array.from(view.container.querySelectorAll('.kp-msg-body'), (body) => body.textContent?.trim())
      expect(replies).toContain('Shared batch reply')
      expect(replies.indexOf('Shared batch reply')).toBeLessThan(replies.indexOf('New external reply during batch'))
    })

    holdHistory = true
    const historyAppend = frame({ type: 'keeper_chat_appended', name: keeper.name })
    observer!.enqueue(historyAppend)
    await waitFor(() => expect(heldHistoryReads).toHaveLength(1))
    const queueReadsBeforeGap = queueReads
    observer!.enqueue(historyAppend)
    observer!.enqueue(waitingChange(keeper.name))
    await waitFor(() => expect(queueReads).toBeGreaterThan(queueReadsBeforeGap))
    expect(heldHistoryReads).toHaveLength(1)

    holdHistory = false
    await finishObserver(observer, initialObserver)
    await waitFor(() => expect(observerConnected.value).toBe(false))
    messages.push({ id: 'missed-failure', role: 'request_failure', content: 'External request failed while disconnected', ts: 8 })
    const recoveredObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(view.queryByText('External request failed while disconnected')).toBeTruthy())
    expect(heldHistoryReads[0]?.signal?.aborted).toBe(true)
    await act(async () => heldHistoryReads[0]?.release())
    expect(view.queryByText('External request failed while disconnected')).toBeTruthy()
    view.unmount()
    await finishObserver(observer, recoveredObserver)
  })

  it('retains an owner preview as historical after a lifecycle edge, failed read and stream gap', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let rows: readonly object[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (isKeepersTurnsGqlUrl(String(input))) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: rows }))
      if (isKeepersRosterGqlUrl(String(input))) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
      return Response.json({ operations: [], messages: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const props = { keeper, onInspect: vi.fn(), onMutated: vi.fn() }
    const view = render(html`<${KeeperChatTab} ...${props} turnSnapshot=${read} />`)
    const readRows = async (next: readonly object[]) => {
      rows = next
      await loadKeeperRoster('manual')
      view.rerender(html`<${KeeperChatTab} ...${props} turnSnapshot=${readKeeperRosterSources().turns} />`)
    }
    const send = (event: object) =>
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ name: keeper.name, ...event })}\n\n`))
    const preview = (revision: number) => ({
      type: 'keeper_turn_preview_changed', observation: {
        owner_key: 'A', preview: { revision, status_text: 'seen ' + revision, text_tail: 'seen ' + revision, activity: 'waiting', updated_at_unix: 123 },
      },
    })
    const live = () => view.container.querySelector('.kp-turn-progress-active')?.getAttribute('data-live')
    send(preview(1))
    await waitFor(() => expect(live()).toBe('true'))
    const atUnix = 1_700_000_502
    send({ type: 'keeper_turn_succeeded', elapsed_ms: 3000, ts_unix: atUnix })
    expect(view.container.querySelector('.kp-turn-worked')).toBeNull()
    send({ type: 'keeper_turn_changed' })
    await waitFor(() => expect(live()).toBe('false'))
    const failed = observedFailed({ kind: 'server', status: 503, code: 'read_unavailable', message: 'unavailable', retryable: true })
    view.rerender(html`<${KeeperChatTab} ...${props} turnSnapshot=${failed} />`)
    expect(view.container.textContent).toContain('seen 1')
    send(preview(1))
    send({ type: 'keeper_turn_succeeded', elapsed_ms: 1000, ts_unix: atUnix - 30 })
    send(preview(2))
    await waitFor(() => expect(live()).toBe('true'))
    await readRows([{ keeper_name: keeper.name, status: 'ok', turn: {
      owner_key: 'A', lane: 'chat', started_at_unix: Date.now() / 1000 - 15, preview_observed_through: 1,
    } }])
    expect(view.getByRole('timer')).toBeTruthy()
    await readRows([{ keeper_name: keeper.name, status: 'unavailable', turn: null }])
    expect(live()).toBe('false')
    expect(view.container.textContent).toContain('seen 2')
    await readRows([])
    expect(view.getByRole('timer')).toBeTruthy()
    expect(live()).toBe('false')
    await finishObserver(observer, stream)
    await waitFor(() => expect(live()).toBe('false'))
    expect(view.container.textContent).toContain('seen 2')
    await readRows([{ keeper_name: keeper.name, status: 'ok', turn: null }])
    expect(live()).toBeUndefined()
    expect(view.container.querySelector('.kp-turn-worked')).toBeNull()
  })

  it('says what a running turn has open in one sentence above the composer, and for how long', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name, observation: { owner_key: 'A', preview },
    })}\n\n`))
    const sentence = () => view.container.querySelector('.kp-turn-progress-active')?.textContent?.replace(/\s+/g, ' ').trim()
    const timers = () => [...view.container.querySelectorAll('.kp-turn-progress-active [role="timer"]')].map((timer) => timer.getAttribute('title'))

    send({ revision: 1, status_text: 'rt · tool running: Execute · tool called: Read', activity: 'tool', last_tool: 'Execute',
      updated_at_unix: now, open_activities: [
        { kind: 'tool', tool_use_id: 'b', name: 'Read', stage: 'requested', started_at_unix: now - 2, since_unix: now - 2, cohort: null, reach: null },
        { kind: 'tool', tool_use_id: 'a', name: 'Execute', stage: 'executing', started_at_unix: now - 9, since_unix: now - 8, cohort: null, reach: 'sandbox' },
      ] })
    // The call that runs is named, with how long it has run; the rows below say each call.
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · Execute 외 1건 · 도구 실행 중 · [78]s · Keeper 턴$/))
    expect(timers()).toEqual(['이 상태로 지난 시간'])
    expect([...view.container.querySelectorAll('.kp-open-work-phrase')].map((row) => row.textContent)).toEqual([
      'Read · 도구 호출 준비', 'Execute · 도구 실행 중',
    ])

    // A server from before the list: the activity's word, and no time for a state it did not date.
    send({ revision: 2, status_text: 'rt · tool', activity: 'tool', last_tool: 'Grep', updated_at_unix: now })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 도구 실행 중 · Keeper 턴'))
    expect(timers()).toEqual([])

    // Nothing open between two steps: the activity's word again.
    send({ revision: 3, status_text: 'rt · waiting', activity: 'waiting', last_tool: 'Grep', updated_at_unix: now, open_activities: [] })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 응답 대기 중 · Keeper 턴'))

    send({ revision: 4, status_text: 'rt · receiving reasoning', activity: 'streaming', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 추론 중 · [34]s · Keeper 턴$/))

    // An attempt that failed: its list is not what happens now.
    send({ revision: 5, status_text: 'rt · provider attempt failed', activity: 'failed', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toBe('시도 실패 · Keeper 턴'))

    // Once the stream is gone the turn is a last observation: what was open stays, how long does not.
    send({ revision: 6, status_text: 'rt · receiving reasoning', activity: 'streaming', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 추론 중/))
    await finishObserver(observer, stream)
    await waitFor(() => expect(sentence()).toBe('마지막 확인 · 추론 중 · Keeper 턴'))
    expect(timers()).toEqual([])
  })

  it('names on the turn card only a tool that no open row names', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name, observation: { owner_key: 'A', preview: { updated_at_unix: now, ...preview } },
    })}\n\n`))
    const call = (name: string, stage: 'requested' | 'executing') => ({
      kind: 'tool', tool_use_id: name, name, stage, started_at_unix: now - 3, since_unix: now - 2, cohort: null, reach: null,
    })
    const toolPills = () => [...view.container.querySelectorAll('[data-testid="chat-live-turn-card"] .kp-hierarchy-rail .kp-pill')]
      .map((pill) => pill.textContent)
    const rows = () => [...view.container.querySelectorAll('[data-testid="chat-live-turn-card"] .kp-open-work-phrase')]
      .map((row) => row.textContent)

    // The last tool observed is a call the model has only started: its row says so, and no pill says that it runs.
    send({ revision: 1, status_text: 'rt · tool called: Read', activity: 'tool', last_tool: 'Read', open_activities: [call('Read', 'requested')] })
    await waitFor(() => expect(rows()).toEqual(['Read · 도구 호출 준비']))
    expect(toolPills()).toEqual([])

    // The last tool observed has returned while another call runs: it is the last tool, not the one that runs.
    send({ revision: 2, status_text: 'rt · tool running: Execute', activity: 'tool', last_tool: 'Grep', open_activities: [call('Execute', 'executing')] })
    await waitFor(() => expect(toolPills()).toEqual(['최근 도구 · Grep']))
    expect(rows()).toEqual(['Execute · 도구 실행 중'])

    // Nothing is open and no streaming tail or failure: live card stays hidden while composer bar shows status.
    send({ revision: 3, status_text: 'rt · waiting', activity: 'waiting', last_tool: 'Grep', open_activities: [] })
    await waitFor(() => expect(view.queryByTestId('chat-live-turn-card')).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('응답 대기 중')

    // A server from before the list with a streaming tail still shows the tool pill on the card.
    send({ revision: 4, status_text: 'rt · tool', activity: 'tool', last_tool: 'Grep', text_tail: 'searching' })
    await waitFor(() => expect(toolPills()).toEqual(['도구 실행 중 · Grep']))

    await finishObserver(observer, stream)
  })

  it("says the turn on its card in the dashboard's words once the open work is listed", async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    let revision = 0
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'A', preview: { revision: ++revision, updated_at_unix: now, last_tool: null, ...preview } },
    })}\n\n`))
    const call = (name: string) => ({
      kind: 'tool', tool_use_id: name, name, stage: 'executing', started_at_unix: now - 3, since_unix: now - 2, cohort: null, reach: null,
    })
    const card = () => view.container.querySelector('[data-testid="chat-live-turn-card"]')
    const texts = (selector: string) => [...(card()?.querySelectorAll(selector) ?? [])].map((line) => line.textContent?.trim())
    // The card's lines, top to bottom: `rows` stands for the list of open work.
    const lines = () => [...(card()?.querySelectorAll('.kp-live-turn-status, .kp-open-work') ?? [])]
      .map((line) => line.matches('.kp-open-work') ? 'rows' : line.textContent?.trim())
    const tone = (testId: string) => card()?.querySelector(`[data-testid="${testId}"]`)?.getAttribute('data-tone') ?? null
    const laneTitle = () => card()?.querySelector('.kp-pill[data-tone="brass"]')?.getAttribute('title') ?? null

    // The rows say what runs: the server's sentence is not drawn beside them, and stays behind the lane's name.
    send({ status_text: 'rt-1 · tool running: Execute', activity: 'tool', open_activities: [call('Execute')] })
    await waitFor(() => expect(texts('.kp-open-work-phrase')).toEqual(['Execute · 도구 실행 중']))
    expect(lines()).toEqual(['rows'])
    expect(laneTitle()).toBe('rt-1 · tool running: Execute')

    // Nothing is open and no text_tail/failure: card hides, composer progress line carries the status.
    send({ status_text: 'rt-1 · waiting for model', activity: 'waiting', open_activities: [] })
    await waitFor(() => expect(card()).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('응답 대기 중')

    // A preparation step is said above the call the list still holds.
    send({
      status_text: 'rt-1 · preparing', activity: 'preparing', open_activities: [call('Execute')],
      preparation: { phase: 'context', turn_ref: null, started_at_unix: now - 4, state: 'active', finished_at_unix: null, elapsed_ns: null },
    })
    await waitFor(() => expect(lines()).toEqual(['준비 중 · 컨텍스트', 'rows']))

    // The attempt failed: one line says so and why, in the tone of a turn that stopped short.
    send({ status_text: 'rt-1 · attempt failed · last failure: 429 from provider', activity: 'failed', open_activities: [], last_failure: '429 from provider' })
    await waitFor(() => expect(lines()).toEqual(['시도 실패 · 429 from provider']))
    expect(tone('chat-turn-failure')).toBe('bad')

    // A failed attempt whose reason the server did not send still reports failure in the composer bar.
    send({ status_text: 'rt-1 · attempt failed', activity: 'failed', open_activities: [] })
    await waitFor(() => expect(card()).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('시도 실패')

    // A server from before the list omits open_activities; the composer bar still says what runs.
    send({ status_text: 'rt-2 · tool running: Execute · last failure: 429 from provider', activity: 'tool', last_failure: '429 from provider' })
    await waitFor(() => expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('도구 실행 중'))

    await finishObserver(observer, stream)
  })

  it('says which preparation step a turn is in, and that a step which did not finish stopped', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    let revision = 0
    const send = (preparation: object | undefined) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'A', preview: {
        revision: ++revision, status_text: 'rt · preparing', activity: 'preparing', last_tool: null, updated_at_unix: now,
        open_activities: [], preparation,
      } },
    })}\n\n`))
    const progress = () => view.container.querySelector('.kp-turn-progress-active')
    const sentence = () => progress()?.textContent?.replace(/\s+/g, ' ').trim()
    const step = { phase: 'workspace_memory', turn_ref: null, started_at_unix: now - 4, state: 'active', finished_at_unix: null, elapsed_ns: null }

    send(step)
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 준비 중 · 공유 기억 · [45]s · Keeper 턴$/))
    expect(progress()?.getAttribute('data-tone')).toBe('info')

    // The step is done and the server has seen nothing after it yet: no time runs.
    send({ ...step, state: 'prepared', finished_at_unix: now - 1, elapsed_ns: '3000000000' })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 공유 기억 준비 완료 · Keeper 턴'))

    // A step that did not finish: the turn is not said to be working.
    send({ ...step, phase: 'tools', state: 'raised', finished_at_unix: now, elapsed_ns: '4000000000' })
    await waitFor(() => expect(sentence()).toBe('도구 준비 중 예외 · Keeper 턴'))
    expect(progress()?.getAttribute('data-tone')).toBe('bad')
    expect(view.container.querySelector('.kp-turn-progress-active .kp-live-dot')).toBeNull()

    // A server from before the field, or a step this dashboard cannot read: the activity's word.
    send(undefined)
    await waitFor(() => expect(sentence()).toBe('작업 중 · 준비 중 · Keeper 턴'))
    expect(progress()?.getAttribute('data-tone')).toBe('info')

    await finishObserver(observer, stream)
  })

  it('invalidates in-flight earlier-page prepend and resets pagination when reconnect observes an authoritative empty history', async () => {
    const keeper = makeRosterKeeper()
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let cleared = false
    const heldEarlierReads: { signal?: AbortSignal | null; release: () => void }[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const stream = (onStart: (controller: ReadableStreamDefaultController<Uint8Array>) => void, headers = { 'Content-Type': 'text/event-stream' }) =>
      new Response(new ReadableStream<Uint8Array>({ start: onStart }), {
        status: 200,
        headers,
      })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return stream((c) => { observer = c }, observerHeaders)
      if (url.includes('/chat/history/page')) {
        if (url.includes('cursor=cur-1')) {
          return json({
            messages: [{ id: 'old-1', role: 'assistant', content: 'Loaded earlier page 1', ts: 2 }],
            has_more: true,
            next_cursor: 'cur-2',
          })
        }
        if (url.includes('cursor=cur-2')) {
          const response = json({
            messages: [{ id: 'old-0', role: 'assistant', content: 'Stale delayed earlier row', ts: 1 }],
            has_more: true,
            next_cursor: 'cur-3',
          })
          return new Promise<Response>((resolve) => {
            heldEarlierReads.push({ signal: init?.signal, release: () => resolve(response) })
          })
        }
        if (cleared) {
          return json({ messages: [], has_more: false, next_cursor: null })
        }
        return json({
          messages: [{ id: 'head-1', role: 'assistant', content: 'Latest before clear', ts: 3 }],
          has_more: true,
          next_cursor: 'cur-1',
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({ rows: [] })
    }))

    const initialObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Latest before clear')).toBeTruthy())

    // 1. Load one earlier page so hasLoadedEarlierRef becomes true and nextCursor advances to cur-2
    fireEvent.click(view.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(view.queryByText('Loaded earlier page 1')).toBeTruthy())

    // 2. Start loading cur-2 and hold it in flight across disconnect + authoritative empty reconnect
    fireEvent.click(view.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(heldEarlierReads).toHaveLength(1))

    cleared = true
    await finishObserver(observer, initialObserver)
    await waitFor(() => expect(observerConnected.value).toBe(false))

    const recoveredObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => {
      expect(view.queryByText('Latest before clear')).toBeNull()
      expect(view.queryByText('Loaded earlier page 1')).toBeNull()
      expect(view.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull()
    })
    expect(heldEarlierReads[0]?.signal?.aborted).toBe(true)

    // 3. Even if the delayed earlier-page response settles after abort, stale rows and old cursor stay dropped
    await act(async () => heldEarlierReads[0]?.release())
    await new Promise((r) => setTimeout(r, 30))
    expect(view.queryByText('Stale delayed earlier row')).toBeNull()
    expect(view.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull()

    view.unmount()
    await finishObserver(observer, recoveredObserver)
  })

  it('shows autonomous turns from the transcript route among direct rows only while 메모리·내부 is shown', async () => {
    const keeper = makeRosterKeeper()
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const transcriptReads: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({
          messages: [
            { id: 'd-1', role: 'user', content: 'Direct question', ts: 10 },
            { id: 'd-2', role: 'assistant', content: 'Direct answer', ts: 30 },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.endsWith('/chat/history')) {
        transcriptReads.push(url)
        // The transcript route repeats the chat-store tail before its autonomous rows.
        // More retained turns than the render window must not push direct rows out.
        return json([
          { id: 'd-2', role: 'assistant', content: 'Direct answer', ts: 30 },
          { id: 'autonomous:t-1', role: 'assistant', ts: 20, content: 'Approved the radio script',
            autonomous_turn: { turn_id: 't-1' } },
          ...Array.from({ length: 130 }, (_, i) => ({
            id: `autonomous:later-${i}`, role: 'assistant', ts: 40 + i, content: `Later turn ${i}`,
            autonomous_turn: { turn_id: `later-${i}` },
          })),
        ])
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({ rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Direct answer')).toBeTruthy())
    expect(view.queryByTestId('chat-autonomous-card')).toBeNull()
    expect(transcriptReads).toHaveLength(0)

    fireEvent.click(view.getByTestId('chat-display-menu'))
    fireEvent.click(view.getByTestId('chat-toggle-internal'))
    await waitFor(() => expect(view.getAllByTestId('chat-autonomous-card')).toHaveLength(131))
    expect(view.getAllByTestId('chat-autonomous-card')[0]!.textContent).toContain('Approved the radio script')
    const rows = [...view.container.querySelectorAll('.kp-msg')].map((row) => row.textContent ?? '')
    const at = (text: string) => rows.findIndex((row) => row.includes(text))
    expect(at('Direct question')).toBeGreaterThanOrEqual(0)
    expect(at('Direct question')).toBeLessThan(at('Approved the radio script'))
    expect(at('Approved the radio script')).toBeLessThan(at('Direct answer'))
    expect(view.getAllByText('Direct answer')).toHaveLength(1)
    expect(at('Direct answer')).toBeLessThan(at('Later turn 0'))

    // Hiding again drops the turns. The saved choice goes back to the default.
    fireEvent.click(view.getByTestId('chat-toggle-internal'))
    await waitFor(() => expect(view.queryByTestId('chat-autonomous-card')).toBeNull())
  })

  it('dispatches Queue (Enter) vs Steer (⌘↵) with separate operation IDs', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return new Response(JSON.stringify({ messages: [], has_more: false, next_cursor: null }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/chat/operations')) {
        return new Response(JSON.stringify(queuedOperations()), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Ack!' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    // Hangul IME composition Enter must NOT submit mid-composition (P1-6)
    fireEvent.input(input, { target: { value: '한글 조합중' } })
    fireEvent.keyDown(input, { key: 'Enter', isComposing: true })
    expect(streamBodies.length).toBe(0)

    fireEvent.input(input, { target: { value: 'Normal follow-up' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    // Rapid duplicate Enter while in-flight must be ignored (P1-6 double-submit guard)
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => expect(streamBodies.length).toBe(1))
    expect(streamBodies[0]!.admission_intent).toBeUndefined()
    expect('channel' in streamBodies[0]!).toBe(false)
    // Wait for first reply to finish and composer to re-enable
    await waitFor(() => {
      expect(container.textContent).toContain('Ack!')
      expect(getActiveViewStreamKey()).toBeNull()
    })

    fireEvent.input(input, { target: { value: 'Urgent steer' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    await waitFor(() => expect(streamBodies.length).toBe(2))
    const steerBody = streamBodies[1]!
    // The first turn already finished, so nothing is running: the steer carries no
    // interrupt target (null) — not its own request id.
    expect(steerBody.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-tok-1',
      interrupt_token: null,
      operation_id: null,
    })
  })

  it('steer (⌘↵) mid-stream targets the running batch execution id, not its own operation id', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let firstController: ReadableStreamDefaultController<Uint8Array> | undefined
    const frame = (event: object) => `data: ${JSON.stringify(event)}\n\n`
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        if (streamBodies.length === 1) {
          // First turn: batch-bound to its own request id via the server's CUSTOM
          // envelope (the tab drops a frame bound to another member), first delta
          // rendered, then the stream stays open (still running).
          const firstSse =
            frame({
              type: 'CUSTOM',
              name: 'masc.KEEPER_CHAT_BATCH_BOUND',
              value: { operation_id: parsed.request_id, execution_id: 'exec-live-1' },
            }) +
            frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working hard' })
          return new Response(
            new ReadableStream<Uint8Array>({
              start: (controller) => {
                firstController = controller
                controller.enqueue(new TextEncoder().encode(firstSse))
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Steered!' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First question' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamBodies.length).toBe(1))
    // Batch-bound + first delta rendered: sendingOperationRef now holds exec-live-1.
    await waitFor(() => expect(container.textContent).toContain('Working hard'))
    const scheduleFrame = vi.spyOn(globalThis, 'requestAnimationFrame').mockReturnValue(1)
    const cancelFrame = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation(() => {})
    firstController!.enqueue(new TextEncoder().encode(
      frame({ type: 'TEXT_MESSAGE_CONTENT', delta: ' and still writing' }),
    ))
    await waitFor(() => expect(scheduleFrame).toHaveBeenCalledTimes(1))
    expect(container.textContent).not.toContain('and still writing')

    fireEvent.input(input, { target: { value: 'Urgent pivot' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    await waitFor(() => expect(streamBodies.length).toBe(2))
    const steerBody = streamBodies[1]!
    // The steer targets the RUNNING turn's batch execution id — not the new message's own id.
    expect(steerBody.admission_intent).toEqual({
      kind: 'interactive',
      control_token: 'ctrl-tok-1',
      interrupt_token: null,
      operation_id: 'exec-live-1',
    })
    // Neither the new message's own request id nor the running turn's request id.
    expect(steerBody.request_id).not.toBe('exec-live-1')
    expect(streamBodies[0]!.request_id).not.toBe('exec-live-1')

    try {
      firstController?.close()
    } catch {
      // already cancelled by the steer abort
    }
    await waitFor(() => expect(container.textContent).toContain('Steered!'))
    await waitFor(() => expect(container.textContent).toContain('Working hard and still writing'))
    expect(cancelFrame).toHaveBeenCalledWith(1)
  })

  it('steer (⌘↵) without a control token leaves the running stream and its slot alone', async () => {
    const streamBodies: Record<string, unknown>[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let firstController: ReadableStreamDefaultController<Uint8Array> | undefined
    let firstSignal: AbortSignal | null | undefined
    const frame = (event: object) => `data: ${JSON.stringify(event)}\n\n`
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamBodies.push(parsed)
        firstSignal = init?.signal
        const firstSse =
          frame({
            type: 'CUSTOM',
            name: 'masc.KEEPER_CHAT_BATCH_BOUND',
            value: { operation_id: parsed.request_id, execution_id: 'exec-live-1' },
          }) + frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Still working' })
        return new Response(
          new ReadableStream<Uint8Array>({
            start: (controller) => {
              firstController = controller
              controller.enqueue(new TextEncoder().encode(firstSse))
            },
          }),
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      // Query.keeperTurns: the roster carries no control token for this keeper.
      if (isKeepersTurnsGqlUrl(url, init)) {
        return json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return json({ keepers: [], messages: [], operations: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper({ chat_control_token: null })} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First question' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamBodies.length).toBe(1))
    await waitFor(() => expect(container.textContent).toContain('Still working'))
    const runningSignal = firstSignal

    fireEvent.input(input, { target: { value: 'Urgent pivot' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })

    // The token lookup fails: the Steer is refused with its draft kept, and the
    // running turn's stream is neither aborted nor replaced by a second POST.
    await waitFor(() => expect(container.textContent).toContain('control token'))
    expect(streamBodies.length).toBe(1)
    expect(runningSignal?.aborted).toBe(false)
    expect((input as HTMLTextAreaElement).value).toBe('Urgent pivot')
    expect(container.textContent).toContain('Still working')

    await act(async () => { firstController!.close() })
  })

  it('loads Debug Companion traces only when opened, even in a wide chat', async ({ onTestFinished }) => {
    const originalWidth = window.innerWidth
    vi.stubGlobal('innerWidth', 1365)
    onTestFinished(() => { vi.stubGlobal('innerWidth', originalWidth) })
    const traceReads: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const path = new URL(String(input), window.location.href).pathname
      const endpoint = path.split('/').at(-1)
      if (endpoint === 'turn-records' || endpoint === 'tool-calls' || endpoint === 'raw-traces') {
        traceReads.push(endpoint)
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
    await waitFor(() => expect([...traceReads].sort()).toEqual(['raw-traces', 'tool-calls', 'turn-records']))

    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(view.queryByRole('tab', { name: '실행 추적' })).toBeNull()
  })

  it('renders 3-way discriminated Memory tab states and Config CAS 409 conflict_cas alert', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { read_error: 'corrupted ordinary snapshot' },
          source_bound: { present: false },
          events_unreadable_lines: 0,
          events_read_error: null,
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { present: true, epoch_count: 3, archived_turns_count: 45, anchor_bytes: 2048, latest_epoch_id: 3, observations_count: 12, archived_epochs_through: 2, covers_through_turn: 't45', read_error: null },
          canonical_turns: { present: true, turn_count: 60, latest_turn_id: 't60', compaction_watermark_seq: 45, compaction_watermark_epoch: 3, history_resets_count: 0, read_error: null },
          memory_digest: { present: true, revision: 9, digest_sha256: 'abc', bytes: 1024, fact_count: 12, derived_count: 2 },
          librarian_molt: { writer_kind: 'llm', writer_state: null, pending_molt: null, available_acts: ['resume'] },
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({ returned: 0, undecodable_lines: 0, entries: [], activity: { events: [], notes: [] } }, 'code-reviewer-sister'))
      }
      if (url.includes('/api/v1/config/schema')) {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:code-reviewer-sister',
            keeper: 'code-reviewer-sister',
            file_exists: true,
            file_sha256: 'deadbeef1234',
            categories: [
              {
                id: 'autonomy',
                title: 'Autonomy',
                field_count: 1,
                fields: [
                  {
                    table: 'keeper',
                    key: 'activation_mode',
                    full_key: 'keeper.activation_mode',
                    type: 'enum',
                    current_value: 'manual',
                    default_value: 'manual',
                    provenance: 'keeper',
                    value_state: 'written_unshipped',
                    reload_scope: 'next_turn',
                    secret: false,
                    writable: true,
                    description: 'Activation mode',
                    enum_values: ['manual', 'autonomous'],
                  },
                ],
              },
            ],
          },
        })
      }
      if (url.includes('/api/v1/config/patch')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as { dry_run?: boolean }
        if (body.dry_run) {
          return json({
            schema_version: 1,
            instance_id: 'i1',
            generated_at_unix: 1,
            data: {
              applied: false,
              dry_run: true,
              target: 'keeper:code-reviewer-sister',
              changed: true,
              before_sha256: 'deadbeef1234',
              new_sha256: 'cafebabe5678',
              snapshot_id: null,
              reload_scope: 'next_turn',
              unified_diff: '-activation_mode = "manual"\n+activation_mode = "autonomous"',
              validation_warnings: [],
            },
          })
        }
        return json({ error: { code: 'conflict_cas', message: 'sha mismatch' } }, 409)
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({ providers: [] })
      }
      return json({})
    })
    vi.stubGlobal('fetch', mockFetch)

    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(mem.getByRole('button', { name: '자세히 보기' }))
    await waitFor(() => {
      expect(mem.container.querySelector('[data-branch="read_error"]')?.textContent).toContain('corrupted ordinary snapshot')
      expect(mem.container.querySelector('[data-branch="absent"]')?.textContent).toContain('스냅샷 없음')
      expect(mem.container.textContent).toContain('archived 45 · observations 12 · archived through epoch 2 · covers t45')
    })
    mem.unmount()

    const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(cfg.getByLabelText('언제 일하나')).toBeTruthy())

    const select = cfg.getByLabelText('언제 일하나') as HTMLSelectElement
    fireEvent.change(select, { target: { value: 'autonomous' } })

    fireEvent.click(cfg.getByRole('button', { name: '바뀌는 것 보기' }))
    await waitFor(() => {
      expect(cfg.container.textContent).toContain('+activation_mode = "autonomous"')
    })

    fireEvent.click(cfg.getByRole('button', { name: '저장' }))
    await waitFor(() => {
      expect(cfg.container.querySelector('[data-testid="settings-cas-conflict"]')).toBeTruthy()
    })
  })

  it('renders honest Portrait try-on preview (single bare item id) and KeepersWorkspace 2-pane shell', async () => {
    let releaseTurns!: () => void
    const waitForTurns = new Promise<void>((resolve) => { releaseTurns = resolve })
    const requestedUrls: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperCandleLedgerRead(input)) {
        return json({
          data: gqlCandleLedgerReady({
            ledgerState: 'PRESENT',
            totalEvents: 1,
            policy: {
              configuration: 'ENABLED',
              disabledReason: null,
              pricingMode: 'FIXED',
              halfLife: { mode: 'DECAY', halfLifeHours: 168, halfLifeSec: 604800 },
            },
            supply: {
              issuedMilli: '50000',
              burnedMilli: '5000',
              circulatingMilli: '45000',
              totalSupplyMilli: '50000',
              activeKeepers: 1,
            },
            balances: [
              {
                keeper: 'code-reviewer-sister',
                balanceMilli: '12500',
                decayedMilli: '1250',
                lastEventUnix: 100,
                ownedItems: ['glasses'],
              },
            ],
            recentEvents: [
              {
                seq: 1,
                atUnix: 100,
                atRfc3339: '2026-11-24T00:00:00Z',
                kind: 'GRANTED',
                item: null,
                slot: null,
                choice: null,
                equipped: null,
                goalId: null,
                amountMilli: '12500',
                reason: null,
              },
            ],
          }),
        })
      }
      if (url.includes('/api/v1/keepers/code-reviewer-sister/items')) {
        return json({
          status: 'ready',
          keeper: 'code-reviewer-sister',
          account_revision: '1',
          equipment: makeRosterKeeper().portrait_equipment,
          balance_milli: '12500',
          owned_items: ['glasses'],
          catalog: [
            { id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '5000' },
            { id: 'crown', slot: 'head', price_status: 'priced', price_milli: '9000' },
            { id: 'leaf_wings', slot: 'back', price_status: 'priced', price_milli: '12501' },
          ],
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [
            { name: 'code-reviewer-sister', ownership: { kind: 'operator' }, status: 'running', phase: 'running', health: 'healthy', attention: { state: 'clear' }, paused: false, keepalive_running: true, runtime_id: 'claude-code', context_ratio: 0.4 },
          ],
        }))
      }
      if (isKeepersTurnsGqlUrl(url)) {
        await waitForTurns
        return json(makeKeepersTurnsGqlEnvelope({ keepers: [{ keeper_name: 'code-reviewer-sister', status: 'ok', turn: { lane: 'chat_operation' } }] }))
      }
      if (url.includes('/portrait.png')) {
        return new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), {
          status: 200,
          headers: { 'Content-Type': 'image/png' },
        })
      }
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({})
    })
    vi.spyOn(URL, 'createObjectURL').mockImplementation(() => `blob:portrait-${requestedUrls.length}`)
    vi.stubGlobal('fetch', mockFetch)

    const pc = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${makeRosterKeeper()} onMutated=${vi.fn()} />`)
    // The read on mount is out: the refresh button says so, and stops when it ends.
    expect(pc.getByRole('button', { name: REFRESH_BUSY_LABEL }).getAttribute('aria-busy')).toBe('true')
    await waitFor(() => expect(pc.container.textContent).toContain('12.500 C'))
    await waitFor(() => expect(pc.getByRole('button', { name: '새로고침' }).getAttribute('aria-busy')).toBe('false'))
    const policyNote = pc.container.querySelector('[role="note"]')
    expect(policyNote?.classList.contains('kp-roster-sub')).toBe(true)
    expect(policyNote?.classList.contains('kp-pill')).toBe(false)
    // Must NOT spoof /mcp purchase; clicking preview updates portrait img to bare `?preview=crown` via authenticated blob fetch
    fireEvent.click(pc.getByRole('button', { name: '왕관 미리보기' }))
    await waitFor(() => {
      const img = pc.container.querySelector('img.kp-portrait-preview') as HTMLImageElement | null
      expect(img).not.toBeNull()
      expect(img?.getAttribute('data-portrait-url')).toContain('preview=crown')
      expect(img?.getAttribute('src')).toMatch(/^blob:/)
    })
    expect(requestedUrls.some((u) => u.includes('preview=crown'))).toBe(true)
    const autoImage = pc.container.querySelector('img.kp-portrait-preview')!
    const autoSrc = autoImage.getAttribute('src')
    const expectedOutfit = new URL(autoImage.getAttribute('data-portrait-url')!, 'http://localhost').searchParams.get('expected_equipment')
    fireEvent.click(pc.getByRole('button', { name: '고딕' }))
    await waitFor(() => {
      const image = pc.container.querySelector('img.kp-portrait-preview')!
      const styled = new URL(image.getAttribute('data-portrait-url')!, 'http://localhost')
      expect(styled.searchParams.get('style')).toBe('gothic')
      expect(styled.searchParams.get('preview')).toBe('crown')
      expect(styled.searchParams.get('expected_equipment')).toBe(expectedOutfit)
      expect(image.getAttribute('src')).not.toBe(autoSrc)
    })
    expect(requestedUrls.some(url => url.includes('/memory-scenes/'))).toBe(false)
    fireEvent.click(pc.getByRole('button', { name: '자동' }))
    await waitFor(() => expect(pc.container.querySelector('img.kp-portrait-preview')?.getAttribute('src')).toBe(autoSrc))
    fireEvent.input(pc.getByRole('combobox', { name: '카탈로그 필터' }), { target: { value: 'back' } })
    await waitFor(() => expect(pc.queryByRole('button', { name: '왕관 미리보기' })).toBeNull())
    expect(pc.getByText(/0.001 C 부족/)).toBeTruthy()
    fireEvent.click(pc.getByRole('button', { name: '나뭇잎 날개 미리보기' }))
    await waitFor(() => expect(requestedUrls.some(u => {
      const params = new URL(u, 'http://localhost').searchParams
      return params.get('preview') === 'leaf_wings' && JSON.parse(params.get('expected_equipment') ?? '{}').back === 'bare_back'
    })).toBe(true))
    expect(requestedUrls.some((u) => u === '/mcp')).toBe(false)
    pc.unmount()

    const onNavigate = vi.fn()
    const ws = render(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="code-reviewer-sister" entityTab="chat" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => expect(ws.getByRole('heading', { name: 'code-reviewer-sister' })).toBeTruthy())
    expect(ws.container.querySelector('main.kp-stage')).toBeNull()
    expect(ws.container.querySelector('section.kp-stage[aria-label="Keeper 작업 공간"]')).not.toBeNull()
    fireEvent.click(ws.getByTestId('keeper-meta-menu'))
    expect(ws.getByTestId('keeper-status-says').textContent).toBe('지금 일하는지 확인하는 중입니다.')
    fireEvent.click(ws.getByTestId('keeper-meta-menu'))
    expect(ws.container.querySelectorAll('*').length).toBeLessThan(1200)
    fireEvent.click(ws.getByRole('tab', { name: '기억' }))
    expect(onNavigate).toHaveBeenCalledWith('/keepers/code-reviewer-sister/memory')

    releaseTurns()
    await waitFor(() => expect(ws.queryByText('● 대화 턴')).toBeTruthy())
  })

  it('offers a free purchase draft for a worn but unowned starter ornament within the current session', async () => {
    const keeper = makeRosterKeeper()
    let ownsGlasses = false
    let walletRefresh: Promise<void> | null = null
    const fetch = vi.fn(async (input: RequestInfo | URL, _init?: RequestInit) => {
      if (String(input).includes('/portrait.png')) {
        return new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), { headers: { 'Content-Type': 'image/png' } })
      }
      if (String(input).endsWith('/items') && walletRefresh) {
        await walletRefresh
        return Response.json({ status: 'off', keeper: keeper.name, portrait: { state: 'ready', equipment: keeper.portrait_equipment } })
      }
      const payload = String(input).endsWith('/items')
        ? { status: 'ready', keeper: keeper.name, equipment: keeper.portrait_equipment,
          balance_milli: '0', owned_items: ownsGlasses ? ['glasses'] : [],
          catalog: [{ id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '0' }] }
        : isKeeperCandleLedgerRead(input)
          ? { data: gqlCandleLedgerReady({ ledgerState: 'MISSING' }) }
          : { data: {} }
      return new Response(JSON.stringify(payload), { headers: { 'Content-Type': 'application/json' } })
    })
    vi.stubGlobal('fetch', fetch)

    const openDraft = vi.fn()
    const wardrobe = render(html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${keeper} onMutated=${vi.fn()} onOpenChatDraft=${openDraft} />`)
    const glassesPreview = { name: '안경 미리보기' }
    const requestDraft = { name: 'Keeper에게 보낼 문구' }
    fireEvent.click(await wardrobe.findByRole('button', glassesPreview))
    fireEvent.click(wardrobe.getByText('Keeper 대화 요청 문구'))
    const draft = wardrobe.getByRole('textbox', requestDraft) as HTMLTextAreaElement
    expect(draft.value).toBe('glasses 장신구를 최대 0 milli-Candle에 구매하고 착용해 줘.')
    expect(draft.readOnly).toBe(true)

    let releaseWallet!: () => void
    walletRefresh = new Promise<void>(resolve => { releaseWallet = resolve })
    const prepare = wardrobe.getByText('대화 초안에 담기', { selector: 'button' })
    const refresh = wardrobe.getByRole('button', { name: '새로고침' })
    act(() => {
      refresh.click()
      prepare.click()
    })
    expect(openDraft).not.toHaveBeenCalled()
    expect(wardrobe.queryByText('대화 초안에 담기')).toBeNull()
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    await act(async () => releaseWallet())
    await wardrobe.findByText(/Candle 상점이 꺼져 있습니다/)
    expect(wardrobe.queryByText('대화 초안에 담기')).toBeNull()

    walletRefresh = null
    ownsGlasses = true
    act(() => { bumpSessionEpoch() })
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    fireEvent.click(await wardrobe.findByRole('button', glassesPreview))
    expect(wardrobe.getByRole('button', glassesPreview).getAttribute('aria-pressed')).toBe('true')
    expect(wardrobe.queryByText('Keeper 대화 요청 문구')).toBeNull()
    expect(fetch.mock.calls.every(([, init]) => (init?.method ?? 'GET') === 'GET')).toBe(true)
  })

  it('adds wardrobe requests to the same Keeper chat draft with its attachment and leaves sending to the user', async () => {
    const keeper = makeRosterKeeper()
    const other = makeRosterKeeper({ name: 'another-keeper' })
    const privateKeeper = { ...keeper, name: 'private-keeper', ownership: { kind: 'person', owner_account_id: 'someone-else' } }
    const attachmentId = `att_${'a'.repeat(64)}`
    const file = new File(['%PDF-1.4'], 'sketch.pdf', { type: 'application/pdf' })
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname } = new URL(String(input), 'http://localhost')
      if ((init?.method ?? 'GET') !== 'GET') writes.push(pathname)
      if (pathname === '/api/v1/attachments') return Response.json({
        attachment_id: attachmentId, url: `/api/v1/attachments/${attachmentId}`,
        filename: file.name, mime_type: file.type, kind: 'document', bytes: file.size,
      })
      if (isKeepersRosterGqlUrl(String(input), init)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper, other, privateKeeper] }))
      if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      if (pathname.endsWith('/items')) return Response.json({
        status: 'ready', keeper: pathname.split('/').at(-2), equipment: keeper.portrait_equipment,
        balance_milli: '0', owned_items: ['scarf'], catalog: [
          { id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '0' },
          { id: 'scarf', slot: 'neck', price_status: 'unpriced' },
        ],
      })
      if (isKeeperCandleLedgerRead(input, init)) return Response.json({ data: gqlCandleLedgerReady({ ledgerState: 'MISSING' }) })
      if (pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ keepers: [], rows: [], messages: [], has_more: false })
    }))
    function RoutedKeepers() {
      const route = currentRoute.value
      return html`<${RoutedScreen} screen=${KeepersWorkspace} subroute=${route.subroute} entityId=${route.entityId} entityTab=${route.entityTab}
        onNavigate=${resetRouterForTests} onInspect=${vi.fn()} />`
    }
    resetRouterForTests(`/keepers/${keeper.name}/chat`)
    const view = render(html`<${RoutedKeepers} />`)
    const composer = async () => await view.findByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    const openWardrobe = () => fireEvent.click(view.getByText('초상화 · Candle', { selector: 'button' }))
    const stageItem = async (name: string) => {
      openWardrobe()
      fireEvent.click(await view.findByLabelText(`${name} 미리보기`))
      fireEvent.click(await view.findByText('대화 초안에 담기', { selector: 'button' }))
      expect(currentRoute.peek().path).toBe(`/keepers/${keeper.name}/chat`)
      return composer()
    }
    try {
      const original = '/btw 먼저 이 스케치를 봐 줘.  '
      fireEvent.input(await composer(), { target: { value: original } })
      fireEvent.drop(view.getByTestId('attachment-composer'), { dataTransfer: { files: [file], types: ['Files'] } })
      await waitFor(() => expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))

      const purchase = 'glasses 장신구를 최대 0 milli-Candle에 구매하고 착용해 줘.'
      const equip = 'scarf 장신구를 neck 부위에 착용해 줘.'
      const first = await stageItem('안경')
      expect(first.value).toBe(`${purchase}\n\n${original}`)
      expect(first.readOnly).toBe(false)
      expect(document.activeElement).toBe(first)
      expect((await stageItem('안경')).value).toBe(`${purchase}\n\n${original}`)
      expect((await stageItem('목도리')).value).toBe(`${equip}\n\n${purchase}\n\n${original}`)
      expect(view.getByTestId('attachment-chip').textContent).toContain(file.name)
      expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready')

      act(() => resetRouterForTests(`/keepers/${other.name}/chat`))
      expect((await composer()).value).toBe('')
      expect(view.queryByTestId('attachment-chip')).toBeNull()
      fireEvent.input(await composer(), { target: { value: '이 계정의 초안' } })
      act(() => { authSession.value = makeSignedInSession({ accountId: 'other-account', role: 'worker' }) })
      expect((await composer()).value).toBe('')
      act(() => resetRouterForTests(`/keepers/${privateKeeper.name}/portrait-candle`))
      fireEvent.click(await view.findByLabelText('안경 미리보기'))
      expect(view.queryByText('대화 초안에 담기', { selector: 'button' })).toBeNull()
      expect(writes).toEqual(['/api/v1/attachments'])
    } finally {
      view.unmount()
      resetRouterForTests()
    }
  })

  it('keeps newer composer edits when a Steer control read finishes', async () => {
    const keeper = makeRosterKeeper({ chat_control_token: null })
    let resolveTurns!: (response: Response) => void
    const turns = new Promise<Response>(resolve => { resolveTurns = resolve })
    const sent: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = new URL(String(input), 'http://localhost').pathname
      if (isKeepersTurnsGqlUrl(String(input), init)) return turns
      if (path === '/api/v1/keepers/chat/stream') {
        sent.push(JSON.parse(String(init?.body)).message)
        return Response.json({ error: 'fixture' }, { status: 409 })
      }
      return Response.json({ messages: [], operations: [] })
    }))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'first request' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    fireEvent.input(input, { target: { value: 'next unsent request' } })
    await act(async () => resolveTurns(Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [{ keeper_name: keeper.name, status: 'ok', turn: null }] }))))
    await waitFor(() => expect(sent).toEqual(['first request']))
    expect(input.value).toBe('next unsent request')
  })

  describe('Steer on a running autonomous turn', () => {
    const AUTO_TOKEN = '0190a3e2-7b1c-4d2e-9f00-123456789abc'
    const turnsBody = (keeperName: string, lane: string) => makeKeepersTurnsGqlEnvelope({
      keepers: [{
        keeper_name: keeperName, status: 'ok', chat_control_token: 'ctrl-auto',
        turn: { lane, interrupt_token: AUTO_TOKEN, owner_key: 'k', started_at_unix: 1 },
      }],
    })

    it.each([
      ['autonomous', AUTO_TOKEN],
      ['chat_operation', null],
    ] as const)('names the turn token only when the turn row is %s', async (lane, expected) => {
      const keeper = makeRosterKeeper({ chat_control_token: null })
      const bodies: Record<string, unknown>[] = []
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(turnsBody(keeper.name, lane))
        if (path === '/api/v1/keepers/chat/stream') {
          bodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'The PR already merged' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        await waitFor(() => expect(bodies).toHaveLength(1))
        expect(bodies[0]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'ctrl-auto',
          interrupt_token: expected,
          operation_id: null,
        })
      } finally {
        view.unmount()
      }
    })

    // The incident the RFC starts from: Enter queued a message behind a long
    // autonomous turn, and a later Steer named only that queued message, which
    // is not running, so nothing was cut.
    it('cuts the autonomous turn while this tab\'s own earlier message waits queued', async () => {
      const keeper = makeRosterKeeper({ chat_control_token: 'ctrl-auto' })
      const bodies: Record<string, unknown>[] = []
      let firstStream: ReadableStreamDefaultController<Uint8Array> | null = null
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(turnsBody(keeper.name, 'autonomous'))
        if (path === '/api/v1/keepers/chat/stream') {
          const body = JSON.parse(String(init?.body)) as Record<string, unknown>
          bodies.push(body)
          if (bodies.length === 1) {
            const frame = `data: ${JSON.stringify(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))}\n\n`
            return new Response(new ReadableStream<Uint8Array>({
              start: (controller) => {
                firstStream = controller
                controller.enqueue(new TextEncoder().encode(frame))
              },
            }), { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
          }
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'first via Enter' } })
        fireEvent.keyDown(input, { key: 'Enter' })
        await waitFor(() => expect(view.container.textContent).toContain('전송 대기'))
        fireEvent.input(input, { target: { value: 'The PR already merged' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        await waitFor(() => expect(bodies).toHaveLength(2))
        expect(bodies[1]!.admission_intent).toEqual({
          kind: 'interactive',
          control_token: 'ctrl-auto',
          interrupt_token: AUTO_TOKEN,
          operation_id: null,
        })
      } finally {
        try { (firstStream as ReadableStreamDefaultController<Uint8Array> | null)?.close() } catch { /* already aborted */ }
        view.unmount()
      }
    })

    it('does not send the draft a second time when Enter is pressed during the Steer read', async () => {
      const keeper = makeRosterKeeper({ chat_control_token: 'ctrl-auto' })
      const bodies: Record<string, unknown>[] = []
      let releaseTurns!: () => void
      const turnsGate = new Promise<void>((resolve) => { releaseTurns = resolve })
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const path = new URL(String(input), 'http://localhost').pathname
        if (isKeepersTurnsGqlUrl(String(input), init)) {
          await turnsGate
          return Response.json(turnsBody(keeper.name, 'autonomous'))
        }
        if (path === '/api/v1/keepers/chat/stream') {
          bodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
          return Response.json({ error: 'fixture' }, { status: 409 })
        }
        return Response.json({ messages: [], operations: [] })
      }))
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      try {
        const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
        fireEvent.input(input, { target: { value: 'cut it' } })
        fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
        fireEvent.keyDown(input, { key: 'Enter' })
        await act(async () => releaseTurns())
        await waitFor(() => expect(bodies).toHaveLength(1))
        await act(async () => { await new Promise((resolve) => setTimeout(resolve, 50)) })
        expect(bodies).toHaveLength(1)
        expect((bodies[0]!.admission_intent as Record<string, unknown>).interrupt_token).toBe(AUTO_TOKEN)
      } finally {
        view.unmount()
      }
    })
  })

  it('does not send a pending Steer after leaving the Keeper chat', async () => {
    let releaseTurns!: () => void
    const waitForTurns = new Promise<void>((resolve) => { releaseTurns = resolve })
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeepersTurnsGqlUrl(url)) {
        await waitForTurns
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return new Response(JSON.stringify({ keepers: [], messages: [], operations: [] }), {
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)
    const view = render(html`<${KeeperChatTab}
      keeper=${makeRosterKeeper({ chat_control_token: null })} onInspect=${vi.fn()} onMutated=${vi.fn()}
    />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Steer current Keeper' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    await waitFor(() => expect(mockFetch.mock.calls.some(([url]) => isKeepersTurnsGqlUrl(String(url)))).toBe(true))
    view.unmount()
    await act(async () => releaseTurns())
    expect(mockFetch.mock.calls.some(([url]) => String(url).includes('/api/v1/keepers/chat/stream'))).toBe(false)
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
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const body = url.includes('/prompt-capture?') ? promptCapture : url.includes('/provider-input') ? manifest : {}
      return new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    const prompt = await fetchKeeperPromptCaptureApi('albini', 'tr1#2')
    expect(prompt.ok && prompt.value.blocks.map(b => b.id)).toEqual(['dynamic_context'])
    const input = await fetchKeeperProviderInputApi('albini', 'tr1#2')
    expect(input.ok && [input.value.wire.provider, input.value.wire.model, input.value.wire.bodyBytes, input.value.parts.length])
      .toEqual(['openai-compatible', 'm', 2048, 1])
  })

  it('sends raw binary audio for Voice STT, guards Clear/Reset with TargetLockedAction, and preserves Config drafts on OAuth toggle', async () => {
    let voiceContentType: string | null = null
    let voiceBodyWasBinary = false
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url === '/api/v1/voice/transcribe') {
        const hdrs = init?.headers as Record<string, string> | undefined
        voiceContentType = hdrs?.['Content-Type'] ?? null
        voiceBodyWasBinary = init?.body instanceof ArrayBuffer || init?.body instanceof Uint8Array
        return json({ text: 'hello world' })
      }
      if (url.includes('/checkpoints')) {
        return json({ keeper: 'code-reviewer-sister', trace_id: 'tr1', current_status: 'available', current: { snapshot_id: 'snap-1', message_count: 4, created_at: 100, latest_preview: null }, current_error: null, history: [], history_errors: [] })
      }
      if (url.includes('/api/v1/config/schema')) {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:code-reviewer-sister',
            keeper: 'code-reviewer-sister',
            file_exists: true,
            file_sha256: 'deadbeef1234',
            categories: [{ id: 'autonomy', title: 'Autonomy', field_count: 1, fields: [{ table: 'keeper', key: 'activation_mode', full_key: 'keeper.activation_mode', type: 'enum', current_value: 'manual', default_value: 'manual', provenance: 'keeper', value_state: 'written_unshipped', reload_scope: 'next_turn', secret: false, writable: true, description: 'mode', enum_values: ['manual', 'autonomous'] }] }],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({
          providers: [
            { provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['gh_pr'] },
            { provider: 'slack', provider_label: 'Slack', attached: false, login_kept_here: true },
          ],
        })
      }
      if (url.includes('/identity-switch')) return json({ ok: true })
      if (url.includes('/oauth-login')) return json({ authorize_url: 'https://slack.com/oauth/v2/authorize?client_id=123' })
      // The Config tab's schedules, webhooks, and messenger cards: this Keeper has none.
      if (isScheduledAutomationPageRead(url)) return json({ data: gqlScheduledAutomationPageData([]) })
      if (url.endsWith('/composite')) return json({ secret_projection: { error: null, saved_env: [] } })
      if (url.endsWith('/webhooks')) return json({ keeper: 'code-reviewer-sister', complete: true, connections: [] })
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({}, keeperMemoryKeeper(url)))
      }
      if (url.includes('/graphql')) return json({ data: { gateConnectors: [] } })
      if (url.includes('/auth/keepers/slack-guests')) return json({ grants: [], invitations: [], owner: { state: 'unregistered' } })
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    // P1-2: Voice STT sends raw binary with audio/webm
    const sttRes = await transcribeVoiceAudio(new Uint8Array([1, 2, 3, 4]).buffer, 'audio/webm')
    expect(sttRes.ok).toBe(true)
    if (sttRes.ok) expect(sttRes.value).toBe('hello world')
    expect(voiceContentType).toBe('audio/webm')
    expect(voiceBodyWasBinary).toBe(true)

    // P2-2: Clear/Reset require confirmation inside TargetLockedAction
    const cmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(cmp.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(cmp.getByRole('button', { name: 'Clear Context…' })).toBeTruthy())
    fireEvent.click(cmp.getByRole('button', { name: 'Clear Context…' }))
    await waitFor(() => {
      expect(cmp.container.querySelector('.tla')).toBeTruthy()
      expect(cmp.getByRole('button', { name: 'Clear Context 실행 확인' })).toBeTruthy()
    })
    cmp.unmount()

    // P2-4: OAuth switch preserves unsaved TOML drafts & authorize_url renders clickable https link
    const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(cfg.getByLabelText('언제 일하나')).toBeTruthy())
    const select = cfg.getByLabelText('언제 일하나') as HTMLSelectElement
    select.value = 'autonomous'
    fireEvent(select, new Event('change', { bubbles: true }))
    expect(cfg.container.textContent).toContain('저장하지 않은 변경 1개')

    openKeeperSettings('code-reviewer-sister', 'connections')
    fireEvent.click(await cfg.findByRole('button', { name: 'GitHub 끄기' }))
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('GitHub 비활성화'))).toBe(true),
    )
    expect(cfg.container.querySelector('[role="alert"]')).toBeNull()

    expect(cfg.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    fireEvent.click(cfg.getByRole('button', { name: /서비스 추가/ }))
    const search = cfg.getByRole('searchbox', { name: '추가할 서비스 검색' })
    fireEvent.input(search, { target: { value: 'missing' } })
    expect(cfg.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    expect(cfg.getByRole('button', { name: 'GitHub 끄기' })).toBeTruthy()
    fireEvent.input(search, { target: { value: 'slAcK' } })
    const settings = cfg.getByRole('button', { name: 'Slack 앱 설정' })
    fireEvent.click(settings)
    const client = cfg.getByLabelText('OAuth Client ID')
    expect(document.activeElement).toBe(client)
    fireEvent.keyDown(client, { key: 'Escape', isComposing: true })
    expect(document.activeElement).toBe(client)
    fireEvent.keyDown(client, { key: 'Escape' })
    expect(document.activeElement).toBe(settings)
    fireEvent.click(cfg.getByRole('button', { name: 'Slack 연결' }))
    await waitFor(() => {
      const link = cfg.getByRole('link', { name: 'OAuth 인증 페이지 열기 ↗' }) as HTMLAnchorElement
      expect(link.href).toBe('https://slack.com/oauth/v2/authorize?client_id=123')
      expect(link.rel).toBe('noopener noreferrer')
    })
    // Draft change must still be preserved when switching back to runtime config!
    openKeeperSettings('code-reviewer-sister')
    expect(cfg.container.textContent).toContain('저장하지 않은 변경 1개')
    expect((cfg.getByLabelText('언제 일하나') as HTMLSelectElement).value).toBe('autonomous')
  })

  it('recovers cut-reply stream via /chat/events journal and renders Work & Sandbox tab', async () => {
    let savedNoteBody: Record<string, unknown> | null = null
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exactOperation) return json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id: decodeURIComponent(exactOperation[1]!),
        state: 'Running',
      })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        // Cut mid-stream without RUN_FINISHED!
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial' })}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/chat/events')) {
        return json({
          schema: 'masc.keeper_chat_events.v2',
          has_more: false,
          next_since_seq: 1,
          events: [
            { event: { type: 'RUN_STARTED' } },
            { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Full recovered reply', response: { content_generation: 0, stream_scope: 0 } } },
          ],
        })
      }
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [{
                id: 'Task:t-1',
                taskId: 't-1',
                title: 'Audit sandbox',
                priority: 1,
                goalId: 'g-1',
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskInProgress', assigneeName: 'code-reviewer-sister' },
              }],
            },
          },
        })
      }
      if (url.includes('/tool-calls')) {
        return json({ keeper: 'code-reviewer-sister', count: 1, health: 'ok', entries: [{ ts: 100, record_kind: 'tool_call', keeper: 'code-reviewer-sister', tool: 'rg', duration_ms: 18, outcome: 'succeeded', input: {}, output: {} }] })
      }
      if (url.includes('/tool-stats')) {
        return json({ keeper: 'code-reviewer-sister', window_hours: 24, total_entries: 1, tools: [{ name: 'rg', call_count: 1, success_count: 1, failure_count: 0, avg_duration_ms: 18, p95_duration_ms: 18 }] })
      }
      if (url.includes('/operator-note')) {
        if (init?.method === 'POST') {
          savedNoteBody = JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>
          return json({ keeper: 'code-reviewer-sister', pending: true, note: { text: savedNoteBody.text, created_by: 'op', created_at: 200, consumed_turn: null } })
        }
        return json({ keeper: 'code-reviewer-sister', pending: false, note: { text: 'Initial note', created_by: 'op', created_at: 100, consumed_turn: 5 } })
      }
      if (isKeeperSandboxGqlUrl(url, 'code-reviewer-sister')) {
        return json(keeperSandboxFoundGqlBody({ keeper: 'code-reviewer-sister', backend: 'microvm' }))
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Trigger cut stream' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => expect(chat.container.textContent).toContain('Full recovered reply'))
    chat.unmount()

    const ws = render(html`<${KeeperWorkSandboxTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(ws.container.textContent).toContain('Audit sandbox')
      expect(ws.container.textContent).toContain('microvm')
      expect(ws.getByRole('region', { name: /이 Keeper의 도구 호출/ }).textContent).toContain('0건')
      expect(ws.container.textContent).toContain('rg')
    })

    const noteArea = ws.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
    fireEvent.input(noteArea, { target: { value: 'Prioritize tests next turn' } })
    fireEvent.click(ws.getByRole('button', { name: '다음 턴에 전하기' }))
    await waitFor(() => {
      expect(savedNoteBody).toEqual({ text: 'Prioritize tests next turn' })
    })
  })

  it('shows a received Keeper task while other reads are pending and preserves edits across note reads and writes', async () => {
    const keeper = 'code-reviewer-sister'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), {
        status, headers: { 'Content-Type': 'application/json', 'x-masc-sse-instance-id': 'sandbox' },
      })
    let resolveSandbox!: (response: Response) => void
    let resolveNote!: (response: Response) => void
    let resolveSave!: (response: Response) => void
    const firstSandbox = new Promise<Response>(resolve => { resolveSandbox = resolve })
    const noteRead = new Promise<Response>(resolve => { resolveNote = resolve })
    const noteWrite = new Promise<Response>(resolve => { resolveSave = resolve })
    let sandboxReads = 0
    const saves: unknown[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [{
                id: 'Task:t-1',
                taskId: 't-1',
                title: 'Inspect local cache',
                priority: 1,
                goalId: null,
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskInProgress', assigneeName: keeper },
              }],
            },
          },
        })
      }
      if (isKeeperSandboxGqlUrl(url, keeper)) {
        if (++sandboxReads === 1) return firstSandbox
        if (sandboxReads === 2) {
          return json({
            data: { keeperSandbox: { __typename: 'KeeperSandboxUnavailable', message: 'Route unavailable' } },
          })
        }
        if (sandboxReads === 3) return json(keeperSandboxNotFoundGqlBody('No sandbox telemetry'))
        return json(keeperSandboxFoundGqlBody({ keeper, backend: 'microvm' }))
      }
      if (url.endsWith('/operator-note')) {
        if (init?.method === 'POST') {
          saves.push(JSON.parse(String(init.body)))
          return noteWrite
        }
        return noteRead
      }
      if (url.endsWith('/forks?view=recent')) {
        return json({
          schema: 'masc.keeper-forks.dashboard.v2', keeper, view: 'recent',
          journal: 'absent',
          outstanding: { total: 0, awaiting_snapshot: 0, waiting: 0, occupied: 0, awaiting_handoff: 0, held_destinations: 0 },
          sampled_at: 1, first_waiting_at: null, turn_log: 'not_needed', rows: [], next_before: null,
        })
      }
      return json({ entries: [], tools: [] })
    })
    vi.stubGlobal('fetch', mockFetch)
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByText('Inspect local cache')
    expect(view.getByRole('region', { name: 'Keeper 샌드박스 상태' }).textContent).toContain('샌드박스 불러오는 중')
    expect(view.queryByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')).toBeNull()

    const note = view.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
    fireEvent.input(note, { target: { value: 'Temporary draft' } })
    fireEvent.input(note, { target: { value: '' } })
    await act(async () => {
      resolveNote(json({ keeper, pending: false, note: { text: 'Old saved note' } }))
      resolveSandbox(json({ error: 'Sandbox unavailable' }, 503))
    })
    expect((await view.findByTestId('keeper-words-delivered')).textContent).toContain('Old saved note')
    expect(note.value).toBe('')
    await view.findByRole('alert')
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText(/Route unavailable/)
    expect(view.queryByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText('microvm')
    expect(sandboxReads).toBe(4)
    expect(mockFetch.mock.calls.filter(([url]) => graphqlOperation(String(url)) === 'KeeperLinkedTasksApiQuery')).toHaveLength(1)

    fireEvent.input(note, { target: { value: 'Save this draft' } })
    fireEvent.click(view.getByRole('button', { name: '다음 턴에 전하기' }))
    expect((view.getByRole('button', { name: '저장 중…' }) as HTMLButtonElement).disabled).toBe(true)
    fireEvent.input(note, { target: { value: 'Keep editing during the save' } })
    await act(async () => {
      resolveSave(json({ ok: true, keeper, pending: true, note: { text: 'Save this draft' } }))
    })
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'success' && t.message === '다음 턴에 전합니다')).toBe(true),
    )
    expect(saves).toEqual([{ text: 'Save this draft' }])
    expect(note.value).toBe('Keep editing during the save')
    expect(view.getByText('저장되지 않은 초안')).toBeTruthy()
  })

  it('empties the box once a turn of this Keeper has read the words, even one that never succeeds', async () => {
    const keeper = 'code-reviewer-sister'
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let note = { keeper, pending: true, note: { text: 'Resume task 195', created_at: 10, consumed_turn: null as number | null } }
    let noteReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (url.endsWith('/operator-note')) {
        noteReads += 1
        return Response.json(note)
      }
      return Response.json({ entries: [], tools: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    // The server sends this when a turn takes its place and when it lets go, whether or not it succeeded.
    const turnMoves = (name: string) => act(async () => {
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ type: 'keeper_turn_changed', name })}\n\n`))
    })
    try {
      const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      const box = view.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
      await waitFor(() => expect(box.value).toBe('Resume task 195'))
      expect(view.queryByTestId('keeper-words-delivered')).toBeNull()

      const before = noteReads
      await turnMoves(keeper)
      await waitFor(() => expect(noteReads).toBe(before + 1))
      expect(box.value).toBe('Resume task 195')

      note = { ...note, pending: false, note: { ...note.note, consumed_turn: 12 } }
      await turnMoves('another-keeper')
      await turnMoves(keeper)
      await waitFor(() => expect(box.value).toBe(''))
      expect(noteReads).toBe(before + 2)
      const said = view.getByTestId('keeper-words-delivered').textContent
      expect(said).toContain('Resume task 195')
      expect(said).toContain('12')
    } finally {
      await finishObserver(observer, stream)
    }
  })

  it.each([
    { partial: true, matching: true },
    { partial: true, matching: false },
    { partial: false, matching: true },
    { partial: false, matching: false },
  ])('qualifies Keeper matches in the workspace backlog sample (partial=$partial, match=$matching)', async ({ partial, matching }) => {
    const keeper = 'hermes'
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: {
                todo: 0,
                claimed: 1,
                inProgress: 0,
                awaitingVerification: 0,
                done: partial ? 24 : 0,
                cancelled: 0,
              },
              currentTasks: [{
                id: 'Task:t-sample',
                taskId: 't-sample',
                title: 'Retained review',
                priority: 1,
                goalId: null,
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskClaimed', assigneeName: matching ? keeper : 'other' },
              }],
            },
          },
        })
      }
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const region = view.getByRole('region', { name: '연결된 작업' })
    await waitFor(() =>
      expect(region.textContent).toContain(
        partial
          ? '작업 공간 전체 25건 중 1건 조회'
          : (matching ? 'Retained review' : '조회된 담당 작업 없음'),
      ),
    )
    expect(region.textContent?.includes('작업 공간 전체 25건 중 1건 조회')).toBe(partial)
    expect(region.textContent).not.toContain('Linked Tasks (25)')
    if (matching) {
      expect(view.getByText('Retained review')).toBeTruthy()
    } else if (partial) {
      expect(region.textContent).not.toContain('연결된 Task (0)')
      expect(region.textContent).not.toContain('조회된 담당 작업 없음')
      expect(region.textContent).toContain('이 조회 결과에서 담당 작업을 찾지 못했습니다.')
    } else {
      expect(region.textContent).toContain('연결된 Task (0)')
      expect(region.textContent).toContain('조회된 담당 작업 없음')
    }
    view.unmount()
  })

  it('filters KeeperLinkedTasksApiQuery across all TaskLifecycle variants and surfaces TasksBacklogUnavailable', async () => {
    const keeper = 'hermes'
    let unavailable = false
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        if (unavailable) {
          return Response.json({
            data: { tasks: { __typename: 'TasksBacklogUnavailable', detail: 'backlog store unreadable' } },
          })
        }
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 1, claimed: 1, inProgress: 0, awaitingVerification: 1, done: 1, cancelled: 1 },
              currentTasks: [
                { id: 'Task:t-todo', taskId: 't-todo', title: 'Unassigned todo', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:00:00Z', lifecycle: { __typename: 'TaskTodo', todo: true } },
                { id: 'Task:t-claimed', taskId: 't-claimed', title: 'Claimed by hermes', priority: 1, goalId: 'g-1', lastTransitionAt: '2026-12-15T00:01:00Z', lifecycle: { __typename: 'TaskClaimed', assigneeName: keeper } },
                { id: 'Task:t-await', taskId: 't-await', title: 'Awaiting proof', priority: 2, goalId: null, lastTransitionAt: '2026-12-15T00:02:00Z', lifecycle: { __typename: 'TaskAwaitingVerification', assigneeName: keeper } },
                { id: 'Task:t-done', taskId: 't-done', title: 'Done by other', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:03:00Z', lifecycle: { __typename: 'TaskDone', assigneeName: 'other' } },
                { id: 'Task:t-cancel', taskId: 't-cancel', title: 'Cancelled task', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:04:00Z', lifecycle: { __typename: 'TaskCancelled', cancelledBy: keeper } },
              ],
            },
          },
        })
      }
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const region = view.getByRole('region', { name: '연결된 작업' })
    await waitFor(() => expect(region.textContent).toContain('Claimed by hermes'))
    expect(region.textContent).toContain('연결된 Task (2)')
    expect(region.textContent).toContain('Awaiting proof')
    expect(region.textContent).not.toContain('Unassigned todo')
    expect(region.textContent).not.toContain('Done by other')
    expect(region.textContent).not.toContain('Cancelled task')
    view.unmount()

    unavailable = true
    const errView = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const errRegion = errView.getByRole('region', { name: '연결된 작업' })
    await waitFor(() => expect(errRegion.textContent).toContain('backlog store unreadable'))
    errView.unmount()
  })

  it('enforces D4 Person Keeper Owner-only privacy for Memory, Chat, Prompt, Debug, and Work while allowing Admin sandbox telemetry and emergency shutdown', async () => {
    const otherPersonOwnership = { kind: 'person' as const, ownerAccountId: 'acct-alice' }
    const otherPersonKeeper = makeRosterKeeper({
      name: 'alice-personal',
      ownership: otherPersonOwnership,
    })
    // Non-owner Admin: DENIED private reads/writes (memory, chat, prompt, debug, operator-note/tool-calls)
    // ALLOWED sandbox telemetry + emergency shutdown (D4)
    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin', csrfToken: 'csrf-admin' })
    const paths: string[] = []
    const urls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      paths.push(url.pathname)
      urls.push(url.toString())
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'KeeperLinkedTasksApiQuery') {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [],
            },
          },
        })
      }
      if (isKeeperSandboxGqlUrl(url.toString(), 'alice-personal')) {
        return Response.json(keeperSandboxFoundGqlBody({ keeper: 'alice-personal', backend: 'docker' }))
      }
      if (url.pathname === '/api/v1/keepers/alice-personal/shutdown') {
        return Response.json({ ok: true, action: 'shutdown', name: 'alice-personal' })
      }
      return Response.json({ ok: true })
    }))

    // 1. Memory tab -> Owner-only notice, 0 memory fetches
    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="alice-personal" ownership=${otherPersonOwnership} />`)
    expect(mem.getByTestId('keeper-memory-owner-only')).toBeTruthy()
    mem.unmount()

    // 2. Chat tab -> Owner-only notice, 0 chat fetches
    const chat = render(html`<${KeeperChatTab} keeper=${otherPersonKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(chat.getByTestId('keeper-chat-owner-only')).toBeTruthy()
    chat.unmount()

    // 3. Prompt tab -> Owner-only notice, 0 prompt fetches
    const prompt = render(html`<${KeeperPromptTab} keeperName="alice-personal" ownership=${otherPersonOwnership} />`)
    expect(prompt.getByTestId('keeper-prompt-owner-only')).toBeTruthy()
    prompt.unmount()

    // 4. Debug companion -> Owner-only notice, 0 trace/memory/prompt fetches
    const dbg = render(html`<${KeeperDebugCompanion} keeperName="alice-personal" ownership=${otherPersonOwnership} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(dbg.getByTestId('keeper-debug-owner-only')).toBeTruthy()
    dbg.unmount()

    // 5. Work & Sandbox -> Admin sees sandbox totals and the terminal. Per-tool stats stay private.
    const work = render(html`<${KeeperWorkSandboxTab} keeperName="alice-personal" ownership=${otherPersonOwnership} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(work.getByTestId('keeper-work-owner-only')).toBeTruthy()
    expect(work.queryByRole('textbox', { name: '다음 턴에 전할 말 입력' })).toBeNull()
    await waitFor(() => {
      expect(urls.some((u) => isKeeperSandboxGqlUrl(u, 'alice-personal'))).toBe(true)
      expect(work.getByRole('region', { name: /이 Keeper의 도구 호출/ }).textContent).toContain('0건')
    })
    expect(paths.some((p) => p.includes('/memory-') || p.includes('/chat/') || p.includes('/prompt-') || p.includes('/tool-calls') || p.includes('/tool-stats') || p.includes('/operator-note'))).toBe(false)
    expect(urls.some((u) => isKeeperMemoryFactsGqlUrl(u) || isKeeperMemoryJournalGqlUrl(u) || isKeeperMemoryInternalsGqlUrl(u))).toBe(false)
    work.unmount()

    // 6. Header -> Admin CAN trigger Emergency Shutdown on Person Keeper, CANNOT Boot/Pause/Delete
    const hdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(hdr.getByTestId('keeper-ownership-badge').textContent).toContain('Person Keeper')
    expect(hdr.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(hdr.queryByRole('button', { name: '삭제' })).toBeNull()
    fireEvent.click(hdr.getByTestId('keeper-emergency-shutdown-btn'))
    await waitFor(() => {
      expect(paths).toContain('/api/v1/keepers/alice-personal/shutdown')
    })
    hdr.unmount()

    // 7. Non-owner Worker: CANNOT trigger Emergency Shutdown or read Sandbox telemetry on another user's Person Keeper
    authSession.value = makeSignedInSession({ accountId: 'acct-bob', role: 'worker' })
    const bobHdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(bobHdr.queryByTestId('keeper-emergency-shutdown-btn')).toBeNull()
    bobHdr.unmount()

    paths.length = 0
    urls.length = 0
    const bobWork = render(html`<${KeeperWorkSandboxTab} keeperName="alice-personal" ownership=${otherPersonOwnership} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(bobWork.getByTestId('keeper-sandbox-access-denied')).toBeTruthy()
    expect(bobWork.queryByTestId('keeper-sandbox-terminal')).toBeNull()
    expect(urls.some((u) => isKeeperSandboxGqlUrl(u) || u.includes('/infra/sandboxes'))).toBe(false)
    bobWork.unmount()

    // 8. Owner (Alice, Worker): CAN trigger Emergency Shutdown & recover cut journal on her own Person Keeper;
    //    non-owner Admin is denied journal recovery on Alice's Person Keeper; Voice STT stays Admin-only.
    authSession.value = makeSignedInSession({ accountId: 'acct-alice', role: 'worker' })
    const aliceHdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(aliceHdr.getByTestId('keeper-emergency-shutdown-btn')).toBeTruthy()
    aliceHdr.unmount()

    const aliceChat = render(html`<${KeeperChatTab} keeper=${otherPersonKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(aliceChat.queryByRole('button', { name: '마이크' })).toBeNull()
    expect(aliceChat.queryByRole('button', { name: '음성 파일 전사' })).toBeNull()
    aliceChat.unmount()

    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin' })
    const adminRecover = await recoverCutReplyFromJournal('alice-personal', 'op-1', { ownership: otherPersonOwnership })
    expect(adminRecover.ok).toBe(false)
    if (!adminRecover.ok) expect(adminRecover.error.code).toBe('owner_only')

    // 9. #55931 scope sync: external route navigation without ?scope=personal resets back to operator scope
    navigate('/keepers?scope=personal')
    const scopedView = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(scopedView.getByTestId('keepers-scope-personal').getAttribute('aria-pressed')).toBe('true')
    })
    act(() => { navigate('/keepers/code-reviewer-sister/chat') })
    await waitFor(() => {
      expect(scopedView.getByTestId('keepers-scope-operator').getAttribute('aria-pressed')).toBe('true')
    })
    scopedView.unmount()
  })

  it.each([true, false])('shows tool coverage gaps with only observed rows (rows=%s)', async withRows => {
    const gap = { stale_reason: 'trajectory append failed' }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({
        health: 'coverage_gap', stale_reason: gap.stale_reason, coverage_gaps: [gap],
        total_entries: Number(withRows), tools: withRows ? [{ name: 'retained-stat', call_count: 1 }] : [],
        projection_diagnostics: { cache_state: 'stale', stale_reason: 'cached observation' },
      })
      if (url.includes('/tool-calls')) return Response.json({
        health: 'coverage_gap', stale_reason: 'IO row was dropped', coverage_gaps: [{ stale_reason: 'IO row was dropped' }],
        count: Number(withRows), entries: withRows ? [{ ts: 1, tool: 'retained-call', outcome: 'succeeded' }] : [],
      })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stats = view.getByRole('region', { name: '도구 호출 통계' })
    const calls = view.getByRole('region', { name: '도구 호출 내역' })
    await waitFor(() => expect(stats.textContent).toContain(gap.stale_reason))
    expect(stats.textContent).toContain('cached observation')
    expect(calls.textContent).toContain('IO row was dropped')
    if (withRows) {
      expect(stats.textContent).toContain('retained-stat')
      expect(calls.textContent).toContain('retained-call')
    } else {
      expect(stats.textContent).not.toContain('0 calls')
      expect(stats.textContent).not.toContain('24시간 동안 부른 도구가 없습니다')
      expect(calls.textContent).not.toContain('Tool Calls (0)')
      expect(calls.textContent).not.toContain('도구 호출 기록 없음')
    }
  })

  it('distinguishes a retained empty stats projection from a fresh empty calls source', async () => {
    const empty = { health: 'empty', stale_reason: 'no_entries', coverage_gaps: [] }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({
        ...empty, total_entries: 0, tools: [], projection_diagnostics: { cache_state: 'stale', stale_reason: 'refresh interrupted' },
      })
      if (url.includes('/tool-calls')) return Response.json({ ...empty, count: 0, entries: [] })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByText('도구 호출 기록 없음')
    const stats = view.getByRole('region', { name: '도구 호출 통계' })
    expect(stats.textContent).toContain('refresh interrupted')
    expect(stats.textContent).not.toContain('0 calls')
    expect(stats.textContent).not.toContain('24시간 동안 부른 도구가 없습니다')
  })

  it('does not turn recovered tool coverage gaps into a current failure', async () => {
    const history = { health: 'ok', stale_reason: null, coverage_gaps: [{ stale_reason: 'recovered append error' }] }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({ ...history, total_entries: 1, tools: [{ name: 'rg', call_count: 1 }] })
      if (url.includes('/tool-calls')) return Response.json({ ...history, count: 1, entries: [{ ts: 1, tool: 'rg' }] })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByRole('heading', { name: '도구 호출 내역 (1)' })
    expect(view.getByRole('heading', { name: '도구 호출 통계 (24시간 · 1회)' })).toBeTruthy()
    expect(view.container.textContent).not.toContain('recovered append error')
  })

  it.each([false, true])('holds the retraction until recovery, reopen = %s', async (reopen) => {
    const keeper = 'journal-replay'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    let release!: () => void
    const delayed = new Promise<void>(resolve => { release = resolve })
    let revision = 4
    let writes = 0
    let reads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperMemoryJournalGqlUrl(url)) return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [] }, keeper))
      if (isKeeperMemoryFactsGqlUrl(url)) {
        reads += 1
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: true, revision, facts: revision < 5 ? [{ memory_id: 'fact-A', claim: 'Before recovery' }] : [] },
          source_bound: { present: false },
        }, keeper))
      }
      if (url.endsWith('/memory/retractions')) {
        writes += 1
        await delayed
        const body = JSON.parse(String(init?.body))
        return json({
          ok: false, code: 'memory_unwritable', keeper, plan_id: body.plan_id, stopped_at_memory_id: 'fact-A',
          retractions: [], unwritable: 'snapshot_pending', revision: 5, commit_seq: 9,
          effect_disposition: 'proven_post_effect', what_committed: 'diagnostic only',
        }, 503)
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({ compaction: absentCompaction, canonical_turns: { present: false },
          memory_digest: { present: false }, librarian_molt: {} }, keeper))
      }
      return json({})
    }))
    const open = () => render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    let view = open()
    fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
    fireEvent.click(await view.findByRole('button', { name: '철회 선택' }))
    const submit = () => view.getByRole('button', { name: 'Fact 철회' }) as HTMLButtonElement
    fireEvent.click(submit())
    await waitFor(() => expect(writes).toBe(1))
    if (reopen) {
      view.unmount()
      view = open()
      fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
      expect((await view.findByRole('button', { name: '철회 선택' }) as HTMLButtonElement).disabled).toBe(true)
      const tools = view.getByTestId('memory-tools-disclosure') as HTMLDetailsElement
      tools.open = true
      fireEvent(tools, new Event('toggle'))
    }
    release()
    const verify = await view.findByRole('button', { name: VERIFY_MEMORY_RECOVERY_LABEL }) as HTMLButtonElement
    expect(submit().disabled).toBe(true)
    expect(view.queryByText('Before recovery')).toBeNull()
    fireEvent.click(verify)
    await waitFor(() => expect(reads).toBe(reopen ? 3 : 2))
    await waitFor(() => expect(verify.disabled).toBe(false))
    expect(submit().disabled).toBe(true)
    revision = 5
    fireEvent.click(verify)
    await waitFor(() => expect(submit().disabled).toBe(false))
    expect((view.getByLabelText('철회할 memory_id') as HTMLInputElement).value).toBe('')
    expect(writes).toBe(1)
  })

  it('keeps Keeper facts visible when Journal fails and reports an already absent fact as such', async () => {
    const keeper = 'code-reviewer-sister'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    let resolveJournal!: (response: Response) => void
    let resolveRetraction!: (response: Response) => void
    const firstJournal = new Promise<Response>(resolve => { resolveJournal = resolve })
    const retraction = new Promise<Response>(resolve => { resolveRetraction = resolve })
    let journalReads = 0
    let factReads = 0
    const retractions: { plan_id: string; retractions: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperMemoryJournalGqlUrl(url)) {
        if (++journalReads === 1) return firstJournal
        return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [] }, keeper))
      }
      if (isKeeperMemoryFactsGqlUrl(url)) {
        ++factReads
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: true, revision: 5, facts: [{ memory_id: 'fact-A', claim: 'Keeper fact body' }] },
          source_bound: { present: false },
        }, keeper))
      }
      if (url.endsWith('/memory/retractions')) {
        retractions.push(JSON.parse(String(init?.body)))
        return retraction
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({ compaction: absentCompaction, canonical_turns: { present: false },
          memory_digest: { present: false }, librarian_molt: {} }, keeper))
      }
      return json({})
    }))
    const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
    const facts = within(await view.findByRole('region', { name: ORDINARY_MEMORY_LABEL }))
    await facts.findByText('Keeper fact body')
    expect(view.getByRole('heading', { name: '기억 저널 (—)' })).toBeTruthy()
    expect(view.queryByText('메모리 저널 기록 없음')).toBeNull()
    await act(async () => { resolveJournal(json({ error: 'Journal unavailable' }, 503)) })
    expect((await view.findByRole('alert')).textContent).toContain('Journal unavailable')
    expect(facts.getByText('Keeper fact body')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '메모리 저널 다시 불러오기' }))
    await view.findByRole('heading', { name: '기억 저널 (0)' })
    expect(factReads).toBe(1)

    fireEvent.click(view.getByRole('button', { name: '철회 선택' }))
    fireEvent.click(view.getByRole('button', { name: 'Fact 철회' }))
    expect((view.getByRole('button', { name: '철회 요청 중…' }) as HTMLButtonElement).disabled).toBe(true)
    expect(retractions[0]?.retractions).toEqual([{ memory_id: 'fact-A', reason: 'operator_cleanup' }])
    await act(async () => {
      resolveRetraction(json({
        ok: true, keeper, plan_id: retractions[0]?.plan_id,
        retractions: [{ memory_id: 'fact-A', outcome: 'not_current' }],
      }))
    })
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'info' && t.message === '현재 메모리에 없는 항목 · fact-A')).toBe(true),
    )
    expect(shellToasts.value.some((t) => t.message === '철회 완료 · fact-A')).toBe(false)
  })

  it('auto-scrolls Chat on load/send, shows jump-to-bottom pill when scrolled up, preserves anchor on prepend, updates user badge to Delivered, and guards /btw IME Enter', async () => {
    const streamCalls: Record<string, unknown>[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) {
        if (url.includes('cursor=cur-older')) {
          return json({
            messages: [
              { id: 'old-1', role: 'user', content: 'Earlier question', ts: 1_700_000_001 },
              { id: 'old-2', role: 'assistant', content: 'Earlier answer', ts: 1_700_000_002 },
            ],
            has_more: false,
            next_cursor: null,
          })
        }
        return json({
          messages: [
            { id: 'm-1', role: 'user', content: 'First msg', ts: 1_700_000_010 },
            { id: 'm-2', role: 'assistant', content: 'Latest msg', ts: 1_700_000_020 },
          ],
          has_more: true,
          next_cursor: 'cur-older',
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamCalls.push(parsed)
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Fresh reply' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    const logEl = chat.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    Object.defineProperty(logEl, 'scrollHeight', {
      configurable: true,
      get: () => logEl.querySelectorAll('article.kp-msg').length * 400,
    })
    Object.defineProperty(logEl, 'clientHeight', { configurable: true, get: () => 400 })

    // 1. Initial history load (2 msgs -> 800px) scrolls to bottom
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Latest msg')
      expect(logEl.scrollTop).toBe(800)
    })

    // 2. User scrolls up -> jump-to-bottom button appears
    logEl.scrollTop = 100
    fireEvent.scroll(logEl)
    await waitFor(() => {
      expect(chat.container.querySelector('[data-testid="chat-scroll-bottom"]')).not.toBeNull()
    })

    // 3. Loading earlier messages (2 -> 4 msgs, +800px growth) preserves viewport anchor (100 -> 900)
    fireEvent.click(chat.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Earlier question')
      expect(logEl.scrollTop).toBe(900)
    })

    // 4. Sending a new message (4 -> 6 msgs -> 2400px) forces scroll to bottom & transitions user bubble to Delivered
    const composer = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'New question' } })
    fireEvent.keyDown(composer, { key: 'Enter' })
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Fresh reply')
      expect(logEl.scrollTop).toBe(2400)
    })
    const userBubbles = chat.container.querySelectorAll('article.kp-msg[data-role="user"]')
    const sentBubble = userBubbles[userBubbles.length - 1]
    expect(sentBubble?.getAttribute('data-delivery-state')).toBe('Delivered')
    expect(sentBubble?.textContent).not.toContain('Delivered')
    expect(sentBubble?.textContent).not.toContain('전송 중')

    // 5. /btw input ignores Korean IME composing Enter and submits on committed Enter
    fireEvent.click(chat.getByRole('button', { name: '/btw 사이드 질의' }))
    const btwInput = chat.getByPlaceholderText('임시 사이드 질문을 입력하세요…') as HTMLInputElement
    fireEvent.input(btwInput, { target: { value: '한글 질문' } })
    fireEvent.keyDown(btwInput, { key: 'Enter', isComposing: true })
    expect(streamCalls).toHaveLength(1)

    fireEvent.keyDown(btwInput, { key: 'Enter', isComposing: false })
    await waitFor(() => expect(streamCalls).toHaveLength(2))
    expect(streamCalls[1]!.turn_instructions).toContain('/btw')
  })

  it('says in the header which turn is open and what it is doing, in the words the Chat tab uses', () => {
    const header = (active_turn: KeeperRosterItem['active_turn']) => {
      const view = render(
        html`<${KeeperHeader} keeper=${makeRosterKeeper({ active_turn })} activeTab="memory" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = view.container.querySelector('[data-turn-pill]')
      const seen = pill
        ? { says: pill.textContent?.trim(), tone: pill.getAttribute('data-tone'), title: pill.getAttribute('title') }
        : null
      view.unmount()
      return seen
    }
    const turn = (lane: string, preview: Partial<NonNullable<NonNullable<KeeperRosterItem['active_turn']>['preview']>> | null) => ({
      lane, started_at_unix: 10,
      preview: preview && {
        status_text: 'rt-1 · said by the server', activity: 'tool' as TurnActivity, preparation: null, work_context: null, open_activities: null,
        text_tail: 'the tail of the reply',
        last_tool: 'Grep', last_failure: null, runtime_id: null, updated_at_unix: 20, revision: 1, ...preview,
      },
    })
    const tool = (name: string, stage: 'executing' | 'requested') => ({
      kind: 'tool' as const, tool_use_id: null, name, stage, started_at_unix: 11, since_unix: 12, cohort: null, reach: null,
    })

    expect(header(null)).toBeNull()
    // The open work, with the server's sentence behind it and none of the reply's text.
    expect(header(turn('autonomous', { open_activities: [tool('Read', 'requested'), tool('Execute', 'executing')] }))).toEqual({
      says: '● 자율 턴 · Execute 외 1건 · 도구 실행 중', tone: 'brass', title: 'rt-1 · said by the server',
    })
    // A server that sends no list: the activity's word, and no guess from the last tool.
    expect(header(turn('chat_operation', {}))?.says).toBe('● 대화 턴 · 도구 실행 중')
    expect(header(turn('schedule', { activity: 'preparing' }))?.says).toBe('● 예약 턴 · 준비 중')
    // The pill is the color of an open turn whatever the turn is doing: the words say the rest.
    expect(header(turn('autonomous', { activity: 'failed', open_activities: [] }))).toMatchObject({ says: '● 자율 턴 · 시도 실패', tone: 'brass' })
    expect(header(turn('autonomous', {
      activity: 'preparing', open_activities: [], preparation: { state: 'active', phase: 'workspace_memory', started_at_unix: 15 },
    }))).toMatchObject({ says: '● 자율 턴 · 준비 중 · 공유 기억', tone: 'brass' })
    expect(header(turn('autonomous', {
      activity: 'preparing', open_activities: [], preparation: { state: 'cancelled', phase: 'context', started_at_unix: 15 },
    }))).toMatchObject({ says: '● 자율 턴 · 컨텍스트 준비 취소', tone: 'brass' })
    // A turn with no preview yet says only that it is open.
    expect(header(turn('autonomous', null))).toEqual({ says: '● 자율 턴', tone: 'brass', title: null })
  })

  it('uses an observed turn in place of idle health while keeping pause and fault visible', () => {
    const activeTurn = { lane: 'chat_operation', started_at_unix: 10, preview: null }
    const header = (active_turn: KeeperRosterItem['active_turn'], options: Partial<KeeperRosterItem> = {}) =>
      html`<${KeeperHeader}
        keeper=${makeRosterKeeper({ health: 'idle', active_turn, ...options })}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`
    const view = render(header(null))
    expect(view.getByText('첫 턴 전', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn))
    expect(view.queryByText('첫 턴 전', { exact: true })).toBeNull()
    expect(view.getByText('● 대화 턴', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn, { paused: true }))
    expect(view.getByText('일시정지', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn, {
      attention: { state: 'blocked', summary: 'Provider configuration is missing' },
      runtime_blocker_summary: 'Provider configuration is missing',
    }))
    expect(view.getByText('⚠ 막힘', { exact: true })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    expect(view.getByRole('region', { name: 'Keeper 런타임 진단' }).textContent)
      .toContain('Provider configuration is missing')
    fireEvent.click(view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))

    view.rerender(header(null))
    expect(view.getByText('첫 턴 전', { exact: true })).toBeTruthy()
  })

  it('colors the Ctx pill of the header and the ring of the Chat tab by how full the context is, and leaves them plain with no reading', () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ operations: [], messages: [], rows: [], keepers: [] })))
    const seen = (context_ratio: number | null) => {
      const keeper = makeRosterKeeper({ context_ratio, estimated_context_ratio: null, context_provenance: null })
      const header = render(
        html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = header.container.querySelector('[data-ctx="true"]')?.getAttribute('data-tone') ?? null
      header.unmount()
      const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const ring = chat.container.querySelector('.kp-ring-fill')?.getAttribute('data-tone') ?? null
      chat.unmount()
      return { pill, ring }
    }
    expect(seen(0.64)).toEqual({ pill: 'ok', ring: 'ok' })
    expect(seen(0.65)).toEqual({ pill: 'warn', ring: 'warn' })
    expect(seen(0.85)).toEqual({ pill: 'bad', ring: 'bad' })
    // The pill takes no color; the ring draws its empty track.
    expect(seen(null)).toEqual({ pill: null, ring: 'absent' })
  })

  it('offers to start a Keeper only when it is off', () => {
    const runningKeeper = makeRosterKeeper({ keepalive_running: true, status: 'running', phase: 'running', paused: false })
    const r1 = render(
      html`<${KeeperHeader} keeper=${runningKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r1.queryByRole('button', { name: '켜기' })).toBeNull()
    expect(r1.queryByRole('button', { name: '일시정지' })).not.toBeNull()
    // Idle booted keeper tucks Interrupt Turn and Delete into the ⋯ overflow menu
    expect(r1.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    fireEvent.click(r1.getByTestId('keeper-actions-menu'))
    expect(r1.getByTestId('keeper-actions-popover').textContent).toContain('현재 턴 중단')
    expect(r1.getByTestId('keeper-actions-popover').textContent).toContain('삭제')
    r1.unmount()

    // Active turn keeps Interrupt Turn inline for immediate emergency stop
    const activeTurnKeeper = makeRosterKeeper({
      keepalive_running: true,
      status: 'running',
      phase: 'running',
      paused: false,
      active_turn: { lane: 'chat_operation', started_at_unix: 1_700_000_000 },
    })
    const rActive = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(rActive.queryByRole('button', { name: '현재 턴 중단' })).not.toBeNull()
    rActive.unmount()

    const pausedKeeper = makeRosterKeeper({ keepalive_running: false, status: 'paused', phase: 'paused', paused: true })
    const r2 = render(
      html`<${KeeperHeader} keeper=${pausedKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r2.queryByRole('button', { name: '켜기' })).toBeNull()
    expect(r2.queryByRole('button', { name: '재개' })).not.toBeNull()
    expect(r2.queryByRole('button', { name: '일시정지' })).toBeNull()
    r2.unmount()

    const unbootedKeeper = makeRosterKeeper({ keepalive_running: false, status: 'unbooted', phase: 'offline', paused: false })
    const r3 = render(
      html`<${KeeperHeader} keeper=${unbootedKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r3.queryByRole('button', { name: '켜기' })).not.toBeNull()
    expect(r3.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(r3.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    fireEvent.click(r3.getByTestId('keeper-actions-menu'))
    expect(r3.getByTestId('keeper-actions-popover').textContent).not.toContain('현재 턴 중단')
    expect(r3.getByTestId('keeper-actions-popover').textContent).toContain('삭제')
    r3.unmount()
  })

  it.each([
    { phase: 'crashed', paused: false, action: 'start' },
    { phase: 'stopped', paused: false, action: 'start' },
    { phase: 'paused', paused: true, action: 'resume' },
    { phase: 'draining', paused: false, action: 'pause' },
    { phase: 'restarting', paused: false, action: 'pause' },
    { phase: 'draining', paused: true, action: null },
    { phase: 'restarting', paused: true, action: null },
  ] as const)('dispatches only the allowed lane action for $phase with paused=$paused', async ({ phase, paused, action }) => {
    // Health and status do not distinguish a stopped Keeper from one still draining.
    const keeper = makeRosterKeeper({ phase, paused, keepalive_running: false, status: 'offline', health: 'offline' })
    const writes: { path: string; body: unknown }[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      if (graphqlOperation(String(input), init) === 'KeeperToolApprovalModesQuery') {
        return Response.json({
          data: { keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } },
        })
      }
      if (init?.method === 'POST') {
        writes.push({ path: String(input), body: JSON.parse(String(init.body)) })
      }
      return Response.json({})
    })
    const refreshed = vi.fn()
    const view = render(
      html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${refreshed} onDeleted=${vi.fn()} />`,
    )
    // Even when no action is offered, let the header's mount read finish.
    await waitFor(() => expect(toolApprovalModeOf(keeper.name)).toBe('auto'))
    expect(writes).toEqual([])
    expect(refreshed).not.toHaveBeenCalled()
    const actions = ['start', 'resume', 'pause'] as const
    const offered = actions.filter(kind => view.queryByRole('button', { name: resolveCopy(KEEPER_ACTION[kind]) }) !== null)
    expect(offered).toEqual(action === null ? [] : [action])
    if (action === null) return
    fireEvent.click(view.getByRole('button', { name: resolveCopy(KEEPER_ACTION[action]) }))
    await waitFor(() => expect(refreshed).toHaveBeenCalledTimes(1))
    const path = `/api/v1/keepers/${encodeURIComponent(keeper.name)}`
    if (action === 'start') expect(writes).toEqual([{ path: `${path}/boot`, body: {} }])
    else {
      const body = action === 'resume' ? { action, operator_operation_id: expect.any(String) } : { action }
      expect(writes).toEqual([{ path: `${path}/directive`, body }])
    }
  })

  it('says so when the server took a stop and stopped nothing', async () => {
    const answers = [
      { signalled: false, reason: 'no_in_flight_turn' },
      { signalled: false, reason: 'cancel_failed', detail: '멈춤 신호를 보내지 못했습니다' },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
      Response.json(String(input).includes('/turn/interrupt') ? answers.shift() : {})))
    const r = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper({ active_turn: { lane: 'chat_operation', started_at_unix: 10, preview: null } })} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    const stop = r.getByRole('button', { name: '현재 턴 중단' })
    fireEvent.click(stop)
    await waitFor(() => expect(r.getByRole('alert').textContent).toContain('지금 도는 턴이 없습니다'))
    fireEvent.click(stop)
    await waitFor(() => expect(r.getByRole('alert').textContent).toContain('멈춤 신호를 보내지 못했습니다'))
    expect(shellToasts.value.some((toast) => toast.message.includes('서버가 받았습니다'))).toBe(false)
    r.unmount()
  })

  it('shows green only for a Keeper known to be well', () => {
    const chip = (overrides: Partial<KeeperRosterItem>) => {
      const r = render(
        html`<${KeeperHeader} keeper=${makeRosterKeeper(overrides)} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = r.container.querySelector('.kp-pill-row .kp-pill')!
      const read = [pill.textContent?.trim(), pill.getAttribute('data-tone')]
      r.unmount()
      return read
    }
    expect(chip({ health: 'healthy' })).toEqual(['정상', 'ok'])
    expect(chip({ health: 'offline' })).toEqual(['오프라인', 'default'])
    expect(chip({ health: 'unknown' })).toEqual(['알 수 없음', 'default'])
    expect(chip({ health: 'unknown', declaration: { requirements: ['runtime_check_required'] } })).toEqual(['시작 안 함', 'default'])
  })

  it('says how the Keeper works in its status and leaves the change to its settings', async () => {
    const keeper = makeRosterKeeper({ activation_mode: 'on_demand' })
    const r = render(
      html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r.getByRole('group', { name: 'Keeper 켜고 끄기' }).querySelector('select')).toBeNull()
    fireEvent.click(r.getByRole('button', { name: /상태/ }))
    const row = await r.findByTestId('keeper-activation-mode')
    expect(row.textContent).toContain('부르면 답하기')
    expect(row.querySelector('a')?.getAttribute('href')).toBe(`#/keepers/${keeper.name}/config`)
    r.unmount()

    // The roster row of a Keeper that never started does not carry the mode, so nothing is said.
    const unread = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper({ activation_mode: null })} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    fireEvent.click(unread.getByRole('button', { name: /상태/ }))
    await unread.findByTestId('keeper-status-says')
    expect(unread.queryByTestId('keeper-activation-mode')).toBeNull()
    unread.unmount()
  })

  it('reads a Keeper declared but never started apart from a runtime row and refuses a requirement it does not know', () => {
    const items = keeperRosterRows([
      { name: 'alpha', status: 'running', phase: 'running', health: 'healthy' },
      {
        name: 'imp', runtime_class: 'keeper', status: 'unbooted', phase: 'offline', registered: false,
        keepalive_running: false, declaration_only: true, group: 'ops',
        preparation_requirements: ['runtime_check_required', 'sandbox_check_required'],
      },
    ])
    expect(items.map((item) => [item.name, item.declaration])).toEqual([
      ['alpha', null],
      ['imp', { requirements: ['runtime_check_required', 'sandbox_check_required'] }],
    ])
    expect(items[1]?.group).toBe('ops')
    expect(() => keeperRosterRows([{ name: 'imp', declaration_only: true, preparation_requirements: ['pray'] }])).toThrow('PRAY')
  })

  it('reads configured Keeper groups and unassigned rows without inventing a group name', () => {
    const items = keeperRosterRows([
      { name: 'named-general', group: 'General' },
      { name: 'named-ungrouped', group: 'ungrouped' },
      { name: 'unassigned', group: null },
    ])
    expect(items.map((item) => item.group)).toEqual(['General', 'ungrouped', null])
  })

  it('decodes live numeric release_at, terminal candidate failures, waiting_heads, and KeeperHeader diagnostic banner', () => {
    const items = keeperRosterRows([
      {
        name: 'e-masc-the-leader',
        ownership: { kind: 'operator' },
        status: 'active',
        phase: 'running',
        health: 'failing',
        paused: false,
        keepalive_running: true,
        activation_mode: 'autonomous',
        runtime_id: 'ollama-deepseek-then-glm',
        context_ratio: null,
        context_provenance: 'estimated',
        estimated_context_ratio: 0.61,
        context_metrics_unavailable_reason: 'usage_scope_unavailable',
        attention: { state: 'retrying' },
        runtime_blocker_summary: 'Connection reset on glm-5.3-flash',
        runtime_blocker_signature: 'net:eof',
        runtime_path_rest: {
          status: 'resting',
          runtime_id: 'glm-coding.glm-5.3-flash',
          release_at: 1_764_036_000,
          release_basis: 'rate_limit',
        },
        operator_disposition: 'retry_later',
        operator_disposition_reason: 'transient_runtime_retry',
        failing_since: 1_700_000_000,
        next_action: 'probe',
        last_failure: { cause: 'provider', at_unix: 1_700_000_050 },
        runtime_lane_observation: {
          evidence: {
            failures: [
              {
                runtime_id: 'ollama_cloud.deepseek',
                summary: 'session limit reached',
                api_candidate_fault: { kind: 'binding', fact: 'rate_limit' },
              },
            ],
            terminal: {
              kind: 'candidate',
              runtime_id: 'glm-coding.glm-5.3-flash',
              attempt: 2,
              summary: 'connection reset by peer',
            },
          },
        },
        recent_turns: {
          known_since: 1_700_000_000,
          slots: [{ starts_at: 1_700_001_000, ok: 2, rested: 1, failed: 4, scheduled: 3, reacted: 2, chat: 1, own: 1, unknown: 0 }],
        },
      },
      {
        name: 'paused-resting-keeper',
        status: 'paused',
        phase: 'paused',
        health: 'healthy',
        attention: { state: 'clear' },
        paused: true,
        keepalive_running: false,
        activation_mode: 'autonomous',
        runtime_id: 'glm-coding.glm-5.3-flash',
        runtime_path_rest: {
          status: 'resting',
          runtime_id: 'glm-coding.glm-5.3-flash',
          release_at: 1_764_036_000,
          release_basis: 'rate_limit',
        },
      },
    ])

    expect(items).toHaveLength(2)
    const k = items[0]!
    const pausedK = items[1]!
    expect(isKeeperPathResting(k)).toBe(true)
    expect(isKeeperPathResting(pausedK)).toBe(false)
    expect(k.runtime_path_rest?.release_at).toContain('2025-11-25')
    expect(k.turns_24h_breakdown).toEqual({ ok: 2, rested: 1, failed: 4, causes: { scheduled: 3, reacted: 2, chat: 1, own: 1, unknown: 0 } })
    expect(k.runtime_lane_failures).toHaveLength(2)
    expect(formatContextDetail(k).label).toBe('~61%')

    const hdr = render(
      html`<${KeeperHeader}
        keeper=${k}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    fireEvent.click(hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    expect(hdr.container.textContent).toContain('Connection reset on glm-5.3-flash')
    expect(hdr.container.textContent).toContain('ollama_cloud.deepseek')
    expect(hdr.container.textContent).toContain('connection reset by peer')
    expect(hdr.container.textContent).toContain('retry_later')
    expect(hdr.container.textContent).toContain('성공 2 · 휴식 1 · 실패 4')
    expect(hdr.container.textContent).toContain('~61%')
    hdr.unmount()
  })

  it('attributes non-operator chat speakers honestly, renders YOLO pill + restore_error, decodes array journal changes, suppresses healthy pass disposition, and surfaces Memory OS faults', async () => {
    const journalEntries = Array.from({ length: 15 }, (_, i) => ({
      structural_id: `j-${i}`,
      ok: true,
      revision: i + 1,
      source: { kind: 'librarian' },
      change: {
        added: [{ memory_id: `sha256:${'a'.repeat(64)}`, category: 'lesson' }, { memory_id: `sha256:${'b'.repeat(64)}`, category: 'lesson' }],
        removed: [{ memory_id: `sha256:${'c'.repeat(64)}`, category: 'lesson' }],
        retained: i,
        invalidated: [{ missing_premise_ids: [`sha256:${'d'.repeat(64)}`] }],
      },
    }))
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'KeeperToolApprovalModesQuery') {
        return json({
          data: {
            keeperToolApprovalModes: {
              defaultMode: 'AUTO',
              overrides: [{ keeper: 'code-reviewer-sister', mode: 'YOLO' }],
              restoreError: 'corrupt tool-approval-modes.json line 2',
            },
          },
        })
      }
      if (url.includes('/chat/history/page')) {
        return json({
          has_more: false,
          next_cursor: null,
          messages: [
            { id: 'm-1', role: 'user', content: 'DM from peer', ts: 100, speaker_authority: 'keeper', speaker_name: 'sangsu', surface: { kind: 'agent' } },
            { id: 'm-2', role: 'user', content: 'Slack ping', ts: 101, speaker_authority: 'external', speaker_name: 'alice', surface: { kind: 'slack', channel_name: 'ops' } },
          ],
        })
      }
      if (url.includes('/chat/operations')) return json({ operations: [] })
      if (isKeeperMemoryFactsGqlUrl(url)) {
        return json(keeperMemoryFactsFromLegacy({
          ordinary: { present: false },
          source_bound: { present: false },
          events_unreadable_lines: 3,
          events_read_error: 'permission denied on events.jsonl',
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryInternalsGqlUrl(url)) {
        return json(keeperMemoryInternalsFromLegacy({
          compaction: { ...absentCompaction, read_error: 'compaction crc mismatch' },
          canonical_turns: { present: false, turn_count: 0, latest_turn_id: null, compaction_watermark_seq: null, compaction_watermark_epoch: null, history_resets_count: 0, read_error: 'canonical log truncated' },
          memory_digest: { present: true, revision: 4, digest_sha256: 'abc', bytes: 120, fact_count: 2, derived_count: 1 },
          librarian_molt: { writer_kind: 'in_process', writer_state: 'stopped', pending_molt: { kind: 'compaction' }, available_acts: ['resume'] },
        }, 'code-reviewer-sister'))
      }
      if (isKeeperMemoryJournalGqlUrl(url)) {
        return json(keeperMemoryJournalFromLegacy({
          returned: 15,
          undecodable_lines: 0,
          entries: journalEntries,
          activity: { events: [], notes: [] },
        }, 'code-reviewer-sister'))
      }
      return json({})
    })
    vi.stubGlobal('fetch', mockFetch)

    const hdr = render(
      html`<${KeeperHeader}
        keeper=${makeRosterKeeper()}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    fireEvent.click(hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    await waitFor(() => {
      const status = hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
      expect(status.textContent).toContain('⚠ 묻지 않음')
      expect(status.title).toContain(APPROVAL_WORDS.yolo)
      expect(status.title).toContain('승인 모드 복구 오류')
      expect(hdr.container.textContent).toContain('corrupt tool-approval-modes.json line 2')
    })
    hdr.unmount()

    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Keeper · sangsu')
      expect(chat.container.textContent).toContain('alice (외부)')
      expect(chat.container.textContent).toContain('Slack · #ops')
      expect(chat.container.textContent).toContain('agent')
      expect(chat.container.textContent).not.toContain('Operator')
    })
    chat.unmount()

    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(mem.getByRole('button', { name: '자세히 보기' }))
    await waitFor(() => {
      expect(mem.container.textContent).toContain('permission denied on events.jsonl')
      expect(mem.container.textContent).toContain('compaction crc mismatch')
      expect(mem.container.textContent).toContain('canonical log truncated')
      expect(mem.container.textContent).toContain('in_process · stopped')
      expect(mem.container.textContent).toContain('대기 molt: kind=compaction')
      expect(mem.container.textContent).toContain('상위 12건 표시 (전체 15건)')
      expect(mem.container.textContent).toContain('+2 / -1')
      expect(mem.container.textContent).toContain('invalidated 1')
    })
    mem.unmount()

    // A healthy pass disposition asks nothing of a person, and its codes stay in the closed debug fold.
    const healthyKeeper = {
      ...makeRosterKeeper(),
      name: 'healthy-keeper',
      phase: 'running',
      operator_disposition: 'pass',
      operator_disposition_reason: 'healthy',
    }
    const cleanFetch = vi.fn(async () =>
      new Response(JSON.stringify({ default: 'auto', overrides: [], restore_error: null }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', cleanFetch)
    resourceCache.clearAll()
    const cleanHdr = render(
      html`<${KeeperHeader}
        keeper=${healthyKeeper}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    const cleanTrigger = cleanHdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
    expect(cleanTrigger.textContent).toBe('상태 ▾')
    fireEvent.click(cleanTrigger)
    expect(cleanHdr.getByTestId('keeper-status-says').textContent).toBe('켜져 있고 다음 일을 기다립니다.')
    expect(cleanHdr.queryByTestId('keeper-status-next')).toBeNull()
    const fold = cleanHdr.getByRole('region', { name: 'Keeper 런타임 진단' }).closest('details')
    expect(fold?.open).toBe(false)
    expect(fold?.textContent).toContain('disposition=pass')
    cleanHdr.unmount()
  })

  it('allows queueing follow-up messages mid-stream, bare /btw, and run-next on queued items', async () => {
    const streamCalls: Record<string, unknown>[] = []
    const runNextCalls: Record<string, unknown>[] = []
    let releaseFirstStream: () => void = () => {}
    let firstAborted = false
    const encoder = new TextEncoder()

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return new Response(JSON.stringify({ messages: [], has_more: false, next_cursor: null }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/chat/operations')) {
        const body = url.includes('after_sequence=')
          ? queuedOperations([])
          : queuedOperations([1], () => 'Queued task')
        return new Response(JSON.stringify(body), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/turn/run-next')) {
        runNextCalls.push(JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>)
        return new Response(JSON.stringify({ ok: true }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamCalls.push(parsed)
        if (streamCalls.length === 1) {
          init?.signal?.addEventListener('abort', () => { firstAborted = true })
          const body = new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(encoder.encode(
                `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'First partial' })}\n\n`,
              ))
              releaseFirstStream = () => {
                controller.enqueue(encoder.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                controller.close()
              }
            },
          })
          return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
        }
        const acceptSse = `data: ${JSON.stringify(
          runStarted({ operationId: String(parsed.request_id), state: 'Queued', queuedCount: 2 }),
        )}\n\n`
        return new Response(acceptSse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', mockFetch)

    const { container, getByLabelText, getByRole, findByRole, findByTestId } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    // 1. Expand default-collapsed queue strip, then run-next triggers POST /api/v1/keepers/turn/run-next
    fireEvent.click(await findByTestId('chat-queue-toggle'))
    const runNextBtn = await findByRole('button', { name: '지금 실행' })
    fireEvent.click(runNextBtn)
    await waitFor(() => expect(runNextCalls.length).toBe(1))
    expect(runNextCalls[0]).toEqual({ name: 'code-reviewer-sister', request_id: 'queued-1' })

    // 2. Start streaming first turn
    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'First turn' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(container.textContent).toContain('First partial'))

    // 3. Queue a second message while first turn is STILL streaming (must NOT abort first stream)
    fireEvent.input(input, { target: { value: 'Follow-up queued mid-stream' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(streamCalls.length).toBe(2))
    await waitFor(() => expect(getByRole('button', { name: '보내기 ↵' }).hasAttribute('disabled')).toBe(false))
    expect(streamCalls[1]!.message).toBe('Follow-up queued mid-stream')
    expect(firstAborted).toBe(false)

    // 4. Bare `/btw` opens the side-query box instead of sending `/btw` to Keeper
    fireEvent.input(input, { target: { value: '/btw' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(container.textContent).toContain('/btw Ephemeral Side-Query'))
    expect(streamCalls.length).toBe(2)

    releaseFirstStream()
    await waitFor(() => expect(getActiveViewStreamKey()).toBeNull())
  })

  it('honors ?section=sandbox on KeeperConfigTab initial load without snapping back after reload or CAS save', async () => {
    navigate('/keepers/code-reviewer-sister/config?section=sandbox')
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let schemaCalls = 0
    let readable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        if (!readable) return new Response('{}', { status: 503 })
        schemaCalls += 1
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:code-reviewer-sister',
            keeper: 'code-reviewer-sister',
            file_exists: true,
            file_sha256: `sha-${schemaCalls}`,
            categories: [
              {
                id: 'autonomy',
                title: 'Autonomy',
                field_count: 1,
                fields: [{
                  table: 'keeper',
                  key: 'activation_mode',
                  full_key: 'keeper.activation_mode',
                  type: 'enum',
                  current_value: schemaCalls >= 3 ? 'autonomous' : 'manual',
                  default_value: 'manual',
                  provenance: 'keeper',
                  value_state: 'written_unshipped',
                  reload_scope: 'next_turn',
                  secret: false,
                  writable: true,
                  description: 'Activation mode',
                  enum_values: ['manual', 'autonomous'],
                }],
              },
              {
                id: 'sandbox_infra',
                title: 'Sandbox, microVM & SSH',
                field_count: 1,
                fields: [{
                  table: 'keeper',
                  key: 'sandbox_backend',
                  full_key: 'keeper.sandbox_backend',
                  type: 'enum',
                  current_value: 'remote_ssh',
                  default_value: 'apple_container',
                  provenance: 'keeper',
                  value_state: 'written_unshipped',
                  reload_scope: 'restart_required',
                  secret: false,
                  writable: true,
                  description: 'Sandbox backend',
                  enum_values: ['apple_container', 'remote_ssh'],
                }],
              },
            ],
          },
        })
      }
      if (url.includes('/api/v1/config/patch') && init?.method === 'POST') {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 2,
          data: {
            applied: true,
            dry_run: false,
            target: 'keeper:code-reviewer-sister',
            changed: true,
            before_sha256: 'sha-2',
            new_sha256: 'sha-3',
            snapshot_id: 'snap-1',
            reload_scope: 'next_turn',
            unified_diff: '-activation_mode = "manual"\n+activation_mode = "autonomous"',
            validation_warnings: [],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({ providers: [] })
      }
      return json({})
    }))

    try {
      const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
      // The address asks for the sandbox, so that group takes the focus.
      const sandboxGroup = () => cfg.getByLabelText('keeper.sandbox_backend').closest('[data-group]')
      await waitFor(() => expect(document.activeElement).toBe(sandboxGroup()))

      // A reload or a save must not pull the person back to it.
      const refresh = cfg.getByRole('button', { name: '설정 새로고침' })
      refresh.focus()
      fireEvent.click(refresh)
      await waitFor(() => expect(cfg.container.querySelector('[data-revision]')?.getAttribute('data-revision')).toBe('sha-2'))
      expect(schemaCalls).toBe(2)
      expect(document.activeElement).not.toBe(sandboxGroup())

      const select = cfg.getByLabelText('언제 일하나') as HTMLSelectElement
      select.value = 'autonomous'
      fireEvent(select, new Event('change', { bubbles: true }))
      await waitFor(() => {
        expect((cfg.getByRole('button', { name: '저장' }) as HTMLButtonElement).disabled).toBe(false)
      })
      fireEvent.click(cfg.getByRole('button', { name: '저장' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-revision]')?.getAttribute('data-revision')).toBe('sha-3'))
      expect(schemaCalls).toBe(3)
      expect(document.activeElement).not.toBe(sandboxGroup())

      // The settings leave the page when they cannot be read after a save. Read again, they still do not pull.
      readable = false
      fireEvent.change(cfg.getByLabelText('언제 일하나'), { target: { value: 'manual' } })
      await waitFor(() => expect((cfg.getByRole('button', { name: '저장' }) as HTMLButtonElement).disabled).toBe(false))
      fireEvent.click(cfg.getByRole('button', { name: '저장' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-group]')).toBeNull())
      readable = true
      // It has this name again once the failed read is over.
      fireEvent.click(await cfg.findByRole('button', { name: '설정 새로고침' }))
      await waitFor(() => expect(cfg.container.querySelector('[data-group]')).not.toBeNull())
      expect(document.activeElement).not.toBe(sandboxGroup())

      act(() => { navigate('/keepers/code-reviewer-sister/config') })
      act(() => { navigate('/keepers/code-reviewer-sister/config?section=sandbox') })
      await waitFor(() => expect(document.activeElement).toBe(sandboxGroup()))
    } finally {
      act(() => { resetRouterForTests() })
    }
  })

  it('wires KeeperWorkSandboxTab sandbox config shortcut with URL encoding and hides admin-only links for multi-account workers', async () => {
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperSandboxGqlUrl(url, 'wkbl/front')) {
        return json(keeperSandboxFoundGqlBody({ keeper: 'wkbl/front', backend: 'ssh_unbound' }))
      }
      return json({ tasks: [], entries: [], tools: [] })
    }))

    const navCalls: string[] = []
    authSession.value = makeSignedInSession({ role: 'admin' })
    const adminView = render(html`<${KeeperWorkSandboxTab} keeperName="wkbl/front" ownership=${{ kind: 'operator' }} onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`)
    const cfgBtn = adminView.getByTestId('keeper-sandbox-config-btn') as HTMLButtonElement
    fireEvent.click(cfgBtn)
    expect(navCalls).toEqual(['/keepers/wkbl%2Ffront/config?section=sandbox'])
    adminView.unmount()

    // Non-admin worker MUST NOT see admin-only sandbox config / Infra buttons
    authSession.value = makeSignedInSession({ accountId: 'u-w', role: 'worker' })
    const workerView = render(html`<${KeeperWorkSandboxTab} keeperName="wkbl/front" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(workerView.queryByTestId('keeper-sandbox-config-btn')).toBeNull()
    expect(workerView.queryByTestId('keeper-sandbox-infra-btn')).toBeNull()
    workerView.unmount()
  })

  it('keeps runtime diagnostics in the status popover until opened and closes them when switching Keepers', () => {
    const header = (keeper: KeeperRosterItem) => html`
      <${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />
    `
    const blocked = makeRosterKeeper({
      health: 'failing', phase: 'running',
      attention: { state: 'blocked', summary: 'provider 429' }, runtime_blocker_summary: 'provider 429',
    })
    const view = render(header(blocked))
    const trigger = () => view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
    expect(trigger().getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByText('provider 429', { exact: false })).toBeNull()
    fireEvent.click(trigger())
    const diagnostics = () => within(view.getByRole('dialog')).getByRole('region', { name: 'Keeper 런타임 진단' })
    expect(diagnostics().textContent).toContain('provider 429')
    fireEvent.keyDown(trigger(), { key: 'Escape' })

    const history = makeRosterKeeper({
      turns_24h_breakdown: { ok: 10, rested: 1, failed: 2, causes: { scheduled: 1, reacted: 0, chat: 1, own: 0, unknown: 0 } },
    })
    view.rerender(header(history))
    expect(view.queryByRole('dialog')).toBeNull()
    fireEvent.click(trigger())
    expect(diagnostics().textContent).toContain('성공 10 · 휴식 1 · 실패 2')
    view.rerender(header({ ...blocked, name: 'another-keeper' }))
    expect(trigger().getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('dialog')).toBeNull()
  })

  it('keeps Memory recovery tools collapsed and Chat display actions accessible', () => {
    // Memory recovery & retraction tools default collapsed
    vi.stubGlobal('fetch', vi.fn(async () =>
      new Response(JSON.stringify({
        keeper: 'code-reviewer-sister',
        ordinary: { present: false },
        source_bound: { present: false },
        returned: 0,
        undecodable_lines: 0,
        entries: [],
        activity: { events: [], notes: [] },
        compaction: absentCompaction,
        canonical_turns: { present: false },
        memory_digest: { present: false },
        librarian_molt: {},
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    const memView = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(memView.getByRole('button', { name: '자세히 보기' }))
    const memDisclosure = memView.container.querySelector('[data-testid="memory-tools-disclosure"]') as HTMLDetailsElement | null
    expect(memDisclosure).not.toBeNull()
    expect(memDisclosure?.open).toBe(false)
    memView.unmount()

    // Chat display popover cycling toggles render as honest role="menuitem" actions (not menuitemradio)
    const chatView = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    fireEvent.click(chatView.getByTestId('chat-display-menu'))
    for (const testId of ['chat-toggle-thinking', 'chat-toggle-tools', 'chat-toggle-internal']) {
      const item = chatView.getByTestId(testId)
      expect(item.getAttribute('role')).toBe('menuitem')
      expect(item.getAttribute('aria-checked')).toBeNull()
    }
    chatView.unmount()
  })

  it('streams observer keeper_chat_operation_event live (text, thinking, tools), deduplicates seq/local streams, and reconciles cleanly', async () => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let directStreamCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    let directOpId = ''
    let chatStreamPosts = 0
    let historyReads = 0
    const messages: object[] = [{ id: 'hist-0', role: 'assistant', content: 'Earlier reply', ts: 1 }]
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (name: string, operationId: string, agUiEvent: object, seq?: number, frameIndex = 0) => frame({
      type: 'keeper_chat_operation_event',
      name,
      operation_id: operationId,
      ...(seq !== undefined ? { seq, frame_index: frameIndex } : {}),
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_700,
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        historyReads += 1
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        chatStreamPosts += 1
        directOpId = JSON.parse(String(init?.body)).request_id
        return new Response(new ReadableStream({ start: (c) => { directStreamCtrl = c } }), {
          headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      return Response.json({ rows: [] })
    }))

    const obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Earlier reply')).toBeTruthy())

    try {
      // 1. Lone RUN_FINISHED for unknown operation refreshes history without spawning an empty ghost bubble
      const beforeLoneFinishReads = historyReads
      observer.enqueue(opEvent(keeper.name, 'op-lone-finish', runFinished(), 9))
      await waitFor(() => expect(historyReads).toBeGreaterThan(beforeLoneFinishReads))
      expect(view.container.querySelectorAll('article.kp-msg[data-role="assistant"]')).toHaveLength(1)

      // 2. External turn (no POST /chat/stream!) streams thinking, tools, and chunked text live
      observer.enqueue(frame({
        type: 'keeper_turn_preview_changed',
        name: keeper.name,
        observation: {
          owner_key: 'ext-owner',
          preview: { status_text: 'External running', activity: 'streaming', text_tail: 'partial', updated_at_unix: 10, revision: 1 },
        },
      }))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', turnStarted(), 0))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'REASONING_MESSAGE_CONTENT',
        messageId: 'keeper-reasoning-keeper-operation-run-op-ext-1-0-0-0',
        delta: 'Checking repository state',
        metadata: { masc: { reasoningResponse: { content_generation: 0, stream_scope: 0 }, thinkingBlockIndex: 0 } },
      }, 1))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_START',
        toolCallName: 'Read',
        toolCallId: 'tc-obs-1',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 2))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_ARGS',
        toolCallId: 'tc-obs-1',
        delta: '{"path":"README.md"}',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 3))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', {
        type: 'TOOL_CALL_END',
        toolCallId: 'tc-obs-1',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
      }, 4))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Hello ' }, 5))
      // The same position again must NOT double-append; the second frame of
      // event 5 (position 5:1) is a new frame and applies.
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Hello ' }, 5))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'from TUI!' }, 5, 1))
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'from TUI!' }, 5, 1))

      await waitFor(() => {
        expect(view.container.textContent).toContain('Checking repository state')
        expect(view.container.textContent).toContain('Read')
        expect(view.container.textContent).toContain('Hello from TUI!')
      })
      expect(chatStreamPosts).toBe(0)
      // Live turn card hides while the observer assistant bubble is actively streaming
      expect(view.queryByTestId('chat-live-turn-card')).toBeNull()
      // Exact dedup: text appears once, not doubled
      const liveBodies = Array.from(
        view.container.querySelectorAll('article.kp-msg[data-role="assistant"] .kp-msg-body'),
        (el) => el.textContent?.trim(),
      )
      expect(liveBodies).toEqual(['Earlier reply', 'Hello from TUI!'])

      // 3. RUN_FINISHED + history refresh reconciles cleanly into ONE persisted assistant entry
      messages.push({
        id: 'persisted-ext-1',
        role: 'assistant',
        content: 'Hello from TUI!',
        ts: 11,
        delivery_key: { kind: 'operation', operation_id: 'op-ext-1' },
        transcript_slot: { kind: 'terminal_result' },
      })
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', runFinished(), 7))
      await waitFor(() => {
        expect(view.queryAllByText('Hello from TUI!')).toHaveLength(1)
        const badges = Array.from(view.container.querySelectorAll('.kp-msg .kp-pill'), (p) => p.textContent?.trim())
        expect(badges).not.toContain('생성 중')
        expect(view.container.querySelector('article.kp-msg[data-delivery-state="Streaming"]')).toBeNull()
      })
      // Late/replayed frame after terminal/persisted settlement must NOT duplicate or resurrect
      observer.enqueue(opEvent(keeper.name, 'op-ext-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Late ghost' }, 8))
      await new Promise((r) => setTimeout(r, 20))
      expect(view.queryByText(/Late ghost/)).toBeNull()
      expect(view.queryAllByText('Hello from TUI!')).toHaveLength(1)

      // 4. Direct POST /chat/stream + simultaneous observer frames (own opId, batch executionId, follower op) must NOT double-append
      const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Direct browser message' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(directStreamCtrl).toBeDefined())
      const batchExecId = 'op-shared-batch-exec'
      directStreamCtrl!.enqueue(frame({
        type: 'CUSTOM',
        name: 'masc.KEEPER_CHAT_BATCH_BOUND',
        value: { operation_id: directOpId, execution_id: batchExecId },
      }))
      directStreamCtrl!.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }))

      // Simultaneous observer broadcasts for directOpId, batchExecId, and coalesced follower op
      observer.enqueue(opEvent(keeper.name, directOpId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }, 1))
      observer.enqueue(opEvent(keeper.name, batchExecId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Direct reply once' }, 1))
      observer.enqueue(opEvent(keeper.name, 'op-coalesced-follower', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_CHAT_BATCH_BOUND',
        value: { operation_id: 'op-coalesced-follower', execution_id: batchExecId },
      }, 0))
      observer.enqueue(opEvent(keeper.name, 'op-coalesced-follower', {
        type: 'TEXT_MESSAGE_CONTENT',
        delta: 'Direct reply once',
      }, 1))

      await waitFor(() => expect(view.queryByText('Direct reply once')).toBeTruthy())
      expect(view.queryAllByText('Direct reply once')).toHaveLength(1)

      messages.push(
        {
          id: 'persisted-direct-user',
          role: 'user',
          content: 'Direct browser message',
          ts: 12,
          delivery_key: { kind: 'operation', operation_id: directOpId },
          transcript_slot: { kind: 'accepted_user' },
        },
        {
          id: 'persisted-direct-asst',
          role: 'assistant',
          content: 'Direct reply once',
          ts: 13,
          delivery_key: { kind: 'operation', operation_id: batchExecId },
          transcript_slot: { kind: 'terminal_result' },
        },
      )
      directStreamCtrl!.enqueue(frame(runFinished()))
      directStreamCtrl!.close()
      await waitFor(() => expect(getActiveViewStreamKey()).toBeNull())
      // Even a late buffered observer frame for directOpId after direct stream closed must NOT duplicate
      observer.enqueue(opEvent(keeper.name, directOpId, { type: 'TEXT_MESSAGE_CONTENT', delta: 'Buffered duplicate' }, 2))
      await new Promise((r) => setTimeout(r, 20))
      expect(view.queryByText(/Buffered duplicate/)).toBeNull()
      expect(view.queryAllByText('Direct reply once')).toHaveLength(1)

      // 5. RUN_ERROR on an active observer stream marks the entry Failed with errorDetail and refreshes history
      const beforeErrReads = historyReads
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', turnStarted(), 0))
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial before failure' }, 1))
      await waitFor(() => expect(view.queryByText('Partial before failure')).toBeTruthy())
      observer.enqueue(opEvent(keeper.name, 'op-ext-err', { type: 'RUN_ERROR', message: 'Provider overloaded' }, 2))
      await waitFor(() => {
        expect(view.queryByText('Provider overloaded')).toBeTruthy()
        expect(historyReads).toBeGreaterThan(beforeErrReads)
      })
    } finally {
      view.unmount()
      await finishObserver(observer, obsPromise)
    }
  })

  it('isolates observer chat streams across keeper switches and sessionEpoch changes', async () => {
    const keeperA = makeRosterKeeper({ name: 'keeper-alpha' })
    const keeperB = makeRosterKeeper({ name: 'keeper-beta' })
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (name: string, operationId: string, agUiEvent: object, seq: number) => frame({
      type: 'keeper_chat_operation_event',
      name,
      operation_id: operationId,
      seq,
      frame_index: 0,
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_800,
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        return Response.json({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      return Response.json({ rows: [] })
    }))

    let obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const onInspect = vi.fn()
    const onMutated = vi.fn()
    const view = render(html`<${KeeperChatTab} keeper=${keeperA} onInspect=${onInspect} onMutated=${onMutated} />`)

    try {
      // Stream on keeper-alpha
      observer.enqueue(opEvent('keeper-alpha', 'op-alpha-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Alpha live text' }, 1))
      await waitFor(() => expect(view.queryByText('Alpha live text')).toBeTruthy())

      // Switch to keeper-beta -> alpha stream must clear and further alpha events must NOT bleed into beta
      view.rerender(html`<${KeeperChatTab} keeper=${keeperB} onInspect=${onInspect} onMutated=${onMutated} />`)
      await waitFor(() => expect(view.queryByText('Alpha live text')).toBeNull())
      observer.enqueue(opEvent('keeper-alpha', 'op-alpha-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Alpha bleed' }, 2))
      observer.enqueue(opEvent('keeper-beta', 'op-beta-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Beta epoch 1' }, 1))
      await waitFor(() => expect(view.queryByText('Beta epoch 1')).toBeTruthy())
      expect(view.queryByText(/Alpha bleed/)).toBeNull()

      // Bump sessionEpoch -> clears observer streams & seenSeqs so the next epoch starts cleanly
      act(() => { bumpSessionEpoch() })
      await obsPromise
      await waitFor(() => expect(view.queryByText('Beta epoch 1')).toBeNull())
      obsPromise = startObserverStream({ autoReconnect: false })
      await waitFor(() => expect(observerConnected.value).toBe(true))
      observer.enqueue(opEvent('keeper-beta', 'op-beta-1', { type: 'TEXT_MESSAGE_CONTENT', delta: 'Beta epoch 2' }, 1))
      await waitFor(() => expect(view.queryByText('Beta epoch 2')).toBeTruthy())
    } finally {
      view.unmount()
      try { observer.close() } catch { /* already closed on epoch abort */ }
      await obsPromise
    }
  })

  it('retires observer bubble cleanly for terminal_effect_settled / tool-only connector turns without leaking discarded prose', async () => {
    const keeper = makeRosterKeeper({ name: 'connector-keeper' })
    const encoder = new TextEncoder()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const opEvent = (operationId: string, agUiEvent: object, seq: number) => frame({
      type: 'keeper_chat_operation_event',
      name: keeper.name,
      operation_id: operationId,
      seq,
      frame_index: 0,
      ag_ui_event: agUiEvent,
      ts_unix: 1_700_000_900,
    })

    let historyMessages: Record<string, unknown>[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (c) => { observer = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        return Response.json({ messages: historyMessages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return Response.json(queuedOperations())
      }
      return Response.json({ rows: [] })
    }))

    const obsPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    try {
      observer.enqueue(opEvent('op-discord-tool-only', turnStarted(), 0))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'TOOL_CALL_START',
        toolCallId: 'srv-tc-surf',
        toolCallName: 'masc_surface_post',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0, providerToolCallId: 'tc-surf' } },
      }, 1))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_TOOL_RESULT_READY',
        value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'tc-surf', executionId: 'exec-surf-1', isError: false },
      }, 2))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_REPLY_DETAILS',
        value: { reply: 'discarded internal diagnostic prose', turn_outcome: 'external_effect_completed', turn_ref: 'tr-1' },
      }, 3))
      observer.enqueue(opEvent('op-discord-tool-only', {
        type: 'CUSTOM',
        name: 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED',
        value: { target: { kind: 'discord', channel_id: 'c-1' } },
      }, 4))

      await waitFor(() => expect(view.queryAllByText(/masc_surface_post/).length).toBe(1))
      expect(view.queryByText(/discarded internal diagnostic prose/)).toBeNull()

      // History now holds ONLY the persisted tool row + a newer user turn (no assistant row for op-discord-tool-only)
      historyMessages = [
        {
          id: 'u-discord-1',
          role: 'user',
          content: 'Discord question',
          ts: 100,
          delivery_key: { kind: 'operation', operation_id: 'op-discord-tool-only' },
          transcript_slot: { kind: 'accepted_user' },
        },
        {
          id: 'tool-discord-1',
          role: 'tool',
          content: '{"ok":true}',
          ts: 101,
          tool_call_name: 'masc_surface_post',
          execution_id: 'exec-surf-1',
          delivery_key: { kind: 'operation', operation_id: 'op-discord-tool-only' },
          transcript_slot: { kind: 'tool_delivery', ordinal: 0 },
        },
        {
          id: 'u-newer-2',
          role: 'user',
          content: 'Later follow-up message',
          ts: 102,
        },
      ]
      observer.enqueue(opEvent('op-discord-tool-only', runFinished(), 5))

      await waitFor(() => {
        expect(view.queryByText('Later follow-up message')).toBeTruthy()
        expect(view.queryAllByText(/masc_surface_post/).length).toBe(1)
      })
      // Persisted tool row stays BEFORE the later follow-up (not pinned at bottom by a ghost bubble)
      const fullText = view.container.textContent ?? ''
      expect(fullText.indexOf('masc_surface_post')).toBeLessThan(fullText.indexOf('Later follow-up message'))
      expect(fullText).not.toContain('discarded internal diagnostic prose')
    } finally {
      view.unmount()
      await finishObserver(observer, obsPromise)
    }
  })

  it('drains replayed frames after a settled head, drops stale-attempt deltas, rejects truncated enqueue, avoids /btw slot preemption, and classifies tool outcomes', async () => {
    const enc = new TextEncoder()
    const sse = (frames: unknown[]) =>
      new Response(
        new ReadableStream({
          start(c) {
            for (const f of frames) c.enqueue(enc.encode(`data: ${JSON.stringify(f)}\n\n`))
            c.close()
          },
        }),
        { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
      )

    // 1. A response that opens on a Succeeded operation drains the replay and
    //    ends on the RUN_FINISHED built from the record.
    const deltas: string[] = []
    let finishedCount = 0
    const replayOutcome = await streamKeeperChat({
      keeper: 'alpha',
      message: 'hi',
      operationId: 'op-replay-ok',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () =>
        sse([
          runStarted({ operationId: 'op-replay-ok', state: 'Succeeded', queuedCount: 0 }),
          { type: 'TEXT_MESSAGE_CONTENT', delta: 'replayed reply' },
          runFinished(),
        ]),
      ),
      callbacks: {
        onTextDelta: (d) => deltas.push(d),
        onFinished: () => { finishedCount += 1 },
      },
    })
    expect(replayOutcome).toEqual({ terminal: true, error: null })
    expect(deltas).toEqual(['replayed reply'])
    expect(finishedCount).toBe(1)

    // 2. A Failed operation's response ends on the record's RUN_ERROR. The
    //    head alone does not end it: a stream that closes after the head was
    //    cut, and the caller reads the journal.
    const errors: string[] = []
    let failedFinished = 0
    const failedOutcome = await streamKeeperChat({
      keeper: 'alpha',
      message: 'hi',
      operationId: 'op-replay-fail',
      mode: { kind: 'btw' },
      fetchImpl: vi.fn(async () =>
        sse([
          runStarted({ operationId: 'op-replay-fail', state: 'Failed', queuedCount: 0 }),
          { type: 'RUN_ERROR', timestamp: 1, message: 'The operation could not complete.', code: 'Turn_exception' },
        ]),
      ),
      callbacks: {
        onError: (m) => errors.push(m),
        onFinished: () => { failedFinished += 1 },
      },
    })
    expect(failedOutcome.terminal).toBe(true)
    expect(errors).toEqual(['The operation could not complete.'])
    expect(failedFinished).toBe(0)

    const cutErrors: string[] = []
    const cutOutcome = await streamKeeperChat({
      keeper: 'alpha',
      message: 'hi',
      operationId: 'op-replay-cut',
      mode: { kind: 'btw' },
      fetchImpl: vi.fn(async () => sse([runStarted({ operationId: 'op-replay-cut', state: 'Failed', queuedCount: 0 })])),
      callbacks: { onError: (m) => cutErrors.push(m) },
    })
    expect(cutOutcome).toEqual({ terminal: false, error: null })
    expect(cutErrors).toEqual([])

    // 3. Dispatcher rejects stale-attempt text/thinking deltas after attempt reset
    const seenText: string[] = []
    const seenThinking: string[] = []
    const dispatcher = createChatStreamFrameDispatcher({
      operationId: 'op-attempt',
      startEpoch: currentSessionEpoch(),
      callbacks: {
        onTextDelta: (d) => seenText.push(d),
        onThinkingDelta: (d) => seenThinking.push(d),
      },
    })
    dispatcher.dispatch({
      type: 'TEXT_MESSAGE_CONTENT',
      delta: 'attempt1',
      metadata: { masc: { textResponse: { content_generation: 0, stream_scope: 1 } } },
    })
    dispatcher.dispatch({ type: 'CUSTOM', name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: { attempt: 2 } })
    // Late frames from retired generation 0 must be dropped
    dispatcher.dispatch({
      type: 'TEXT_MESSAGE_CONTENT',
      delta: 'stale-text',
      metadata: { masc: { textResponse: { content_generation: 0, stream_scope: 1 } } },
    })
    dispatcher.dispatch({
      type: 'REASONING_MESSAGE_CONTENT',
      messageId: 'keeper-reasoning-run-1-0-1-0',
      delta: 'stale-think',
      metadata: { masc: { reasoningResponse: { content_generation: 0, stream_scope: 1 }, thinkingBlockIndex: 0 } },
    })
    // New attempt generation 1 succeeds
    dispatcher.dispatch({
      type: 'TEXT_MESSAGE_CONTENT',
      delta: 'attempt2',
      metadata: { masc: { textResponse: { content_generation: 1, stream_scope: 0 } } },
    })
    expect(seenText).toEqual(['attempt1', 'attempt2'])
    expect(seenThinking).toEqual([])

    // 4. Truncated enqueue stream without ACCEPTED is unconfirmed (rejected: false),
    //    whereas explicit HTTP rejection is confirmed (rejected: true).
    const trunc = await enqueueKeeperChat({
      keeper: 'alpha',
      message: 'queued',
      operationId: 'op-trunc',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => sse([])),
    })
    expect(trunc.accepted).toBe(false)
    expect(trunc.rejected).toBe(false)
    expect(trunc.error).toBe('acceptance_unconfirmed')

    const httpRej = await enqueueKeeperChat({
      keeper: 'alpha',
      message: 'queued-rej',
      operationId: 'op-rej',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => Response.json({ error: 'queue full' }, { status: 429 })),
    })
    expect(httpRej.accepted).toBe(false)
    expect(httpRej.rejected).toBe(true)
    expect(httpRej.error).toBe('queue full')

    // 5. /btw must NOT preempt an active main chat stream
    let releaseMain!: () => void
    let mainAborted = false
    const mainPromise = streamKeeperChat({
      keeper: 'alpha',
      message: 'main',
      operationId: 'op-main-live',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async (_input, init) => {
        init?.signal?.addEventListener('abort', () => { mainAborted = true })
        return new Response(
          new ReadableStream({
            start(c) {
              c.enqueue(enc.encode(`data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'live' })}\n\n`))
              releaseMain = () => {
                c.enqueue(enc.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                c.close()
              }
            },
          }),
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }),
      callbacks: {},
    })
    await waitFor(() => expect(getActiveViewStreamKey()).toContain('op-main-live'))
    const btwRes = await streamKeeperChat({
      keeper: 'alpha',
      message: 'side question',
      operationId: 'op-btw-live',
      mode: { kind: 'btw' },
      fetchImpl: vi.fn(async () => sse([{ type: 'TEXT_MESSAGE_CONTENT', delta: 'side' }, runFinished()])),
      callbacks: {},
    })
    expect(btwRes.terminal).toBe(true)
    expect(mainAborted).toBe(false)
    releaseMain()
    await mainPromise

    // 6. Tool outcome tone classification matches recordedToolOutcome SSOT
    expect(recordedToolOutcomeTone('failed')).toBe('bad')
    expect(recordedToolOutcomeTone('unsettled')).toBe('warn')
    expect(recordedToolOutcomeTone('deferred')).toBe('warn')
    expect(recordedToolOutcomeTone('succeeded')).toBe('ok')
  })

  it('reconciles pre-acceptance main-turn transport drop against /chat/events and converges to Cut_recovered when server persisted it', async () => {
    let submittedOpId: string | null = null
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exactOperation) return json({
        schema: 'masc.keeper_chat_operation.v1',
        operation_id: decodeURIComponent(exactOperation[1]!),
        state: 'Succeeded',
      })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        submittedOpId = typeof body.request_id === 'string' ? body.request_id : null
        throw new TypeError('network reset before first frame')
      }
      if (url.includes('/chat/events')) {
        expect(submittedOpId).toBeTruthy()
        expect(url).toContain(`operation_id=${encodeURIComponent(submittedOpId!)}`)
        return json({
          schema: 'masc.keeper_chat_events.v2',
          has_more: false,
          events: [
            { event: { type: 'RUN_STARTED' } },
            { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Persisted before drop', response: { content_generation: 0, stream_scope: 0 } } },
            { event: { type: 'RUN_FINISHED' } },
          ],
        })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Check persistence' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => {
      expect(chat.container.textContent).toContain('Persisted before drop')
      expect(chat.container.textContent).toContain('복구됨')
    })
    expect(chat.container.textContent).not.toContain('전송 실패')
    chat.unmount()
  })

  it('reopens an ACK-less original by exact request ID before any history row exists', async () => {
    let submittedOpId: string | undefined
    let postCount = 0
    let observedState: 'Queued' | 'Succeeded' | undefined
    const requestedIds: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
        status, headers: { 'Content-Type': 'application/json' },
      })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        requestedIds.push(decodeURIComponent(exact[1]!))
        return observedState
          ? json({ schema: 'masc.keeper_chat_operation.v1', operation_id: submittedOpId, state: observedState })
          : json({ code: 'unknown_operation' }, 404)
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        postCount += 1
        submittedOpId = JSON.parse(String(init?.body)).request_id as string
        return new Response('', { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/chat/events')) return json({ code: 'journal_offline' }, 503)
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const keeper = makeRosterKeeper({ name: 'ack-loss-original-fixture' })
    const mount = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const first = mount()
    const input = first.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Original request after ACK loss' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(submittedOpId).toBeTruthy()
      expect(requestedIds).toEqual([submittedOpId])
      expect(first.container.textContent).toContain('수락 여부 확인 중')
    })
    expect(first.container.textContent).not.toContain('전송 실패')
    expect(first.container.querySelector('article.kp-msg[data-delivery-state="Failed"]')).toBeNull()
    first.unmount()

    observedState = 'Queued'
    const reopened = mount()
    await waitFor(() => {
      expect(requestedIds).toEqual([submittedOpId, submittedOpId])
      expect(reopened.container.textContent).toContain('Original request after ACK loss')
      expect(reopened.container.textContent).toContain('전송 대기')
    })
    expect(postCount).toBe(1)
    expect(mockFetch.mock.calls.some(([url]) => String(url).includes('/chat/events'))).toBe(false)
    reopened.unmount()

    observedState = 'Succeeded'
    const finished = mount()
    await waitFor(() => {
      expect(requestedIds).toEqual([submittedOpId, submittedOpId, submittedOpId])
      expect(finished.container.querySelector('article.kp-msg[data-delivery-state="Delivered"]')).not.toBeNull()
      expect(finished.container.textContent).not.toContain('전송 대기')
    })
    expect(finished.container.textContent).not.toContain('복구됨')
    finished.unmount()

    const beforeHistory = mount()
    expect(beforeHistory.getByText('Original request after ACK loss')).toBeTruthy()
    expect(beforeHistory.container.querySelector('article.kp-msg[data-delivery-state="Delivered"]')).not.toBeNull()
    expect(postCount).toBe(1)
    beforeHistory.unmount()
    bumpSessionEpoch()
  })

  it('reconciles truncated follow-up enqueue via /chat/operations and distinguishes confirmed HTTP rejection', async () => {
    const enc = new TextEncoder()
    let releaseMain!: () => void
    let streamCount = 0
    let followUpOpId: string | null = null
    const onMutated = vi.fn()

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) {
        if (followUpOpId && !url.includes('after_sequence=')) {
          return json({
            schema: 'masc.keeper_chat_operations.list.v1',
            state: 'Queued',
            operations: [{
              schema: 'masc.keeper_chat_operation.v1',
              operation_id: followUpOpId,
              sequence: '1',
              created_at: 100,
              state: 'Queued',
              input: {
                schema: 'masc.keeper_chat_operation.input.v1',
                message: 'Follow-up persisted',
                user_blocks: [{ type: 'text', text: 'Follow-up persisted' }],
                turn_instructions: null,
                surface_context: null,
                attachments: [],
              },
            }],
          })
        }
        return json(queuedOperations())
      }
      if (url.includes('/chat/events')) {
        return json({ schema: 'masc.keeper_chat_events.v2', has_more: false, events: [] })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(enc.encode(`data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working...' })}\n\n`))
                releaseMain = () => {
                  c.enqueue(enc.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                  c.close()
                }
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        if (streamCount === 2) {
          // Server persisted followUpOpId into the queue, but proxy dropped SSE before ACCEPTED
          followUpOpId = typeof body.request_id === 'string' ? body.request_id : null
          return new Response(new ReadableStream({ start(c) { c.close() } }), {
            status: 200,
            headers: { 'Content-Type': 'text/event-stream' },
          })
        }
        // Confirmed HTTP 503 rejection on third submit
        return Response.json({ error: 'queue limit reached' }, { status: 429 })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${onMutated} />`)
    const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement

    // 1. Start main streaming turn
    fireEvent.input(input, { target: { value: 'Long running turn' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(chat.container.textContent).toContain('Working...'))

    // 2. Submit queued follow-up whose SSE drops before ACCEPTED, but server queued it
    fireEvent.input(input, { target: { value: 'Follow-up persisted' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(onMutated).toHaveBeenCalled()
      expect(chat.container.textContent).toContain('Follow-up persisted')
      expect(chat.container.textContent).toContain('전송 대기')
    })
    expect(chat.container.textContent).not.toContain('전송 실패')

    // 3. Another queued follow-up explicitly rejected with HTTP 429 goes back to the box
    fireEvent.input(input, { target: { value: 'Follow-up rejected' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => {
      expect(chat.container.textContent).toContain('queue limit reached')
      expect(input.value).toBe('Follow-up rejected')
    })

    releaseMain()
    chat.unmount()
  })

  it('skips in-flight queued follow-up during observer delivery polls and clears uncertainty on acceptance or rejection', async () => {
    const enc = new TextEncoder()
    const frame = (event: object) => enc.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
      status, headers: { 'Content-Type': 'application/json' },
    })
    const countMatches = (haystack: string, needle: string) =>
      haystack.split(needle).length - 1

    let observerCtrl: ReadableStreamDefaultController<Uint8Array> | undefined
    let releaseMain: (() => void) | undefined
    let resolveFollowUp1!: (res: Response) => void
    let resolveFollowUp2!: (res: Response) => void
    let streamCount = 0
    let followUp1OpId: string | null = null
    let followUp2OpId: string | null = null
    let historyCalls = 0
    let queueCalls = 0
    const exactOpLookups: string[] = []
    const keeper = makeRosterKeeper({ name: 'in-flight-followup-fixture' })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(c) { observerCtrl = c } }), {
          headers: observerHeaders,
        })
      }
      if (url.includes('/chat/history/page')) {
        historyCalls += 1
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        exactOpLookups.push(decodeURIComponent(exact[1]!))
        return json({ code: 'unknown_operation' }, 404)
      }
      if (url.includes('/chat/operations')) {
        queueCalls += 1
        return json(queuedOperations())
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Working on active turn...' }))
                releaseMain = () => {
                  c.enqueue(frame(runFinished()))
                  c.close()
                }
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        if (streamCount === 2) {
          followUp1OpId = typeof body.request_id === 'string' ? body.request_id : null
          return new Promise<Response>((resolve) => { resolveFollowUp1 = resolve })
        }
        followUp2OpId = typeof body.request_id === 'string' ? body.request_id : null
        return new Promise<Response>((resolve) => { resolveFollowUp2 = resolve })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const observerStream = startObserverStream({ autoReconnect: false, fetchImpl: globalThis.fetch })
    let chat: ReturnType<typeof render> | undefined
    try {
      await waitFor(() => expect(observerConnected.value).toBe(true))
      chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      await waitFor(() => expect(historyCalls).toBeGreaterThanOrEqual(1))
      await waitFor(() => expect(queueCalls).toBeGreaterThanOrEqual(1))

      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement

      // 1. Start active streaming turn
      fireEvent.input(input, { target: { value: 'Active streaming turn' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(chat!.container.textContent).toContain('Working on active turn...'))

      // 2. Submit queued follow-up with POST held pending
      fireEvent.input(input, { target: { value: 'Slow follow-up' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUp1OpId).toBeTruthy())

      // 3. Observer emits chat_appended + queue-changing waiting_changed while POST is still in flight
      const historyBeforeEvents = historyCalls
      const queueBeforeEvents = queueCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      observerCtrl!.enqueue(frame({
        type: 'keeper_waiting_inventory_changed',
        keeper_name: keeper.name,
        queue_kind: 'chat_operation',
      }))
      await waitFor(() => {
        expect(historyCalls).toBeGreaterThan(historyBeforeEvents)
        expect(queueCalls).toBeGreaterThan(queueBeforeEvents)
      })
      expect(exactOpLookups).not.toContain(followUp1OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')
      expect(chat.container.querySelector('article.kp-msg[data-delivery-state="Confirming_delivery"]')).toBeNull()

      // 4. Resolve POST with RUN_STARTED (state: Queued)
      resolveFollowUp1(
        new Response(
          `data: ${JSON.stringify(runStarted({ operationId: followUp1OpId!, state: 'Queued', queuedCount: 1 }))}\n\n`,
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        ),
      )
      await waitFor(() => {
        expect(chat!.container.textContent).toContain('Slow follow-up')
        expect(chat!.container.textContent).toContain('전송 대기')
      })
      expect(exactOpLookups).not.toContain(followUp1OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')

      // 5. Subsequent empty history refresh keeps 0 uncertainty notices and no confirming assistant bubble
      const historyBeforePostAccept = historyCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      await waitFor(() => expect(historyCalls).toBeGreaterThan(historyBeforePostAccept))
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).toContain('Slow follow-up')
      expect(chat.container.textContent).toContain('전송 대기')
      expect(chat.container.textContent).not.toContain('전송 확인 중')

      // 6. Rejected in-flight follow-up POST also avoids premature delivery poll and goes back to the box
      fireEvent.input(input, { target: { value: 'Rejected slow follow-up' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUp2OpId).toBeTruthy())

      const historyBeforeRejectEvents = historyCalls
      const queueBeforeRejectEvents = queueCalls
      observerCtrl!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      observerCtrl!.enqueue(frame({
        type: 'keeper_waiting_inventory_changed',
        keeper_name: keeper.name,
        queue_kind: 'chat_operation',
      }))
      await waitFor(() => {
        expect(historyCalls).toBeGreaterThan(historyBeforeRejectEvents)
        expect(queueCalls).toBeGreaterThan(queueBeforeRejectEvents)
      })
      expect(exactOpLookups).not.toContain(followUp2OpId)

      resolveFollowUp2(Response.json({ error: 'queue limit reached' }, { status: 429 }))
      await waitFor(() => {
        expect(chat!.container.textContent).toContain('queue limit reached')
        expect(input.value).toBe('Rejected slow follow-up')
      })
      expect(exactOpLookups).not.toContain(followUp2OpId)
      expect(countMatches(chat.container.textContent ?? '', '수락 여부 확인 중')).toBe(0)
      expect(chat.container.textContent).not.toContain('전송 확인 중')
    } finally {
      releaseMain?.()
      await finishObserver(observerCtrl, observerStream)
      chat?.unmount()
      bumpSessionEpoch()
    }
  })

  it('preserves in-flight guard across tab reopen and starts delivery recovery once POST drops without ACK', async () => {
    const enc = new TextEncoder()
    const frame = (event: object) => enc.encode(`data: ${JSON.stringify(event)}\n\n`)
    const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
      status, headers: { 'Content-Type': 'application/json' },
    })

    let streamClosed = false
    let releaseMain: (() => void) | undefined
    let resolveFollowUp!: (res: Response) => void
    let streamCount = 0
    let followUpOpId: string | null = null
    let historyCalls = 0
    const exactOpLookups: string[] = []
    const keeper = makeRosterKeeper({ name: 'in-flight-reopen-fixture' })

    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        historyCalls += 1
        return json({ messages: [], has_more: false, next_cursor: null })
      }
      const exact = url.match(/\/chat\/operations\/([^/?]+)$/)
      if (exact) {
        exactOpLookups.push(decodeURIComponent(exact[1]!))
        return json({ schema: 'masc.keeper_chat_operation.v1', operation_id: followUpOpId, state: 'Queued' })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        streamCount += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        if (streamCount === 1) {
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Streaming turn...' }))
                releaseMain = () => {
                  if (streamClosed) return
                  streamClosed = true
                  c.enqueue(frame(runFinished()))
                  c.close()
                }
              },
              cancel() {
                streamClosed = true
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }
        followUpOpId = typeof body.request_id === 'string' ? body.request_id : null
        return new Promise<Response>((resolve) => { resolveFollowUp = resolve })
      }
      return json({ rows: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const mount = () => render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const first = mount()
    let reopened: ReturnType<typeof render> | undefined
    try {
      const input = first.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Main turn' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(first.container.textContent).toContain('Streaming turn...'))

      fireEvent.input(input, { target: { value: 'Follow-up across reopen' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(followUpOpId).toBeTruthy())

      // Unmount and reopen tab while queued follow-up POST is STILL in flight
      first.unmount()
      const historyBeforeReopen = historyCalls
      reopened = mount()
      await waitFor(() => expect(historyCalls).toBeGreaterThan(historyBeforeReopen))

      // Reopened tab must NOT poll /chat/operations/<followUpOpId> while POST is still in flight
      expect(exactOpLookups).not.toContain(followUpOpId)
      expect(reopened.container.textContent).not.toContain('수락 여부 확인 중')

      // Once POST drops with empty SSE (no ACK), reopened tab immediately recovers by operation ID
      resolveFollowUp(new Response('', { status: 200, headers: { 'Content-Type': 'text/event-stream' } }))
      await waitFor(() => {
        expect(exactOpLookups).toContain(followUpOpId)
        expect(reopened!.container.textContent).toContain('Follow-up across reopen')
        expect(reopened!.container.textContent).toContain('전송 대기')
      })
      expect(reopened.container.textContent).not.toContain('수락 여부 확인 중')
    } finally {
      releaseMain?.()
      reopened?.unmount()
      bumpSessionEpoch()
    }
  })

  it('gates Keeper config schema, roster create, and companion config-diff for non-admin workers and renders compact retained refresh pill', async () => {
    authSession.value = makeSignedInSession({ accountId: 'u-worker', role: 'worker', csrfToken: 'csrf-worker' })
    const seenUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return new Response(JSON.stringify({ providers: [] }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    // 1. KeeperConfigTab skips /api/v1/config/schema and renders admin-locked state for config & secrets, while reading attached-tools read-only
    const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(cfg.getByTestId('keeper-config-admin-locked')).toBeTruthy()
    openKeeperSettings('code-reviewer-sister', 'connections')
    expect(cfg.getByTestId('keeper-secrets-admin-locked')).toBeTruthy()
    expect(cfg.getByTestId('keeper-oauth-admin-locked')).toBeTruthy()
    expect(cfg.queryByRole('button', { name: '시크릿 저장' })).toBeNull()
    expect(cfg.queryByRole('button', { name: '시크릿 삭제' })).toBeNull()
    expect(cfg.queryByRole('button', { name: '연결' })).toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/oauth/attached-tools'))).toBe(true)
    })
    openKeeperSettings('code-reviewer-sister')
    cfg.unmount()

    // 2. KeeperRoster hides the button that makes a Keeper from a worker
    const rosterView = render(
      html`<${KeeperRoster} roster=${observedValue([makeRosterKeeper()])} turnsObservation=${null} selectedKeeper="code-reviewer-sister" onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
    )
    expect(rosterView.queryByRole('button', { name: /Keeper 만들기/ })).toBeNull()
    rosterView.unmount()

    // 3. KeeperDebugCompanion skips /api/v1/config/schema on Config Diff tab and renders admin-locked state
    const cmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(cmp.getByRole('tab', { name: '설정 비교' }))
    expect(cmp.getByTestId('companion-config-diff-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    cmp.unmount()

    // 4. KeeperReadNotice uses compact .kp-pill for retained background refresh vs .kp-empty for cold load
    const retainedView = render(
      html`<${KeeperReadNotice} label="상태" read=${{ data: { ok: true }, received: true, loading: true, error: null, refresh: async () => {} }} />`,
    )
    expect(retainedView.container.querySelector('.kp-pill[data-tone="info"]')).not.toBeNull()
    expect(retainedView.container.querySelector('.kp-empty')).toBeNull()
    retainedView.unmount()

    const coldView = render(
      html`<${KeeperReadNotice} label="상태" read=${{ data: null, received: false, loading: true, error: null, refresh: async () => {} }} />`,
    )
    expect(coldView.container.querySelector('.kp-empty')).not.toBeNull()
    coldView.unmount()
  })

  it('provides #55931 Operator Fleet vs My Personal Keepers scope switcher, portrait gating, sandbox 403 ownership UX, and unified RBAC', async () => {
    const seenUrls: string[] = []
    const adminSession = makeSignedInSession({ accountId: 'acc-admin', role: 'admin', csrfToken: 'csrf-admin' })
    authSession.value = adminSession
    expect(canFetchPortraitForSession(adminSession)).toBe(true)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return new Response(JSON.stringify({ data: { personalKeepers: [] } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return new Response(JSON.stringify({ data: { providerAccounts: { accounts: [], runtimes: [] } } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return new Response(JSON.stringify({ data: { personIntegrations: [] } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return new Response(JSON.stringify(makeKeepersRosterGqlEnvelope({ keepers: [] })), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeepersTurnsGqlUrl(url)) {
        return new Response(JSON.stringify(makeKeepersTurnsGqlEnvelope({ keepers: [] })), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeeperSandboxGqlUrl(url, 'other-keeper')) {
        return new Response(JSON.stringify(keeperSandboxForbiddenGqlBody('not owner')), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return new Response(JSON.stringify({
          keeper: 'code-reviewer-sister',
          providers: [{ provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['gh_pr'] }],
        }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      return new Response(JSON.stringify({ ok: true }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    // 1. #55931 Scope Switcher: starts on Operator Fleet and switches cleanly to My Personal Keepers
    const navCalls: string[] = []
    const wsView = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`)
    expect(wsView.getByTestId('keepers-scope-switcher')).toBeTruthy()
    await waitFor(() => {
      expect(seenUrls.some((u) => isKeepersRosterGqlUrl(u))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/gate/keepers'))).toBe(false)
    })
    const operator = wsView.getByTestId('keepers-scope-operator')
    const personal = wsView.getByTestId('keepers-scope-personal')
    act(() => { operator.focus() })
    fireEvent.keyDown(operator, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(personal)
    expect(operator.tabIndex).toBe(-1)
    expect(navCalls).not.toContain('/keepers?scope=personal')
    fireEvent.click(personal)
    expect(navCalls).toContain('/keepers?scope=personal')
    expect(document.activeElement).toBe(wsView.getByTestId('keepers-scope-personal'))
    await waitFor(() => {
      expect(wsView.getByTestId('ma-personal-keepers-workspace')).toBeTruthy()
      expect(seenUrls.some((u) => graphqlOperation(u) === 'PersonalKeepersWireListQuery')).toBe(true)
      expect(seenUrls.some((u) => graphqlOperation(u) === 'PersonalKeepersWireProviderAccountsQuery')).toBe(true)
    })
    wsView.unmount()

    // Signed-out and Player sessions render mode notice with 0x fetches
    for (const denied of [makeSignedOutSession(), makePlayerSession()]) {
      seenUrls.length = 0
      authSession.value = denied
      const deniedView = await act(async () => render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`))
      expect(deniedView.getByTestId('keepers-mode-notice')).toBeTruthy()
      expect(seenUrls).toEqual([])
      deniedView.unmount()
    }
    authSession.value = adminSession

    // Sandbox 403 surfaces clear ownership message
    const sandboxRes = await fetchKeeperSandbox('other-keeper')
    expect(sandboxRes.ok).toBe(false)
    if (!sandboxRes.ok) {
      expect(sandboxRes.error.message).toContain('소유')
    }

    // 2. Worker: GET /keepers/oauth/attached-tools stays readable while mutations/CanAdmin fail closed
    seenUrls.length = 0
    authSession.value = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    expect(canFetchPortraitForSession(authSession.value)).toBe(true)

    const cfgView = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(cfgView.getByTestId('keeper-config-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    openKeeperSettings('code-reviewer-sister', 'connections')
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/oauth/attached-tools'))).toBe(true)
    })
    expect(cfgView.getByTestId('keeper-secrets-admin-locked')).toBeTruthy()
    expect(cfgView.queryByRole('button', { name: '연결 해제' })).toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    openKeeperSettings('code-reviewer-sister')
    cfgView.unmount()

    // KeeperMemoryTab & KeeperHeader & KeeperWorkSandboxTab enforce CanAdmin for Worker
    seenUrls.length = 0
    const memView = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    expect(memView.getByTestId('keeper-memory-admin-locked')).toBeTruthy()
    expect(seenUrls).toEqual([])
    memView.unmount()

    const hdrView = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper()} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(hdrView.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(hdrView.queryByRole('button', { name: '삭제' })).toBeNull()
    hdrView.unmount()

    const workView = await act(async () => render(html`<${KeeperWorkSandboxTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`))
    expect(workView.getByTestId('keeper-tool-calls-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/tool-calls'))).toBe(false)
    workView.unmount()

    // CanAdmin chat helpers reject before fetch() for Worker
    seenUrls.length = 0
    const sttRes = await transcribeVoiceAudio(new Uint8Array([1, 2, 3]), 'audio/webm')
    expect(sttRes.ok).toBe(false)
    const runNextRes = await runQueuedChatOperationNext('code-reviewer-sister', 'op-1')
    expect(runNextRes.ok).toBe(false)
    expect(seenUrls).toEqual([])

    // 3. KeeperDebugCompanion Context tab under Worker: skips CanAdmin /prompt-captures, /prompt-capture, /checkpoints, /provider-input
    seenUrls.length = 0
    const workerCmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(workerCmp.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/turn-records'))).toBe(true)
    })
    expect(workerCmp.getByTestId('companion-last-prompt-admin-locked')).toBeTruthy()
    expect(workerCmp.getByTestId('companion-checkpoints-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/prompt-capture'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/last-prompt'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/checkpoints'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/provider-input'))).toBe(false)
    workerCmp.unmount()

    // 4. Player session: 0x workspace reads across Debug Companion, Portrait/Items, and Portrait cache (D2)
    seenUrls.length = 0
    authSession.value = makePlayerSession()
    expect(canFetchPortraitForSession(authSession.value)).toBe(false)
    const playerCmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(playerCmp.getByTestId('companion-turn-records-locked')).toBeTruthy()
    await act(async () => {
      fireEvent.click(playerCmp.getByRole('tab', { name: '컨텍스트' }))
    })
    expect(playerCmp.getByTestId('companion-context-locked')).toBeTruthy()
    expect(playerCmp.getByTestId('companion-last-prompt-admin-locked')).toBeTruthy()
    expect(seenUrls).toEqual([])
    playerCmp.unmount()

    const portraitTab = render(
      html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${makeRosterKeeper()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => expect(portraitTab.queryByTestId('candle-catalog-member-locked')).not.toBeNull())
    expect(seenUrls).toEqual([])
    portraitTab.unmount()
  })

  it('gates chat /tool-result, /chat/events recovery, and voice transcribe on Admin while allowing Interrupt Turn for Worker and denying Player', async () => {
    const seenUrls: string[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.includes('/chat/history/page')) {
        return json({
          has_more: false,
          next_cursor: null,
          messages: [
            {
              id: 'asst-tool-1',
              role: 'assistant',
              content: '',
              ts: 1_700_000_010,
              tool_calls: [{ id: 'tc-1', execution_id: 'exec-rbac-1', name: 'bash', args: '{"cmd":"ls"}' }],
            },
          ],
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        // Cut stream without RUN_FINISHED -> must NOT hit /chat/events for Worker
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial before cut' })}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/api/v1/keepers/turn/interrupt')) {
        return json({ ok: true, interrupted: true })
      }
      if (graphqlOperation(url, init) === 'KeeperToolApprovalModesQuery') {
        return json({
          data: { keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } },
        })
      }
      return json({ ok: true })
    }))

    // 1. Direct recoverCutReplyFromJournal fails closed for Worker and Player
    for (const nonAdmin of [makeSignedInSession({ role: 'worker' }), makePlayerSession()]) {
      authSession.value = nonAdmin
      const rec = await recoverCutReplyFromJournal('code-reviewer-sister', 'op-cut-1', { ownership: { kind: 'operator' } })
      expect(rec.ok).toBe(false)
    }
    expect(seenUrls.some((u) => u.includes('/chat/events'))).toBe(false)

    // 2. KeeperChatTab under Worker: expanding tool card & cut stream fire 0x /tool-result or /chat/events
    seenUrls.length = 0
    authSession.value = makeSignedInSession({ role: 'worker' })
    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(chat.container.querySelector('[data-testid="chat-tool-result-admin-locked"]')).not.toBeNull()
    })
    expect(chat.queryByRole('button', { name: '실행 결과 불러오기' })).toBeNull()

    // Trigger cut stream under Worker -> 0x /chat/events & no button that asks for it
    const composer = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'Trigger cut stream' } })
    fireEvent.keyDown(composer, { key: 'Enter' })
    await waitFor(() => expect(chat.container.textContent).toContain('Partial before cut'))
    await new Promise((r) => setTimeout(r, 20))
    expect(seenUrls.some((u) => u.includes('/tool-result'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/chat/events'))).toBe(false)
    expect(chat.queryByRole('button', { name: '전송 상태 확인' })).toBeNull()
    chat.unmount()

    // 3. KeeperHeader: Interrupt Turn IS available for Worker on Operator Keeper while Pause/Delete stay locked
    seenUrls.length = 0
    const activeTurnKeeper = makeRosterKeeper({
      keepalive_running: true,
      status: 'running',
      phase: 'running',
      paused: false,
      active_turn: { lane: 'chat_operation', started_at_unix: 1_700_000_000 },
    })
    const workerHdr = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(workerHdr.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(workerHdr.queryByRole('button', { name: '삭제' })).toBeNull()
    const interruptBtn = workerHdr.getByRole('button', { name: '현재 턴 중단' })
    fireEvent.click(interruptBtn)
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/turn/interrupt'))).toBe(true)
    })
    workerHdr.unmount()

    // Idle booted keeper under Worker exposes Interrupt Turn in overflow menu without Delete
    const idleHdr = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper()} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    fireEvent.click(idleHdr.getByTestId('keeper-actions-menu'))
    expect(idleHdr.getByTestId('keeper-actions-popover').textContent).toContain('현재 턴 중단')
    expect(idleHdr.getByTestId('keeper-actions-popover').textContent).not.toContain('삭제')
    idleHdr.unmount()

    // Player cannot see Interrupt Turn
    authSession.value = makePlayerSession()
    const playerHdr = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(playerHdr.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    playerHdr.unmount()
  })

  it('draws no late frame after the words that the journal had of a cut reply', async () => {
    const rafQueue = new Map<number, FrameRequestCallback>()
    let nextRafId = 1
    const scheduleFrame = vi.spyOn(globalThis, 'requestAnimationFrame').mockImplementation((cb: FrameRequestCallback) => {
      const id = nextRafId++
      rafQueue.set(id, cb)
      return id
    })
    const cancelFrame = vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation((id: number) => {
      rafQueue.delete(id)
    })

    try {
      const encoder = new TextEncoder()
      const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const json = (data: unknown) =>
          new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
        if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
        const exactOperation = url.match(/\/chat\/operations\/([^/?]+)$/)
        if (exactOperation) return json({
          schema: 'masc.keeper_chat_operation.v1',
          operation_id: decodeURIComponent(exactOperation[1]!),
          state: 'Running',
        })
        if (url.includes('/chat/operations')) return json(queuedOperations())
        if (url.includes('/api/v1/keepers/chat/stream')) {
          const { request_id } = JSON.parse(String(init?.body)) as { request_id: string }
          // Emit acceptance and text, then EOF with a scheduled rAF and no run end.
          const sse = [
            runStarted({ operationId: request_id, state: 'Running', queuedCount: 0 }),
            { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial tail', response: { content_generation: 0, stream_scope: 0 } },
          ].map((frame) => `data: ${JSON.stringify(frame)}\n\n`).join('')
          const body = new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(encoder.encode(sse))
              controller.close()
            },
          })
          return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
        }
        if (url.includes('/chat/events')) {
          return json({
            schema: 'masc.keeper_chat_events.v2',
            has_more: false,
            next_since_seq: 1,
            events: [
              { event: { type: 'RUN_STARTED' } },
              { event: { type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial tail recovered', response: { content_generation: 0, stream_scope: 0 } } },
            ],
          })
        }
        return json({ rows: [] })
      })
      vi.stubGlobal('fetch', mockFetch)

      const chat = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      fireEvent.input(input, { target: { value: 'Trigger cut with pending rAF' } })
      fireEvent.keyDown(input, { key: 'Enter' })

      await waitFor(() => expect(chat.container.textContent).toContain('Partial tail recovered'))

      // Fire any leftover rAF callbacks (there should be none for the cut stream).
      for (const cb of [...rafQueue.values()]) {
        cb(performance.now())
      }
      rafQueue.clear()

      expect(chat.container.textContent).toContain('Partial tail recovered')
      expect(chat.container.textContent).not.toContain('Partial tail recoveredPartial tail')
      chat.unmount()
    } finally {
      scheduleFrame.mockRestore()
      cancelFrame.mockRestore()
    }
  })

  it.each(['streamed', 'recovered'] as const)('binds an already open %s reply to its unique stored answer', async (delivery) => {
    const keeper = makeRosterKeeper()
    const encoder = new TextEncoder()
    const turnRef = 'live-evidence#2'
    const batchOperationId = 'op-live-evidence-batch'
    const storedId = 'stored-live-evidence-answer'
    const answerText = 'The answer from this live request'
    const savedAnswerText = 'The answer as recorded in the chat journal'
    const baseline = { id: 'prior', role: 'assistant', content: 'Previous stored answer', ts: 1 }
    const heldHistory: ((messages: object[]) => void)[] = []
    const evidenceReads: { path: string; replyId: string | null }[] = []
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let holdHistory = false
    let memberOperationId: string | undefined
    const frame = (event: object) => encoder.encode(`data: ${JSON.stringify(event)}\n\n`)
    const history = (messages: object[]) => Response.json({ messages: [baseline, ...messages] })
    const settled = (id: string, operationId: string, turn: string, content = id) => ({
      id, role: 'assistant', content, ts: 2, turn_ref: turn,
      delivery_key: { kind: 'operation', operation_id: operationId },
      transcript_slot: { kind: 'terminal_result' },
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start(controller) { observer = controller } }), { headers: observerHeaders })
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        if (!holdHistory) return history([])
        return new Promise<Response>((resolve) => heldHistory.push((messages) => resolve(history(messages))))
      }
      if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      if (url.pathname.includes('/chat/operations/')) return Response.json({
        schema: 'masc.keeper_chat_operation.v1', operation_id: memberOperationId,
        state: 'Succeeded', outcome_ref: turnRef, batch_execution_id: batchOperationId,
      })
      if (url.pathname.endsWith('/chat/events')) return Response.json({
        schema: 'masc.keeper_chat_events.v2', has_more: false, next_since_seq: 1,
        events: [
          { event: { type: 'TEXT_MESSAGE_CONTENT', delta: answerText, response: { content_generation: 0, stream_scope: 0 } } },
          { event: { type: 'RUN_FINISHED' } },
        ],
      })
      if (url.pathname === '/api/v1/keepers/chat/stream') {
        const operationId: string = JSON.parse(String(init?.body)).request_id
        memberOperationId = operationId
        holdHistory = true
        return new Response(new ReadableStream({
          start(controller) {
            if (delivery === 'recovered') {
              controller.enqueue(frame({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial answer' }))
            } else {
              controller.enqueue(frame({
                type: 'CUSTOM', name: 'masc.KEEPER_CHAT_BATCH_BOUND',
                value: { operation_id: operationId, execution_id: batchOperationId },
              }))
              controller.enqueue(frame({
                type: 'CUSTOM', name: 'masc.KEEPER_REPLY_DETAILS',
                value: { reply: answerText, turn_outcome: 'visible_reply', turn_ref: turnRef },
              }))
              controller.enqueue(frame(runFinished()))
            }
            controller.close()
          },
        }), { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.pathname.endsWith('/reply-evidence') || url.pathname.endsWith('/provider-input')) {
        const replyId = url.searchParams.get('reply_id')
        evidenceReads.push({ path: url.pathname, replyId })
        if (replyId !== storedId) return Response.json({}, { status: 404 })
        return Response.json({
          schema: 'masc.keeper-reply-evidence.v1', keeper: keeper.name, reply_id: storedId,
          turn_ref: turnRef, status: 'captured',
          manifest: {
            dashboard_surface: '/api/v1/keepers/:name/provider-input',
            schema: 'masc.provider-input-manifest.v1', keeper: keeper.name,
            trace_id: 'live-evidence', absolute_turn: 2, turn_ref: turnRef,
            runtime_profile: 'local', captured_at: 2, parts: [],
            wire: { phase: 'Pre_dispatch_serialization', capture_id: 'capture-live', provider: 'ollama',
              model: 'model-for-stored-answer', http_codec: 'chat', stream: false, body_bytes: 10,
              body_sha256: 'a'.repeat(64) },
            reply_request: { node_id: 'request-for-stored-answer' },
          },
        })
      }
      return Response.json({ rows: [] })
    }))

    const observerStream = startObserverStream({ autoReconnect: false })
    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    try {
      await chat.findByText(baseline.content)
      await waitFor(() => expect(observerConnected.value).toBe(true))
      const input = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
      fireEvent.input(input, { target: { value: 'Check the current answer' } })
      fireEvent.keyDown(input, { key: 'Enter' })
      await waitFor(() => expect(heldHistory).toHaveLength(1))
      await chat.findByText(answerText, { selector: 'article .kp-msg-body p' })
      const trigger = (text: string) => within(chat.getByText(text, { selector: 'article .kp-msg-body p' }).closest('article')!)
        .getByTestId('chat-reply-evidence')
      const transient = trigger(answerText)
      fireEvent.click(transient)
      const pane = await chat.findByTestId('keeper-reply-evidence')
      await within(pane).findByText('저장된 답변을 확인하는 중…')
      await waitFor(() => expect(document.activeElement).toBe(within(pane).getByRole('heading', { level: 2 })))
      const close = within(pane).getByRole('button', { name: '닫기' })
      close.focus()
      expect(evidenceReads).toEqual([])

      const member = settled('another-answer-on-this-turn', memberOperationId!, turnRef)
      const previous = settled('answer-from-another-turn', batchOperationId, 'live-evidence#1')
      const announceHistory = () => observer!.enqueue(frame({ type: 'keeper_chat_appended', name: keeper.name }))
      await act(async () => heldHistory[0]!([member, previous]))
      await chat.findByText(previous.content)
      expect(evidenceReads).toEqual([])

      const stored = settled(storedId, batchOperationId, turnRef, savedAnswerText)
      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(2))
      const duplicate = settled('duplicate-terminal-answer', batchOperationId, turnRef)
      await act(async () => heldHistory[1]!([member, previous, stored, duplicate]))
      await chat.findByText(duplicate.content)
      expect(evidenceReads).toEqual([])

      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(3))
      await act(async () => heldHistory[2]!([member, previous, stored]))
      await within(pane).findByText('model-for-stored-answer')
      expect(chat.getByTestId('keeper-reply-evidence')).toBe(pane)
      expect(document.activeElement).toBe(close)
      expect(pane.querySelector('blockquote')?.textContent).toBe(savedAnswerText)
      expect(evidenceReads).toEqual([{ path: `/api/v1/keepers/${keeper.name}/reply-evidence`, replyId: storedId }])
      const canonical = trigger(savedAnswerText)
      expect(canonical).not.toBe(transient)
      expect(canonical.getAttribute('aria-expanded')).toBe('true')

      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(4))
      await act(async () => heldHistory[3]!([member, previous]))
      await waitFor(() => expect(canonical.isConnected).toBe(false))
      expect(within(pane).getByText('model-for-stored-answer')).toBeTruthy()
      announceHistory()
      await waitFor(() => expect(heldHistory).toHaveLength(5))
      await act(async () => heldHistory[4]!([member, previous, stored]))
      await chat.findByText(savedAnswerText, { selector: 'article .kp-msg-body p' })
      const replacement = trigger(savedAnswerText)
      expect(replacement.getAttribute('aria-expanded')).toBe('true')
      expect(evidenceReads).toHaveLength(1)
      fireEvent.keyDown(close, { key: 'Escape' })
      expect(chat.queryByTestId('keeper-reply-evidence')).toBeNull()
      expect(document.activeElement).toBe(replacement)
    } finally {
      chat.unmount()
      await finishObserver(observer, observerStream)
    }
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
    let omitAutomaticMemory = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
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
      const turnRef = url.searchParams.get('turn_ref') ?? (replyId === null ? '' : 'trace#2')
      const exactManifest = url.pathname.endsWith('/reply-evidence')
      if (exactManifest || url.pathname.endsWith('/provider-input')) {
        if (exactManifest) observedReplyIds.push(replyId ?? '')
        else observedTurns.push(turnRef)
        const replyEvidence = exactManifest || url.searchParams.get('reply_evidence') === '1'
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
            http_codec: 'chat', stream: false, body_bytes: requestBodyBytes, body_sha256: requestBodySha256,
          },
          parts: [part, automaticContextPart, otherUserPart],
          ...(replyEvidence && turnRef === 'trace#0'
            ? { reply_request: { node_id: 'provider-request-prior' } }
            : {}),
          ...(replyEvidence && turnRef === 'trace#2' ? {
            reply_request: { node_id: 'provider-request-3' },
            ...(exactManifest ? { wire_message_rows: [omitAutomaticMemory ? [0] : [0, 1]] } : {}),
            automatic_memory_digest: {
              part_index: 1,
              snapshot_revision: 23,
              facts: [{ memory_id: automaticMemoryId, fact_version: automaticFactVersion }],
            },
          } : {}),
        }
        if (!exactManifest) return reply(manifest)
        const base = { schema: 'masc.keeper-reply-evidence.v1', keeper: keeper.name, reply_id: replyId, turn_ref: turnRef }
        return reply(replyId === 'new'
          ? { ...base, status: 'captured', manifest }
          : { ...base, status: 'storage_failed' })
      }
      if (url.pathname.endsWith('/reply-evidence/part') || url.pathname.endsWith('/provider-input/part')) {
        const index = Number(url.searchParams.get('index'))
        readParts.push({ replyId, turnRef, index })
        const content = {
          dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
          schema: 'masc.provider-input-part.v1',
          keeper: keeper.name, turn_ref: turnRef,
          ...(index === automaticContextPart.index
            ? { part: automaticContextPart, text: automaticContextText }
            : { part, text }),
        }
        if (!url.pathname.endsWith('/reply-evidence/part')) return reply(content)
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
      if (url.pathname.endsWith('/turn-records') && turnRef === 'trace#1') {
        exactTurnReads.push(turnRef)
        return reply({
          keeper: keeper.name, turn_ref: turnRef, source: 'turn_record', count: 1, skipped_rows: 0,
          entries: [{
            diff_vs_prev: null,
            record: {
              ...sourceTurn, keeper: keeper.name, trace_id: 'trace', absolute_turn: 1, turn_ref: turnRef,
              usage_scope: 'per_request', input_tokens: 100_000, output_tokens: 1_000,
              cache_read_input_tokens: 85_000, cache_creation_input_tokens: undefined,
            },
          }],
        })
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
    const memory = within(confirmed).getByRole('region', { name: '모델 입력에 포함된 기억' })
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
    expect(document.activeElement).toBe(wireRow)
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
      expect(chat.container.textContent).toContain('프롬프트 캐시 (4구간) · #1')
    })
    chat.unmount()

    omitAutomaticMemory = true
    const omittedChat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click((await omittedChat.findAllByTestId('chat-reply-evidence')).at(-1)!)
    const omitted = within(await omittedChat.findByTestId('keeper-reply-evidence-confirmed'))
    expect(omitted.queryByRole('region', { name: '모델 입력에 포함된 기억' })).toBeNull()
    const archivedAutomatic = omitted.getByRole('button', { name: '요청 메시지에서 제외된 자동 기억 1개 · 입력 02 열기' })
    fireEvent.click(archivedAutomatic)
    const omittedPart = (await omitted.findAllByTestId('keeper-prompt-part'))[1]!
    await within(omittedPart).findByText('요청 메시지에 포함되지 않음')
    expect(within(omittedPart).queryByRole('button', { name: '자동 기억 형성 보기' })).toBeNull()
    await within(omittedPart).findByText(automaticContext)
    omittedChat.unmount()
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
          keeper: keeper.name,
          turn_ref: 'trace-c#2',
          trace_id: 'trace-c',
          absolute_turn: 2,
          ts: ts2,
          usage_scope: 'turn_total',
          input_provenance: 'measured_request',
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
    let oldestOutsideWindow = false
    let oldestRetained = true
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedEndpoints.push(url)
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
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
        const exactTurnRef = new URL(url, 'http://localhost').searchParams.get('turn_ref')
        if (exactTurnRef === 'trace-c#1') {
          if (!oldestRetained) return json({ error: { message: 'Turn record absent' } }, 404)
          return json({
            keeper: keeper.name, turn_ref: exactTurnRef, source: 'turn_record',
            count: 1, skipped_rows: 0, entries: [entries[2]],
          })
        }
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
    expect(chat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')).toHaveLength(0)
    fireEvent.click(chat.getByTestId('chat-display-menu'))
    fireEvent.click(await chat.findByTestId('chat-toggle-cache-hit'))
    await waitFor(() => {
      const pills = [...chat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')]
      expect(pills).toHaveLength(2)
      expect(pills[0]!.textContent?.trim()).toBe('Cache 85%')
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
      expect(chat.container.textContent).toContain('프롬프트 캐시 (4구간) · #1')
    })
    expect(requestedEndpoints).toContain(`/api/v1/keepers/${encodeURIComponent(keeper.name)}/turn-records?turn_ref=trace-c%231`)
    expect(requestedEndpoints.some((u) => u.includes('/tool-calls') || u.includes('/raw-traces'))).toBe(false)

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
      expect(workerChat.container.textContent).toContain('프롬프트 캐시 (4구간) · #1')
    })
    oldestRetained = false
    fireEvent.click(workerChat.container.querySelectorAll('[data-testid="chat-turn-cache-hit"]')[0]!)
    await waitFor(() => {
      expect(workerChat.container.textContent).toContain('선택한 턴 기록이 없습니다')
      expect(workerChat.container.textContent).not.toContain('프롬프트 캐시 (4구간) · #')
    })
    workerChat.unmount()
  })

  it('fails closed in Relay decoders for tool approval modes, tool stats, and linked tasks on unknown enums, unions, or keeper mismatch', () => {
    // 1. decodeToolApprovalModes
    expect(decodeToolApprovalModes({
      defaultMode: 'AUTO',
      overrides: [{ keeper: 'luna', mode: 'YOLO' }],
      restoreError: null,
    })).toEqual({
      ok: true,
      value: { defaultMode: 'auto', overrides: { luna: 'yolo' }, restoreError: null },
    })
    expect(decodeToolApprovalModes({
      defaultMode: 'FUTURE_MODE' as '%future added value',
      overrides: [],
      restoreError: null,
    }).ok).toBe(false)
    expect(decodeToolApprovalModes({
      defaultMode: 'AUTO',
      overrides: [{ keeper: 'luna', mode: 'FUTURE_MODE' as '%future added value' }],
      restoreError: null,
    }).ok).toBe(false)

    // 2. decodeKeeperLinkedTasks
    const unknownUnion = decodeKeeperLinkedTasks({ __typename: '%other' }, 'luna')
    expect(unknownUnion.ok).toBe(false)
    if (!unknownUnion.ok) expect(unknownUnion.error.kind).toBe('decode')

    const unknownLifecycle = decodeKeeperLinkedTasks({
      __typename: 'TasksSnapshot',
      backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
      currentTasks: [{
        id: 'Task:t1',
        taskId: 't1',
        title: 'Task 1',
        priority: 1,
        goalId: null,
        lastTransitionAt: '2026-12-15T00:00:00Z',
        lifecycle: { __typename: '%other' },
      }],
    }, 'luna')
    expect(unknownLifecycle.ok).toBe(false)
    if (!unknownLifecycle.ok) expect(unknownLifecycle.error.kind).toBe('decode')

    const scoped = decodeKeeperLinkedTasks({
      __typename: 'TasksSnapshot',
      backlog: { todo: 2, claimed: 1, inProgress: 3, awaitingVerification: 0, done: 19, cancelled: 0 },
      currentTasks: [{
        id: 'Task:t1',
        taskId: 't1',
        title: 'Task 1',
        priority: 1,
        goalId: 'g-1',
        lastTransitionAt: '2026-12-15T00:00:00Z',
        lifecycle: { __typename: 'TaskClaimed', assigneeName: 'luna' },
      }],
    }, 'luna')
    expect(scoped).toEqual({
      ok: true,
      value: {
        tasks: [{ id: 't1', title: 'Task 1', status: 'Claimed', priority: 1, goal_id: 'g-1', updated_at: '2026-12-15T00:00:00Z' }],
        workspaceScope: { total: 25, shown: 1 },
        retained: null,
      },
    })
  })
})
