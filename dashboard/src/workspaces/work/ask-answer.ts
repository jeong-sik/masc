/**
 * An answer to the questions of an ask: what is put down for each, the answers the server reads, and the sending of
 * them to a Keeper. The Inbox and the line under the top bar (`shell/ask-strip.ts`) send through here.
 */
import { decodeAskAnswerRefusal, readAskAnswerRecorded } from '../../api/keeper-asks'
import { apiMutate } from '../../core/transport'
import type { AskQuestionItem, KeeperAskItem } from './types'

/** The answer put down for one question. */
export type AskAnswerDraft =
  | { readonly kind: 'chose'; readonly choiceIds: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

/** What is put down for one ask so far, by question id. */
export type AskDraft = ReadonlyMap<string, AskAnswerDraft>

export const EMPTY_ASK_DRAFT: AskDraft = new Map()

export function withAnswer(draft: AskDraft, questionId: string, answer: AskAnswerDraft | null): AskDraft {
  const next = new Map(draft)
  if (answer === null) next.delete(questionId)
  else next.set(questionId, answer)
  return next
}

type AskResponse =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

function responseOf(answer: AskAnswerDraft | undefined): AskResponse | null {
  if (answer === undefined) return null
  switch (answer.kind) {
    case 'chose': return answer.choiceIds.length === 0 ? null : { kind: 'chose', choice_ids: answer.choiceIds }
    case 'wrote': {
      const text = answer.text.trim()
      return text === '' ? null : { kind: 'wrote', text }
    }
    case 'skipped': return { kind: 'skipped' }
  }
}

/** Answers as the server takes them, one for each question. */
export type AskAnswers = readonly { readonly question_id: string; readonly response: AskResponse }[]

/** The answers to send, or how many questions have none yet. A question is skipped only when the operator says so. */
export function answersOf(questions: readonly AskQuestionItem[], draft: AskDraft):
  | { readonly kind: 'complete'; readonly answers: AskAnswers }
  | { readonly kind: 'missing'; readonly count: number } {
  const answers = questions.flatMap(({ questionId }) => {
    const response = responseOf(draft.get(questionId))
    return response === null ? [] : [{ question_id: questionId, response }]
  })
  return answers.length === questions.length
    ? { kind: 'complete', answers }
    : { kind: 'missing', count: questions.length - answers.length }
}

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
  const res = await apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', {
    name: ask.keeper,
    ask_id: ask.askId,
    answers,
  })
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
      return { kind: 'closed', message: '이미 답변이 기록된 질문입니다.' }
    case 'withdrawn':
      return { kind: 'closed', message: '철회된 질문입니다.' }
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
