// Stay in the gallery context. Only its sample account can see the sample
// model settings, and no worker receives the request to run a quiz.
import assert from 'node:assert/strict'
import { isUuid } from '../src/lib/uuid.ts'
import { storedLane } from '../src/test-support/lane-schedule.ts'
import { ROUTE, entityPath } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { laneAddonDeclarationRelayData, laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { gqlScheduleRequestFromRest, gqlScheduledAutomationPageData } from '../src/test-support/gate-graphql.ts'
import { makeAccount, makeJob, makeOrder, makeService, makeSettings, makeStep } from '../src/test-support/model-settings.ts'
import { checkButton, waitForColours } from './theme-inspection.mjs'
import { checkClosedInstallation } from './installation-settings.mjs'

const modelSave = '/api/v1/runtime/models'
const scheduleSave = '/api/v1/tools/masc_schedule_lane_act_create'
const manual = '/api/v1/lane-addons/actions'
const impact = '/api/v1/lane-addons/impact'

function studyRack(id, { instance_id, ...study }, askId) {
  const binding = { sources: [], timezone: 'Asia/Seoul', language: 'ko', records: [
    { kind: 'wiki', source_id: 'Wiki' }, { kind: 'artifacts', source_id: 'Artifact', visibilities: ['shared'] },
    { kind: 'tasks', source_id: 'work' }, { kind: 'world_memory', source_id: 'recent' },
    { kind: 'repository', source_id: 'docs', repository_id: 'manuals', paths: ['guides/'] },
  ] }
  const worker = {
    instance_id, incarnation: 'gallery', configuration: { id, revision: 'first' },
    addon_id: 'operator-quiz', run_id: 'practice', title: '아침 퀴즈', revision: 'first',
    runtime_presence: 'live', stopping: false, observation_seq: 1, rows_count: 0,
    host_requests: { waiting_complete: true, waiting: askId ? [{ request_id: askId, reason: { reason: 'awaiting_operator' } }] : [] },
    action_schema: null, phase: { kind: 'attached' }, visibility: { kind: 'operator' }, binding,
    package: {
      id: 'operator-quiz',
      binding_schema: { properties: { repository_file_versions: { type: 'string', enum: ['all', 'last_read'] } } },
      ui_category: 'memory_judgment', outputs: {}, exported_tools: [], contributions: ['derive', 'act'],
      refresh_policy: 'source_changes', model_access: 'host_sampling',
      exact_outputs: { author: { description: '운영자에게 낼 문제를 만듭니다.' }, grade: { description: '운영자의 답을 채점합니다.' } },
      presentation: { description: 'Wiki와 Artifact에서 달라진 내용을 풀고 출처를 확인합니다.', study, readings: [] },
    },
  }
  const row = {
    id, instance_id, source_path: 'preview/' + id + '.toml', source_revision: 'source', desired_revision: 'first',
    applied_revision: 'first', enabled: true, run_id: worker.run_id, title: worker.title, ui_category: worker.package.ui_category,
    application: { kind: 'applied', instance_id }, package: worker.package, binding, visibility: worker.visibility,
  }
  return { row, data: laneAddonsRelayData({
    configuration: { directory: 'preview', complete: true, issues: [], declarations: [row] },
    instances: [worker], rows: [], coverage: [{ source_id: instance_id, incarnation: worker.incarnation, complete: true }],
  }) }
}

function sample(installation, address) {
  const { row, data } = studyRack(installation, address)
  let snapshot = data
  const jobs = ['author', 'grade'].map(key => installation + '/' + key)
  const order = makeOrder('study', [makeStep('example', 'morning')])
  const requests = []
  const schedules = []
  const declaration = '/api/v1/lane-addons/declaration'
  const names = [modelSave, scheduleSave, manual, impact, '/graphql', declaration, declaration + '/edit']
  const models = makeSettings({
    services: [makeService('example', [makeAccount('a', 0)])], defaultOrder: order.name,
    orders: [order], jobs: jobs.map(job => makeJob(job, [], { lacks: 'TABLE' })),
  })
  let settings = models
  const handle = async route => {
    const request = route.request()
    const url = new URL(request.url())
    const reply = json => route.fulfill({ json })
    if (url.pathname === '/graphql') {
      const read = parseGraphqlRequest(request.url(), { body: request.postData() })
      if (read?.op === 'LaneAddonsRelayQuery') return reply(snapshot)
      if (read?.op === 'LaneAddonDeclarationRelayQuery' && read.vars.sourcePath === row.source_path) {
        return reply(laneAddonDeclarationRelayData({
          file_name: installation + '.toml', source_path: row.source_path, installation_id: installation,
          source_text: 'id = "' + installation + '"\npackage = "operator-quiz"\n', source_revision: row.source_revision,
          validation: { valid: true, messages: [] }, enabled: true, run_id: row.run_id, binding: row.binding, webhook_ports: [],
        }))
      }
      if (read?.op === 'modelsScreenQuery') return reply({ data: { modelSettings: settings } })
      if (read?.op === 'ScheduledAutomationPageQuery' && read.vars.payloadTarget === 'lane:' + installation) {
        return reply({ data: gqlScheduledAutomationPageData(schedules, {
          activeOnlySelector: read.vars.activeOnly, payloadTargetSelector: read.vars.payloadTarget,
        }) })
      }
    }
    if (url.pathname === impact && url.searchParams.get('installation_id') === installation) {
      return reply({ installation_id: installation, source_revision: row.source_revision,
        desired_revision: row.desired_revision, complete: true, items: [] })
    }
    if (request.method() !== 'POST' || ![modelSave, scheduleSave, manual, declaration, declaration + '/edit'].includes(url.pathname)) {
      return route.fallback()
    }
    const body = request.postDataJSON()
    requests.push({ path: url.pathname, body })
    if (url.pathname === modelSave) {
      settings = { ...models, revision: 'r2', jobs: body.changes.map(change =>
        makeJob(change.job, order.steps, { answersNow: order.answersNow })) }
      return reply({ revision: settings.revision, undo: null, warnings: [], keys_left: [] })
    }
    if (url.pathname === scheduleSave) {
      const now = Date.now()
      const due = new Date(now)
      due.setUTCHours(24, 0, 0, 0)
      const data = storedLane(body, 'practice-request', 'example', now, due.getTime(),
        { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: 'Asia/Seoul' })
      schedules.push(gqlScheduleRequestFromRest(data))
      return route.fulfill({ status: 201, json: { ok: true, data } })
    }
    return route.fulfill({ status: 400, json: { error: 'Unexpected manual round' } })
  }
  return { names, handle, jobs, requests, revision: models.revision,
    waitForAnswer(askId) { snapshot = studyRack(installation, address, askId).data } }
}

async function inspectFields(fields, size) {
  await waitForColours(fields)
  const bounds = await fields.evaluate(section => {
    const pane = section.closest('.md-detail')
    if (!pane) throw new Error('Missing installation pane')
    const frame = pane.getBoundingClientRect()
    const clipped = []
    for (const node of section.querySelectorAll('button, input, select, summary')) {
      const rect = node.getBoundingClientRect()
      if (rect.width && (rect.left < Math.max(0, frame.left) || rect.right > Math.min(innerWidth, frame.right))) {
        clipped.push(node.getAttribute('aria-label') ?? node.innerText)
      }
    }
    return { width: innerWidth, pane: frame.width, overflow: section.scrollWidth - section.clientWidth, clipped }
  })
  console.info('quiz setup', size, JSON.stringify(bounds))
  assert.deepEqual(bounds.clipped, [])
  assert(bounds.overflow <= 0, JSON.stringify(bounds))
}

const center = locator => locator.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))

