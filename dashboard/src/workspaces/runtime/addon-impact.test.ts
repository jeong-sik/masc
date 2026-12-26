// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonsTab } from './addons-tab'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from './types'

afterEach(() => {
  cleanup()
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

it('follows only the selected installation, ignoring a late response after a switch or a broken link', async () => {
  let finish!: (response: Response) => void
  const waiting = new Promise<Response>(resolve => { finish = resolve })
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

it('reads changed connections when a peer is reconfigured, without repeating the read for worker observations', async () => {
  let patchId = 'saved-before'
  const { requested } = open(async id => Response.json({ ...reply(id), items: [patch(patchId)] }))
  await screen.findByRole('link', { name: patchId })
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
  patchId = 'saved-after'
  const config = snapshot.data.configuration
  const declarations = config.declarations.map(d => d.id === second ? { ...d, source_revision: 'other-file' } : d)
  await frame({ ...payload, configuration: { ...config, declarations } })
  await screen.findByRole('link', { name: patchId })
  expect(requested).toEqual([first, first])
})
