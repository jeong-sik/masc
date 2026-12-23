import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { del, get, post } from './core'

function stubFetch() {
  const sent: Array<readonly [method: string, csrf: string | null]> = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    sent.push([init?.method ?? 'GET', new Headers(init?.headers).get('x-masc-csrf-token')])
    return Response.json({})
  }))
  return sent
}

const sendEach = async () => {
  await post('/api/v1/example', {})
  await del('/api/v1/example')
  await get('/api/v1/example')
}

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('the CSRF token of the session', () => {
  it('goes with every change a signed-in browser makes and with no read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent = stubFetch()
    await sendEach()
    expect(sent).toEqual([['POST', 'csrf-test-token'], ['DELETE', 'csrf-test-token'], ['GET', null]])
  })

  it('is not there when nobody is signed in', async () => {
    const sent = stubFetch()
    await sendEach()
    expect(sent).toEqual([['POST', null], ['DELETE', null], ['GET', null]])
  })
})
