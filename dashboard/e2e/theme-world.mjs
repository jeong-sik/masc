// The browser follows real dashboard reads. Only the scene and the narrator's
// answer live here. No workspace or model account participates in the gallery.
import assert from 'node:assert/strict'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import diff from '../src/__generated__/WorldMemoryDiffReadsQuery.graphql.ts'
import reader from '../src/__generated__/WorldReaderQuery.graphql.ts'
import { entityPath, ROUTE } from '../src/routes/paths.ts'
import { worldMemoryEventHref } from '../src/routes/world-memory-link.ts'
import { gqlCandleLedgerReady } from '../src/test-support/candle-graphql.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { makeKeepersTurnsGqlEnvelope } from '../src/test-support/keepers-graphql.ts'
import { addedEdge, claimChange, fakeWorldLog } from '../src/test-support/world-log-graphql.ts'
import { exampleObserverLimits, worldMemoryGraphqlBody } from '../src/test-support/world-memory-graphql.ts'
import { checkLongRead, checkReadingTools, checkScaledRead } from './theme-world-read-position.mjs'

// Aim once. Neither a pending network request nor its answer should move
// the active control away from the pointer or replace the focused node.
// Press the control with the keyboard: WebKit on macOS takes the focus off a
// button that is clicked.
async function aim(control) {
  await control.evaluate(el => {
    el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' })
    el.focus({ preventScroll: true })
  })
  const node = await control.elementHandle()
  const target = await node.evaluate(el => {
    const { x, y, width, height } = el.getBoundingClientRect()
    return { x: x + width / 2, y: y + height / 2, top: y }
  })
  return async when => {
    const result = await node.evaluate((el, { x, y, top }) => ({
      focused: document.activeElement === el,
      hit: el.contains(document.elementFromPoint(x, y)),
      movement: el.getBoundingClientRect().top - top,
    }), target)
    console.info(when, result)
    assert(result.focused && result.hit, when + ': the reader lost the active target')
    assert(Math.abs(result.movement) <= 1, when + ': the active control moved vertically')
  }
}

// WebKit keeps a reader's place by following one element in the pane. If
// the outline of that element keeps moving, so does the whole page.
async function checkStill(control) {
  const places = await control.evaluate(async el => {
    const seen = new Set(), start = performance.now()
    while (performance.now() - start < 1500) {
      seen.add(el.getBoundingClientRect().top)
      await new Promise(requestAnimationFrame)
    }
    return [...seen]
  })
  assert.equal(places.length, 1, 'The page moved while nobody scrolled it: ' + places.join(', '))
}

