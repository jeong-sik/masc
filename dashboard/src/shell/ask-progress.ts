/**
 * What this person has put down for the Keepers' questions, and the sending of it.
 *
 * The Inbox, the line under the top bar and a look on the Lanes screen share it, so an answer begun in one goes on in
 * the others, on every screen. A change of account or workspace drops it.
 */

import { batch } from '@preact/signals-react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import { holdUnsaved } from '../core/unsaved'
import {
  answersOf, ASK_OVER, EMPTY_ASK_DRAFT, sendAskAnswer, withAnswer,
  type AskAnswerDraft, type AskAnswerOutcome, type AskProgress,
} from '../workspaces/work/ask-answer'
import type { KeeperAskItem } from '../workspaces/work/types'
import {
  askProgress, hitlSourceStatus, lastInboxRequest, pendingAsks, pushShellToast, recordedAsks, refreshPendingHitl,
  rereadHitlAfterDecision,
} from './shell-state'

const UNTOUCHED: AskProgress = { draft: EMPTY_ASK_DRAFT, sending: false, refusal: null }

export function askProgressOf(askId: string): AskProgress {
  const kept = askProgress.value
  return (kept?.epoch === sessionEpoch.value ? kept.of.get(askId) : undefined) ?? UNTOUCHED
}

function change(askId: string, to: (now: AskProgress) => AskProgress): void {
  const epoch = currentSessionEpoch()
  const kept = askProgress.peek()
  const of = new Map(kept?.epoch === epoch ? kept.of : [])
  askProgress.value = { epoch, of: of.set(askId, to(of.get(askId) ?? UNTOUCHED)) }
}

export function putDownAnswer(askId: string, questionId: string, answer: Partial<AskAnswerDraft>): void {
  change(askId, (now) => ({ ...now, draft: withAnswer(now.draft, questionId, answer) }))
}

/** Only a list that was read tells that a question no longer waits. A session that cannot be read empties the list. */
const isOver = (askId: string): boolean =>
  hitlSourceStatus.value.asks.kind === 'ok' && !pendingAsks.value.some((row) => row.askId === askId)

/** Why a question takes no answer any more. Null while it waits, and while an answer to it is on its way. */
export function whyAskClosed(askId: string): string | null {
  const { sending, refusal } = askProgressOf(askId)
  if (refusal?.kind === 'closed') return refusal.message
  return !sending && isOver(askId) ? ASK_OVER : null
}

holdUnsaved({
  // Words for a question that takes no answer any more are no reason to stay on the page.
  isHeld: () => [...askProgress.peek()?.of ?? []].some(([askId, { draft }]) =>
    [...draft.values()].some(({ text }) => text.trim() !== '') && !isOver(askId)),
  forget: () => { askProgress.value = null },
})

/**
 * A question of a kind added to the server after this build is left out of `questions`. The server takes only an
 * answer to them all.
 */
export const hasUnreadQuestion = (ask: Pick<KeeperAskItem, 'questions' | 'questionCount'>): boolean =>
  ask.questions.length < ask.questionCount
export const UNREAD_QUESTION = '이 화면이 읽지 못한 질문이 있습니다. 페이지를 다시 불러오세요.'

/** For what came of an answer that no form, card or screen tells by itself. */
export function toastOutcome(ask: Pick<KeeperAskItem, 'keeper'>, outcome: AskAnswerOutcome): void {
  if (outcome.kind === 'recorded') pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
  else pushShellToast(`${ask.keeper} 질문: ${outcome.message}`, 'error')
}

/**
 * Sends what is put down for a question. `settle` is given what came of it, to tell it, and `keep`, which writes that
 * down and takes an answered question off the list: the place that shows the question changes in the same step. What was
 * put down stays unless it was recorded. When another person, role or workspace has come meanwhile, nothing more happens.
 */
export async function sendPutDown(
  ask: Pick<KeeperAskItem, 'askId' | 'keeper' | 'questions' | 'questionCount'>,
  settle: (outcome: AskAnswerOutcome, keep: () => void) => void,
): Promise<void> {
  const { draft, sending } = askProgressOf(ask.askId)
  const answered = answersOf(ask.questions, draft)
  if (sending || hasUnreadQuestion(ask) || answered.kind === 'missing') return
  const epoch = currentSessionEpoch()
  change(ask.askId, (now) => ({ ...now, sending: true, refusal: null }))
  const outcome = await sendAskAnswer(ask, answered.answers)
  if (!isEpochCurrent(epoch)) return
  settle(outcome, () => batch(() => {
    if (outcome.kind === 'recorded' || outcome.kind === 'closed') {
      pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
    }
    if (outcome.kind === 'recorded') {
      recordedAsks.value = new Set(recordedAsks.peek()).add(ask.askId)
      // The Inbox does not open on it again.
      const left = lastInboxRequest.peek()?.entry
      if (left?.kind === 'keeper_ask' && left.item.askId === ask.askId) lastInboxRequest.value = null
    }
    change(ask.askId, (now) => outcome.kind === 'recorded' ? UNTOUCHED : { ...now, sending: false, refusal: outcome })
  }))
  rereadHitlAfterDecision(['asks'])
  resourceCache.invalidateTopic('ask')
  void refreshPendingHitl(undefined, { sources: ['asks'] })
}
