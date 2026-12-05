// What the server's answer to the check of a model reads as.
import { describe, expect, it } from 'vitest'
import { readChecked } from './account-check'

const schema = 'masc.runtime_verification.v1'
const verification = (status: string, failure: unknown) => ({
  schema, runtime_id: 'acct_1.claude-sonnet-5', model: 'claude-sonnet-5', observed_model: null, status,
  checks: { response: false, tool_called: false, tool_roundtrip: false }, failure,
})
const passedBody = (record = 'made') =>
  ({ verification: verification('verified', null), runtime: { runtime_id: 'acct_1.claude-sonnet-5', record } })
const failedBody = (code = 'rate_limited', status = 'failed', message: unknown = 'The provider is rate limiting this account.') =>
  ({ verification: verification(status, { code, message, detail: null }), runtime: null })

describe('reading the answer of a check', () => {
  it('reads a call that passed, and whether it made the Runtime', () => {
    expect([readChecked(passedBody('made')), readChecked(passedBody('existing'))]).toEqual([
      { kind: 'passed', made: true },
      { kind: 'passed', made: false },
    ])
  })

  it.each([
    ['rate_limited', 'failed'],
    ['timed_out', 'failed'],
    ['key_refused', 'failed'],
    ['tool_result_not_consumed', 'failed'],
    ['client_not_authenticated', 'unavailable'],
    ['account_not_authorized', 'unavailable'],
  ])('reads a call that did not pass, %s', (code, status) => {
    expect(readChecked(failedBody(code, status))).toEqual({ kind: 'failed', failure: code, reason: 'The provider is rate limiting this account.' })
  })

  it('keeps a code it does not know apart', () => {
    expect(readChecked(failedBody('a_code_of_tomorrow'))).toEqual({ kind: 'failed', failure: 'unrecognised', reason: 'The provider is rate limiting this account.' })
  })

  it.each([['an empty sentence', ''], ['no sentence', null]])('reads a failure with %s as one without a reason', (_name, message) => {
    expect(readChecked(failedBody('rate_limited', 'failed', message))).toEqual({ kind: 'failed', failure: 'rate_limited', reason: null })
  })

  it.each([
    ['no object', 'verified'],
    ['no verification', { runtime: null }],
    ['another schema', { ...passedBody(), verification: { ...verification('verified', null), schema: 'masc.runtime_verification.v2' } }],
    ['a pass with a failure', { ...passedBody(), verification: verification('verified', { code: 'timed_out', message: 'late' }) }],
    ['a pass with no Runtime', { ...passedBody(), runtime: null }],
    ['a pass whose Runtime has no id', { ...passedBody(), runtime: { runtime_id: '', record: 'made' } }],
    ['a pass whose Runtime was recorded in a way not known', { ...passedBody(), runtime: { runtime_id: 'acct_1.claude-sonnet-5', record: 'moved' } }],
    ['a failure with a Runtime', { ...failedBody(), runtime: { runtime_id: 'acct_1.claude-sonnet-5', record: 'made' } }],
    ['a failure with no failure', { ...failedBody(), verification: verification('failed', null) }],
    ['a failure whose code is not text', { ...failedBody(), verification: verification('failed', { code: 7, message: 'seven' }) }],
    ['a status not known', { ...passedBody(), verification: verification('skipped', null) }],
    ['a call that could not be made said as failed', failedBody('missing_credential', 'failed')],
    ['a call that was made said as unavailable', failedBody('timed_out', 'unavailable')],
  ])('refuses an answer with %s', (_name, body) => {
    expect(readChecked(body)).toBeNull()
  })
})
