import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../fixtures/observer/headers'
import { makeSignedInSession } from '../test-support/auth-session'
import { authSession, resetAuthStateForTests } from './auth'
import {
  observerConnected,
  observerLastEventId,
  observerSseInstanceId,
  observerStreamLost,
  resetObserverStateForTests,
  startObserverStream,
  stopObserverStream,
  subscribeObserverReconnect,
  subscribeObserverResync,
  viewProvenance,
} from './observer'
import { setServerBoot } from './server-boot'
import { startServerBootWatch } from './server-boot-watch'

const retryMs = 100
const ready = vi.fn<typeof globalThis.fetch>()
const resync = vi.fn()
let stopWatching: () => void

beforeEach(() => {
  vi.useFakeTimers()
  resetAuthStateForTests()
  resetObserverStateForTests()
  authSession.value = makeSignedInSession()
  setServerBoot({ kind: 'serving' })
  ready.mockReset().mockImplementation(async () => Response.json({ ready: true }))
  vi.stubGlobal('fetch', ready)
  stopWatching = startServerBootWatch()
  subscribeObserverResync(resync.mockClear())
})

afterEach(() => {
  stopWatching()
  resetObserverStateForTests()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

function channel(replay: 'fresh' | 'resumed') {
  let source!: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller } })
  const response = new Response(body, { headers: { ...observerHeaders, 'x-masc-sse-replay': replay } })
  return { response, source }
}

async function open() {
  const { source, response } = channel('fresh')
  const fetchImpl = vi.fn<typeof globalThis.fetch>().mockResolvedValueOnce(response)
  const done = startObserverStream({ fetchImpl, reconnectBaseDelayMs: retryMs })
  await vi.advanceTimersByTimeAsync(0)
  expect(observerConnected.peek()).toBe(true)
  return { source, fetchImpl, done }
}

it.each(['eof', 'error'])('does not start recovery reads in the closing document on %s', async end => {
  const { source, done } = await open()
  window.dispatchEvent(new Event('beforeunload'))
  if (end === 'eof') source.close()
  else source.error(new TypeError('cancelled by navigation'))
  await done
  expect(observerConnected.peek()).toBe(false)
  expect(observerSseInstanceId.peek()).toBeNull()
  expect(viewProvenance.peek()).toBe('SNAPSHOT')
  expect(resync).not.toHaveBeenCalled()
  expect(ready).not.toHaveBeenCalled()
})

it('recovers the cursor and rereads mounted views if the document stays after a cancelled read', async () => {
  const { source, done, fetchImpl } = await open()
  source.enqueue(new TextEncoder().encode('id: 27\nevent: message\ndata: {}\n\n'))
  await vi.advanceTimersByTimeAsync(0)
  const refresh = vi.fn()
  subscribeObserverReconnect(refresh)
  window.dispatchEvent(new Event('beforeunload'))
  source.close()
  await done
  expect(observerLastEventId.peek()).toBe('27')
  expect(refresh).not.toHaveBeenCalled()
  fetchImpl.mockResolvedValueOnce(channel('resumed').response)
  await vi.advanceTimersByTimeAsync(retryMs)
  const headers = new Headers(fetchImpl.mock.calls[1]?.[1]?.headers)
  expect(headers.get('last-event-id')).toBe('27')
  expect(observerConnected.peek()).toBe(true)
  expect(refresh).toHaveBeenCalledOnce()
  expect(ready).not.toHaveBeenCalled()
})

it.each(['heartbeat', 'pageshow'])('reports a real outage after %s confirms the document is still active', async event => {
  const { source, done } = await open()
  window.dispatchEvent(new Event('beforeunload'))
  if (event === 'heartbeat') source.enqueue(new TextEncoder().encode(': alive\n\n'))
  else window.dispatchEvent(new Event('pageshow'))
  await vi.advanceTimersByTimeAsync(0)
  source.error(new Error('offline'))
  await done
  expect(observerStreamLost.peek()).toBe(true)
  expect(resync).toHaveBeenCalledWith('observer_disconnected')
  expect(ready).toHaveBeenCalledOnce()
  expect(ready.mock.calls[0]?.[0]).toMatch(/\/health\/ready$/)
})

it('does not probe or retry a deliberately stopped connection', async () => {
  const { fetchImpl, done } = await open()
  stopObserverStream()
  await done
  await vi.advanceTimersByTimeAsync(retryMs)
  expect(ready).not.toHaveBeenCalled()
  expect(resync).not.toHaveBeenCalled()
  expect(fetchImpl).toHaveBeenCalledOnce()
})
