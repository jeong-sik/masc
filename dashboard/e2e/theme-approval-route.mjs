// The manual gallery exercises the built rack, local cable editing and the prompt editor.
// The example channel, passages and model IDs are local to this page.
import assert from 'node:assert/strict'
import { forkIntakeFixture } from './theme-fork-intake.mjs'
import { contextFixture } from './theme-turn-context.mjs'
import { inJack, moduleAddrKey, outJack } from '../src/lib/patchbay-address.ts'
import { createEmptyPatch, renderPatchToml } from '../src/patchbay/patchbay-model.ts'
import { patchbayPath } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { toolCallsData, toolCallsRead } from '../src/test-support/tool-calls-graphql.ts'
import { gqlDashboardGateData, gqlDashboardGateHitl, gqlDashboardGateResolvedItem } from '../src/test-support/gate-graphql.ts'
import { fullyVisible, resizeDashboard } from './theme-inspection.mjs'
import { checkJudgeNames } from './theme-legibility.mjs'
import { checkConnectedWireFocus, checkRackThemes, wireContrast } from './theme-rack.mjs'

const keeper = 'dawn'
const channel = { mappingId: 'C0123456789', name: 'sandbox' }
const address = moduleAddrKey({ kind: 'keeper', name: keeper })
const laneId = 'hitl_auto_judge'
const slots = ['example.first-high', 'example.second', 'example.final-review-model-high']
const instruction = '이 요청의 근거를 확인하고 판정합니다.\n\n{{input_speaker}}'
const toolTemplate = '이 패치에서 지정한 기준에 따라 판정합니다.\n\n{{instructions}}'
const own = { id: 'channel-check', instructions: '받는 채널을 확인합니다.', order: null }
const reason = '요청자가 지정한 스레드에 답합니다.'

function prompt(key, effective, templateVariables = []) {
  return {
    id: 'prompt:' + key, key, category: key.split('.')[0], operatorSurface: 'PRIMARY',
    authoringIssues: [], description: key, effective, source: 'FILE', fileValue: effective,
    filePath: 'prompts/example.md', override: null, revision: 'original', templateVariables,
  }
}

