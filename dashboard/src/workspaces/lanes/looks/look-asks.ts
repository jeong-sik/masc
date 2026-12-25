/** What is put down for the Keepers' questions on this screen, kept while their cards open and close, and its sending. */

import { useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { resourceCache } from '../../../core/resource-cache'
import {
  pendingAsks, pushShellToast, refreshPendingHitl, rereadHitlAfterDecision, type PendingAskItem,
} from '../../../shell/shell-state'
import {
  answersOf, EMPTY_ASK_DRAFT, sendAskAnswer, withAnswer, type AskAnswerDraft, type AskAnswerRefusal, type AskDraft,
} from '../../work/ask-answer'

export interface AskProgress {
  readonly draft: AskDraft
  readonly sending: boolean
  readonly refusal: AskAnswerRefusal | null
}

const UNTOUCHED: AskProgress = { draft: EMPTY_ASK_DRAFT, sending: false, refusal: null }

export interface AskAnswering {
  readonly progressOf: (askId: string) => AskProgress
  readonly put: (askId: string, questionId: string, answer: AskAnswerDraft | null) => void
  readonly send: (ask: PendingAskItem) => Promise<void>
}

/** `onRecorded` runs before the question leaves the screen. */
export function useAskAnswering(onRecorded: (askId: string) => void): AskAnswering {
  const [progress, setProgress] = useState<ReadonlyMap<string, AskProgress>>(new Map())
  const progressOf = (askId: string) => progress.get(askId) ?? UNTOUCHED
  const update = (askId: string, change: (now: AskProgress) => AskProgress) =>
    setProgress((now) => new Map(now).set(askId, change(now.get(askId) ?? UNTOUCHED)))
  return {
    progressOf,
    put: (askId, questionId, answer) => update(askId, (now) => ({ ...now, draft: withAnswer(now.draft, questionId, answer) })),
    send: async (ask) => {
      const answered = answersOf(ask.questions, progressOf(ask.askId).draft)
      if (answered.kind === 'missing' || progressOf(ask.askId).sending) return
      const epoch = currentSessionEpoch()
      update(ask.askId, (now) => ({ ...now, sending: true, refusal: null }))
      const outcome = await sendAskAnswer(ask, answered.answers)
      if (!isEpochCurrent(epoch)) return
      const recorded = outcome.kind === 'recorded'
      update(ask.askId, (now) => ({
        draft: recorded || outcome.kind === 'closed' ? EMPTY_ASK_DRAFT : now.draft,
        sending: false,
        refusal: recorded ? null : outcome,
      }))
      if (recorded) {
        onRecorded(ask.askId)
        pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
      }
      if (recorded || outcome.kind === 'closed') {
        pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
      }
      rereadHitlAfterDecision(['asks'])
      resourceCache.invalidateTopic('ask')
      void refreshPendingHitl(undefined, { sources: ['asks'] })
    },
  }
}
