/** Sending a chat message without following its reply, and the request both ways of sending share. */

import { isSseResponse, readSse } from '../../lib/sse-reader'
import {
  currentSessionEpoch,
  getActiveCsrfToken,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from '../../core/auth'
import { type AttachmentRef, toAttachmentWirePayload } from '../../api/attachments'
import { KeeperChatStreamEventSchema } from '../../schemas/sse'
import type { KeeperRunAcceptance } from '../../lib/keeper-chat-stream-contract'
import { isRecord } from '../../lib/type-guards'
import { asNonEmptyString } from '../../lib/json-coerce'

/** What a ⌘↵ Steer cuts: this tab's own running request, or the autonomous
 * turn the Owner published with `interrupt_token`. */
export type SteerTarget =
  | { readonly kind: 'operation'; readonly operationId: string }
  | { readonly kind: 'autonomous_turn'; readonly interruptToken: string }

export type ChatSubmitMode =
  | { readonly kind: 'queue' }
  | { readonly kind: 'steer'; readonly controlToken: string; readonly target: SteerTarget | null }
  | { readonly kind: 'btw' }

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
}): Record<string, unknown> {
  const body: Record<string, unknown> = {
    request_id: params.operationId,
    name: params.keeper,
    message: params.message,
  }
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

/** The acceptance a Keeper chat response opens with: RUN_STARTED's
 *  metadata.masc. `null` when the frame is not such a RUN_STARTED. */
export function runAcceptanceOf(frame: Record<string, unknown>): KeeperRunAcceptance | null {
  const head = KeeperChatStreamEventSchema.safeParse(frame)
  return head.success && head.data.type === 'RUN_STARTED' ? head.data.metadata?.masc ?? null : null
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
}): Promise<{
  readonly accepted: boolean
  readonly rejected: boolean
  readonly state: string | null
  readonly controlToken: string | null
  readonly error: string | null
}> {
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
      const txt = await res.text().catch(() => `HTTP ${res.status}`)
      return { accepted: false, rejected: true, state: null, controlToken: null, error: txt.trim() || `HTTP ${res.status}` }
    }
    if (!isSseResponse(res)) {
      return { accepted: false, rejected: false, state: null, controlToken: null, error: 'SSE 스트림을 받을 수 없습니다.' }
    }

    let result: {
      readonly accepted: boolean
      readonly rejected: boolean
      readonly state: string | null
      readonly controlToken: string | null
      readonly error: string | null
    } | null = null

    const inspectFrame = (_name: string, dataLine: string) => {
      let ev: Record<string, unknown>
      try {
        const parsed = JSON.parse(dataLine)
        if (!isRecord(parsed)) return
        ev = parsed
      } catch {
        return
      }
      const evType = asNonEmptyString(ev.type)
      if (evType === 'RUN_ERROR') {
        result = {
          accepted: false,
          rejected: true,
          state: null,
          controlToken: null,
          error: asNonEmptyString(ev.message) ?? '전송 오류',
        }
        return
      }
      if (evType === 'RUN_STARTED') {
        const acceptance = runAcceptanceOf(ev)
        result = acceptance === null
          ? {
              accepted: false,
              rejected: false,
              state: null,
              controlToken: null,
              error: 'RUN_STARTED without the acceptance',
            }
          : {
              accepted: true,
              rejected: false,
              state: acceptance.state,
              controlToken: acceptance.interactive?.chatControlToken ?? null,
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
