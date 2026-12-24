import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { post } from './core'

const csrfRefusal = () => Response.json(
  { error: { code: 'csrf_invalid', message: 'the CSRF token is not the one of the session' } }, { status: 403 })

/** The server refuses the first change and holds [token] for the session. */
function stubServer(token: string) {
  const writes: Array<string | null> = []
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    if (input === '/auth/session') return Response.json({ user_id: 'acct-1', expires_at_ms: 1_800_000_000_000, csrf_token: token })
    if (input === '/api/v1/auth/whoami') return Response.json({ principal: { kind: 'human', id: 'acct-1' }, role: 'admin' })
    writes.push(new Headers(init?.headers).get('x-masc-csrf-token'))
    return writes.length === 1 ? csrfRefusal() : Response.json({ ok: true })
  }))
  return writes
}

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('a change the server refused for its CSRF token', () => {
  it('gives the writer the answer of the second send', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-1', csrfToken: 'csrf-old', role: 'admin' })
    const writes = stubServer('csrf-new')
    await expect(post('/api/v1/example', { a: 1 })).resolves.toEqual({ ok: true })
    expect(writes).toEqual(['csrf-old', 'csrf-new'])
  })

  it('throws the refusal when the session still holds the refused token', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-1', csrfToken: 'csrf-old', role: 'admin' })
    const writes = stubServer('csrf-old')
    await expect(post('/api/v1/example', { a: 1 })).rejects.toMatchObject({ status: 403, errorCode: 'csrf_invalid' })
    expect(writes).toEqual(['csrf-old'])
  })
})