export async function checkWorld({ page, origin, size, capture, choose, notify, streamPost, pauseObserver }) {
  const nextRead = operation => page.waitForRequest(req => new URL(req.url()).pathname === '/graphql'
    && parseGraphqlRequest(req.url(), { body: req.postData() })?.op === operation)
  async function notifyAndRead(change, operation) {
    const sent = nextRead(operation)
    notify(change)
    await sent
  }
  const instant = Date.now()
  const ago = mins => new Date(instant - mins * 60_000).toISOString()
  const pierEdition = { claimId: 'pier', revision: 2, category: 'fact' }
  const log = fakeWorldLog([
    claimChange({ at: ago(66), claimId: 'pier', seq: 46, revision: 1, kind: 'ADDED',
      claim: '서쪽 부두를 수리하고 있다.', actor: 'mist', summary: '수리 시작', currentRef: pierEdition }),
    claimChange({ at: ago(10), claimId: 'pier', seq: 47, revision: 2, actor: 'tide',
      previousClaim: '서쪽 부두를 수리하고 있다.', claim: '서쪽 부두가 다시 열렸다.', summary: '개방 확인', currentRef: pierEdition }),
  ], ago(0))
  const claims = [
    { claimId: 'pier', claim: '서쪽 부두가 다시 열렸다.', revision: 2, updatedSeq: 47 },
    { claimId: 'west-tide', claim: '썰물 때도 서쪽 부두를 쓴다.', revision: 4, updatedSeq: 44, supportingKeepers: ['mist'] },
    { claimId: 'west-tide-limit', claim: '썰물 때 서쪽 부두를 비운다.', revision: 1, updatedSeq: 43, supportingKeepers: ['moon'] },
  ]
  let usingTool = false
  let nextShift = false
  let heldTurns
  let heldLog
  let heldMap
  let mapOffline = false
  let heldDecision
  let rejectDecision = false
  let marksAvailable = true
  const decisions = new Map()
  const writes = []
  const reviewAt = seq => decisions.get(seq) ?? {
    seq, version: seq.toString(16).padStart(64, '0'), generation: 0, changeId: null, decision: 'UNREVIEWED',
  }
  const task = {
    id: 'dGFzazoxNw==', taskId: 'task-17', title: '항구 등불 점검', contract: null, description: '',
    priority: 2, createdAt: ago(80), lastTransitionAt: ago(4), goalId: 'goal-3',
    lifecycle: { __typename: 'TaskInProgress', assigneeName: 'dawn' },
    unansweredRejection: null, flawRejections: [], handoff: null,
  }
  const nextTask = { ...task, id: 'dGFzazoxOA==', taskId: 'task-18', title: '수문 개방 시각 확인' }
  let taskRows = [task, { ...nextTask, title: '' }]
  let curatorReads = 0
  let mapReads = 0
  let lastMapWriters
  const proposalReads = []
  const proposalText = '인도선이 있는 소형 선박만 썰물에 부두를 썼다.'
  let sourceReadable = true
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const request = parseGraphqlRequest(req.url(), { body: req.postData() })
    const data = fields => route.fulfill({ json: { data: fields } })
    switch (request?.op) {
      case 'WorldReviewSaveMutation': {
        const { seq, decision, expectedChangeId, version } = request.vars
        const before = reviewAt(seq)
        assert.equal(req.method(), 'POST')
        assert.equal(expectedChangeId, before.changeId)
        assert.equal(version, before.version)
        writes.push(request.vars)
        if (heldDecision) await heldDecision.promise
        if (rejectDecision) return data({ saveWorldMemoryReview: { outcome: 'STALE', review: null } })
        const review = { seq, version, decision, generation: before.generation + 1, changeId: writes.length.toString(16).padStart(64, 'a') }
        decisions.set(seq, review)
        return data({ saveWorldMemoryReview: { outcome: 'SAVED', review } })
      }
      case 'MemoryTabWorldMemoryQuery':
        mapReads++
        lastMapWriters = request.vars.includeWriters
        if (heldMap) await heldMap.promise
        if (mapOffline) return route.fulfill({ status: 503, json: { message: 'Temporarily unavailable' } })
        return route.fulfill({ json: worldMemoryGraphqlBody({
          claims,
          myReviews: marksAvailable ? claims.map(row => reviewAt(row.updatedSeq)) : null,
          edges: [{ fromFactId: 'west-tide-limit', toFactId: 'west-tide', kind: 'CONTRADICTS', createdSeq: 45 }],
          log: { __typename: 'WorldMemoryLogAvailable', lastCommittedSeq: log.observedRev },
        }) })
      case 'WorldMemoryDiffReadsQuery':
      case 'WorldReaderQuery': {
        if (heldLog) await heldLog.promise
        log.myReviews = marksAvailable ? log.changes.filter(row => request.vars.seq == null || request.vars.seq === row.seq)
          .map(row => reviewAt(row.seq)) : null
        const body = JSON.stringify({ operationName: request.op, query: (request.op === 'WorldReaderQuery' ? reader : diff).params.text, variables: request.vars })
        return route.fulfill({ json: await log.answer(req.url(), { body }).json() })
      }
      case 'WorldProposalQuery':
        proposalReads.push(request.vars)
        return data({ workspaceMemoryLedger: { status: 'AVAILABLE', worldProposal: {
          factId: 'west-tide', revision: 4, commonClaim: null,
          proposers: [{ keeperId: 'mist', complete: false, members: sourceReadable ? [
            { disposition: { kind: 'CLAIM' }, sourceState: 'PRESENT', currentClaim: proposalText },
          ] : [] }],
        } } })
      case 'CuratorConflictsQuery':
        curatorReads++
        return data({ workspaceMemoryLedger: { status: 'AVAILABLE', conflicts: [
          { id: 'inlet-hours', text: '북쪽 수문의 개방 시각에 관한 기록이 엇갈립니다.', members: [
            { sourceState: 'PRESENT', currentClaim: '북쪽 수문은 해가 뜨면 연다.' },
            { sourceState: 'PRESENT', currentClaim: '북쪽 수문은 정오에 연다.' },
          ] },
          { id: 'lamp-check', text: '등불 점검 일정을 확인해야 합니다.', members: [
            { sourceState: 'UNAVAILABLE', currentClaim: null },
          ] },
        ] } })
      case 'KeeperTurnsRelayQuery':
        if (heldTurns) await heldTurns.promise
        return route.fulfill({ json: makeKeepersTurnsGqlEnvelope({
          observer_instance_id: observerHeaders['x-masc-sse-instance-id'],
          keepers: ['dawn', 'moon', 'mist', 'tide', 'rain', 'noon'].map((keeper, index) => ({
            keeper_name: keeper, status: 'ok', turn: {
              lane: 'chat_operation', owner_key: keeper, turn_ref: 'sample-' + keeper + (nextShift && keeper === 'dawn' ? '-next' : ''),
              started_at_unix: instant / 1000 - 200,
              preview: { activity: usingTool && keeper === 'dawn' ? 'tool' : ['streaming', 'waiting', 'tool'][index % 3],
                revision: usingTool && keeper === 'dawn' ? 2 : 1,
                updated_at_unix: instant / 1000 - index * 20,
                work_context: { task_id: index === 0 ? task.taskId : null, start_reasons: [] } },
            },
          })),
        }) })
      case 'TaskSourcesPlanningQuery':
        return data({ planning: { __typename: 'PlanningSnapshot', goals: [
          { id: 'g3', goalId: task.goalId, title: '야간 운항 재개', phase: { kind: 'EXECUTING', resumePhase: null } },
        ] } })
      case 'TaskSourcesExecutionQuery':
        return data({ tasks: { __typename: 'TasksSnapshot', currentTasks: taskRows,
          backlog: { todo: 0, claimed: 0, inProgress: taskRows.length, awaitingVerification: 0, done: 4, cancelled: 0 } } })
      case 'TaskInspectionQuery':
        assert.equal(request.vars.taskId, nextTask.taskId)
        return data({ taskInspection: { __typename: 'TaskInspectionBacklog', taskId: nextTask.taskId, task: nextTask } })
      case 'PulseCandleLedgerQuery':
        return data(gqlCandleLedgerReady({ totalEvents: 42, supply: {
          issuedMilli: '134000', burnedMilli: '26000', circulatingMilli: '108000', activeKeepers: 6,
        } }))
      default: return route.fallback()
    }
  })
  const questions = []
  let firstObservation
  const observer = '/api/v1/dashboard/world-observer'
  await page.route(url => url.origin === origin && url.pathname === observer, route => {
    const asked = route.request().postDataJSON()
    questions.push(asked)
    const groups = new Map([
      ['west-tide', 'in_conflict'], ['west-tide-limit', 'one_claim'], ['pier', 'unresolved'],
    ])
    const classifications = selected => selected.flatMap(n => {
      const source = asked.evidence[n - 1]
      if (source.kind !== 'memory' || !source.fact_id) return []
      return [{ n, revision: source.revision, curator_sources: groups.get(source.fact_id) }]
    })
    const editions = selected => selected.flatMap(n => {
      const source = asked.evidence[n - 1]
      if (source.kind !== 'memory' || !source.seq) return []
      const record = log.changes.find(change => change.seq === source.seq)
      if (record?.__typename !== 'WorldMemoryDiffClaimChange') return []
      return [{ n, revision: record.revision, current_revision: record.currentRef?.revision ?? null }]
    })
    if (asked.focus === null) {
      if (asked.evidence.every(row => row.kind === 'memory' && row.fact_id)) {
        const sources = ['west-tide', 'west-tide-limit'].map(id => asked.evidence.findIndex(row => row.fact_id === id) + 1)
        if (asked.memory_matches !== undefined) return route.fulfill({ json: {
          text: '고른 기록은 썰물에도 부두를 쓴다고 합니다. 직접 연결된 기록은 이때 부두를 비우라고 합니다.',
          selected: sources, sources, reviewed_memory: [],
          memory_classifications: classifications(sources),
          runtime_id: 'gallery-fixture', selector_runtime_ids: ['gallery-picker'],
          reviewer_runtime_id: 'gallery-reader',
        } })
        const pier = asked.evidence.findIndex(row => row.fact_id === 'pier') + 1
        return route.fulfill({ json: {
          text: '기억 전체에서 썰물 때의 이용 규정 두 건을 찾았습니다. 서로 다른 내용을 담고 있습니다.',
          selected: [...sources, pier], sources, reviewed_memory: [pier],
          memory_classifications: classifications([...sources, pier]),
          runtime_id: 'gallery-fixture', selector_runtime_ids: ['gallery-picker'],
          reviewer_runtime_id: 'gallery-reader',
        } })
      }
      const pier = asked.evidence.findIndex(row => row.seq === 47) + 1
      return route.fulfill({ json: {
        text: 'tide가 서쪽 부두의 재개방을 알렸습니다.', selected: [pier], sources: [pier],
        memory_editions: editions([pier]),
        runtime_id: 'gallery-fixture', selector_runtime_ids: ['gallery-picker'], reviewer_runtime_id: 'gallery-reader',
      } })
    }
    const memory = asked.evidence[0].kind === 'memory'
    const comparison = asked.compare_to === 2
    const current = memory && asked.evidence[0].fact_id !== undefined
    const selected = asked.evidence.map((_, i) => i + 1)
    const story = {
      text: current ? '썰물 때 부두를 쓸 수 있는지 두 기억이 엇갈립니다.'
        : asked.evidence[0].seq === 56 ? '동쪽 등불 7호의 점검이 끝났습니다.'
        : comparison ? 'mist가 수리 중이라고 전한 서쪽 부두가 다시 열렸다고 tide가 알렸습니다.'
        : memory ? '서쪽 부두의 수리가 시작됐다고 mist가 전했습니다.'
          : 'dawn은 야간 운항 재개를 목표로 항구 등불을 점검하는 일에 참여하고 있습니다.',
      sources: comparison || current ? [1, 2] : memory ? [1] : [3, 1], runtime_id: 'gallery-fixture',
      selected, memory_editions: editions(selected), selector_runtime_ids: [], reviewer_runtime_id: 'gallery-reader',
      memory_classifications: classifications(selected),
    }
    // Stream the first answer across the actual proxy. The remaining
    // questions exercise a server that still returns one JSON document.
    if (questions.length !== 1) return route.fulfill({ json: story })
    assert.equal(route.request().headers().accept, 'text/event-stream')
    streamPost(observer, res => {
      const frame = (event, value) => 'event: ' + event + '\ndata: ' + JSON.stringify(value) + '\n\n'
      firstObservation = {
        review: () => res.write(frame('progress', { stage: 'review', activity: 'requesting' })),
        publish: () => res.end(frame('answer', story)),
      }
      res.write(frame('progress', { stage: 'narrate', activity: 'waiting' }))
    })
    return route.continue()
  })
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeMemory)
  const desk = page.getByRole('region', { name: '공유 기억', exact: true })
  async function refreshCurrent(during, { fail = false, retry = false, resume, marks = true, recheck = false } = {}) {
    heldMap = Promise.withResolvers()
    mapOffline = fail
    marksAvailable = marks
    try {
      const sent = nextRead('MemoryTabWorldMemoryQuery')
      if (resume) resume()
      else if (recheck) notify({ dataset: 'world_memory' })
      else if (retry) await desk.getByRole('button', { name: '다시 읽기', exact: true }).click()
      else notify({ dataset: 'world_memory', impact: 'added_only' })
      await sent
      if (!resume && !recheck) await desk.getByText(/마지막 조회 .*갱신 중/).waitFor()
      await during()
    } finally {
      heldMap.resolve()
      heldMap = undefined
    }
    if (fail) await desk.getByText(/마지막 조회 .*갱신 실패/).waitFor()
    else await desk.getByText('조회 완료', { exact: true }).waitFor()
    mapOffline = false
  }
  const index = desk.getByRole('list', { name: '기록 목록' })
  const searchNow = desk.getByRole('searchbox', { name: '현재 기억 검색' })
  const tide = index.getByRole('button', { name: /썰물 때도 서쪽/ })
  const headline = desk.getByRole('heading', { name: '썰물 때도 서쪽 부두를 쓴다.', exact: true })
  await tide.waitFor()
  assert.equal(lastMapWriters, false)
  assert.deepEqual(log.operations, [])
  assert.equal(await desk.getByRole('textbox').count(), 0)
  assert(await desk.evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture(page, size + '-memory-list')
  // Exercise the same dashboard artwork as the live archive, including
  // long status messages, while reading a shared sentence.
  await choose('glass')
  await page.locator('html[data-dashboard-look="glass"]').waitFor()
  await capture(page, size + '-memory-glass')
  await searchNow.fill('mis')
  await index.waitFor({ state: 'detached' })
  await searchNow.fill('MIST')
  await tide.waitFor()
  assert.equal(await index.getByRole('button').count(), 1)
  assert.equal(questions.length, 0)
  // When the list is the only visible pane there is no matching record
  // to enter through. Opening a draft must not start the observer.
  const localFilter = '야간 승선 장소'
  await searchNow.fill(localFilter)
  const compose = desk.getByRole('button', { name: /현재 기억 전체에 질문 쓰기/ })
  await compose.waitFor()
  assert(await desk.evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture(page, size + '-memory-empty-filter')
  await compose.click()
  const draft = desk.getByRole('textbox', { name: /현재 공유 기억 전체/ })
  await draft.waitFor()
  assert.equal(await draft.inputValue(), '')
  assert(await draft.evaluate(el => el === document.activeElement))
  assert.deepEqual(questions, [])
  await capture(page, size + '-memory-compose')
  await desk.getByRole('button', { name: '질문 접기' }).click()
  if (size === 'phone') await desk.getByRole('button', { name: '← 목록으로' }).click()
  assert.equal(await searchNow.inputValue(), localFilter)
  await searchNow.fill('mist')
  await checkReadingTools({ page, desk, size, capture, search: searchNow, refreshCurrent, pauseObserver, tide })
  await tide.click()
  await headline.waitFor()
  const paperNow = desk.getByRole('region', { name: '기억 본문' })
  assert(await paperNow.evaluate(el => el.scrollWidth <= el.clientWidth))
  if (size === 'phone') {
    assert(await searchNow.isHidden())
    assert(await paperNow.evaluate(el => el === document.activeElement))
  } else assert(await searchNow.isVisible())
  await capture(page, size + '-memory-statement')
  const normalFont = await headline.evaluate(el => parseFloat(getComputedStyle(el).fontSize))
  const titleNode = await headline.elementHandle()
  // Track every painted frame, including the time between the notice and
  // the request. An identical-looking replacement is still a lost document.
  const watch = await titleNode.evaluateHandle(el => {
    const start = el.getBoundingClientRect()
    const status = { frames: 0, detached: false, hidden: false, horizontal: 0, vertical: 0 }
    let frame
    function sample() {
      const rect = el.getBoundingClientRect()
      status.detached ||= !el.isConnected
      status.hidden ||= !el.getClientRects().length
      status.vertical = Math.max(status.vertical, Math.abs(start.top - rect.top))
      status.horizontal = Math.max(status.horizontal, Math.abs(start.left - rect.left))
    }
    function tick() {
      status.frames++
      sample()
      frame = requestAnimationFrame(tick)
    }
    tick()
    return done => {
      if (done) cancelAnimationFrame(frame)
      sample()
      return status
    }
  })
  async function sameHeading(done) {
    const result = await watch.evaluate((read, end) => read(end), done)
    console.info(size, 'Shared memory heading', done ? 'refreshed' : 'refreshing', result)
    assert(!result.detached && !result.hidden, 'The original heading must remain visible')
    assert(result.horizontal <= 1 && result.vertical <= 1, 'The heading moved during a shared memory read')
  }
  await refreshCurrent(async () => {
    await capture(page, size + '-memory-refresh')
    await sameHeading(false)
  })
  await sameHeading(true)
  await watch.dispose()
  const choice = desk.getByRole('combobox', { name: '내 표시로 거르기' })
  const personal = paperNow.getByRole('group', { name: '내 표시' })
  const keepLater = personal.getByRole('button', { name: '나중에 보기' })
  const mapBeforeSave = mapReads
  assert.deepEqual(writes, [])
  const stableLater = await aim(keepLater)
  heldDecision = Promise.withResolvers()
  try {
    await keepLater.press('Enter')
    await personal.getByText('내 표시 저장 중…').waitFor()
    assert.equal(await keepLater.getAttribute('aria-pressed'), 'false')
    await stableLater(size + ' pending personal mark')
  } finally {
    heldDecision.resolve()
    heldDecision = undefined
  }
  await personal.getByRole('button', { name: '나중에 보기', pressed: true }).waitFor()
  await stableLater(size + ' saved personal mark')
  assert.deepEqual(writes, [{ scope: 'CURRENT', seq: 44, version: reviewAt(44).version, decision: 'LATER', expectedChangeId: null }])
  assert.equal(mapReads, mapBeforeSave)
  await capture(page, size + '-memory-later')
  if (size === 'phone') {
    await desk.getByRole('button', { name: '← 목록으로' }).click()
    assert(await headline.isHidden())
    assert(await tide.evaluate(el => document.activeElement === el))
  }
  assert.equal(await searchNow.inputValue(), 'mist')
  await choice.selectOption('LATER')
  await searchNow.fill('')
  assert.equal(await index.getByRole('button').count(), 1)
  assert(await tide.getByText('나중에 보기', { exact: true }).isVisible())
  await capture(page, size + '-memory-filter')
  await choice.selectOption('ALL')
  await desk.getByRole('link', { name: '충돌 검토' }).click()
  await desk.getByRole('button', { name: '분류 읽기' }).waitFor()
  assert.equal(await index.getByRole('button').count(), 2)
  assert.equal(curatorReads, 0)
  assert.deepEqual(proposalReads, [])
  assert.equal(questions.length, 0)
  assert.deepEqual(log.operations, [])
  await capture(page, size + '-memory-contradictions')
  await desk.getByRole('link', { name: '변경 이력' }).click()
  await index.getByRole('button', { name: /r47 ·/ }).waitFor()
  assert.deepEqual(log.operations, ['WorldReaderQuery'])
  await capture(page, size + '-memory-changes')
  const byNumber = desk.getByRole('searchbox', { name: '변경 목록 검색' })
  await byNumber.fill('r46')
  const work = index.getByRole('button', { name: /r46 ·/ })
  await work.click()
  await desk.getByRole('link', { name: '이 변경만 열기 →' }).click()
  await desk.getByRole('link', { name: '기록된 판 분석 →' }).waitFor()
  assert.deepEqual(log.askedChanges(), [46])
  assert(await paperNow.evaluate(el => el === document.activeElement))
  assert.equal(new URL(page.url()).hash, worldMemoryEventHref(46))
  assert.equal(await desk.getByRole('searchbox').count(), 0)
  assert.equal(await desk.getByRole('radio', { name: '24시간' }).count(), 0)
  assert(await desk.getByText(/r46 · 조회 기간과 관계없이/).isVisible())
  await capture(page, size + '-memory-one-change')
  await page.goBack()
  await work.waitFor()
  assert.equal(await byNumber.inputValue(), 'r46')
  assert.equal(await work.getAttribute('aria-pressed'), 'true')
  assert(await work.evaluate(el => el === document.activeElement))
  await desk.getByRole('link', { name: '현재 기억', exact: true }).click()
  await searchNow.fill('열렸다')
  await choice.selectOption('UNREVIEWED')
  const currentPier = index.getByRole('button', { name: /서쪽 부두가 다시 열렸다/ })
  await currentPier.click()
  const confirmRecord = personal.getByRole('button', { name: '이 판 확인' })
  const sameCheck = await aim(confirmRecord)
  await confirmRecord.press('Enter')
  await personal.getByRole('button', { name: '이 판 확인', pressed: true }).waitFor()
  await desk.getByText('필터 밖', { exact: true }).waitFor()
  await sameCheck(size + ' personal mark left the filter')
  await capture(page, size + '-memory-checked')
  await desk.getByRole('link', { name: '이 판의 변경 보기 →' }).click()
  await desk.getByRole('link', { name: '기록된 판 분석 →' }).waitFor()
  assert.deepEqual(log.askedChanges(), [46, 47])
  assert.equal(new URL(page.url()).hash, worldMemoryEventHref(47))
  await personal.getByRole('button', { name: '이 변경 확인', pressed: true }).click()
  await personal.getByRole('button', { name: '이 변경 확인', pressed: false }).waitFor()
  assert.deepEqual(writes.map(({ seq, scope, decision }) => [seq, scope, decision]),
    [[44, 'CURRENT', 'LATER'], [47, 'CURRENT', 'CHECKED'], [47, 'HISTORY', 'UNREVIEWED']])
  await desk.getByRole('link', { name: '← 현재 기억으로' }).click()
  await currentPier.waitFor()
  assert.equal(await searchNow.inputValue(), '열렸다')
  assert.equal(await choice.inputValue(), 'UNREVIEWED')
  assert(await currentPier.evaluate(el => el === document.activeElement))
  assert.equal(await currentPier.getByText('확인함', { exact: true }).count(), 0)
  assert.equal(questions.length, 0)
  console.info(size, 'Shared memory held the same heading during and after a delayed read, with no unsolicited source or model request')
  await choose('dark')
  if (size === 'desktop') {
    await page.goto(origin + '/dashboard/#' + ROUTE.lanes)
    await page.getByTestId('lanes-spotlight-card-dawn').waitFor()
    await page.getByRole('button', { name: '그림 선택' }).click()
    await page.getByTestId('lanes-look-city').click()
    await page.getByTestId('lanes-look').locator('.lk-stage canvas').first().waitFor()
  }
  if (size === 'phone') await desk.getByRole('button', { name: '안내·도구' }).click()
  await page.getByRole('link', { name: '세계 보기', exact: true }).click()
  const world = page.getByRole('region', { name: '세계 보기', exact: true })
  const hit = name => world.getByRole('button', { name, exact: true }).click()
  const theme = world.getByRole('combobox', { name: '세계 테마' })
  if (size === 'phone') await theme.selectOption('samguk')
  else assert.equal(await theme.inputValue(), 'city')
  await world.getByRole('button', { name: /· 월드 메모리 · 2건/ }).waitFor()
  const square = world.getByRole('button', { name: /· Board ·/ })
  const older = world.getByRole('link', { name: 'Board에서 이전 글 보기' })
  await older.waitFor()
  await world.getByRole('button', { name: /· Goal · 1건/ }).waitFor()
  const dawn = world.getByRole('group', { name: '활동 중인 Keeper' }).getByRole('button', { name: /dawn/ })
  await dawn.waitFor()
  await capture(page, size + '-world')
  assert.deepEqual(log.faults, [])
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  assert(await world.locator('.wl-place').evaluateAll(pins => {
    const rects = pins.map(pin => pin.getBoundingClientRect())
    return rects.every((a, i) => rects.slice(i + 1).every(b =>
      a.right <= b.left || a.left >= b.right || a.bottom <= b.top || a.top >= b.bottom))
  }), 'Two locations cover one another')
  await square.click()
  const listed = world.getByRole('region', { name: '장소 기록' })
  const more = listed.getByRole('link', { name: 'Board에서 이전 글 보기' })
  assert.equal(await more.getAttribute('href'), '#' + ROUTE.knowledgeBoard)
  await more.click({ trial: true })
  await capture(page, size + '-world-coverage')
  await hit('전체 장면')
  await world.getByRole('region', { name: '현재 장면' }).waitFor()
  if (size === 'phone') {
    await hit('해설로 이동 ↓')
    assert(await world.getByRole('region', { name: '세계 해설' }).evaluate(el => {
      const rect = el.getBoundingClientRect()
      return el.matches(':focus') && rect.top >= 0 && rect.top < innerHeight
    }))
  }
  assert.equal(questions.length, 0)
  const keepDawn = await aim(dawn)
  heldTurns = Promise.withResolvers()
  try {
    await notifyAndRead({ dataset: 'dashboard_observation', topic: 'keeper_turns' }, 'KeeperTurnsRelayQuery')
    await dawn.and(page.locator('[aria-disabled="true"]')).waitFor()
    await keepDawn(size + ' Keeper refresh')
    await page.keyboard.press('Enter')
    await world.getByRole('region', { name: '현재 장면' }).waitFor()
  } finally {
    heldTurns.resolve()
    heldTurns = undefined
  }
  await dawn.and(page.locator('[aria-disabled="false"]')).waitFor()
  await keepDawn(size + ' Keeper ready')
  await dawn.click()
  await world.getByRole('button', { name: /Goal · 야간 운항 재개/ }).waitFor()
  await world.getByRole('textbox').fill('지금 어떤 일을 하고 있어?')
  await hit('물어보기')
  const progress = world.getByRole('status', { name: '해설 진행 상황' })
  await progress.and(page.locator('[data-stage="narrate"][data-activity="waiting"]')).waitFor()
  const cancel = world.getByRole('button', { name: '중단', exact: true })
  const stop = await aim(cancel)
  await checkStill(cancel)
  assert.equal(await world.locator('.wl-report').count(), 0)
  await capture(page, size + '-world-wait')
  firstObservation.review()
  await progress.and(page.locator('[data-stage="review"][data-activity="requesting"]')).waitFor()
  assert.equal(await world.locator('.wl-report').count(), 0)
  assert.equal(questions.length, 1)
  await stop(size + ' pending World review')
  await capture(page, size + '-world-review')
  firstObservation.publish()
  await hit('근거 1 지도에서 보기')
  assert.equal(await progress.count(), 0)
  assert.deepEqual(questions[0].evidence.map(row => row.kind), ['turn', 'task', 'goal'])
  assert.deepEqual(questions[0].outside_view, [{ kind: 'task', read_gap: true }])
  const goal = world.locator('.wl-report ol > li').first()
  assert(await goal.evaluate(row => {
    const title = [...row.querySelector('a').getClientRects()].at(-1)
    const label = row.querySelector('small').getClientRects()[0]
    return title && label && (label.top >= title.bottom || label.left > title.right)
  }), 'The Goal caption runs into its title')
  await capture(page, size + '-world-guide')
  // A manually chosen second pin can disappear while the first stays
  // live. Keep the report open and return the marker to that live Goal.
  await hit('근거 2 지도에서 보기')
  const keeperPin = world.getByRole('button', { name: /· Keeper · 6명/ })
  assert.match(await keeperPin.getAttribute('aria-description'), /dawn/)
  const evidence = world.locator('.wl-report details')
  await evidence.locator('summary').click()
  const openReport = await evidence.elementHandle()
  const original = await dawn.locator('small').innerText()
  const activity = world.locator('dl[aria-label="dawn 턴 활동"]')
  const values = activity.locator('dd')
  assert.deepEqual(await values.allInnerTexts(), [original])
  const marker = world.getByRole('button', { name: '근거 2 지도에서 보기' })
  await marker.focus()
  const pinnedMarker = await marker.elementHandle()
  usingTool = true
  await notifyAndRead({ dataset: 'dashboard_observation', topic: 'keeper_turns' }, 'KeeperTurnsRelayQuery')
  await values.nth(1).waitFor()
  const latest = await dawn.locator('small').innerText()
  assert.notEqual(latest, original)
  assert.deepEqual(await values.allInnerTexts(), [original, latest])
  assert(await pinnedMarker.evaluate(el => el.isConnected && el.matches(':focus')))
  assert(await openReport.evaluate(el => el.isConnected && el.open))
  assert.match(await keeperPin.getAttribute('aria-description'), /dawn/)
  assert.equal(questions.length, 1)
  assert(await activity.evaluate(el => el.scrollWidth <= el.clientWidth))
  await activity.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-world-activity')
  nextShift = true
  notify({ dataset: 'dashboard_observation', topic: 'keeper_turns' })
  await world.getByRole('button', { name: '근거 2 지도에서 보기' }).waitFor({ state: 'detached' })
  assert.deepEqual(await values.allInnerTexts(), [original])
  assert.equal(questions.length, 1)
  await keeperPin.waitFor()
  assert(await openReport.evaluate(node => node.isConnected && node.open), 'A roster refresh reset the open report')
  await world.getByRole('button', { name: '근거 1 지도에서 보기' }).waitFor()
  assert.match(await world.getByRole('button', { name: /· Goal · 1건/ }).getAttribute('aria-description'), /야간 운항 재개/)
  await evidence.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-turn')
  if (size === 'phone') {
    // Scrolling a dated list is still possible while the next read is out.
    // The user's second scroll should win over its pre-refresh position.
    const pane = world.getByRole('region', { name: '장소 기록' }).locator('.wl-results')
    const item = pane.getByRole('button').first()
    const scrollTo = fraction => pane.evaluate(async (el, ratio) => {
      el.scrollTop = (el.scrollHeight - el.clientHeight) * ratio
      await new Promise(resolve => requestAnimationFrame(resolve))
      return el.scrollTop
    }, fraction)
    const start = await scrollTo(.25)
    let end
    heldTurns = Promise.withResolvers()
    try {
      await notifyAndRead({ dataset: 'dashboard_observation', topic: 'keeper_turns' }, 'KeeperTurnsRelayQuery')
      await item.and(page.locator('[aria-disabled="true"]')).waitFor()
      end = await scrollTo(.75)
      assert(end > start)
    } finally {
      heldTurns.resolve()
      heldTurns = undefined
    }
    await item.and(page.locator('[aria-disabled="false"]')).waitFor()
    assert.equal(await pane.evaluate(el => el.scrollTop), end)
  }
  await world.getByRole('button', { name: /· Goal · 1건/ }).click()
  assert.equal(await world.getByRole('link', { name: /Goal에서 열기/ }).getAttribute('href'),
    '#' + entityPath(ROUTE.workGoals, task.goalId))
  await theme.selectOption('glass')
  await hit('기억 찾기')
  const search = world.getByRole('searchbox', { name: '변경 목록 검색' })
  await search.and(page.locator(':focus')).waitFor()
  const coversCenter = el => {
    const { x, y, width, height } = el.getBoundingClientRect()
    return el.contains(document.elementFromPoint(x + width / 2, y + height / 2))
  }
  assert(await search.evaluate(coversCenter), 'The entry action left search out of sight')
  assert(await world.getByRole('heading', { name: '서쪽 부두가 다시 열렸다.' }).evaluate(coversCenter),
    'The entry action left the selected statement out of sight')
  await capture(page, size + '-world-reader')
  await theme.selectOption('news')
  await hit('← 이전 기록')
  await hit('지금 해설')
  await world.getByRole('button', { name: '근거 1 지도에서 보기' }).waitFor()
  assert.deepEqual(questions[1].evidence.map(row => row.kind), ['memory'])
  assert.equal(questions[1].memory_range, undefined)
  assert.equal(questions[1].outside_view, undefined)
  const selectedLink = () => world.getByRole('link', { name: /월드 메모리에서 열기/ }).getAttribute('href')
  const earlier = worldMemoryEventHref(46)
  assert.equal(await selectedLink(), earlier)
  await capture(page, size + '-world-history')
  await hit('이후 변화 비교')
  await hit('변화 해설')
  await world.getByRole('button', { name: '근거 2 지도에서 보기' }).waitFor()
  assert.deepEqual(questions[2].evidence.map(row => row.kind), ['memory', 'memory'])
  assert.deepEqual([questions[2].focus, questions[2].compare_to], [1, 2])
  const later = worldMemoryEventHref(47)
  assert.equal(await world.getByRole('link', { name: /후속 변경 원문/ }).getAttribute('href'), later)
  const comparisonSources = world.getByRole('list', { name: '해설의 근거' })
  await comparisonSources.scrollIntoViewIfNeeded()
  assert.equal(await comparisonSources.getByRole('listitem').count(), 2)
  assert(await comparisonSources.getByText(/당시 1판 · 현재 2판/).isVisible())
  assert(await comparisonSources.getByText(/기록 당시 2판 · 현재도 같은 판/).isVisible())
  assert.deepEqual(questions[2].evidence, [{ kind: 'memory', seq: 46 }, { kind: 'memory', seq: 47 }])
  await capture(page, size + '-world-compare')
  const curated = world.getByRole('region', { name: '정리 모델의 충돌 기록' })
  assert.equal(curatorReads, 0)
  await hit('충돌 원문 대조 ↓')
  assert(await curated.evaluate(el => document.activeElement.contains(el)))
  await curated.getByRole('button', { name: '분류 읽기' }).click()
  await curated.getByRole('combobox', { name: '확인 가능한 원문' }).selectOption('compare')
  await curated.getByText('확인된 원문 2건 보기').click()
  await curated.getByText('북쪽 수문은 정오에 연다.').waitFor({ state: 'visible' })
  assert.equal(await curated.getByRole('article').count(), 1)
  assert.equal(curatorReads, 1)
  assert.equal(questions.length, 3)
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await curated.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-curator')
  console.info(size, 'World compared the available Curator sources on demand without a model call')
  // Only the open history should refresh. Its permission check and
  // relation text come from the same read.
  const mapsBeforeHistoryUpdate = mapReads
  const oldRule = '야간 입항을 잠시 멈춘다.'
  const newRule = '등불이 켜진 뒤에는 입항할 수 있다.'
  claims.push({ claimId: 'night', claim: newRule, revision: 1, updatedSeq: 42 })
  const lights = Array.from({ length: 7 }, (_, i) => {
    const claimId = 'lamp-' + i
    const claim = '동쪽 등불 ' + (i + 1) + '호 점검 완료'
    const seq = 50 + i
    claims.push({ claimId, claim, revision: 1, updatedSeq: seq })
    return claimChange({ seq, claimId, claim, at: ago(6 - i), kind: 'ADDED', actor: 'dawn', summary: '점검' })
  })
  log.changes = [...log.changes,
    claimChange({ seq: 48, at: ago(8), claimId: 'pause', claim: oldRule, revision: 2,
      kind: 'RETRACTED', actor: 'rain', summary: '입항 규정 교체' }),
    addedEdge({ seq: 49, at: ago(7), fromFactId: 'night',
      replacement: { predecessorFactId: 'pause', predecessorClaim: oldRule, successorClaim: newRule } }),
    ...lights,
  ]
  log.observedRev = 56
  await search.fill('r46')
  const keepSearch = await aim(search)
  const source = world.getByRole('link', { name: /월드 메모리에서 열기/ })
  heldLog = Promise.withResolvers()
  try {
    await notifyAndRead({ dataset: 'world_memory' }, 'WorldReaderQuery')
    await source.waitFor({ state: 'detached' })
    await keepSearch(size + ' archive refresh')
    assert.equal(await world.getByRole('button', { name: '변화 해설' }).isEnabled(), false)
    await capture(page, size + '-world-rechecking')
  } finally {
    heldLog.resolve()
    heldLog = undefined
  }
  await world.getByRole('button', { name: /· 월드 메모리 · 11건/ }).waitFor()
  await keepSearch(size + ' archive ready')
  assert.equal(mapReads, mapsBeforeHistoryUpdate)
  assert.equal(await search.inputValue(), 'r46')
  await curated.getByText('북쪽 수문은 정오에 연다.').waitFor()
  notify({ dataset: 'memory_sources' })
  await curated.getByText(/분류를 다시 읽어 주세요/).waitFor()
  assert.equal(await curated.getByRole('article').count(), 0)
  assert.equal(curatorReads, 1)
  await keepSearch(size + ' while the open comparison is withdrawn')
  await curated.getByRole('button', { name: '분류 읽기' }).click()
  await curated.getByText('북쪽 수문은 정오에 연다.').waitFor({ state: 'visible' })
  assert.equal(await curated.getByRole('combobox', { name: '확인 가능한 원문' }).inputValue(), 'compare')
  assert.equal(curatorReads, 2)
  assert.equal(await selectedLink(), earlier)
  assert.equal(await world.getByRole('link', { name: /후속 변경 원문/ }).getAttribute('href'), later)
  await hit('최신 기록 따라가기')
  assert.equal(await selectedLink(), worldMemoryEventHref(56))
  assert.equal(await search.inputValue(), '')
  await search.fill('r48')
  const withdrawn = world.getByRole('button', { name: /r48 · 철회/ })
  await withdrawn.click()
  assert(await world.getByRole('button', { name: '← 이전 기록' }).isDisabled())
  assert(await world.getByRole('button', { name: '다음 기록 →' }).isDisabled())
  await hit('후속 기억 · ' + newRule)
  const record = world.getByRole('region', { name: '장소 기록' }).getByRole('article')
  await record.getByRole('heading', { name: newRule }).waitFor()
  assert.equal(await record.getByText(oldRule, { exact: true }).count(), 1)
  await record.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-search')
  await hit('r48 검색 결과로 돌아가기')
  assert.equal(await search.inputValue(), 'r48')
  assert(await withdrawn.evaluate(el => el === document.activeElement))
  assert.equal(await withdrawn.getAttribute('aria-pressed'), 'true')
  await hit('전체 장면')
  const words = world.getByRole('textbox')
  const boundary = '🌊'.repeat(exampleObserverLimits.questionChars)
  const submit = world.getByRole('button', { name: '물어보기', exact: true })
  await words.fill(boundary + '?')
  assert.equal(await words.inputValue(), boundary + '?')
  assert(await submit.isDisabled())
  await words.fill(boundary)
  assert.equal(await words.inputValue(), boundary)
  assert(await submit.isEnabled())
  assert.equal(questions.length, 3)
  console.info(size, 'World kept the overlong draft and accepted the advertised number of Unicode characters')
  await words.fill('tide가 부두에 관해 뭐라고 했어?')
  await hit('물어보기')
  await world.getByRole('button', { name: '근거 1 지도에서 보기' }).waitFor()
  assert.equal(questions[3].focus, null)
  assert.equal(questions[3].memory_range.to_unix, instant / 1000)
  assert.equal(questions[3].memory_range.missing_evidence, 0)
  assert.deepEqual(questions[3].evidence.find(row => row.seq === 47), { kind: 'memory', seq: 47 })
  assert.equal(questions[3].evidence.find(row => row.kind === 'goal').state, 'executing')
  assert.equal(questions[3].evidence.filter(row => row.kind === 'turn').length, 6)
  assert.deepEqual(questions[3].outside_view, [{ kind: 'board', read_gap: false }, { kind: 'task', read_gap: true }])
  const report = world.locator('.wl-report')
  await report.locator('summary').click()
  await report.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-sources')
  await world.getByRole('button', { name: /· 월드 메모리 · 11건/ }).click()
  assert.equal(await selectedLink(), later)
  await hit('최신 기록 따라가기')
  await words.fill('이 등불은 점검을 마쳤어?')
  const queue = world.getByRole('list', { name: '기록 목록' })
  const lamp = queue.getByRole('button', { name: /r54 ·/ })
  const cursor = await lamp.evaluate(async el => {
    el.scrollIntoView({ block: 'start', behavior: 'instant' })
    await new Promise(resolve => requestAnimationFrame(resolve))
    const { x, y, width, height } = el.getBoundingClientRect()
    return { x: x + width / 2, y: y + height / 2 }
  })
  assert(await lamp.evaluate((el, { x, y }) => el.contains(document.elementFromPoint(x, y)), cursor))
  // More new changes than fit on the first page. The row under the reader
  // and the draft's earlier subject must each survive the same burst.
  const arrivals = Array.from({ length: 10 }, (_, i) => {
    const claimId = 'west-' + i
    const claim = `서쪽 부두 ${i + 1}번 선석에서 출항을 기다리고 있다.`
    const seq = 57 + i
    claims.push({ claimId, claim, revision: 1, updatedSeq: seq })
    return claimChange({ seq, claimId, claim, at: ago(0), kind: 'ADDED', actor: 'dawn', summary: '대기 중' })
  })
  log.changes = [...log.changes, ...arrivals]
  log.observedRev = arrivals.at(-1).seq
  const sentence = world.getByRole('heading', { name: '동쪽 등불 7호 점검 완료', exact: true })
  const paper = await sentence.elementHandle()
  const retained = await paper.evaluateHandle(node => {
    const watch = { lost: false, observer: new MutationObserver(records => {
      for (const change of records) for (const removed of change.removedNodes) {
        if (removed === node || removed.contains(node)) watch.lost = true
      }
    }) }
    watch.observer.observe(document.body, { childList: true, subtree: true })
    return watch
  })
  heldLog = Promise.withResolvers()
  try {
    await notifyAndRead({ dataset: 'world_memory', impact: 'added_only' }, 'WorldReaderQuery')
    await world.getByText(/마지막 조회 .*갱신 중/).first().waitFor()
    assert(await paper.evaluate(el => el.isConnected && el.getClientRects().length > 0))
    assert(await lamp.evaluate((el, { x, y }) => el.contains(document.elementFromPoint(x, y)), cursor))
    assert.equal(await words.inputValue(), '이 등불은 점검을 마쳤어?')
    assert.equal(await world.getByRole('button', { name: '물어보기' }).isEnabled(), false)
  } finally {
    heldLog.resolve()
    heldLog = undefined
  }
  await world.getByRole('button', { name: /· 월드 메모리 · 21건/ }).waitFor()
  assert.equal(await retained.evaluate(watch => { watch.observer.disconnect(); return watch.lost }), false)
  assert(await paper.evaluate(el => el.isConnected && el.getClientRects().length > 0))
  assert(await lamp.evaluate((el, { x, y }) => el.contains(document.elementFromPoint(x, y)), cursor),
    'A newer memory displaced the record under the pointer')
  assert.equal(await queue.getByRole('button', { name: /r66 ·/ }).count(), 0)
  await hit('새 변경 10건 보기')
  assert(await queue.getByRole('button', { name: /r66 ·/ }).evaluate(el => {
    const list = el.closest('ol').parentElement
    return el.getBoundingClientRect().top >= list.getBoundingClientRect().top
      && el.getBoundingClientRect().bottom <= list.getBoundingClientRect().bottom
  }))
  assert.equal(await words.inputValue(), '이 등불은 점검을 마쳤어?')
  console.info(size, 'World kept r54 under the pointer across ten new changes')
  await queue.getByRole('button', { name: /r66 ·/ }).click()
  assert.equal(await selectedLink(), worldMemoryEventHref(66))
  assert.equal(await words.inputValue(), '이 등불은 점검을 마쳤어?')
  assert(await submit.isDisabled())
  assert.equal(questions.length, 4)
  await hit('원래 기록으로')
  assert(await submit.isEnabled())
  assert.equal(await selectedLink(), worldMemoryEventHref(56))
  await hit('물어보기')
  await world.getByRole('button', { name: '근거 1 지도에서 보기' }).waitFor()
  assert.deepEqual(questions[4].evidence, [{ kind: 'memory', seq: 56 }])
  await words.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-pinned')
  await hit('최신 기록 따라가기')
  assert.equal(await selectedLink(), worldMemoryEventHref(66))
  assert.equal(questions.length, 5)
  console.info(size, 'World resumed following after a question pinned r56, without another question')
  const historyReads = log.askedPeriods().length
  await world.getByRole('combobox', { name: '기억 범위' }).selectOption('current')
  const shared = world.getByRole('searchbox', { name: '현재 기억 검색' })
  await shared.fill('썰물')
  await world.getByRole('list', { name: '기록 목록' }).getByRole('button', { name: /썰물 때도/ }).click()
  await world.getByRole('button', { name: /충돌 · 썰물 때 서쪽 부두를 비운다/ }).waitFor()
  assert.equal(lastMapWriters, false)
  assert.equal(log.askedPeriods().length, historyReads)
  assert.equal(questions.length, 5)
  await words.fill('썰물에도 서쪽 부두를 쓸 수 있어?')
  await hit('물어보기')
  await world.getByRole('button', { name: '근거 2 지도에서 보기' }).waitFor()
  assert.equal(questions.length, 6)
  assert.deepEqual(questions[5].evidence, [
    { kind: 'memory', fact_id: 'west-tide', revision: 4 },
    { kind: 'memory', fact_id: 'west-tide-limit', revision: 1 },
  ])
  assert.equal(questions[5].compare_to, undefined)
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await world.locator('.wl-report').scrollIntoViewIfNeeded()
  const sourceWarning = world.getByRole('list', { name: '해설의 근거' }).getByText(/출처 간 이견/)
  await sourceWarning.waitFor()
  assert(await sourceWarning.evaluate(note => {
    const edition = note.closest('li').querySelector('small')
    return edition && note.getBoundingClientRect().top >= edition.getBoundingClientRect().bottom
      && getComputedStyle(note).fontWeight !== getComputedStyle(edition).fontWeight
  }), 'the disagreement starts below the proposing Keeper and has its own emphasis')
  await capture(page, size + '-world-current')
  assert.deepEqual(proposalReads, [])
  await hit('제안 출처 대조')
  const proposal = world.getByRole('region', { name: '제안 출처' })
  await proposal.getByText(proposalText).waitFor()
  await proposal.getByText(/확인할 수 없는 출처/).waitFor()
  assert.deepEqual(proposalReads, [{ factId: 'west-tide', revision: 4 }])
  assert.equal(questions.length, 6)
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await proposal.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-proposal')
  const pinned = world.getByRole('heading', { name: '썰물 때도 서쪽 부두를 쓴다.', exact: true })
  const heading = await pinned.elementHandle()
  const keepShared = await aim(shared)
  notify({ dataset: 'memory_sources' })
  await proposal.getByText(proposalText).waitFor({ state: 'detached' })
  await keepShared(size + ' source invalidation')
  assert(await heading.evaluate(el => el.isConnected && el.getClientRects().length > 0))
  assert.equal(await shared.inputValue(), '썰물')
  assert.deepEqual(proposalReads, [{ factId: 'west-tide', revision: 4 }])
  await hit('출처 다시 읽기')
  await proposal.getByText(proposalText).waitFor()
  assert(await heading.evaluate(el => el.isConnected && el.getClientRects().length > 0))
  assert.equal(questions.length, 6)
  console.info(size, 'Source change withdrew the source alone and left the same active claim in place')
  sourceReadable = false
  await notifyAndRead({ dataset: 'world_memory' }, 'WorldProposalQuery')
  await proposal.getByText(proposalText).waitFor({ state: 'detached' })
  await proposal.getByText(/확인할 수 없는 출처/).waitFor()
  assert.deepEqual(proposalReads, Array(3).fill({ factId: 'west-tide', revision: 4 }))
  assert.equal(await proposal.getByText(proposalText).count(), 0)
  await hit('출처 닫기')
  assert(await world.getByRole('button', { name: '제안 출처 대조' }).evaluate(button => document.activeElement === button))
  console.info(size, 'World reopened the same proposal after SSE without reusing a withheld source')
  await hit('기억 전체 선택')
  await proposal.waitFor({ state: 'detached' })
  assert.equal(await words.inputValue(), '썰물에도 서쪽 부두를 쓸 수 있어?')
  await shared.fill('등불')
  assert.equal(questions.length, 6)
  await hit('물어보기')
  await world.getByRole('button', { name: '근거 2 지도에서 보기' }).waitFor()
  assert.equal(questions.length, 7)
  assert.equal(questions[6].focus, null)
  assert.equal(questions[6].memory_range, undefined)
  assert.equal(JSON.stringify(questions).includes(proposalText), false)
  console.info(size, 'World traced a proposal on request without sending the Keeper source to the narrator')
  const newestFirst = [...claims].sort((a, b) => b.updatedSeq - a.updatedSeq)
  assert.deepEqual(questions[6].evidence, newestFirst.map(({ claimId, revision }) => ({
    kind: 'memory', fact_id: claimId, revision,
  })))
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await world.locator('.wl-report').scrollIntoViewIfNeeded()
  await capture(page, size + '-world-collection')
  await report.locator('summary').click()
  const checked = report.getByRole('list', { name: '인용 외에 검토한 기억' })
  await checked.getByRole('link', { name: '서쪽 부두가 다시 열렸다.' }).waitFor()
  await checked.getByText(/분류 미확인/).waitFor()
  assert.equal(await report.getByRole('list', { name: '해설의 근거' }).getByRole('link').count(), 2)
  assert.equal(await checked.getByRole('link').count(), 1)
  assert.equal(questions.length, 7)
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await checked.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-reviewed-memory')
  console.info(size, 'World kept the uncited memory available for inspection without adding a citation or another call')
  console.info(size, 'World selected from all current memories without sending search text or other places')
  assert.deepEqual(log.faults, [])
  console.info(size, 'World sent two conflicting current revisions outside the selected period without browser prose')
  console.info(size, 'World kept the dated report on turn replacement, cited live sources and kept a draft pinned on SSE')

  const pasted = '썰물\u3000때도'
  await shared.fill(pasted)
  await hit('검색 결과 1건 선택')
  assert.equal(await shared.inputValue(), pasted)
  await words.fill('이 규정과 어긋나는 기록이 있어?')
  const chosenMemories = world.getByRole('list', { name: '질문에 선택한 기억' })
  const objection = chosenMemories.getByRole('button', { name: /직접 연결.*충돌.*비운다/ })
  await objection.scrollIntoViewIfNeeded()
  assert.equal(await chosenMemories.getByRole('button').count(), 2)
  await capture(page, size + '-world-results-selected')
  await objection.click()
  assert(await world.getByRole('button', { name: '물어보기', exact: true }).isDisabled())
  await hit('원래 기록으로')
  assert.equal(await words.inputValue(), '이 규정과 어긋나는 기록이 있어?')
  const preview = world.locator('.wl-guide form details')
  await world.getByText(/모델은 현재 기억과 출처 분류를 함께 읽습니다/).waitFor()
  await world.getByText(/질문과 자료가 외부 모델에 전송/).waitFor()
  await preview.locator('summary').click()
  await preview.getByText(/개인 기억 원문과 분류 설명은 보내지 않습니다/).waitFor()
  await preview.getByRole('list', { name: '해설 서버에 보낼 기록 목록' }).waitFor()
  assert.equal(await preview.getByRole('listitem').count(), 2)
  assert.equal(questions.length, 7)
  await words.scrollIntoViewIfNeeded()
  await capture(page, size + '-world-results')
  await hit('물어보기')
  await world.getByRole('button', { name: '근거 2 지도에서 보기' }).waitFor()
  assert.equal(questions.length, 8)
  const matches = questions.at(-1)
  assert.equal(matches.memory_matches, 1)
  assert.equal(matches.focus, null)
  assert.equal(matches.memory_range, undefined)
  assert.deepEqual(matches.evidence, questions[5].evidence)
  assert(!JSON.stringify(matches).includes('썰물 때도'))
  assert(!JSON.stringify(matches).includes(pasted))
  console.info(size, 'World selected the exact shared fact across a wide space and kept the filter local')
  assert(await world.evaluate(el => el.scrollWidth <= el.clientWidth))
  await world.locator('.wl-report').scrollIntoViewIfNeeded()
  await capture(page, size + '-world-results-answer')
  console.info(size, 'World sent the match and its direct objection without other memories, filter text or automatic calls')

  // Visit the same source under the active filter. Four older completed
  // tasks are outside this window. Only one returned row needs a retry.
  await page.goto(origin + '/dashboard/#' + ROUTE.workTasks)
  const filter = page.getByTestId('tasks-status-filter')
  await filter.selectOption('active')
  const pane = page.locator('.wk-pane-col').filter({ has: filter })
  const row = item => pane.locator('button[title="' + item.taskId + '"]')
  const warning = pane.getByTestId('read-state')
  const retry = warning.getByRole('button', { name: '다시 읽기', exact: true })
  await row(task).waitFor()
  await retry.waitFor()
  assert.equal(await row(nextTask).count(), 0)
  assert(await warning.evaluate(el => el.scrollWidth <= el.clientWidth && el.getBoundingClientRect().right <= innerWidth))
  await retry.click({ trial: true })
  await capture(page, size + '-world-task-gap')

  // The list response held the ID but its title could not be read. A
  // separate lookup now succeeds. Only a new list can fill in its row.
  const query = pane.getByRole('searchbox', { name: 'Task 검색' })
  await query.fill(nextTask.taskId)
  await pane.getByTestId('task-find-by-id').click()
  const byId = page.getByTestId('task-unlisted-notice')
  await byId.waitFor()
  assert.equal(new URL(page.url()).hash, '#' + entityPath(ROUTE.workTasks, nextTask.taskId))
  assert.equal(await row(nextTask).count(), 0)
  await capture(page, size + '-world-task-by-id')
  if (size === 'phone') await page.getByRole('button', { name: 'Task 목록', exact: true }).click()
  await query.fill('')
  await row(task).waitFor()
  await retry.waitFor()
  taskRows = [task, nextTask]
  await Promise.all([
    page.waitForRequest(req => new URL(req.url()).pathname === '/graphql'
      && parseGraphqlRequest(req.url(), { body: req.postData() })?.op === 'TaskSourcesExecutionQuery'),
    retry.click(),
  ])
  await row(nextTask).waitFor()
  await byId.waitFor({ state: 'detached' })
  assert.equal(await row(nextTask).getAttribute('data-selected'), 'true')
  await filter.focus()
  await warning.waitFor({ state: 'detached' })
  assert.equal(await filter.inputValue(), 'active')
  assert.equal(await row(task).count(), 1)
  assert.equal(questions.length, 8)
  console.info(size, 'The Task list recovered one unreadable row without changing filters or asking the narrator')

  await choose('glass')
  await page.locator('html[data-dashboard-look="glass"]').waitFor()
  await checkLongRead({
    page, origin, size, capture, desk, log, writes,
    seedMark(seq) {
      decisions.set(seq, { ...reviewAt(seq), decision: 'CHECKED', generation: 1, changeId: 'c'.repeat(64) })
    },
    async refresh({ additions, marks }, during) {
      marksAvailable = marks
      heldLog = Promise.withResolvers()
      try {
        await notifyAndRead({ dataset: 'world_memory', ...(additions && { impact: 'added_only' }) }, 'WorldReaderQuery')
        await during()
      } finally {
        heldLog.resolve()
        heldLog = undefined
      }
    },
  })
  // The long archive deliberately excluded this older edition. Make it
  // addressable by number when returning to the marked current sentence.
  const markedClaim = claims.find(row => row.claimId === 'west-tide')
  log.changes = [claimChange({
    at: ago(90), seq: markedClaim.updatedSeq, revision: markedClaim.revision,
    claimId: markedClaim.claimId, claim: markedClaim.claim, actor: 'mist',
  }), ...log.changes]
  const saved = writes.length
  await checkScaledRead({
    page, origin, desk, size, capture, headline, normalFont, tide, refreshCurrent,
    rejectCancellation() {
      assert.equal(writes.length, saved)
      rejectDecision = true
    },
  })
  assert.deepEqual(writes.slice(saved), [{
    scope: 'CURRENT', seq: 44, version: reviewAt(44).version, decision: 'UNREVIEWED', expectedChangeId: reviewAt(44).changeId,
  }])
  assert.deepEqual(log.faults, [])
  assert.equal(questions.length, 8)
}
