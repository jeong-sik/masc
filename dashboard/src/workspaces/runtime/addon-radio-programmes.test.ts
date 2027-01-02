import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonRadioVoices } from './addon-radio-voices'
import type { Programme, ProgrammeEdit, Timetable } from './radio-programmes'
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
    { name: 'ann', credit: '앤', host: false, panel: true, newsroom: false },
    { name: 'ben', credit: '벤', host: false, panel: true, newsroom: false },
    { name: 'dj', credit: '디제이', host: true, panel: false, newsroom: false },
  ],
  channels: [{
    id: 'main', name: '메인', enabled: true, default_host: 'dj',
    programmes: [empty, { ...empty, start_hour: 2, end_hour: 8, title: '첫차' },
      { ...empty, start_hour: 8, end_hour: 10, title: '아침 대담', concept: '풍자 대담', panelists: ['ann'] },
      { ...empty, start_hour: 10, end_hour: 24, title: '낭독', format: 'reading' }],
  }],
}

type Call = { action: string; revision?: string; programmes?: ProgrammeEdit[]; name?: string; roles?: string[]; credit?: string }
type KeeperGroups = { __typename: 'KeeperGroupsSnapshot'; groups: []; configuredKeeperNames: string[] }
  | { __typename: 'KeeperGroupsUnavailable'; detail: string }
const keepers: KeeperGroups = {
  __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: ['zoe', 'dj', 'cho'],
}
function stub(save: (args: Call) => unknown = () => ({ status: 'confirmed', result: timetable }),
              read: () => Timetable = () => timetable, groups: () => KeeperGroups = () => keepers) {
  const calls: Call[] = []
  vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
    if (String(url).includes('/graphql')) return Response.json({ data: { keeperGroups: groups() } })
    const request = JSON.parse(String(init.body))
    expect(request.arguments.tool).toBe('radio_settings')
    const args: Call = request.arguments.arguments
    calls.push(args)
    return Response.json(args.action === 'programmes' ? { status: 'confirmed', result: read() } : save(args))
  }))
  return calls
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

const rows = (screen: Awaited<ReturnType<typeof open>>) => within(screen.getByRole('region', { name: '메인' }))
  .getAllByRole('listitem').map(item => item.querySelector('.rprog-hours')?.textContent)
const save = (screen: Awaited<ReturnType<typeof open>>) => screen.queryByRole('button', { name: /개 저장$/ })

it('sends only what changed, with the revision it read', async () => {
  const calls = stub()
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  expect(save(screen)).toBeNull()
  fireEvent.change(screen.getByLabelText('소개'), { target: { value: '따져\n보는 대담' } })
  const panel = within(screen.getByRole('group', { name: '패널' }))
  fireEvent.click(panel.getByLabelText('앤'))
  fireEvent.click(panel.getByLabelText('벤'))
  fireEvent.click(save(screen)!)
  await screen.findByText(/저장했습니다/)
  expect(calls).toEqual([{ action: 'programmes' }, { action: 'save_programmes', revision: timetable.revision, programmes: [
    { channel: 'main', start_hour: 8, values: [{ key: 'concept', text: '따져 보는 대담' }, { key: 'panelists', names: ['ben'] }] },
  ] }])
  expect(save(screen)).toBeNull()
})

it('moves two programmes past each other in one save', async () => {
  const calls = stub()
  const screen = await open()
  const hours = (start: number, end: number) => {
    fireEvent.change(screen.getByLabelText('시작'), { target: { value: `${start}` } })
    fireEvent.change(screen.getByLabelText('끝'), { target: { value: `${end}` } })
  }
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  hours(2, 4)
  expect(screen.getByRole('alert').textContent).toContain('첫차')
  expect(save(screen)).toHaveProperty('disabled', true)
  fireEvent.click(screen.getByRole('button', { name: /첫차/ }))
  hours(4, 10)
  expect(screen.queryByRole('alert')).toBeNull()
  expect(rows(screen)).toEqual(['00–02', '02–04', '04–10', '10–24'])
  fireEvent.click(save(screen)!)
  await screen.findByText(/저장했습니다/)
  expect(calls[1]!.programmes).toEqual([
    { channel: 'main', start_hour: 8, values: [{ key: 'start_hour', hour: 2 }, { key: 'end_hour', hour: 4 }] },
    { channel: 'main', start_hour: 2, values: [{ key: 'start_hour', hour: 4 }, { key: 'end_hour', hour: 10 }] },
  ])
})

