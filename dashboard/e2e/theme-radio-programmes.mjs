// One synthetic Radio installation. Its operator tool is answered here, and no station is asked.
import assert from 'node:assert/strict'
import { entityPath, ROUTE } from '../src/routes/paths.ts'
import { laneAddonsRelayData, isLaneAddonsRelayUrl } from '../src/test-support/lane-addons-graphql.ts'
import { installations } from './theme-route-fixtures.mjs'
import { workshopRack } from './theme-workshop.mjs'

const empty = { format: 'hosted', title: '', concept: '', aim: '', topic: '', audience: '', sound: '', lens: '',
  direction: '', credit: '', host: '', panelists: [] }
const programmes = [
  { ...empty, start_hour: 0, end_hour: 6, title: '밤의 낭독', format: 'reading' },
  { ...empty, start_hour: 6, end_hour: 8, title: '첫차', concept: '출근길에 듣는 짧은 소식', sound: '잔잔한 피아노' },
  { ...empty, start_hour: 8, end_hour: 10, title: '아침 대담', concept: '오늘 기사를 셋이 이야기하는 대담',
    aim: '기사의 출처를 밝히고 서로 다른 생각을 듣는다', host: 'host-b', panelists: ['panel-a'] },
  { ...empty, start_hour: 10, end_hour: 24, title: '장르가 바뀌는 순간을 여러 나라의 음반으로 따라가 보는 긴 오후' },
]
const first = {
  revision: 'a'.repeat(64),
  limits: { title: 120, concept: 160, aim: 240, topic: 240, audience: 160, sound: 120, lens: 160, direction: 400, credit: 40 },
  people: [['host-a', '진행자 하나', true], ['host-b', '진행자 둘', true], ['panel-a', '패널 하나', false],
    ['panel-b', '패널 둘', false], ['panel-c', '패널 셋', false],
  ].map(([name, credit, host]) => ({ name, credit, host, panel: !host, newsroom: false })),
  channels: [{ id: 'main', name: '메인', enabled: true, default_host: 'host-a', programmes },
    { id: 'second', name: '둘째 채널', enabled: false, default_host: '', programmes: [] }],
}

export async function checkRadioProgrammes({ page, capture, size, origin }) {
  const studio = workshopRack()
  const worker = { ...studio.worker, title: '라디오', addon_id: 'studio-fm', action_schema: null, rows_count: 0,
    package: { ...studio.worker.package, id: 'studio-fm', ui_category: 'voice_media',
      exported_tools: ['radio_speak', 'radio_status'] } }
  const rack = installations({ ...studio, worker, rows: [] })
  await page.route(url => url.origin === origin && isLaneAddonsRelayUrl(url.href),
    route => route.fulfill({ json: laneAddonsRelayData(rack) }))
  const saves = [], added = []
  let shown = first
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', route => {
    const { tool, arguments: asked } = route.request().postDataJSON().arguments
    assert.equal(tool, 'radio_settings')
    if (asked.action === 'save_programmes') saves.push(asked)
    else if (asked.action === 'add_person') {
      added.push(asked)
      shown = { ...first, revision: 'b'.repeat(64), people: [...first.people,
        { name: asked.name, credit: asked.credit, host: false, panel: true, newsroom: true }] }
    } else assert.equal(asked.action, 'programmes')
    return route.fulfill({ json: { status: 'confirmed', result: shown } })
  })
  await page.goto(origin + '/dashboard/#' + entityPath(ROUTE.lanesAddons, worker.instance_id))
  const panel = page.locator('.radio-voices')
  const fits = () => panel.evaluate(el => el.scrollWidth <= el.clientWidth + 1)
  await panel.getByRole('button', { name: /^편성/ }).click()
  const timetable = panel.getByRole('region', { name: '메인' })
  await timetable.waitFor()
  await timetable.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  assert(await fits(), 'The timetable is wider than its pane')
  await capture(page, size + '-radio-timetable')

  await panel.getByRole('button', { name: '사람 추가' }).click()
  const person = panel.getByRole('group', { name: '사람 추가' })
  const keeper = person.getByRole('combobox', { name: 'Keeper' })
  await keeper.getByRole('option').nth(1).waitFor({ state: 'attached' })
  await keeper.selectOption({ index: 1 })
  const name = await keeper.inputValue()
  await person.getByLabel('방송에 보일 이름').fill('새 목소리')
  await person.getByLabel('패널').check()
  await person.getByLabel('보도팀').check()
  await person.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await fits(), 'The form for a new person is wider than its pane')
  await capture(page, size + '-radio-person')
  await person.getByRole('button', { name: '명단에 넣기' }).click()
  await panel.getByText(/명단에 넣었습니다/).waitFor()
  assert.deepEqual(added, [{ action: 'add_person', revision: first.revision, name, roles: ['panel', 'newsroom'],
    credit: '새 목소리' }])

  await timetable.getByRole('button', { name: /아침 대담/ }).click()
  const concept = panel.getByRole('textbox', { name: '소개', exact: true })
  await concept.fill('기사 하나를 끝까지 따져 보는 대담')
  await panel.getByRole('combobox', { name: '끝', exact: true }).selectOption('9')
  await panel.getByRole('group', { name: '패널' }).getByLabel('패널 둘').check()
  await panel.getByRole('combobox', { name: '시작', exact: true }).evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await fits(), 'The editor of a programme is wider than its pane')
  const save = panel.getByRole('button', { name: /개 저장$/ })
  // The button follows the reader down a long timetable.
  const reached = await save.evaluate(el => {
    const box = el.getBoundingClientRect()
    return el.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
  })
  assert(reached, 'The save button is out of reach while a programme is edited')
  await capture(page, size + '-radio-programme')
  await panel.getByRole('group', { name: '패널' }).scrollIntoViewIfNeeded()
  await capture(page, size + '-radio-programme-people')

  await timetable.getByRole('button', { name: /첫차/ }).click()
  await panel.getByRole('button', { name: '편성에서 빼기' }).click()
  await timetable.getByRole('button', { name: /^09–10.*프로그램 넣기/ }).click()
  await panel.getByRole('textbox', { name: '제목', exact: true }).fill('짧은 소식')
  await timetable.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  assert(await fits(), 'The drafts are wider than their pane')
  await capture(page, size + '-radio-timetable-drafts')
  await save.click()
  await panel.getByText(/저장했습니다/).waitFor()
  assert.deepEqual(saves, [{ action: 'save_programmes', revision: shown.revision, programmes: [
    { channel: 'main', start_hour: 6, remove: true },
    { channel: 'main', start_hour: 8, values: [{ key: 'end_hour', hour: 9 },
      { key: 'concept', text: '기사 하나를 끝까지 따져 보는 대담' }, { key: 'panelists', names: ['panel-a', 'panel-b'] }] },
    { channel: 'main', values: [{ key: 'start_hour', hour: 9 }, { key: 'end_hour', hour: 10 },
      { key: 'title', text: '짧은 소식' }] },
  ] }])
}
