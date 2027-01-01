// A targeted journey using the preview's isolated workspace and no analytics account.
import assert from 'node:assert/strict'
import { entityPath, ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { goalToolResult } from '../src/test-support/goal-tool.ts'
import { quantityGoal, reported, revision } from '../src/test-support/goal-measurement.ts'

export async function checkGoalMeasurement({ page, origin, size, capture }) {
  let goal = quantityGoal('DAU')
  const calls = []
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    if (parseGraphqlRequest(req.url(), { body: req.postData() })?.op !== 'GoalsTabGoalsQuery') return route.fallback()
    return route.fulfill({ json: { data: { goals: { __typename: 'GoalsSnapshot', goals: [goal] } } } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/mcp', route => {
    const { id, params } = route.request().postDataJSON()
    if (params?.name !== 'masc_goal_measure') return route.fallback()
    calls.push(params.arguments)
    const { window, evidence } = params.arguments
    const record = { ...reported({ __typename: 'EvidenceNote', reference: evidence, text: 'Aggregate' }),
      observedValue: 'DAU · 0 · [2026-12-01T00:00:00Z, 2026-12-02T00:00:00Z) · Reader report / All readers' }
    goal = quantityGoal('DAU', record)
    const receipt = {
      status: 'ok', measurement_status: 'reported_only', completion_effect: 'unchanged',
      goal_at_recording: { id: 'g', criterion_revision: revision, phase: 'executing' },
      measurement: { goal_id: 'g', criterion_revision: revision, id: 'row', actor: 'keeper-a',
        recorded_at: record.recordedAt, window, evidence },
    }
    return route.fulfill({ json: { jsonrpc: '2.0', id,
      result: goalToolResult('masc_goal_measure', receipt) } })
  })
  await page.goto(origin + '/dashboard/#' + entityPath(ROUTE.workGoals, 'g'))
  await page.getByText('측정값 기록', { exact: true }).click()
  const mode = page.getByRole('combobox', { name: '기록 방식', exact: true })
  await mode.selectOption('value')
  await page.getByLabel('시작 시각 (UTC, 포함)').fill('2026-12-01T00:00')
  await page.getByLabel('종료 시각 (UTC, 제외)').fill('2026-12-02T00:00')
  await page.getByLabel('데이터 출처').fill('Reader report')
  await page.getByLabel('집계 범위').fill('All readers')
  await page.getByRole('textbox', { name: '근거 메모', exact: true }).fill('Aggregate')
  const save = page.getByRole('button', { name: '측정값 저장' })
  assert(await save.isDisabled())
  await page.getByLabel('측정값 (DAU)').fill('0')
  await save.scrollIntoViewIfNeeded()
  await capture(page, size + '-goal-window')
  await save.click()
  await page.getByTestId('goal-latest-measurement').getByText(/DAU · 0/).waitFor()
  assert.deepEqual(calls, [{
    goal_id: 'g', criterion_revision: revision, evidence: 'note:Aggregate',
    expected_workspace: { base_path: '/preview', masc_root: '/preview/.masc' },
    window: { unit: 'DAU', source: 'Reader report', scope: 'All readers',
      start_at: '2026-12-01T00:00:00Z', end_at: '2026-12-02T00:00:00Z', value: 0 },
  }])
  assert.equal(await mode.inputValue(), 'text')
  await capture(page, size + '-goal-reported')
}
