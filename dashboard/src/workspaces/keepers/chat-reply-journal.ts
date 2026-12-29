/** A reply whose stream was cut, read back from the chat journal. */

import { canAccessKeeperPrivateContent } from './keeper-access'
import { err, ok, type Result } from '../../lib/result'
import { authSession } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { type ApiError, apiGet } from '../../core/transport'
import type {
  ChatJournalAttempt,
  ChatJournalCursor,
  ChatJournalEvent,
  ChatJournalPage,
  ChatJournalTextOwner,
  KeeperOwnership,
} from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import {
  admitOwner,
  type CutReplyOwnership,
  FRESH_OWNERSHIP,
  type ResponseOwner,
  retireAttempt,
} from './chat-reply-owner'

function decodeResponseOwner(raw: unknown): ResponseOwner | null {
  if (!isRecord(raw)) return null
  const contentGeneration = asFiniteNumber(raw.content_generation)
  const streamScope = asFiniteNumber(raw.stream_scope)
  return contentGeneration !== null && Number.isSafeInteger(contentGeneration) && contentGeneration >= 0
    && streamScope !== null && Number.isSafeInteger(streamScope) && streamScope >= 0
    ? { contentGeneration, streamScope }
    : null
}

// lib/masc_tui/protocol/wire_chat_journal.ml [decode_journal_text_owner]: the
// row's response, or server text without one. A bare stream_scope is the
// older journal format and an unreadable response is no owner: both refuse
// the page rather than read model text as server text.
function decodeJournalTextOwner(raw: Record<string, unknown>): ChatJournalTextOwner {
  if ('stream_scope' in raw) {
    throw new Error('Keeper chat journal text names a bare stream_scope, an older format')
  }
  const field = 'response' in raw ? raw.response : 'textResponse' in raw ? raw.textResponse : undefined
  if (field === undefined) return { kind: 'server_text' }
  const owner = decodeResponseOwner(field)
  if (owner === null) throw new Error('Keeper chat journal text has an unreadable response')
  return { kind: 'observed_response', ...owner }
}

