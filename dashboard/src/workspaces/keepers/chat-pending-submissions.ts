/**
 * Requests this browser sent whose acceptance the server has not confirmed.
 *
 * They are kept outside the Keeper tab, so a request keeps its owner when the
 * tab unmounts. The entries belong to the active browser session epoch; an
 * account or workspace change retires them.
 */

import { isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { holdUnsaved } from '../../core/unsaved'
import { isRecord } from '../../lib/type-guards'
import type { ChatRead, ChatReadRun } from './chat-reads'
import { acceptedReplyState, cancelledUserEntry } from './chat-stream-notices'
import { fetchQueuedChatOperations } from './chat-queue-api'
import { hasSettledOperation, waitingWordsTurn } from './chat-receipts'
import { recoverCutReplyFromJournal, type RecoveredChatOperationState } from './chat-reply-journal'
import type { ChatTranscriptEntry, KeeperOwnership } from './types'

interface PendingStreamSubmission {
  readonly keeperName: string
  readonly user: ChatTranscriptEntry
  readonly assistant: ChatTranscriptEntry
  readonly state?: RecoveredChatOperationState
  readonly inFlight: boolean
  /** Takes the message back to where it was written. */
  readonly giveBack: (reason: string) => void
}

type SubmissionListener = (keeperName: string, reads: readonly ChatRead[]) => void

const submissions = new Map<string, PendingStreamSubmission>()
const listeners = new Set<SubmissionListener>()
holdUnsaved({
  isHeld: () => [...submissions.values()].some(({ state }) => state === undefined),
  forget: () => submissions.clear(),
})

export function pendingSubmission(operationId: string): PendingStreamSubmission | undefined {
  return submissions.get(operationId)
}

export function trackSubmission(operationId: string, submission: PendingStreamSubmission): void {
  submissions.set(operationId, submission)
}

export function dropSubmission(operationId: string): void {
  submissions.delete(operationId)
}

/** The Keeper's requests whose own connection has ended. */
export function releasedSubmissions(keeperName: string): readonly (readonly [string, PendingStreamSubmission])[] {
  return [...submissions].filter(([, candidate]) => candidate.keeperName === keeperName && !candidate.inFlight)
}

/** Forgets the requests that `messages` already holds a server receipt for. */
export function dropRecordedSubmissions(keeperName: string, messages: readonly ChatTranscriptEntry[]): void {
  for (const [id, candidate] of submissions) {
    const executionId = candidate.assistant.replyOperationId
    if (candidate.keeperName === keeperName
      && (hasSettledOperation(messages, id)
        || (executionId && hasSettledOperation(messages, executionId)))) {
      submissions.delete(id)
    }
  }
}

export function onSubmissionReleased(listener: SubmissionListener): () => void {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

export function notifySubmission(keeperName: string, reads: readonly ChatRead[]): void {
  for (const listener of listeners) listener(keeperName, reads)
}

export function releaseSubmission(
  operationId: string,
  startEpoch: number,
  reads: readonly ChatRead[] = ['delivery'],
): void {
  if (!isEpochCurrent(startEpoch)) return
  const existing = submissions.get(operationId)
  if (!existing || !existing.inFlight) return
  submissions.set(operationId, { ...existing, inFlight: false })
  notifySubmission(existing.keeperName, reads)
}

/** Adds the request's own rows unless the transcript already accounts for them. */
export function projectPendingSubmission(
  messages: readonly ChatTranscriptEntry[],
  operationId: string,
  pending: PendingStreamSubmission,
): readonly ChatTranscriptEntry[] {
  if (hasSettledOperation(messages, operationId)
    || (pending.assistant.replyOperationId && hasSettledOperation(messages, pending.assistant.replyOperationId))) {
    return messages
  }
  const alreadyAccepted = messages.some((entry) =>
    entry.deliveryProvenance?.delivery_key.kind === 'operation'
    && entry.deliveryProvenance.delivery_key.operation_id === operationId
    && entry.deliveryProvenance.transcript_slot.kind === 'accepted_user')
  const visibleUser = messages.some((entry) => entry.id === pending.user.id)
  const visibleAssistant = messages.some((entry) => entry.id === pending.assistant.id
    || (pending.assistant.turnRef !== undefined && waitingWordsTurn(entry) === pending.assistant.turnRef))
  return [
    ...messages,
    ...(!visibleUser && !alreadyAccepted ? [pending.user] : []),
    ...(!visibleAssistant ? [pending.assistant] : []),
  ]
}

/** Brings the request's rows to what `confirmSubmission` learned. */
export function projectConfirmedSubmission(
  messages: readonly ChatTranscriptEntry[],
  operationId: string,
  confirmed: PendingStreamSubmission,
): readonly ChatTranscriptEntry[] {
  const { user, assistant } = confirmed
  const entries = messages.map((entry) => entry.id === user.id
    ? { ...entry, deliveryState: user.deliveryState, errorDetail: user.errorDetail }
    : entry.id === assistant.id
      ? { ...entry, ...assistant, content: assistant.content || entry.content,
        turnRef: assistant.turnRef ?? entry.turnRef, toolCalls: entry.toolCalls }
      : entry)
  return projectPendingSubmission(entries, operationId, confirmed)
}

/**
 * The server read this Keeper's requests and has none with this id. It names both in its answer. A 404 that does not
 * is about something else, such as a Keeper that is not running, whose requests nobody read.
 */
function isNeverReceived({ body }: ApiError, keeperName: string, operationId: string): boolean {
  const absent = isRecord(body) ? body.absent_operation : undefined
  return isRecord(absent) && absent.keeper_name === keeperName && absent.operation_id === operationId
}

/**
 * Asks the journal, then the queue, what became of a request and records the
 * answer. `null` when the read is no longer current or another answer for the
 * same request came first, and `never_received` when the server does not have
 * it, which ends the request.
 */
export async function confirmSubmission(
  operationId: string,
  candidate: PendingStreamSubmission,
  ownership: KeeperOwnership | undefined,
  { signal, isCurrent }: ChatReadRun,
): Promise<{ readonly submission: PendingStreamSubmission; readonly terminal: boolean } | 'never_received' | null> {
  const { keeperName } = candidate
  const superseded = () => !isCurrent() || submissions.get(operationId) !== candidate
  const recovered = await recoverCutReplyFromJournal(keeperName, operationId, {
    signal, wordsWhen: 'ended', ownership,
  })
  if (superseded()) return null
  if (!recovered.ok && (recovered.error.kind === 'epoch_stale' || recovered.error.kind === 'aborted')) {
    return null
  }
  if (!recovered.ok && isNeverReceived(recovered.error, keeperName, operationId)) {
    dropSubmission(operationId)
    return 'never_received'
  }
  const queue = recovered.ok ? null : await fetchQueuedChatOperations(keeperName, signal)
  if (superseded()) return null
  const queued = queue?.ok ? queue.value.find((entry) => entry.operationId === operationId) : undefined
  const state = recovered.ok ? recovered.value.state : candidate.state ?? (queued ? 'Queued' : undefined)
  const observation = state === undefined ? null : acceptedReplyState(state)
  const terminal = state !== undefined && state !== 'Queued' && state !== 'Running'
  const replyRecovered = candidate.assistant.deliveryState === 'Cut_recovered'
    || (recovered.ok && recovered.value.finished)
  const uncertain = '수락 여부 확인 중 — 같은 요청의 상태를 다시 확인합니다.'
  const user: ChatTranscriptEntry = state === 'Cancelled' ? cancelledUserEntry(candidate.user) : {
    ...candidate.user,
    deliveryState: state === undefined ? 'Confirming_delivery' : state === 'Queued' ? 'Queued' : 'Delivered',
    errorDetail: observation ? undefined : uncertain,
  }
  const assistant: ChatTranscriptEntry = {
    ...candidate.assistant,
    content: (recovered.ok ? recovered.value.text : '') || candidate.assistant.content,
    replyOperationId: (recovered.ok ? recovered.value.executionId : null) ?? candidate.assistant.replyOperationId,
    turnRef: (recovered.ok ? recovered.value.turnRef : null) ?? candidate.assistant.turnRef,
    deliveryState: state === 'Succeeded' && replyRecovered
      ? 'Cut_recovered' : observation?.delivery ?? 'Confirming_delivery',
    cutStream: !terminal || (state === 'Succeeded' && !replyRecovered),
    errorDetail: (recovered.ok ? recovered.value.failureDetail : null) ?? observation?.detail
      ?? (observation ? undefined : uncertain),
  }
  const submission: PendingStreamSubmission = { ...candidate, user, assistant, state, inFlight: false }
  submissions.set(operationId, submission)
  return { submission, terminal }
}