export async function checkApprovalRoute({ page, origin, size, capture, choose, notify }) {
  const phone = size === 'phone'
  let invalidMode = phone
  let readCatalog = false
  const passageReads = []
  const gateReads = []
  let stage = 'membership'
  const eventRef = 'a'.repeat(64)
  // A visible reader follows the selected event without an explicit reload.
  // Distinguish a missing notification read from a missing rendered result.
  const changed = async topic => {
    assert.equal(await page.evaluate(() => document.visibilityState), 'visible')
    const reread = page.waitForRequest(req => {
      if (new URL(req.url()).pathname !== '/graphql') return false
      const query = parseGraphqlRequest(req.url(), { body: req.postData() })
      return query?.op === 'PatchbayCablePassagesQuery' && query.vars.historyForEvent === eventRef
    })
    notify({ dataset: 'dashboard_observation', topic, scope: ['keeper', keeper], ts_unix: Date.now() / 1000 })
    await reread
    console.info('Patchbay followed', size, topic, stage)
  }
  const approvalRef = 'c'.repeat(64)
  const turnRef = 'sample#7'
  const other = { event: 'b'.repeat(64), ref: 'sample#12', delivered: 1782522140, opened: 1782522145, closed: 1782522154 }
  const follow = { turnRef: 'sample#9', openedAt: 1782522115, closedAt: 1782522119,
    callsUntil: 1782522120, outcome: 'COMPLETED' }
  const callReads = []
  const fork = await forkIntakeFixture(page, origin, keeper, turnRef)
  const context = await contextFixture(page, origin, keeper, turnRef, other.ref)
  const rule = { keeper, writers: ['stranger', 'linked_person'], ask: ['answers_here', 'posts_elsewhere'] }
  const passage = { waiting: null, undelivered: [], recentDeliveries: [] }
  const patch = {
    ...createEmptyPatch('channel-approval', '채널에서 부르면 답하기'),
    enabled: true, operatorAuthority: true, outsideText: [rule], judges: [own], walks: [],
    mounted: [], bays: [], selfRunningLoop: null, revision: 'a'.repeat(64),
    authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
    cables: [{
      id: 'called', fromJack: outJack(address, 'owner_mention'), toJack: inJack(address, 'inbox'),
      fromJackProduced: true, wake: 'NOW', whenFilter: 'channel:' + channel.mappingId, excludeActor: false,
      gate: null, judge: null, review: null, lastSubjectKey: 'channel-review-sample', lastFiredAt: 1782522101, passage,
    }, {
      id: 'last-reply', fromJack: outJack(address, 'connector_answer'), toJack: inJack(address, 'connector_reply'),
      // Put a silent jack beside a working one in the same themed bay.
      fromJackProduced: false, wake: 'NOW', whenFilter: 'writer:guest', excludeActor: false,
      gate: null, judge: null, review: null, lastSubjectKey: null, lastFiredAt: null, passage,
    }, {
      id: 'check-post', fromJack: outJack(address, 'tool_input'), toJack: inJack(address, 'tool_run'),
      fromJackProduced: true, wake: 'NOW', whenFilter: 'effect:posts_elsewhere', excludeActor: false,
      gate: null, judge: own.id, review: null, lastSubjectKey: null, lastFiredAt: null, passage,
    }],
  }
  const layout = {
    bays: [{ index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address, kind: 'KEEPER', slotIndex: 0 }] }],
    cables: patch.cables.map(({ id }) => ({
      cableId: id, geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0,
    })),
  }
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/config/schema'
    && url.searchParams.get('target') === 'runtime', async route => {
    const response = await route.fetch()
    const json = await response.json()
    json.data.categories.push({
      id: 'approval', title: 'Approval', field_count: 1, fields: [{
        table: 'approval', key: 'judge_reads_instructions_and_results', full_key: 'approval.judge_reads_instructions_and_results',
        type: 'boolean', current_value: phone, default_value: false, shipped_value: false,
        provenance: 'project', value_state: phone ? 'written_unlike_shipped' : 'written_as_shipped',
        reload_scope: 'hot_reload', secret: false, writable: true, description: '판정 입력',
      }],
    })
    return route.fulfill({ response, json })
  })
  const turnCalls = read => {
    callReads.push(read.turnRef)
    if (read.turnRef === 'sample#5') return toolCallsData(read, { from: 1782522077, until: 1782522084,
      calls: [{ tool: 'reference_lookup', outcome: 'UNSETTLED', durationMs: 4800, ts: 1782522082 }] })
    if (read.turnRef === other.ref) return toolCallsData(read, { from: other.opened, until: other.closed + 1 })
    if (read.turnRef === follow.turnRef) return toolCallsData(read, { from: follow.openedAt, until: follow.callsUntil,
      calls: [{ tool: 'keeper_surface_post', ts: follow.openedAt + 2, surfacePost: {
        __typename: 'KeeperSurfacePostSent', service: 'SLACK', hasReceipt: true, approvalRef } }] })
    return toolCallsData(read, { from: 1782522102, until: 1782522111,
      calls: [{ tool: 'keeper_surface_read', ts: 1782522103 }] })
  }
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const { op, vars } = parseGraphqlRequest(req.url(), { body: req.postData() }) ?? {}
    const answer = data => route.fulfill({ json: { data } })
    const read = toolCallsRead(req.url(), { body: req.postData() })
    if (read?.kind === 'turn' && read.keeper === keeper) return answer(turnCalls(read))
    if (op === 'KeeperForkParentAccessQuery') return answer(fork.access(vars))
    if (op === 'KeeperTurnCollaborationQuery') return answer(context.collaboration(vars))
    if (op === 'PatchbayRelayQuery') {
      const response = await route.fetch()
      const json = await response.json()
      Object.assign(json.data.patchbay, {
        patches: [{ ...patch, layout, toml: renderPatchToml(patch) }],
        outsideTextWriters: rule.writers, outsideTextEffects: [...rule.ask, 'runs_code'],
      })
      return route.fulfill({ response, json })
    }
    if (op === 'GateSlackAppChannelsReadQuery' && vars.keeper === keeper) {
      return answer({ gateSlackAppChannels: [channel] })
    }
    if (op === 'PatchbayCablePassagesQuery') {
      passageReads.push(vars)
      assert.equal(req.method(), 'POST', 'Search terms and event references stay out of the URL')
      const pinnedKeeperReadable = vars.pinnedKeeper === keeper
      const older = vars.page?.cursor === 'older'
      const found = vars.page?.search === channel.mappingId
      if (!older && found) return answer({ patchbayCablePassages: {
        __typename: 'PatchbayCablePassageLines', pinnedKeeperReadable, total: 12, waiting: null, currentCursor: 'recent', nextCursor: 'older',
        unreadQueues: [], newest: [{
          at: other.delivered, subjectKey: 'second-run', channelId: channel.mappingId, keeperName: keeper,
          outcome: 'DELIVERED', undelivered: null, refusalDetail: null, inQueue: false,
          patchRevision: patch.revision, eventRef: other.event, verificationId: null, turnHistory: vars.historyForEvent !== other.event ? null : {
            boundary: 'WINDOW_LIMIT', waitCoverage: 'REACHED_DELIVERY', runningSince: null,
            runningRef: null, before: 'outside-delivery', queueSample: null, overlaps: [],
            attempts: [{ turnRef: other.ref, openedAt: other.opened, closedAt: other.closed, callsUntil: other.closed + 1,
              outcome: 'COMPLETED' }],
          },
        }],
      } })
      const queued = stage === 'queued' || stage === 'membership'
      const active = stage === 'active'
      const queueSample = queued ? { observedAt: 1782522094, current: {
        turnRef: 'sample#6', startedAt: 1782522084, wakeSource: 'QUEUED_INPUT', pendingTools: 2,
      } } : active ? { observedAt: 1782522109, current: {
        turnRef, startedAt: 1782522102, wakeSource: 'QUEUED_INPUT', pendingTools: 1,
      } } : null
      return answer({ patchbayCablePassages: { __typename: 'PatchbayCablePassageLines', pinnedKeeperReadable, total: 12,
        waiting: queueSample ? { rowCount: 1, oldestAt: 1782522080 } : null,
        currentCursor: older ? 'older' : 'recent', nextCursor: older ? null : 'older',
        unreadQueues: [], newest: [{ at: 1782522080, subjectKey: 'channel-review-sample',
          channelId: older && found ? channel.mappingId : null, keeperName: keeper,
          outcome: 'DELIVERED', undelivered: null, refusalDetail: null, inQueue: queueSample !== null, eventRef,
          patchRevision: 'b'.repeat(64), verificationId: null,
          turnHistory: stage === 'membership' || vars.historyForEvent !== eventRef ? null : {
            boundary: 'LOG_START', waitCoverage: 'REACHED_DELIVERY', runningSince: active ? 1782522102 : null,
            runningRef: active ? turnRef : null, before: null, queueSample,
            overlaps: [
              { activity: 'NO_STIMULUS', turn: { turnRef: 'sample#5', openedAt: 1782522077, closedAt: 1782522083,
                callsUntil: 1782522084, outcome: 'COMPLETED' } },
              { activity: 'SCHEDULED', turn: { turnRef: 'sample#6', openedAt: 1782522084, closedAt: 1782522101,
                callsUntil: 1782522102, outcome: 'COMPLETED' } },
            ].slice(0, queued ? 1 : 2),
            attempts: queueSample ? [] : [{ turnRef, openedAt: 1782522102, closedAt: 1782522110,
              callsUntil: 1782522111, outcome: 'COMPLETED' }],
          },
        }] } })
    }
    if (op === 'PatchbayTurnApprovalsQuery') {
      gateReads.push(vars.turn.turnRef)
      if (stage === 'active') return answer({ dashboardGate: {
        approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [{
          keeperName: keeper, approvalId: 'checked', origin: { turnRef }, toolName: 'outside_text_auto',
          heldTool: 'keeper_surface_post', requestedAt: 1782522109, phase: 'JUDGING', waitsForPerson: false,
        }] },
        recentResolved: { __typename: 'DashboardGateRecentResolvedReady', items: [],
          page: { windowMinutes: 10080, truncated: false, scanExhausted: false } },
      } })
      if (vars.turn.turnRef === other.ref) return answer({ dashboardGate: {
        approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [] },
        recentResolved: { __typename: 'DashboardGateRecentResolvedReady', items: [],
          page: { windowMinutes: 10080, truncated: false, scanExhausted: false } },
      } })
      assert.deepEqual(vars.turn, { keeperName: keeper, turnRef })
      const decision = { keeperName: keeper, toolName: 'outside_text_auto', heldTool: 'keeper_surface_post',
        decisionSource: 'AUTO_JUDGE', decisionKind: 'APPROVE', approvalId: 'checked', turnRef, resolvedAt: 1782522114,
        approvalRef, recentSteps: [{ kind: 'REQUESTED', at: 1782522109 },
          ...(stage === 'approved' ? [] : [{ kind: 'CONSUMED', at: 1782522116 }, { kind: 'ALLOWED', at: 1782522116 }])],
        continuationHistory: { boundary: 'LOG_START', runningSince: null, runningRef: null,
          attempts: stage === 'approved' ? [] : [follow] } }
      return answer({ dashboardGate: {
        approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: [] },
        recentResolved: { __typename: 'DashboardGateRecentResolvedReady',
          items: [{ ...decision, approvalId: 'elsewhere', turnRef: 'different#7', heldTool: 'other_turn' }, decision],
          page: { windowMinutes: 10080, truncated: false, scanExhausted: false } },
      } })
    }
    if (op === 'DashboardGateQuery') return answer(gqlDashboardGateData({
      hitl: gqlDashboardGateHitl({
        gateMode: invalidMode
          ? { __typename: 'DashboardGateModeInvalid', mode: 'MANUAL', configured: true, readError: 'invalid' }
          : { __typename: 'DashboardGateModeReady', mode: 'ALWAYS_ALLOW', configured: true },
        judgeLane: { __typename: 'DashboardGateJudgeLaneAvailable', laneId, slots },
      }),
      recentResolved: {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [gqlDashboardGateResolvedItem({
          keeperName: keeper, toolName: 'outside_text_auto', heldTool: 'keeper_surface_post', decisionSource: 'AUTO_JUDGE',
          approvalId: 'post-approval',
          exactAttempt: {
            __typename: 'DashboardGateExactAttemptBound', approvalId: 'post-approval', sequence: 2, slotId: slots[1],
            inputHash: 'a'.repeat(64), requestBodySha256: 'b'.repeat(64), planFingerprint: 'post', callId: 'call-2',
            status: 'COMPLETED', quarantineCause: null,
          },
          summaryStatus: {
            __typename: 'DashboardGateSummaryAvailable',
            summary: { summaryVersion: 1, generatedAt: 1782522123, modelRunId: 'run-2', contextSummary: 'context',
              keyQuestions: [], judgment: 'APPROVE', rationale: reason },
          },
        })],
        page: { returned: 1, matched: 1, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
      },
    }))
    if (op === 'PromptsTabCatalogQuery') {
      readCatalog = true
      return answer({ prompts: { heldBack: [], prompts: [
        prompt('keeper', 'Keeper'),
        prompt('judge.effect', instruction, ['input_speaker']),
        prompt('judge.tool_call', toolTemplate, ['instructions']),
      ] } })
    }
    return route.fallback()
  })
  await page.getByTestId('lanes-view-patchbay').click()
  const surface = page.getByTestId('pb-approval-route')
  const trigger = surface.getByRole('button', { name: /공용 Judge/ })
  const reveal = element => element.evaluate(node => node.scrollIntoView({ block: 'start', behavior: 'instant' }))
  await page.getByTestId('pb-flow-chip-1').filter({ hasText: '#' + channel.name }).waitFor()
  if (phone) {
    await resizeDashboard(page, { width: 320, height: 720 })
    const retry = surface.getByRole('button', { name: '승인 방식 다시 읽기' })
    await retry.waitFor()
    assert.equal(await trigger.count(), 0)
    assert.ok(await retry.evaluate(el => el.getBoundingClientRect().height >= parseFloat(getComputedStyle(el).getPropertyValue('--mobile-touch-target-min'))))
    await surface.getByRole('button', { name: /승인 Gate/ }).tap()
    assert.equal(await surface.getByRole('link', { name: '승인 방식 열기' }).getAttribute('href'), '#/work/inbox')
    await surface.getByRole('button', { name: '승인 경로 상세 닫기' }).tap()
    invalidMode = false
    await retry.tap()
  }
  await trigger.getByText(laneId, { exact: true }).waitFor()
  await choose('glass')
  if (phone) await reveal(surface)
  await capture(page, size + '-approval-route')
  await surface.getByRole('button', { name: /도구 호출/ }).click()
  await surface.getByText(/초대받은 손님.*답장 검토 없음/).waitFor()
  await reveal(phone ? surface.locator('.pb-route-detail') : surface)
  await capture(page, size + '-approval-route-rules')
  await surface.getByRole('button', { name: '승인 경로 상세 닫기' }).click()
  const local = page.getByTestId('pb-local-judges')
  await local.getByRole('button', { name: /전용 지시문/ }).click()
  await page.getByTestId('pb-judges').getByText(own.instructions, { exact: true }).waitFor()
  await page.getByTestId('pb-judges').locator('summary').click()
  if (phone) await trigger.tap()
  else await trigger.press('Enter')
  await surface.locator('.pb-route-input').filter({ hasText: phone ? /보냅니다/ : /제외합니다/ }).waitFor()
  assert.deepEqual(await surface.getByRole('listitem').allTextContents(), slots)
  await surface.getByRole('button', { name: '최근 승인 기록' }).click()
  await surface.getByText('keeper_surface_post', { exact: true }).waitFor()
  await surface.getByText(reason, { exact: true }).waitFor()
  assert.equal(await surface.locator('.pb-route-decision span code').innerText(), slots[1])
  await reveal(surface)
  await capture(page, size + '-approval-decision-trace')
  await trigger.click()
  for (const path of [surface, local]) {
    const overflow = await path.evaluate(root => [root, ...root.querySelectorAll('.pb-approval-node, .pb-route-detail')]
      .some(node => node.scrollWidth > node.clientWidth || node.getBoundingClientRect().right > innerWidth))
    assert.equal(overflow, false, 'Both paths must fit the viewport')
  }
  await reveal(surface)
  await capture(page, size + '-approval-route-open')
  const splitHelp = surface.getByRole('link', { name: /작업별 심판 분리 실습/ })
  assert.equal(await splitHelp.getAttribute('target'), '_blank')
  const original = page.url()
  const [lesson] = await Promise.all([page.context().waitForEvent('page'), splitHelp.click()])
  try {
    const example = lesson.locator('[data-reading="judges"]')
    await example.getByRole('button', { name: '초안에서 분리' }).click()
    await example.locator('[data-outcome="moved"]').waitFor()
    assert.equal(await lesson.getByTestId('patchbay-rack-root').count(), 0)
  } finally {
    await lesson.close()
  }
  await page.bringToFront()
  assert.equal(page.url(), original)
  assert.equal(await trigger.getAttribute('aria-expanded'), 'true')
  assert.equal(readCatalog, false, 'Reading a decision does not fetch the whole prompt catalog')
  const peek = surface.getByRole('button', { name: '본문 보기' })
  if (phone) await peek.tap()
  else await peek.press('Enter')
  const template = surface.getByTestId('saved-prompt-preview')
  assert.equal(await template.innerText(), instruction)
  assert.ok(await template.evaluate(el => el.scrollWidth <= el.clientWidth), 'The saved template must wrap on a narrow screen')
  await reveal(phone ? surface.locator('.pb-template-control') : surface)
  await capture(page, size + '-approval-route-template')
  await surface.getByRole('button', { name: '본문 닫기' }).click()
  const link = surface.getByRole('link', { name: /판정 프롬프트/ })
  if (phone) {
    await reveal(surface.locator('.pb-route-detail'))
    await capture(page, size + '-approval-route-links')
    await link.tap()
  } else {
    await trigger.press('Escape')
    assert.ok(await trigger.evaluate(el => el === document.activeElement))
    await link.click()
  }
  const editor = page.getByTestId('prompt-detail').locator('textarea')
  await editor.waitFor()
  assert.equal(await editor.inputValue(), instruction, 'The judge link must open its own prompt')
  await capture(page, size + '-approval-prompt')
  await page.evaluate(path => { location.hash = path }, patchbayPath(patch.id))
  await local.getByRole('button', { name: /전용 지시문/ }).click()
  const localTemplate = page.getByTestId('pb-judges').getByRole('link', { name: /judge\.tool_call/ })
  await localTemplate.scrollIntoViewIfNeeded()
  await capture(page, size + '-approval-route-local')
  if (phone) await localTemplate.tap()
  else await localTemplate.press('Enter')
  await editor.waitFor()
  assert.equal(await editor.inputValue(), toolTemplate, 'The patch judge has its own template around its instructions')
  await capture(page, size + '-approval-prompt-tool')

  await page.evaluate(path => { location.hash = path }, patchbayPath(patch.id))
  const order = page.getByRole('region', { name: 'Keeper 실행 순서' })
  await order.getByText(/#sandbox/).waitFor()
  await reveal(order)
  await capture(page, size + '-run-order')
  const policy = order.getByRole('button', { name: '6단계 공용 승인 경로' })
  await policy.click()
  assert.ok(await surface.evaluate(el => el === document.activeElement))
  await surface.getByRole('button', { name: '실행 순서 6단계로 돌아가기' }).click()
  assert.ok(await policy.evaluate(el => el === document.activeElement))
  assert.equal(passageReads.length, 0, 'Reading the policy does not read any turn')
  await order.getByRole('button', { name: '기록으로 따라가기' }).click()
  const log = page.getByTestId('pb-cable-passages')
  const form = log.getByRole('form', { name: '실행 이력 검색' })
  await form.getByRole('searchbox').fill(channel.mappingId)
  await form.getByRole('button', { name: '검색', exact: true }).click()
  await log.getByRole('button', { name: '다음 페이지' }).click()
  const foundRow = log.getByRole('button', { name: '#sandbox' })
  await foundRow.waitFor()
  assert.equal(passageReads.at(-1).page.search, channel.mappingId)
  assert.equal(passageReads.at(-1).page.cursor, 'older')
  assert.ok(await form.evaluate(el => el.scrollWidth <= el.clientWidth), 'Search fits this rack')
  await reveal(form)
  await capture(page, size + '-run-search')
  await foundRow.click()
  const trace = page.getByRole('region', { name: '실행 기록', exact: true })
  const events = trace.getByRole('list', { name: '승인과 도구의 시간순 기록' })
  const progress = trace.getByRole('region', { name: '전달과 처리 시간' })
  const occupant = progress.getByRole('group', { name: '조회 시점의 Keeper' })
  const reread = log.getByTestId('pb-cable-passages-reread')
  const fit = () => trace.evaluate(root => [...root.querySelectorAll('section, header, li'), root]
    .every(el => el.scrollWidth <= el.clientWidth + 1))
  await log.getByRole('status').filter({ hasText: '대기열 상태만 자동 갱신' }).waitFor()
  const version = log.locator('.pb-passage-revision')
  await version.getByText('배선 판본 · 최근 읽은 저장본과 다름').click()
  assert.equal(await version.locator('code').innerText(), 'b'.repeat(64))
  assert.ok(await version.evaluate(el => el.scrollWidth <= el.clientWidth + 1))
  await reveal(version)
  await capture(page, size + '-passage-revision')
  await version.locator('summary').click()
  assert.equal(passageReads.at(-1).historyForEvent, eventRef)
  stage = 'departed'
  // A reader without this Keeper's history only gets the shared patchbay
  // notification from the cable watch, not the private queue topic.
  notify({ dataset: 'patchbay', ts_unix: Date.now() / 1000 })
  await trace.locator('[data-stage="start"]').getByText('대기열에 없음 · 턴 미확인').waitFor()
  assert.ok(await fit(), 'The public receipt fits without access to a turn')
  assert.equal(passageReads.at(-1).page.cursor, 'older')
  assert.equal(passageReads.at(-1).historyForEvent ?? null, null)
  assert.equal(await progress.count(), 0)
  assert.equal(await events.count(), 0)
  assert.deepEqual([gateReads, callReads], [[], []])
  await reveal(phone ? log.locator('.pb-passage-selection') : log)
  await capture(page, size + '-run-membership')
  // The same event is queued again, with turn access restored.
  stage = 'queued'
  await reread.click()
  await occupant.waitFor()
  assert.equal(passageReads.at(-1).historyForEvent, eventRef)
  assert.deepEqual([gateReads, callReads], [[], []], 'The other turn never supplies approvals or results')
  assert.equal(await events.count(), 0)
  assert.equal(await progress.locator('time').getAttribute('datetime'), new Date(1782522094 * 1000).toISOString())
  const queueParts = await progress.locator('.pb-wait-bar').evaluate(bar => [...bar.children].map(node =>
    [node.dataset.part, ...[node.offsetLeft, node.offsetWidth].map(n => Math.round(n * 14 / bar.clientWidth))]))
  assert.deepEqual(queueParts, [['busy', 0, 3], ['ongoing', 4, 10]])
  assert.ok(await fit(), 'The queued receipt and current work fit the trace')
  await reveal(phone ? progress : trace)
  await trace.locator('[data-last-stage="queued"]').waitFor()
  await capture(page, size + '-run-queued')
  stage = 'active'
  await changed('keeper_runtime_trace')
  await events.getByRole('link').waitFor()
  assert.ok(decodeURIComponent(await events.getByRole('link').getAttribute('href')).includes('checked'))
  assert.equal(await occupant.count(), 0)
  assert.deepEqual([gateReads, callReads], [[turnRef], []])
  assert.equal(await progress.locator('time').getAttribute('datetime'), new Date(1782522109 * 1000).toISOString())
  assert.ok(await fit(), 'The active receipt and its approval fit the trace')
  await trace.locator('[data-last-stage="pending"]').waitFor()
  await reveal(trace)
  await capture(page, size + '-run-active')
  stage = 'approved'
  await changed('keeper_queue')
  await events.getByText('keeper_surface_read', { exact: true }).waitFor()
  await trace.locator('[data-last-stage="approved"]').waitFor()
  assert.equal(await trace.locator('[data-ack="confirmed"]').count(), 0)
  assert.deepEqual(callReads, [turnRef], 'Approval alone must not fetch an unrelated follow-up')
  await reveal(trace)
  await capture(page, size + '-run-approved')
  stage = 'closed'
  notify({ dataset: 'dashboard_observation', topic: 'keeper_turns', scope: ['keeper', keeper], ts_unix: Date.now() / 1000 })
  assert.equal(await progress.locator('time').count(), 0, 'Closing the event retires the queue sample')
  await events.getByRole('listitem').filter({ hasText: '후속 도구 결과' }).getByText('keeper_surface_post', { exact: true }).waitFor()
  // The requests are independent. Check their identities and multiplicity,
  // then check the rendered chronology against the actual event clocks.
  assert.deepEqual(callReads.toSorted(), [turnRef, follow.turnRef].toSorted())
  const moments = await events.locator('time').evaluateAll(nodes => nodes.map(node => Date.parse(node.dateTime) / 1000))
  assert.ok(moments.every((t, i) => Number.isFinite(t) && (i === 0 || t >= moments[i - 1])),
    'Time must advance even when the follow-up read answers first')
  assert.ok([1782522110, 1782522114, follow.openedAt, follow.openedAt + 2, follow.closedAt].every(t => moments.includes(t)),
    'The original close, later decision and follow-up execution must all be visible')
  assert.ok(decodeURIComponent(await events.getByRole('link').getAttribute('href')).includes(follow.turnRef))
  assert.equal(await trace.getByText(/other_turn/).count(), 0)
  assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth), 'The turn fits its rack')
  const wait = trace.getByRole('region', { name: '전달과 처리 시간' })
  const bars = await wait.locator('.pb-wait-bar').evaluate(bar => [...bar.children].map(node =>
    [node.offsetLeft, node.offsetWidth].map(n => Math.round(n * 30 / bar.clientWidth))))
  assert.deepEqual(bars, [[0, 3], [4, 17], [22, 8]], 'Clipped work, a gap, scheduled work and receiving turn share one scale')
  assert.equal(await wait.getByRole('row').count(), 3)
  await reveal(wait)
  await capture(page, size + '-run-wait')
  await reveal(trace)
  await capture(page, size + '-run-trace')
  const chain = trace.getByRole('region', { name: '승인별 실행과 발신' })
  const confirmed = trace.locator('[data-last-stage="confirmed"]')
  await confirmed.getByRole('button', { name: '근거 보기' }).click()
  await chain.locator('[data-ack="confirmed"]').waitFor()
  assert.ok(await chain.getByRole('article').evaluate(el => document.activeElement === el))
  assert.ok([1782522109, 1782522116].every(t => moments.includes(t)),
    'The request and grant should be visible beside the decision and follow-up execution')
  assert.equal(await chain.getByRole('article').count(), 1, 'Exclude other turns from delivery receipts')
  await reveal(chain)
  await capture(page, size + '-run-delivery')
  await reveal(events)
  await capture(page, size + '-run-continuation')
  await context.verify({ trace, capture, size, reveal, fork })
  const originLink = page.getByRole('list', { name: '신호를 받은 턴' }).getByRole('link')
  assert.ok(decodeURIComponent(await originLink.getAttribute('href')).includes(turnRef))
  const fromJack = patch.cables[0].fromJack
  const toJack = patch.cables[0].toJack
  const read = passageReads.at(-1)
  assert.equal(passageReads[0].historyForEvent ?? null, null)
  assert.equal(read.historyForEvent, eventRef)
  assert.deepEqual([read.patchId, read.cableId, read.fromJack, read.toJack], [patch.id, 'called', fromJack, toJack])
  await reveal(page.getByTestId('pb-cable-passages'))
  await capture(page, size + '-cable-trace')
  const prior = wait.getByTitle('sample#5')
  await prior.click()
  const observed = wait.getByRole('region', { name: '겹친 턴의 근거' })
  await observed.getByText('reference_lookup').waitFor()
  await observed.getByText('직접 요청 턴', { exact: true }).waitFor()
  await observed.getByText(/가장 긴 호출.*4.8초.*결과 미확정/).waitFor()
  assert.ok(await trace.evaluate(root => root.scrollWidth <= root.clientWidth))
  await reveal(wait)
  await capture(page, size + '-run-predecessor')
  await prior.click()
  await context.checkComparison({ trace, capture, size, reveal, log })
  assert.deepEqual(callReads.toSorted(), [turnRef, follow.turnRef, other.ref, 'sample#5'].toSorted())
  await page.getByRole('button', { name: '신호 추적', exact: true }).click()

  const wire = page.getByTestId('patchbay-cable-called').getByRole('button')
  await wire.press('Enter')
  assert.equal(await wire.getAttribute('aria-pressed'), 'true')
  assert.ok(await wire.evaluate(el => el === document.activeElement), 'Picking a wire keeps focus on the rack')
  await checkRackThemes({ page, size, choose, capture, wire, fromJack, toJack })
  const openSettings = page.getByRole('button', { name: '선택한 연결 보기' })
  await openSettings.click()
  const inspector = page.getByRole('complementary', { name: '선택한 연결' })
  assert.ok(await inspector.evaluate(el => el === document.activeElement), 'Opening the settings brings them into focus')
  const focusedWire = wire.and(page.locator(':focus'))
  await inspector.getByRole('button', { name: '설정 닫기' }).press('Enter')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await wire.press('Enter')
  await openSettings.click()
  await inspector.press('Escape')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await wire.press('Enter')
  await openSettings.press('Escape')
  await inspector.waitFor({ state: 'hidden' })
  await focusedWire.waitFor()
  await capture(page, size + '-wire-settings-closed')

  await choose('metro')
  await reveal(page.getByTestId('patchbay-chassis'))
  if (phone) {
    const labels = page.getByTestId('patchbay-chassis').locator('.pb-port[data-wired="true"] .pb-port-label')
    const readable = await labels.evaluateAll(labels => labels.filter(label => {
      const r = label.getBoundingClientRect()
      return label.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
    }).length)
    assert.equal(readable, patch.cables.length * 2, 'A crossing wire covered a wrapped jack name')
    // The tool cable leaves the back row and passes behind the reply
    // jack. Only the real reply cable may be picked next to that socket.
    const reply = page.getByTestId('pb-jack-' + patch.cables[1].toJack)
    const nearby = await reply.evaluate(button => {
      const r = button.getBoundingClientRect()
      const hits = new Set()
      for (let step = 0; step < 16; step++) {
        const a = Math.PI * step / 8
        const x = r.left + r.width / 2 + 15 * Math.cos(a)
        const y = r.top + r.height / 2 + 15 * Math.sin(a)
        for (const node of document.elementsFromPoint(x, y)) {
          if (node.hasAttribute('data-pb-wire')) hits.add(node.dataset.pbWire)
        }
      }
      return [...hits]
    })
    assert.deepEqual(nearby, ['last-reply'], 'An unrelated cable appears plugged into the reply jack')
  }
  await capture(page, size + '-rack-jacks')
  if (phone) {
    const deepWire = page.getByTestId('patchbay-cable-check-post').getByRole('button')
    const pickLastWire = async () => {
      await deepWire.press('Enter')
      const label = page.locator('[data-caption-for="check-post"]')
      const visible = await label.evaluate(tag => {
        const frame = tag.closest('.pb-chassis').querySelector('[data-pb-corridor]').getBoundingClientRect()
        const box = tag.getBoundingClientRect()
        const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2)
        return box.top >= frame.top && box.bottom <= frame.bottom && hit?.dataset.pbWire === 'check-post'
          && hit === document.activeElement
      })
      assert(visible, 'The last jack row hid the cable name or moved it off the focused wire')
      await deepWire.press('Enter')
    }
    // A browser may keep the wire in place on its own when the guide
    // collapses. Exercise both layouts with and without that assistance.
    const deck = page.locator('.pb-deck')
    const horizontal = page.getByTestId('pb-view-horizontal')
    const chassis = page.getByTestId('patchbay-chassis')
    const previous = await deck.evaluate(el => el.style.overflowAnchor)
    try {
      for (const disableAnchoring of [false, true]) {
        if (disableAnchoring) {
          await deck.evaluate(el => { el.style.overflowAnchor = 'none' })
          await reveal(chassis)
        }
        await pickLastWire()
        await horizontal.click()
        await page.getByTestId('pb-connected').waitFor()
        await deepWire.waitFor({ state: 'attached' })
        await reveal(chassis)
        await checkConnectedWireFocus(deepWire,
          disableAnchoring ? () => capture(page, size + '-rack-connected-keyboard') : null)
        await horizontal.click()
        await page.getByTestId('pb-connected').waitFor({ state: 'detached' })
      }
    } finally {
      await deck.evaluate((el, value) => { el.style.overflowAnchor = value }, previous)
    }
  }
  await page.getByTestId('pb-view-stage').click()
  const stageWire = page.getByTestId('pb-stage-wire-called')
  await stageWire.press('Enter')
  await choose('city')
  assert.equal(await stageWire.getAttribute('aria-pressed'), 'true')
  await reveal(page.getByTestId('pb-stage'))
  // All six jacks of the single Keeper must fit without panning. The
  // measured paths catch up to the new card layout on the next frame.
  await page.waitForFunction(cables => {
    const stage = document.querySelector('.pb-stage-scroll')
    const bounds = stage.getBoundingClientRect()
    const jacks = [...stage.querySelectorAll('[data-pb-stage-jack]')]
    return cables.every(({ id, fromJack, toJack }) => {
      const line = stage.querySelector('[data-testid="pb-stage-wire-' + id + '"] .pb-stage-wire-line')
      const fits = (jack, length) => {
        const dot = jacks.find(node => node.dataset.pbStageJack === jack)?.getBoundingClientRect()
        const pt = line.getPointAtLength(length).matrixTransform(line.getScreenCTM())
        return dot && dot.left >= bounds.left && dot.right <= bounds.right
          && pt.x >= dot.left && pt.x <= dot.right && pt.y >= dot.top && pt.y <= dot.bottom
      }
      return line && fits(fromJack, 0) && fits(toJack, line.getTotalLength())
    })
  }, patch.cables)
  await capture(page, size + '-rack-stages')
  await page.getByTestId('pb-view-diagram').click()
  const picture = page.getByTestId('pb-diagram').locator('img.pc-img')
  const previous = await picture.evaluate(async img => {
    await img.decode()
    return img.currentSrc
  })
  await choose('najeon')
  await page.waitForFunction(previous => {
    const img = document.querySelector('[data-testid="pb-diagram"] img.pc-img')
    return img?.complete && img.naturalWidth > 0 && img.currentSrc !== previous
  }, previous)
  const jacks = await picture.evaluate(async img => {
    await img.decode()
    const svg = decodeURIComponent(img.currentSrc.slice(img.currentSrc.indexOf(',') + 1))
    const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
    return [...doc.querySelectorAll('text')].filter(node => node.textContent.includes('↩')).length
  })
  assert.equal(jacks, patch.cables.length, 'Each local return has its own receiving jack')
  await reveal(page.getByTestId('pb-diagram'))
  await capture(page, size + '-rack-diagram')
  await page.getByTestId('pb-view-shelf').click()
  await choose('machine')
  await page.getByRole('button', { name: '한 가닥 잇기' }).click()
  const start = page.getByTestId('pb-jack-domain:tasks.out.task_submitted')
  const end = page.getByTestId('pb-jack-' + toJack)
  if (phone) await start.tap()
  else await start.press('Enter')
  const guide = page.getByRole('region', { name: '한 가닥 잇기' })
  await guide.getByRole('button', { name: '케이블 내려놓기' }).waitFor()
  await reveal(guide)
  await capture(page, size + '-guided-first-cable')
  const refused = page.getByTestId('pb-jack-' + patch.cables[1].toJack)
  if (phone) await refused.tap()
  else await refused.focus()
  const refusedStatus = guide.locator('[role="status"][data-compat="no"]')
  await refusedStatus.waitFor()
  if (!phone) {
    await end.hover()
    await guide.locator('[role="status"][data-compat="yes"]').waitFor()
    await start.hover()
    await refusedStatus.waitFor()
    assert.ok(await refused.evaluate(el => el === document.activeElement), 'The guide returns to the focused receiver')
    const ghost = page.getByTestId('patchbay-ghost-wire')
    assert.ok(await ghost.evaluate(el => !el.classList.contains('pb-ghost--bad')), 'The cord follows the pointer off the jack')
    await end.hover()
    await guide.locator('[role="status"][data-compat="yes"]').waitFor()
    await refused.press('Enter')
    await refusedStatus.waitFor()
  }
  assert.equal(await start.getAttribute('aria-pressed'), 'true', 'A refused receiver leaves the cable in hand')
  await reveal(guide)
  await capture(page, size + '-guided-incompatible-jack')
  if (phone) await end.tap()
  else await end.press('Enter')
  const newCableId = await page.locator('[data-pb-wire][aria-pressed="true"]').getAttribute('data-pb-wire')
  assert.ok(newCableId, 'Connecting the guided wire selects it')
  const newWire = page.getByTestId('patchbay-cable-' + newCableId).getByRole('button')
  await guide.getByRole('button', { name: '조건과 미리보기 열기' }).press('Escape')
  await newWire.and(page.locator(':focus')).waitFor()
  await newWire.press('Enter')
  const cable = page.getByTestId('patchbay-cable-strip')
  const gate = cable.getByTestId('pb-cable-gate-kind')
  const tryIt = cable.getByTestId('pb-cable-pulse')
  // The comparison puts these two pictures side by side. A phone is too short for
  // all of the settings, so show the condition and what came of it.
  const revealPreview = async result => {
    await reveal(cable)
    if (phone) await tryIt.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
    for (const part of [gate, result]) assert.ok(await part.evaluate(fullyVisible), 'The picture must show the condition and its preview')
  }
  await gate.selectOption('always_closed')
  await tryIt.click()
  const blocked = cable.locator('[data-result="blocked"]')
  await blocked.waitFor()
  const rack = page.getByTestId('patchbay-chassis')
  await wireContrast(rack, 'machine', 'closed')
  await revealPreview(blocked)
  await capture(page, size + '-guided-cable-blocked')
  await gate.selectOption('always_open')
  await tryIt.click()
  const open = cable.locator('[data-result="open"]')
  await open.waitFor()
  await revealPreview(open)
  await capture(page, size + '-guided-cable-open')

  await gate.selectOption('approval_clear')
  await start.click({ modifiers: ['Shift'] })
  const stopped = rack.locator('[data-cable-id][data-preview-stop="dynamic"][data-pulsing="false"]')
  await stopped.waitFor()
  const stopLabel = rack.locator('[data-preview-for] .pb-preview-stop')
  await stopLabel.waitFor()
  await reveal(rack)
  assert.ok(await stopLabel.evaluate(element => {
    const frame = element.closest('.pb-chassis').querySelector('[data-pb-corridor]').getBoundingClientRect()
    const box = element.querySelector('.pb-cable-label').getBoundingClientRect()
    return box.left >= 0 && box.right <= innerWidth && box.top >= frame.top && box.bottom <= frame.bottom
  }), 'The stopped wire label must fit between the shelves and inside the viewport')
  await capture(page, size + '-rack-preview-stop')
  await page.getByRole('button', { name: '미리보기 표시 지우기' }).press('Enter')
  await stopped.waitFor({ state: 'detached' })
  const rackTitle = page.getByRole('heading', { name: '배선 랙' })
  assert.ok(await rackTitle.evaluate(el => el === document.activeElement), 'Clearing a stop keeps focus in the rack')

  // Build a second branch on the same Keeper. Keep the existing posting
  // cable intact and leave the new code review in the local draft.
  const wiring = page.getByTestId('pb-tool-wiring')
  const activate = button => phone ? button.tap() : button.press('Enter')
  const openWiring = wiring.getByRole('button', { name: '패치 전용 심판 연결' })
  await activate(openWiring)
  const effect = wiring.getByRole('combobox', { name: '검토할 작업' })
  assert.equal(await wiring.getByRole('combobox', { name: 'Keeper', exact: true }).inputValue(), keeper)
  await effect.selectOption('posts_elsewhere')
  await wiring.getByRole('button', { name: /channel-check.*케이블 열기/ }).waitFor()
  await effect.selectOption('runs_code')
  await activate(wiring.getByRole('button', { name: '새 심판 만들기' }))
  await wiring.getByTestId('pb-judge-id').and(page.locator(':focus')).waitFor()
  await wiring.getByTestId('pb-judge-id').fill('code-check')
  const instructions = wiring.getByTestId('pb-judge-instructions')
  const typed = '실행할 명령과 변경할 파일이 요청 범위에 있는지 확인합니다.'
  await instructions.fill(typed)
  await instructions.press('Escape')
  await openWiring.and(page.locator(':focus')).waitFor()
  await instructions.waitFor({ state: 'hidden' })
  await activate(openWiring)
  assert.equal(await instructions.inputValue(), typed)
  assert.equal(await effect.inputValue(), 'runs_code')
  await wiring.getByRole('note').waitFor()
  await reveal(wiring)
  assert.ok(await wiring.evaluate(region => [...region.querySelectorAll('button, select, input, textarea')].every(el => {
    const box = el.getBoundingClientRect()
    return box.width > 0 && box.left >= 0 && box.right <= innerWidth + 1
  })), 'The Keeper, effect, and new judge controls must fit in the rack')
  await capture(page, size + '-approval-tool-start')
  await activate(wiring.getByTestId('pb-judge-add'))
  await inspector.and(page.locator(':focus')).waitFor()
  assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), 'code-check')
  const selectedEffects = inspector.getByTestId('pb-cable-effects').locator('input:checked')
  assert.equal(await selectedEffects.count(), 1)
  assert.ok(await inspector.getByRole('checkbox', { name: '코드 실행' }).isChecked())
  await reveal(local)
  await capture(page, size + '-approval-tool-branches')
  await activate(local.getByRole('button', { name: /다른 대화에 게시/ }))
  assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), own.id)
  assert.ok(await inspector.getByRole('checkbox', { name: '다른 대화에 게시' }).isChecked())
  console.info('Patchbay judge wiring', size, 'resumed instructions, posting and code use separate draft cables')

  // Let channel-check take both posting destinations, then move only the
  // local replies. Inspect all three cables after the split.
  await activate(openWiring)
  await effect.waitFor({ state: 'hidden' })
  await inspector.getByRole('checkbox', { name: '같은 대화에 게시' }).check()
  const pick = inspector.getByRole('combobox', { name: '분리할 작업' })
  const launch = inspector.getByRole('button', { name: '분리 미리보기' })
  assert.equal(await launch.isDisabled(), true, 'A split needs an explicit action')
  await pick.selectOption('answers_here')
  await pick.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  for (const control of [pick, launch]) {
    assert.ok(await control.evaluate(el => {
      const box = el.getBoundingClientRect()
      const hit = document.elementFromPoint(box.right - 8, box.top + box.height / 2)
      return box.left >= 0 && box.right <= innerWidth + 1 && el.contains(hit)
    }), 'An inspector split control is out of reach')
  }
  await capture(page, size + '-approval-tool-pick')
  await activate(launch)
  const target = wiring.getByRole('combobox', { name: '패치 심판' })
  await target.and(page.locator(':focus')).waitFor()
  assert.equal(await effect.inputValue(), 'answers_here')
  await target.selectOption('code-check')
  await activate(wiring.getByRole('button', { name: '분리 취소' }))
  await launch.and(page.locator(':focus')).waitFor()
  await activate(wiring.getByRole('button', { name: '이 작업만 분리' }))
  assert.equal(await target.inputValue(), '', 'The cancelled judge is still selected')
  await activate(wiring.getByRole('button', { name: '새 심판 만들기' }))
  await wiring.getByTestId('pb-judge-id').fill('reply-check')
  const replyInstructions = '원래 대화에서 요청한 내용만 담았는지 확인합니다.'
  await instructions.fill(replyInstructions)
  const preview = wiring.getByRole('group', { name: '분리 미리보기' })
  await reveal(preview)
  // A wrapped inline strong has no client box. Measure the text and icon
  // on each rendered line inside their node, without counting its wire.
  const branches = await preview.evaluate(region => {
    const panel = region.getBoundingClientRect()
    const clipped = [...region.querySelectorAll('strong')].flatMap(label => {
      const card = label.closest('.pb-split-source, .pb-split-path > div, .pb-split-path > strong')
      const box = card.getBoundingClientRect()
      const range = document.createRange()
      range.selectNodeContents(label)
      const parts = [...range.getClientRects()].filter(part => part.width > 0)
      const inside = box.left >= 0 && box.right <= innerWidth + 1 &&
        box.left >= panel.left - 1 && box.right <= panel.right + 1
      if (inside && parts.length && parts.every(part => part.left >= box.left - 1 && part.right <= box.right + 1)) return []
      return [{ label: label.textContent, box: [box.left, box.right], parts: parts.map(part => [part.left, part.right]) }]
    })
    const judge = path => region.querySelector(path)?.textContent.trim()
    return { clipped, source: judge('.pb-split-source > strong'),
      moved: judge('[data-branch="move"] > strong'), kept: judge('[data-branch="keep"] > strong') }
  })
  assert.deepEqual(branches, { source: own.id, moved: 'reply-check', kept: own.id, clipped: [] },
    'The original judge and both branches must fit the rack')
  await checkJudgeNames(preview)
  await capture(page, size + '-approval-tool-split')
  await activate(wiring.getByTestId('pb-judge-add'))
  await inspector.and(page.locator(':focus')).waitFor()
  assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), 'reply-check')
  await reveal(local)
  if (phone) {
    assert.ok(await local.evaluate(paths => [...paths.querySelectorAll('button')].every(button => {
      const box = button.getBoundingClientRect()
      return box.width > 0 && box.left >= 0 && box.right <= innerWidth + 1 &&
        button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    })), 'Keep each of the three tasks, judges and instruction controls reachable together on the phone')
  }
  await capture(page, size + '-approval-tool-separated')
  const replies = local.locator('.pb-node-path').filter({ has: page.getByRole('button', { name: /같은 대화에 게시/ }) })
  await activate(replies.getByRole('button', { name: /전용 지시문/ }))
  const focusedInstructions = page.getByTestId('pb-judges').getByTestId('pb-judge-instructions').and(page.locator(':focus'))
  assert.equal(await focusedInstructions.inputValue(), replyInstructions, 'The reply branch opened the wrong instructions')
  for (const [task, judge] of [
    ['같은 대화에 게시', 'reply-check'], ['다른 대화에 게시', own.id], ['코드 실행', 'code-check'],
  ]) {
    await activate(local.getByRole('button', { name: task }))
    assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), judge)
    assert.equal(await selectedEffects.count(), 1)
    assert.ok(await inspector.getByRole('checkbox', { name: task }).isChecked())
  }
  console.info('Patchbay split', size, 'returned to the inspector on cancel, then checked replies, channel posts and code separately')

  // Extend the code wire onto an already assigned action in this draft.
  // Go to the other end of the conflict, then put the scope back.
  const callsHere = inspector.getByRole('checkbox', { name: '같은 대화에 게시' })
  const overlap = inspector.getByRole('group', { name: '함께 확인할 케이블' })
  const jump = overlap.getByRole('button')
  const status = inspector.getByRole('status', { name: '작업 겹침 알림' })
  const originalRegion = await status.elementHandle()
  const clearScope = await status.textContent()
  await callsHere.check()
  assert.ok(await originalRegion.evaluate(el => el.isConnected && el.hasChildNodes()), 'The original live region disappeared')
  assert.notEqual(await status.textContent(), clearScope)
  await pick.selectOption('runs_code')
  assert.equal(await launch.isEnabled(), true)
  assert.equal(await pick.getByRole('option', { name: '같은 대화에 게시' }).count(), 0)
  const condition = inspector.getByTestId('pb-cable-gate-kind')
  const openScope = await status.textContent()
  await condition.selectOption('always_closed')
  assert.equal(await launch.isDisabled(), true, 'Changing the condition must clear the old choice')
  assert.ok(await originalRegion.evaluate(el => el.isConnected), 'Changing the condition replaced the live region')
  assert.notEqual(await status.textContent(), openScope)
  await pick.selectOption('runs_code')
  await jump.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert.ok(await jump.evaluate(el => {
    const box = el.getBoundingClientRect()
    return box.left >= 0 && box.right <= innerWidth + 1 && el.scrollWidth <= el.clientWidth + 1 &&
      el.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
  }), 'The other cable must fit and be reachable in the inspector')
  await capture(page, size + '-approval-tool-overlap')
  await activate(jump)
  await inspector.and(page.locator(':focus')).waitFor()
  assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), 'reply-check')
  assert.equal(await pick.count(), 0)
  await activate(jump)
  assert.equal(await inspector.getByTestId('pb-cable-judge').inputValue(), 'code-check')
  assert.ok(await callsHere.isChecked())
  assert.equal(await condition.inputValue(), 'always_closed')
  const returnedRegion = await status.elementHandle()
  await condition.selectOption('always_open')
  await callsHere.uncheck()
  await overlap.waitFor({ state: 'detached' })
  assert.ok(await returnedRegion.evaluate(el => el.isConnected), 'Clearing the overlap replaced the live region')
  assert.equal(await status.textContent(), clearScope)
  assert.ok(await inspector.getByRole('checkbox', { name: '코드 실행' }).isChecked())
  await callsHere.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-approval-tool-clear')
  console.info('Patchbay overlap', size, 'closed condition, fully covered reply, return, repair and live region updates')
}
