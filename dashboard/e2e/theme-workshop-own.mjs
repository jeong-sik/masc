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
const row = (name, fields) => ({ kind: 'value', id: name, lane_id: instance.instance_id + '/' + name, observed_at: now, fields })

export async function checkOwnPages({ page, capture, size, origin }) {
  const studio = workshopRack()
  const rows = [
    { ...options, id: 'options', observed_at: now },
    { ...run, id: run.subject_id, observed_at: now, fields: { ...run.fields, workshop: { ...progress, kind: 'waiting' } } },
    row('index', { pages: published.length, planned: 0, library: { schema: 'masc.lane.library.v1', origin: 'https://wiki.example',
      items: published.map(({ key, title }) => ({ key, title, en: null, kind: 'page' })) } }),
    row('shelf', { shelf: { schema: 'masc.lane.workshop.shelf.v1', space: '@studio', items } }),
  ]
  const rack = installations({ ...studio, worker: { ...studio.worker, rows_count: rows.length }, rows })
  await page.route(url => url.origin === origin && isLaneAddonsRelayUrl(url.href),
    route => route.fulfill({ json: laneAddonsRelayData(rack) }))
  const writes = []
  page.on('request', request => {
    if (request.method() === 'POST' && new URL(request.url()).pathname === '/api/v1/lane-addons/actions') writes.push(request.url())
  })
  await page.goto(origin + '/dashboard/#' + entityPath(ROUTE.lanesAddons, instance.instance_id))
  const panel = page.getByTestId('addon-workshop')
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
  await capture(page, size + '-workshop-own-work')
  assert.deepEqual(writes, [], 'Looking through the pages must not submit a request')
}
