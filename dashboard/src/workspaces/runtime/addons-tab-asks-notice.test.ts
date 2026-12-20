// The Add-ons tab reads the Add-ons' questions again on the `installation_asks` notice (RFC #60285 §3.4),
// and only them: the rack itself is not read again. A Gate queue notice reads nothing.

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

describe('the Add-on questions read', () => {
  const originalFetch = globalThis.fetch
  const listeners = new Set<observer.ObserverListener>()

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    listeners.clear()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it('reads the questions once on the installation asks notice, and not on a Gate queue notice', async () => {
    const notice = (topic: string) => {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['workspace'] }
      for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
    }
    let asksReads = 0
    let rackReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        asksReads += 1
        return jsonRes({ asks: [] })
      }
      if (isLaneAddonsRelayUrl(url)) {
        rackReads += 1
        return jsonRes(laneAddonsRelayData({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
          instances: [],
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch
    // Longer than the tab's 350 ms refresh wait.
    const settle = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 500)) })

    render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(asksReads).toBeGreaterThan(0))
    await settle()
    const asksBefore = asksReads
    const rackBefore = rackReads

    notice('gate_queue')
    await settle()
    expect(asksReads).toBe(asksBefore)

    // What the server sends for one change to the questions
    // (server_dashboard_observation_broadcast.ml, Gate Installation_asks).
    notice('installation_asks')
    notice('gate_tool_events')
    await vi.waitFor(() => expect(asksReads).toBe(asksBefore + 1))
    await settle()
    expect(asksReads).toBe(asksBefore + 1)
    expect(rackReads).toBe(rackBefore)
  })
})
