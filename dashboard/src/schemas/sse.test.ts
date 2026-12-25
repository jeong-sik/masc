import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { decodeKeeperChatEvent } from './sse'

// One frame of every kind, written by the server's own encoder
// (test/keeper_chat_wire/emit_agui_fixtures.ml).
const SERVER_FRAMES: readonly { readonly case: string; readonly frame: Record<string, unknown> }[] = JSON.parse(
  readFileSync(resolve(__dirname, '../../../apps/fixtures/keeper_chat/agui_frames.json'), 'utf8'),
)

describe('decodeKeeperChatEvent', () => {
  it('reads every frame that the server writes in a chat response', () => {
    for (const { case: name, frame } of SERVER_FRAMES) {
      // The head of /ag-ui/events takes no message, so it has no acceptance.
      if (frame.type === 'RUN_STARTED' && frame.metadata === undefined) continue
      expect(() => decodeKeeperChatEvent(frame), name).not.toThrow()
    }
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
