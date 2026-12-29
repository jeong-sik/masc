// @vitest-environment jsdom
import { cleanup, render, waitFor } from '@testing-library/react'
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

it('does not report a job that was never turned on as a failure', async () => {
  answer = ended({ kind: 'not_asked', reason: 'off', detail: 'the lane is off' })
  const view = render(html`<${CuratorStatus} readAt=${1} />`)
  await waitFor(() => expect(view.container.querySelector('p')).not.toBeNull())
  expect(view.container.querySelector('.kn-notice--warn')).toBeNull()
  expect(view.container.textContent).not.toContain('the lane is off')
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
