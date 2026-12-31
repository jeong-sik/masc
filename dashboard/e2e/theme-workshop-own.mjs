// One synthetic installation with many pages of its own. Nothing is sent from here.
import assert from 'node:assert/strict'
import { entityPath, ROUTE } from '../src/routes/paths.ts'
import { laneAddonsRelayData, isLaneAddonsRelayUrl } from '../src/test-support/lane-addons-graphql.ts'
import { instance, options, progress, run } from '../src/workspaces/runtime/addon-workshop.test-fixture.ts'
import { installations } from './theme-route-fixtures.mjs'
import { workshopRack } from './theme-workshop.mjs'

const day = 86400
const now = Date.now() / 1000
const written = ['청어 저장법', '절임과 발효', '모카포트', '사바사나', '칠분도미', '재즈 쿼텟', '불씨', '미디(MIDI)',
  '기압골이 지나갈 때 바람이 방향을 바꾸는 까닭을 지도 위에서 따라가 보기', '슈톨렌', '대상포진', '눈 속의 비문']
const published = written.map((title, i) => ({ key: '@studio/page-' + i, title, published: true,
  revised: new Date((now - (i + 1) * 9 * day) * 1000).toISOString().slice(0, 10) }))
const work = (id, title, state, days, headline) => ({ key: '@studio/' + id, run: id, title, published: false, work: state,
  worked_at: now - days * day, headline })
const items = [
  { ...published[0], title: 'Herring preservation', asked: published[0].title },
  ...published.slice(1),
  work('mirror-ball', '미러볼', 'making', 0, '그림과 설명 검수하기'),
  work(run.subject_id, run.fields.topic, 'waiting', 1, '완성본을 보고 다음 단계를 골라 주세요'),
  work('balsamic', '발사믹', 'paused', 40, '원안을 보관하고 다른 기획을 요청했어요'),
  work('patchwork', '조각보 솔기 빛', 'stopped', 12, '추가 검수에서 수정할 곳을 찾았어요.'),
]
// No delivery and two rounds: the record then has both of its own lists.
const recorded = { ...progress, kind: 'waiting', delivery: undefined, rounds: [
  { kind: 'gate', ok: false, steps: 40, failed_steps: 2 }, { kind: 'review', ok: true, steps: 12, failed_steps: 0 }] }
const origins = { origin: 'https://wiki.example', reader: 'masc.lane.workshop.reference.v1' }
const row = (name, fields) => ({ kind: 'value', id: name, lane_id: instance.instance_id + '/' + name, observed_at: now, fields })

export async function checkOwnPages({ page, capture, size, origin }) {
  const studio = workshopRack()
  const rows = [
    { ...options, id: 'options', observed_at: now },
    { ...run, id: run.subject_id, observed_at: now, fields: { ...run.fields, workshop: recorded } },
    row('index', { pages: published.length, planned: 0, library: { schema: 'masc.lane.library.v1', ...origins,
      items: items.filter(item => item.published).map(({ key, title }) => ({ key, title, en: null, kind: 'page' })) } }),
    row('shelf', { shelf: { schema: 'masc.lane.workshop.shelf.v1', space: '@studio', items } }),
  ]
  const rack = installations({ ...studio, worker: { ...studio.worker, rows_count: rows.length }, rows })
  await page.route(url => url.origin === origin && isLaneAddonsRelayUrl(url.href),
    route => route.fulfill({ json: laneAddonsRelayData(rack) }))
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', route => {
    const { tool, arguments: { key } } = route.request().postDataJSON().arguments
    assert.equal(tool, 'workshop_reference_v1')
    return route.fulfill({ json: { status: 'confirmed', result: { schema: origins.reader, origin: origins.origin, key,
      title: items.find(item => item.key === key).title, text: '소금을 뿌리면 생선에서 물이 빠져나옵니다.', revised: '2026-12-22' } } })
  })
  const writes = []
  page.on('request', request => {
    if (request.method() === 'POST' && new URL(request.url()).pathname === '/api/v1/lane-addons/actions') writes.push(request.url())
  })
  await page.goto(origin + '/dashboard/#' + entityPath(ROUTE.lanesAddons, instance.instance_id))
  const panel = page.getByTestId('addon-workshop')
  const looks = zone => zone.locator('.lw-steps li, .lw-rounds li').evaluateAll(nodes => nodes.map(node => {
    const style = getComputedStyle(node)
    return [style.display, style.padding, style.borderTopWidth, style.gridTemplateColumns.split(' ').length]
  }))
  await panel.getByRole('button', { name: /진행 상황/ }).click()
  await panel.locator('.lw-recent .lw-progress').waitFor()
  const inProgress = await looks(panel.locator('.lw-recent .lw-progress'))
  assert(inProgress.length > recorded.rounds.length)
  await panel.getByRole('button', { name: '내 페이지' }).click()
  const own = panel.getByRole('region', { name: '내 페이지' })
  const list = own.locator('.lw-shelf')
  await list.getByRole('link').first().waitFor()
  await own.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
  const fits = () => panel.evaluate(el => el.scrollWidth <= el.clientWidth + 1)
  assert(await fits(), 'The list is wider than its pane')
  await capture(page, size + '-workshop-own-pages')
  await own.getByRole('button', { name: /^내 답을 기다림/ }).click()
  const [only] = await list.getByRole('listitem').all()
  assert.equal(await list.getByRole('listitem').count(), 1)
  await only.getByText('작업 기록').click()
  await only.locator('.lw-progress').waitFor()
  assert(await fits(), 'The work under its page is wider than the pane')
  assert.deepEqual(await looks(only.locator('.lw-progress')), inProgress, 'The list of pages must not restyle the lists of a record')
  await only.getByText('검사와 검수 이력').click()
  await capture(page, size + '-workshop-own-work')

  await own.getByRole('button', { name: /^전체/ }).click()
  await own.getByRole('button', { name: items[0].title + ' 본문 읽기' }).click()
  await own.getByRole('region', { name: '공개 문서 본문' }).waitFor()
  assert(!await list.isVisible())
  assert(await fits(), 'The text of a page is wider than the pane')
  await capture(page, size + '-workshop-own-reading')
  await own.getByRole('button', { name: '본문 닫기' }).click()
  await list.locator('.lw-progress').waitFor()
  assert.deepEqual(writes, [], 'Looking through the pages must not submit a request')
}
