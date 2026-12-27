// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { resolveRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeJob, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { modelsLine } from '../models/models-read'
import { connectStudyJob, studyJobs } from './study-model-orders'
import { StudyModelFields } from './study-models'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeSettings } = await import('../../test-support/model-settings')
  return { server: fakeLineServer(makeSettings()) }
})
vi.mock('../models/models-read', async () => {
  const { createSaveLine } = await import('../models/save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => server.reread() } }
})

const steps = [makeStep('one', 'first', { ownAccounts: ['account-a'], effort: 'low' }),
  makeStep('two', 'second', { thinking: false, request: [{ key: 'provider-only', valueJson: '["permitted"]' }] })]
const jobs = studyJobs('quiz-seoul', { author: { description: '문제를 냅니다.' }, grade: {} })
const author = jobs?.find(item => item.name === 'quiz-seoul/author')
if (!author) throw new Error('the declared author job is missing')
const grade = makeJob('quiz-seoul/grade', [], { enabled: false })
const services = [makeService('one', []), makeService('two', [], { kind: 'API' })]
const source = [
  makeStep('one', 'first', { ownAccounts: ['account-a'], effort: 'low', request: [{ key: 'speed', valueJson: '"fast"' }] }),
  makeStep('two', 'second', { thinking: false, request: [
    { key: 'temperature', valueJson: '0.2' },
    { key: 'provider-only', valueJson: '["permitted"]' },
  ] }),
]
const unconfigured = makeJob(author.name, [], { lacks: 'TABLE' })
const settings = makeSettings({ services, orders: [makeOrder('study', source)], jobs: [grade, unconfigured] })
const waiting = makeSettings({ ...settings, jobs: [unconfigured] })
const responding = { answersNow: { step: 0, account: 'account-a' } }
const connected = makeSettings({ ...waiting, revision: 'r2', jobs: [
  makeJob(author.name, steps, responding), makeJob(grade.name, steps, responding),
] })
const saved = makeSettings({ ...settings, revision: 'r2', jobs: [grade, makeJob(author.name, steps)] })

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  server.begin(settings)
})
afterEach(() => {
  cleanup()
  modelsLine.clear()
  resetAuthStateForTests()
})

function Setup() {
  return html`<${StudyModelFields} settings=${server.held.value} jobs=${jobs} behind=${false} />`
}

it('connects a job listed without a table and leaves the disabled job in the same installation alone', async () => {
  const view = render(html`<${Setup} />`)
  const button = within(view.container).getByRole<HTMLButtonElement>('button', { name: 'quiz-seoul/author 모델 연결' })
  expect(button.disabled).toBe(true)
  expect(view.getByText('미설정 1개 · 꺼짐 1개')).toBeTruthy()
  expect(view.queryByRole('button', { name: /함께 연결/ })).toBeNull()
  expect(view.queryByRole('button', { name: /grade 모델 연결/ })).toBeNull()
  const edit = within(view.container).getByRole<HTMLAnchorElement>('link', { name: /quiz-seoul\/grade/ })
  expect(resolveRoute(edit.hash)).toMatchObject({ workspace: 'models', query: { job: grade.name } })
  fireEvent.change(view.getByRole('combobox'), { target: { value: 'study' } })
  const preview = view.getAllByRole('listitem')
  expect(preview[0]?.textContent).toContain('one / first')
  expect(preview[0]?.textContent).toContain('account-a')
  expect(preview[0]?.textContent).toContain('low')
  expect(preview[1]?.textContent).toContain('thinking 꺼짐')
  expect(preview[1]?.textContent).toContain('two / second')
  expect(preview[1]?.textContent).toContain('provider-only ["permitted"]')
  expect(view.getByText(/speed, temperature/)).toBeTruthy()
  expect(server.sent).toEqual([])
  const land = server.holds()
  fireEvent.click(button)
  await waitFor(() => expect(server.sent).toHaveLength(1))
  fireEvent.click(button)
  await act(async () => land({ kind: 'saved', revision: saved.revision, warnings: [], undo: null }, saved))
  await view.findByRole('link', { name: /quiz-seoul\/author/ })
  expect(server.sent).toEqual([{ revision: settings.revision, changes: [
    { change: 'set_job', job: 'quiz-seoul/author', enabled: true, steps: [
      { service: 'one', model: 'first', effort: 'low', accounts: ['account-a'] },
      { service: 'two', model: 'second', thinking: false, request: { 'provider-only': ['permitted'] } },
    ] },
  ] }])
})

