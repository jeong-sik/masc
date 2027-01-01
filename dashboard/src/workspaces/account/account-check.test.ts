// What the server's answer to the check of a model reads as.
import { describe, expect, it } from 'vitest'
import { readChecked as decode } from './account-check'

const request = { provider_account_id: 'acct_1', model: 'claude-sonnet-5', effort: 'high', thinking: false }
const readChecked = (json: unknown) => decode(json, request)

const schema = 'masc.runtime_verification.v1'
const verification = (status: string, failure: unknown) => ({
  schema, runtime_id: 'acct_1.claude-sonnet-5', model: 'claude-sonnet-5', observed_model: null, status,
  checks: { response: false, tool_called: false, tool_roundtrip: false }, failure,
})
const passedBody = (record = 'made') => ({
  request,
  verification: {
    ...verification('verified', null),
    model: 'configured-alias',
    observed_model: 'served-model',
    checks: { response: true, tool_called: true, tool_roundtrip: true },
  },
  runtime: { runtime_id: 'acct_1.claude-sonnet-5', record },
})
const failedBody = (code = 'rate_limited', status = 'failed', message: unknown = 'The provider is rate limiting this account.') => {
  const report = verification(status, { code, message, detail: null })
  return {
    request,
    verification: code === 'tool_result_not_consumed'
      ? { ...report, observed_model: 'served', checks: { response: true, tool_called: true, tool_roundtrip: false } }
      : report,
    runtime: null,
  }
}

describe('reading the answer of a check', () => {
  it.each([' ', 'bad id', 'a/b', '..', 'x'.repeat(256)])('rejects matching invalid account and runtime IDs %#', id => {
    const body = passedBody()
    const asked = { ...request, provider_account_id: id }
    expect(decode({ ...body, request: asked }, asked)).toBeNull()
    expect(readChecked({
      ...body,
      verification: { ...body.verification, runtime_id: id },
      runtime: { ...body.runtime, runtime_id: id },
    })).toBeNull()
  })

  it.each([
    undefined,
    { ...request, provider_account_id: 'acct_2' },
    { ...request, model: 'configured-alias' },
    { ...request, effort: null },
    { ...request, effort: 'low' },
    { ...request, thinking: true },
    { ...request, thinking: null },
    { ...request, thinking: undefined },
    { ...request, unsupported: true },
  ])('does not credit another request with the result of this check %#', checked => {
    for (const body of [passedBody(), failedBody()]) {
      expect(readChecked({ ...body, request: checked })).toBeNull()
    }
  })

  it('reads a call that passed, and whether it made the Runtime', () => {
    expect([readChecked(passedBody('made')), readChecked(passedBody('existing'))]).toEqual([
      { kind: 'passed', made: true, selectedModel: 'configured-alias', observedModel: 'served-model' },
      { kind: 'passed', made: false, selectedModel: 'configured-alias', observedModel: 'served-model' },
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

  it.each(['response', 'tool_called', 'tool_roundtrip'] as const)('requires %s to verify a runtime', (key) => {
    const body = passedBody()
    body.verification.checks[key] = false
    expect(readChecked(body)).toBeNull()
  })

  it('accepts a refusal after the call only if that failure can occur then', () => {
    const interrupted = failedBody('provider_rejected')
    interrupted.verification.checks.tool_called = true
    expect(readChecked(interrupted)?.kind).toBe('failed')
    const beforeCall = failedBody('client_not_started', 'unavailable')
    beforeCall.verification.checks.tool_called = true
    expect(readChecked(beforeCall)).toBeNull()
  })

  it('keeps the private server detail out of a member answer', () => {
    const body = failedBody()
    const failure = { code: 'rate_limited', message: 'refused', detail: 'private path' }
    expect(readChecked({ ...body, verification: { ...body.verification, failure } })).toBeNull()
  })

  it.each([
    ['no object', 'verified'],
    ['a contradiction outside the report', { ...passedBody(), ok: false }],
    ['a contradiction inside the report', { ...passedBody(), verification: { ...passedBody().verification, error: 'refused' } }],
    ['a failed record', { ...passedBody(), runtime: { ...passedBody().runtime, recorded: false } }],
    ['no verification', { runtime: null }],
    ['another schema', { ...passedBody(), verification: { ...verification('verified', null), schema: 'masc.runtime_verification.v2' } }],
    ['a pass with a failure', { ...passedBody(), verification: verification('verified', { code: 'timed_out', message: 'late' }) }],
    ['a pass with no reported model', { ...passedBody(), verification: { ...passedBody().verification, observed_model: null } }],
    ['a blank model', { ...passedBody(), verification: { ...passedBody().verification, model: ' ' } }],
    ['a failure that names no Runtime', { ...failedBody(), verification: { ...failedBody().verification, runtime_id: null } }],
    ['contradictory checks', { ...passedBody(), verification: verification('verified', null) }],
    ['an unrelated Runtime', { ...passedBody(), runtime: { runtime_id: 'acct_1.other', record: 'made' } }],
    ['an inherited record name', { ...passedBody(), runtime: { ...passedBody().runtime, record: 'toString' } }],
    ['a failure with no tool after a claimed call', { ...failedBody(), verification: verification('failed', { code: 'tool_result_not_consumed', message: 'no', detail: null }) }],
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
