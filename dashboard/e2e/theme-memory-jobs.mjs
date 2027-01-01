// Navigate from the Keeper memory controls through the actual reader. The two job reads and notices use the
// gallery's local server. There is no model call or workspace mutation.
import assert from 'node:assert/strict'
import { settingsPagePath } from '../src/workspaces/settings/settings-page-titles.ts'
import diff from '../src/__generated__/WorldMemoryDiffReadsQuery.graphql.ts'
import { MEMORY_JOB_PATH, MEMORY_RELATIONS_PATH, modelJobPath, ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { claimChange, fakeWorldLog } from '../src/test-support/world-log-graphql.ts'
import { worldMemoryGraphqlBody } from '../src/test-support/world-memory-graphql.ts'

export async function checkMemoryJobs({ page, origin, size, capture, notify }) {
  const endpoint = '/api/v1/dashboard/workspace-memory-curator'
  const requests = []
  const reads = []
  const writes = []
  page.on('request', request => {
    if (new URL(request.url()).pathname.endsWith('/memory/act')) writes.push(request.method())
  })
  const ended = new Date().toISOString()
  const seconds = 15 * 60
  const started = new Date(Date.parse(ended) - seconds * 1000).toISOString()
  const gaps = {
    kind: 'partial', ordinary: 2, source_bound: 1, departures: 5,
    causes: [
      { kind: 'snapshot_read_failed', keepers: 2 },
      { kind: 'history_read_failed', keepers: 1 },
      { kind: 'history_unreadable_entries', keepers: 2 },
      { kind: 'history_head_unconfirmed', keepers: 1 },
      { kind: 'history_sequence_unconfirmed', keepers: 1 },
    ],
  }
  const disabled = { subjects: 9, confirmed: 0 }
  const history = {
    since: new Date(Date.parse(started) - 3600_000).toISOString(), confirmed: 27, batches: 4,
    latest: { confirmed: 6, committed_at: new Date(Date.parse(started) - 60_000).toISOString() },
    join_support_gains: 0,
    outcomes: [
      { kind: 'claim_created', stage: 'observed', confirmed: 12 },
      { kind: 'claim_joined', stage: 'observed', confirmed: 14 },
      { kind: 'claim_joined', stage: 'consolidated', confirmed: 1 },
    ],
  }
  let owner = {
    pending: false, set_aside: 0, observation_retry: true, activity: { kind: 'waiting' },
    assignment_history: history,
    last_pass: { started_at: started, ended_at: ended, inventory: gaps, progress: disabled,
      outcome: { kind: 'ended', classification: { kind: 'not_asked', reason: 'off', detail: 'fixture' } } },
  }
  await page.route(url => url.origin === origin && url.pathname === endpoint, async route => {
    requests.push(route.request().method())
    await route.fulfill({ json: { owner: await owner }, headers: { 'cache-control': 'private, no-store' } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const query = parseGraphqlRequest(req.url(), { body: req.postData() })
    if (query?.op === 'WorldMemoryDiffReadsQuery') reads.push(query.op)
    if (query?.op !== 'MemoryTabWorldMemoryQuery') return route.fallback()
    reads.push(query.vars.includeWriters ? 'writers' : 'current')
    return route.fulfill({ json: worldMemoryGraphqlBody({
      claims: [{ claimId: 'pier', claim: '서쪽 부두를 수리하고 있습니다.', supportingKeepers: ['dawn'] }],
      writers: query.vars.includeWriters ? {
        errorCount: 1, warnCount: 1,
        keepers: [
          { keeper: 'dawn', state: 'STOPPED', level: 'ERROR', alarms: ['E1'], backlog: 'NO_OPEN_STORE', hasLane: null, stopReason: null, availableActs: ['RESUME'], snapshotFile: null },
          { keeper: 'mist', state: 'IDLE', level: 'WARN', alarms: ['W2'], backlog: 'CAUGHT_UP', hasLane: true, stopReason: null, availableActs: [], snapshotFile: null },
        ],
      } : null,
    }) })
  })

  // Verify the directory and ordinary recall switches are independent.
  // Discard the one draft before following the operator's inspection link.
  const configWrites = []
  page.on('request', request => {
    if (new URL(request.url()).pathname === '/api/v1/config/patch') {
      configWrites.push(request.method())
    }
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/config/schema', async route => {
    const response = await route.fetch()
    const schema = await response.json()
    const toggle = (table, key) => ({
      table, key, full_key: table + '.' + key, type: 'boolean', current_value: true,
      default_value: true, shipped_value: true, value_state: 'written_as_shipped', provenance: 'project',
      reload_scope: 'hot_reload', secret: false, writable: true, description: key,
    })
    const amount = (key, value) => ({
      ...toggle('memory_os', key), type: 'integer', unit: 'bytes',
      current_value: value, default_value: value, shipped_value: value,
      range: { kind: 'integer', min_inclusive: 1, max_inclusive: null },
    })
    const fields = [
      toggle('memory_os', 'recall'), amount('digest_max_bytes', 32768),
      { ...toggle('memory_os', 'librarian'), reload_scope: 'restart_required' },
      amount('facts_max_bytes', 524288), toggle('wiki_contents', 'enabled'),
    ]
    schema.data.categories.push({ id: 'memory_knowledge', title: 'Memory', field_count: fields.length, fields })
    await route.fulfill({ response, json: schema })
  })
  await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === '/api/v1/auth/events' && response.ok()),
    page.goto(origin + '/dashboard/#' + settingsPagePath('memory')),
  ])
  const wiki = page.locator('[data-field-key="wiki_contents.enabled"]')
  const listing = wiki.getByRole('checkbox')
  const recall = page.locator('[data-field-key="memory_os.recall"]').getByRole('checkbox')
  await listing.waitFor()
  assert(await recall.isChecked() && await listing.isChecked())
  await capture(page, size + '-memory-settings')
  await listing.uncheck()
  assert(await recall.isChecked())
  assert.equal(await listing.isChecked(), false)
  assert(await wiki.evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture(page, size + '-memory-wiki-draft')
  await wiki.locator('.set-field-btn--revert').click()
  assert(await listing.isChecked())
  await page.locator(`.set-section-note a[href="#${ROUTE.knowledgeMemory}"]`).click()
  assert.deepEqual(configWrites, [])
  const desk = page.getByRole('region', { name: '공유 기억', exact: true })
  await desk.getByRole('list', { name: '기록 목록' }).waitFor()
  assert.deepEqual(requests, [])
  if (size === 'phone') await desk.getByRole('button', { name: '안내·도구' }).click()
  await desk.locator(`a[href="#${MEMORY_JOB_PATH}"]`).click()
  const region = page.getByRole('region', { name: '공유 기억 정리', exact: true })
  const writers = page.getByRole('region', { name: '기억 정리', exact: true })
  const model = (group, name) => group.locator(`a[href="#${modelJobPath(name)}"]`)
  const refresh = region.getByRole('button', { name: '공유 기억 정리 상태 새로고침' })
  const fits = () => region.evaluate(el => el.scrollWidth <= el.clientWidth)
  const center = () => refresh.evaluate(button => {
    const { x, y, width, height } = button.getBoundingClientRect()
    return [x + width / 2, y + height / 2]
  })
  const onTarget = point => refresh.evaluate((button, [x, y]) =>
    button === document.activeElement && button.contains(document.elementFromPoint(x, y)), point)
  const row = title => region.getByText(title, { exact: true }).locator('..')
  const subjects = () => region.locator('.kn-curator-status > strong data').evaluate(node => Number(node.value))
  const values = title => row(title).locator('data').evaluateAll(nodes =>
    nodes.filter(node => !node.closest('details')).map(node => Number(node.value)))
  const report = region.locator('dl[aria-label="공유 기억 분류 기록"]')
  const idSummary = region.locator('.kn-curator-ids summary')
  const showIds = async (expected, close) => {
    const ids = region.locator('code')
    assert(await ids.first().isHidden())
    await idSummary.evaluate(node => node.focus({ preventScroll: true }))
    await page.keyboard.press('Enter')
    await ids.first().waitFor()
    assert.deepEqual(await ids.allTextContents(), expected)
    assert(await fits())
    if (close) {
      await page.keyboard.press('Space')
      await ids.first().waitFor({ state: 'hidden' })
    }
    await refresh.evaluate(node => node.focus({ preventScroll: true }))
  }
  await writers.locator('tbody button').waitFor()
  const gap = writers.locator('tbody tr').filter({ hasText: 'mist' })
  await gap.getByText('읽을 기록 없음').waitFor()
  assert(await gap.getByText(/빈 구간/).isVisible())
  assert.equal(await gap.getByRole('button').count(), 0)
  assert(await gap.getByText('복구 작업 없음').isVisible())
  assert(await gap.locator('.kn-writer-alarm').evaluate(el => el.scrollWidth <= el.clientWidth))
  await gap.scrollIntoViewIfNeeded()
  await capture(page, size + '-memory-writer-gap')
  await refresh.scrollIntoViewIfNeeded()
  assert(await model(region, 'workspace_memory_curator').isVisible())
  assert(await model(writers, 'librarian_memory').isVisible())
  await region.locator(`time[datetime="${ended}"]`).waitFor()
  await region.locator(`time[datetime="PT${seconds}S"]`).waitFor()
  const previous = [gaps.ordinary, gaps.source_bound, gaps.departures,
    ...gaps.causes.map(c => c.keepers)]
  const revisit = region.getByRole('note')
  assert(await revisit.isVisible())
  const recorded = snapshot => [snapshot.confirmed, snapshot.batches, snapshot.latest.confirmed]
  const breakdown = region.getByRole('list', { name: '확정 당시 분류 내역' })
  const supportChange = region.getByRole('group', { name: '주장별 지지 변화' })
  const support = () => supportChange.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value)))
  const toggle = row('누적 내역').getByRole('button')
  const checkSummary = async (claims, multiple, expanded) => {
    assert.deepEqual(await toggle.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value))),
      [claims, multiple])
    assert.equal(await toggle.getAttribute('aria-expanded'), String(expanded))
    assert.equal(await breakdown.count(), expanded ? 1 : 0)
  }
  const checkOutcomes = async snapshot => {
    const observed = await breakdown.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value)))
    assert.deepEqual(observed, snapshot.outcomes.map(item => item.confirmed))
    assert.equal(observed.reduce((a, b) => a + b, 0), snapshot.confirmed)
    assert.equal(await breakdown.getByRole('listitem').count(), observed.length)
  }
  const recordTimes = () => row('누적 분류').locator('time')
    .evaluateAll(nodes => nodes.map(node => node.dateTime))
  assert.deepEqual(await values('누적 분류'), recorded(history))
  await checkSummary(27, 1, false)
  assert.deepEqual(await support(), [15, history.join_support_gains])
  assert.deepEqual(await values('직전 정리'), [disabled.subjects, disabled.confirmed])
  assert.deepEqual(await values('직전 수집'), previous)
  const retention = pass => row(pass).getByRole('status').getByText(/이전 근거를 철회하지 않습니다/)
  assert(await retention('직전 수집').isVisible())
  assert.deepEqual(await recordTimes(), [history.since, history.latest.committed_at])
  assert(await fits())
  await capture(page, size + '-memory-jobs-partial')
  await toggle.evaluate(node => node.focus({ preventScroll: true }))
  await page.keyboard.press('Enter')
  await breakdown.waitFor()
  await checkOutcomes(history)

  const pending = Promise.withResolvers()
  const lastPass = owner.last_pass
  const progress = { subjects: 17, confirmed: 8 }
  const updated = {
    since: history.since, confirmed: history.confirmed + progress.confirmed, batches: history.batches + 2,
    latest: { confirmed: 5, committed_at: new Date().toISOString() },
    join_support_gains: 2,
    outcomes: [
      { kind: 'claim_created', stage: 'observed', confirmed: 14 },
      { kind: 'claim_joined', stage: 'observed', confirmed: 15 },
      { kind: 'claim_joined', stage: 'consolidated', confirmed: 2 },
      { kind: 'claim_joined', stage: 'crystallized', confirmed: 1 },
      { kind: 'conflict_created', confirmed: 1 },
      { kind: 'conflict_joined', confirmed: 1 },
      { kind: 'fact_excluded', confirmed: 1 },
    ],
  }
  const partial = {
    kind: 'partial', ordinary: 1, source_bound: 0, departures: 1,
    causes: [{ kind: 'writer_changed', keepers: 1 }],
  }
  const work = {
    since: updated.since,
    search: { dispatched: 9, granted: 3, stopped: 2, wait_ms: 720145.25 },
    classify: { dispatched: 11, granted: 4, stopped: 1, wait_ms: 119000 },
    search_reuses: 1,
    search_rejections: { wrong_count: 2, result_limit: 1 },
    withdrawals: { input_committed: 2, read_scope_changed: 1 },
    input_checks: { neighbor: 2, continuity: 1 },
    continuity_checks: { read_unverified: 1, notice_without_proof: 1 },
  }
  const workTable = region.getByRole('table', { name: '검색어 생성과 분류의 호출 및 대기' })
  const workSummary = region.getByRole('group', { name: '검색어 재사용·응답 거절·요청 철회' })
  const workValues = () => workTable.locator('tbody tr').evaluateAll(rows =>
    rows.map(row => Array.from(row.querySelectorAll('data'), cell => Number(cell.value))))
  const totals = () => workSummary.locator('data').evaluateAll(items => items.map(item => Number(item.value)))
  const workToggle = workSummary.getByRole('button')
  const retired = region.getByRole('list', { name: '철회 사유' })
  assert.equal(await workTable.count(), 0)
  const slot = 'curator-' + 'measured-candidate-'.repeat(5) + size
  await refresh.focus()
  const point = await center()
  owner = pending.promise
  try {
    await page.keyboard.press('Enter')
    await region.locator('[aria-busy="true"]').waitFor()
    assert(await onTarget(point))
    assert.equal(await region.locator('time, data').count(), 0)
    await page.keyboard.press('Space')
  } finally {
    pending.resolve({
      pending: true, set_aside: 0, last_pass: lastPass,
      assignment_history: updated,
      work_history: work,
      current_progress: progress,
      current_inventory: partial,
      activity: { kind: 'walking_lane', since: new Date().toISOString(), facts: 2,
        stage: { kind: 'http', slot_id: slot }, visit: { kind: 'classify', other_sources: 7,
          coverage: { original_only: 1, omitted_neighbors: 0,
            search_depths: [{ per_query: 1, subjects: 1, with_more: 1 },
              { per_query: 5, subjects: 1, with_more: 0 }],
            search_problems: ['invalid_plan', 'http_429'] } } },
    })
  }
  await idSummary.waitFor()
  assert.equal(await subjects(), 2)
  assert.equal(await revisit.count(), 0)
  const searchProblems = region.getByRole('list', { name: '이번 분류에서 원문만 검색한 이유' })
  assert.equal(await searchProblems.getByRole('listitem').count(), 2)
  assert.deepEqual(await values('이번 정리'), [progress.subjects, progress.confirmed])
  assert.deepEqual(await values('누적 분류'), recorded(updated))
  assert.deepEqual(await support(), [18, updated.join_support_gains])
  await checkSummary(32, 3, true)
  await checkOutcomes(updated)
  const observedWalk = w => [w.dispatched, w.wait_ms, w.granted, w.stopped]
  assert.deepEqual(await workValues(), [observedWalk(work.search), observedWalk(work.classify)])
  assert.deepEqual(await totals(), [work.search_reuses, 3, 3])
  const rejections = region.getByRole('list', { name: '검색 응답 거절 사유' })
  assert.equal(await rejections.count(), 0)
  assert.equal(await retired.count(), 0)
  assert.deepEqual(await values('직전 정리'), [disabled.subjects, disabled.confirmed])
  assert.deepEqual(await values('비교 자료'), [7, 1])
  assert.deepEqual(await values('이번 수집'), [1, 1, 1])
  assert(await retention('이번 수집').isVisible())
  assert.deepEqual(await values('직전 수집'), previous)
  assert.deepEqual(await recordTimes(), [history.since, updated.latest.committed_at])
  assert.equal(await region.getByRole('status').count(), 2)
  assert(await onTarget(point))
  assert(await fits())
  await capture(page, size + '-memory-jobs-active')
  await toggle.evaluate(node => node.focus({ preventScroll: true }))
  await page.keyboard.press('Space')
  await breakdown.waitFor({ state: 'detached' })
  await checkSummary(32, 3, false)
  await workToggle.evaluate(node => node.focus({ preventScroll: true }))
  await page.keyboard.press('Enter')
  await retired.waitFor()
  const rejected = () => rejections.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value)))
  assert.deepEqual(await rejected(), [2, 1])
  assert.deepEqual(await retired.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value))), [2, 1])
  const interrupted = region.getByRole('list', { name: '저장 이력 확인 실패' })
  assert.deepEqual(await interrupted.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value))), [1, 1])
  assert(await fits())
  await capture(page, size + '-memory-jobs-work')
  await page.keyboard.press('Space')
  await retired.waitFor({ state: 'detached' })
  assert.equal(await rejections.count(), 0)
  const depthSummary = row('비교 자료').locator('summary')
  const depthTable = region.getByRole('table', { name: '이번 분류 검색 범위' })
  assert(await depthTable.isHidden())
  assert.deepEqual(await depthSummary.locator('data').evaluateAll(nodes => nodes.map(n => Number(n.value))), [2, 1])
  await depthSummary.evaluate(node => node.focus({ preventScroll: true }))
  await page.keyboard.press('Enter')
  await depthTable.waitFor()
  assert.deepEqual(await depthTable.locator('tbody tr').evaluateAll(rows =>
    rows.map(row => Array.from(row.querySelectorAll('data'), cell => Number(cell.value)))), [[1, 1, 1], [5, 1, 0]])
  assert(await fits())
  // On phones the detail follows the entire history. Return to the
  // original viewport for the refresh button's focus and hit test.
  const restore = await depthTable.evaluateHandle(table => {
    const positions = []
    for (let el = table.parentElement; el; el = el.parentElement) positions.push([el, el.scrollTop])
    table.scrollIntoView({ block: 'center', behavior: 'instant' })
    return () => { for (const [el, y] of positions) el.scrollTop = y }
  })
  await capture(page, size + '-memory-jobs-depth')
  await restore.evaluate(reset => reset())
  await restore.dispose()
  await page.keyboard.press('Space')
  await depthTable.waitFor({ state: 'hidden' })
  await showIds([slot], true)

  // A stage notice asks the status again, without a map or writer read.
  const ids = ['candidate-a', slot]
  const atStart = {
    queues: [{ slot_ids: ids, active: 3, max_slots: 3, already_waiting: 12,
      queue_class: 'background', same_class: 5, priority_run_limit: null }],
    held: 2, postponed: 1,
  }
  const next = { subjects: 11, confirmed: 0 }
  const after = {
    ...work, classify: { ...work.classify, dispatched: work.classify.dispatched + 1 },
    search_rejections: { ...work.search_rejections, repeated_subject: 1 },
    withdrawals: { input_committed: 3, read_scope_changed: 1, future_reason: 1 },
    input_checks: { neighbor: 3, conflict: 1, continuity: 2 },
    continuity_checks: { ...work.continuity_checks, read_outside_chain: 1 },
  }
  owner = {
    pending: false, set_aside: 0,
    current_progress: next,
    assignment_history: updated,
    work_history: after,
    last_pass: { ...lastPass, progress, inventory: partial, ended_at: new Date().toISOString(),
      outcome: { kind: 'ended', classification: {
        kind: 'withdrawn', reason: 'input_committed', input_checks: ['neighbor', 'conflict', 'continuity'],
        continuity_checks: ['read_outside_chain'],
      } } },
    current_inventory: { kind: 'collected' },
    activity: { kind: 'walking_lane', since: new Date().toISOString(), facts: 2,
      visit: { kind: 'search' }, stage: { kind: 'waiting_for_slot', at_start: atStart } },
  }
  notify({ dataset: 'dashboard_observation', topic: 'memory_curator', scope: 'workspace' })
  const queues = region.getByRole('list', { name: '대기 직전의 실행 대기열' })
  await queues.waitFor()
  assert.equal(await subjects(), 2)
  assert.equal(await depthSummary.count(), 0)
  assert.equal(await searchProblems.count(), 0)
  assert.equal(await queues.getByRole('listitem').count(), 1)
  const reasons = region.getByRole('list', { name: '직전 요청을 거둔 이유' })
  assert.equal(await reasons.getByRole('listitem').count(), 3)
  const continuity = region.getByRole('list', { name: '저장 이력을 확인하지 못한 이유' })
  assert.equal(await continuity.getByRole('listitem').count(), 1)
  assert.deepEqual(await values('이번 정리'), [next.subjects, next.confirmed])
  assert.deepEqual(await workValues(), [observedWalk(work.search), observedWalk(after.classify)])
  assert.deepEqual(await totals(), [work.search_reuses, 4, 5])
  assert.deepEqual(await values('누적 분류'), recorded(updated))
  await checkSummary(32, 3, false)
  assert.deepEqual(await values('직전 정리'), [progress.subjects, progress.confirmed])
  assert.deepEqual(await values('대기 직전'), [3, 3, 12, 5, 2, 1])
  assert.deepEqual(await values('직전 수집'), [1, 1, 1])
  assert(await retention('직전 수집').isVisible())
  assert.equal(await retention('이번 수집').count(), 0)
  const [recordBox, detailBox] = await Promise.all([
    report.boundingBox(), region.locator('dl[aria-label="공유 기억 정리 상세"]').boundingBox(),
  ])
  if (size === 'phone') assert(recordBox.y + recordBox.height <= detailBox.y)
  else assert(recordBox.x + recordBox.width <= detailBox.x)
  assert.deepEqual(await recordTimes(), [history.since, updated.latest.committed_at])
  assert.equal(await region.getByRole('status').count(), 1)
  assert.equal(await region.locator('.kn-notice--warn').count(), 0)
  assert(await fits())
  assert(await onTarget(point))
  await capture(page, size + '-memory-jobs-waiting')
  await showIds(ids, false)

  owner = { phase: 'reading' }
  notify({ dataset: 'dashboard_observation', topic: 'memory_curator', scope: 'workspace' })
  await report.waitFor({ state: 'detached' })
  await region.getByRole('status').waitFor()
  assert.equal(await region.locator('details, dl, code, time, data').count(), 0)
  assert.equal(await breakdown.count(), 0)
  assert.equal(await supportChange.count(), 0)
  assert.equal(await workTable.count(), 0)
  assert.equal(await workSummary.count(), 0)
  assert.equal(await queues.count(), 0)
  assert.equal(await searchProblems.count(), 0)
  assert.equal(await reasons.count(), 0)
  assert.equal(await continuity.count(), 0)
  assert.deepEqual(requests, ['GET', 'GET', 'GET', 'GET'])
  assert.deepEqual(reads, ['current', 'writers'])
  assert(await onTarget(point))

  // A member may read both jobs. No admin link or recovery control is
  // offered even when the writer itself still reports a possible action.
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/auth/whoami', async route => {
    const response = await route.fetch()
    await route.fulfill({ response, json: { ...await response.json(), role: 'worker' } })
  })
  await page.reload()
  await region.getByRole('status').waitFor()
  await writers.locator('tbody tr').first().waitFor()
  assert.equal(await region.locator('a, code, time, data, dl').count(), 0)
  assert.equal(await writers.locator('tbody button').count(), 0)
  assert.equal(await model(writers, 'librarian_memory').count(), 0)
  assert.deepEqual(writes, [])
  assert.deepEqual(requests, ['GET', 'GET', 'GET', 'GET', 'GET'])
  assert.deepEqual(reads, ['current', 'writers', 'writers'])
  await capture(page, size + '-memory-jobs-member')
  console.info(size, 'Memory jobs', { requests, reads, writes, focusRetained: true, memberControls: false })

  // The Curator remains on the detailed view when the map is unavailable.
  // A change of period must replace the one accessible chronology there.
  const dock = '서쪽 부두 수리를 시작했습니다.'
  const change = '공사를 마치고 부두를 다시 열었습니다.'
  const ago = days => new Date(Date.parse(ended) - days * 86_400_000).toISOString()
  const log = fakeWorldLog([
    claimChange({ at: ago(12), seq: 1, claimId: 'pier', kind: 'ADDED', claim: dock }),
    claimChange({ at: started, seq: 2, claimId: 'pier', revision: 2, claim: change, previousClaim: dock }),
  ], ended)
  const periods = []
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const query = parseGraphqlRequest(req.url(), { body: req.postData() })
    if (query?.op === 'WorldMemoryDiffReadsQuery') {
      periods.push(query.vars.window)
      if (query.vars.window !== 'WINDOW_7D') {
        // A production Relay request can carry just the document id.
        // Execute the corresponding compiled document with its actual variables.
        const body = JSON.stringify({ operationName: query.op, query: diff.params.text, variables: query.vars })
        return route.fulfill({ json: await log.answer(req.url(), { body }).json() })
      }
    } else if (query?.op !== 'MemoryTabWorldMemoryQuery') return route.fallback()
    return route.fulfill({ status: 503, json: { error: 'store unavailable' } })
  })
  await page.goto(origin + '/dashboard/?win=24h#' + MEMORY_RELATIONS_PATH)
  const period = page.getByRole('radiogroup', { name: '바뀐 기억 기간' })
  const timeline = page.getByRole('region', { name: '공유 기억 연대기', exact: true })
  const entry = name => timeline.getByRole('heading', { level: 6, name, exact: true })
  await entry(change).waitFor()
  assert.equal(await timeline.count(), 1)
  assert.equal(await entry(dock).count(), 0)
  await period.getByRole('radio', { name: '7일', exact: true }).click()
  const failed = timeline.getByRole('status').filter({ hasText: '변경 기록을 불러오지 못했습니다' })
  await failed.waitFor()
  assert.equal(await timeline.count(), 1)
  assert.equal(await entry(change).count(), 0)
  await capture(page, size + '-memory-period-failed')
  await period.getByRole('radio', { name: '30일', exact: true }).click()
  await entry(dock).waitFor()
  assert.equal(await timeline.count(), 1)
  assert(await entry(change).isVisible())
  assert.equal(await failed.count(), 0)
  assert.deepEqual(log.faults, [])
  assert.deepEqual(writes, [])
  await capture(page, size + '-memory-period-recovered')
  console.info(size, 'One chronology across failure and recovery', { periods, writes })
}
