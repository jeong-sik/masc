import { isRecord } from '../lib/type-guards'

type AskAnswerRefusal = 'answered' | 'withdrawn' | 'recording_unconfirmed' | 'keeper_shutting_down'

export function isRecordedAskAnswer(body: unknown, askId: string): boolean {
  return isRecord(body) && body.ask_id === askId && body.recorded === true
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