it('puts a new programme in the hours that another left', async () => {
  const calls = stub()
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /첫차/ }))
  fireEvent.click(screen.getByRole('button', { name: '편성에서 빼기' }))
  fireEvent.click(screen.getByRole('button', { name: /^02–08.*프로그램 넣기/ }))
  expect(screen.getByRole('alert')).toBeTruthy()
  fireEvent.change(screen.getByLabelText('제목'), { target: { value: '새벽' } })
  fireEvent.change(screen.getByLabelText('진행자'), { target: { value: 'dj' } })
  fireEvent.change(screen.getByLabelText('끝'), { target: { value: '5' } })
  expect(rows(screen)).toEqual(['00–02', '02–08', '02–05', '05–08', '08–10', '10–24'])
  fireEvent.click(save(screen)!)
  await screen.findByText(/저장했습니다/)
  expect(calls[1]!.programmes).toEqual([
    { channel: 'main', start_hour: 2, remove: true },
    { channel: 'main', values: [{ key: 'start_hour', hour: 2 }, { key: 'end_hour', hour: 5 },
      { key: 'title', text: '새벽' }, { key: 'host', text: 'dj' }] },
  ])
})

it('holds a text that the station would refuse', async () => {
  const calls = stub()
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  for (const [label, value] of [['소개', '가'.repeat(13)], ['제목', ' ']]) {
    fireEvent.change(screen.getByLabelText(label!), { target: { value } })
    expect(screen.getByRole('alert').textContent).toContain(label)
    expect(save(screen)).toHaveProperty('disabled', true)
    fireEvent.click(screen.getByRole('button', { name: '이 프로그램 되돌리기' }))
  }
  expect(save(screen)).toBeNull()
  expect(calls).toEqual([{ action: 'programmes' }])
})

it('offers no presenter or panel for a reading', async () => {
  stub()
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /낭독/ }))
  expect(screen.getByLabelText('제목')).toHaveProperty('value', '낭독')
  expect(screen.queryByLabelText('진행자')).toBeNull()
  expect(screen.queryByRole('group', { name: '패널' })).toBeNull()
})

it('keeps the drafts when a save is refused and the file is read again', async () => {
  stub(() => ({ status: 'failed_before_effect', result: { code: 'refused', message: 'Station settings changed.' } }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  fireEvent.change(screen.getByLabelText('제목'), { target: { value: '새 아침' } })
  fireEvent.click(save(screen)!)
  expect((await screen.findByRole('alert')).textContent).toBe('Station settings changed.')
  fireEvent.click(screen.getByRole('button', { name: '다시 불러오기' }))
  await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull())
  expect(screen.getByLabelText('제목')).toHaveProperty('value', '새 아침')
})

it.each(['delete', 'change'])('does not transfer or revive a %s draft when the programme changes', async kind => {
  let live = timetable
  const calls = stub(() => ({ status: 'failed_before_effect', result: { code: 'refused', message: 'Changed' } }),
    () => live)
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  if (kind === 'delete') fireEvent.click(screen.getByRole('button', { name: '편성에서 빼기' }))
  else fireEvent.change(screen.getByLabelText('제목'), { target: { value: '내 초안' } })
  fireEvent.click(save(screen)!)
  await screen.findByRole('alert')
  const channel = timetable.channels[0]!
  live = { ...timetable, revision: 'b'.repeat(64), channels: [{ ...channel,
    programmes: channel.programmes.map(item => item.start_hour === 8 ? { ...item, title: '특집' } : item) }] }
  fireEvent.click(screen.getByRole('button', { name: '다시 불러오기' }))
  await screen.findByRole('button', { name: /특집/ })
  expect(screen.getByRole('status').textContent).toContain('초안 1건')
  expect(save(screen)).toBeNull()
  live = timetable
  fireEvent.click(screen.getByRole('button', { name: '다시 불러오기' }))
  await screen.findByRole('button', { name: /아침 대담/ })
  expect(save(screen)).toBeNull()
  expect(calls.filter(call => call.action === 'save_programmes')).toHaveLength(1)
})

it('shows the default host when the last scheduled programme is removed', async () => {
  stub(undefined, () => ({ ...timetable, channels: [{ ...timetable.channels[0]!, programmes: [empty] }] }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /밤/ }))
  fireEvent.click(screen.getByRole('button', { name: '편성에서 빼기' }))
  expect(screen.getByRole('button', { name: /00–24.*기본 진행자 디제이/ })).toBeTruthy()
})

