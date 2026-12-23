import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ApiRequestError, DEFAULT_GET_TIMEOUT_MS, get, getPublic } from './core'

const readers = [['get', get], ['getPublic', getPublic]] as const
const releaseBodies: Array<() => void> = []

/** Actual Response body consumption, with fetch's abort wired to its source. */
function responseBody(status = 200) {
  let body!: ReadableStreamDefaultController<Uint8Array>
  let open = true
  let fetchSignal!: AbortSignal
  let aborts = 0
  const error = (reason: unknown) => {
    if (open) { open = false; body.error(reason) }
  }
  const aborted = () => { aborts += 1; error(new DOMException('Transport aborted', 'AbortError')) }
  const stream = new ReadableStream<Uint8Array>({ start(controller) { body = controller } })
  const fetch = vi.fn(async (_path: RequestInfo | URL, init?: RequestInit) => {
    fetchSignal = init?.signal as AbortSignal
    fetchSignal.addEventListener('abort', aborted, { once: true })
    return new Response(stream, { status, headers: { 'x-source': 'original-response' } })
  })
  vi.stubGlobal('fetch', fetch)
  releaseBodies.push(() => {
    fetchSignal?.removeEventListener('abort', aborted)
    error(new DOMException('Fixture released', 'AbortError'))
  })
  return {
    fetch,
    signal: () => fetchSignal,
    aborts: () => aborts,
    complete(value: string) {
      if (!open) throw new Error('response body is already closed')
      body.enqueue(new TextEncoder().encode(value)); open = false; body.close()
    },
  }
}

function settle(request: Promise<unknown>) {
  return request.then(
    value => ({ kind: 'ready' as const, value }),
    cause => ({ kind: 'failed' as const, cause }),
  )
}

beforeEach(() => { vi.useFakeTimers() })

afterEach(async () => {
  for (const release of releaseBodies.splice(0)) release()
  await vi.advanceTimersByTimeAsync(0)
  vi.clearAllTimers(); vi.useRealTimers(); vi.restoreAllMocks(); vi.unstubAllGlobals()
})

describe('the deadline and the abort of a JSON read last until its body is read', () => {
  it.each(readers)('%s ends a body that stalls after its headers', async (_name, read) => {
    const transport = responseBody()
    const done = settle(read('/api/v1/body-deadline'))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.fetch).toHaveBeenCalledTimes(1)
    expect(transport.signal().aborted).toBe(false)
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS)
    expect(transport.signal().aborted).toBe(true)
    expect(transport.aborts()).toBe(1)
    expect(await done).toMatchObject({ kind: 'failed', cause: {
      method: 'GET', path: '/api/v1/body-deadline', timeout: true,
    } })
    expect(vi.getTimerCount()).toBe(0)
  })

  it.each(readers)('%s keeps an explicit caller abort connected after headers', async (_name, read) => {
    const transport = responseBody()
    const caller = new AbortController()
    const added = vi.spyOn(caller.signal, 'addEventListener')
    const removed = vi.spyOn(caller.signal, 'removeEventListener')
    const done = settle(read('/api/v1/caller-body-abort', { signal: caller.signal }))
    await vi.advanceTimersByTimeAsync(0)
    expect(transport.signal().aborted).toBe(false)
    caller.abort()
    expect(transport.signal().aborted).toBe(true)
    const result = await done
    expect(result).toMatchObject({ kind: 'failed', cause: { name: 'AbortError' } })
    if (result.kind === 'failed') expect(result.cause).not.toBeInstanceOf(ApiRequestError)
    expect(removed).toHaveBeenCalledWith('abort', added.mock.calls[0]?.[1])
    expect(vi.getTimerCount()).toBe(0)
  })

  it.each(readers)('%s reads a body that comes in time', async (_name, read) => {
    const transport = responseBody()
    const done = settle(read('/api/v1/body-in-time'))
    await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS - 1)
    transport.complete('{"rev":1}')
    await vi.advanceTimersByTimeAsync(0)
    expect(await done).toEqual({ kind: 'ready', value: { rev: 1 } })
    expect(vi.getTimerCount()).toBe(0)
  })
})
