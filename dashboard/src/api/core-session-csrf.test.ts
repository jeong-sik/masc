import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { del, get, patch, post, postControlPlane, put } from './core'

function stubFetch() {
  const sent: { method: string; csrf: string | null; contentType: string | null }[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    const headers = new Headers(init?.headers)
    sent.push({ method: init?.method ?? 'GET', csrf: headers.get('x-masc-csrf-token'), contentType: headers.get('content-type') })
    return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
  }))
  return sent
}

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('CSRF token on the legacy writers', () => {
  it('goes with every change a signed-in browser makes and with no read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent = stubFetch()

    await post('/api/v1/example', {})
    await put('/api/v1/example', {})
    await patch('/api/v1/example', {})
    await del('/api/v1/example')
    await postControlPlane('/api/v1/example', {})
    await get('/api/v1/example')

    // `patch` goes out as POST because the server routes only POST for it.
    expect(sent.map(({ method, csrf }) => [method, csrf])).toEqual([
      ['POST', 'csrf-test-token'], ['PUT', 'csrf-test-token'], ['POST', 'csrf-test-token'],
      ['DELETE', 'csrf-test-token'], ['POST', 'csrf-test-token'], ['GET', null],
    ])
    expect(sent[0]?.contentType).toBe('application/json')
  })

  it('is not added when nobody is signed in', async () => {
    const sent = stubFetch()
    await post('/api/v1/example', {})
    expect(sent.map(({ csrf }) => csrf)).toEqual([null])
  })

  it('never leaves the origin of the page', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent = stubFetch()
    await post('https://elsewhere.example/api', {}).catch(() => undefined)
    await post('//elsewhere.example/api', {}).catch(() => undefined)
    expect(sent.map(({ csrf }) => csrf)).toEqual([null, null])
  })
})
