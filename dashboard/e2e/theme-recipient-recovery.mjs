// A single stored cable delivers one event to two Keepers. The older turn
// exists only on the next page. All operations stay inside this context.
import assert from 'node:assert/strict'
import { inJack, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { resizeDashboard } from './theme-inspection.mjs'

export async function checkRecipientRecovery({ page, origin, size, capture }) {
  const names = ['dawn', 'mist']
  const group = {
    id: 'builders', name: '검토팀', description: '', instructions: '', goals: [], requiredIdentities: [],
    members: names.map(name => ({ name, status: 'IDLE' })), outJacks: [], checks: [],
    checkRuns: { __typename: 'PatchbayCheckRunsListing', unreadableRows: 0, endVerified: true, runs: [] },
  }
  const at = 1782522100
  const eventRef = 'a'.repeat(64)
  const patch = {
    ...createEmptyPatch('together', '두 명에게 같은 제출 전달'), enabled: true,
    authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
    selfRunningLoop: null, outsideText: [], mounted: [], bays: [], judges: [], revision: 'b'.repeat(64),
    cables: [{
      id: 'review', fromJack: outJack('domain:tasks', 'task_submitted'), toJack: inJack('group:builders', 'broadcast'),
      wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, judge: null, review: null,
      fromJackProduced: true, lastSubjectKey: 'group-case', lastFiredAt: at,
      passage: { waiting: null, undelivered: [], recentDeliveries: [] },
    }],
  }
  const attempts = names.map((name, index) => ({
    turnRef: name + '#7', openedAt: at + 1, closedAt: at + 8 + 14 * index,
    callsUntil: at + 9 + 14 * index, outcome: 'COMPLETED',
  }))
  const reads = []
  const calls = []
  const approvals = []
  let fail = false
  await page.route(url => url.origin === origin && /^\/api\/v1\/keepers\/[^/]+\/tool-calls$/.test(url.pathname), route => {
    const url = new URL(route.request().url())
    const ref = url.searchParams.get('turn_ref')
    if (!ref) return route.fallback()
    const index = attempts.findIndex(t => t.turnRef === ref)
    const keeper = names[index]
    const turn = attempts[index]
    assert.ok(keeper && url.pathname === '/api/v1/keepers/' + keeper + '/tool-calls')
    calls.push(keeper)
    return route.fulfill({ json: {
      keeper, count: 1, health: 'ok',
      window: { scope: 'turn', from: turn.openedAt, until: turn.callsUntil, truncated: false, clock_reversed: false },
      entries: [{ keeper, record_kind: 'tool_call', tool: 'lookup_' + keeper, ts: at + 4, outcome: 'succeeded' }],
    } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    if (op === 'PatchbayRelayQuery') {
      const response = await route.fetch()
      const json = await response.json()
      Object.assign(json.data.patchbay, { groups: [group], patches: [{ ...patch, toml: renderPatchToml(patch), layout: null }] })
      return route.fulfill({ response, json })
    }
    const answer = data => route.fulfill({ json: { data } })
    if (op === 'PatchbayCablePassagesQuery') {
      reads.push(vars)
      if (fail) return route.fulfill({ status: 503, json: { message: '일시적으로 조회할 수 없습니다.' } })
      const older = vars.earlier?.before === 'more'
      return answer({ patchbayCablePassages: {
        __typename: 'PatchbayCablePassageLines', pinnedKeeperReadable: false, total: 2,
        currentCursor: 'same-page', nextCursor: null, waiting: null, unreadQueues: [],
        newest: names.map((keeperName, index) => {
          const outside = index === 0 && !older
          return {
            at, keeperName, eventRef, subjectKey: 'group-case', channelId: null, verificationId: null,
            outcome: 'DELIVERED', undelivered: null, refusalDetail: null, inQueue: false,
            turnHistory: !vars.historyForEvent || (older && index !== 0) ? null : {
              boundary: outside ? 'WINDOW_LIMIT' : 'LOG_START', waitCoverage: outside ? 'EARLIER_NEEDED' : 'REACHED_DELIVERY',
              runningSince: null, runningRef: null, queueSample: null, before: outside ? 'more' : null,
              attempts: outside ? [] : [attempts[index]], overlaps: [],
            },
          }
        }),
      } })
    }
    if (op === 'PatchbayTurnApprovalsQuery') {
      approvals.push(vars.turn.keeperName)
      return answer({ dashboardGate: {
        approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [] },
        recentResolved: { __typename: 'DashboardGateRecentResolvedReady', items: [],
          page: { windowMinutes: 10080, truncated: false, scanExhausted: false } },
      } })
    }
    return route.fallback()
  })
  await page.getByTestId('lanes-view-patchbay').click()
  const start = page.getByRole('region', { name: 'Keeper 실행 순서' }).getByRole('button', { name: '기록으로 따라가기' })
  await start.waitFor()
  if (size === 'phone') await resizeDashboard(page, { width: 320, height: 720 })
  await start.click()
  const log = page.getByTestId('pb-cable-passages')
  await log.getByRole('button', { name: 'group-case' }).first().click()
  const trace = log.getByRole('region', { name: '실행 기록' })
  const picker = trace.getByRole('combobox', { name: '전달 기록' })
  const paused = log.getByRole('button', { name: '최신 턴부터 다시 추적' })
  const results = trace.getByRole('list', { name: '승인과 도구의 시간순 기록' })
  const result = name => results.getByText('lookup_' + name, { exact: true })
  const show = async filename => {
    await log.locator('.pb-passage-selection').evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
    assert.ok(await trace.evaluate(node => node.scrollWidth <= node.clientWidth + 1))
    await capture(page, size + '-run-' + filename)
  }
  await trace.getByRole('button', { name: '이전 턴 더 찾기' }).click()
  await result('dawn').waitFor()
  assert.deepEqual(reads.at(-1).earlier, { keeperName: 'dawn', before: 'more' })
  fail = true
  await picker.focus()
  await picker.selectOption('1')
  await log.locator('.pb-passage-selection').getByRole('alert').waitFor()
  assert.ok(await picker.evaluate(node => document.activeElement === node))
  assert.equal(await picker.inputValue(), '1')
  assert.equal(await results.count(), 0)
  assert.deepEqual([calls, approvals], [['dawn'], ['dawn']])
  assert.equal(await paused.getAttribute('aria-pressed'), 'false')
  await show('recipient-retry')
  fail = false
  await log.getByTestId('pb-cable-passages-reread').click()
  await result('mist').waitFor()
  assert.equal(await result('dawn').count(), 0)
  assert.equal(await paused.getAttribute('aria-pressed'), 'false')
  await picker.focus()
  await picker.selectOption('0')
  await result('dawn').waitFor()
  assert.ok(await picker.evaluate(node => document.activeElement === node))
  assert.equal(await result('mist').count(), 0)
  assert.equal(reads.filter(r => r.earlier).length, 1)
  assert.ok(reads.slice(1).every(r => r.page.cursor === 'same-page' && r.historyForEvent === eventRef))
  assert.deepEqual(calls, ['dawn', 'mist', 'dawn'])
  assert.deepEqual(approvals, calls)
  await show('recipient-back')

  fail = true
  await picker.selectOption('1')
  await log.locator('.pb-passage-selection').getByRole('alert').waitFor()
  await log.getByRole('button', { name: '전체 기록 보기' }).click()
  await picker.waitFor({ state: 'detached' })
  await log.getByRole('alert').waitFor()
  assert.equal(await log.getByRole('button', { name: 'group-case' }).count(), 2)
  fail = false
  await log.getByTestId('pb-cable-passages-reread').click()
  await log.getByRole('button', { name: 'group-case' }).first().waitFor()
  assert.equal(await log.getByRole('alert').count(), 0)
  assert.equal(reads.at(-1).historyForEvent ?? null, null)
  assert.deepEqual(calls, ['dawn', 'mist', 'dawn'])
  assert.deepEqual(approvals, calls)

  // Following the records left this connection selected.
  const settings = page.getByRole('complementary', { name: '선택한 연결' })
  await settings.getByRole('button', { name: '이 연결 편집' }).click()
  const members = settings.getByRole('group', { name: '받을 구성원' })
  await members.getByRole('checkbox', { name: 'mist' }).check()
  assert.equal(await members.getByRole('checkbox', { name: 'dawn' }).isChecked(), false)
  await page.getByTestId('pb-draft-bar').getByText('받을 구성원').waitFor()
  await settings.locator('.pb-cable-receiving').getByText('mist').waitFor()
  await members.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert.ok(await members.evaluate(node => node.scrollWidth <= node.clientWidth + 1), 'The member choices overflow their card')
  await capture(page, size + '-run-recipient-members')
}
