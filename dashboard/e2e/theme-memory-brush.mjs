import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import periodRead from '../src/__generated__/WorldMemoryDiffReadsQuery.graphql.ts'
import worldRead from '../src/__generated__/MemoryTabWorldMemoryQuery.graphql.ts'
import { MEMORY_JOB_PATH, ROUTE, modelJobPath } from '../src/routes/paths.ts'
import { graphqlText, parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { memoryActAnswer } from '../src/test-support/memory-act.ts'
import { claimChange, fakeWorldLog } from '../src/test-support/world-log-graphql.ts'
import { worldMemoryGraphqlBody } from '../src/test-support/world-memory-graphql.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'

function memoryLog() {
  const changes = [
    ['09:10', '모임 장소는 도서관입니다.'],
    ['10:20', '금요일에는 회의가 없습니다.'],
    ['11:45', '회의록은 모두가 읽을 수 있습니다.'],
    ['11:50', '이전 장소 안내를 철회했습니다.'],
  ].map(([clock, claim], index) => claimChange({
    at: '2026-12-01T' + clock + ':00Z', seq: index + 1, actor: 'mist', claim, claimId: 'c' + index,
    kind: index === 3 ? 'RETRACTED' : 'ADDED', summary: index === 3 ? '철회' : '추가',
  }))
  const log = fakeWorldLog(changes, '2026-12-02T08:00:00Z')
  const third = changes[2]
  // A schema-level reply with a missing time. Selecting the period on the server is a separate test.
  log.recordedAt = change => change.seq === third.seq ? null : change.recordedAt
  const claims = changes.filter(change => change.kind === 'ADDED').map(({ claimId, claim }) =>
    ({ claimId, claim, supportingKeepers: ['mist'] }))
  return { log, claims }
}

async function readEntries(entries) {
  return entries.evaluateAll(rows => rows.map(row => {
    const summary = row.querySelector('summary')
    const bounds = summary.getBoundingClientRect()
    return {
      number: row.querySelector('.kn-sub-id').textContent,
      dateTime: row.querySelector('time')?.dateTime ?? null, open: row.open,
      left: bounds.left, right: bounds.right, width: bounds.width, height: bounds.height,
      overflow: summary.scrollWidth - summary.clientWidth,
    }
  }))
}

export async function checkMemoryBrush({ page, origin, size, directory, capture }) {
  const { log, claims } = memoryLog()
  const recovery = { posts: [], refreshed: false }
  const measurements = { size, viewport: page.viewportSize(), requests: [], states: [], recovery }
  const endpoint = new URL('/api/v1/keepers/mist/memory/act', origin).href
  const refusal = Promise.withResolvers()
  let resumed = false
  await page.route(endpoint, async route => {
    const request = route.request()
    const body = request.postDataJSON()
    recovery.posts.push({ method: request.method(), body })
    if (recovery.posts.length === 1) {
      await refusal.promise
      return route.fulfill({ status: 409, json: {
        ok: false, keeper: 'mist', action: 'resume', code: 'nothing_to_resume',
      } })
    }
    resumed = true
    return route.fulfill({ json: memoryActAnswer(request.url(), body, { store: 'open' }) })
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const request = route.request()
    const init = { body: request.postData() }
    const query = parseGraphqlRequest(request.url(), init)
    if (query?.op === worldRead.params.name) {
      if (resumed) recovery.refreshed = true
      return route.fulfill({ json: worldMemoryGraphqlBody({
        claims,
        writers: {
          errorCount: resumed ? 0 : 1, warnCount: 0,
          keepers: [{ keeper: 'mist', state: resumed ? 'IDLE' : 'STOPPED', stopReason: null,
            availableActs: resumed ? [] : ['RESUME'], snapshotFile: null }],
        },
      }) })
    }
    if (query?.op !== periodRead.params.name) return route.fallback()
    const body = JSON.stringify({
      operationName: query.op, variables: query.vars, query: graphqlText(request.url(), init) ?? periodRead.params.text,
    })
    const response = await log.answer(request.url(), { body }).json()
    measurements.requests.push({ variables: query.vars, faults: log.faults.slice(),
      times: response.data?.worldMemoryDiff.changes.map(({ recordedAt }) => recordedAt) })
    return route.fulfill({ json: response })
  })
  try {
    await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeMemory)
    await page.getByRole('button', { name: '관계와 상세', exact: true }).click()
    await page.getByTestId('mg-tab-categories').click()
    await page.getByRole('tab', { name: /^바뀐 기억/ }).click()
    const changes = page.getByRole('region', { name: '시간별 기억 변화' })
    const entries = changes.getByTestId('memory-diff-entry')
    const third = entries.filter({ hasText: claims[2].claim })
    const first = entries.filter({ hasText: claims[0].claim })
    await third.locator('summary').click()
    await third.locator('.mg-diff-text').waitFor()
    await page.evaluate(() => document.fonts.ready.then(() => undefined))
    const record = async (stage, numbers) => {
      await changes.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
      await capture(page, size + '-memory-' + stage)
      const rows = await readEntries(entries)
      const pageOverflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
      const status = await changes.getByRole('status').allInnerTexts()
      measurements.states.push({ stage, rows, pageOverflow, status })
      assert.deepEqual(rows.map(row => row.number), numbers)
      const unknown = rows.find(row => row.number === '#3')
      assert.equal(unknown.dateTime, null)
      assert(unknown.open)
      assert(rows.every(row => row.number === '#3' || row.dateTime !== null))
      assert(rows.every(row => row.width > 0 && row.height > 0))
    }
    await record('before', ['#1', '#2', '#3'])
    const over = page.locator('.uplot-host').filter({ has: page.getByRole('heading', { name: /기억이 늘고 준 흐름/ }) }).locator('.u-over')
    await over.waitFor()
    await over.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    const bounds = await over.boundingBox()
    assert(bounds && bounds.width > 0 && bounds.height > 0)
    const y = bounds.y + bounds.height / 2
    const from = bounds.x + bounds.width * 0.42
    const to = bounds.x + bounds.width * 0.58
    measurements.drag = { bounds, from, to, y }
    await page.mouse.move(from, y)
    await page.mouse.down()
    await page.mouse.move(to, y, { steps: 8 })
    await page.mouse.up()
    await page.getByTestId('uplot-brush-active').waitFor()
    await first.waitFor({ state: 'detached' })
    await capture(page, size + '-memory-chart')
    await record('selected', ['#2', '#3'])
    const clear = changes.getByRole('button', { name: '필터 해제', exact: true })
    await clear.click()
    await first.waitFor()
    await page.getByTestId('uplot-brush-active').waitFor({ state: 'detached' })
    await record('cleared', ['#1', '#2', '#3'])
    assert.deepEqual(log.faults, [])
    assert(measurements.requests.length > 0)
    assert(measurements.requests.every(r => r.times[2] === null))
    assert(measurements.states.every(s => s.pageOverflow === 0))
    assert(measurements.states.every(s => s.rows.every(row => row.overflow === 0)))
    // Follow links from the failing Keeper to its job, the model settings, then the preset editor.
    measurements.links = []
    const follow = async (link, target, ready, label) => {
      await link.click()
      await ready.waitFor()
      await ready.scrollIntoViewIfNeeded()
      await capture(page, size + '-memory-' + label)
      const reached = await page.evaluate(() => ({
        hash: location.hash, pageOverflow: document.documentElement.scrollWidth - innerWidth,
      }))
      measurements.links.push({ label, target, ...reached })
      assert.equal(reached.hash, '#' + target)
      assert.equal(reached.pageOverflow, 0)
    }
    const jobs = page.getByRole('region', { name: '기억 정리' })
    const model = modelJobPath('librarian_memory')
    const presetAddress = settingsPagePath('presets')
    const presets = page.locator('.mdl-head a[href="#' + presetAddress + '"]')
    await follow(page.locator('.kn-notice a[href="#' + MEMORY_JOB_PATH + '"]'), MEMORY_JOB_PATH,
      jobs.getByText('mist', { exact: true }).first(), 'job')
    assert.equal(await changes.isVisible(), false)
    const resume = jobs.getByRole('button', { name: '다시 시도', exact: true })
    const attempt = { method: 'POST', body: { action: 'resume' } }
    try {
      await Promise.all([
        page.waitForRequest(endpoint),
        resume.evaluate(button => { button.click(); button.click() }),
      ])
      recovery.disabled = await resume.isDisabled()
      assert.equal(recovery.disabled, true)
    } finally {
      refusal.resolve()
    }
    const alert = jobs.getByRole('alert')
    await alert.waitFor()
    assert.deepEqual(recovery.posts, [attempt])
    assert(await resume.isEnabled())
    recovery.refusal = await alert.innerText()
    assert(recovery.refusal.includes('mist'))
    await capture(page, size + '-memory-refused')
    await resume.click()
    await jobs.getByText('대기', { exact: true }).first().waitFor()
    await resume.waitFor({ state: 'detached' })
    await alert.waitFor({ state: 'detached' })
    assert.deepEqual(recovery.posts, [attempt, attempt])
    assert(recovery.refreshed)
    recovery.pageOverflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    assert.equal(recovery.pageOverflow, 0)
    await capture(page, size + '-memory-resumed')
    console.info('Measured memory recovery', size, JSON.stringify(recovery))
    await follow(jobs.locator('a[href="#' + model + '"]'), model, presets, 'model')
    await follow(presets, presetAddress,
      page.getByTestId('settings-presets').getByTestId('preset-filter-input'), 'presets')
    console.info('Measured job and preset navigation', JSON.stringify(measurements.links))
    assert.deepEqual(recovery.posts, [attempt, attempt])
    console.info('Measured memory selection', JSON.stringify(measurements))
  } finally {
    refusal.resolve()
    await writeFile(join(directory, size + '-memory.json'), JSON.stringify(measurements, null, 2))
  }
}