export function decodeChatJournalPage(raw: unknown, operationId: string): ChatJournalPage {
  if (!isRecord(raw) || !Array.isArray(raw.events)) {
    throw new Error('Invalid chat journal page')
  }
  const events: ChatJournalEvent[] = []
  let attempt: ChatJournalAttempt | null = null
  for (const item of raw.events) {
    if (!isRecord(item)) continue
    const ev = isRecord(item.event) ? item.event : item
    const type = asNonEmptyString(ev.type) ?? asNonEmptyString(item.kind) ?? ''
    if (type === 'RUN_STARTED' || type === 'run_started') {
      events.push({ kind: 'run_started' })
    } else if (type === 'batch_bound') {
      const executionId = asNonEmptyString(ev.execution_id)
      if (executionId && asNonEmptyString(ev.operation_id) === operationId) {
        events.push({ kind: 'batch_bound', executionId })
      }
    } else if (
      type === 'agent_core_runtime_attempt_started'
      || (type === 'CUSTOM' && asNonEmptyString(ev.name) === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED')
    ) {
      events.push({ kind: 'runtime_attempt_started' })
      const seq = asFiniteNumber(item.seq)
      if (seq !== null) {
        attempt = { seq, runtimeId: asNonEmptyString(ev.runtime_id), attemptIndex: asFiniteNumber(ev.attempt_index) }
      }
    } else if (type === 'TEXT_MESSAGE_CONTENT' || type === 'text_delta') {
      const text = typeof ev.delta === 'string' ? ev.delta : typeof ev.text === 'string' ? ev.text : ''
      events.push({ kind: 'text_delta', text, owner: decodeJournalTextOwner(ev) })
    } else if (type === 'RUN_FINISHED' || type === 'run_finished') {
      events.push({ kind: 'run_finished' })
    } else if (type === 'RUN_ERROR' || type === 'error' || type === 'event_error') {
      events.push({ kind: 'error', detail: asNonEmptyString(ev.message) ?? asNonEmptyString(ev.detail) ?? 'stream error' })
    } else {
      events.push({ kind: 'other' })
    }
  }
  const hasMore = raw.has_more === true
  const nextSeq = asFiniteNumber(raw.next_since_seq)
  const nextOffset = asFiniteNumber(raw.next_since_offset)
  const next: ChatJournalCursor | null = hasMore && nextSeq !== null && nextOffset !== null
    ? { lastSeq: nextSeq, nextOffset }
    : null
  if (hasMore && next === null) {
    throw new Error('Keeper chat journal page has no continuation cursor')
  }
  return { operationId, events, lastSeq: nextSeq, attempt, next }
}

/**
 * Reconstructs the winning reply text from `/keepers/:k/chat/events` journal events.
 * Exact port of `lib/masc_tui/store/cut_reply.ml:7-102` monotonic response ownership:
 * - tracks `{ admitted, closed }`
 * - retires attempts monotonically on `runtime_attempt_started`
 * - drops late/superseded `observed_response` frames without wiping newer text
 * - folds all turns; a journal turn end does not settle the operation.
 */
export function reconstructJournalReply(events: readonly ChatJournalEvent[]): {
  readonly text: string
  /** The last run came to its end, and nothing failed since. */
  readonly finished: boolean
  /** The last run came to its end, whatever became of the request since. */
  readonly lastRunFinished: boolean
  readonly error: string | null
  readonly executionId: string | null
} {
  let pieces: string[] = []
  let ownership: CutReplyOwnership = FRESH_OWNERSHIP
  let executionId: string | null = null
  let lastRunFinished = false
  let error: string | null = null

  for (const ev of events) {
    switch (ev.kind) {
      case 'run_started':
        pieces = []
        ownership = FRESH_OWNERSHIP
        lastRunFinished = false
        error = null
        break
      case 'batch_bound':
        executionId = ev.executionId
        break
      case 'runtime_attempt_started':
        pieces = []
        ownership = retireAttempt(ownership)
        break
      case 'text_delta': {
        const res = admitOwner(ownership, ev.owner)
        if (res.accept) {
          pieces.push(ev.text)
          ownership = res.ownership
        }
        break
      }
      case 'run_finished':
        lastRunFinished = true
        error = null
        break
      case 'error':
        error = ev.detail
        break
      case 'other':
        break
    }
  }
  return { text: pieces.join(''), finished: lastRunFinished && error === null, lastRunFinished, error, executionId }
}

export type RecoveredChatOperationState = 'Queued' | 'Running' | 'Succeeded' | 'Failed' | 'Cancelled'

type RecoveredChatOperation = {
  readonly state: RecoveredChatOperationState
  readonly failureDetail: string | null
  readonly turnRef: string | null
}

export type RecoveredReply = ReturnType<typeof reconstructJournalReply> & RecoveredChatOperation & {
  /** Why the reply may be missing words: the state of the operation was read, and its journal was not to the end. */
  readonly journalProblem: ApiError | null
  /** The position of the last event that the words were read from. */
  readonly lastSeq: number | null
  /** The attempt that said the words. */
  readonly attempt: ChatJournalAttempt | null
}

function decodeRecoveredChatOperation(
  raw: unknown,
  operationId: string,
): RecoveredChatOperation & { readonly executionId: string | null } {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_chat_operation.v1' || raw.operation_id !== operationId) {
    throw new Error('Expected the exact Keeper chat operation')
  }
  switch (raw.state) {
    case 'Queued':
    case 'Running':
    case 'Succeeded':
    case 'Failed':
    case 'Cancelled':
      return {
        state: raw.state,
        failureDetail: asNonEmptyString(raw.failure_detail),
        // A successful Keeper operation records the turn of its committed reply.
        turnRef: raw.state === 'Succeeded' ? asNonEmptyString(raw.outcome_ref) : null,
        executionId: asNonEmptyString(raw.batch_execution_id),
      }
    default:
      throw new Error('Unknown Keeper chat operation state')
  }
}

