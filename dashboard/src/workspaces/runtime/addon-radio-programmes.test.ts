import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonRadioVoices } from './addon-radio-voices'
import type { Programme, ProgrammeChange, Timetable } from './radio-programmes'
import type { LaneAddonInstanceRow } from './types'

const instance: LaneAddonInstanceRow = {
  instance_id: 'radio-lab', incarnation: 'radio-lab', addon_id: 'studio-fm', title: 'Radio',
  revision: 'installed', run_id: 'station', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false,
  action_schema: null, observation_seq: 1, rows_count: 0,
  package: { id: 'studio-fm', ui_category: 'voice_media', exported_tools: ['radio_speak', 'radio_status'] },
}
const empty: Programme = {
  start_hour: 0, end_hour: 2, format: 'hosted', title: '밤', concept: '', aim: '', topic: '', audience: '', sound: '',
  lens: '', direction: '', credit: '', host: '', panelists: [],
}
const timetable: Timetable = {
  revision: 'a'.repeat(64),
  limits: { title: 120, concept: 12, aim: 240, topic: 240, audience: 160, sound: 120, lens: 160, direction: 400, credit: 40 },
  people: [
    { name: 'ann', credit: '앤', host: false, panel: true }, { name: 'ben', credit: '벤', host: false, panel: true },
    { name: 'dj', credit: '디제이', host: true, panel: false },
  ],
  channels: [{
    id: 'main', name: '메인', default_host: 'dj',
    programmes: [empty, { ...empty, start_hour: 8, end_hour: 10, title: '아침 대담', concept: '풍자 대담', panelists: ['ann'] },
      { ...empty, start_hour: 14, end_hour: 16, title: '낭독', format: 'reading' }],
  }],
}

type Call = { action: string; revision?: string; start_hour?: number; values?: ProgrammeChange[] }
function stub(handle: (args: Call) => unknown) {
  const calls: Call[] = []
  vi.stubGlobal('fetch', vi.fn(async (_url: string, init: RequestInit) => {
    const request = JSON.parse(String(init.body))
    expect(request.arguments.tool).toBe('radio_settings')
    calls.push(request.arguments.arguments)
    return Response.json(handle(request.arguments.arguments))
  }))
  return calls
}

/** The station after the change that was asked for. */
function after(args: Call): Timetable {
  const change = (programme: Programme): Programme => args.values!.reduce((now, value) =>
    ({ ...now, [value.key]: 'names' in value ? value.names : value.text }), programme)
  return { ...timetable, revision: 'c'.repeat(64), channels: timetable.channels.map(channel => ({
    ...channel, programmes: channel.programmes.map(item => item.start_hour === args.start_hour ? change(item) : item),
  })) }
}

async function open() {
  const screen = render(html`<${AddonRadioVoices} instance=${instance} epoch=${currentSessionEpoch()} />`)
  fireEvent.click(screen.getByRole('button', { name: /^편성/ }))
  await screen.findByRole('region', { name: '메인' })
  return screen
}

beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('sends only what changed in one programme, with the revision it read', async () => {
  const calls = stub(args => ({ status: 'confirmed', result: args.action === 'programmes' ? timetable : after(args) }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  expect(screen.getByRole('button', { name: '프로그램 저장' })).toHaveProperty('disabled', true)
  fireEvent.change(screen.getByLabelText('소개'), { target: { value: '따져\n보는 대담' } })
  const panel = within(screen.getByRole('group', { name: '패널' }))
  fireEvent.click(panel.getByLabelText('앤'))
  fireEvent.click(panel.getByLabelText('벤'))
  fireEvent.click(screen.getByRole('button', { name: '프로그램 저장' }))
  await screen.findByText(/저장했습니다/)
  expect(calls).toEqual([{ action: 'programmes' }, {
    action: 'save_programme', revision: timetable.revision, channel: 'main', start_hour: 8,
    values: [{ key: 'concept', text: '따져 보는 대담' }, { key: 'panelists', names: ['ben'] }],
  }])
  expect(screen.getByLabelText('소개')).toHaveProperty('value', '따져 보는 대담')
  expect(screen.getByRole('button', { name: '프로그램 저장' })).toHaveProperty('disabled', true)
})

it('keeps what was typed for a programme while another is saved', async () => {
  stub(args => ({ status: 'confirmed', result: args.action === 'programmes' ? timetable : after(args) }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  fireEvent.change(screen.getByLabelText('목표'), { target: { value: '출처까지 짚는다' } })
  fireEvent.click(screen.getByRole('button', { name: /00–02/ }))
  fireEvent.change(screen.getByLabelText('제목'), { target: { value: '새 밤' } })
  fireEvent.click(screen.getByRole('button', { name: '프로그램 저장' }))
  await screen.findByText(/저장했습니다/)
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  expect(screen.getByLabelText('목표')).toHaveProperty('value', '출처까지 짚는다')
})

it('holds a text that the station would refuse', async () => {
  const calls = stub(() => ({ status: 'confirmed', result: timetable }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  for (const [label, value] of [['소개', '가'.repeat(13)], ['제목', ' ']]) {
    fireEvent.change(screen.getByLabelText(label!), { target: { value } })
    expect(screen.getByRole('alert').textContent).toContain(label)
    expect(screen.getByRole('button', { name: '프로그램 저장' })).toHaveProperty('disabled', true)
    fireEvent.click(screen.getByRole('button', { name: '변경 취소' }))
  }
  expect(calls).toEqual([{ action: 'programmes' }])
})

it('offers no presenter or panel for a reading', async () => {
  stub(() => ({ status: 'confirmed', result: timetable }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /낭독/ }))
  expect(screen.getByLabelText('제목')).toHaveProperty('value', '낭독')
  expect(screen.queryByLabelText('진행자')).toBeNull()
  expect(screen.queryByRole('group', { name: '패널' })).toBeNull()
})

it('shows why a save was refused and keeps the draft', async () => {
  stub(args => args.action === 'programmes' ? { status: 'confirmed', result: timetable }
    : { status: 'failed_before_effect', result: { code: 'refused', message: 'Station settings changed.' } })
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  fireEvent.change(screen.getByLabelText('제목'), { target: { value: '새 아침' } })
  fireEvent.click(screen.getByRole('button', { name: '프로그램 저장' }))
  expect((await screen.findByRole('alert')).textContent).toBe('Station settings changed.')
  expect(screen.getByLabelText('제목')).toHaveProperty('value', '새 아침')
})
