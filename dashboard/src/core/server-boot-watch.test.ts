import { afterEach, expect, it, vi } from 'vitest'
import { authSession, sessionEpoch } from './auth'
import { SERVER_BOOT_POLL_MS, startServerBootWatch } from './server-boot-watch'
import { serverBoot, setServerBoot } from './server-boot'

vi.mock('./auth', async () => {
  const { signal } = await import('@preact/signals')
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
  const { signal } = await import('@preact/signals')
  return { observerConnected: signal(false) }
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
