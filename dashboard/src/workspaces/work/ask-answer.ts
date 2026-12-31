/**
 * An answer to the questions of an ask: what is put down for each, the answers the server reads, and the sending of
 * them to a Keeper. `ask-progress.ts` keeps what is put down and sends through here.
 */
import { decodeAskAnswerRefusal, readAskAnswerRecorded } from '../../api/keeper-asks'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, decodeFailed } from '../../core/transport'
import type { AskQuestionItem, KeeperAskItem } from './types'

/**
 * What is put down for one question. A choice does not clear what was written, nor words a choice, and what a skip
 * sets aside is there again when the skip is taken back.
 */
export interface AskAnswerDraft {
  readonly choiceIds: readonly string[]
  readonly text: string
  readonly isSkipped: boolean
}

export const NO_ANSWER: AskAnswerDraft = { choiceIds: [], text: '', isSkipped: false }

/** What is put down for one ask so far, by question id. */
export type AskDraft = ReadonlyMap<string, AskAnswerDraft>

export const EMPTY_ASK_DRAFT: AskDraft = new Map()

export function withAnswer(draft: AskDraft, questionId: string, change: Partial<AskAnswerDraft>): AskDraft {
  return new Map(draft).set(questionId, { ...(draft.get(questionId) ?? NO_ANSWER), ...change })
}

type AskResponse =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

/** The server takes choices or words. Words beside a choice go under its name, so the Keeper hears both. */
function responseOf(question: AskQuestionItem, answer: AskAnswerDraft): AskResponse | null {
  if (answer.isSkipped) return { kind: 'skipped' }
  const chosen = question.choices.filter(({ choiceId }) => answer.choiceIds.includes(choiceId))
  const words = answer.text.trim()
  if (words !== '') {
    const names = chosen.map(({ label }) => label).join(', ')
    return { kind: 'wrote', text: names === '' ? words : `${names}\n${words}` }
  }
  return chosen.length === 0 ? null : { kind: 'chose', choice_ids: chosen.map(({ choiceId }) => choiceId) }
}

/** Answers as the server takes them, one for each question. */
export type AskAnswers = readonly { readonly question_id: string; readonly response: AskResponse }[]

/** The answers to send, or the questions that have none yet. A question is skipped only when the operator says so. */
export function answersOf(questions: readonly AskQuestionItem[], draft: AskDraft):
  | { readonly kind: 'complete'; readonly answers: AskAnswers }
  | { readonly kind: 'missing'; readonly questionIds: readonly string[] } {
  const missing: string[] = []
  const answers = questions.flatMap((question) => {
    const { questionId } = question
    const response = responseOf(question, draft.get(questionId) ?? NO_ANSWER)
    if (response !== null) return [{ question_id: questionId, response }]
    missing.push(questionId)
    return []
  })
  return missing.length === 0 ? { kind: 'complete', answers } : { kind: 'missing', questionIds: missing }
}

/** What a form says when its question left the list. */
export const ASK_OVER = '이미 답했거나 철회된 질문입니다.'

/** Why an answer that was sent is not on record, as far as this page knows. */
export interface AskAnswerRefusal {
  /**
   * - `closed`: the question was answered or withdrawn before, and takes no other answer.
   * - `unsure`: whether the question still waits has to be read again.
   * - `refused`: the answer was not recorded. The same one can be sent again.
   */
  readonly kind: 'closed' | 'unsure' | 'refused'
  readonly message: string
}

export type AskAnswerOutcome = { readonly kind: 'recorded' } | AskAnswerRefusal

/** What is put down for one ask, and what came of sending it. */
export interface AskProgress {
  readonly draft: AskDraft
  readonly sending: boolean
  readonly refusal: AskAnswerRefusal | null
}

export async function sendAskAnswer(
  ask: Pick<KeeperAskItem, 'askId' | 'keeper'>,
  answers: AskAnswers,
): Promise<AskAnswerOutcome> {
  const payload = {
    name: ask.keeper,
    ask_id: ask.askId,
    answers,
  }
  const res = await runOutboxMutation<unknown>(
    {
      domain: 'approval',
      actionKind: 'ask_answer',
      targetId: ask.askId,
      payload,
      classifySuccess: (value) =>
        readAskAnswerRecorded(value, ask.askId) === true
          ? 'confirmed'
          : { kind: 'reconciling', error: decodeFailed('답변 기록 여부를 확인할 수 없습니다.') },
      classifyError: (error) => {
        const refusal = decodeAskAnswerRefusal(error.status, error.body, ask.askId)
        if (refusal === 'recording_unconfirmed') return 'reconciling'
        if (refusal !== null) return 'rejected'
        if (error.status !== null && error.status >= 500 && readAskAnswerRecorded(error.body, ask.askId) === false) {
          return 'rejected'
        }
        return error.kind === 'decode' || error.kind === 'network' || error.kind === 'timeout'
          || error.kind === 'aborted' || (error.status !== null && error.status >= 500)
          ? 'reconciling'
          : 'rejected'
      },
    },
    () =>
      apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', payload, {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      }),
  )
  const unconfirmed: AskAnswerRefusal = {
    kind: 'unsure',
    message: '답변 기록 여부를 확인할 수 없습니다. 질문 상태를 다시 확인합니다.',
  }
  if (res.ok) {
    return readAskAnswerRecorded(res.value, ask.askId) === true ? { kind: 'recorded' } : unconfirmed
  }
  const { kind, status, body, message } = res.error
  switch (decodeAskAnswerRefusal(status, body, ask.askId)) {
    case 'keeper_shutting_down':
      return {
        kind: 'refused',
        message: `${ask.keeper}가 종료 중이라 답변을 기록하지 않았습니다. Keeper가 다시 켜진 뒤 보내 주세요.`,
      }
    case 'answered':
      return { kind: 'closed', message: '이미 답변이 기록된 질문입니다. 방금 보낸 답은 기록되지 않았습니다.' }
    case 'withdrawn':
      return { kind: 'closed', message: '철회된 질문입니다. 방금 보낸 답은 기록되지 않았습니다.' }
    case 'recording_unconfirmed':
      return unconfirmed
    case null: {
      const unconfirmedServerFailure = status !== null && status >= 500
        && readAskAnswerRecorded(body, ask.askId) !== false
      if (kind === 'decode' || kind === 'network' || kind === 'timeout'
        || kind === 'aborted' || unconfirmedServerFailure) return unconfirmed
      if (kind === 'conflict_cas' || status === 409) return { kind: 'unsure', message: '질문 상태를 다시 확인합니다.' }
      return { kind: 'refused', message: `Ask 답변 제출 실패: ${message}` }
    }
  }
}
