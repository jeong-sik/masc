import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { runFinished, runStarted, turnStarted } from '../../test-support/keeper-run-frames'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor, cleanup } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resetObserverStateForTests } from '../../core/observer'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { releaseAllViewStreams } from '../../core/view-stream-slot'
import {
  DEFAULT_CHAT_BLOCK_PREFS,
  dedupeHistoryToolRows,
  extractDelegateCardInfo,
  findToolCallIndex,
  formatNativeCompletionSummary,
  formatNativeProgressLabel,
  formatTurnActivityLabel,
  formatTurnLaneLabel,
  formatWaitingSourceLabel,
  groupTranscriptEntries,
  mergeHistoryPage,
  parseChatMessageBlocks,
  shouldRenderChatEntry,
  summarizePayloadLine,
  summarizeToolHistogram,
  upsertStreamToolCall,
} from './chat-blocks'
import { createAssistantStream } from './chat-assistant-stream'
import { hasSettledOperation } from './chat-receipts'
import { decodeHistoryRow, fetchKeeperChatHistoryPageApi } from './chat-history-api'
import { streamKeeperChat } from './chat-stream'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import { parseKeeperLiveObserverEvent } from './keeper-observer-events'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import { fetchKeeperWaitingInventoryApi } from './keeper-waiting-inventory-api'
import { screenShortSide, viewportHeight, viewportWidth } from '../../shell/shell-state'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { previewForObservedTurn, retainTurnPreview, type ReceivedTurnPreview } from './chat-turn-progress'
import type { ChatTranscriptEntry, KeeperActiveTurn, KeeperRosterItem } from './types'
import { toolApprovalRequested, toolApprovalSettled, toolResultReady, toolStarted } from './chat-live-tools'

describe('owner-scoped turn progress', () => {
  const sample = (ownerKey: string, revision: number, receivedAt: number): ReceivedTurnPreview => ({
    ownerKey, receivedAt, live: true,
    preview: { status_text: ownerKey, activity: 'streaming', open_activities: null, preparation: null, work_context: null, text_tail: '', last_tool: null,
      last_failure: null, runtime_id: null, revision, updated_at_unix: receivedAt / 1000 },
  })
  const turn = (ownerKey: string, through: number): KeeperActiveTurn => ({
    lane: 'chat', owner_key: ownerKey, preview_observed_through: through,
    started_at_unix: 5,
  })
  it('keeps both the displayed preview and the next owner received ahead of its HTTP snapshot', () => {
    const a = sample('A', 3, 10)
    const b = sample('B', 11, 20)
    let seen = retainTurnPreview([], 'A', a)
    seen = retainTurnPreview(seen, 'A', b)
    expect(previewForObservedTurn(seen, turn('A', 1), 30)).toBe(a)
    expect(previewForObservedTurn(seen, turn('B', 10), 30)).toBe(b)
    seen = retainTurnPreview(seen, 'B', sample('A', 4, 40))
    expect(previewForObservedTurn(seen, turn('B', 10), 30)).toBe(b)
    expect(previewForObservedTurn(seen, turn('B', 11), 30)).toBeUndefined()
    expect(previewForObservedTurn(seen, null, 41)).toBeUndefined()
  })
  it('does not renew stale evidence from a duplicate or retired revision', () => {
    const stale = { ...sample('A', 3, 10), live: false }
    const seen = [stale]
    expect(retainTurnPreview(seen, 'A', sample('A', 3, 15))).toBe(seen)
    expect(retainTurnPreview(seen, 'A', sample('A', 2, 30))).toBe(seen)
    expect(previewForObservedTurn(seen, null, 9)).toBe(stale)
    expect(retainTurnPreview(seen, 'A', sample('A', 4, 40))[0]?.live).toBe(true)
  })
  it('drops the first late frame of a retired owner and retains the next preview', () => {
    const retired = new Set(['A'])
    const late = sample('A', 1, 20)
    const next = sample('B', 6, 25)
    const seen = retainTurnPreview([], null, late, retired)
    expect(seen).toEqual([])
    const pending = retainTurnPreview(seen, null, next, retired)
    expect(retainTurnPreview(pending, null, late, retired)).toBe(pending)
    expect(previewForObservedTurn([late, next], null, 10, retired)).toBe(next)
    expect(previewForObservedTurn(pending, turn('B', 5), 30, retired)).toBe(next)
  })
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
    context_ratio: 0.42,
    context_tokens: 84_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 12,
    candle_balance_milli: '5000',
    portrait_equipment: null,
    chat_control_token: 'ctrl-tok-1',
    active_turn: null,
    ...overrides,
  }
}

describe('summarizePayloadLine', () => {
  it('reads a JSON payload as name-value fields and anything else as text', () => {
    expect(summarizePayloadLine('{"command":"ls -l /tmp"}')).toBe('command ls -l /tmp')
    expect(summarizePayloadLine('{\n  "argv": [\n    "cat",\n    "/a b"\n  ]\n}')).toBe('argv cat /a b')
    expect(summarizePayloadLine('{"ok":true,"status":{"kind":"exit","code":0},"stdout":"done\\n"}'))
      .toBe('ok true · status kind exit, code 0 · stdout done')
    expect(summarizePayloadLine('{"id":12345678901234567890}')).toBe('id 12345678901234567890')
    expect(summarizePayloadLine('[{"id":1},{"id":2}]')).toBe('id 1 id 2')
    // Not JSON, broken JSON and an empty object stay as their text.
    expect(summarizePayloadLine('plain   text')).toBe('plain text')
    expect(summarizePayloadLine('{"pad":"xx","nested":')).toBe('{"pad":"xx","nested":')
    expect(summarizePayloadLine('{}')).toBe('{}')
    expect(summarizePayloadLine(`{"query":"${'q'.repeat(40)}"}`, 20)).toBe(`query ${'q'.repeat(13)}…`)
  })
})

