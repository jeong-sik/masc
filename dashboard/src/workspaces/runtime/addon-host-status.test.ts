import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonHostStatus } from './addon-host-status'
import { waitingAskCards } from './addon-ask-focus'
import type { LaneAddonInstanceRow, LaneAddonModelAttempt } from './types'

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
})

const worker: LaneAddonInstanceRow = {
  instance_id: 'plugin', addon_id: 'diagrams', title: 'Diagrams', revision: 'a', incarnation: 'plugin',
  run_id: 'desk', runtime_presence: 'live', phase: { kind: 'attached' }, stopping: false,
  observation_seq: 2, rows_count: 0, action_schema: null,
}

it('withholds the jump when the waiting request or its answering worker is ambiguous', () => {
  const ask = { declaration_id: 'guide', ask_id: 'choice', addon_id: worker.addon_id, answer_instance_id: worker.instance_id,
    title: 'Guide', context: null, asked_at: 1, keeper: null, questions: [] }
  const wait = { request_id: ask.ask_id, reason: { reason: 'awaiting_operator' } }
  const model = { ...wait, reason: { reason: 'provider_unavailable' } }
  const host = { waiting_complete: true, waiting: [wait] }
  const live = { ...worker, configuration: { id: 'guide', revision: 'first' }, host_requests: host }
  expect(waitingAskCards(live, [ask]).has(ask.ask_id)).toBe(true)
  for (const cards of [[ask, ask], [{ ...ask, declaration_id: 'another' }], [{ ...ask, answer_instance_id: 'other' }],
    [{ ...ask, addon_id: 'other' }], [{ ...ask, answer_instance_id: undefined }]]) {
    expect(waitingAskCards(live, cards).size).toBe(0)
  }
  for (const reading of [{ ...host, waiting: [model] }, { ...host, waiting: [wait, model] },
    { ...host, waiting: [model, wait] }, { ...host, waiting_complete: false }, { ...host, issue: { kind: 'listing_failed' } }]) {
    expect(waitingAskCards({ ...live, host_requests: reading }, [ask]).size).toBe(0)
  }
  expect(waitingAskCards({ ...live, stopping: true }, [ask]).size).toBe(0)
})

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

it('tells a request that a Gate stopped from one that a walk refused', () => {
  const unheard = (request_id: string, cause: string) => ({ request_id,
    reason: { reason: 'patch_walk_unheard', cause, detail: 'private diagnostic' } })
  const waiting = [unheard('gate', 'no_walk_took'), unheard('refused', 'walk_refused'), unheard('same', 'no_walk_took')]
  const view = render(html`<${AddonHostStatus} instance=${{ ...worker, host_requests: { waiting } }} refresh=${vi.fn()} />`)
  const group = (id: string) => screen.getByText(id).closest('details')
  expect(group('gate')).toBe(group('same'))
  expect(group('gate')).not.toBe(group('refused'))
  expect(view.container.textContent).not.toContain('private diagnostic')
})

it('keeps simultaneous HTTP refusals with the current installation, attempt and model job', () => {
  const refresh = vi.fn()
  authSession.value = makeSignedInSession()
  const entry = {
    ...worker,
    configuration: { id: 'installed', revision: 'b' },
    package: { exact_outputs: { author: {}, grade: {} } },
  }
  const reason = { reason: 'provider_unavailable', detail: 'private diagnostic with HTTP 429, HTTP 401, HTTP 403', until: 2_000_000_000 }
  const timed = { request_id: 'timed', reason: { reason: 'every_slot_held', until: reason.until + 60 } }
  const draw = (model?: unknown, override: Partial<LaneAddonInstanceRow> = {}) => html`
    <${AddonHostStatus} instance=${{ ...entry, ...override, host_requests: {
      waiting: [{ request_id: 'original', reason, model }, timed],
    } }} refresh=${refresh} />`
  const actual = {
    job: 'installed/grade', http_429_observed: true, http_401_observed: true, http_403_observed: false,
  } satisfies LaneAddonModelAttempt
  const view = render(draw(actual))
  const groupFor = (id: string) => screen.getByText(id).closest('details')!
  const expand = (id = 'original') => {
    const group = groupFor(id)
    if (!group.open) fireEvent.click(group.querySelector('summary')!)
    return within(group)
  }
  const detail = expand()
  expect(detail.getByRole('link').getAttribute('href')).toBe('#/models?job=installed%2Fgrade')
  expect(detail.getByText(/HTTP 429/)).toBeTruthy()
  expect(detail.getByText(/HTTP 401/)).toBeTruthy()
  expect(detail.queryByText(/HTTP 403/)).toBeNull()
  expect(detail.getByRole('note')).toBeTruthy()
  expect(groupFor('original').querySelector('time')).toBeNull()
  expect(expand('timed').queryByRole('note')).toBeNull()
  expect(groupFor('timed').querySelector('time')?.dateTime).toBe(new Date(timed.reason.until * 1000).toISOString())
  expect(view.container.textContent).not.toContain('private diagnostic')
  fireEvent.click(screen.getByRole('button', { name: '요청 상태 다시 불러오기' }))
  expect(refresh).toHaveBeenCalledOnce()

  // A later pass can still have the same request id, but only its own response counts.
  view.rerender(draw({ job: 'installed/author', http_429_observed: false, http_401_observed: 'true', http_403_observed: true }))
  expect(expand().getByRole('link').getAttribute('href')).toBe('#/models?job=installed%2Fauthor')
  expect(expand().getByText(/HTTP 403/)).toBeTruthy()
  expect(screen.queryByText(/HTTP (401|429)/)).toBeNull()
  view.rerender(draw({ job: 'installed/grade', http_429_observed: true } satisfies LaneAddonModelAttempt))
  expect(expand().getByText(/HTTP 429/)).toBeTruthy()
  expect(screen.queryByText(/HTTP (401|403)/)).toBeNull()
  for (const model of [undefined, { ...actual, job: 'other/grade' }, { ...actual, job: 'installed/missing' }]) {
    view.rerender(draw(model))
    expect(expand().queryByRole('link')).toBeNull()
    expect(screen.queryByText(/HTTP (401|403|429)/)).toBeNull()
  }
  view.rerender(draw(actual, { runtime_presence: 'retained' }))
  expect(expand().queryByRole('link')).toBeNull()
  expect(expand().queryByRole('note')).toBeNull()
  authSession.value = makeSignedInSession({ role: 'worker' })
  view.rerender(draw(actual))
  expect(expand().queryByRole('link')).toBeNull()
  expect(screen.getByText('installed/grade')).toBeTruthy()
  expect(refresh).toHaveBeenCalledOnce()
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
