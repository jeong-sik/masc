import { afterEach, expect, it, vi } from 'vitest'
import { authSession, sessionEpoch } from './auth'
import { SERVER_BOOT_POLL_MS, startServerBootWatch } from './server-boot-watch'
import { serverBoot, setServerBoot } from './server-boot'

vi.mock('./auth', async () => {
  const { signal } = await import('@preact/signals-react')
  const sessionEpoch = signal(0)
  return {
    sessionEpoch,
    currentSessionEpoch: () => sessionEpoch.peek(),
    isEpochCurrent: (epoch: number) => sessionEpoch.peek() === epoch,
    authSession: signal({ kind: 'unavailable', reason: 'fixture' }),
    resolveWorkspaceUrl: (path: string) => (sessionEpoch.peek() === 0 ? '/ws/alpha' : '/ws/beta') + path,
  }
})

vi.mock('./observer', async () => {
  const { signal } = await import('@preact/signals-react')
  return { observerConnected: signal(false), observerStreamLost: signal(false) }
})

let stop: (() => void) | undefined

afterEach(() => {
  stop?.()
  stop = undefined
  sessionEpoch.value = 0
  authSession.value = { kind: 'unavailable', reason: 'fixture' }
  setServerBoot({ kind: 'serving' })
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

it('probes the new workspace and ignores an old workspace response', async () => {
  vi.useFakeTimers()
  let finishOld!: (response: Response) => void
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockImplementationOnce(() => new Promise(resolve => { finishOld = resolve }))
    .mockResolvedValueOnce(Response.json({ ready: true, phase: 'ready' }))
  vi.stubGlobal('fetch', fetch)
  stop = startServerBootWatch()
  expect(fetch.mock.calls[0]?.[0]).toBe('/ws/alpha/health/ready')

  sessionEpoch.value = 1
  expect(fetch.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
  expect(fetch.mock.calls[1]?.[0]).toBe('/ws/beta/health/ready')
  finishOld(Response.json({ ready: false, step: 'starting_executors' }, { status: 503 }))
  await vi.advanceTimersByTimeAsync(2 * SERVER_BOOT_POLL_MS)

  expect(serverBoot.peek()).toEqual({ kind: 'serving' })
  expect(fetch).toHaveBeenCalledTimes(2)
})

it('retries an account server until it reports ready without a phase, then stops', async () => {
  vi.useFakeTimers()
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(Response.json({ ready: false }, { status: 503 }))
    .mockResolvedValue(Response.json({ ready: true }))
  vi.stubGlobal('fetch', fetch)
  stop = startServerBootWatch()
  await vi.advanceTimersByTimeAsync(0)
  expect(serverBoot.peek()).toEqual({ kind: 'not_ready' })

  await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS)
  expect(serverBoot.peek()).toEqual({ kind: 'serving' })
  await vi.advanceTimersByTimeAsync(2 * SERVER_BOOT_POLL_MS)
  expect(fetch).toHaveBeenCalledTimes(2)
})

it.each([
  [503, '4'],
  [429, 'Thu, 01 Jan 2026 00:00:04 GMT'],
] as const)('uses Retry-After for HTTP %s (%s)', async (status, retryAfter) => {
  vi.useFakeTimers()
  vi.setSystemTime(new Date('2026-01-01T00:00:00Z'))
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(Response.json(
      status === 503 ? { ready: false, phase: 'blocking' } : { error: 'rate limited' },
      { status, headers: { 'Retry-After': retryAfter } },
    ))
    .mockResolvedValueOnce(Response.json({ ready: true }))
  vi.stubGlobal('fetch', fetch)
  stop = startServerBootWatch()
  await vi.advanceTimersByTimeAsync(3_999)
  expect(fetch).toHaveBeenCalledTimes(1)

  await vi.advanceTimersByTimeAsync(1)
  expect(fetch).toHaveBeenCalledTimes(2)
  expect(serverBoot.peek()).toEqual({ kind: 'serving' })
})

it.each([
  [503, '0'],
  [429, 'Wed, 31 Dec 2025 23:59:59 GMT'],
] as const)('paces repeated HTTP %s responses with Retry-After %s', async (status, retryAfter) => {
  vi.useFakeTimers()
  vi.setSystemTime(new Date('2026-01-01T00:00:00Z'))
  const refusal = () => Response.json(
    status === 503 ? { ready: false, phase: 'blocking' } : { error: 'rate limited' },
    { status, headers: { 'Retry-After': retryAfter } },
  )
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(refusal())
    .mockResolvedValueOnce(refusal())
    .mockResolvedValueOnce(Response.json({ ready: true }))
  vi.stubGlobal('fetch', fetch)
  stop = startServerBootWatch()

  for (const attempt of [1, 2]) {
    await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS - 1)
    expect(fetch).toHaveBeenCalledTimes(attempt)
    await vi.advanceTimersByTimeAsync(1)
    expect(fetch).toHaveBeenCalledTimes(attempt + 1)
  }
  expect(serverBoot.peek()).toEqual({ kind: 'serving' })
})

it('stops retries when the shell is disposed', async () => {
  vi.useFakeTimers()
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(Response.json({ ready: false, step: 'starting_executors' }, { status: 503 }))
  vi.stubGlobal('fetch', fetch)
  stop = startServerBootWatch()
  await vi.advanceTimersByTimeAsync(0)
  expect(serverBoot.peek()).toEqual({ kind: 'booting', step: 'starting_executors' })

  stop()
  await vi.advanceTimersByTimeAsync(2 * SERVER_BOOT_POLL_MS)
  expect(fetch).toHaveBeenCalledTimes(1)
})
