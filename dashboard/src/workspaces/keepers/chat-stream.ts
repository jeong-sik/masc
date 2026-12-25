/** Sending a chat message and following its reply. */

import { isSseResponse, readSse } from '../../lib/sse-reader'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { streamRefusal } from '../../core/transport'
import { acquireViewStream } from '../../core/view-stream-slot'
import type { AttachmentRef } from '../../api/attachments'
import { isRecord } from '../../lib/type-guards'
import { createChatStreamFrameDispatcher, type StreamKeeperChatCallbacks } from './chat-stream-frames'
import {
  buildChatStreamHeaders,
  buildChatStreamRequestBody,
  isRequestRefused,
  type ChatSubmitMode,
} from './chat-submit'

/**
 * Mode-aware, epoch-fenced, 2+1 SSE slot-managed AG-UI chat client
 * (`POST /api/v1/keepers/chat/stream`). Acquires Layer 3 `acquireViewStream`
 * for main chat turns so at most one persistent view/chat SSE stream is live,
 * while ephemeral `/btw` side-queries run on their own abort controller so
 * they never preempt an active main chat turn.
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
  readonly callbacks: StreamKeeperChatCallbacks
}): Promise<{ readonly terminal: boolean; readonly error: string | null }> {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (params.signal?.aborted) {
    return { terminal: false, error: 'aborted' }
  }

  const streamKey = `keeper-chat:${params.keeper}:${params.mode.kind}:${params.operationId}`
  const headers = buildChatStreamHeaders()

  const executeStream = (slotSignal?: AbortSignal): {
    readonly promise: Promise<{ readonly terminal: boolean; readonly error: string | null }>
    readonly abort: () => void
  } => {
    const controller = new AbortController()
    const abortMerged = () =>
      controller.abort(slotSignal?.aborted ? slotSignal.reason : params.signal?.reason)
    slotSignal?.addEventListener('abort', abortMerged, { once: true })
    params.signal?.addEventListener('abort', abortMerged, { once: true })
    const unsubEpoch = sessionEpoch.subscribe((ep) => {
      if (ep !== startEpoch && !controller.signal.aborted) {
        controller.abort('session_epoch_changed')
      }
    })

    const promise = (async () => {
      try {
        const body = JSON.stringify(buildChatStreamRequestBody(params))
        params.onRequestStarted?.()
        const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/keepers/chat/stream'), {
          method: 'POST',
          credentials: 'same-origin',
          headers,
          body,
          signal: controller.signal,
        })

        if (!isEpochCurrent(startEpoch)) {
          return { terminal: false, error: 'session_epoch_changed' }
        }
        if (!res.ok) {
          const failure = await streamRefusal(res)
          const { onRefused, onError } = params.callbacks
          if (onRefused && !isRequestRefused(failure)) return { terminal: false, error: failure.message }
          ;(onRefused ?? onError)?.(failure.message)
          return { terminal: true, error: failure.message }
        }
        if (!isSseResponse(res)) {
          return { terminal: false, error: 'SSE 스트림을 받을 수 없습니다.' }
        }

        const dispatcher = createChatStreamFrameDispatcher({
          operationId: params.operationId,
          startEpoch,
          callbacks: params.callbacks,
        })

        await readSse(res.body, (_name, data) => {
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
          let parsed: unknown
          try { parsed = JSON.parse(data) } catch { return }
          if (isRecord(parsed)) dispatcher.dispatch(parsed)
        }, { signal: controller.signal, until: () => dispatcher.isTerminal() })

        return { terminal: dispatcher.isTerminal(), error: null }
      } catch (cause) {
        const msg = cause instanceof Error ? cause.message : String(cause)
        return { terminal: false, error: msg }
      } finally {
        unsubEpoch()
        slotSignal?.removeEventListener('abort', abortMerged)
        params.signal?.removeEventListener('abort', abortMerged)
      }
    })()

    return {
      promise,
      abort: () => {
        if (!controller.signal.aborted) controller.abort('view_stream_released')
      },
    }
  }

  if (params.mode.kind === 'btw') {
    return executeStream().promise
  }

  let runPromise: Promise<{ readonly terminal: boolean; readonly error: string | null }> | null = null

  const handle = acquireViewStream(streamKey, (slotSignal) => {
    // Guard against visibilitychange re-POSTing a mutation; if hidden aborted
    // the stream, caller recovers from /chat/events journal instead.
    if (runPromise !== null) return
    const run = executeStream(slotSignal)
    runPromise = run.promise
    return run.abort
  })

  try {
    if (!runPromise) {
      return { terminal: false, error: 'tab_hidden' }
    }
    return await runPromise
  } finally {
    handle.release()
  }
}
