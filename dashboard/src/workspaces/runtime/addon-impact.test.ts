// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { workspaceTargets } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonsTab } from './addons-tab'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonInstanceRow, type LaneAddonsPayload } from './types'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

const first = '팀 A + 서울'
const second = '팀 B'
const owner = (id: string) => ({
  installation_id: id, source_revision: 'file-' + id, desired_revision: 'worker-' + id,
})
const patch = (name: string) => ({ kind: 'patch', name, detail: 'dispatch', effect: 'dependent' })
const reply = (id: string) => ({
  ...owner(id), complete: true, items: [patch('route-' + id)],
})

function open(answer: (id: string) => Promise<Response>) {
  authSession.value = makeSignedInSession({ role: 'worker' })
  const requested: string[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (isLaneAddonsRelayUrl(url.href)) return Response.json(laneAddonsRelayData({
      configuration: {
        directory: '/config', complete: true, issues: [],
        declarations: [first, second].map(id => ({
          ...owner(id), id, title: 'Shared package', enabled: false,
          source_path: '/config/' + id + '.toml', application: { kind: 'inactive' },
        })),
      },
      instances: [], rows: [], coverage: [],
    }))
    if (url.pathname === '/api/v1/lane-addons/impact') {
      const id = url.searchParams.get('installation_id') ?? ''
      requested.push(id)
      return answer(id)
    }
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    return Response.json({})
  })
  const view = (id: string) => html`<${RoutedScreen} screen=${AddonsTab} subroute="addons" entityId=${id}
    onInspect=${vi.fn()} onNavigate=${vi.fn()} />`
  const { container, rerender } = render(view(first))
  return { requested, select: (id: string) => fireEvent.click(container.querySelector(`[data-module-id="${id}"]`)!),
    follow: (id: string) => rerender(view(id)) }
}

function pendingRead() {
  let finish!: (response: Response) => void
  const waiting = new Promise<Response>(resolve => { finish = resolve })
  return { waiting, finish }
}

it('follows only the selected installation, ignoring a late response after a switch or a broken link', async () => {
  const { waiting, finish } = pendingRead()
  const { requested, select, follow } = open(async id => id === first ? waiting : Response.json(reply(id)))
  await waitFor(() => expect(requested).toEqual([first]))
  select(second)
  const path = '#' + patchbayPath('route-' + second)
  const link = await screen.findByRole('link', { name: 'route-' + second })
  expect(link.getAttribute('href')).toBe(path)
  await act(async () => finish(Response.json(reply(first))))
  expect(screen.queryByRole('link', { name: 'route-' + first })).toBeNull()
  expect(screen.queryByTestId('addon-installation-logs')).toBeNull()
  follow('unknown')
  await screen.findByTestId('addon-address-missing')
  await waitFor(() => expect(screen.queryByTestId('addon-impact')).toBeNull())
  expect(requested).toEqual([first, second])
})

it.each(['installation_id', 'source_revision', 'desired_revision'])('does not show a patch from another %s', async field => {
  let mismatch = true
  const { requested } = open(async id => Response.json(
    mismatch ? { ...reply(id), [field]: 'different', items: [patch('foreign')] } : reply(id),
  ))
  const card = within(await screen.findByTestId('addon-impact'))
  await card.findByRole('status')
  expect(card.queryByRole('link')).toBeNull()
  mismatch = false
  fireEvent.click(card.getByRole('button'))
  const link = await card.findByRole('link')
  expect(link.getAttribute('href')).toBe('#' + patchbayPath('route-' + first))
  expect(requested).toEqual([first, first])
})

it('keeps the focused patch during a schedule reread, then removes the cancelled schedule and inserts a patch', async () => {
  const listeners = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  const schedule = { kind: 'consumer', name: 'nightly-export', detail: '예약', effect: 'dependent' }
  const { waiting, finish } = pendingRead()
  const kept = patch('remaining-route')
  let rereading = false
  const { requested } = open(async id => rereading ? waiting
    : Response.json({ ...reply(id), items: [schedule, kept] }))
  const impact = within(await screen.findByTestId('addon-impact'))
  const link = await impact.findByRole('link', { name: kept.name })
  link.focus()
  rereading = true
  const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'scheduled_automation' }
  act(() => {
    for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
  })
  await waitFor(() => expect(requested).toEqual([first, first]))
  expect(impact.getByText(schedule.name)).toBeTruthy()
  expect(document.activeElement).toBe(link)
  await act(async () => finish(Response.json({ ...reply(first), items: [patch('added'), kept] })))
  await impact.findByRole('link', { name: 'added' })
  expect(document.activeElement).toBe(impact.getByRole('link', { name: kept.name }))
  expect(impact.queryByText(schedule.name)).toBeNull()
  expect(requested).toEqual([first, first])
})

