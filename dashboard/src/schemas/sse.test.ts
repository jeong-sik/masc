import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { decodeKeeperChatEvent } from './sse'

// One frame of every kind, written by the server's own encoder
// (test/keeper_chat_wire/emit_agui_fixtures.ml).
const SERVER_FRAMES: readonly { readonly case: string; readonly frame: Record<string, unknown> }[] = JSON.parse(
  readFileSync(resolve(__dirname, '../../../apps/fixtures/keeper_chat/agui_frames.json'), 'utf8'),
)

// Kinds that may read as null, because the chat draws nothing for them. A kind
// that the server sends and that is not here has to read as an event.
const NOT_DRAWN: ReadonlySet<string> = new Set([
  // Where a text or a thought starts and ends. The chat draws what is between.
  'TEXT_MESSAGE_START', 'TEXT_MESSAGE_END',
  'REASONING_START', 'REASONING_MESSAGE_START', 'REASONING_MESSAGE_END', 'REASONING_END',
  // The end of a turn. The run ends with RUN_FINISHED or RUN_ERROR.
  'masc.KEEPER_TURN_FINISHED', 'masc.KEEPER_TURN_FAILED',
  // The provider's stream, apart from what the model says in it.
  'masc.KEEPER_CONNECTED', 'masc.KEEPER_STREAM_PING',
  'masc.KEEPER_STREAM_MESSAGE_DELTA', 'masc.KEEPER_STREAM_MESSAGE_STOP',
  'masc.KEEPER_CONTENT_BLOCK_START', 'masc.KEEPER_CONTENT_BLOCK_STOP', 'masc.KEEPER_THINKING_SIGNATURE_DELTA',
  // A tool sent the reply somewhere else; a tool call was written to the history.
  'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED', 'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED',
  // For a client that posts a RunAgentInput or reads /ag-ui/events. This chat does neither.
  'MESSAGES_SNAPSHOT', 'masc.KEEPER_INPUT_PART_SKIPPED', 'masc.KEEPER_RESTORE_FAILED', 'masc.MASC_EVENT',
])

describe('decodeKeeperChatEvent', () => {
  it('reads every frame that the server writes in a chat response', () => {
    for (const { case: name, frame } of SERVER_FRAMES) {
      // The head of /ag-ui/events takes no message, so it has no acceptance.
      if (frame.type === 'RUN_STARTED' && frame.metadata === undefined) continue
      expect(() => decodeKeeperChatEvent(frame), name).not.toThrow()
      const kind = String(frame.type === 'CUSTOM' ? frame.name : frame.type)
      if (!NOT_DRAWN.has(kind)) expect(decodeKeeperChatEvent(frame), name).not.toBeNull()
    }
  })

  // What the server writes about a tool that the provider ran itself
  // (Runtime_native_tools), except the one end and the one progress in its
  // examples above.
  const END = 'masc.KEEPER_NATIVE_TOOL_END'
  const PROGRESS = 'masc.KEEPER_NATIVE_TOOL_PROGRESS'
  const agent = { agent_id: 'agent-1', subagent_type: 'search' }
  const retry = { kind: 'retry_reported', attempt: 2, max_retries: 5, error_category: 'overloaded' }
  it.each<[string, Record<string, unknown>, Record<string, unknown>?]>([
    [END, { completion: { kind: 'completion_unrecorded', exit_code: null } }],
    [END, { completion: { kind: 'completion_reported', exit_code: 0 } }],
    [END, { completion: { kind: 'error_reported', exit_code: 1 } }],
    [END, { completion: { kind: 'decline_reported', exit_code: null } }],
    // The provider did not say whether the call failed.
    [END, { completion: { kind: 'result_received', exit_code: null, is_error: null } }],
    [END, { completion: { kind: 'unrecognized_status', exit_code: null, status: 'paused' } }],
    [PROGRESS, { progress: { kind: 'output_observed', byte_count: 2048 } }],
    [PROGRESS, { progress: { kind: 'message_reported', message: '' } }],
    [PROGRESS, { progress: { ...retry, retry_delay_ms: 4000, error_status: 529, ...agent } }, { progress: retry }],
    [PROGRESS, { progress: { kind: 'retry_cleared', ...agent } }, { progress: { kind: 'retry_cleared' } }],
  ])('reads %s with %j', (name, sent, read = sent) => {
    const tool = { toolCallId: 'srvtoolu_01', toolCallName: 'web_search' }
    const value = { toolStreamScope: 3, toolCallBlockIndex: 2, ...tool, ...sent }
    expect(decodeKeeperChatEvent({ type: 'CUSTOM', name, value }))
      .toMatchObject({ type: name, streamKey: 'occ:3:2', ...tool, ...read })
  })

  it('passes over a kind that this build does not know', () => {
    expect(decodeKeeperChatEvent({ type: 'STEP_STARTED' })).toBeNull()
    expect(decodeKeeperChatEvent({ type: 'CUSTOM', name: 'masc.KEEPER_FUTURE_EVENT', value: { anything: true } })).toBeNull()
  })

  it('names a tool call by the id of the provider, never by the one of the server', () => {
    const occurrence = { toolStreamScope: 3, toolCallBlockIndex: 7 }
    const start = (masc: Record<string, unknown>) => decodeKeeperChatEvent({
      type: 'TOOL_CALL_START', toolCallId: 'keeper-tool-run-1-17-3-7', toolCallName: 'Read', metadata: { masc },
    })
    expect(start({ ...occurrence, providerToolCallId: 'tc-1' })).toMatchObject({ streamKey: 'occ:3:7', toolCallId: 'tc-1' })
    expect(start(occurrence)).toMatchObject({ streamKey: 'occ:3:7', toolCallId: undefined })
  })

  it('keeps why an interrupt did not land', () => {
    const accepted = (interactive: Record<string, unknown>) => decodeKeeperChatEvent({
      type: 'RUN_STARTED',
      metadata: { masc: { state: 'Queued', interactive: { outcome: 'applied', chatControlToken: 'ctl', ...interactive } } },
    })
    const interruptError = { message: 'The active turn could not be interrupted.', code: 'interrupt_failed' }
    expect(accepted({ interruptError })).toMatchObject({ acceptance: { interactive: { interruptError } } })
    expect(accepted({ interruptSkipped: 'settling' })).toMatchObject({ acceptance: { interactive: { interruptSkipped: 'settling' } } })
  })
})
