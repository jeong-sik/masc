import { isRecord } from '../lib/type-guards'
import { makeSignedInSession } from './auth-session'

/** The route answers the particular POST, even when a test delays its delivery. */
export function toolReceipt(
  body: unknown, outcome: 'settled' | 'remembered' | 'gone' = 'settled', actor = makeSignedInSession().accountId,
) {
  if (!isRecord(body)) throw new Error('A tool decision needs a request body')
  return {
    keeper: body.name, tool_call_id: body.tool_call_id, approval_id: body.approval_id,
    decision: body.decision, actor, settled: outcome === 'settled', remembered: outcome === 'remembered',
  }
}
