// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { CuratorStatus } from './curator-status'

function ended(classification: Record<string, string>) {
  return {
    owner: {
      pending: false, in_flight: false, observation_retry: false, set_aside: 0,
      activity: { kind: 'waiting' },
      last_pass: {
        started_at: '2026-12-28T00:00:00Z', ended_at: '2026-12-28T00:01:00Z',
        outcome: { kind: 'ended', classification },
      },
    },
  }
}

let answer: unknown
beforeEach(() => {
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => Response.json(answer)))
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

it('drops the previous diagnostic when the new read only permits the current phase', async () => {
  const detail = 'fixture-keeper: rejected job'
  answer = ended({ kind: 'host_failed', detail })
  const view = render(html`<${CuratorStatus} readAt=${1} />`)
  await waitFor(() => expect(view.container.textContent).toContain(detail))
  let release!: (response: Response) => void
  const pending = new Promise<Response>(resolve => { release = resolve })
  vi.mocked(fetch).mockReturnValueOnce(pending)
  view.rerender(html`<${CuratorStatus} readAt=${2} />`)
  expect(view.container.querySelector('[aria-busy="true"]')).not.toBeNull()
  expect(view.container.textContent).not.toContain(detail)
  release(Response.json({ owner: { phase: 'asking' } }))
  const phase = await view.findByRole('status')
  expect(phase.textContent).toBeTruthy()
  expect(view.container.textContent).not.toContain(detail)
  expect(view.container.querySelector('time')).toBeNull()
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
})

it('does not report a job that was never turned on as a failure', async () => {
  answer = ended({ kind: 'not_asked', reason: 'off', detail: 'the lane is off' })
  const view = render(html`<${CuratorStatus} readAt=${1} />`)
  await waitFor(() => expect(view.container.querySelector('p')).not.toBeNull())
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  expect(view.container.textContent).not.toContain('the lane is off')
})

it('rechecks a slot wait without a memory change and withdraws the prior slot on a scoped read', async () => {
  const waiting = '2026-12-29T14:12:03.000Z'
  const started = '2026-12-29T14:14:08.000Z'
  const slot = 'runtime-fixture-22'
  const walking = (since: string, stage: unknown) => ({
    owner: {
      pending: false, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', facts: 1, visit: { kind: 'search' }, since, stage },
    },
  })
  answer = walking(waiting, { kind: 'waiting_for_slot' })
  const view = render(html`<${CuratorStatus} readAt=${1} />`)
  const since = () => view.container.querySelector('time')?.dateTime
  await waitFor(() => expect(since()).toBe(waiting))
  expect(view.container.querySelector('code')).toBeNull()
  answer = walking(started, { kind: 'http', slot_id: slot })
  fireEvent.click(view.getByRole('button'))
  await waitFor(() => expect(since()).toBe(started))
  expect(view.container.querySelector('code')?.textContent).toBe(slot)
  let release!: (value: Response) => void
  vi.mocked(fetch).mockReturnValueOnce(new Promise<Response>(resolve => { release = resolve }))
  fireEvent.click(view.getByRole('button'))
  expect(view.container.textContent).not.toContain(slot)
  expect(since()).toBeUndefined()
  release(Response.json({ owner: { phase: 'asking' } }))
  await view.findByRole('status')
  expect(view.container.textContent).not.toContain(slot)
  expect(since()).toBeUndefined()
  for (const [url, init] of vi.mocked(fetch).mock.calls) {
    expect(String(url)).toContain('/api/v1/dashboard/workspace-memory-curator')
    expect(init?.method ?? 'GET').toBe('GET')
    expect(init?.cache).toBe('no-store')
  }
})

it('refreshes the subject count and only shows retrieved sources during classification', async () => {
  const walking = (facts: number, visit: unknown) => ({
    owner: {
      pending: false, in_flight: true, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', facts, visit },
    },
  })
  const status = (readAt: number) => html`<${CuratorStatus} readAt=${readAt} />`
  answer = walking(5, { kind: 'search' })
  const view = render(status(1))
  const counts = () => Array.from(view.container.querySelectorAll('data'), n => Number(n.value))
  await waitFor(() => expect(counts()).toEqual([5]))
  const coverage = { original_only: 1, omitted_neighbors: 3 }
  answer = walking(2, { kind: 'classify', other_sources: 7, coverage })
  view.rerender(status(2))
  await waitFor(() => expect(counts()).toEqual([2, 7, 1, 3]))
  const { owner } = ended({ kind: 'drained' })
  answer = { owner: { ...owner, last_pass: { ...owner.last_pass, coverage } } }
  view.rerender(status(3))
  await waitFor(() => expect(counts()).toEqual([1, 3]))
  answer = walking(1, { kind: 'search' })
  view.rerender(status(4))
  await waitFor(() => expect(counts()).toEqual([1]))
})
