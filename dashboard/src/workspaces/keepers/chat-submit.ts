/** Sending a chat message without following its reply, and the request both ways of sending share. */

import { isSseResponse, readSse } from '../../lib/sse-reader'
import {
  currentSessionEpoch,
  getActiveCsrfToken,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from '../../core/auth'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import { type ApiError, streamRefusal } from '../../core/transport'
import { type AttachmentRef, toAttachmentWirePayload } from '../../api/attachments'
import { decodeKeeperChatEvent } from '../../schemas/sse'
import type { KeeperOperationState } from '../../lib/keeper-chat-stream-contract'
import { isRecord } from '../../lib/type-guards'

/** What a ⌘↵ Steer cuts: this tab's own running request, or the autonomous
 * turn the Owner published with `interrupt_token`. */
export type SteerTarget =
  | { readonly kind: 'operation'; readonly operationId: string }
  | { readonly kind: 'autonomous_turn'; readonly interruptToken: string }

/** Co-view fields consumed by Keeper_turn.surface_context_to_instructions. */
export interface ChatSurfaceContext {
  readonly label: string
  readonly scene: string
  readonly fields: readonly { readonly k: string; readonly v: Readonly<Record<string, string | number | null>> }[]
}

export type ChatSubmitMode =
  | { readonly kind: 'queue' }
  | { readonly kind: 'steer'; readonly controlToken: string; readonly target: SteerTarget | null }
  | { readonly kind: 'btw'; readonly surfaceContext?: ChatSurfaceContext }

/**
 * Builds the `Origin_bare` POST payload for `/api/v1/keepers/chat/stream`.
 * Strictly omits `channel` (`Origin_bare`), attaches `admission_intent` for `⌘↵` Steer
 * targeting this tab's running request by operation id (the batch execution id once bound)
 * or the Keeper's autonomous turn by its interrupt token (`null` when neither runs — the new
 * message's own id never matches a running turn), and adds concise `/btw` turn instructions.
 */
export function buildChatStreamRequestBody(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
  /** The journal event that a repeated request goes on from. */
  readonly sinceSeq?: number
}): Record<string, unknown> {
  const body: Record<string, unknown> = {
    request_id: params.operationId,
    name: params.keeper,
    message: params.message,
  }
  if (params.sinceSeq !== undefined) body.since_seq = params.sinceSeq
  if (params.mode.kind === 'steer') {
    body.admission_intent = {
      kind: 'interactive',
      control_token: params.mode.controlToken,
      // ⌘↵ must interrupt the RUNNING turn. The new message's own id never
      // matches a running operation, so without a live turn the target is null
      // (the server treats it as "no exact interrupt target" and just queues).
      // The server takes at most one of the two targets.
      interrupt_token: params.mode.target?.kind === 'autonomous_turn' ? params.mode.target.interruptToken : null,
      operation_id: params.mode.target?.kind === 'operation' ? params.mode.target.operationId : null,
    }
  } else if (params.mode.kind === 'btw') {
    body.turn_instructions = 'Answer concisely as an ephemeral /btw side-query.'
    if (params.mode.surfaceContext) body.surface_context = params.mode.surfaceContext
  }
  if (params.attachments && params.attachments.length > 0) {
    const userBlocks: Record<string, unknown>[] = []
    if (params.message.trim().length > 0) {
      userBlocks.push({ type: 'text', text: params.message })
    }
    for (const ref of params.attachments) {
      userBlocks.push({ type: 'attachment', attachment_id: ref.attachment_id || ref.id })
    }
    body.user_blocks = userBlocks
    body.attachments = params.attachments.map(toAttachmentWirePayload)
  }
  return body
}

// What the server answers before it has written anything (`Keeper_chat_public_error.pre_acceptance`).
const NOTHING_WRITTEN: ReadonlySet<unknown> = new Set([
  'invalid_input', 'unknown_operation', 'not_queued', 'owner_stopping', 'owner_unavailable', 'store_fenced',
  'store_unreadable', 'keeper_not_started', 'keeper_no_runtime', 'turn_not_allowed', 'access_unreadable',
])

/** Whether a response that opens with a run error of this code says that the server does not have the message. With
 *  any other code it may have it, and only a look at the request's id tells. */
export function isMessageRefused(code: unknown): boolean {
  return NOTHING_WRITTEN.has(code)
}