it('never copies a changed order or overwrites an existing job when a save collides', async () => {
  const connect = connectStudyJob(author, settings.revision, 'study')
  server.next(() => {
    server.now = makeSettings({ ...settings, revision: 'new', orders: [makeOrder('study', [makeStep('elsewhere', 'new')])] })
    return { kind: 'moved_on' }
  })
  expect(await modelsLine.save(connect)).toMatchObject({ kind: 'gone' })
  expect(server.sent).toHaveLength(1)
  const existing = makeSettings({ ...saved, revision: settings.revision })
  expect(connect.draw(existing)).toBeNull()
  const followsDefault = makeJob(author.name, [], { followsDefault: true, lacks: 'MODEL' })
  expect(connect.draw({ ...settings, jobs: [followsDefault] })).toBeNull()
  expect(connect.draw({ ...settings, jobs: [makeJob(author.name, [], { enabled: false })] })).toBeNull()
  expect(connect.draw(makeSettings())).toBeNull()
  expect(connect.draw({ ...settings, services: [makeService('one', [])] })).toBeNull()
  expect(studyJobs('quiz-seoul', { 'other/author': {} })).toBeNull()
})

it('fills the listed job in place and keeps the other jobs unchanged', () => {
  const drawn = connectStudyJob(author, settings.revision, 'study').draw(settings)
  expect(drawn?.jobs).toEqual([grade, expect.objectContaining({ name: author.name, steps, lacks: null })])
})

it('confirms a lost receipt for a job absent from the inventory without submitting it again', async () => {
  server.begin({ ...settings, jobs: [grade] })
  server.next(() => {
    server.now = saved
    return { kind: 'failed', message: 'connection lost' }
  })
  const result = await modelsLine.save(connectStudyJob(author, settings.revision, 'study'))
  expect(result.kind).toBe('saved')
  expect(server.sent).toHaveLength(1)
})

it('cannot send a connection while settings are behind or edited on disk', () => {
  const view = render(html`<${StudyModelFields} jobs=${jobs} settings=${settings} behind=${true} />`)
  expect(within(view.container).getByRole<HTMLSelectElement>('combobox').disabled).toBe(true)
  view.rerender(html`<${StudyModelFields} jobs=${jobs} settings=${ { ...settings, changedRevision: 'outside' } } behind=${false} />`)
  expect(within(view.container).getByRole<HTMLSelectElement>('combobox').disabled).toBe(true)
  expect(server.sent).toHaveLength(0)
})

function beginFirstRound() {
  server.begin(waiting)
  const view = render(html`<${Setup} />`)
  const together = view.getByRole('button', { name: '미설정 작업 2개 함께 연결' })
  fireEvent.click(together)
  fireEvent.change(view.getByRole('combobox'), { target: { value: 'study' } })
  expect(server.sent).toEqual([])
  return { view, together }
}

it('sends both missing jobs in one request, including the provider and account limits', async () => {
  const { view, together } = beginFirstRound()
  const group = within(view.getByRole('group', { name: '함께 연결할 작업' }))
  expect(group.getByRole('button', { name: /함께 연결/ })).toBe(together)
  fireEvent.click(view.getByText('작업별로 연결'))
  const land = server.holds()
  fireEvent.click(together)
  await waitFor(() => expect(server.sent).toHaveLength(1))
  fireEvent.click(view.getByRole('button', { name: 'quiz-seoul/grade 모델 연결' }))
  fireEvent.click(together)
  const warning = { ko: '한 작업에 새 설정을 적용하지 못했습니다.', en: 'A job did not pick up the settings.' }
  await act(async () => land({ kind: 'saved', revision: connected.revision, warnings: [warning], undo: null }, connected))
  expect(server.sent).toEqual([{ revision: waiting.revision, changes: [unconfigured.name, grade.name].map(job => ({
    change: 'set_job', job, enabled: true, steps: [
      { service: 'one', model: 'first', effort: 'low', accounts: ['account-a'] },
      { service: 'two', model: 'second', thinking: false, request: { 'provider-only': ['permitted'] } },
    ],
  })) }])
  await view.findByText('응답 가능 2개')
  expect(view.queryByRole('combobox')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '출제·채점 모델' }))
  expect(view.queryByRole('link', { name: /quiz-seoul/ })).toBeNull()
  expect(view.getByText('응답 가능 2개')).toBeTruthy()
  expect(view.getByRole('alert').textContent).toContain(warning.ko)
})

