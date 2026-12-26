/**
 * What this person has put down for the Keepers' questions, and the sending of it.
 *
 * The line under the top bar and a look on the Lanes screen share it, so an answer begun in one goes on in the other,
 * on every screen. A change of account or workspace drops it. The Inbox has a form of its own.
 */

import { batch } from '@preact/signals-react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import {
  answersOf, EMPTY_ASK_DRAFT, sendAskAnswer, withAnswer,
  type AskAnswerDraft, type AskAnswerOutcome, type AskAnswerRefusal, type AskProgress,
} from '../workspaces/work/ask-answer'
import {
  askProgress, pendingAsks, pushShellToast, refreshPendingHitl, rereadHitlAfterDecision, type PendingAskItem,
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

export function putDownAnswer(askId: string, questionId: string, answer: AskAnswerDraft | null): void {
  change(askId, (now) => ({ ...now, draft: withAnswer(now.draft, questionId, answer) }))
}

/**
 * A question of a kind added to the server after this build is left out of `questions`. The server takes only an
 * answer to them all.
 */
export const hasUnreadQuestion = (ask: PendingAskItem): boolean => ask.questions.length < ask.questionCount
export const UNREAD_QUESTION = '이 화면이 읽지 못한 질문이 있습니다. 페이지를 다시 불러오세요.'

/** For a refusal that no form or card on the screen shows. */
export function toastRefusal(ask: PendingAskItem, refusal: AskAnswerRefusal): void {
  pushShellToast(`${ask.keeper} 질문: ${refusal.message}`, 'error')
}

/**
 * Sends what is put down for a question. `settle` is given what came of it, and `keep`, which writes that down and
 * takes an answered question off the screen: the place that shows the question changes in the same step. When another
 * person, role or workspace has come meanwhile, nothing more happens.
 */
export async function sendPutDown(
  ask: PendingAskItem,
  settle: (outcome: AskAnswerOutcome, keep: () => void) => void,
): Promise<void> {
  const { draft, sending } = askProgressOf(ask.askId)
  const answered = answersOf(ask.questions, draft)
  if (sending || hasUnreadQuestion(ask) || answered.kind === 'missing') return
  const epoch = currentSessionEpoch()
  change(ask.askId, (now) => ({ ...now, sending: true, refusal: null }))
  const outcome = await sendAskAnswer(ask, answered.answers)
  if (!isEpochCurrent(epoch)) return
  const recorded = outcome.kind === 'recorded'
  const over = recorded || outcome.kind === 'closed'
  settle(outcome, () => batch(() => {
    if (over) pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
    change(ask.askId, (now) => ({
      draft: over ? EMPTY_ASK_DRAFT : now.draft,
      sending: false,
      refusal: recorded ? null : outcome,
    }))
  }))
  if (recorded) pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
  rereadHitlAfterDecision(['asks'])
  resourceCache.invalidateTopic('ask')
  void refreshPendingHitl(undefined, { sources: ['asks'] })
}