describe('Chat Blocks & History Decoding — Empty Tool Toggle & Blocks Wire Parity', () => {
  it('preserves raw argument JSON from persisted role=tool rows instead of rendering an empty toggle body', () => {
    const row = decodeHistoryRow({
      id: 'msg-tool-1',
      role: 'tool',
      content: JSON.stringify({ path: 'lib/keeper/keeper_chat_store.ml', start_line: 1 }),
      ts: 1_700_000_001,
      tool_call_name: 'Read',
      execution_id: 'exec-read-42',
    })
    expect(row).not.toBeNull()
    expect(row!.executionId).toBe('exec-read-42')

    const parsed = parseChatMessageBlocks(row!)
    expect(parsed.toolBlocks).toHaveLength(1)
    expect(parsed.toolBlocks[0]!.name).toBe('Read')
    expect(parsed.toolBlocks[0]!.executionId).toBe('exec-read-42')
    expect(parsed.toolBlocks[0]!.args).toContain('"path": "lib/keeper/keeper_chat_store.ml"')
    expect(parsed.bodyText).toBe('')
  })

  it('extracts <think> blocks alongside <thinking>/<thought> into thinkingText so Thinking toggle controls them', () => {
    const parsed = parseChatMessageBlocks({
      id: 'msg-think-1',
      role: 'assistant',
      content: '<think>\nCheck the failing assertion first.\n</think>\n\nFixed the edge case.',
      ts: 1_700_000_003,
    })
    expect(parsed.thinkingText).toBe('Check the failing assertion first.')
    expect(parsed.bodyText).toBe('Fixed the edge case.')
  })

  it('preserves full role=tool input parameters including input/output/status keys without hijacking result or status', () => {
    const row = decodeHistoryRow({
      id: 'msg-delegate-1',
      role: 'tool',
      content: JSON.stringify({
        command: 'cp a b',
        input: 'src.txt',
        output: 'dst.txt',
        status: 'draft',
      }),
      ts: 1_700_000_002,
      tool_call_name: 'Execute',
      execution_id: 'exec-exec-99',
    })
    const parsed = parseChatMessageBlocks(row!)
    expect(parsed.toolBlocks).toHaveLength(1)
    expect(parsed.toolBlocks[0]!.args).toContain('"command": "cp a b"')
    expect(parsed.toolBlocks[0]!.args).toContain('"input": "src.txt"')
    expect(parsed.toolBlocks[0]!.args).toContain('"output": "dst.txt"')
    // Must NOT mislabel input parameter `output` as `result` or `status` as tool execution status
    expect(parsed.toolBlocks[0]!.result).toBeUndefined()
    expect(parsed.toolBlocks[0]!.status).toBeUndefined()
    expect(parsed.toolBlocks[0]!.executionId).toBe('exec-exec-99')
  })

  it('decodes server blocks (thinking + trace think/reason/tool) and autonomous_turn markers from history rows', () => {
    const row = decodeHistoryRow({
      id: 'msg-asst-1',
      role: 'assistant',
      content: 'Checked the repo.',
      ts: 1_700_000_010,
      turn_ref: 'tr-1#7',
      blocks: [
        { t: 'thinking', content: 'First inspect README and status.' },
        {
          t: 'trace',
          trace: [
            { kind: 'think', text: 'Need exact line numbers.' },
            { kind: 'reason', text: 'Plan verified', detail: 'Two files to inspect.' },
            {
              kind: 'tool',
              name: 'Grep',
              tool_call_id: 'tc-grep-1',
              execution_id: 'exec-grep-1',
              status: 'ok',
              dur: '42ms',
              args: { pattern: 'TOOL_CALL_END' },
              result: { matches: 3 },
            },
          ],
        },
      ],
    })
    expect(row).not.toBeNull()
    expect(row!.thinking).toContain('First inspect README and status.')
    expect(row!.thinking).toContain('Need exact line numbers.')
    expect(row!.thinking).toContain('Plan verified')
    expect(row!.toolCalls).toHaveLength(1)
    expect(row!.toolCalls![0]).toMatchObject({
      id: 'tc-grep-1',
      executionId: 'exec-grep-1',
      name: 'Grep',
      status: 'completed',
      duration: '42ms',
    })
    expect(row!.toolCalls![0]!.args).toContain('"pattern": "TOOL_CALL_END"')
    expect(row!.toolCalls![0]!.result).toContain('"matches": 3')

    // Withheld thinking has nothing to show: a reply with only that has no
    // thinking, and one with some text keeps the text alone.
    const withheld = [
      { t: 'thinking', redacted: true },
      { t: 'trace', trace: [{ kind: 'think', content_withheld: true }] },
    ]
    const hidden = decodeHistoryRow({ id: 'msg-asst-2', role: 'assistant', content: 'Done.', ts: 1_700_000_020, blocks: withheld })
    expect(hidden!.thinking).toBeUndefined()
    const mixed = decodeHistoryRow({
      id: 'msg-asst-3', role: 'assistant', content: 'Done.', ts: 1_700_000_030,
      blocks: [...withheld, { t: 'thinking', content: 'Read the diff first.' }],
    })
    expect(mixed!.thinking).toBe('Read the diff first.')

    const autoRow = decodeHistoryRow({
      id: 'autonomous:turn-7',
      role: 'assistant',
      content: 'Completed scheduled audit.',
      ts: 1_700_000_020,
      autonomous_turn: { turn_id: 'turn-7' },
    })
    expect(autoRow!.autonomousTurn).toBe(true)
    expect(autoRow!.kind).toBe('autonomous')
  })

  it('matches parallel tool calls cleanly by (toolStreamScope, toolCallBlockIndex) without cross-contamination', () => {
    let list = upsertStreamToolCall(
      undefined,
      { streamKey: 'occ:0:0' },
      (c) => c,
      () => ({ streamKey: 'occ:0:0', name: 'Read', status: 'running' }),
    )
    list = upsertStreamToolCall(
      list,
      { streamKey: 'occ:0:1' },
      (c) => c,
      () => ({ streamKey: 'occ:0:1', name: 'Grep', status: 'running' }),
    )
    // Args arriving out of order for block 0 without toolCallId must NOT mutate block 1
    list = upsertStreamToolCall(
      list,
      { streamKey: 'occ:0:0' },
      (c) => ({ ...c, args: '{"path":"a.ml"}' }),
    )
    expect(findToolCallIndex(list, { streamKey: 'occ:0:0' })).toBe(0)
    expect(findToolCallIndex(list, { streamKey: 'occ:0:1' })).toBe(1)
    expect(list[0]!.args).toBe('{"path":"a.ml"}')
    expect(list[1]!.args).toBeUndefined()

    // Cross-scope collision guard: sequential provider toolCallId `call_0` in stream_scope 1 must NOT overwrite scope 0
    let scoped = upsertStreamToolCall(
      undefined,
      { toolCallId: 'call_0', streamKey: 'occ:0:0' },
      (c) => c,
      () => ({ id: 'call_0', streamKey: 'occ:0:0', name: 'Read', status: 'completed' }),
    )
    scoped = upsertStreamToolCall(
      scoped,
      { toolCallId: 'call_0', streamKey: 'occ:1:0' },
      (c) => ({ ...c, name: 'Grep', status: 'running' }),
      () => ({ id: 'call_0', streamKey: 'occ:1:0', name: 'Grep', status: 'running' }),
    )
    expect(scoped).toHaveLength(2)
    expect(scoped[0]!.name).toBe('Read')
    expect(scoped[1]!.name).toBe('Grep')

    // Without streamKey (attachment events), reverse-scan prefers in-flight Round 2 over completed Round 1
    expect(findToolCallIndex(scoped, { toolCallId: 'call_0' })).toBe(1)
  })

  it('formats native tool progress and completion payloads cleanly', () => {
    expect(formatNativeProgressLabel({ kind: 'heartbeat_reported', elapsed_seconds: 12 })).toBe('실행 중 (12s)')
    expect(formatNativeProgressLabel({ kind: 'output_observed', byte_count: 2048 })).toBe('출력 2,048B')
    expect(formatNativeProgressLabel({ kind: 'message_reported', message: 'Searching docs' })).toBe('Searching docs')
    expect(
      formatNativeCompletionSummary({ kind: 'result_received', is_error: true, exit_code: 1 }),
    ).toEqual({ status: 'error', summary: 'exit 1' })
    expect(
      formatNativeCompletionSummary({ kind: 'completion_reported', exit_code: 0 }),
    ).toEqual({ status: 'completed', summary: 'exit 0' })
  })

  it('deduplicates cross-row role=tool entries against assistant blocks[].trace tool steps sharing execution_id', async () => {
    const toolRow = decodeHistoryRow({
      id: 'msg-tool-dup',
      role: 'tool',
      content: JSON.stringify({ path: 'lib/foo.ml', start_line: 10 }),
      ts: 1_700_000_050,
      tool_call_name: 'Read',
      execution_id: 'exec-shared-1',
    })!
    const assistantRow = decodeHistoryRow({
      id: 'msg-asst-dup',
      role: 'assistant',
      content: 'Read foo.ml and verified the guard.',
      ts: 1_700_000_051,
      blocks: [
        {
          t: 'trace',
          trace: [
            {
              kind: 'tool',
              name: 'Read',
              execution_id: 'exec-shared-1',
              status: 'ok',
              dur: '18ms',
            },
          ],
        },
      ],
    })!
    const standaloneToolRow = decodeHistoryRow({
      id: 'msg-tool-standalone',
      role: 'tool',
      content: JSON.stringify({ pattern: 'keep_me' }),
      ts: 1_700_000_052,
      tool_call_name: 'Grep',
      execution_id: 'exec-standalone-2',
    })!

    const deduped = dedupeHistoryToolRows([toolRow, assistantRow, standaloneToolRow])
    expect(deduped.map((e) => e.id)).toEqual(['msg-asst-dup', 'msg-tool-standalone'])
    expect(deduped[0]!.toolCalls).toHaveLength(1)
    expect(deduped[0]!.toolCalls![0]).toMatchObject({
      executionId: 'exec-shared-1',
      name: 'Read',
      status: 'completed',
      duration: '18ms',
    })
    // Args omitted from the trace step were enriched from the suppressed role=tool row
    expect(deduped[0]!.toolCalls![0]!.args).toContain('"path": "lib/foo.ml"')

    // Also verify fetchKeeperChatHistoryPageApi applies the same cross-row deduplication end-to-end
    const mockFetch = vi.fn(async () =>
      new Response(
        JSON.stringify({
          messages: [
            {
              id: 'msg-tool-dup',
              role: 'tool',
              content: JSON.stringify({ path: 'lib/foo.ml' }),
              ts: 1_700_000_050,
              tool_call_name: 'Read',
              execution_id: 'exec-shared-1',
            },
            {
              id: 'msg-asst-dup',
              role: 'assistant',
              content: 'Checked.',
              ts: 1_700_000_051,
              blocks: [
                {
                  t: 'trace',
                  trace: [
                    { kind: 'tool', name: 'Read', execution_id: 'exec-shared-1', status: 'ok' },
                  ],
                },
              ],
            },
          ],
          has_more: false,
          next_cursor: null,
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    vi.stubGlobal('fetch', mockFetch)
    try {
      const pageRes = await fetchKeeperChatHistoryPageApi('code-reviewer-sister', undefined, 40)
      expect(pageRes.ok).toBe(true)
      if (pageRes.ok) {
        expect(pageRes.value.messages).toHaveLength(1)
        expect(pageRes.value.messages[0]!.id).toBe('msg-asst-dup')
        expect(pageRes.value.messages[0]!.toolCalls).toHaveLength(1)
        expect(pageRes.value.messages[0]!.toolCalls![0]!.args).toContain('"path": "lib/foo.ml"')
      }
    } finally {
      vi.restoreAllMocks()
    }
  })

  it('hides a fleet broadcast copied into the Keeper history until the broadcast toggle shows it', () => {
    const row = decodeHistoryRow({
      id: 'msg-broadcast',
      role: 'user',
      content: '배포 끝났어요',
      ts: 1_700_000_061,
      surface: 'broadcast',
    })!
    const parsed = parseChatMessageBlocks(row)
    expect(shouldRenderChatEntry(row, parsed, DEFAULT_CHAT_BLOCK_PREFS)).toBe(false)
    expect(shouldRenderChatEntry(row, parsed, { ...DEFAULT_CHAT_BLOCK_PREFS, broadcast: 'shown' })).toBe(true)

    // "@beta ..." is written only into beta, with beta in mentions; beta's
    // next turn answers it, so the default display keeps it.
    const addressed = decodeHistoryRow({
      id: 'msg-broadcast-to-beta',
      role: 'user',
      content: '@beta 배포 끝났어요',
      ts: 1_700_000_062,
      surface: 'broadcast',
      mentions: ['beta'],
    })!
    expect(addressed.mentions).toEqual(['beta'])
    expect(shouldRenderChatEntry(addressed, parseChatMessageBlocks(addressed), DEFAULT_CHAT_BLOCK_PREFS)).toBe(true)
  })

  it('hides completely empty non-streaming entries without error detail via shouldRenderChatEntry', () => {
    const emptyRow = decodeHistoryRow({
      id: 'msg-empty',
      role: 'assistant',
      content: '   ',
      ts: 1_700_000_060,
    })!
    const parsed = parseChatMessageBlocks(emptyRow)
    expect(shouldRenderChatEntry(emptyRow, parsed, DEFAULT_CHAT_BLOCK_PREFS)).toBe(false)
    expect(
      shouldRenderChatEntry({ ...emptyRow, deliveryState: 'Streaming' }, parsed, DEFAULT_CHAT_BLOCK_PREFS),
    ).toBe(true)
    expect(
      shouldRenderChatEntry({ ...emptyRow, errorDetail: 'stream cut' }, parsed, DEFAULT_CHAT_BLOCK_PREFS),
    ).toBe(true)
  })

  it('drops a history row that is not an object or has no id, and the page read keeps the rest', async () => {
    const row = { role: 'assistant', content: 'visible', ts: 1_700_000_070 }
    expect(decodeHistoryRow({ ...row, id: 'msg-kept' })?.id).toBe('msg-kept')
    expect(decodeHistoryRow(row)).toBeNull()
    expect(decodeHistoryRow({ ...row, id: '  ' })).toBeNull()
    expect(decodeHistoryRow(null)).toBeNull()

    // The page read filters the dropped rows out instead of failing.
    const mockFetch = vi.fn(async () =>
      new Response(
        JSON.stringify({
          messages: [null, row, { ...row, id: '  ' }, { ...row, id: 'msg-kept' }],
          has_more: false,
          next_cursor: null,
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    // vi.restoreAllMocks does not undo vi.stubGlobal, and vi.unstubAllGlobals
    // would also drop the fetch the setup file installs. Put back what was there.
    const previousFetch = globalThis.fetch
    vi.stubGlobal('fetch', mockFetch)
    try {
      const pageRes = await fetchKeeperChatHistoryPageApi('history-reader', undefined, 40)
      expect(pageRes.ok).toBe(true)
      if (pageRes.ok) {
        expect(pageRes.value.messages.map((m) => m.id)).toEqual(['msg-kept'])
      }
    } finally {
      vi.stubGlobal('fetch', previousFetch)
    }
  })

  it('asks the server to leave out unaddressed broadcasts and reads how many it left out', async () => {
    const urls: string[] = []
    const pageBody = (omitted: unknown) => JSON.stringify({
      messages: [{ id: 'msg-1', role: 'user', content: 'hello', ts: 1 }],
      has_more: true,
      next_cursor: 'c-1',
      ...(omitted === undefined ? {} : { omitted_broadcasts: omitted }),
    })
    let omitted: unknown = 37
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      urls.push(String(input))
      return new Response(pageBody(omitted), { status: 200, headers: { 'Content-Type': 'application/json' } })
    })
    const previousFetch = globalThis.fetch
    vi.stubGlobal('fetch', mockFetch)
    try {
      const hidden = await fetchKeeperChatHistoryPageApi('history-reader', undefined, 40, undefined, 'hidden')
      expect(new URL(urls[0]!, 'http://x').searchParams.get('broadcasts')).toBe('hidden')
      expect(hidden.ok && hidden.value.omittedBroadcasts).toBe(37)

      omitted = undefined
      const shown = await fetchKeeperChatHistoryPageApi('history-reader', undefined, 40, undefined, 'shown')
      expect(new URL(urls[1]!, 'http://x').searchParams.has('broadcasts')).toBe(false)
      expect(shown.ok && shown.value.omittedBroadcasts).toBe(0)

      omitted = 'many'
      const malformed = await fetchKeeperChatHistoryPageApi('history-reader', undefined, 40, undefined, 'hidden')
      expect(malformed.ok).toBe(false)
    } finally {
      vi.stubGlobal('fetch', previousFetch)
    }
  })
})

describe('Keepers AG-UI Live Stream & On-Demand Tool Result Hydration', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it('parses thinking snapshot, parallel tool snapshots, tool end, result ready, and native tool events in streamKeeperChat', async () => {
    const frames = [
      { type: 'CUSTOM', name: 'masc.KEEPER_MODEL_CONTENT_ACTIVITY', value: { channel: 'thinking' } },
      { type: 'CUSTOM', name: 'masc.KEEPER_THINKING_SNAPSHOT', value: { index: 0, snapshot: 'Thinking via snapshot', response: { content_generation: 0, stream_scope: 1 } } },
      { type: 'TOOL_CALL_START', toolCallName: 'Read', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
      { type: 'TOOL_CALL_START', toolCallName: 'Grep', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 1 } } },
      { type: 'TOOL_CALL_ARGS', delta: '{"path":', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
      // A provider snapshot that rewrites the text comes as a masc CUSTOM.
      { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED', value: { threadId: 'keeper:code-reviewer-sister', toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'keeper-tool-keeper-operation-run-op-stream-1-0-0-0', snapshot: '{"path":"a.ts"}' } },
      { type: 'TOOL_CALL_ARGS', delta: '{"pattern":"foo"}', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 1 } } },
      { type: 'TOOL_CALL_END', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
      { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: { toolStreamScope: 0, toolCallBlockIndex: 0, executionId: 'exec-0' } },
      { type: 'CUSTOM', name: 'masc.KEEPER_NATIVE_TOOL_START', value: { toolStreamScope: 0, toolCallBlockIndex: 2, toolCallName: 'web_search' } },
      { type: 'CUSTOM', name: 'masc.KEEPER_NATIVE_TOOL_PROGRESS', value: { toolStreamScope: 0, toolCallBlockIndex: 2, toolCallName: 'web_search', progress: { kind: 'heartbeat_reported', elapsed_seconds: 5 } } },
      { type: 'CUSTOM', name: 'masc.KEEPER_NATIVE_TOOL_END', value: { toolStreamScope: 0, toolCallBlockIndex: 2, toolCallName: 'web_search', completion: { kind: 'completion_reported', exit_code: 0 } } },
      { type: 'TEXT_MESSAGE_CONTENT', delta: 'Done.' },
      runFinished(),
    ]
    const sse = frames.map((f) => `data: ${JSON.stringify(f)}\n\n`).join('')
    const mockFetch = vi.fn(async () => new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }))

    const seen: string[] = []
    const res = await streamKeeperChat({
      keeper: 'code-reviewer-sister',
      message: 'Check files',
      operationId: 'op-stream-1',
      mode: { kind: 'queue' },
      fetchImpl: mockFetch as unknown as typeof fetch,
      callbacks: {
        onModelActivity: () => seen.push('activity'),
        onThinkingSnapshot: (snap, idx) => seen.push(`think-snap:${idx}:${snap}`),
        onToolStart: (name, _id, key) => seen.push(`tool-start:${name}:${key}`),
        onToolArgsSnapshot: (_id, snap, key) => seen.push(`args-snap:${key}:${snap}`),
        onToolArgsDelta: (_id, delta, key) => seen.push(`args-delta:${key}:${delta}`),
        onToolEnd: (_id, key) => seen.push(`tool-end:${key}`),
        onToolResultReady: (info) => seen.push(`result-ready:${info.streamKey}:${info.executionId}`),
        onNativeToolProgress: (info) => seen.push(`native-prog:${info.streamKey}:${info.progressLabel}`),
        onNativeToolEnd: (info) => seen.push(`native-end:${info.streamKey}:${info.status}`),
        onTextDelta: (d) => seen.push(`text:${d}`),
        onFinished: () => seen.push('finished'),
      },
    })

    expect(res).toEqual({ terminal: true, error: null })
    expect(seen).toEqual([
      'activity',
      'think-snap:0:1:0:Thinking via snapshot',
      'tool-start:Read:occ:0:0',
      'tool-start:Grep:occ:0:1',
      'args-delta:occ:0:0:{"path":',
      'args-snap:occ:0:0:{"path":"a.ts"}',
      'args-delta:occ:0:1:{"pattern":"foo"}',
      'tool-end:occ:0:0',
      'result-ready:occ:0:0:exec-0',
      'tool-start:web_search:native:occ:0:2',
      'native-prog:native:occ:0:2:실행 중 (5s)',
      'native-end:native:occ:0:2:completed',
      'text:Done.',
      'finished',
    ])
  })

  it('keeps MASC and native tool calls with identical occurrence indices distinct and honors isError on KEEPER_TOOL_RESULT_READY', async () => {
    const frames = [
      { type: 'TOOL_CALL_START', toolCallId: 'keeper-tool-op-collision-1-0-0-0', toolCallName: 'Execute', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0, providerToolCallId: 'call_0' } } },
      { type: 'CUSTOM', name: 'masc.KEEPER_NATIVE_TOOL_START', value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'call_0', toolCallName: 'web_search' } },
      { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'call_0', executionId: 'exec-err-1', isError: true } },
      { type: 'CUSTOM', name: 'masc.KEEPER_NATIVE_TOOL_END', value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'call_0', toolCallName: 'web_search', completion: { kind: 'completion_reported', exit_code: 0 } } },
      runFinished(),
    ]
    const sse = frames.map((f) => `data: ${JSON.stringify(f)}\n\n`).join('')
    const mockFetch = vi.fn(async () => new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }))

    const starts: Array<{ name: string; id?: string; key?: string }> = []
    const ready: Array<{ key?: string; isError?: boolean }> = []
    const nativeEnds: Array<{ id?: string; key?: string; status: string }> = []
    await streamKeeperChat({
      keeper: 'code-reviewer-sister',
      message: 'Check collision',
      operationId: 'op-collision-1',
      mode: { kind: 'queue' },
      fetchImpl: mockFetch as unknown as typeof fetch,
      callbacks: {
        onToolStart: (name, id, key) => starts.push({ name, id, key }),
        onToolResultReady: (info) => ready.push({ key: info.streamKey, isError: info.isError }),
        onNativeToolEnd: (info) => nativeEnds.push({ id: info.toolCallId, key: info.streamKey, status: info.status }),
      },
    })

    expect(starts).toEqual([
      { name: 'Execute', id: 'call_0', key: 'occ:0:0' },
      { name: 'web_search', id: 'native:call_0', key: 'native:occ:0:0' },
    ])
    expect(ready).toEqual([{ key: 'occ:0:0', isError: true }])
    expect(nativeEnds).toEqual([{ id: 'native:call_0', key: 'native:occ:0:0', status: 'completed' }])
  })

  it('hydrates live KEEPER_TOOL_RESULT_READY and persisted role=tool cards on toggle via /tool-result', async () => {
    const requestedUrls: string[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url.includes('/chat/history/page')) {
        return new Response(
          JSON.stringify({
            messages: [
              {
                id: 'hist-tool-1',
                role: 'tool',
                content: JSON.stringify({ path: 'README.md' }),
                ts: 1_700_000_000,
                tool_call_name: 'Read',
                execution_id: 'exec-hist-1',
              },
            ],
            has_more: false,
            next_cursor: null,
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/chat/operations')) {
        return new Response(JSON.stringify({
          schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [],
        }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/tool-result')) {
        const execId = new URL(url, 'http://localhost').searchParams.get('execution_id')
        return new Response(
          JSON.stringify({
            keeper: 'code-reviewer-sister',
            execution_id: execId,
            state: 'page',
            source_id: 'src-1',
            body_sha256: 'abc',
            recorded_bytes: 18,
            is_error: false,
            page: {
              offset: 0,
              next_offset: 18,
              total_bytes: 18,
              eof: true,
              content: execId === 'exec-hist-1' ? '{"lines": 120}' : 'live tool stdout',
              encoding: 'utf-8',
            },
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const frames = [
          { type: 'CUSTOM', name: 'masc.KEEPER_THINKING_SNAPSHOT', value: { index: 0, snapshot: 'Inspecting live status', response: { content_generation: 0, stream_scope: 0 } } },
          { type: 'TOOL_CALL_START', toolCallName: 'Execute', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
          { type: 'TOOL_CALL_ARGS', delta: '{"command":"git status"}', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
          { type: 'TOOL_CALL_END', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } },
          { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: { toolStreamScope: 0, toolCallBlockIndex: 0, executionId: 'exec-live-1' } },
          { type: 'TEXT_MESSAGE_CONTENT', delta: 'All clean.' },
          runFinished(),
        ]
        const sse = frames.map((f) => `data: ${JSON.stringify(f)}\n\n`).join('')
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return new Response(JSON.stringify({}), { status: 200, headers: { 'Content-Type': 'application/json' } })
    })
    vi.stubGlobal('fetch', mockFetch)

    // Verify direct tool-result decoder as well
    const directRes = await fetchKeeperToolResultApi('code-reviewer-sister', 'exec-hist-1')
    expect(directRes.ok).toBe(true)
    if (directRes.ok && directRes.value.state === 'page') {
      expect(directRes.value.content).toBe('{"lines": 120}')
    }

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    // Wait for persisted role=tool card to appear with non-empty args
    await waitFor(() => {
      const card = container.querySelector('[data-testid="chat-tool-card"]')
      expect(card).not.toBeNull()
      expect(card!.textContent).toContain('README.md')
    })

    // Toggle persisted role=tool card open -> triggers on-demand /tool-result fetch
    const histCard = container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement
    histCard.open = true
    fireEvent(histCard, new Event('toggle'))

    await waitFor(() => {
      expect(histCard.textContent).toContain('"lines": 120')
    })

    // Send a live message -> multi-step thinking snapshot + live tool snapshot + lazy KEEPER_TOOL_RESULT_READY on toggle
    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Check git status' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => {
      expect(container.textContent).toContain('Inspecting live status')
      expect(container.textContent).toContain('git status')
      expect(container.textContent).toContain('All clean.')
    })
    // No eager fetch storm before user opens the tool card
    expect(requestedUrls.some((u) => u.includes('/tool-result?execution_id=exec-live-1'))).toBe(false)

    // Toggling the live tool card open lazily fetches /tool-result
    const allCards = Array.from(container.querySelectorAll('[data-testid="chat-tool-card"]')) as HTMLDetailsElement[]
    const liveCard = allCards.find((el) => el.textContent?.includes('Execute'))!
    expect(liveCard).toBeDefined()
    liveCard.open = true
    fireEvent(liveCard, new Event('toggle'))

    await waitFor(() => {
      expect(liveCard.textContent).toContain('live tool stdout')
    })
    expect(requestedUrls.some((u) => u.includes('/tool-result?execution_id=exec-live-1'))).toBe(true)
  })

  // The server knows no conversation of such a Keeper: it refuses the queue
  // reads and every message.
  it('reads no conversation and takes no message until the Keeper has started', async () => {
    const requested: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      requested.push(String(input))
      return Response.json({})
    }))
    const tab = (keeper: KeeperRosterItem) =>
      html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`
    const { queryByRole, findByLabelText, rerender } = render(tab(makeRosterKeeper({
      phase: 'offline', declaration: { requirements: ['runtime_check_required', 'sandbox_check_required'] },
    })))
    expect(queryByRole('textbox')).toBeNull()
    expect(requested.filter((url) => url.includes('/api/v1/keepers/'))).toEqual([])

    rerender(tab(makeRosterKeeper({ declaration: null })))
    expect(await findByLabelText(KEEPER_CHAT_INPUT_LABEL)).toBeTruthy()
    await waitFor(() => expect(requested.some((url) => url.includes('/chat/operations'))).toBe(true))
  })

  // A continuation waiting for gate approval goes back to the queue, and a
  // queue cancel then ends its run cancelled. The turn that ran left its tool
  // awaiting approval: the run's end settles it as a finished run does, so no
  // approval stays offered for a run that is over.
  it('settles a tool left awaiting approval when the run ends cancelled', async () => {
    const json = (body: unknown) => new Response(JSON.stringify(body), {
      status: 200, headers: { 'Content-Type': 'application/json' },
    })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) {
        return json({ schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [] })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const frames = [
          runStarted({ operationId: 'op-gate-1', state: 'Running', queuedCount: 0 }),
          turnStarted(),
          { type: 'TOOL_CALL_START', toolCallId: 'keeper-tool-keeper-operation-run-op-gate-1-0-0-0', toolCallName: 'Execute',
            metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0, providerToolCallId: 'toolu_gate' } } },
          { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_APPROVAL_REQUESTED', value: {
            approval_id: 'approval-1', tool_call_id: 'toolu_gate', tool_call_name: 'Execute',
            toolStreamScope: 0, toolCallBlockIndex: 0,
            args: '{"command":"make clean"}', question: 'Run make clean?', because: 'gate' } },
          runFinished('cancelled'),
        ]
        const sse = frames.map((f) => `data: ${JSON.stringify(f)}\n\n`).join('')
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return json({})
    }))

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Clean the build' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => {
      expect(container.textContent).toContain('작업이 취소되었습니다.')
      const card = container.querySelector('[data-testid="chat-tool-card"]')
      expect(card).not.toBeNull()
      const tones = Array.from(card!.querySelectorAll('summary .kp-pill')).map(pill => pill.getAttribute('data-tone'))
      expect(tones).toEqual(['bad', 'bad'])
      expect(card!.querySelector('summary')?.textContent).toContain('중단됨')
      expect(card!.querySelector('summary')?.textContent).not.toContain('Run make clean?')
    })
  })

  // Not every provider gives a call an id. The server then sends a blank
  // tool_call_id, and the approval id alone says which card an answer is for.
  it.each(['', 'call_0'])('keeps approvals and results separate with shared provider id %s', async toolCallId => {
    const json = (body: unknown) => new Response(JSON.stringify(body), {
      status: 200, headers: { 'Content-Type': 'application/json' },
    })
    let reply: ReadableStreamDefaultController<Uint8Array> | undefined
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return json({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) {
        return json({ schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [] })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        return new Response(new ReadableStream<Uint8Array>({ start: (controller) => { reply = controller } }), {
          status: 200, headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      return json({})
    }))
    const send = (...frames: readonly object[]) => {
      reply!.enqueue(new TextEncoder().encode(frames.map((f) => `data: ${JSON.stringify(f)}\n\n`).join('')))
    }
    const approvalFor = (approvalId: string, command: string, scope: number) => ({
      type: 'CUSTOM', name: 'masc.KEEPER_TOOL_APPROVAL_REQUESTED', value: {
        approval_id: approvalId, tool_call_id: toolCallId, tool_call_name: 'Execute',
        ...(toolCallId ? { toolStreamScope: scope, toolCallBlockIndex: 0 } : {}),
        args: JSON.stringify({ command }), question: `Run ${command}?`, because: 'gate' },
    })

    const { container, getByRole } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    const cards = () => Array.from(container.querySelectorAll('[data-testid="chat-tool-card"]'), (card) => [
      card.querySelector('summary .kp-block-preview')?.textContent,
      card.querySelector('summary .kp-pill')?.getAttribute('data-tone'),
    ])
    const input = getByRole('textbox')
    fireEvent.input(input, { target: { value: 'Clean and deploy' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    await waitFor(() => expect(reply).toBeDefined())

    send(
      runStarted({ operationId: 'op-gate-2', state: 'Running', queuedCount: 0 }),
      turnStarted(),
      approvalFor('approval-1', 'make clean', 1),
      approvalFor('approval-2', 'make deploy', 2),
    )
    await waitFor(() => expect(cards()).toEqual([['command make clean', 'warn'], ['command make deploy', 'warn']]))

    send({ type: 'CUSTOM', name: 'masc.KEEPER_TOOL_APPROVAL_SETTLED', value: {
      approval_id: 'approval-1', tool_call_id: toolCallId, outcome: 'approve' } })
    await waitFor(() => expect(cards()).toEqual([['command make clean', 'info'], ['command make deploy', 'warn']]))

    send(...['approve_stopped_denied', 'approve'].map(outcome => ({
      type: 'CUSTOM', name: 'masc.KEEPER_TOOL_APPROVAL_SETTLED', value: {
        approval_id: 'approval-1', tool_call_id: toolCallId, outcome },
    })))
    await waitFor(() => expect(cards()).toEqual([['command make clean', 'bad'], ['command make deploy', 'warn']]))
    if (toolCallId) {
      send(
        { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_APPROVAL_SETTLED', value: {
          approval_id: 'approval-2', tool_call_id: toolCallId, outcome: 'approve' } },
        { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: {
          toolStreamScope: 2, toolCallBlockIndex: 0, toolCallId, executionId: crypto.randomUUID(), isError: false } },
      )
      await waitFor(() => expect(cards()).toEqual([['command make clean', 'bad'], ['command make deploy', 'ok']]))
    }

    await act(async () => { send(runFinished()) })
  })
})

describe('approval and tool execution', () => {
  it('binds an earlier execution even after a newer grant with the same provider id', () => {
    const first = { approvalId: 'first-approval', toolCallId: 'call_0', toolName: 'Edit', streamKey: 'first-round' }
    const second = { ...first, approvalId: 'second-approval', streamKey: 'second-round' }
    const original = toolApprovalSettled(toolApprovalRequested([], first), { ...first, outcome: 'approve' })
    const pending = toolApprovalRequested(original, second)
    const granted = toolApprovalSettled(pending, { ...second, outcome: 'approve' })
    const started = toolStarted(granted, first.toolName, first.toolCallId, first.streamKey)
    expect(started.map(tool => tool.streamKey)).toEqual([first.streamKey, second.streamKey])
    const finished = toolResultReady(started, {
      toolCallId: first.toolCallId, streamKey: first.streamKey, executionId: 'first-result', isError: false,
    })
    expect(finished[1]).toEqual(granted[1])
    expect(finished[0]).toMatchObject({
      approval: { id: first.approvalId }, streamKey: first.streamKey, executionId: 'first-result', status: 'completed',
    })
  })

  it('does not guess between two unscoped rows', () => {
    const row = { id: 'call_0', name: 'Read', status: 'running' } as const
    const key = { toolCallId: row.id, streamKey: 'occ:1:0' }
    expect(findToolCallIndex([row], key)).toBe(0)
    expect(findToolCallIndex([row, { ...row }], key)).toBe(-1)
  })

  it.each(['approve', 'remembered_approve'])('waits for an actual result after %s and retains a stop', outcome => {
    const toolCallId = 'call_0'
    const approvalId = crypto.randomUUID()
    const ask = { approvalId, toolCallId, toolName: 'Edit', streamKey: 'first' }
    const pending = toolApprovalRequested(toolStarted([], ask.toolName, toolCallId, 'first'), ask)
    const grant = toolApprovalSettled(pending, { ...ask, outcome })
    expect(grant[0]?.status).toBe('awaiting_result')
    const result = { streamKey: 'first', toolCallId, executionId: crypto.randomUUID(), isError: false }
    expect(toolResultReady(grant, result)[0]?.status).toBe('completed')

    const second = { ...ask, streamKey: 'second', approvalId: crypto.randomUUID() }
    const both = toolApprovalRequested(grant, second)
    const stop = { ...ask, outcome: `${outcome}_stopped_failed` }
    const stopped = toolApprovalSettled(both, stop)
    const late = toolApprovalSettled(toolApprovalRequested(stopped, ask), { ...ask, outcome })
    expect(toolResultReady(late, result).map(t => [t.approval?.id, t.status])).toEqual([
      [approvalId, 'interrupted'], [second.approvalId, 'awaiting_approval'],
    ])
    expect(toolApprovalSettled(toolApprovalSettled(pending, stop), { ...ask, outcome })[0]?.status).toBe('interrupted')
  })

  it.each(['call_0', undefined])('puts the next execution only on its own approval card with provider id %s', toolCallId => {
    const first = { approvalId: crypto.randomUUID(), toolName: 'Read', streamKey: 'occ:1:0', toolCallId }
    const next = { ...first, approvalId: crypto.randomUUID(), streamKey: 'occ:2:0' }
    const old = toolApprovalSettled(toolApprovalRequested([], first), { ...first, outcome: 'approve' })
    const approved = toolApprovalSettled(toolApprovalRequested(old, next), { ...next, outcome: 'approve' })
    const started = toolStarted(approved, next.toolName, next.toolCallId, next.streamKey)
    const executionId = crypto.randomUUID()
    const finished = toolResultReady(started, { ...next, executionId, isError: false })
    expect(finished.map(t => [t.approval?.id, t.executionId, t.status])).toEqual([
      [first.approvalId, undefined, 'awaiting_result'], [next.approvalId, executionId, 'completed'],
    ])
  })

  it('does not attach a result to a question with only a provider id', () => {
    const question = { approvalId: crypto.randomUUID(), toolName: 'Read', toolCallId: 'call_0' }
    const open = toolApprovalRequested([], question)
    const result = { streamKey: 'occ:4:0', toolCallId: question.toolCallId, executionId: crypto.randomUUID() }
    const rows = toolResultReady(open, result)
    expect(rows.map(row => [row.approval?.id, row.executionId])).toEqual([
      [question.approvalId, undefined], [undefined, result.executionId],
    ])
  })
})

describe('Chat Hierarchy Grouping, Delegate Cards, Live Autonomous Turn & Waiting Inventory', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it('updates a disconnected turn timer only when a newer observation arrives', () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => new Response('{}'))
    const keeper = makeRosterKeeper()
    const startedAt = 1_700_000_000
    const active: KeeperActiveTurn = {
      owner_key: 'A', lane: 'autonomous', started_at_unix: startedAt,
    }
    const at = (elapsed: number) => {
      const turns = observedValue(new Map([[keeper.name, {
        keeper_name: keeper.name, status: 'ok' as const, active, chat_control_token: null, waiting: null,
      }]]), (startedAt + elapsed) * 1000)
      return html`<${KeeperChatTab} keeper=${keeper} turnSnapshot=${turns} onInspect=${vi.fn()} onMutated=${vi.fn()} />`
    }
    const view = render(at(10))
    expect(view.getByRole('timer').textContent).toBe('10s')
    view.rerender(at(30))
    expect(view.getByRole('timer').textContent).toBe('30s')
  })

  it('extracts Keeper Delegate metadata (including status_many operations) and collapses consecutive tool-only rows with stable IDs', () => {
    const delInfo = extractDelegateCardInfo({
      name: 'masc_keeper_delegate',
      args: JSON.stringify({
        target: { kind: 'keeper', name: 'worker-alpha' },
        prompt: 'Verify PR #54678 diff and tests.',
        artifacts: ['sha256-a', 'sha256-b'],
      }),
      result: JSON.stringify({
        operation_id: 'op-del-7',
        state: 'Queued',
        target_turn_age_s: 14.4,
      }),
    })
    expect(delInfo).toEqual({
      kind: 'delegate',
      targetKeeper: 'worker-alpha',
      targetKeepers: ['worker-alpha'],
      operationCount: 1,
      prompt: 'Verify PR #54678 diff and tests.',
      operationId: 'op-del-7',
      artifactCount: 2,
      delegateState: 'Queued',
      targetTurnAgeSec: 14,
    })

    const statusManyInfo = extractDelegateCardInfo({
      name: 'masc_keeper_delegate_status_many',
      args: JSON.stringify({
        operations: [
          { target: { kind: 'keeper', name: 'worker-alpha' }, operation_id: 'op-1' },
          { target: { kind: 'keeper', name: 'worker-beta' }, operation_id: 'op-2' },
        ],
      }),
    })
    expect(statusManyInfo).toMatchObject({
      kind: 'delegate_status',
      targetKeeper: 'worker-alpha',
      targetKeepers: ['worker-alpha', 'worker-beta'],
      operationCount: 2,
      operationId: 'op-1',
    })

    const rows = [
      decodeHistoryRow({ id: 'u1', role: 'user', content: 'Review repo', ts: 1 })!,
      decodeHistoryRow({ id: 't1', role: 'tool', content: '{"path":"a.ts"}', ts: 2, tool_call_name: 'Read' })!,
      decodeHistoryRow({ id: 't2', role: 'tool', content: '{"path":"b.ts"}', ts: 3, tool_call_name: 'Read' })!,
      decodeHistoryRow({
        id: 't3',
        role: 'tool',
        content: JSON.stringify({ target: { kind: 'keeper', name: 'worker-alpha' }, prompt: 'Check CI' }),
        ts: 4,
        tool_call_name: 'masc_keeper_delegate',
      })!,
      decodeHistoryRow({ id: 'a1', role: 'assistant', content: 'Delegated and reviewed.', ts: 5 })!,
    ]
    const parsed = rows.map((msg) => ({ msg, blocks: parseChatMessageBlocks(msg) }))
    const grouped = groupTranscriptEntries(parsed)

    expect(grouped).toHaveLength(3)
    expect(grouped[0]!.kind).toBe('message')
    expect(grouped[1]!.kind).toBe('tool_group')
    expect(grouped[2]!.kind).toBe('message')
    if (grouped[1]!.kind === 'tool_group') {
      // Stable group ID anchored to first message ID (does not remount as run grows)
      expect(grouped[1]!.id).toBe('tool-group:t1')
      expect(grouped[1]!.toolBlocks).toHaveLength(3)
      expect(grouped[1]!.toolSummary).toBe('Read ×2 · 위임(@worker-alpha)')
      expect(grouped[1]!.delegateTargets).toEqual(['worker-alpha'])
      expect(summarizeToolHistogram(grouped[1]!.toolBlocks)).toBe('Read ×2 · 위임(@worker-alpha)')
    }

    // Verify canonical OCaml lane, activity, and waiting_source labels are non-empty and mapped
    expect(formatTurnLaneLabel('chat_operation').length).toBeGreaterThan(0)
    expect(formatTurnLaneLabel('board_attention').length).toBeGreaterThan(0)
    expect(formatTurnLaneLabel('maintenance').length).toBeGreaterThan(0)
    expect(formatTurnActivityLabel('tool').tone).toBe('info')
    expect(formatWaitingSourceLabel('event_queue_pending').length).toBeGreaterThan(0)
    expect(formatWaitingSourceLabel('hitl_pending').length).toBeGreaterThan(0)
    expect(formatWaitingSourceLabel('chat_operation_queued').length).toBeGreaterThan(0)
    expect(formatWaitingSourceLabel('runtime_quota_spent').length).toBeGreaterThan(0)
  })

  it('keeps a response with retained media visible alongside its tool calls', () => {
    const msg = {
      ...decodeHistoryRow({
        id: 'generated-image',
        role: 'assistant',
        content: '',
        blocks: [{ t: 'image', src: '/api/v1/media/' + 'a'.repeat(64), cap: 'Results' }],
      })!,
      toolCalls: [{ name: 'generate_image', args: '{}' }],
    }
    const entry = { msg, blocks: parseChatMessageBlocks(msg) }
    expect(entry.blocks.isToolOnly).toBe(true)
    expect(groupTranscriptEntries([entry])).toEqual([{ kind: 'message', id: msg.id, entry }])
  })

  it('merges latest history head pages without scrambling same-second timestamps or dropping earlier paginated rows', () => {
    const earlier = [
      decodeHistoryRow({ id: 'm1', role: 'user', content: 'old 1', ts: 100 })!,
      decodeHistoryRow({ id: 'm2', role: 'assistant', content: 'old 2', ts: 100 })!,
      decodeHistoryRow({ id: 'm3', role: 'user', content: 'overlap', ts: 100 })!,
    ]
    const optimistic = {
      id: 'asst-op-live',
      role: 'assistant' as const,
      content: 'streaming...',
      ts: 100,
      deliveryState: 'Streaming' as const,
    }
    const incoming = [
      decodeHistoryRow({ id: 'm3', role: 'user', content: 'overlap', ts: 100 })!,
      decodeHistoryRow({ id: 'm4', role: 'assistant', content: 'newest', ts: 100 })!,
    ]
    const merged = mergeHistoryPage([...earlier, optimistic], incoming)
    expect(merged.map((m) => m.id)).toEqual(['m1', 'm2', 'm3', 'm4', 'asst-op-live'])
  })

  it('replaces only the question whose operation was read on an earlier page', () => {
    const question = (operationId: string): ChatTranscriptEntry => ({
      id: `user-${operationId}`, role: 'user', content: 'Again?', ts: 100, operationId, deliveryState: 'Delivered',
    })
    const key = { kind: 'operation', operation_id: 'first' }
    const asked = decodeHistoryRow({
      id: 'stored', role: 'user', content: 'Again?', ts: 100,
      delivery_key: key, transcript_slot: { kind: 'accepted_user' },
    })!
    const answer = decodeHistoryRow({
      id: 'answer', role: 'assistant', content: 'Yes', ts: 100,
      delivery_key: key, transcript_slot: { kind: 'terminal_result' },
    })!
    const streamed: ChatTranscriptEntry = {
      id: 'local-reply', role: 'assistant', operationId: 'first', content: 'Yes', ts: 100, deliveryState: 'Delivered',
    }
    const local = [question('first'), streamed, question('second')]
    const tail = mergeHistoryPage(local, [answer])
    expect(tail.map((row) => row.id)).toEqual(['user-first', 'answer', 'user-second'])
    // The answer may already have arrived on a refresh while we waited for the older page.
    for (const shown of [local, tail]) {
      const older = mergeHistoryPage(shown, [asked, answer], { side: 'earlier' })
      expect(older.map((row) => row.id)).toEqual(['stored', 'answer', 'user-second'])
    }
    const live = mergeHistoryPage(local, [asked, answer], {
      side: 'earlier', streaming: { operationId: 'first', executionId: 'first' },
    })
    expect(live.map((row) => row.id)).toEqual(['stored', 'local-reply', 'user-second'])
    expect(mergeHistoryPage(live, [asked, answer])).toEqual([asked, answer, question('second')])
  })

  it('parses real OCaml Observer SSE envelopes (observation.preview + owner_key + turn_complete) strictly scoped to active Keeper', () => {
    const previewSig = parseKeeperLiveObserverEvent(
      {
        type: 'keeper_turn_preview_changed',
        name: 'code-reviewer-sister',
        ts_unix: 1_700_000_500,
        observation: {
          owner_key: 'a'.repeat(64),
          preview: {
            status_text: 'Running grep across workspace',
            activity: 'tool',
            text_tail: 'Found 3 candidate matches',
            last_tool: 'Grep',
            updated_at_unix: 1_700_000_500,
            revision: 3,
          },
        },
      },
      'code-reviewer-sister',
    )
    expect(previewSig?.kind).toBe('turn_preview')
    if (previewSig?.kind === 'turn_preview') {
      expect(previewSig.ownerKey).toBe('a'.repeat(64))
      expect(previewSig.preview.activity).toBe('tool')
      expect(previewSig.preview.text_tail).toBe('Found 3 candidate matches')
      expect(previewSig.preview.revision).toBe(3)
    }

    // Outer envelope missing `observation.preview` must NOT synthesize a blank ghost preview
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_turn_preview_changed', name: 'code-reviewer-sister', ts_unix: 1_700_000_501 },
        'code-reviewer-sister',
      ),
    ).toBeNull()

    // Unscoped keeper events (missing keeper_name/name) must NOT bleed into an active keeper
    expect(
      parseKeeperLiveObserverEvent({ type: 'keeper_chat_appended' }, 'code-reviewer-sister'),
    ).toBeNull()

    // An agent-core iteration can finish before the Keeper's work settles.
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_turn_complete', name: 'code-reviewer-sister' },
        'code-reviewer-sister',
      ),
    ).toBeNull()

    const receipt = {
      type: 'keeper_turn_succeeded', name: 'code-reviewer-sister', elapsed_ms: 75_123, ts_unix: 1_700_000_502,
    }
    expect(parseKeeperLiveObserverEvent(receipt, 'code-reviewer-sister')).toEqual({
      kind: 'turn_succeeded', elapsedMs: 75_123, atUnix: 1_700_000_502,
    })
    expect(parseKeeperLiveObserverEvent(receipt, 'another-keeper')).toBeNull()
    expect(parseKeeperLiveObserverEvent({ ...receipt, elapsed_ms: -1 }, 'code-reviewer-sister')).toBeNull()

    const otherKeeperSig = parseKeeperLiveObserverEvent(
      {
        type: 'keeper_turn_preview_changed',
        name: 'unrelated-keeper',
        observation: {
          owner_key: 'b'.repeat(64),
          preview: { status_text: 'noop', activity: 'waiting', text_tail: '', updated_at_unix: 1 },
        },
      },
      'code-reviewer-sister',
    )
    expect(otherKeeperSig).toBeNull()

    const pulseSig = parseKeeperLiveObserverEvent(
      {
        type: 'keeper_tool_call',
        name: 'code-reviewer-sister',
        tool_name: 'Read',
        execution_mode: 'concurrent',
        batch_size: 4,
        disposition: 'completed',
      },
      'code-reviewer-sister',
    )
    expect(pulseSig).toBeNull()
    expect(parseKeeperLiveObserverEvent(
      { type: 'keeper_turn_changed', name: 'code-reviewer-sister' }, 'code-reviewer-sister'))
      .toEqual({ kind: 'turn_changed' })

    expect(
      parseKeeperLiveObserverEvent({ type: 'keeper_chat_appended', name: 'code-reviewer-sister' }, 'code-reviewer-sister'),
    ).toEqual({ kind: 'chat_appended' })
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_appended', name: 'code-reviewer-sister', connector: 'discord', server_name: '연구실', channel_name: 'general' },
        'code-reviewer-sister',
      ),
    ).toEqual({ kind: 'chat_appended' })
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_appended', name: 'code-reviewer-sister', server_name: 123 },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_appended', name: 'code-reviewer-sister', channel_name: { bad: true } },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent({ type: 'keeper_waiting_inventory_changed', queue_kind: 'event_queue' }, 'code-reviewer-sister'),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_waiting_inventory_changed', keeper_name: 'code-reviewer-sister', queue_kind: 'chat_operation' },
        'code-reviewer-sister'),
    ).toEqual({ kind: 'waiting_changed', queueChanged: true })
  })

  it('decodes keeper_chat_operation_event strictly and rejects malformed envelopes or wrong keepers', () => {
    const agUiEvent = { type: 'TEXT_MESSAGE_CONTENT', delta: 'hello' }
    expect(
      parseKeeperLiveObserverEvent(
        {
          type: 'keeper_chat_operation_event',
          name: 'code-reviewer-sister',
          operation_id: 'op-tui-1',
          seq: 0,
          frame_index: 2,
          ag_ui_event: agUiEvent,
          ts_unix: 1_700_000_600,
        },
        'code-reviewer-sister',
      ),
    ).toEqual({
      kind: 'chat_operation_event',
      operationId: 'op-tui-1',
      position: { seq: 0, index: 2 },
      agUiEvent,
    })

    // A frame without `seq` and `frame_index` has no position
    expect(
      parseKeeperLiveObserverEvent(
        {
          type: 'keeper_chat_operation_event',
          name: 'code-reviewer-sister',
          operation_id: 'op-tui-2',
          ag_ui_event: runFinished(),
        },
        'code-reviewer-sister',
      ),
    ).toEqual({
      kind: 'chat_operation_event',
      operationId: 'op-tui-2',
      position: null,
      agUiEvent: runFinished(),
    })

    // Reject wrong keeper, missing operation_id, missing/invalid ag_ui_event, a
    // position with one field alone, invalid seq or frame_index
    for (const fields of [{ seq: 1 }, { frame_index: 0 }, { seq: 1, frame_index: -1 }, { seq: 1, frame_index: '0' }]) {
      expect(
        parseKeeperLiveObserverEvent(
          { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', ...fields, ag_ui_event: agUiEvent },
          'code-reviewer-sister',
        ),
      ).toBeNull()
    }
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'other-keeper', operation_id: 'op-1', seq: 1, frame_index: 0, ag_ui_event: agUiEvent },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: '   ', seq: 1, frame_index: 0, ag_ui_event: agUiEvent },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', seq: 1, frame_index: 0, ag_ui_event: {} },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', seq: 1, frame_index: 0, ag_ui_event: 'bad' },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', seq: -1, frame_index: 0, ag_ui_event: agUiEvent },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', seq: 1.5, frame_index: 0, ag_ui_event: agUiEvent },
        'code-reviewer-sister',
      ),
    ).toBeNull()
    expect(
      parseKeeperLiveObserverEvent(
        { type: 'keeper_chat_operation_event', name: 'code-reviewer-sister', operation_id: 'op-1', seq: '2', frame_index: 0, ag_ui_event: agUiEvent },
        'code-reviewer-sister',
      ),
    ).toBeNull()
  })

  it('dispatches AG-UI events through createChatStreamFrameDispatcher and stops after terminal frame', () => {
    const seen: string[] = []
    const dispatcher = createChatStreamFrameDispatcher({
      operationId: 'op-shared-1',
      startEpoch: 1,
      callbacks: {
        onAccepted: (info) => seen.push(`accepted:${info.state}`),
        onTurnStarted: () => seen.push('started'),
        onThinkingDelta: (delta) => seen.push(`think:${delta}`),
        onToolStart: (name, id) => seen.push(`tool-start:${name}:${id ?? ''}`),
        onToolEnd: (id) => seen.push(`tool-end:${id ?? ''}`),
        onTextDelta: (delta) => seen.push(`text:${delta}`),
        onFinished: () => seen.push('finished'),
      },
    })

    expect(dispatcher.dispatch(runStarted({ operationId: 'op-shared-1', state: 'Queued', queuedCount: 1 })))
      .toEqual({ terminal: false })
    expect(dispatcher.dispatch(turnStarted())).toEqual({ terminal: false })
    expect(dispatcher.dispatch({
      type: 'REASONING_MESSAGE_CONTENT', messageId: 'keeper-reasoning-run-1-1-0-0', delta: 'plan',
      metadata: { masc: { reasoningResponse: { content_generation: 1, stream_scope: 0 }, thinkingBlockIndex: 0 } },
    })).toEqual({ terminal: false })
    // The frame's toolCallId is the server's; the callbacks get the
    // provider's, from metadata.masc.
    const toolMetadata = { masc: { toolStreamScope: 0, toolCallBlockIndex: 0, providerToolCallId: 'tc-1' } }
    expect(dispatcher.dispatch({
      type: 'TOOL_CALL_START', toolCallName: 'Read', toolCallId: 'keeper-tool-run-1-0-0-0', metadata: toolMetadata,
    })).toEqual({ terminal: false })
    expect(dispatcher.dispatch({ type: 'TOOL_CALL_END', toolCallId: 'keeper-tool-run-1-0-0-0', metadata: toolMetadata }))
      .toEqual({ terminal: false })
    expect(dispatcher.dispatch({ type: 'TEXT_MESSAGE_CONTENT', delta: 'answer' })).toEqual({ terminal: false })
    expect(dispatcher.dispatch(runFinished())).toEqual({ terminal: true })
    expect(dispatcher.isTerminal()).toBe(true)
    // Post-terminal frames must be ignored
    expect(dispatcher.dispatch({ type: 'TEXT_MESSAGE_CONTENT', delta: 'late' })).toEqual({ terminal: true })

    expect(seen).toEqual(['accepted:Queued', 'started', 'think:plan', 'tool-start:Read:tc-1', 'tool-end:tc-1', 'text:answer', 'finished'])
  })

  it('ends a cancelled run as cancelled, a run with no acceptance as an error, and draws no turn end', () => {
    const seen: string[] = []
    const callbacks = {
      onFinished: () => seen.push('finished'),
      onCancelled: () => seen.push('cancelled'),
      onError: (message: string) => seen.push(`error:${message}`),
    }
    const cancelled = createChatStreamFrameDispatcher({ operationId: 'op-c', startEpoch: 1, callbacks })
    cancelled.dispatch(runStarted({ operationId: 'op-c', state: 'Queued', queuedCount: 1 }))
    expect(cancelled.dispatch(runFinished('cancelled'))).toEqual({ terminal: true })
    expect(seen).toEqual(['cancelled'])

    seen.length = 0
    const turnEnds = createChatStreamFrameDispatcher({ operationId: 'op-t', startEpoch: 1, callbacks })
    const turnFailed = { ...turnStarted(), name: 'masc.KEEPER_TURN_FAILED', value: { message: 'The Keeper turn failed.', code: 'event_error' } }
    expect(turnEnds.dispatch(turnFailed)).toEqual({ terminal: false })
    expect(turnEnds.dispatch({ ...turnStarted(), name: 'masc.KEEPER_TURN_FINISHED' })).toEqual({ terminal: false })
    expect(seen).toEqual([])

    const headless = createChatStreamFrameDispatcher({ operationId: 'op-h', startEpoch: 1, callbacks })
    const { metadata: _acceptance, ...prime } = runStarted({ operationId: 'op-h', state: 'Running', queuedCount: 0 })
    expect(headless.dispatch(prime)).toEqual({ terminal: true })
    expect(seen).toEqual([expect.stringMatching(/^error:RUN_STARTED/)])
  })

  it('reads a tool occurrence from metadata.masc and not from the top of the frame', () => {
    const keys: Array<string | undefined> = []
    const dispatcher = createChatStreamFrameDispatcher({
      operationId: 'op-masc-1',
      startEpoch: 1,
      callbacks: { onToolStart: (_name, _id, key) => keys.push(key) },
    })
    dispatcher.dispatch({
      type: 'TOOL_CALL_START', toolCallName: 'Read',
      metadata: { masc: { threadId: 'keeper:sangsu', toolStreamScope: 3, toolCallBlockIndex: 7 } },
    })
    // The shape before AG-UI 1.0 kept the occurrence at the top.
    dispatcher.dispatch({ type: 'TOOL_CALL_START', toolCallName: 'Read', toolStreamScope: 4, toolCallBlockIndex: 1 })
    expect(keys).toEqual(['occ:3:7'])
  })

  it('retains active observer-streaming bubbles across mid-turn history refreshes and reconciles cleanly on persisted receipt', () => {
    const persistedBefore = decodeHistoryRow({ id: 'm1', role: 'user', content: 'from tui', ts: 100 })!
    const observerLive = {
      id: 'obs-asst-op-tui-9',
      role: 'assistant' as const,
      operationId: 'op-tui-9',
      replyOperationId: 'op-batch-exec',
      content: 'Streaming half...',
      ts: 101,
      deliveryState: 'Streaming' as const,
    }
    const observerPending = {
      id: 'obs-asst-op-tui-10',
      role: 'assistant' as const,
      operationId: 'op-tui-10',
      content: '',
      ts: 102,
      deliveryState: 'Pending_processing' as const,
    }

    // Mid-turn refresh (only accepted_user arrived) keeps both observer entries intact
    const acceptedUser = decodeHistoryRow({
      id: 'u-tui-9',
      role: 'user',
      content: 'follow up',
      ts: 101,
      delivery_key: { kind: 'operation', operation_id: 'op-tui-9' },
      transcript_slot: { kind: 'accepted_user' },
    })!
    const midTurn = mergeHistoryPage([persistedBefore, observerLive, observerPending], [persistedBefore, acceptedUser])
    expect(midTurn.map((m) => m.id)).toEqual(['m1', 'u-tui-9', 'obs-asst-op-tui-9', 'obs-asst-op-tui-10'])

    // Authoritative persisted terminal_result matching replyOperationId replaces observerLive cleanly (zero duplicates)
    const persistedReply = decodeHistoryRow({
      id: 'a-tui-9',
      role: 'assistant',
      content: 'Streaming half... done!',
      ts: 103,
      delivery_key: { kind: 'operation', operation_id: 'op-batch-exec' },
      transcript_slot: { kind: 'terminal_result' },
    })!
    const settled = mergeHistoryPage(midTurn, [persistedBefore, acceptedUser, persistedReply])
    expect(settled.map((m) => m.id)).toEqual(['m1', 'u-tui-9', 'a-tui-9', 'obs-asst-op-tui-10'])

    // Tool-only / Terminal_effect_settled observer turn (no terminal_result row in history)
    // retires once a post-terminal history refresh lands, leaving the persisted tool row in order.
    const observerToolOnly = {
      id: 'obs-asst-op-ext-1',
      role: 'assistant' as const,
      operationId: 'op-ext-1',
      content: '',
      ts: 104,
      deliveryState: 'Delivered' as const,
      toolCalls: [{ id: 'tc-ext', name: 'masc_surface_post', executionId: 'exec-ext-1', status: 'completed' as const }],
    }
    const persistedToolRow = decodeHistoryRow({
      id: 'tool-ext-1',
      role: 'tool',
      content: '{"ok":true}',
      ts: 104,
      tool_call_name: 'masc_surface_post',
      execution_id: 'exec-ext-1',
      delivery_key: { kind: 'operation', operation_id: 'op-ext-1' },
      transcript_slot: { kind: 'tool_delivery', ordinal: 0 },
    })!
    const reconciled = mergeHistoryPage(
      [persistedBefore, observerToolOnly, observerPending],
      [persistedBefore, persistedToolRow],
      { reconciledObserverOpIds: new Set(['op-ext-1']) },
    )
    expect(reconciled.map((m) => m.id)).toEqual(['m1', 'tool-ext-1', 'obs-asst-op-tui-10'])
  })

  it('draws the words said before an approval once and leaves the request open', () => {
    const image = `/api/v1/media/${'a'.repeat(64)}`
    const live = (turnRef: string) => ({
      id: 'live-op-wait',
      role: 'assistant' as const,
      operationId: 'op-wait',
      content: 'The image waits for approval.',
      ts: 101,
      turnRef,
      deliveryState: 'Delivered' as const,
    })
    const waited = decodeHistoryRow({
      id: 'a-wait',
      role: 'assistant',
      content: 'The image waits for approval.',
      ts: 102,
      turn_ref: 'trace#4',
      delivery_key: { kind: 'operation_native', operation_id: 'op-wait', continuation_id: 'run-1' },
      transcript_slot: { kind: 'terminal_result' },
      blocks: [{ t: 'image', src: image }],
    })!
    expect(mergeHistoryPage([live('trace#4')], [waited]).map((m) => m.id)).toEqual(['a-wait'])
    expect(mergeHistoryPage([live('trace#5')], [waited]).map((m) => m.id)).toEqual(['a-wait', 'live-op-wait'])
    expect(hasSettledOperation([waited], 'op-wait')).toBe(false)

    // The request is open while it waits, and the run that goes on writes in the same bubble.
    let entries: readonly ChatTranscriptEntry[] = [{
      ...live('trace#4'),
      deliveryState: 'Streaming',
      retainedImages: [{ path: image, workspaceEpoch: 0 }],
    }]
    const update = (change: (cur: ChatTranscriptEntry) => ChatTranscriptEntry) => {
      entries = entries.map((m) => (m.id === 'live-op-wait' ? change(m) : m))
    }
    const stream = createAssistantStream({
      ownership: undefined,
      updateEntry: () => {},
      setControlToken: () => {},
      expansion: { currentPrefs: () => DEFAULT_CHAT_BLOCK_PREFS, currentCards: () => ({}), setCard: () => {}, openGroup: () => {} },
      toolResults: { current: () => ({}), request: async () => {} },
    }, {
      assistantId: 'live-op-wait',
      userId: 'user-op-wait',
      initialAcceptedByServer: true,
      updateAssistant: update,
      updateExistingAssistant: update,
      onWaiting: () => {},
    })
    const drawn = () => entries.map((m) => [m.id, m.content])
    const imagesDrawn = () => entries.flatMap((m) => (m.retainedImages ?? []).map((shown) => [m.id, shown.path]))
    entries = mergeHistoryPage(entries, [waited])
    expect(drawn()).toEqual([['a-wait', 'The image waits for approval.'], ['live-op-wait', '']])
    expect(imagesDrawn()).toEqual([['a-wait', image]])
    stream.callbacks.onAttemptStarted?.(null)
    stream.callbacks.onTextDelta?.('Here is the image.')
    stream.flushAndCancel()
    entries = mergeHistoryPage(entries, [waited])
    expect(drawn()).toEqual([['a-wait', 'The image waits for approval.'], ['live-op-wait', 'Here is the image.']])
  })

  it('renders grouped tool activity, accessible delegate jump outside summary, live autonomous preview card, and waiting inventory strip', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return new Response(
          JSON.stringify({
            messages: [
              { id: 'u-1', role: 'user', content: 'Audit PR', ts: 10 },
              { id: 't-1', role: 'tool', content: '{"path":"a.ml"}', ts: 11, tool_call_name: 'Read' },
              {
                id: 't-2',
                role: 'tool',
                content: JSON.stringify({ target: { kind: 'keeper', name: 'worker-alpha' }, prompt: 'Run security check' }),
                ts: 12,
                tool_call_name: 'masc_keeper_delegate',
                execution_id: 'exec-del-pending',
              },
              {
                id: 'a-1',
                role: 'assistant',
                content: 'Done auditing.',
                ts: 13,
                blocks: [
                  { t: 'thinking', content: 'Combining findings from both tools.' },
                  {
                    t: 'trace',
                    trace: [
                      { kind: 'tool', name: 'Read', status: 'ok', args: { path: 'x.ts' } },
                      { kind: 'tool', name: 'Grep', status: 'ok', args: { pattern: 'foo' } },
                    ],
                  },
                ],
              },
            ],
            has_more: false,
            next_cursor: null,
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/tool-result')) {
        return new Response(
          JSON.stringify({
            keeper: 'code-reviewer-sister',
            execution_id: 'exec-del-pending',
            state: 'pending',
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/waiting-inventory')) {
        return new Response(
          JSON.stringify({
            schema: 'masc.keeper_waiting_inventory.v1',
            keeper_count: 1,
            waiting_keeper_count: 1,
            row_count: 1,
            total_row_count: 1,
            oldest_age_seconds: 22,
            rows: [
              {
                keeper_name: 'code-reviewer-sister',
                source: 'event_queue_pending',
                waiting_on: 'op-del-99',
                what: 'Waiting for security check reply',
                wake_producer: 'delegate_completion_wake',
                since: 1_700_000_000,
                due_at: null,
                next_action: 'Wake asker on completion',
              },
            ],
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/chat/operations')) {
        return Response.json({
          schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [],
        })
      }
      return new Response(JSON.stringify({}), { status: 200, headers: { 'Content-Type': 'application/json' } })
    })
    vi.stubGlobal('fetch', mockFetch)

    const waitRes = await fetchKeeperWaitingInventoryApi('code-reviewer-sister')
    expect(waitRes.ok).toBe(true)
    if (waitRes.ok) {
      expect(waitRes.value.rows).toHaveLength(1)
    }

    const onSelectKeeper = vi.fn()
    const keeper = makeRosterKeeper({
      active_turn: {
        lane: 'autonomous',
        turn_ref: 'tr-9#4',
        started_at_unix: Math.floor(Date.now() / 1000) - 10,
        preview: {
          status_text: 'Checking build output',
          activity: 'tool',
          open_activities: null,
          preparation: null,
          work_context: null,
          text_tail: 'Evaluating diff hunks',
          last_tool: 'Execute',
          last_failure: null, runtime_id: null,
          updated_at_unix: Math.floor(Date.now() / 1000),
          revision: 2,
        },
      },
    })

    const { container, rerender } = render(
      html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onSelectKeeper=${onSelectKeeper} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      // Consecutive tool rows collapsed into a single hierarchical group
      const group = container.querySelector('[data-testid="chat-tool-group"]')
      expect(group).not.toBeNull()
      expect(group!.textContent).toContain('도구 활동 · 2건')
      expect(group!.textContent).toContain('Read · 위임(@worker-alpha)')

      // Assistant multi-tool trace wrapped inside turn trace rail
      const turnTrace = container.querySelector('[data-testid="chat-turn-trace"]')
      expect(turnTrace).not.toBeNull()
      expect(turnTrace!.querySelector('[data-testid="chat-turn-tool-group"]')).not.toBeNull()

      // The snapshot is retained without a live Observer in this fixture.
      const liveCard = container.querySelector('[data-testid="chat-live-turn-card"]')
      expect(liveCard).not.toBeNull()
      expect(liveCard!.getAttribute('aria-live')).toBeNull()
      expect(liveCard!.textContent).toContain('자율 턴')
      expect(container.querySelector('.kp-turn-progress-active')?.textContent).toContain('마지막 확인')
      expect(container.querySelector('.kp-turn-progress-active')?.textContent).toContain('도구 실행 중')
      expect(liveCard!.textContent).toContain('최근 도구 · Execute')
      expect(liveCard!.textContent).toContain('Evaluating diff hunks')

      // Waiting inventory strip rendered with canonical OCaml source label
      const waitStrip = container.querySelector('[data-testid="chat-waiting-strip"]')
      expect(waitStrip).not.toBeNull()
      expect(waitStrip!.textContent).toContain('대기 1건')
      expect(waitStrip!.textContent).toContain('이벤트 대기열')
    })

    // A phone leaves the strip out when the status chip shows the same rows,
    // upright or on its side. With no summary from the turns read, the chip
    // cannot.
    const strip = () => container.querySelector('[data-testid="chat-waiting-strip"]')
    const size = { width: viewportWidth.value, height: viewportHeight.value, short: screenShortSide.value }
    try {
      act(() => { viewportWidth.value = 926; viewportHeight.value = 428; screenShortSide.value = 428 })
      expect(strip()).not.toBeNull()
      const summary = { state: 'waiting', count: 1, primary_reason: '이벤트 큐', due_at: null, heads: [] } as const
      rerender(html`<${KeeperChatTab} keeper=${{ ...keeper, waiting_summary: summary }} onInspect=${vi.fn()} onSelectKeeper=${onSelectKeeper} onMutated=${vi.fn()} />`)
      expect(strip()).toBeNull()
      act(() => { viewportWidth.value = 428; viewportHeight.value = 926 })
      expect(strip()).toBeNull()
      act(() => { viewportWidth.value = 1440; viewportHeight.value = 900; screenShortSide.value = 900 })
      expect(strip()).not.toBeNull()
    } finally {
      act(() => { viewportWidth.value = size.width; viewportHeight.value = size.height; screenShortSide.value = size.short })
    }

    // Accessibility: zero <button> elements nested inside <summary>
    expect(container.querySelectorAll('summary button')).toHaveLength(0)

    // Clicking the delegate jump button navigates to the delegated target Keeper
    const jumpBtn = container.querySelector('.kp-delegate-jump') as HTMLButtonElement
    expect(jumpBtn).not.toBeNull()
    expect(jumpBtn.getAttribute('aria-label')).toContain('worker-alpha')
    fireEvent.click(jumpBtn)
    expect(onSelectKeeper).toHaveBeenCalledWith('worker-alpha')

    // Opening the delegate card triggers /tool-result and renders full pending + retry parity
    const delDetails = container.querySelector('[data-testid="chat-delegate-card"] details') as HTMLDetailsElement
    expect(delDetails).not.toBeNull()
    delDetails.open = true
    fireEvent(delDetails, new Event('toggle'))
    await waitFor(() => {
      expect(delDetails.textContent).toContain('도구 실행 중 — 결과 준비 대기 중…')
      expect(delDetails.textContent).toContain('다시 확인')
    })
  })

  it('keeps many delegate jump chips outside <summary> inside .kp-collapsible-actions when a tool group opens', async () => {
    const targets = [
      'code-reviewer-uncle',
      'code-reviewer-father',
      'context-reviewer',
      'code-reviewer-brother',
      'code-reviewer-sister',
      'code-reviewer-mother',
    ]
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
      if (url.includes('/chat/history')) {
        return new Response(
          JSON.stringify({
            messages: [
              {
                id: 't-exec',
                role: 'tool',
                content: '{"command":"gh pr view 55194"}',
                ts: 10,
                tool_call_name: 'Execute',
              },
              ...targets.map((target, idx) => ({
                id: `t-del-${idx}`,
                role: 'tool',
                content: JSON.stringify({ target: { kind: 'keeper', name: target }, prompt: `Review PR #${idx}` }),
                ts: 11 + idx,
                tool_call_name: 'masc_keeper_delegate',
              })),
            ],
            has_more: false,
            next_cursor: null,
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/waiting-inventory')) {
        return Response.json({ schema: 'masc.keeper_waiting_inventory.v1', keeper_count: 0, waiting_keeper_count: 0, row_count: 0, total_row_count: 0, oldest_age_seconds: null, rows: [] })
      }
      if (url.includes('/chat/operations')) {
        return Response.json({ schema: 'masc.keeper_chat_operations.list.v1', state: 'Idle', operations: [] })
      }
      return Response.json({})
    })
    vi.stubGlobal('fetch', mockFetch)

    const onSelectKeeper = vi.fn()
    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onSelectKeeper=${onSelectKeeper} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      const group = container.querySelector('[data-testid="chat-tool-group"]')
      expect(group).not.toBeNull()
      expect(group!.classList.contains('kp-collapsible-shell')).toBe(true)
      const actions = group!.querySelector(':scope > .kp-collapsible-actions')
      expect(actions).not.toBeNull()
      expect(actions!.querySelectorAll('.kp-delegate-jump')).toHaveLength(targets.length)
    })

    expect(container.querySelectorAll('summary button')).toHaveLength(0)

    const groupDetails = container.querySelector('[data-testid="chat-tool-group"] > details.kp-collapsible-details') as HTMLDetailsElement
    expect(groupDetails).not.toBeNull()
    groupDetails.open = true
    fireEvent(groupDetails, new Event('toggle'))

    await waitFor(() => {
      expect(groupDetails.open).toBe(true)
      expect(groupDetails.querySelectorAll('[data-testid="chat-delegate-card"]')).toHaveLength(targets.length)
    })

    const lastJump = container.querySelector('[data-testid="chat-tool-group"] > .kp-collapsible-actions .kp-delegate-jump:last-child') as HTMLButtonElement
    fireEvent.click(lastJump)
    expect(onSelectKeeper).toHaveBeenCalledWith('code-reviewer-mother')
  })
})