/** What became of one message to a Keeper. `not_found`: the server has none with this id. */
export function readChatOperation(keeper: string, operationId: string, signal?: AbortSignal) {
  return apiGet(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}`,
    { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: (raw) => decodeRecoveredChatOperation(raw, operationId) },
  )
}

export async function recoverCutReplyFromJournal(
  keeper: string,
  operationId: string,
  options?: {
    readonly signal?: AbortSignal
    readonly ownership?: KeeperOwnership
    /**
     * Reads the words of a request only once it has ended, or only when it has an answer or one on its way. Its state
     * is read either way.
     */
    readonly wordsWhen?: 'ended' | 'running_or_succeeded'
  },
): Promise<Result<RecoveredReply, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessKeeperPrivateContent(options?.ownership, curSession)) {
    const person = options?.ownership?.kind === 'person'
    const unknownOwnership = !options?.ownership || options.ownership.kind === 'unknown'
    return err({
      kind: 'forbidden',
      status: null,
      code: unknownOwnership ? 'ownership_unknown' : person ? 'owner_only' : 'admin_only',
      message: unknownOwnership
        ? 'Keeper 소유권을 확인할 수 없어 대화 저널 복구(/chat/events)가 차단되었습니다.'
        : person
          ? '개인 Keeper의 대화 저널 복구(/chat/events)는 소유자 전용입니다.'
          : '대화 저널 복구(/chat/events)는 관리자 전용입니다.',
      retryable: false,
    })
  }
  // Observe settlement before reading the journal. If the record was still
  // open, even the final turn on the page cannot prove operation success.
  const operation = await readChatOperation(keeper, operationId, options?.signal)
  if (!operation.ok) return operation
  const { state } = operation.value
  const hasEnded = state !== 'Queued' && state !== 'Running'
  const isAskedFor = options?.wordsWhen === undefined
    || (options.wordsWhen === 'ended' ? hasEnded : state === 'Running' || state === 'Succeeded')
  if (!isAskedFor) {
    return ok({
      ...reconstructJournalReply([]), ...operation.value, journalProblem: null, lastSeq: null, attempt: null,
    })
  }
  const isStateEnough = options?.wordsWhen !== undefined && hasEnded
  const allEvents: ChatJournalEvent[] = []
  let lastSeq: number | null = null
  let attempt: ChatJournalAttempt | null = null
  let cursor: ChatJournalCursor | null = null
  let journalProblem: ApiError | null = null

  while (true) {
    const params = new URLSearchParams({
      operation_id: operationId,
      limit: '2000',
    })
    if (cursor) {
      params.set('since_seq', String(cursor.lastSeq))
      params.set('since_offset', String(cursor.nextOffset))
    }
    const res = await apiGet<ChatJournalPage>(
      `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/events?${params.toString()}`,
      { signal: options?.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: (raw) => decodeChatJournalPage(raw, operationId) },
    )
    if (!res.ok) {
      if (res.error.kind === 'epoch_stale' || res.error.kind === 'aborted') return res
      if (isStateEnough || state === 'Failed' || state === 'Cancelled') {
        journalProblem = res.error
        break
      }
      return res
    }
    allEvents.push(...res.value.events)
    lastSeq = res.value.lastSeq
    attempt = res.value.attempt ?? attempt
    const next = res.value.next
    if (!next) break
    if (cursor && (next.lastSeq <= cursor.lastSeq || next.nextOffset <= cursor.nextOffset)) {
      const stalled: ApiError = {
        kind: 'decode', status: null, code: 'chat_journal_cursor_stalled',
        message: 'Keeper chat journal did not advance', retryable: false,
      }
      if (isStateEnough) {
        journalProblem = stalled
        break
      }
      return err(stalled)
    }
    cursor = next
  }

  const reply = reconstructJournalReply(allEvents)
  return ok({
    ...reply,
    finished: journalProblem === null && reply.finished,
    journalProblem,
    lastSeq,
    attempt,
    ...operation.value,
    executionId: operation.value.executionId ?? reply.executionId,
  })
}
