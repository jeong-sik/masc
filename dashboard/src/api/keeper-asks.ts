import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { authSession } from '../core/auth'
import { runOutboxMutation } from '../core/mutation-outbox'
import { apiMutate, decodeFailed, type ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'

type AskAnswerRefusal = 'answered' | 'withdrawn' | 'recording_unconfirmed' | 'keeper_shutting_down'

export type AskResponse =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

export type AskAnswers = readonly { readonly question_id: string; readonly response: AskResponse }[]
type Target = { readonly keeper: string; readonly askId: string }

export function askTarget(ask: Target): string {
  return JSON.stringify(['keeper_ask', ask.keeper, ask.askId])
}

/** The response contains the IDs accepted by the store, not the answers.
 * A question can appear only once, independently of submission order. */
function confirmedAnswer(raw: unknown, ask: Target, actor: string, expected: ReadonlySet<string>): boolean {
  if (!isRecord(raw) || raw.ask_id !== ask.askId || raw.keeper !== ask.keeper || raw.actor !== actor
    || raw.recorded !== true || raw.answer_count !== expected.size
    || 'error' in raw || 'error_code' in raw || 'state' in raw
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)
    || (raw.open_remaining !== null && (typeof raw.open_remaining !== 'number'
      || !Number.isSafeInteger(raw.open_remaining) || raw.open_remaining < 0))) return false
  const ids = raw.answered_question_ids
  return Array.isArray(ids) && ids.length === expected.size && new Set(ids).size === expected.size
    && ids.every(id => typeof id === 'string' && expected.has(id))
}

/** Interpret only explicit Ask states from a receipt for this question. */
export function decodeAskAnswerRefusal(
  status: number | null | undefined,
  body: unknown,
  askId: string,
): AskAnswerRefusal | null {
  if (!isRecord(body) || body.ask_id !== askId) return null
  switch (body.state) {
    case 'answered': return status === 409 && body.recorded === true ? 'answered' : null
    case 'withdrawn': return status === 409 && body.recorded === false ? 'withdrawn' : null
    case 'recording_unconfirmed': return status === 500 ? 'recording_unconfirmed' : null
    case 'keeper_shutting_down': return status === 503 && body.recorded === false ? 'keeper_shutting_down' : null
    default: return null
  }
}

/** An admission failure naming this ask and explicitly denying a recording
 * is different from losing the response after the append. */
export function askNeedsRecheck(ask: Target, error: ApiError): boolean {
  const { body, status, kind } = error
  if (isRecord(body) && 'keeper' in body && body.keeper !== ask.keeper) return true
  const refusal = decodeAskAnswerRefusal(status, body, ask.askId)
  if (refusal !== null) return refusal === 'recording_unconfirmed'
  if (status === 500 && isRecord(body) && body.ask_id === ask.askId && body.recorded === false
    && !('state' in body)) return false
  return kind === 'decode' || kind === 'network' || kind === 'timeout' || kind === 'aborted'
    || status === 408 || status === 409 || (status !== null && status >= 500)
}

export async function recordKeeperAnswer(ask: Target, answers: AskAnswers): Promise<Result<void, ApiError>> {
  const session = authSession.peek()
  const ids = new Set(answers.map(answer => answer.question_id))
  if (session.kind !== 'signed_in' || !session.accountId.trim() || !ask.keeper.trim() || !ask.askId.trim()
    || !ids.size || ids.size !== answers.length || answers.some(answer => !answer.question_id.trim())) {
    return err({ kind: 'validation', status: null, code: 'invalid_answer_target',
      message: '답변할 계정과 질문 항목을 다시 확인하세요.', retryable: false })
  }
  const payload = { name: ask.keeper, ask_id: ask.askId, answers }
  return runOutboxMutation<void>({
    domain: 'approval', actionKind: 'ask_answer', targetId: askTarget(ask), payload,
    classifyError: error => askNeedsRecheck(ask, error) ? 'reconciling' : 'rejected',
  }, async () => {
    const result = await apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', payload, {
      timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode: (raw, status) => status === 200 ? raw : null,
    })
    if (!result.ok) return result
    return confirmedAnswer(result.value, ask, session.accountId, ids)
      ? ok(undefined) : err(decodeFailed('답변 기록 여부를 확인할 수 없습니다.'))
  })
}
