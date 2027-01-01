// What the server's answer to an API key reads as, and which refusals make
// the page read the accounts again. The keys here are made-up strings.
import { describe, expect, it } from 'vitest'
import { keyAddRefusalNeedsRefresh, readKeyAddAnswer } from './account-key-add'

/** A made-up key. */
const key = 'made-up-key-0123456789'
const said = (code: string) => ({ error: `The server said ${code}.`, code })

describe('reading the answer of a key', () => {
  it('reads the account the server stored the key for', () => {
    expect(readKeyAddAnswer(200, { provider_account_id: 'acct_new', kind: 'key' })).toEqual({ kind: 'stored', accountId: 'acct_new' })
  })

  it.each([
    ['invalid_request', 400], ['not_a_key', 400], ['unknown_integration', 400], ['integration_takes_no_key', 400], ['registration_refused', 403],
    ['internal_error', 500], ['configuration_unavailable', 503], ['registration_not_recorded', 503], ['key_not_stored', 503],
  ])('reads the refusal %s by its code', (code, status) => {
    expect(readKeyAddAnswer(status, said(code)))
      .toEqual({ kind: 'refused', status, code, reason: `The server said ${code}.`, accountId: null })
  })

  it.each([
    ['an account the server could not remove again',
      503, { error: 'Remove this account, and send the key again.', code: 'account_not_removed', provider_account_id: 'acct_left' },
      { kind: 'refused', status: 503, code: 'account_not_removed', reason: 'Remove this account, and send the key again.', accountId: 'acct_left' }],
    ['a session that ended', 401, { error: 'no session cookie came with the request' }, { kind: 'signed_out' }],
    ['an answer of another route that says all is well', 200, { provider_accounts: [] }, { kind: 'unreadable' }],
    ['registration still pending', 202, { provider_account_id: 'acct_new', kind: 'key' }, { kind: 'unreadable' }],
    ['an answer that also says the key was refused', 200, { provider_account_id: 'acct_new', kind: 'key', error: 'refused' }, { kind: 'unreadable' }],
    ['a malformed account ID', 200, { provider_account_id: ' acct_new', kind: 'key' }, { kind: 'unreadable' }],
    ['an absent account ID', 200, { provider_account_id: null, kind: 'key' }, { kind: 'unreadable' }],
    ['an answer that names an account of another kind', 200, { provider_account_id: 'acct_new', kind: 'login' }, { kind: 'unreadable' }],
    ['an answer that says all is well and names no account', 200, { kind: 'key' }, { kind: 'unreadable' }],
    ['an answer that says all is well and is not JSON', 200, undefined, { kind: 'unreadable' }],
    ['a refusal with a code it does not know', 409, said('volume_away'), { kind: 'refused', status: 409, code: 'unrecognised', reason: 'The server said volume_away.', accountId: null }],
    ['a failure with a code it does not know', 503, said('volume_away'), { kind: 'server_failed' }],
    ['a failure that is not JSON', 502, undefined, { kind: 'server_failed' }],
    ['a refusal with no code', 403, { error: 'the request carried no token' }, { kind: 'refused', status: 403, code: 'unrecognised', reason: 'the request carried no token', accountId: null }],
    ['a body that was too large', 413, undefined, { kind: 'refused', status: 413, code: 'unrecognised', reason: null, accountId: null }],
  ])('reads %s', (_name, status, body, sent) => {
    expect(readKeyAddAnswer(status, body)).toEqual(sent)
  })

  it('reads nothing of the key back from an answer', () => {
    expect(JSON.stringify(readKeyAddAnswer(200, { provider_account_id: 'acct_new', kind: 'key', key }))).not.toContain(key)
  })
})

describe('reading the accounts again after a refusal', () => {
  it.each(['account_not_removed', 'unknown_integration', 'integration_takes_no_key'] as const)(
    'reads them again after %s, which can have changed them',
    (code) => {
      expect(keyAddRefusalNeedsRefresh(code)).toBe(true)
    },
  )

  it.each([
    'invalid_request', 'not_a_key', 'registration_refused', 'internal_error', 'configuration_unavailable',
    'registration_not_recorded', 'key_not_stored', 'unrecognised',
  ] as const)('reads nothing again after %s', (code) => {
    expect(keyAddRefusalNeedsRefresh(code)).toBe(false)
  })
})