/** The same for an answer that is not a success. One of 500 and above can come after the message was stored. */
export function isRequestRefused({ status, code }: ApiError): boolean {
  return (status !== null && status < 500) || code === SERVER_BOOTING_CODE
}

export function buildChatStreamHeaders(): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: 'text/event-stream',
    'Content-Type': 'application/json',
  }
  const csrf = getActiveCsrfToken()
  if (csrf) headers['x-masc-csrf-token'] = csrf
  return headers
}

type EnqueueResult =
  | {
      readonly accepted: true
      readonly rejected: false
      readonly state: KeeperOperationState
      readonly controlToken: string | null
      readonly error: null
    }
  // Neither accepted nor rejected: the server may or may not have the message.
  | {
      readonly accepted: false
      readonly rejected: boolean
      readonly state: null
      readonly controlToken: null
      readonly error: string
    }

/**
 * Enqueues a follow-up Keeper chat operation via `POST /api/v1/keepers/chat/stream`
 * WITHOUT preempting the active Layer 3 `view-stream-slot` SSE stream.
 * Reads only until the response's `RUN_STARTED`, which carries the acceptance (or
 * `RUN_ERROR`), and closes immediately; the server durably retains the accepted
 * operation in the Keeper queue.
 */
export async function enqueueKeeperChat(params: {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly mode: ChatSubmitMode
  readonly attachments?: readonly AttachmentRef[]
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
}): Promise<EnqueueResult> {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (params.signal?.aborted) {
    return { accepted: false, rejected: false, state: null, controlToken: null, error: 'aborted' }
  }

  const controller = new AbortController()
  const onParentAbort = () => controller.abort(params.signal?.reason)
  params.signal?.addEventListener('abort', onParentAbort, { once: true })
  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch && !controller.signal.aborted) {
      controller.abort('session_epoch_changed')
    }
  })

  try {
    const res = await fetchImpl(resolveWorkspaceUrl('/api/v1/keepers/chat/stream'), {
      method: 'POST',
      credentials: 'same-origin',
      headers: buildChatStreamHeaders(),
      body: JSON.stringify(buildChatStreamRequestBody(params)),
      signal: controller.signal,
    })

    if (!isEpochCurrent(startEpoch)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'session_epoch_changed' }
    }
    if (!res.ok) {
      const failure = await streamRefusal(res)
      return {
        accepted: false,
        rejected: isRequestRefused(failure),
        state: null,
        controlToken: null,
        error: failure.message,
      }
    }
    if (!isSseResponse(res)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'SSE 스트림을 받을 수 없습니다.' }
    }

    let result: EnqueueResult | null = null

    const inspectFrame = (_name: string, dataLine: string) => {
      let ev: Record<string, unknown>
      try {
        const parsed = JSON.parse(dataLine)
        if (!isRecord(parsed)) return
        ev = parsed
      } catch {
        return
      }
      // One that cannot be read ends the read below as a cut response does: the
      // server may have the message, and only a look at its id tells.
      const head = decodeKeeperChatEvent(ev)
      if (head?.type === 'RUN_ERROR') {
        result = {
          accepted: false,
          rejected: isMessageRefused(head.code),
          state: null,
          controlToken: null,
          error: head.message,
        }
        return
      }
      if (head?.type === 'RUN_STARTED') {
        result = {
          accepted: true,
          rejected: false,
          state: head.acceptance.state,
          controlToken: head.acceptance.interactive?.chatControlToken ?? null,
          error: null,
        }
      }
    }

    await readSse(res.body, inspectFrame, { signal: controller.signal, until: () => result !== null })
    if (result !== null) {
      if (!controller.signal.aborted) controller.abort('accepted_close')
      return result
    }
    if (!isEpochCurrent(startEpoch)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'session_epoch_changed' }
    }
    return { accepted: false, rejected: false, state: null, controlToken: null, error: 'acceptance_unconfirmed' }
  } catch (e) {
    if (controller.signal.aborted) {
      const reason = controller.signal.reason
      return {
        accepted: false,
        rejected: false,
        state: null,
        controlToken: null,
        error: reason === 'session_epoch_changed' ? 'session_epoch_changed' : 'aborted',
      }
    }
    return {
      accepted: false,
      rejected: false,
      state: null,
      controlToken: null,
      error: e instanceof Error ? e.message : String(e),
    }
  } finally {
    params.signal?.removeEventListener('abort', onParentAbort)
    unsubEpoch()
  }
}