it('reads changed connections when a peer is reconfigured, without repeating the read for worker observations', async () => {
  let next: Promise<Response> | null = null
  const { requested } = open(async id => next ?? Response.json(reply(id)))
  const link = await screen.findByRole('link', { name: 'route-' + first })
  link.focus()
  const snapshot = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
  if (snapshot?.kind !== 'value' || !snapshot.data.configuration) throw new Error('Missing rack data')
  const payload = snapshot.data
  const epoch = currentSessionEpoch()
  const frame = async (value: LaneAddonsPayload) => {
    await act(async () => {
      expect(resourceCache.acceptFrame(LANE_ADDONS_CACHE_KEY, epoch, value)).toBe(true)
    })
  }
  await frame({ ...payload, rows: [{ lane_id: 'another/reading', fields: { activity: 9 } }] })
  expect(requested).toEqual([first])
  const peer = pendingRead()
  next = peer.waiting
  const config = snapshot.data.configuration
  const declarations = config.declarations.map(d => d.id === second ? { ...d, source_revision: 'other-file' } : d)
  await frame({ ...payload, configuration: { ...config, declarations } })
  expect(requested).toEqual([first, first])
  expect(document.activeElement).toBe(link)
  await act(async () => peer.finish(Response.json({ ...reply(first), items: [patch('saved-after')] })))
  await screen.findByRole('link', { name: 'saved-after' })
  expect(link.isConnected).toBe(false)

  // The same installation name with a new revision is a different target.
  const replacement = pendingRead()
  next = replacement.waiting
  const edited = declarations.map(d => d.id === first ? { ...d, source_revision: 'edited' } : d)
  await frame({ ...payload, configuration: { ...config, declarations: edited } })
  const impact = within(screen.getByTestId('addon-impact'))
  expect(impact.queryByRole('link')).toBeNull()
  await act(async () => replacement.finish(Response.json(reply(first))))
  await impact.findByRole('status')
  expect(impact.queryByRole('link')).toBeNull()
})

it('clears the last connections on a refused refresh and can recover', async () => {
  let refused = false
  open(async id => refused
    ? Response.json({ error: 'forbidden' }, { status: 403 })
    : Response.json(reply(id)))
  const impact = within(await screen.findByTestId('addon-impact'))
  await impact.findByRole('link')
  refused = true
  fireEvent.click(impact.getByRole('button'))
  await impact.findByRole('status')
  expect(impact.queryByRole('link')).toBeNull()
  refused = false
  fireEvent.click(impact.getByRole('button'))
  expect((await impact.findByRole('link')).getAttribute('href')).toBe('#' + patchbayPath('route-' + first))
})

it('links a declared page only while the current worker, applied revision and observed URL agree', async () => {
  const url = 'https://viewer.example.test/page'
  const next = 'https://viewer.example.test/restarted'
  const label = 'Camera viewer'
  let address = url
  const { requested } = open(async id => Response.json({ ...owner(id), complete: true, items: [
    { kind: 'page', name: address, detail: label, effect: 'provided' },
    { kind: 'external', name: 'https://webhook.example.test/', detail: 'Webhook', effect: 'provided' },
  ] }))
  const card = () => within(screen.getByTestId('addon-impact'))
  const overview = () => within(screen.getByTestId('addon-overview'))
  await screen.findByText('https://webhook.example.test/')
  expect(card().queryByRole('link')).toBeNull()
  expect(overview().queryByRole('link')).toBeNull()
  const snapshot = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
  if (snapshot?.kind !== 'value' || !snapshot.data.configuration) throw new Error('Missing rack data')
  const config = snapshot.data.configuration
  const revision = owner(first).desired_revision
  const epoch = currentSessionEpoch()
  const frame = async (instance_id: string, observed: string, applied = revision) => {
    const instance: LaneAddonInstanceRow = {
      instance_id, incarnation: 'same', revision: '1', addon_id: 'camera', title: 'Camera', run_id: 'r',
      configuration: { id: first, revision }, runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
      observation_seq: 1, rows_count: 1, action_schema: null,
      package: { presentation: { description: null, readings: [
        { format: 'url', label, lane_id: 'viewer', path: ['page'], unit: null },
      ] } },
    }
    const declarations = config.declarations.map(d => d.id !== first ? d : {
      ...d, instance_id, applied_revision: applied, enabled: true, application: { kind: 'applied' as const, instance_id },
    })
    const data: LaneAddonsPayload = {
      ...snapshot.data, configuration: { ...config, declarations }, instances: [instance],
      rows: [{ kind: 'value', lane_id: instance_id + '/viewer', observed_at: 1, fields: { page: observed } }],
    }
    await act(async () => {
      expect(resourceCache.acceptFrame(LANE_ADDONS_CACHE_KEY, epoch, data)).toBe(true)
    })
    await card().findByText('https://webhook.example.test/')
  }
  await frame('a', url)
  expect(card().getByRole('link').getAttribute('href')).toBe(url)
  expect(overview().getByRole('link').getAttribute('href')).toBe(url)
  await frame('a', next)
  expect(card().queryByRole('link')).toBeNull()
  expect(overview().getByRole('link').getAttribute('href')).toBe(next)
  address = next
  await frame('b', next)
  expect(card().getByRole('link').getAttribute('href')).toBe(next)
  await frame('b', next, 'previous')
  expect(card().queryByRole('link')).toBeNull()
  expect(overview().queryByRole('link')).toBeNull()
  address = 'http://127.0.0.1:9012/'
  await frame('c', address)
  const direct = overview().getByRole('link')
  expect(direct.getAttribute('href')).toBe(address)
  expect(direct.getAttribute('target')).toBe('_blank')
  expect(direct.getAttribute('rel')).toContain('noopener')
  await act(async () => {
    workspaceTargets.value = [{ id: 'default', label: 'Other station', baseUrl: 'https://station.example.test' }]
  })
  await frame('d', address)
  expect(overview().queryByRole('link')).toBeNull()
  expect(card().queryByRole('link')).toBeNull()
  expect(requested).toEqual(Array(7).fill(first))
})
