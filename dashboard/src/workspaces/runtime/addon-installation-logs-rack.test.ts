// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLogsReadGqlUrl, logsReadData, logsReadVariables } from '../../test-support/logs-read-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { LanesWorkspace } from '../lanes'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('retires an open log card when a missing link falls back to the previous installation', async () => {
  authSession.value = makeSignedInSession()
  let finish!: (response: Response) => void
  const reads: unknown[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (isLaneAddonsRelayUrl(url.href)) return Response.json(laneAddonsRelayData({
      configuration: { directory: '/config', complete: true, issues: [], declarations: [{
        id: 'mix', source_path: '/config/mix.toml', enabled: false, instance_id: null,
        desired_revision: 'rev', source_revision: 'src', application: { kind: 'inactive' },
      }] },
      instances: [], rows: [], coverage: [],
    }))
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (isLogsReadGqlUrl(url.href)) {
      reads.push(logsReadVariables(url.href))
      return new Promise<Response>(resolve => { finish = resolve })
    }
    return Response.json({})
  })
  const view = (id: string) => html`<${RoutedScreen} screen=${LanesWorkspace} subroute="addons" entityId=${id} onInspect=${vi.fn()} onNavigate=${vi.fn()} />`
  const { container, rerender } = render(view('mix'))
  const card = await screen.findByTestId('addon-installation-logs') as HTMLDetailsElement
  await act(async () => {
    card.open = true
    await new Promise(resolve => setTimeout(resolve, 0))
  })
  expect(reads).toEqual([{ limit: 200, installation: 'mix' }])
  rerender(view('gone'))
  await screen.findByTestId('addon-address-missing')
  await act(async () => finish(Response.json({ data: logsReadData([{ message: 'late mix' }]) })))
  expect(screen.queryByTestId('addon-installation-logs')).toBeNull()
  fireEvent.click(container.querySelector('button[data-module-id="mix"]')!)
  const chosen = await screen.findByTestId('addon-installation-logs') as HTMLDetailsElement
  expect(chosen.open).toBe(false)
  expect(reads).toHaveLength(1)
})
