import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { del, fetchWithTimeout, get, patch, post, postControlPlane, put } from './core'

interface Sent {
  readonly method: string
  readonly csrf: string | null
  readonly contentType: string | null
  readonly body: unknown
  readonly credentials: RequestCredentials | undefined
  readonly cache: RequestCache | undefined
  readonly hasSignal: boolean
}

function stubFetch(): Sent[] {
  const sent: Sent[] = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
    const headers = new Headers(init?.headers)
    sent.push({
      method: init?.method ?? 'GET',
      csrf: headers.get('x-masc-csrf-token'),
      contentType: headers.get('content-type'),
      body: init?.body,
      credentials: init?.credentials,
      cache: init?.cache,
      hasSignal: init?.signal instanceof AbortSignal,
    })
    return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
  }))
  return sent
}

function signIn() {
  authSession.value = makeSignedInSession({ role: 'admin' })
}

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('CSRF token on the legacy writers', () => {
  it('goes with every change a signed-in browser makes and with no read', async () => {
    signIn()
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

  it('leaves the rest of the request as the caller built it', async () => {
    signIn()
    const sent = stubFetch()

    await fetchWithTimeout('/api/v1/example', {
      method: 'POST', body: '{"a":1}', credentials: 'same-origin', headers: { 'content-type': 'application/json' },
    }, 1000)

    expect(sent).toEqual([{
      method: 'POST', csrf: 'csrf-test-token', contentType: 'application/json', body: '{"a":1}',
      credentials: 'same-origin', cache: 'no-store', hasSignal: true,
    }])
  })

  it('keeps a token the caller already set, whatever case its name has', async () => {
    signIn()
    const sent = stubFetch()

    await post('/api/v1/example', {}, { 'x-masc-csrf-token': 'caller-token' })
    await post('/api/v1/example', {}, { 'X-MASC-CSRF-TOKEN': 'caller-token-upper' })

    expect(sent.map(({ csrf }) => csrf)).toEqual(['caller-token', 'caller-token-upper'])
  })

  it('reads the method without regard to case, and a HEAD is a read', async () => {
    signIn()
    const sent = stubFetch()

    await fetchWithTimeout('/api/v1/example', { method: 'post' }, 1000)
    await fetchWithTimeout('/api/v1/example', { method: 'HEAD' }, 1000)
    await fetchWithTimeout('/api/v1/example', { method: 'head' }, 1000)

    expect(sent.map(({ csrf }) => csrf)).toEqual(['csrf-test-token', null, null])
  })

  it('is not added when nobody is signed in', async () => {
    const sent = stubFetch()
    await post('/api/v1/example', {})
    expect(sent.map(({ csrf }) => csrf)).toEqual([null])
  })

  it.each([
    'https://elsewhere.example/api',
    '//elsewhere.example/api',
    '/\\elsewhere.example/api',
    '/\t/elsewhere.example/api',
    '/\n/elsewhere.example/api',
    '/\\/elsewhere.example/api',
    'javascript:void(0)',
    'http://same-origin.invalid/api',
  ])('never leaves the origin of the page: %j', async (path) => {
    signIn()
    const sent = stubFetch()
    await post(path, {}).catch(() => undefined)
    expect(sent.map(({ csrf }) => csrf)).toEqual([null])
  })

  it.each([
    '/api/v1/a//b',
    '/api/v1/x?next=//elsewhere.example',
    '/api/v1/x?next=/\\elsewhere.example',
    `${window.location.origin}/api/v1/example`,
  ])('still goes with a path on this origin that holds a slash pair later on: %j', async (path) => {
    signIn()
    const sent = stubFetch()
    await post(path, {})
    expect(sent.map(({ csrf }) => csrf)).toEqual(['csrf-test-token'])
  })
})
