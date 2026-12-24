import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { MusicStudio } from './music-studio'

let capability: Record<string, unknown> = {}
let container: HTMLDivElement

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  container = document.createElement('div')
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
    Response.json(String(input) === '/api/v1/music/capabilities' ? capability : {})))
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(() => () => {})
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => () => {})
  vi.spyOn(observer, 'subscribeObserverResync').mockImplementation(() => () => {})
})

afterEach(() => {
  render(null, { container })
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

async function show(wire: Record<string, unknown>): Promise<string> {
  render(null, { container })
  resourceCache.clearAll()
  capability = { protocol: 1, lanes: [], ...wire }
  await act(() => render(html`<${RoutedScreen} screen=${MusicStudio} installationId="music-studio" />`, { container }))
  await vi.waitFor(() => expect(container.textContent).not.toContain('Music 설치 확인 중'))
  return container.textContent ?? ''
}

describe('Music Studio that cannot open', () => {
  it('tells a build without Studio, a server without Node, a stopped Lane and an unread answer apart', async () => {
    const said = [
      await show({ installed: false, missing: 'studio' }),
      await show({ installed: false, missing: 'node' }),
      await show({ installed: true, revision: 'a'.repeat(64) }),
      await show({ installed: false, missing: 'something else' }),
    ]
    expect(new Set(said).size).toBe(said.length)
  })

  it('leads to the installation only when its Lane is what is missing', async () => {
    const buttons = () => container.querySelectorAll('button').length
    await show({ installed: false, missing: 'studio' })
    const withoutStudio = buttons()
    await show({ installed: true, revision: 'a'.repeat(64) })
    expect(buttons()).toBe(withoutStudio + 1)
  })
})
