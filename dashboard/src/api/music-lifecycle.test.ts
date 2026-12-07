import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import * as observer from '../core/observer'
import { resourceCache } from '../core/resource-cache'
import { makeSignedInSession } from '../test-support/auth-session'
import { useMusicInstallation } from './music'

function LaneFollower() {
  useMusicInstallation(true)
  return null
}

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

it('shares one lane lifecycle subscription across views and drops it with the last view', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('fetch', vi.fn(async () => Response.json({ protocol: 1, installed: false, lanes: [] })))
  const dropFrames = vi.fn()
  const dropReconnect = vi.fn()
  const frames = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(() => dropFrames)
  const reconnect = vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => dropReconnect)
  vi.spyOn(observer, 'subscribeObserverResync').mockImplementation(() => () => {})
  const first = document.createElement('div')
  const second = document.createElement('div')
  await act(() => {
    render(html`<${LaneFollower} />`, first)
    render(html`<${LaneFollower} />`, second)
  })
  expect(frames).toHaveBeenCalledTimes(1)
  expect(reconnect).toHaveBeenCalledTimes(1)
  await act(() => render(null, first))
  expect(dropFrames).not.toHaveBeenCalled()
  await act(() => render(null, second))
  expect(dropFrames).toHaveBeenCalledTimes(1)
  expect(dropReconnect).toHaveBeenCalledTimes(1)
  await act(() => render(html`<${LaneFollower} />`, first))
  expect(frames).toHaveBeenCalledTimes(2)
  await act(() => render(null, first))
})
