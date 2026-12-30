import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { AddonHostStatus } from './addon-host-status'
import type { LaneAddonInstanceRow } from './types'

afterEach(cleanup)

const worker: LaneAddonInstanceRow = {
  instance_id: 'plugin', addon_id: 'diagrams', title: 'Diagrams', revision: 'a', incarnation: 'plugin',
  run_id: 'desk', runtime_presence: 'live', phase: { kind: 'attached' }, stopping: false,
  observation_seq: 2, rows_count: 0, action_schema: null,
}

it('surfaces a refused request list even without a queue, and only refreshes on demand', () => {
  const refresh = vi.fn()
  const issue = { kind: 'listing_refused', detail: 'private worker input' }
  const instance = { ...worker, host_requests: { issue, waiting: [] } }
  const view = render(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  const section = screen.getByRole('region', { name: 'Add-on 요청' })
  const area = within(section)
  expect(section.hasAttribute('data-attention')).toBe(true)
  expect(area.getByRole('status').textContent?.trim()).toBeTruthy()
  expect(screen.queryByText(/private|listing_refused/)).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
  fireEvent.click(area.getByRole('button'))
  expect(refresh).toHaveBeenCalledOnce()
  view.rerender(html`<${AddonHostStatus} instance=${worker} refresh=${refresh} />`)
  expect(screen.queryByRole('region', { name: 'Add-on 요청' })).toBeNull()
})

it('keeps the operator refresh available when a partial listing has no visible waits', () => {
  const refresh = vi.fn()
  const instance = { ...worker, host_requests: { waiting: [], waiting_complete: false } }
  const view = render(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  fireEvent.click(screen.getByRole('button'))
  expect(refresh).toHaveBeenCalledOnce()
  const complete = { ...worker, host_requests: { waiting: [], waiting_complete: true } }
  view.rerender(html`<${AddonHostStatus} instance=${complete} refresh=${refresh} />`)
  expect(screen.queryByRole('region', { name: 'Add-on 요청' })).toBeNull()
})

it('only offers binding recovery for the live failed worker that can accept it', () => {
  const refresh = vi.fn()
  const retry = vi.fn()
  const failed = { ...worker, phase: { kind: 'failed' }, observation_seq: 0 }
  const blocked = { cycles: 0, waiting: [], waiting_complete: false, can_retry_binding: true }
  const panel = (instance: LaneAddonInstanceRow, retryBinding?: () => void) =>
    html`<${AddonHostStatus} instance=${instance} refresh=${refresh} retryBinding=${retryBinding} />`
  const view = render(panel({ ...failed, host_requests: blocked }))
  expect(screen.queryByRole('button', { name: '관측 다시 요청' })).toBeNull()
  for (const item of [
    { ...failed, host_requests: blocked, incarnation: '' },
    { ...failed, host_requests: { ...blocked, can_retry_binding: false } },
    { ...failed, host_requests: { ...blocked, cycles: 1 } },
    { ...worker, host_requests: blocked },
  ]) {
    view.rerender(panel(item, retry))
    expect(screen.queryByRole('button', { name: '관측 다시 요청' })).toBeNull()
  }
  expect(retry).not.toHaveBeenCalled()
  view.rerender(panel({ ...failed, host_requests: blocked }, retry))
  fireEvent.click(screen.getByRole('button', { name: '관측 다시 요청' }))
  expect(retry).toHaveBeenCalledOnce()
  expect(refresh).not.toHaveBeenCalled()
  view.rerender(panel({ ...failed, host_requests: blocked, stopping: true }, retry))
  expect(screen.getByRole('status').textContent).toContain('중지 중')
  expect(screen.queryByRole('button')).toBeNull()
  view.rerender(panel({ ...failed, runtime_presence: 'retained', host_requests: blocked }, retry))
  expect(screen.getByRole('status').textContent).toContain('종료')
  expect(screen.queryByRole('button')).toBeNull()
  expect(retry).toHaveBeenCalledOnce()
})

it('identifies a failed worker separately from the last known queue without leaking diagnostics', () => {
  const refresh = vi.fn()
  const hostRequests = { issue: { kind: 'listing_refused' },
    waiting: [{ request_id: 'one', reason: { reason: 'every_slot_held' } }] }
  const healthy = { ...worker, host_requests: hostRequests }
  const view = render(html`<${AddonHostStatus} instance=${healthy} refresh=${refresh} />`)
  const healthyStatus = within(screen.getByRole('region', { name: 'Add-on 요청' })).getByRole('status').textContent
  const healthySummary = view.container.querySelector('details summary')?.textContent

  const instance = { ...worker, phase: { kind: 'failed', message: 'private worker diagnostic' },
    host_requests: hostRequests }
  view.rerender(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  const section = screen.getByRole('region', { name: 'Add-on 요청' })
  const area = within(section)
  expect(section.hasAttribute('data-attention')).toBe(true)
  expect(area.getByRole('status').textContent).not.toBe(healthyStatus)
  expect(view.container.querySelector('details summary')?.textContent).not.toBe(healthySummary)
  expect(area.getByText(/1건/)).toBeTruthy()
  expect(screen.queryByText(/private|listing_refused/)).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
})

it('keeps retry times attached to their own requests as the host updates', () => {
  const first = Date.UTC(2030, 0, 2, 15) / 1000
  const held = (request_id: string, until: unknown) => ({ request_id, reason: { reason: 'every_slot_held', until } })
  const renderWaits = (waiting: ReturnType<typeof held>[]) => html`<${AddonHostStatus}
    instance=${{ ...worker, host_requests: { waiting } }} refresh=${vi.fn()} />`
  const view = render(renderWaits([held('a', first), held('b', first + 60), held('c', first), held('d', 'bad')]))
  const group = (id: string) => screen.getByText(id).closest('details')!
  const clock = (id: string) => screen.getByText(id).closest('li')!.querySelector('time')?.dateTime
  expect(group('a')).toBe(group('c'))
  expect(clock('a')).toBe(new Date(first * 1000).toISOString())
  expect(clock('b')).toBe(new Date((first + 60) * 1000).toISOString())
  expect(clock('d')).toBeUndefined()
  fireEvent.click(group('b').querySelector('summary')!)
  view.rerender(renderWaits([held('b', first + 120)]))
  expect(group('b').open).toBe(true)
  expect(group('b').querySelector<HTMLTimeElement>('summary time')?.dateTime).toBe(new Date((first + 120) * 1000).toISOString())
  expect(screen.queryByText('a')).toBeNull()
})

it('separates a delivery failure from account waits and keeps request numbers in details', () => {
  const refresh = vi.fn()
  const issue = { kind: 'result_delivery_failed', detail: 'private error' }
  const waiting = ['one', 'two'].map(request_id => ({ request_id,
    reason: { reason: 'provider_auth_refused', detail: 'private challenge' } }))
  const listingInstance = { ...worker, host_requests: { issue: { kind: 'listing_refused' }, waiting } }
  const view = render(html`<${AddonHostStatus} instance=${listingInstance} refresh=${refresh} />`)
  const listingStatus = within(screen.getByRole('region', { name: 'Add-on 요청' })).getByRole('status').textContent

  const instance = { ...worker, host_requests: { issue, waiting } }
  view.rerender(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  const section = screen.getByRole('region', { name: 'Add-on 요청' })
  expect(section.hasAttribute('data-attention')).toBe(true)
  const liveStatus = within(section).getByRole('status').textContent
  expect(liveStatus).not.toBe(listingStatus)
  const summary = view.container.querySelector('details summary')!
  const details = summary.closest('details')!
  expect(details.open).toBe(false)
  fireEvent.click(summary)
  expect(within(details).getAllByRole('listitem').map(i => i.textContent)).toEqual(['one', 'two'])
  expect(screen.queryByText(/private|provider_auth_refused/)).toBeNull()
  const retained = { ...instance, runtime_presence: 'retained' }
  view.rerender(html`<${AddonHostStatus} instance=${retained} refresh=${refresh} />`)
  expect(within(screen.getByRole('region', { name: 'Add-on 요청' })).getByRole('status').textContent).not.toBe(liveStatus)
  expect(screen.queryByRole('button')).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
})
