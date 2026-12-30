// One synthetic installation. Operator decisions are recorded only in this
// browser context, and no production action or external request is admitted.
import assert from 'node:assert/strict'
import { entityPath, ROUTE } from '../src/routes/paths.ts'
import { laneAddonsRelayData, isLaneAddonsRelayUrl } from '../src/test-support/lane-addons-graphql.ts'
import { briefSchema } from '../src/workspaces/runtime/addon-workshop-contract.ts'
import { instance, delivery, progress, options, revision, run } from '../src/workspaces/runtime/addon-workshop.test-fixture.ts'
import { installations } from './theme-route-fixtures.mjs'
import { workshopRack } from './theme-workshop.mjs'

const question = '새는 어떻게 바람을 타고 방향을 바꿀까요?'
const plans = {
  original_move: '화살표를 눌러 비행 과정을 순서대로 넘겨요.',
  recommended: { label: '비행 경로 그리기', move: '지도에 원하는 경로를 그려요.', approach: '새가 경로를 벗어나는 곳에서 옆바람을 발견해요.' },
  alternative: { label: '날개로 조종하기', move: '왼쪽 날개 하나만 접어 봐요.', approach: '같은 바람에서도 몸이 도는 까닭을 알아내요.' },
  choice: null, reason: '비행 경로를 그리면 바람이 밀어낸 거리가 눈에 보여요.',
}
const request = (ask_id, context, id, prompt, choices) => ({
  declaration_id: instance.instance_id, addon_id: instance.addon_id, answer_instance_id: instance.instance_id,
  ask_id, title: '그림 작업실', context, keeper: null, asked_at: Date.now() / 1000, resolution: { state: 'open' },
  questions: [{ question_id: id, header: '다음 단계', prompt, mode: 'single',
    free_text: { allowed: true, hint: '의견만 남기고 질문을 닫아요. 제작이나 공개는 시작하지 않아요.' },
    choices: choices.map(([choice_id, label, description]) => ({ choice_id, label, description })),
  }],
})
const note = '그림은 좋아요. 모든 이야기가 똑같이 흘러가서 새로운 방향이 궁금해요.'

