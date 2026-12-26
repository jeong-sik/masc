// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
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

it('reads an explicitly selected manual worker by instance ID without looking up a declaration', async () => {
  authSession.value = makeSignedInSession()
  const reads: unknown[] = []
  const impacts: string[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (isLaneAddonsRelayUrl(url.href)) return Response.json(laneAddonsRelayData({
      configuration: { directory: '/config', complete: true, issues: [], declarations: [] },
      instances: ['direct-one', 'direct-two'].map(id => ({
        instance_id: id, configuration: null, runtime_presence: 'live', addon_id: 'shared', title: 'Manual',
        incarnation: id, run_id: 'run', revision: 'rev', phase: { kind: 'attached' }, stopping: false,
        rows_count: 0, observation_seq: 1, action_schema: null,
      })),
    }))
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (url.pathname === '/api/v1/lane-addons/impact') impacts.push(url.href)
    if (isLogsReadGqlUrl(url.href)) {
      reads.push(logsReadVariables(url.href))
      return Response.json({ data: logsReadData(
        [{ message: 'output of direct-two', detailsJson: '{"installation_id":"direct-two"}' }],
        { installation: 'direct-two', unreadableRows: 3 },
      ) })
    }
    return Response.json({})
  })
  render(html`<${RoutedScreen} screen=${LanesWorkspace} subroute="addons" entityId="direct-two"
    onInspect=${vi.fn()} onNavigate=${vi.fn()} />`)
  const logs = await screen.findByTestId('addon-installation-logs') as HTMLDetailsElement
  expect(reads).toEqual([])
  logs.open = true
  await waitFor(() => expect(reads).toEqual([{ limit: 200, installation: 'direct-two' }]))
  await screen.findByText('output of direct-two')
  expect(within(logs).getByText(/3줄을 읽지 못했습니다/)).toBeTruthy()
  expect(impacts).toEqual([])
})

it.each([
  { owner: null, logId: 'last-worker' },
  { owner: { id: 'former-installation', revision: 'rev' }, logId: 'former-installation' },
])('reads retained records by their original owner $logId', async ({ owner, logId }) => {
  authSession.value = makeSignedInSession()
  const reads: unknown[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (isLaneAddonsRelayUrl(url.href)) return Response.json(laneAddonsRelayData({
      configuration: { directory: '/config', complete: true, issues: [], declarations: [] },
      instances: [{
        instance_id: 'last-worker', configuration: owner, runtime_presence: 'retained', addon_id: 'shared',
        title: 'Previous', incarnation: 'first', run_id: 'run', revision: 'rev', phase: { kind: 'detached' },
        stopping: false, rows_count: 0, observation_seq: 1, action_schema: null,
      }],
    }, { url: url.href }))
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (isLogsReadGqlUrl(url.href)) {
      reads.push(logsReadVariables(url.href))
      return Response.json({ data: logsReadData([], { installation: logId, unreadableRows: 0 }) })
    }
    return Response.json({})
  })
  render(html`<${RoutedScreen} screen=${LanesWorkspace} subroute="addons" entityId="last-worker"
    onInspect=${vi.fn()} onNavigate=${vi.fn()} />`)
  const card = await screen.findByTestId('addon-installation-logs') as HTMLDetailsElement
  card.open = true
  await waitFor(() => expect(reads).toEqual([{ limit: 200, installation: logId }]))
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
  await act(async () => finish(Response.json({ data: logsReadData(
    [{ message: 'late mix', detailsJson: '{"installation_id":"mix"}' }],
    { installation: 'mix', unreadableRows: 0 },
  ) })))
  expect(screen.queryByTestId('addon-installation-logs')).toBeNull()
  fireEvent.click(container.querySelector('button[data-module-id="mix"]')!)
  const chosen = await screen.findByTestId('addon-installation-logs') as HTMLDetailsElement
  expect(chosen.open).toBe(false)
  expect(reads).toHaveLength(1)
})
