import { isRecord } from '../lib/type-guards'
import { makeSignedInSession } from './auth-session'

export function answerReceipt(body: unknown, actor = makeSignedInSession().accountId) {
  if (!isRecord(body) || !Array.isArray(body.answers)) throw new Error('Expected an Ask answer request')
  const ids = body.answers.map((entry: unknown) => {
    if (!isRecord(entry) || typeof entry.question_id !== 'string') throw new Error('Missing question ID')
    return entry.question_id
  })
  return {
    recorded: true, keeper: body.name, ask_id: body.ask_id, actor,
    answer_count: ids.length, answered_question_ids: ids, open_remaining: 0,
  }
}
