// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observerConnected, resetObserverStateForTests, startObserverStream, stopObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { StudyDialog } from './study-dialog'
import { studyCacheKey } from './study-results'
import { openFeedback } from './study-session'
import { address, rows } from './study.test-fixture'

const target = { address, declarationId: 'reading', title: '복습', askId: 's01-ask' }
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), {
  status, headers: { 'content-type': 'application/json' },
})
function snapshot(worker: string) {
  const instance = { instance_id: worker, configuration: { id: target.declarationId }, runtime_presence: 'live', stopping: false }
  return json({ instances: [instance], rows: rows.map(row => ({ ...row,
    lane_id: row.lane_id.replace('live-7/', worker + '/') })) })
}

beforeEach(() => {
  resetAuthStateForTests()
  resetObserverStateForTests()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
  bumpSessionEpoch()
  openFeedback(target)
})
afterEach(() => {
  cleanup()
  stopObserverStream()
  resetObserverStateForTests()
  bumpSessionEpoch()
  resetAuthStateForTests()
  resourceCache.clearAll()
  vi.unstubAllGlobals()
})

it('keeps rehearsal through a temporary read failure and removes all results on denial', async () => {
  const fetcher = vi.fn()
    .mockResolvedValueOnce(snapshot('live-7'))
    .mockResolvedValueOnce(json({ message: 'offline' }, 503))
    .mockResolvedValueOnce(snapshot('live-7'))
    .mockResolvedValueOnce(json({ message: 'forbidden' }, 403))
  vi.stubGlobal('fetch', fetcher)
  const view = render(html`<${StudyDialog} />`)
  fireEvent.click(await view.findByRole('button', { name: /오답 복습/ }))
  const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  const progress = () => within(view.container).getByRole<HTMLProgressElement>('progressbar', { name: '이번 복습' }).value
  click('답과 근거 보기')
  click('기억났어요')
  expect(progress()).toBe(1)
  click('다시 읽기')
  await view.findByRole('alert')
  expect(progress()).toBe(1)
  click('다시 읽기')
  await waitFor(() => expect(view.queryByRole('alert')).toBeNull())
  expect(progress()).toBe(1)
  click('다시 읽기')
  await view.findByRole('alert')
  expect(view.queryByRole('progressbar')).toBeNull()
  expect(view.queryByText('2 / 5')).toBeNull()
  expect(fetcher).toHaveBeenCalledTimes(4)
})

it('reconciles the specific answer after a declaration change and releases its snapshot on close', async () => {
  let changes!: ReadableStreamDefaultController<Uint8Array>
  const stream = new ReadableStream<Uint8Array>({ start(controller) { changes = controller } })
  const observer = startObserverStream({ autoReconnect: false, fetchImpl: async () => new Response(stream, { headers: observerHeaders }) })
  const fetcher = vi.fn()
    .mockResolvedValueOnce(snapshot('live-7'))
    .mockResolvedValueOnce(json({ instances: [], rows: [] }))
    .mockResolvedValueOnce(json({ asks: [{ declaration_id: target.declarationId, ask_id: target.askId,
      resolution: { state: 'answered' }, study: { ...address, instance_id: 'new' } }] }))
    .mockResolvedValueOnce(snapshot('new'))
  vi.stubGlobal('fetch', fetcher)
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${StudyDialog} />`)
    await view.findByText('2 / 5')
    const key = studyCacheKey(target)
    changes.enqueue(new TextEncoder().encode('data: {"type":"workspace_dataset_changed","dataset":"lane_addon_declarations"}\n\n'))
    await waitFor(() => expect(resourceCache.peek(key)).toMatchObject({
      kind: 'value', data: { address: { instance_id: 'new' } },
    }))
    expect(fetcher.mock.calls.map(args => args[0])).toEqual([
      '/api/v1/lane-addons?instance_id=live-7',
      '/api/v1/lane-addons?instance_id=live-7',
      '/api/v1/lane-addons/asks?include_resolved=true',
      '/api/v1/lane-addons?instance_id=new',
    ])
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(resourceCache.observeKeepingLastValue(key).value.kind).toBe('loading')
  } finally {
    changes.close()
    await observer
  }
})
