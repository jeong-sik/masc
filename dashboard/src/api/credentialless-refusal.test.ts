import { afterEach, describe, expect, it, vi } from 'vitest'
import { clearStoredToken, get, getWithResponse, setStoredToken } from './core'
import { credentiallessRequest, noteRefusal, replayedRefusal } from './credentialless-refusal'

const missingToken = () => new Response(
  '{"error":"Authentication required","auth_error_code":"missing_token"}',
  { status: 401, headers: { 'Content-Type': 'application/json' } },
)

/** A missing_token refusal whose body arrives only when [arrive] is called. */
function slowMissingToken(): { response: Response, arrive: () => void } {
  let arrive!: () => void
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      arrive = () => {
        controller.enqueue(new TextEncoder().encode('{"error":"Authentication required","auth_error_code":"missing_token"}'))
        controller.close()
      }
    },
  })
  return {
    response: new Response(body, { status: 401, headers: { 'Content-Type': 'application/json' } }),
    arrive: () => arrive(),
  }
}

const ok = () => new Response('{"status":"ok"}', {
  status: 200,
  headers: { 'Content-Type': 'application/json' },
})

function sentAuthorization(fetchMock: ReturnType<typeof vi.fn>, index: number): string | null {
  const call = fetchMock.mock.calls[index]
  if (call === undefined) throw new Error(`fetch call ${index} was not made`)
  const init = call[1] as RequestInit
  return new Headers(init.headers).get('Authorization')
}

afterEach(() => {
  vi.unstubAllGlobals()
  window.sessionStorage?.clear?.()
})

// Each test uses its own route: the table lives for the page, as it does in
// the dashboard, so routes keep tests apart.
describe('a request without a credential that the server refused', () => {
  it('does not memoize a refusal whose delayed body finished after cancellation', async () => {
    const request = credentiallessRequest('GET', '/cancelled-credentialless-read', 0)
    const response = missingToken()
    let finish!: (value: string) => void
    vi.spyOn(response, 'text').mockImplementation(() => new Promise(resolve => { finish = resolve }))
    const caller = new AbortController()
    const pending = noteRefusal(request, response, caller.signal)
    caller.abort()
    finish('{"auth_error_code":"missing_token"}')
    await pending
    expect(replayedRefusal(request)).toBeNull()
  })

  it('reaches a consumer that refuses at the headers while the 401 body never ends', async () => {
    const neverEnds = new Response(new ReadableStream<Uint8Array>(), {
      status: 401,
      headers: { 'Content-Type': 'application/json' },
    })
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(neverEnds))
    const refused = new Error('refused at the headers')

    await expect(getWithResponse('/api/v1/dashboard/header-first-refusal', {
      reportCredentialRefusal: false,
      beforeResponseBody: response => { if (response.status === 401) throw refused },
    })).rejects.toBe(refused)
  })

  it('is kept once its body has arrived, and a request that starts sooner is sent', async () => {
    const arrivals: Array<() => void> = []
    const fetchMock = vi.fn().mockImplementation(async () => {
      const { response, arrive } = slowMissingToken()
      arrivals.push(arrive)
      return response
    })
    vi.stubGlobal('fetch', fetchMock)
    const path = '/api/v1/dashboard/slow-refusal-body'

    const first = get(path)
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
    const second = get(path)
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2))
    arrivals.forEach(arrive => arrive())
    await expect(first).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })
    await expect(second).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })
    await new Promise(resolve => setTimeout(resolve, 0))

    await expect(get(path)).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('is answered with the same refusal without being sent again', async () => {
    const fetchMock = vi.fn().mockImplementation(async () => missingToken())
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/api/v1/operator/digest')).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })
    await expect(get('/api/v1/operator/digest?actor=dashboard')).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })

    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('is sent again with the credential once a dev token is stored', async () => {
    const fetchMock = vi.fn()
      .mockImplementationOnce(async () => missingToken())
      .mockImplementation(async () => ok())
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/api/v1/dashboard/keeper-memory-health')).rejects.toMatchObject({ status: 401 })
    setStoredToken('managed-token', { source: 'dev', actor: 'dashboard', role: 'admin' })
    await expect(get('/api/v1/dashboard/keeper-memory-health')).resolves.toEqual({ status: 'ok' })

    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(sentAuthorization(fetchMock, 1)).toBe('Bearer managed-token')
  })

  it('is sent again without a credential after a token was stored and cleared', async () => {
    const fetchMock = vi.fn()
      .mockImplementationOnce(async () => missingToken())
      .mockImplementation(async () => ok())
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/api/v1/dashboard/gate')).rejects.toMatchObject({ status: 401 })
    setStoredToken('manual-token')
    clearStoredToken()
    await expect(get('/api/v1/dashboard/gate')).resolves.toEqual({ status: 'ok' })

    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(sentAuthorization(fetchMock, 1)).toBeNull()
  })

  it('does not hold back another route or a refusal with another code', async () => {
    const fetchMock = vi.fn()
      .mockImplementationOnce(async () => missingToken())
      .mockImplementationOnce(async () => new Response('{"error":"Origin not allowed","auth_error_code":"same_origin_blocked"}', { status: 401 }))
      .mockImplementation(async () => ok())
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/graphql?query=%7B__typename%7D')).rejects.toMatchObject({ status: 401 })
    await expect(get('/api/v1/runtime/alerts')).rejects.toMatchObject({ status: 401 })
    await expect(get('/api/v1/runtime/alerts')).resolves.toEqual({ status: 'ok' })

    expect(fetchMock).toHaveBeenCalledTimes(3)
  })

  it('does not hold back a route the server answered without a credential', async () => {
    const fetchMock = vi.fn().mockImplementation(async () => ok())
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/api/v1/status')).resolves.toEqual({ status: 'ok' })
    await expect(get('/api/v1/status')).resolves.toEqual({ status: 'ok' })

    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('resumes once a bearer token is stored after a missing_token refusal', async () => {
    const fetchMock = vi.fn().mockImplementation(async (_path: string, init: RequestInit) =>
      new Headers(init.headers).has('Authorization') ? ok() : missingToken(),
    )
    vi.stubGlobal('fetch', fetchMock)

    await expect(get('/api/v1/dashboard/keepers')).rejects.toMatchObject({ status: 401, authErrorCode: 'missing_token' })
    setStoredToken('fresh-token-1', { source: 'manual' })
    await expect(get('/api/v1/dashboard/keepers')).resolves.toEqual({ status: 'ok' })

    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(sentAuthorization(fetchMock, 1)).toBe('Bearer fresh-token-1')
  })
})
