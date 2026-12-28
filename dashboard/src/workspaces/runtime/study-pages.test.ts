// @vitest-environment jsdom
import { Buffer } from 'node:buffer'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { observedLoading, resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { expectWireRecord } from '../../lib/wire-decode'
import { makeSignedInSession } from '../../test-support/auth-session'
import { StudyDialog } from './study-dialog'
import { studyInstallation } from './study-control'
import { InstallationRowActions } from './study-row-actions'
import type { LaneAddonInstanceRow } from './types'
import { loadStudy, studyCacheKey } from './study-results'
import { closeStudy, openFeedback } from './study-session'
import { address, rows } from './study.test-fixture'

const target = { address, declarationId: 'quiz', title: '학습', askId: 's01-ask' }
const instanceId = address.instance_id
const path = `/api/v1/lane-addons?instance_id=${instanceId}`
const operator = '/api/v1/lane-addons/operator'
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), {
  status, headers: { 'content-type': 'application/json' },
})

const original = rows.map(row => ({
  ...row,
  lane_id: row.lane_id.slice((instanceId + '/').length),
  fields: expectWireRecord(expectWireRecord(row, 'row').fields, 'fields'),
}))
const round = original.filter(({ lane_id: lane, fields }) =>
  lane === address.measures_lane || lane === address.review_lane
    || (lane === address.questions_lane && fields.ask_id === target.askId)
    || (lane === address.sessions_lane && fields.session_id === 's01'))
const payload = Buffer.from(JSON.stringify(round))
const archive = Buffer.from(JSON.stringify(original))
const split = payload.indexOf('🧾') + 1

function summary(revision: string, overrides: Record<string, unknown> = {}) {
  const instance = { instance_id: instanceId, configuration: { id: target.declarationId },
    runtime_presence: 'live', stopping: false, package: { resources: { max_reply_bytes: 65536 } } }
  const totals = original.find(row => row.lane_id === address.measures_lane)
  if (!totals) throw new Error('no summary')
  return json({ instances: [instance], rows: [{ ...totals, lane_id: instanceId + '/' + address.measures_lane,
    fields: { ...totals.fields, study_pages: { revision }, ...overrides } }] })
}

function page(data: Buffer, revision: string, offset = 0, end = data.length, whole = false) {
  return { kind: 'study_page', revision, offset, bytes: data.length,
    ...(whole ? {} : { ask_id: target.askId }),
    data_base64: data.subarray(offset, end).toString('base64'),
    'io.github.jeong-sik/masc.observation-effect': 'reads_only' }
}

function post(init: RequestInit | undefined) {
  expect(init?.method).toBe('POST')
  expect(init?.cache).toBe('no-store')
  const body = expectWireRecord(JSON.parse(String(init?.body)), 'request')
  expect(body).toMatchObject({ instance_id: instanceId, expected_incarnation: instanceId, mode: 'invoke' })
  return expectWireRecord(body.arguments, 'args')
}

beforeEach(() => {
  resetAuthStateForTests()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
  bumpSessionEpoch()
})

afterEach(() => {
  cleanup()
  closeStudy()
  bumpSessionEpoch()
  resetAuthStateForTests()
  resourceCache.clearAll()
  vi.unstubAllGlobals()
})