it('lets an operator connect only one of two missing jobs before choosing a different order for the other', async () => {
  const { view } = beginFirstRound()
  fireEvent.click(view.getByText('작업별로 연결'))
  server.saves({ ...connected, jobs: connected.jobs.filter(job => job.name !== grade.name) })
  fireEvent.click(view.getByRole('button', { name: 'quiz-seoul/author 모델 연결' }))
  await view.findByRole('link', { name: /quiz-seoul\/author/ })
  expect(server.sent).toEqual([{ revision: waiting.revision, changes: [
    expect.objectContaining({ change: 'set_job', job: unconfigured.name }),
  ] }])
  expect(view.queryByRole('button', { name: /함께 연결/ })).toBeNull()
  expect(within(view.container).getByRole<HTMLButtonElement>('button', { name: 'quiz-seoul/grade 모델 연결' }).disabled).toBe(true)
})

it('reopens selection after a conflict without configuring the remaining job or turning another job back on', async () => {
  const { view, together } = beginFirstRound()
  server.next(() => {
    server.now = { ...settings, revision: 'changed' }
    return { kind: 'moved_on' }
  })
  fireEvent.click(together)
  await view.findByText(/모델 설정이 바뀌었습니다/)
  expect(view.getByRole('link', { name: /grade · 꺼짐/ })).toBeTruthy()
  expect(view.queryByRole('button', { name: /함께 연결/ })).toBeNull()
  expect(within(view.container).getByRole<HTMLSelectElement>('combobox').value).toBe('')
  expect(server.sent).toHaveLength(1)
})

it.each([true, false])('checks every job after a lost response (both recorded: %s)', async (both) => {
  const { view, together } = beginFirstRound()
  server.next(() => {
    server.now = both ? connected : saved
    server.isAway = true
    return { kind: 'failed', message: 'connection lost' }
  })
  fireEvent.click(together)
  await view.findByText(/저장됐는지 아직 모릅니다/)
  fireEvent.click(together)
  await act(async () => server.comesBack())
  if (both) {
    await view.findByText(/작업 2개에 .*복사했습니다/)
    expect(view.getByRole('alert').textContent).toContain('저장 응답에 담긴 경고는 확인할 수 없습니다')
  } else {
    await view.findByText(/연결을 확인하지 못했습니다/)
    expect(view.queryByText(/복사했습니다/)).toBeNull()
    expect(view.getByRole('link', { name: /grade · 꺼짐/ })).toBeTruthy()
  }
  expect(server.sent).toHaveLength(1)
})

it('keeps configured jobs folded and does not claim they can answer from stale settings', () => {
  const view = render(html`<${StudyModelFields} jobs=${jobs} settings=${connected} behind=${false} />`)
  const toggle = view.getByRole('button', { name: '출제·채점 모델', expanded: false })
  expect(view.getByText('응답 가능 2개')).toBeTruthy()
  view.rerender(html`<${StudyModelFields} jobs=${jobs} settings=${connected} behind=${true} />`)
  expect(view.queryByText(/응답 가능/)).toBeNull()
  fireEvent.click(toggle)
  expect(view.getByRole('alert').textContent).toContain('확인할 수 없습니다')
  expect(view.queryByText(/응답 가능/)).toBeNull()
  expect(server.sent).toHaveLength(0)
})