// The Keeper header and the quiz settings share the same Relay read. Give
// them one set of model orders from the first visit through the save.
export async function withStudyAccount({ page, size, installation, address, capture, notify, invite }, answerAndReview) {
  const { names, handle, jobs, requests, revision, waitForAnswer } = sample(installation, address)
  const origin = new URL(page.url()).origin
  const local = url => url.origin === origin && names.includes(url.pathname)
  await page.route(local, handle)
  try {
    await answerAndReview()
    assert.deepEqual(requests, [], 'Reading and answering must not change settings or start a quiz')
    const banner = page.locator('.study-bar')
    await banner.getByRole('button', { name: '닫기' }).click()
    await banner.waitFor({ state: 'detached' })
    notify({ dataset: 'lane_addon_declarations' })
    await page.evaluate(path => { location.hash = path }, entityPath(ROUTE.lanesAddons, installation))
    const round = page.getByRole('region', { name: 'World 학습' })
    const schedule = page.getByTestId('addon-schedules-card')
    const connect = round.getByRole('button', { name: '미설정 작업 2개 함께 연결' })
    await connect.waitFor()
    await round.getByText('새 회차의 저장소 파일 · 모든 버전', { exact: true }).waitFor()
    const { checkOpened } = await checkClosedInstallation(page)
    assert(await connect.isDisabled())
    await round.getByRole('combobox', { name: '복사할 모델 순서' }).selectOption('study')
    await round.getByText('example / morning', { exact: true }).waitFor()
    await checkButton(connect)
    await inspectFields(round, size)
    await center(round.getByRole('group', { name: size === 'phone' ? '함께 연결할 작업' : '연결할 모델 선택' }))
    assert(await connect.evaluate(button => {
      const { left, top, width, height } = button.getBoundingClientRect()
      return button.contains(document.elementFromPoint(left + width / 2, top + height / 2))
    }), 'The combined save is reachable in the visible setup')
    await capture(page, size + '-quiz-setup')
    assert.deepEqual(requests, [])
    await connect.click()
    await round.getByText('응답 가능 2개', { exact: true }).waitFor()
    const expected = { path: modelSave, body: { expected_revision: revision,
      changes: jobs.map(job => ({ change: 'set_job', job, enabled: true, steps: [{ service: 'example', model: 'morning' }] })),
    } }
    assert.deepEqual(requests, [expected])
    await round.getByRole('button', { name: '출제·채점 모델', expanded: true }).click()
    await round.getByRole('button', { name: '직접 설명하기' }).click()
    await round.getByLabel('문제 수').fill('4')
    await round.getByLabel('처음 읽을 기간 (시간)').fill('48')
    await schedule.getByTestId('addon-schedules-empty').waitFor()
    const start = schedule.getByRole('group', { name: '새 예약', exact: true }).getByRole('button', { name: '출제 예약하기' })
    await center(start)
    await capture(page, size + '-quiz-round')
    await start.click()
    const form = schedule.getByTestId('addon-schedule-form')
    await form.getByRole('button', { name: '매일', exact: true }).click()
    await round.getByRole('button', { name: '오답 다시 풀기' }).click()
    await checkButton(form.getByRole('button', { name: '직접 설명하기', pressed: true }))
    assert.equal(await form.getByLabel('문제 수').inputValue(), '4')
    assert.equal(await form.getByLabel('처음 읽을 기간 (시간)').inputValue(), '48')
    await inspectFields(form, size)
    await center(form.locator('.wk-when'))
    await capture(page, size + '-quiz-timetable')
    assert.deepEqual(requests, [expected])
    await form.getByRole('button', { name: '예약 등록' }).click()
    const saved = schedule.getByRole('group', { name: '저장된 예약' }).getByTestId('addon-schedule-row')
    const scheduleId = await saved.getAttribute('data-schedule-id')
    assert(isUuid(scheduleId))
    await saved.getByRole('button', { name: scheduleId + ' 수정' }).waitFor()
    assert.deepEqual(requests, [expected, { path: scheduleSave, body: {
      schedule_id: scheduleId, installation_id: installation, action: { kind: 'compose', mode: 'explain', questions: 4, initial_window_hours: 48 },
      recurrence_kind: 'daily', recurrence_timezone: 'Asia/Seoul', recurrence_hour: 9, recurrence_minute: 0, recurrence_second: 0,
    } }])
    await inspectFields(saved, size)
    await center(saved)
    await capture(page, size + '-quiz-saved')
    await saved.getByRole('button', { name: scheduleId + ' 수정' }).click()
    await form.getByRole('button', { name: '직접 설명하기', pressed: true }).waitFor()
    await form.getByRole('button', { name: '매일', pressed: true, exact: true }).waitFor()
    assert.equal(await form.getByLabel('문제 수').inputValue(), '4')
    assert.equal(await form.getByLabel('처음 읽을 기간 (시간)').inputValue(), '48')
    await form.getByRole('button', { name: '닫기', exact: true }).click()
    await round.getByRole('button', { name: '오답 다시 풀기', pressed: true }).waitFor()
    await page.getByRole('button', { name: '연결과 설정 ↓' }).click()
    await checkOpened()
    const files = page.getByRole('region', { name: '노트 정리 설정' })
    const versions = files.getByRole('combobox', { name: '노트에 담을 저장소 파일' })
    const saveVersions = files.getByRole('button', { name: '파일 버전 저장' })
    assert.equal(await versions.inputValue(), 'all')
    assert(await saveVersions.isDisabled())
    await versions.selectOption('last_read')
    assert(await saveVersions.isEnabled())
    const unsaved = files.getByText('저장 전', { exact: true })
    await unsaved.waitFor()
    await inspectFields(files, size)
    await center(files)
    await capture(page, size + '-study-file-versions')
    await versions.selectOption('all')
    assert(await saveVersions.isDisabled())
    assert.equal(await unsaved.count(), 0)
    assert.equal(requests.length, 2, 'Trying a version must not submit a setting or a new quiz')
    const grants = page.getByTestId('addon-records')
    const context = grants.getByRole('group', { name: '기억과 작업으로 출제' })
    await context.getByRole('button', { name: 'Goal 선택' }).click()
    const kind = grants.getByRole('combobox', { name: '기록 권한 종류' })
    assert.equal(await kind.inputValue(), 'goals')
    assert(await kind.evaluate(el => document.activeElement === el))
    assert.equal(await grants.locator('[data-source-id=work]').getAttribute('data-standing'), 'applied')
    assert.equal(await grants.locator('[data-source-id=recent]').getAttribute('data-standing'), 'applied')
    await inspectFields(grants, size)
    await center(context)
    await capture(page, size + '-study-grants')
    assert.equal(await saved.count(), 1)
    // A new round arrives while the operator is reading the installation.
    const questions = url => url.origin === origin && url.pathname === '/api/v1/lane-addons/asks'
    const answers = url => url.origin === origin && url.pathname === '/api/v1/lane-addons/ask-answer'
    const posted = []
    await page.route(questions, route => route.fulfill({ json: { asks: [invite] } }))
    await page.route(answers, route => {
      posted.push(route.request().method())
      return route.fulfill({ status: 409, json: {} })
    })
    try {
      waitForAnswer(invite.ask_id)
      notify({ dataset: 'lane_addons', instance_id: address.instance_id })
      notify({ dataset: 'dashboard_observation', topic: 'installation_asks' })
      const queue = page.getByRole('region', { name: 'Add-on 요청', exact: true })
      await queue.locator('summary').click()
      await queue.getByRole('button', { name: '질문으로 이동 · ' + invite.ask_id }).click()
      const invitation = page.getByTestId('lane-addon-asks-panel').locator('.study-invite')
      const title = invitation.getByRole('heading')
      assert(await title.evaluate(el => {
        const rect = el.getBoundingClientRect()
        const x = rect.left + rect.width / 2
        return document.activeElement === el && [rect.top + 1, rect.bottom - 1].every(y =>
          el.contains(document.elementFromPoint(x, y)))
      }), 'Keep the focused heading clear of the schedule notification')
      assert(await invitation.getByRole('button').evaluate(el => {
        const rect = el.getBoundingClientRect()
        return el.contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2))
      }), 'The operator can reach the start button without scrolling again')
      assert.equal(await page.locator('.study-overlay[data-state="open"]').count(), 0)
      await capture(page, size + '-study-invite-focus')
      assert.deepEqual(posted, [])
    } finally {
      await page.unroute(answers)
      await page.unroute(questions)
    }
    assert.equal(requests.length, 2, 'Opening installation details must not submit a change')
    console.info(size, 'quiz setup', { models: jobs.length, saves: requests.length, scheduled: await saved.count(), inviteFocused: true })
  } finally {
    await page.unroute(local, handle)
  }
}