it('waits for the split UTF-8 answer, opens all records only on request, and searches without another read', async () => {
  const calls: unknown[] = []
  let complete!: (response: Response) => void
  const pending = new Promise<Response>(resolve => { complete = resolve })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input) === path) return summary('v1')
    if (String(input) !== operator) return json({}, 404)
    const args = post(init)
    calls.push(args)
    if (args.ask_id === undefined) return json(page(archive, 'v1', 0, archive.length, true))
    return args.offset === 0 ? json(page(payload, 'v1', 0, split)) : pending
  }))
  openFeedback(target)
  const view = render(html`<${StudyDialog} />`)
  const answers = () => view.container.querySelectorAll('details[data-verdict]')
  const ask = { kind: 'study_page', ask_id: target.askId, revision: 'v1' }
  await waitFor(() => expect(calls).toEqual([{ ...ask, offset: 0 }, { ...ask, offset: split }]))
  expect(view.queryByText('누적 정답')).toBeNull()
  await act(async () => { complete(json(page(payload, 'v1', split))) })
  expect((await view.findByText('누적 정답')).nextElementSibling?.textContent).toBe('2 / 5')
  expect(answers()).toHaveLength(3)
  expect(view.getAllByText(/원장 🧾/).length).toBeGreaterThan(0)
  expect(view.queryByRole('searchbox')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '전체 기록' }))
  const search = await view.findByRole('searchbox', { name: '풀이 검색' })
  expect(answers()).toHaveLength(6)
  expect(calls.at(-1)).toEqual({ kind: 'study_page', revision: 'v1', offset: 0 })
  fireEvent.input(search, { target: { value: 'p-2' } })
  await waitFor(() => expect(answers()).toHaveLength(1))
  expect(answers()[0]?.getAttribute('data-verdict')).toBe('correct')
  fireEvent.click(view.getByRole('button', { name: '이번 풀이' }))
  expect(answers()).toHaveLength(3)
  expect(calls).toHaveLength(3)
})

it('discards the old prefix and reads the new version from byte zero', async () => {
  const request = vi.fn()
    .mockResolvedValueOnce(summary('old'))
    .mockResolvedValueOnce(json(page(payload, 'old', 0, split)))
    .mockResolvedValueOnce(json({ kind: 'study_changed' }))
    .mockResolvedValueOnce(summary('fresh'))
    .mockResolvedValueOnce(json(page(payload, 'fresh')))
  vi.stubGlobal('fetch', request)
  expect(await loadStudy(target, 'manual')).toMatchObject({ kind: 'value', data: {
    extent: 'round', results: { measures: { score: { n: 2, d: 5 } } },
  } })
  expect(request.mock.calls.map(([url]) => String(url))).toEqual([path, operator, operator, path, operator])
  expect(post(request.mock.calls.at(-1)?.[1])).toMatchObject({ revision: 'fresh', offset: 0 })
})

it('does not poll when the host still has the same stale version', async () => {
  const request = vi.fn()
    .mockResolvedValueOnce(summary('old'))
    .mockResolvedValueOnce(json({ kind: 'study_changed' }))
    .mockResolvedValueOnce(summary('old'))
  vi.stubGlobal('fetch', request)
  expect(await loadStudy(target, 'manual')).toMatchObject({ kind: 'failed', error: { code: 'study_changed' } })
  expect(request).toHaveBeenCalledTimes(3)
})

it.each([
  ['same revision but different totals', {}, { recovery: { n: 0, d: 1 } }],
  ['another question', { ask_id: 's04-ask' }, {}],
  ['another revision', { revision: 'v2' }, {}],
  ['duplicate bytes', { offset: 0 }, {}],
  ['different size', { bytes: payload.length + 10 }, {}],
  ['no progress', { data_base64: '' }, {}],
  ['a bad encoding', { data_base64: '%%%=' }, {}],
] as const)('discards an incomplete study on %s', async (_name, change, totals) => {
  const request = vi.fn()
    .mockResolvedValueOnce(summary('v1', totals))
    .mockResolvedValueOnce(json(page(payload, 'v1', 0, split)))
    .mockResolvedValueOnce(json({ ...page(payload, 'v1', split), ...change }))
  vi.stubGlobal('fetch', request)
  expect(await loadStudy(target, 'manual')).toMatchObject({ kind: 'failed', error: { kind: 'decode' } })
  expect(request).toHaveBeenCalledTimes(3)
})

it('stops before another private call when the operator changes during a page read', async () => {
  const request = vi.fn()
    .mockResolvedValueOnce(summary('v1'))
    .mockImplementationOnce(async () => {
      bumpSessionEpoch()
      return json(page(payload, 'v1', 0, split))
    })
  vi.stubGlobal('fetch', request)
  const key = studyCacheKey(target)
  const visible = resourceCache.observeKeepingLastValue(key)
  await loadStudy(target, 'manual')
  expect(resourceCache.peek(key)).toEqual(observedLoading())
  expect(visible.peek()).toEqual(observedLoading())
  expect(request).toHaveBeenCalledTimes(2)
})

