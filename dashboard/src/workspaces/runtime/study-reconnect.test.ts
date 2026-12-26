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
    .mockResolvedValueOnce(json({ principal: { kind: 'human', id: 'acct-admin-1' },
      role: 'admin', binding: { kind: 'browser_session' } }))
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
  expect(view.queryByText('누적 정답')).toBeNull()
  expect(fetcher.mock.calls.map(args => args[0])).toEqual([
    ...Array<string>(4).fill('/api/v1/lane-addons?instance_id=live-7'),
    '/api/v1/auth/whoami',
  ])
})

it('reconciles the specific answer after a declaration change and releases its snapshot on close', async () => {
  let changes!: ReadableStreamDefaultController<Uint8Array>
  const stream = new ReadableStream<Uint8Array>({ start(controller) { changes = controller } })
  const observer = startObserverStream({ autoReconnect: false, fetchImpl: async () => new Response(stream, { headers: observerHeaders }) })
  const fetcher = vi.fn()
    .mockResolvedValueOnce(snapshot('live-7'))
    .mockResolvedValueOnce(json({ instances: [], rows: [] }))
    .mockResolvedValueOnce(json({ declaration_id: target.declarationId, ask_id: target.askId,
      resolution: { state: 'answered' }, study: { ...address, instance_id: 'new' } }))
    .mockResolvedValueOnce(snapshot('new'))
  vi.stubGlobal('fetch', fetcher)
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${StudyDialog} />`)
    const total = await view.findByText('누적 정답')
    expect(total.nextElementSibling?.textContent).toBe('2 / 5')
    const key = studyCacheKey(target)
    changes.enqueue(new TextEncoder().encode('data: {"type":"workspace_dataset_changed","dataset":"lane_addon_declarations"}\n\n'))
    await waitFor(() => expect(resourceCache.peek(key)).toMatchObject({
      kind: 'value', data: { address: { instance_id: 'new' }, results: { measures: { score: { n: 2, d: 5 } } } },
    }))
    expect(fetcher.mock.calls.map(args => args[0])).toEqual([
      '/api/v1/lane-addons?instance_id=live-7',
      '/api/v1/lane-addons?instance_id=live-7',
      '/api/v1/lane-addons/asks?declaration_id=reading&ask_id=s01-ask',
      '/api/v1/lane-addons?instance_id=new',
    ])
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(resourceCache.observeKeepingLastValue(key).value.kind).toBe('loading')
  } finally {
    changes.close()
    await observer
  }
})

it.each([
  { askId: target.askId, duringLookup: true },
  { askId: null, duringLookup: false },
])('finds a new worker after a gap with ask $askId, including a notice during lookup', async ({ askId, duringLookup }) => {
  const current = { ...target, askId }
  openFeedback(current)
  let changes!: ReadableStreamDefaultController<Uint8Array>
  const stream = new ReadableStream<Uint8Array>({ start(controller) { changes = controller } })
  const observer = startObserverStream({ autoReconnect: false, fetchImpl: async () => new Response(stream, { headers: observerHeaders }) })
  const notice = (instance_id: string) => {
    const data = JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id })
    changes.enqueue(new TextEncoder().encode(`data: ${data}\n\n`))
  }
  const lookup = '/api/v1/lane-addons/asks?declaration_id=reading' + (askId === null ? '' : '&ask_id=s01-ask')
  const result = { declaration_id: target.declarationId, ask_id: askId, resolution: askId === null ? null : { state: 'answered' } }
  let finish!: () => void
  const resolving = new Promise<Response>(resolve => {
    finish = () => resolve(json({ ...result, study: null }))
  })
  const fetcher = vi.fn()
    .mockResolvedValueOnce(snapshot('live-7'))
    .mockResolvedValueOnce(json({ instances: [], rows: [] }))
    .mockReturnValueOnce(resolving)
    .mockResolvedValueOnce(json({ instances: [], rows: [] }))
    .mockResolvedValueOnce(json({ ...result, study: { ...address, instance_id: 'new' } }))
    .mockResolvedValueOnce(snapshot('new'))
  vi.stubGlobal('fetch', fetcher)
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${StudyDialog} />`)
    const total = await view.findByText('누적 정답')
    expect(total.nextElementSibling?.textContent).toBe('2 / 5')
    notice('unrelated')
    notice('live-7')
    await waitFor(() => expect(fetcher.mock.calls.at(-1)?.[0]).toBe(lookup))
    if (duringLookup) notice('new')
    finish()
    if (!duringLookup) {
      await view.findByRole('alert')
      notice('new')
    }
    await waitFor(() => expect(resourceCache.peek(studyCacheKey(current))).toMatchObject({
      kind: 'value', data: { address: { instance_id: 'new' }, results: { measures: { score: { n: 2, d: 5 } } } },
    }))
    expect(fetcher.mock.calls.map(([url]) => url)).toEqual([
      '/api/v1/lane-addons?instance_id=live-7',
      '/api/v1/lane-addons?instance_id=live-7', lookup,
      '/api/v1/lane-addons?instance_id=live-7', lookup,
      '/api/v1/lane-addons?instance_id=new',
    ])
    expect(fetcher.mock.calls.every(([, options]) => options.method === 'GET')).toBe(true)
  } finally {
    changes.close()
    await observer
  }
})
