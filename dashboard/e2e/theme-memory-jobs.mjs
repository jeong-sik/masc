// Navigate from the actual reader. The two job reads and notices use the
// gallery's local server. There is no model call or workspace mutation.
import assert from 'node:assert/strict'
import { MEMORY_JOB_PATH, ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { worldMemoryGraphqlBody } from '../src/test-support/world-memory-graphql.ts'

export async function checkMemoryJobs({ page, origin, size, capture, notify }) {
  const endpoint = '/api/v1/dashboard/workspace-memory-curator'
  const requests = []
  const reads = []
  const ended = new Date().toISOString()
  const gaps = { kind: 'partial', ordinary: 2, source_bound: 1, departures: 3 }
  let owner = {
    pending: false, set_aside: 0, observation_retry: true, activity: { kind: 'waiting' },
    last_pass: { ended_at: ended, inventory: gaps, outcome: { kind: 'ended', classification: { kind: 'drained' } } },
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
        errorCount: 0, warnCount: 0,
        keepers: [{ keeper: 'dawn', state: 'IDLE', stopReason: null, availableActs: [], snapshotFile: null }],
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
  const refresh = region.getByRole('button')
  const fits = () => region.evaluate(el => el.scrollWidth <= el.clientWidth)
  const center = () => refresh.evaluate(button => {
    const { x, y, width, height } = button.getBoundingClientRect()
    return [x + width / 2, y + height / 2]
  })
  const onTarget = point => refresh.evaluate((button, [x, y]) =>
    button === document.activeElement && button.contains(document.elementFromPoint(x, y)), point)
  const values = () => region.locator('data').evaluateAll(nodes => nodes.map(node => Number(node.value)))
  await page.getByRole('region', { name: '기억 정리', exact: true }).locator('tbody tr').first().waitFor()
  await region.locator(`time[datetime="${ended}"]`).waitFor()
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
      pending: false, set_aside: 0, last_pass: null,
      activity: { kind: 'walking_lane', since: new Date().toISOString(), facts: 2,
        stage: { kind: 'http', slot_id: slot }, visit: { kind: 'classify', other_sources: 7,
          coverage: { original_only: 1, omitted_neighbors: 0 } } },
    })
  }
  await region.locator('code').waitFor()
  assert.equal(await region.locator('code').textContent(), slot)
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
  await capture(page, size + '-memory-jobs-phase')
  console.info(size, 'Memory jobs', { requests, reads, focusRetained: true, phaseOnly: true })
}
