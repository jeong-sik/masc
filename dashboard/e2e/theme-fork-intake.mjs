import assert from 'node:assert/strict'
import { observerHeaders } from '../fixtures/observer/headers.ts'

export async function forkIntakeFixture(page, origin, keeper, parent) {
  const instance = observerHeaders['x-masc-sse-instance-id']
  const reads = []
  await page.route(url => url.origin === origin && url.pathname === `/api/v1/keepers/${keeper}/forks`, route => {
    const request = route.request()
    const params = new URL(request.url()).searchParams
    if (params.get('view') !== 'parent') return route.fallback()
    assert.equal(request.method(), 'GET')
    assert.equal(params.get('turn_ref'), parent)
    assert.equal(request.headers()['x-masc-sse-instance-id'], instance)
    reads.push(params.get('turn_ref'))
    const job = { ticket: '8', phase: 'joined', result: 'proposed', created_at: 1782522102, claim_count: 1,
      last_claim_at: 1782522104, settled_at: 1782522118, joined_at: 1782522118.5 }
    return route.fulfill({ headers: { 'x-masc-sse-instance-id': instance }, json: {
      schema: 'masc.keeper-turn-forks.v1', keeper, turn_ref: parent, journal: 'present', turn_log: 'complete',
      rows: [
        { ...job, first_opening: { turn: '11', at: 1782522152.5 }, observed_turns: 1 },
        { ...job, ticket: '7', first_opening: null, observed_turns: 0 },
      ], next_before: null,
    } })
  })
  const access = vars => {
    assert.equal(vars.keeper, keeper)
    return { keepers: { observerInstanceId: instance, members: [
      { name: keeper, observation: { __typename: 'KeeperRosterReady', ownership: { kind: 'OPERATOR' } } },
    ] } }
  }
  const verify = async ({ swarm, capture, size, reveal }) => {
    assert.deepEqual(reads, [])
    const started = Date.now()
    await swarm.getByRole('button', { name: /운영 Keeper Fork 보기/ }).click()
    const report = swarm.getByRole('region', { name: 'Fork 요청부터 수신까지' })
    await report.getByText('합류 후 34초').waitFor()
    await report.getByText('수신 미확인').waitFor()
    assert.deepEqual(reads, [parent])
    assert.ok(await report.evaluate(el => el.scrollWidth <= el.clientWidth))
    const rows = await report.getByRole('list', { name: /분기 \d+ 진행 순서/ }).evaluateAll(lists =>
      lists.map(list => [...list.children].map(stage => stage.getBoundingClientRect().toJSON())))
    assert.equal(rows.length, 2)
    for (const stages of rows) {
      assert.equal(stages.length, 5)
      const inOrder = stages.every((box, i) => box.width > 0 && box.height > 0 &&
        (i === 0 || box.left >= stages[i - 1].right || box.top >= stages[i - 1].bottom))
      assert.ok(inOrder, 'Fork stages are visible in order without overlap')
    }
    const receipt = report.getByRole('button', { name: /#11/ })
    assert.equal(await receipt.count(), 1)
    await receipt.click({ trial: true })
    console.info('Patchbay fork intake', size, 'open to actionable receipt', Date.now() - started, 'ms')
    await reveal(report)
    await capture(page, size + '-run-forks')
    await swarm.getByRole('button', { name: /운영 Keeper Fork 접기/ }).click()
    await report.waitFor({ state: 'detached' })
  }
  return { access, verify }
}
