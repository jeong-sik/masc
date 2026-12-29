// Navigate from the actual reader. The two job reads and notices use the
// gallery's local server. There is no model call or workspace mutation.
import assert from 'node:assert/strict'
import { MEMORY_JOB_PATH, modelJobPath, ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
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
  const gaps = { kind: 'partial', ordinary: 2, source_bound: 1, departures: 3 }
  let owner = {
    pending: false, set_aside: 0, observation_retry: true, activity: { kind: 'waiting' },
    last_pass: { started_at: started, ended_at: ended, inventory: gaps,
      outcome: { kind: 'ended', classification: { kind: 'drained' } } },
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
        errorCount: 1, warnCount: 0,
        keepers: [{ keeper: 'dawn', state: 'STOPPED', stopReason: null, availableActs: ['RESUME'], snapshotFile: null }],
      } : null,
    }) })
  })

  await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === '/api/v1/auth/events' && response.ok()),
    page.goto(origin + '/dashboard/#' + ROUTE.knowledgeMemory),
  ])
  const desk = page.getByRole('region', { name: '공유 기억', exact: true })
  await desk.getByRole('list', { name: '기록 목록' }).waitFor()
  assert.deepEqual(requests, [])
  if (size === 'phone') await desk.getByRole('button', { name: '안내·도구' }).click()
  await desk.locator(`a[href="#${MEMORY_JOB_PATH}"]`).click()
  const region = page.getByRole('region', { name: '공유 기억 정리', exact: true })
  const writers = page.getByRole('region', { name: '기억 정리', exact: true })
  const model = (group, name) => group.locator(`a[href="#${modelJobPath(name)}"]`)
  const refresh = region.getByRole('button')
  const fits = () => region.evaluate(el => el.scrollWidth <= el.clientWidth)
  const center = () => refresh.evaluate(button => {
    const { x, y, width, height } = button.getBoundingClientRect()
    return [x + width / 2, y + height / 2]
  })
  const onTarget = point => refresh.evaluate((button, [x, y]) =>
    button === document.activeElement && button.contains(document.elementFromPoint(x, y)), point)
  const values = () => region.locator('data').evaluateAll(nodes => nodes.map(node => Number(node.value)))
  await writers.locator('tbody button').waitFor()
  assert(await model(region, 'workspace_memory_curator').isVisible())
  assert(await model(writers, 'librarian_memory').isVisible())
  await region.locator(`time[datetime="${ended}"]`).waitFor()
  await region.locator(`time[datetime="PT${seconds}S"]`).waitFor()
  assert.deepEqual(await values(), [gaps.ordinary, gaps.source_bound, gaps.departures])
  assert(await fits())
  await capture(page, size + '-memory-jobs-partial')

  const pending = Promise.withResolvers()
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
      pending: true, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', since: new Date().toISOString(), facts: 2,
        stage: { kind: 'http', slot_id: slot }, visit: { kind: 'classify', other_sources: 7,
          coverage: { original_only: 1, omitted_neighbors: 0 } } },
    })
  }
  await region.locator('code').waitFor()
  assert.equal(await region.locator('code').textContent(), slot)
  assert.deepEqual(await values(), [2, 7, 1])
  assert(await onTarget(point))
  assert(await fits())
  await capture(page, size + '-memory-jobs-active')

  // A stage notice asks the status again, without a map or writer read.
  owner = { phase: 'reading' }
  notify({ dataset: 'dashboard_observation', topic: 'memory_curator', scope: 'workspace' })
  await region.getByRole('status').waitFor()
  assert.equal(await region.locator('code, time, data').count(), 0)
  assert.deepEqual(requests, ['GET', 'GET', 'GET'])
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
  assert.deepEqual(requests, ['GET', 'GET', 'GET', 'GET'])
  assert.deepEqual(reads, ['current', 'writers', 'writers'])
  await capture(page, size + '-memory-jobs-member')
  console.info(size, 'Memory jobs', { requests, reads, writes, focusRetained: true, memberControls: false })
}
