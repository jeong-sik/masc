/** Sending a chat message and following its reply. */

import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { streamRefusal } from '../../core/transport'
import { acquireViewStream } from '../../core/view-stream-slot'
import type { AttachmentRef } from '../../api/attachments'
import { asNonEmptyString } from '../../lib/json-coerce'
import {
  type ChatFramePosition,
  compareChatFramePosition,
  streamFramePosition,
} from '../../lib/keeper-chat-frame-position'
import { isRecord } from '../../lib/type-guards'
import { createChatStreamFrameDispatcher, type StreamKeeperChatCallbacks } from './chat-stream-frames'
import {
  buildChatStreamHeaders,
  buildChatStreamRequestBody,
  isRequestRefused,
  type ChatSubmitMode,
} from './chat-submit'

/** How often a reply is asked for again while the server does not answer. The waits add up to half a minute. */
const MAX_REPEATS = 5

interface ChatStreamOutcome {
  /** The run ended, or the server does not have the message. */
  readonly terminal: boolean
  readonly error: string | null
}

/** What came of one connection. */
interface Reading extends ChatStreamOutcome {
  /** The request was repeated and got no answer, so it can be repeated once more. */
  readonly isUnanswered?: boolean
}

/**
 * Mode-aware, epoch-fenced, 2+1 SSE slot-managed AG-UI chat client
 * (`POST /api/v1/keepers/chat/stream`). Acquires Layer 3 `acquireViewStream`
 * for main chat turns so at most one persistent view/chat SSE stream is live,
 * while ephemeral `/btw` side-queries run on their own abort controller so
 * they never preempt an active main chat turn.
 *
 * A hidden tab lets go of the main stream while the request runs on. Once the
 * tab is shown, the reply is read on from where it stopped.
 */
export async function streamKeeperChat(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
  readonly onRequestStarted?: () => void
  /** The reply was read up to this frame. */
  readonly onRead?: (position: ChatFramePosition) => void
  readonly callbacks: StreamKeeperChatCallbacks
}): Promise<ChatStreamOutcome> {
  const { signal, callbacks, operationId } = params
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (signal?.aborted) {
    return { terminal: false, error: 'aborted' }
  }

  // Aborts when the chat gives the reply up, and when another session begins.
  const call = new AbortController()
  const giveUp = () => call.abort('aborted')
  let isAccepted = false
  let readTo: ChatFramePosition | null = null
  const dispatcher = createChatStreamFrameDispatcher({
    operationId,
    startEpoch,
    callbacks: {
      ...callbacks,
      onAccepted: (acceptance) => {
        isAccepted = true
        callbacks.onAccepted?.(acceptance)
      },
    },
  })

  /**
   * Reads the reply on one connection. A request that the server has is repeated with the position read so far: the
   * server starts nothing new for it, and sends the frames from that event on.
   */
  const read = async (connection: AbortSignal): Promise<Reading> => {
    const isRepeat = isAccepted
    const last = readTo
    let isAnswered = false
    let refusal: string | null = null
    try {
      const body = JSON.stringify(buildChatStreamRequestBody({ ...params, sinceSeq: last?.seq }))
      if (!isRepeat) params.onRequestStarted?.()
      const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/keepers/chat/stream'), {
        method: 'POST',
        credentials: 'same-origin',
        headers: buildChatStreamHeaders(),
        body,
        signal: connection,
      })

      if (!isEpochCurrent(startEpoch)) {
        return { terminal: false, error: 'session_epoch_changed' }
      }
      if (!res.ok) {
        const failure = await streamRefusal(res)
        const { onRefused, onError } = callbacks
        if (isRepeat || (onRefused && !isRequestRefused(failure))) {
          return { terminal: false, error: failure.message, isUnanswered: isRepeat && failure.retryable }
        }
        ;(onRefused ?? onError)?.(failure.message)
        return { terminal: true, error: failure.message }
      }
      if (!isSseResponse(res)) {
        return { terminal: false, error: 'SSE 스트림을 받을 수 없습니다.' }
      }

      isAnswered = true
      let isHead = isRepeat
      await readSse(res.body, (_name, data, id) => {
        if (!isEpochCurrent(startEpoch) || connection.aborted) return
        let frame: unknown
        try { frame = JSON.parse(data) } catch { return }
        if (!isRecord(frame)) return
        if (isHead) {
          // The head of a repeat says again that the server has the request, or that it does not take the repeat.
          isHead = false
          if (frame.type === 'RUN_ERROR') refusal = asNonEmptyString(frame.message) ?? 'Turn error'
          if (frame.type === 'RUN_ERROR' || frame.type === 'RUN_STARTED') return
        }
        const position = streamFramePosition(id)
        if (position !== null) {
          // A repeat begins with the first frame of the event that the last connection stopped in.
          if (position.seq === last?.seq && position.index <= last.index) return
          if (readTo === null || compareChatFramePosition(position, readTo) > 0) {
            readTo = position
            params.onRead?.(position)
          }
        }
        dispatcher.dispatch(frame)
      }, { signal: connection, until: () => dispatcher.isTerminal() || refusal !== null })

      return { terminal: dispatcher.isTerminal(), error: refusal }
    } catch (cause) {
      const error = cause instanceof Error ? cause.message : String(cause)
      return { terminal: false, error, isUnanswered: isRepeat && !isAnswered }
    }
  }

  /** Follows the reply in the one slot for live views, through every connection that the slot makes. */
  const readInSlot = async (): Promise<ChatStreamOutcome> => {
    let settle!: (outcome: ChatStreamOutcome) => void
    const settled = new Promise<ChatStreamOutcome>((resolve) => { settle = resolve })
    let hasConnected = false
    const slot = acquireViewStream(`keeper-chat:${params.keeper}:${params.mode.kind}:${operationId}`, (connection) => {
      hasConnected = true
      const follow = async (repeats: number) => {
        const reading = await read(connection)
        // The tab was hidden while the request runs. The slot connects again once the tab is shown.
        if (connection.aborted && isAccepted && !reading.terminal) return
        if (reading.isUnanswered && repeats < MAX_REPEATS) {
          const cancel = scheduleSseRetry(repeats, null, () => { void follow(repeats + 1) })
          connection.addEventListener('abort', cancel, { once: true })
          return
        }
        settle(reading)
      }
      void follow(0)
    })
    if (!hasConnected) settle({ terminal: false, error: 'tab_hidden' })
    slot.ended.addEventListener('abort', () => settle({ terminal: false, error: 'view_stream_ended' }))
    call.signal.addEventListener('abort', () => settle({ terminal: false, error: 'aborted' }))
    try {
      return await settled
    } finally {
      slot.release()
    }
  }

  signal?.addEventListener('abort', giveUp, { once: true })
  const unsubscribe = sessionEpoch.subscribe(() => {
    if (!isEpochCurrent(startEpoch)) giveUp()
  })
  try {
    const { terminal, error } = await (params.mode.kind === 'btw' ? read(call.signal) : readInSlot())
    return { terminal, error: terminal || isEpochCurrent(startEpoch) ? error : 'session_epoch_changed' }
  } finally {
    signal?.removeEventListener('abort', giveUp)
    unsubscribe()
  }
}