export async function checkWorkshopChoices({ page, capture, size, origin }) {
  const studio = workshopRack()
  const row = (id, topic, fields, publication = null) => ({
    ...run, id, subject_id: id, fields: { topic, run: id, dry: false, publication, workshop: fields },
  })
  const pending = { ...progress, kind: 'waiting', written_reply: 'save_and_pause', can_compare: true,
    delivery: { ...delivery, upload: 'pending' } }
  const rows = [
    { ...options, id: 'options', observed_at: 55 },
    row('review', '깃털에 빗방울이 맺히는 까닭은?', { ...pending, ask_id: 'release' }),
    row('source', question, { ...progress, written_reply: 'save_and_pause', opinion_saved: true, comparison_run: 'plans',
      preview: { schema: 'masc.lane.workshop.preview.v1', revision: 'd'.repeat(64), view_count: 2 } }, 'not_submitted'),
    row('plans', question, { ...pending, plan_id: 'pick', step: 'intake', plans,
      journal: undefined, can_compare: undefined, controls: { ...progress.controls, operations: ['stop'] },
      original: { run: 'source', title: '바람을 타는 새', attempt: 1 },
      brief: { schema: briefSchema, revision, mode: 'propose' },
      delivery: { ...pending.delivery, page: false, gate: 'pending', review: 'pending' },
    }),
  ]
  const waiting = ['release', 'pick'].map(request_id => ({ request_id, reason: { reason: 'awaiting_operator' } }))
  const rack = installations({ ...studio, worker: { ...studio.worker, rows_count: rows.length,
    host_requests: { waiting_complete: true, waiting } }, rows })
  const asks = [
    request('release', '깃털에 빗방울이 맺히는 까닭은?', 'visibility', '이 페이지를 어떻게 할까요?', [
      ['public', '공개', '완성본과 검수 기록을 보냅니다.'],
      ['private', '비공개', '보관한 판은 나중에 다시 볼 수 있어요.'],
      ['compare', '다른 방향 보기', '원안을 보관하고 기획 두 개를 요청해요. 기획 비용이 듭니다.'],
    ]),
    request('pick', question + '\n\n원안 · ' + plans.original_move + '\n\n고른 안만 새로 만들고 공개 여부는 다시 물어요.',
      'approach', '처음에 무엇을 해 볼까요?', ['recommended', 'alternative'].map(id => [
        id, plans[id].label, plans[id].move + ' ' + plans[id].approach,
      ])),
  ]
  // A newer worker has the question while the old observation is still visible.
  asks[0].answer_instance_id = 'replacement'
  const posted = []
  await page.route(url => url.origin === origin && isLaneAddonsRelayUrl(url.href),
    route => route.fulfill({ json: laneAddonsRelayData(rack) }))
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/asks',
    route => route.fulfill({ json: { asks } }))
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/ask-answer', route => {
    const body = route.request().postDataJSON()
    posted.push(body)
    const i = asks.findIndex(a => a.ask_id === body.ask_id)
    if (i < 0) return route.fulfill({ status: 409, json: {} })
    asks.splice(i, 1)
    return route.fulfill({ json: { recorded: true, declaration_id: body.declaration_id, ask_id: body.ask_id, answer_count: 1 } })
  })
  const privateReads = []
  const opinion = '이번에는 방향을 손으로 바꾸면 좋겠어요.'
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', route => {
    const { tool, arguments: args } = route.request().postDataJSON().arguments
    privateReads.push([tool, args])
    if (tool === 'workshop_journal_v1') return route.fulfill({ json: { status: 'confirmed', result: {
      schema: progress.journal.schema, run: 'source', sequence: progress.journal.sequence,
      attempts: [{ attempt: 1, opinion, sessions: [], rounds: [] }],
    } } })
    return route.fulfill({ json: { status: 'failed_before_effect', result: { code: 'stale_preview' } } })
  })
  const actions = []
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/actions', route => {
    actions.push(route.request().method())
    return route.fulfill({ status: 400, json: {} })
  })
  await page.goto(origin + '/dashboard/#' + entityPath(ROUTE.lanesAddons, instance.instance_id))
  const visibility = page.locator('.lw-answer[data-reply="directions"]')
  const byName = (zone, name) => zone.getByRole('button', { name, exact: true })
  const changed = page.getByTestId('lane-addon-ask').filter({ hasText: '질문을 받을 워커가 바뀌었습니다' })
  await changed.waitFor()
  assert(await changed.getByRole('textbox').isDisabled())
  assert.equal(await visibility.count(), 0)
  const queue = page.getByRole('region', { name: 'Add-on 요청', exact: true })
  const jump = id => byName(queue, '질문으로 이동 · ' + id)
  await queue.locator('summary').click()
  await jump('pick').waitFor()
  assert.equal(await jump('release').count(), 0, 'A replacement cannot receive focus through the old queue')
  asks[0].answer_instance_id = instance.instance_id
  await byName(changed, '다시 확인').click()
  const choose = page.locator('.lw-answer[data-reply="choose"]')
  const focus = async (id, card) => {
    const button = jump(id)
    assert.equal(await button.getAttribute('aria-controls'), await card.getAttribute('id'))
    if (size === 'phone') await button.click()
    else await button.press('Enter')
    assert(await card.evaluate(el => document.activeElement === el))
    assert.deepEqual(actions, [])
    assert.deepEqual(privateReads, [])
    assert.deepEqual(posted, [])
  }
  await jump('release').waitFor()
  await jump('release').evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-workshop-waiting')
  await focus('pick', choose)
  await focus('release', visibility)
  await capture(page, size + '-workshop-question')
  await byName(visibility, '다른 방향 보기').click()
  await byName(visibility, '기획 비용에 동의하고 두 안 받기').waitFor()
  assert.deepEqual(posted, [])
  await byName(visibility, '비공개').click()
  await byName(visibility, '추가 전송 없이 보관').waitFor()
  await byName(visibility, '공개').click()
  await byName(visibility, '공개 요청 보내기').waitFor()
  assert.deepEqual(posted, [])
  await visibility.getByRole('textbox').fill(note)
  await focus('pick', choose)
  await focus('release', visibility)
  assert.equal(await visibility.getByRole('textbox').inputValue(), note)
  assert.equal(await byName(visibility, '공개').getAttribute('aria-pressed'), 'false')
  assert.equal(await byName(visibility, '다른 방향 보기').getAttribute('aria-pressed'), 'false')
  const save = byName(visibility, '의견만 저장하고 닫기')
  await save.scrollIntoViewIfNeeded()
  const fits = zone => zone.evaluate(el => el.scrollWidth <= el.clientWidth + 1)
  assert(await fits(visibility))
  await capture(page, size + '-workshop-opinion')
  await save.click()
  await visibility.waitFor({ state: 'detached' })
  assert.deepEqual(posted.map(b => [b.ask_id, b.answers]), [['release', [{ question_id: 'visibility', response: { kind: 'wrote', text: note } }]]])
  assert.equal(await jump('release').count(), 0)
  await jump('pick').waitFor()
  const baseline = byName(choose, '원안 미리보기')
  await baseline.waitFor()
  assert.deepEqual(privateReads, [])
  const saved = choose.getByText('원안에 남긴 의견', { exact: true })
  await saved.click()
  await choose.getByText(opinion, { exact: true }).waitFor()
  await saved.click()
  await choose.getByText(opinion, { exact: true }).waitFor({ state: 'detached' })
  await baseline.click()
  const original = page.getByRole('dialog', { name: '페이지 미리보기' })
  await original.getByText(/미리볼 페이지가 바뀌었습니다/).waitFor()
  await byName(original, '닫기').click()
  assert.deepEqual(privateReads, [
    ['workshop_journal_v1', { operation: 'inspect', run: 'source', expected_seq: progress.journal.sequence }],
    ['workshop_preview_v1', { operation: 'read', run: 'source', expected_revision: 'd'.repeat(64), view: 0 }],
  ])
  assert.equal(posted.length, 1)
  await byName(choose, plans.alternative.label).click()
  const start = byName(choose, '제작 비용과 기록 전송에 동의하고 시작')
  await start.waitFor()
  assert(await fits(choose))
  assert.equal(posted.length, 1)
  await start.evaluate(el => el.scrollIntoView({ block: 'end', behavior: 'instant' }))
  await capture(page, size + '-workshop-directions')
  await start.click()
  await choose.waitFor({ state: 'detached' })
  assert.deepEqual(posted[1].answers, [{ question_id: 'approach', response: { kind: 'chose', choice_ids: ['alternative'] } }])
  assert.deepEqual(actions, [])
  assert.equal(posted.length, 2)
  console.info('workshop decisions', size, 'replacement blocked, waiting links focused both cards and kept draft without posting, compare, private, public, written opinion only, saved feedback, stale original refused, explicit plan selected, no direct action')
}
