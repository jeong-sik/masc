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
  const area = within(screen.getByRole('region', { name: '플러그인 요청' }))
  expect(area.getByText(/요청 목록을 받아들이지 못했어요/)).toBeTruthy()
  expect(area.getByText(/모델에 전달되지 않았을 수 있어요/)).toBeTruthy()
  expect(screen.queryByText(/private|listing_refused/)).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
  fireEvent.click(area.getByRole('button', { name: '요청 상태 다시 읽기' }))
  expect(refresh).toHaveBeenCalledOnce()
  view.rerender(html`<${AddonHostStatus} instance=${worker} refresh=${refresh} />`)
  expect(screen.queryByRole('region', { name: '플러그인 요청' })).toBeNull()
})

it('identifies a failed worker separately from the last known queue', () => {
  const refresh = vi.fn()
  const instance = { ...worker, phase: { kind: 'failed', message: 'private worker diagnostic' },
    host_requests: { issue: { kind: 'listing_refused' },
      waiting: [{ request_id: 'one', reason: { reason: 'every_slot_held' } }] } }
  render(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  expect(screen.getByText(/플러그인 실행 중 오류/)).toBeTruthy()
  expect(screen.getByText(/마지막 확인 · 모든 연결이 잠시 대기 중 · 1건/)).toBeTruthy()
  expect(screen.queryByText(/private|요청 목록을 받아들이지/)).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
})

it('separates a delivery failure from account waits and keeps request numbers in details', () => {
  const refresh = vi.fn()
  const issue = { kind: 'result_delivery_failed', detail: 'private error' }
  const waiting = ['one', 'two'].map(request_id => ({ request_id,
    reason: { reason: 'provider_auth_refused', detail: 'private challenge' } }))
  const instance = { ...worker, host_requests: { issue, waiting } }
  const view = render(html`<${AddonHostStatus} instance=${instance} refresh=${refresh} />`)
  expect(screen.getByText(/전달을 확인하지 못했어요/)).toBeTruthy()
  const group = screen.getByText('계정 인증 확인 필요 · 2건')
  const details = group.closest('details')!
  expect(details.open).toBe(false)
  fireEvent.click(group)
  expect(within(details).getAllByRole('listitem').map(i => i.textContent)).toEqual(['one', 'two'])
  expect(screen.queryByText(/private|provider_auth_refused/)).toBeNull()
  const retained = { ...instance, runtime_presence: 'retained' }
  view.rerender(html`<${AddonHostStatus} instance=${retained} refresh=${refresh} />`)
  expect(screen.getByText(/이전 실행/)).toBeTruthy()
  expect(screen.queryByRole('button')).toBeNull()
  expect(refresh).not.toHaveBeenCalled()
})
