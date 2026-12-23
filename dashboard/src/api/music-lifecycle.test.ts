import { html } from '../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { MusicOpenButton } from '../components/common/music-open'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../core/auth'
import * as observer from '../core/observer'
import { resourceCache } from '../core/resource-cache'
import { makeSignedInSession } from '../test-support/auth-session'
import { useMusicInstallation } from './music'

function LaneFollower() {
  useMusicInstallation(true)
  return null
}

const CAPABILITIES = '/api/v1/music/capabilities'

const listeners = {
  frames: new Set<observer.ObserverListener>(),
  reconnect: new Set<observer.ReconnectListener>(),
  resync: new Set<observer.ResyncListener>(),
}
let capabilityReads = 0

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  capabilityReads = 0
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    if (String(input) === CAPABILITIES) capabilityReads += 1
    return Response.json({
      protocol: 1, installed: false, lanes: [],
      companion_revision: { state: 'unknown', expected: 'a'.repeat(64), reason: 'not_on_path' },
    })
  }))
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    listeners.frames.add(listener)
    return () => listeners.frames.delete(listener)
  })
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
    listeners.reconnect.add(listener)
    return () => listeners.reconnect.delete(listener)
  })
  vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
    listeners.resync.add(listener)
    return () => listeners.resync.delete(listener)
  })
})

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

const settle = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })

it('shares one lane lifecycle subscription across views and drops it with the last view', async () => {
  const first = document.createElement('div')
  const second = document.createElement('div')
  await act(() => {
    render(html`<${LaneFollower} />`, { container: first })
    render(html`<${LaneFollower} />`, { container: second })
  })
  await settle()
  expect([listeners.frames.size, listeners.reconnect.size, listeners.resync.size]).toEqual([1, 1, 1])
  const mounted = capabilityReads

  // The observer invalidates a frame's topics before its listeners run.
  resourceCache.invalidateTopics(['lane_addon'])
  for (const listener of listeners.frames) listener({ id: null, event: 'lane_addon', data: {}, raw: '' })
  await settle()
  expect(capabilityReads).toBe(mounted + 1)
  // A frame on another topic reads nothing, even when the entry is stale.
  resourceCache.invalidateKey('music:capabilities')
  for (const listener of listeners.frames) listener({ id: null, event: 'keepers', data: {}, raw: '' })
  await settle()
  expect(capabilityReads).toBe(mounted + 1)
  for (const listener of listeners.reconnect) listener()
  await settle()
  expect(capabilityReads).toBe(mounted + 2)
  for (const listener of listeners.resync) listener('gap')
  await settle()
  expect(capabilityReads).toBe(mounted + 3)

  await act(() => render(null, { container: first }))
  expect([listeners.frames.size, listeners.reconnect.size, listeners.resync.size]).toEqual([1, 1, 1])
  await act(() => render(null, { container: second }))
  expect([listeners.frames.size, listeners.reconnect.size, listeners.resync.size]).toEqual([0, 0, 0])

  await act(() => render(html`<${LaneFollower} />`, { container: first }))
  expect(listeners.frames.size).toBe(1)
  await act(() => render(null, { container: first }))
  expect(listeners.frames.size).toBe(0)
})

it('keeps the Music opener on the lane lifecycle', async () => {
  const host = document.createElement('div')
  await act(() => render(
    html`<${MusicOpenButton} name="song" epoch=${currentSessionEpoch()} bytes=${() => new Uint8Array()} />`,
    { container: host },
  ))
  expect(listeners.frames.size).toBe(1)
  await act(() => render(null, { container: host }))
  expect(listeners.frames.size).toBe(0)
})
