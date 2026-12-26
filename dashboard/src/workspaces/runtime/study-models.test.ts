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
  expect(view.queryByRole('button', { name: /grade 모델 연결/ })).toBeNull()
  const edit = within(view.container).getByRole<HTMLAnchorElement>('link', { name: /quiz-seoul\/grade/ })
  expect(resolveRoute(edit.hash)).toMatchObject({ workspace: 'models', query: { job: grade.name } })
  fireEvent.change(view.getByRole('combobox'), { target: { value: 'study' } })
  const preview = view.getAllByRole('listitem')
  expect(preview[0]?.textContent).toContain('one / first')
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