it('puts a Keeper that the station does not know on its lists and keeps the unsaved programme', async () => {
  const cho = { name: 'cho', credit: '초', host: true, panel: true, newsroom: false }
  const calls = stub(() => ({ status: 'confirmed', result: {
    ...timetable, revision: 'b'.repeat(64), people: [...timetable.people, cho] } }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: /아침 대담/ }))
  fireEvent.change(screen.getByLabelText('제목'), { target: { value: '새 아침' } })
  fireEvent.click(screen.getByRole('button', { name: '사람 추가' }))
  const form = within(screen.getByRole('group', { name: '사람 추가' }))
  await form.findByRole('option', { name: 'cho' })
  expect(form.getByRole('option', { name: /^dj .*진행자/ })).toBeTruthy()
  const put = () => form.getByRole('button', { name: '명단에 넣기' })
  fireEvent.change(form.getByLabelText('Keeper'), { target: { value: 'cho' } })
  expect(put()).toHaveProperty('disabled', true)
  fireEvent.click(form.getByLabelText('패널'))
  fireEvent.click(form.getByLabelText('진행자'))
  fireEvent.change(form.getByLabelText('방송에 보일 이름'), { target: { value: ' 초 ' } })
  fireEvent.click(put())
  await screen.findByText(/cho: 명단에 넣었습니다/)
  expect(calls[1]).toEqual({ action: 'add_person', revision: timetable.revision, name: 'cho', roles: ['panel', 'host'],
    credit: '초' })
  expect(screen.queryByRole('group', { name: '사람 추가' })).toBeNull()
  fireEvent.click(within(screen.getByRole('group', { name: '패널' })).getByLabelText('초'))
  fireEvent.click(save(screen)!)
  await screen.findByText(/저장했습니다/)
  expect(calls[2]).toEqual({ action: 'save_programmes', revision: 'b'.repeat(64), programmes: [
    { channel: 'main', start_hour: 8, values: [{ key: 'title', text: '새 아침' }, { key: 'panelists', names: ['ann', 'cho'] }] },
  ] })
})

it('reads the Keepers again after a failure and keeps the form when the station refuses', async () => {
  let groups: KeeperGroups = { __typename: 'KeeperGroupsUnavailable', detail: '설정 폴더를 읽지 못함' }
  stub(() => ({ status: 'failed_before_effect', result: { code: 'refused', message: 'Station settings changed.' } }),
    undefined, () => groups)
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: '사람 추가' }))
  expect((await screen.findByRole('alert')).textContent).toContain('설정 폴더를 읽지 못함')
  groups = keepers
  fireEvent.click(screen.getByRole('button', { name: '목록 다시 불러오기' }))
  await screen.findByRole('option', { name: 'zoe' })
  fireEvent.change(screen.getByLabelText('Keeper'), { target: { value: 'zoe' } })
  fireEvent.click(screen.getByLabelText('보도팀'))
  fireEvent.click(screen.getByRole('button', { name: '명단에 넣기' }))
  expect((await screen.findByRole('alert')).textContent).toBe('Station settings changed.')
  expect(screen.getByLabelText('Keeper')).toHaveProperty('value', 'zoe')
  expect(screen.getByLabelText('보도팀')).toHaveProperty('checked', true)
})

it('promises no new connection to somebody who only gets another name', async () => {
  stub(() => ({ status: 'confirmed', result: { ...timetable, revision: 'b'.repeat(64) } }))
  const screen = await open()
  fireEvent.click(screen.getByRole('button', { name: '사람 추가' }))
  const form = within(screen.getByRole('group', { name: '사람 추가' }))
  await form.findByRole('option', { name: /^dj/ })
  fireEvent.change(form.getByLabelText('Keeper'), { target: { value: 'dj' } })
  fireEvent.change(form.getByLabelText('방송에 보일 이름'), { target: { value: '새 디제이' } })
  fireEvent.click(form.getByLabelText('진행자'))
  fireEvent.click(form.getByRole('button', { name: '명단에 넣기' }))
  expect((await screen.findByRole('status')).textContent).not.toContain('다음 masc 설치')
})
