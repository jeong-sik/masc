// What the tests of the Keeper screens share: a roster row, the queue the server lists, and an observer that ends.
import { vi, beforeEach, afterEach } from 'vitest'
import { act, cleanup } from '@testing-library/react'
import { resourceCache } from '../../core/resource-cache'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests, type startObserverStream } from '../../core/observer'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resetShellStateForTests } from '../../shell/shell-state'
import { releaseAllViewStreams } from '../../core/view-stream-slot'
import type { KeeperRosterItem } from './types'

/** Each test starts with an admin signed in, no stored read and no open stream. */
export function setUpKeeperScreens(): void {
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
}

// EOF changes connection state and which turn the mounted views can display.
export async function finishObserver(
  controller: ReadableStreamDefaultController<Uint8Array> | undefined,
  stream: ReturnType<typeof startObserverStream>,
): Promise<void> {
  await act(async () => {
    controller?.close()
    await stream
  })
}

export const absentCompaction = {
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

export const queuedOperations = (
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

export function makeRosterKeeper(overrides: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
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
