import { afterEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { ApiRequestError, del, fetchWithTimeout, get, getPublic, isLoopbackHostname, post, valueOrThrow } from './core'

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('browser loopback authority', () => {
  it.each([
    ['http://localhost/', true],
    ['http://127.0.0.1/', true],
    ['http://127.0.0.2/', true],
    ['http://[::1]/', true],
    ['http://[::ffff:127.2.3.4]/', true],
    ['http://[::ffff:192.0.2.1]/', false],
    ['http://127.example.test/', false],
    ['http://192.0.2.1/', false],
    ['http://[2001:db8::1]/', false],
  ] as const)('classifies %s', (url, local) => {
    expect(isLoopbackHostname(new URL(url).hostname)).toBe(local)
  })
})

const answer = (response: () => Response) => {
  const fetchMock = vi.fn<typeof fetch>(async () => response())
  vi.stubGlobal('fetch', fetchMock)
  return fetchMock
}

/** A request the server never answers: it ends when its signal aborts. */
const neverAnswers = () => {
  vi.stubGlobal('fetch', vi.fn<typeof fetch>((_path, init) => new Promise((_resolve, reject) => {
    init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')), { once: true })
  })))
}

const requests = [
  ['GET', get], ['POST', (path: string) => post(path, { a: 1 })], ['DELETE', del],
] as const

describe.each(requests)('a %s that returns the value or throws', (method, send) => {
  it('returns the JSON the server answered', async () => {
    const fetchMock = answer(() => Response.json({ rev: 1 }))
    await expect(send('/api/v1/example')).resolves.toEqual({ rev: 1 })
    expect(fetchMock).toHaveBeenCalledExactlyOnceWith('/api/v1/example', expect.objectContaining({ method }))
  })

  it('throws the refusal with its status, code, sentence and body', async () => {
    const body = { error: 'the workspace moved', code: 'workspace_precondition_failed', head: 4 }
    answer(() => Response.json(body, { status: 409 }))
    const error: unknown = await send('/api/v1/example').catch((cause: unknown) => cause)
    expect(error).toBeInstanceOf(ApiRequestError)
    expect(error).toMatchObject({
      method, path: '/api/v1/example', status: 409, timeout: false,
      errorCode: 'workspace_precondition_failed', detail: 'the workspace moved', responseData: body,
      message: `${method} /api/v1/example: the workspace moved`,
    })
  })

  it.each([
    ['a page', () => new Response('<html></html>', { headers: { 'content-type': 'text/html' } })],
    ['no body', () => new Response('', { headers: { 'content-type': 'application/json' } })],
    ['broken JSON', () => new Response('{"rev":', { headers: { 'content-type': 'application/json' } })],
    ['a bare word', () => Response.json('ok')],
  ])('does not take %s for an answer', async (_name, response) => {
    answer(response)
    await expect(send('/api/v1/example')).rejects.toBeInstanceOf(ApiRequestError)
  })

  it('says it timed out when the server never answers', async () => {
    vi.useFakeTimers()
    neverAnswers()
    const failed = send('/api/v1/example').catch((cause: unknown) => cause)
    await vi.runAllTimersAsync()
    expect(await failed).toMatchObject({ name: 'ApiRequestError', method, timeout: true, status: undefined })
  })
})

describe('a request that ended before its answer', () => {
  it('throws an AbortError when the caller ended it', async () => {
    neverAnswers()
    const caller = new AbortController()
    const read = get('/api/v1/example', { signal: caller.signal })
    caller.abort()
    await expect(read).rejects.toMatchObject({ name: 'AbortError' })
  })

  it.each(requests)('throws an AbortError when the signed-in session changed under a %s', async (_method, send) => {
    neverAnswers()
    const sent = send('/api/v1/example')
    bumpSessionEpoch()
    await expect(sent).rejects.toMatchObject({ name: 'AbortError' })
  })
})

describe('valueOrThrow', () => {
  it('names the deadline only when the caller knows it', () => {
    const late = { ok: false, error: { kind: 'timeout', status: null, code: null, message: 'late', retryable: true } } as const
    expect(() => valueOrThrow('GET', '/api/v1/example', late, 5000)).toThrow('GET /api/v1/example: timeout after 5000ms')
    expect(() => valueOrThrow('GET', '/api/v1/example', late)).toThrow(/^GET \/api\/v1\/example: timeout$/)
  })
})

describe('a public read', () => {
  it('goes without the session cookie', async () => {
    const fetchMock = answer(() => Response.json({ id: 'example' }))
    await expect(getPublic('/api/v1/published-artifacts/example')).resolves.toEqual({ id: 'example' })
    expect(fetchMock.mock.calls[0]?.[1]).toMatchObject({ credentials: 'omit', cache: 'no-store' })
  })

  it('throws the refusal', async () => {
    answer(() => Response.json({ error: 'gone' }, { status: 404 }))
    await expect(getPublic('/api/v1/published-artifacts/example')).rejects.toMatchObject({ name: 'ApiRequestError', status: 404 })
  })
})

describe('fetchWithTimeout', () => {
  it('hands over the response whatever its status', async () => {
    answer(() => new Response('no', { status: 500 }))
    const response = await fetchWithTimeout('/api/v1/example', {}, 1000)
    expect(response.status).toBe(500)
  })

  it('keeps the error its reader threw', async () => {
    answer(() => Response.json({}))
    const wrong = new Error('not an image')
    await expect(fetchWithTimeout('/api/v1/example', {}, 1000, async () => { throw wrong })).rejects.toBe(wrong)
  })

  it('gives an ended caller no answer', async () => {
    const caller = new AbortController()
    caller.abort()
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_path, init) => {
      init?.signal?.throwIfAborted()
      return Response.json({})
    }))
    await expect(fetchWithTimeout('/api/v1/example', { signal: caller.signal }, 1000)).rejects.toMatchObject({ name: 'AbortError' })
  })
})