it.each([false, true])('keeps a dispute note while checking if the new revision still offers it (%s)', async keep => {
  const text = { type: 'string', minLength: 1 }
  const schema = { type: 'object', oneOf: [{
    type: 'object', additionalProperties: false, required: ['kind', 'ask_id', 'question_id', 'note'],
    properties: { kind: { type: 'string', const: 'dispute' }, ask_id: text, question_id: text, note: text },
  }] }
  const pkg = { resources: { max_reply_bytes: 65536 }, presentation: {
    description: null, readings: [], study: address, actions: [{
      lane_id: address.questions_lane, label: '채점 이의 제기', fixed: { kind: 'dispute' },
      from_row: { ask_id: ['dispute', 'ask_id'], question_id: ['dispute', 'question_id'] },
    }],
  } }
  const instance: LaneAddonInstanceRow = {
    instance_id: instanceId, incarnation: instanceId, title: '학습', package: pkg, run_id: 'study',
    addon_id: 'operator-quiz', runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
    configuration: { id: target.declarationId, revision: 'current' }, binding: { timezone: 'Asia/Seoul' },
    revision: 'current', observation_seq: 1, rows_count: 1, action_schema: schema,
    row_actions: [{ index: 0, offered: { branch: 0, human: [{ name: 'note', required: true }] } }],
  }
  const totals = original.find(row => row.lane_id === address.measures_lane)
  if (!totals) throw new Error('missing measures')
  const send = vi.fn(async () => null)
  const display = (revision: string) => {
    const brief = [{ ...totals, lane_id: instanceId + '/' + address.measures_lane,
      fields: { ...totals.fields, study_pages: { revision } } }]
    const study = studyInstallation(instance, target.declarationId, brief)
    return html`<${InstallationRowActions} study=${study} instance=${instance} schema=${schema}
      rows=${brief} unavailable=${null} send=${send} />`
  }
  const latest = Buffer.from(JSON.stringify(original.map(row =>
    !keep && row.fields.ask_id === 's04-ask' ? { ...row, fields: { ...row.fields, dispute: undefined } } : row)))
  let finish!: (value: Response) => void
  const changing = new Promise<Response>(resolve => { finish = resolve })
  const request = vi.fn()
    .mockResolvedValueOnce(json(page(archive, 'v1', 0, archive.length, true)))
    .mockReturnValueOnce(changing)
  vi.stubGlobal('fetch', request)
  const view = render(display('v1'))
  expect(request).not.toHaveBeenCalled()
  fireEvent.click(view.getByRole('button', { name: '문항별 작업 불러오기' }))
  const offers = await view.findAllByRole('button', { name: '채점 이의 제기' })
  const first = offers[0]
  if (!first) throw new Error('no offers')
  fireEvent.click(first)
  const dialog = view.getByRole('dialog')
  const note = dialog.querySelector('[name="note"]')
  const submit = dialog.querySelector('.btn-primary')
  if (!(note instanceof HTMLTextAreaElement || note instanceof HTMLInputElement)
    || !(submit instanceof HTMLButtonElement)) throw new Error('no action form')
  fireEvent.input(note, { target: { value: '인용문을 확인해 주세요.' } })
  view.rerender(display('v1'))
  expect(request).toHaveBeenCalledTimes(1)
  view.rerender(display('v2'))
  expect(submit.disabled).toBe(true)
  expect(post(request.mock.calls[1]?.[1])).toEqual({ kind: 'study_page', revision: 'v2', offset: 0 })
  await act(async () => { finish(json(page(latest, 'v2', 0, latest.length, true))) })
  await waitFor(() => expect(submit.disabled).toBe(false))
  expect(note.isConnected && note.value).toBe('인용문을 확인해 주세요.')
  fireEvent.click(submit)
  if (keep) {
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    expect(send).toHaveBeenCalledExactlyOnceWith({
      kind: 'dispute', ask_id: 's04-ask', question_id: 'q1', note: '인용문을 확인해 주세요.',
    })
  } else {
    await view.findByRole('alert')
    expect(send).not.toHaveBeenCalled()
  }
})
