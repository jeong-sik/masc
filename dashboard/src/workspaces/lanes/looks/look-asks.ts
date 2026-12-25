/**
 * What is put down for the Keepers' questions on the pictures, and its sending. It is kept off the screen, so an answer
 * that was begun is there when the person comes back. A change of account, role or workspace drops it.
 */

import { signal } from '@preact/signals-react'
import { useLayoutEffect } from 'react'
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

/** The card on the screen now, for an answer that is recorded or refused after the press that sent it. */
export interface AskCardOnScreen {
  readonly shows: (askId: string) => boolean
  readonly close: () => void
}

interface PutDown {
  readonly epoch: number
  readonly progress: ReadonlyMap<string, AskProgress>
}

const nothing: PutDown = { epoch: 0, progress: new Map() }
const putDown = signal<PutDown>(nothing)
let onScreen: AskCardOnScreen | null = null

const progressIn = ({ epoch, progress }: PutDown, askId: string) => (isEpochCurrent(epoch) ? progress.get(askId) : undefined) ?? UNTOUCHED

function update(askId: string, change: (now: AskProgress) => AskProgress): void {
  const epoch = currentSessionEpoch()
  const now = putDown.peek()
  putDown.value = { epoch, progress: new Map(now.epoch === epoch ? now.progress : []).set(askId, change(progressIn(now, askId))) }
}

const answering: AskAnswering = {
  progressOf: (askId) => progressIn(putDown.value, askId),
  put: (askId, questionId, answer) => update(askId, (now) => ({ ...now, draft: withAnswer(now.draft, questionId, answer) })),
  send: async (ask) => {
    const { draft, sending } = progressIn(putDown.peek(), ask.askId)
    const answered = answersOf(ask.questions, draft)
    if (answered.kind === 'missing' || sending) return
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
    const shown = onScreen?.shows(ask.askId) === true
    if (outcome.kind === 'recorded') {
      // Before the question leaves the screen.
      if (shown) onScreen?.close()
      pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
    } else if (!shown) {
      // The card says why when it is open. Without it nobody would hear.
      pushShellToast(`${ask.keeper} 질문: ${outcome.message}`, 'error')
    }
    if (recorded || outcome.kind === 'closed') {
      pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
    }
    rereadHitlAfterDecision(['asks'])
    resourceCache.invalidateTopic('ask')
    void refreshPendingHitl(undefined, { sources: ['asks'] })
  },
}

export function useAskAnswering(card: AskCardOnScreen): AskAnswering {
  useLayoutEffect(() => {
    onScreen = card
    return () => { if (onScreen === card) onScreen = null }
  }, [card])
  return answering
}

export function resetAskAnsweringForTests(): void {
  putDown.value = nothing
  onScreen = null
}
