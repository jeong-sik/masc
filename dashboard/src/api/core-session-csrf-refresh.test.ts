import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import { fetchWithTimeout, post } from './core'

interface Call {
  readonly url: string
  readonly method: string
  readonly csrf: string | null
  readonly body: unknown
  readonly contentType: string | null
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
const csrfRefusal = () =>
  json({ error: { code: 'csrf_invalid', message: 'the CSRF token is not the one of the session' } }, 403)
const roleRefusal = () => json({ error: { code: 'forbidden', message: 'caller is not authorized for this action' } }, 403)
const sessionOf = (user: string, token: string) =>
  json({ user_id: user, expires_at_ms: 1_800_000_000_000, csrf_token: token })
const whoamiOf = (user: string, role: string) => json({ principal: { kind: 'human', id: user }, role })

interface Server {
  /** The answer to the n-th change the page sends, counting from 1. */
  readonly write: (attempt: number) => Response
  readonly session?: () => Response
  readonly whoami?: () => Response
}

function stubServer(server: Server): Call[] {
  const calls: Call[] = []
  let writes = 0
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const url = String(input)
    const headers = new Headers(init?.headers)
    calls.push({
      url,
      method: init?.method ?? 'GET',
      csrf: headers.get('x-masc-csrf-token'),
      body: init?.body,
      contentType: headers.get('content-type'),
    })
    if (url === '/auth/session') return (server.session ?? (() => { throw new Error('no session answer') }))()
    if (url === '/api/v1/auth/whoami') return (server.whoami ?? (() => { throw new Error('no whoami answer') }))()
    writes += 1
    return server.write(writes)
  }))
  return calls
}

function signIn(role: 'admin' | 'worker' = 'admin') {
  authSession.value = makeSignedInSession({ accountId: 'acct-1', csrfToken: 'csrf-old', role })
}

const steps = (calls: readonly Call[]) => calls.map(({ method, url, csrf }) => [method, url, csrf])
const SEND = { method: 'POST', body: '{"a":1}', headers: { 'content-type': 'application/json' } }
const REFRESHED = { session: () => sessionOf('acct-1', 'csrf-new'), whoami: () => whoamiOf('acct-1', 'admin') }

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('a change the server refused for its CSRF token', () => {
  it('goes out once more with the token the session holds now, body and headers as they were', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: (attempt) => (attempt === 1 ? csrfRefusal() : json({ ok: true })) })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(200)
    expect(await response.json()).toEqual({ ok: true })
    expect(steps(calls)).toEqual([
      ['POST', '/api/v1/example', 'csrf-old'],
      ['GET', '/auth/session', null],
      ['GET', '/api/v1/auth/whoami', null],
      ['POST', '/api/v1/example', 'csrf-new'],
    ])
    expect(calls[3]).toMatchObject({ body: '{"a":1}', contentType: 'application/json' })
  })

  it('gives a writer the answer of the second send', async () => {
    signIn()
    stubServer({ ...REFRESHED, write: (attempt) => (attempt === 1 ? csrfRefusal() : json({ ok: true })) })

    await expect(post<{ ok: boolean }>('/api/v1/example', { a: 1 })).resolves.toEqual({ ok: true })
  })

  it('is not sent again when the session still holds the token that was refused', async () => {
    signIn()
    const calls = stubServer({ session: () => sessionOf('acct-1', 'csrf-old'), whoami: () => whoamiOf('acct-1', 'admin'), write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    // The page's own look at the refusal left the body for the caller.
    expect(await response.json()).toMatchObject({ error: { code: 'csrf_invalid' } })
    expect(steps(calls)).toEqual([
      ['POST', '/api/v1/example', 'csrf-old'],
      ['GET', '/auth/session', null],
      ['GET', '/api/v1/auth/whoami', null],
    ])
  })

  it.each([
    ['the session cannot be read', () => { throw new TypeError('Failed to fetch') }],
    ['the session answer is not JSON', () => new Response('{ invalid json')],
  ])('is not sent again when %s', async (_name, session) => {
    signIn()
    const calls = stubServer({ session, write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old'], ['GET', '/auth/session', null]])
  })

  it('is not sent again when the session now belongs to another account', async () => {
    signIn()
    const calls = stubServer({ session: () => sessionOf('acct-2', 'csrf-new'), write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(authSession.value.kind).toBe('account_changed')
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old'], ['GET', '/auth/session', null]])
  })

  it('is not sent again when the refresh changed the signed-in session under it', async () => {
    signIn('admin')
    const calls = stubServer({ session: () => sessionOf('acct-1', 'csrf-new'), whoami: () => whoamiOf('acct-1', 'worker'), write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(calls.filter(({ method, url }) => method === 'POST' && url === '/api/v1/example')).toHaveLength(1)
  })

  it('does not read the session when the one that sent the change is gone by the time the refusal comes', async () => {
    signIn()
    const calls = stubServer({
      ...REFRESHED,
      write: () => {
        bumpSessionEpoch() // another account signed in while the change was on its way
        return csrfRefusal()
      },
    })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })

  it('does not read the session when the reader has signed out by the time the refusal comes', async () => {
    signIn()
    const calls = stubServer({
      ...REFRESHED,
      write: () => {
        authSession.value = makeSignedOutSession()
        return csrfRefusal()
      },
    })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })

  it('is sent no more than once more', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([
      ['POST', '/api/v1/example', 'csrf-old'],
      ['GET', '/auth/session', null],
      ['GET', '/api/v1/auth/whoami', null],
      ['POST', '/api/v1/example', 'csrf-new'],
    ])
  })

  it('keeps a token the caller set, and is not sent again', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', { ...SEND, headers: { 'x-masc-csrf-token': 'caller-token' } }, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'caller-token']])
  })

  it('is not sent again when its body cannot be sent twice', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', { method: 'POST', body: new Blob(['{"a":1}']) }, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })

  it('is not the answer to a read', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: csrfRefusal })

    const response = await fetchWithTimeout('/api/v1/example', { method: 'GET' }, 1000)

    expect(response.status).toBe(403)
    expect(steps(calls)).toEqual([['GET', '/api/v1/example', null]])
  })
})

describe('an answer that is not a refusal of the CSRF token', () => {
  it('leaves a refusal of the role to the caller, who still reads its body', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: roleRefusal })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(await response.json()).toMatchObject({ error: { code: 'forbidden' } })
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })

  it('leaves a 403 that is not JSON to the caller, who still reads its body', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: () => new Response('<html>forbidden</html>', { status: 403 }) })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(403)
    expect(await response.text()).toBe('<html>forbidden</html>')
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })

  it('leaves a success whose body mentions CSRF to the caller', async () => {
    signIn()
    const calls = stubServer({ ...REFRESHED, write: () => json({ message: 'CSRF protection is on' }) })

    const response = await fetchWithTimeout('/api/v1/example', SEND, 1000)

    expect(response.status).toBe(200)
    expect(steps(calls)).toEqual([['POST', '/api/v1/example', 'csrf-old']])
  })
})
