import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { connectorTimelinePath, keeperSlackBotPath } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { toolCallsData, toolCallsRead } from '../src/test-support/tool-calls-graphql.ts'
import { chatFrame, runFinished, runStarted } from '../src/test-support/keeper-run-frames.ts'
import { resizeDashboard } from './theme-inspection.mjs'

// Conversations, turns, decisions and receipts share the selection gutter.
// No webhook here belongs to a Keeper.
async function withRecords(page, origin) {
  const github = { state: 'ON' }
  const at = Date.parse('2026-12-09T16:45:59+09:00') / 1000
  const message = (id, age, channel, text) => ({
    id: id.repeat(64), ts: at - age, keeper: 'dawn', service: 'slack', kind: 'message',
    state: 'received', label: channel, tenant_id: 'T100', installation: null, http_status: null,
    message: { status: 'shown', writer: 'sender', author: '민지', author_id: 'U1', text, truncated: false,
      context: { kind: 'thread', id: (channel === 'release' ? 'e' : 'f').repeat(64) } },
  })
  // A busy turn splits the two directions of the conversation across
  // raw pages. Both messages must be attached by the first click.
  const reply = message('b', 90, 'release', '새 버전이 올라왔습니다.')
  const binding = { keeper: null, service: 'webhook', installation: 'builds', label: 'review' }
  const webhook = Array.from({ length: 85 }, (_, i) => ({
    ...binding, id: (i + 1).toString(16).padStart(64, '0'), ts: at - 135 - i,
    kind: 'webhook_in', state: 'received', kept: true, http_status: null,
  }))
  const refused = { ...binding, id: '9'.repeat(64), ts: at - 153.5,
    kind: 'webhook_rejected', state: 'rejected', http_status: 403 }
  const entries = [
    message('a', 0, 'release', '배포 후에 모바일 화면도 확인했어요. 변경 사항을 정리해 둘게요.'),
    message('c', 80, 'design', '다음 회의에서 검색 결과 화면을 같이 봐요.'),
    { ...reply, kind: 'reply', state: 'confirmed', message: { ...reply.message, writer: 'keeper', author: null, author_id: null } },
    { id: 'd'.repeat(64), ts: at - 190, keeper: null, service: 'webhook', kind: 'webhook_out',
      state: 'confirmed', label: 'deployed', installation: 'builds', http_status: 202 },
    ...webhook, refused,
  ].sort((a, b) => b.ts - a.ts)
  const resolved = [110, 130].map(age => ({
    id: 'approval-' + age, keeper_name: 'dawn', tool_name: 'outside_text_auto', event: 'resolved',
    turn_id: null, task_id: null, goal_id: null, decision: 'approve', decision_kind: 'approve',
    decision_reason: null, actor: null, decision_source: 'auto_judge', resolved_at: at - age,
    summary_status: 'not_requested', exact_attempt: { state: 'unbound' },
  }))
  const check = { keeper: 'dawn', failed_at: at - 60, reason: 'deadline', received_at: null }
  const activity = { schema: 'masc.external_activity.v1', entries, next: null, slack_mention_checks: [check] }
  const responses = new Map([
    ['/api/v1/external-activity', activity],
    ['/api/v1/external-activity/decisions', { schema: 'masc.tool_decisions.v1', entries: [], next: null }],
    ['/api/v1/external-activity/gate', {
      identity_operations: [], approval_queue: [], recent_resolved: resolved,
      recent_resolved_page: { returned: 2, matched: 2, limit: 20, window_minutes: 1440,
        truncated: false, scan_exhausted: false },
    }],
    ['/api/v1/connector-inputs', { pending: [] }],
    ['/api/v1/keepers/oauth/attached-tools', { keeper: 'dawn', providers: [] }],
  ])
  const calls = Array.from({ length: 38 }, (_, i) => 40 + i).map(age => ({
    tool: 'github_get_pr_info', ts: at - age, turnRef: 'example#42', executionId: 'example-' + age, durationMs: 80,
  }))
  await page.route(url => url.origin === origin && responses.has(url.pathname), route =>
    route.fulfill({ json: responses.get(new URL(route.request().url()).pathname) }))
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/external-activity'
    && url.searchParams.has('message_for'), route => {
    const id = new URL(route.request().url()).searchParams.get('message_for')
    return route.fulfill({ json: { schema: 'masc.external_activity.v1', next: null,
      entries: entries.filter(row => row.id === id) } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/external-activity'
    && url.searchParams.get('webhooks') === 'problems', route =>
    route.fulfill({ json: { ...activity,
      entries: entries.filter(row => row.service !== 'webhook' || row === refused) } }))
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/external-activity/gate'
    && url.searchParams.get('resolution') === 'reject', route => route.fulfill({ json: {
      identity_operations: [{ keeper: 'dawn', approval_id: 'refusal-1', provider_id: 'github', remote_name: 'get_pr_info' }],
      approval_queue: [], resolution_scope: 'reject',
      recent_resolved: [1, 2, 3].map(n => ({ ...resolved[0], id: 'refusal-' + n, decision: 'reject',
        tool_name: n === 1 ? 'identity_call' : resolved[0].tool_name,
        decision_kind: 'reject', decision_reason: '전송 취소', resolved_at: at - 3600 * n })),
      recent_resolved_page: { returned: 3, matched: 3, limit: 20, window_minutes: 1440,
        truncated: false, scan_exhausted: false },
    } }))
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const query = parseGraphqlRequest(req.url(), { body: req.postData() })
    const data = value => route.fulfill({ json: { data: value } })
    const read = toolCallsRead(req.url(), { body: req.postData() })
    if (read?.kind === 'recent' && read.keeper === 'dawn') return data(toolCallsData(read, { calls }))
    if (read?.kind === 'calls' && read.keeper === 'dawn') {
      return data(toolCallsData(read, { calls: calls.filter(({ ts }) => ts >= read.from && ts < read.until) }))
    }
    switch (query?.op) {
      case 'KeeperIdentityConnectionsQuery':
        if (github.state === null) return route.fulfill({ status: 503, json: { error: 'temporarily unavailable' } })
        return data({ keeperIdentityConnections: query.vars.keepers.map(keeper => ({
          keeper, connections: keeper === 'dawn'
            ? [{ providerId: 'github', providerLabel: 'GitHub', state: github.state, detail: null },
              ...(github.cards ?? [])] : [],
        })) })
      case 'ConnectorQuestionsQuery': {
        const all = query.vars.resolvedWithinMinutes === null
        const older = { id: 'old-dawn', askId: 'earlier', keeperName: 'dawn', viewerCanAnswer: false, askedAt: at - 95000,
          taskId: null, goalId: null, context: '이전 배포 일정', returnsTo: 'SLACK_CONVERSATION',
          questions: [{ questionId: 'q1', header: '배포 일정', prompt: '언제 배포할까요?', mode: 'SINGLE',
            freeText: { allowed: true, hint: null }, choices: [] }],
          resolution: { __typename: 'KeeperAskWithdrawn', reason: '일정 변경', withdrawnAt: at - 93000 } }
        return data({ keeperAsks: { __typename: 'KeeperAsksList', returned: all ? 1 : 0,
          olderByKeeper: all ? [] : [{ keeperName: 'dawn', count: 1 }], asks: all ? [older] : [] } })
      }
      case 'ConnectorPatchActivityQuery':
        return data({ patchbay: { refusedPatches: [], patches: [],
          passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 } } })
      default: return route.fallback()
    }
  })
  return { github, activity, acceptMention: () => { check.received_at = at } }
}

async function checkTargetColumns(page) {
  const targets = await page.locator('.ct-view .ct-stamp').evaluateAll(async stamps => {
    await document.fonts.ready
    return stamps.map(stamp => {
      const box = stamp.querySelector('input')?.getBoundingClientRect()
      const time = stamp.lastElementChild.getBoundingClientRect()
      if (!box) return { time: time.left }
      if (box.right > time.left || box.bottom < time.top || box.top > time.bottom) {
        throw Error('A record selection target moved away from its timestamp')
      }
      return { time: time.left, target: box.left + box.width / 2 }
    })
  })
  const checks = targets.filter(t => t.target !== undefined)
  assert(checks.every(t => Math.abs(t.target - checks[0].target) < 1), 'The selection column shifts between records')
  assert(targets.every(t => Math.abs(t.time - checks[0].time) < 1), 'The time column shifts between records')
  return { targets, checks }
}

// Every record here is from 16:42 to 16:46, so five minutes make two stretches.
// Folding keeps no record on the list, and opening one puts its lines back.
async function checkTimeWindows({ page, list, size, capture, press }) {
  const choice = page.getByRole('combobox', { name: '시간 묶음' })
  const needsFilters = !await choice.isVisible()
  if (needsFilters) await press(page.getByRole('button', { name: '필터 펼치기' }))
  await choice.selectOption('5')
  const windows = list.locator('.ct-window')
  await windows.nth(1).waitFor()
  assert.equal(await windows.count(), 2)
  assert.equal(await list.getByRole('article').count(), 0, 'A folded stretch left a record on the list')
  await capture(page, size + '-connector-windows')
  // The columns hold their place down the list. A phone has no room for them.
  const [later, earlier] = await windows.evaluateAll(lines => lines.map(line => Object.fromEntries(
    Array.from(line.querySelectorAll('.ct-window-count[title]'), cell => [cell.title, cell.getBoundingClientRect().right]))))
  assert(later.Slack && earlier.Slack, 'Both stretches hold Slack records')
  if (size === 'desktop') for (const service of Object.keys(later)) {
    if (earlier[service]) assert.equal(later[service], earlier[service], service + ' moved to another column between two lines')
  }
  for (const line of await windows.all()) {
    assert(await line.evaluate(element => element.scrollWidth <= element.clientWidth + 1), 'A folded stretch runs off its line')
    assert((await line.boundingBox()).height >= 44, 'A folded stretch is too small to tap')
  }
  await press(windows.first())
  await list.locator('.ct-turn-head').waitFor()
  // The thread's earlier message stands in the earlier stretch.
  await list.getByText(/배포 후에 모바일 화면도/).waitFor()
  assert.equal(await list.getByText('새 버전이 올라왔습니다.').count(), 0, 'A stretch holds a message of another one')
  await list.getByRole('list', { name: 'Keeper별로 한 일' }).getByText('dawn', { exact: true }).waitFor()
  assert.equal(await list.getByRole('region', { name: /웹훅 수신/ }).count(), 0, 'Opening one stretch opened the other')
  await capture(page, size + '-connector-window-open')
  await choice.selectOption('')
  await windows.first().waitFor({ state: 'detached' })
  if (needsFilters) await press(page.getByRole('button', { name: '필터 접기' }))
}

// Receipts behind the newest page are only counted, and the calls behind the
// newest fifty cannot be read. Neither may look like nothing happened. Every
// decision is read here, so that only those calls are missing.
async function checkUnreadStretches({ page, origin, activity, list, size, capture, press }) {
  const { entries } = activity
  const last = entries.at(-1)
  const step = Math.floor(last.ts / 300) * 300
  const earlier = Array.from({ length: 100 }, (_, i) => ({ ...last, id: (i + 5000).toString(16).padStart(64, '0'), ts: step - 1 - i }))
  const counts = [
    { at: step, count: 3 }, { at: step - 300, count: 14_000 }, { at: step - 1200, count: 6 },
    { at: step - 300, count: 2, keeper: 'dawn', service: 'slack', kind: 'message' },
  ].map(row => ({ keeper: null, service: 'webhook', kind: 'webhook_in', state: 'received', ...row }))
  const calls = Array.from({ length: 50 }, (_, i) => ({ tool: i < 38 ? 'github_get_pr_info' : 'read',
    ts: entries[0].ts - 40 - i, turnRef: 'example#42', executionId: 'example-' + (40 + i), durationMs: 80 }))
  const routes = [
    [url => url.origin === origin && url.pathname === '/api/v1/external-activity' && !url.searchParams.has('message_for'), route => {
      const rows = new URL(route.request().url()).searchParams.has('from') ? earlier : entries
      return route.fulfill({ json: { ...activity, entries: rows, next: rows.at(-1).id } })
    }],
    [url => url.origin === origin && url.pathname === '/api/v1/external-activity/gate', route => route.fulfill({ json: {
      identity_operations: [], approval_queue: [], recent_resolved: [],
      recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
    } })],
    [url => url.origin === origin && url.pathname === '/api/v1/external-activity/counts', route => {
      const from = Number(new URL(route.request().url()).searchParams.get('from'))
      return route.fulfill({ json: { schema: 'masc.external_activity.counts.v1', step: 300, from, counts: counts.filter(row => row.at >= from) } })
    }],
    [url => url.origin === origin && url.pathname === '/graphql', route => {
      const body = { body: route.request().postData() }
      if (parseGraphqlRequest(route.request().url(), body)?.op === 'ConnectorQuestionsQuery') {
        return route.fulfill({ json: { data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } } } })
      }
      const read = toolCallsRead(route.request().url(), body)
      if (read?.keeper !== 'dawn') return route.fallback()
      if (read.kind === 'calls') return route.fulfill({ status: 503, json: { error: 'temporarily unavailable' } })
      return read.kind === 'recent' ? route.fulfill({ json: { data: toolCallsData(read, { calls }) } }) : route.fallback()
    }],
  ]
  const choose = async minutes => {
    const choice = page.getByRole('combobox', { name: '시간 묶음' })
    const needsFilters = !await choice.isVisible()
    if (needsFilters) await press(page.getByRole('button', { name: '필터 펼치기' }))
    await choice.selectOption(minutes)
    if (needsFilters) await press(page.getByRole('button', { name: '필터 접기' }))
  }
  await choose('5')
  for (const [match, answer] of routes) await page.route(match, answer)
  await page.reload()
  const windows = list.locator('.ct-window')
  const busiest = windows.nth(2)
  await busiest.getByText(/14,002건/).waitFor()
  assert.equal(await windows.count(), 4)
  const cell = (index, service) => windows.nth(index).locator(`.ct-window-count[title^="${service}"]`)
  const github = index => cell(index, 'GitHub')
  assert.equal(await cell(2, 'Webhook').getAttribute('data-partial'), null, 'Counted webhooks look unread')
  assert.equal(await github(0).getAttribute('data-partial'), null, 'A stretch after the oldest read call is complete')
  assert.equal(await github(1).getAttribute('data-partial'), 'true', 'A stretch read in part looks complete')
  assert.match(await github(2).getAttribute('title'), /확인하지 못함/, 'Unread calls look like no calls')
  assert(await github(2).isVisible(), 'The mark of unread calls is hidden')
  for (const line of await windows.all()) {
    assert(await line.evaluate(element => element.scrollWidth <= element.clientWidth + 1), 'A counted stretch runs off its line')
  }
  await capture(page, size + '-connector-unread-stretches')
  await press(busiest)
  await list.getByRole('region', { name: /웹훅 수신 100건/ }).waitFor()
  await busiest.getByText(/14,002건/).waitFor()
  const more = list.getByRole('button', { name: '더 읽기' })
  await more.waitFor()
  if (size === 'phone') assert((await more.boundingBox()).height >= 44, 'Reading on needs a phone touch target')
  await capture(page, size + '-connector-unread-open')
  for (const [match, answer] of routes) await page.unroute(match, answer)
  await choose('')
  await page.reload()
}

export async function checkConnectorRecords({ page, origin, size, capture, choose }) {
  const { github, activity, acceptMention } = await withRecords(page, origin)
  await page.goto(origin + '/dashboard/#' + connectorTimelinePath({ kind: 'records' }))
  const list = page.locator('.ct-list')
  const thread = list.getByRole('region', { name: '스레드 2건' })
  const toggle = thread.locator('.ct-conversation-toggle')
  const group = thread.locator('header').getByRole('checkbox')
  await group.waitFor()
  await list.locator('.ct-turn-head').waitFor()
  await list.locator('.ct-approvals .ct-approval-head').waitFor()
  const hook = list.getByRole('region', { name: /웹훅 수신 85건/ })
  await hook.waitFor()
  await choose('glass')
  await page.mouse.move(0, 0)
  const { targets, checks } = await checkTargetColumns(page)
  assert.equal(checks.length, 4)
  assert.equal(targets.length - checks.length, 3, 'The webhook group, refusal and send have no Keeper to ask')
  console.info('Connector record targets', size, JSON.stringify(targets))
  await capture(page, size + '-connector-records')

  const press = target => size === 'phone' ? target.tap() : target.click()
  await checkTimeWindows({ page, list, size, capture, press })
  await checkUnreadStretches({ page, origin, activity, list, size, capture, press })
  await hook.waitFor()
  const mention = page.locator('.ct-mention-checks')
  await press(mention.locator('summary'))
  const settings = mention.getByRole('link', { name: 'Slack 봇 설정' })
  const readAgain = mention.getByRole('button', { name: '수발신 새로고침' })
  await settings.waitFor()
  assert.equal(await settings.getAttribute('href'), '#' + keeperSlackBotPath('dawn'))
  assert(await mention.evaluate(element => element.scrollWidth <= element.clientWidth + 1))
  if (size === 'phone') {
    for (const control of [mention.locator('summary'), settings, readAgain]) {
      assert((await control.boundingBox()).height >= 44, 'The phone needs a tappable Slack status control')
    }
  }
  await capture(page, size + '-connector-mention-check')
  acceptMention()
  await press(readAgain)
  const recovered = mention.getByText('Slack 멘션 · 재접수 확인', { exact: true })
  await recovered.waitFor()
  assert(await mention.evaluate(element => element.open), 'Refreshing should keep the Slack receipt details open')
  await mention.getByText(/같은 멘션 접수/).waitFor()
  assert.equal(await settings.count(), 0)
  await capture(page, size + '-connector-mention-received')
  await press(mention.locator('summary'))
  const messages = page.getByRole('button', { name: '대화만', exact: true })
  console.info('Connector message button', size, await messages.boundingBox())
  await press(messages)
  await hook.waitFor({ state: 'detached' })
  await group.waitFor()
  assert.equal(await list.locator('.ct-turn-head, .ct-approvals').count(), 0)
  const panels = page.getByRole('group', { name: '타임라인 표시 방식' })
  const openReader = panels.getByRole('button', { name: '결과 패널' })
  const needsFilters = !await openReader.isVisible()
  if (needsFilters) await press(page.getByRole('button', { name: '필터 펼치기' }))
  await press(openReader)
  const panel = page.getByRole('dialog', { name: '기록 상세' })
  const linkedReply = panel.locator('article[data-flow="out"]')
  await press(linkedReply.getByRole('checkbox'))
  assert(await panel.locator('.ct-conv-head input').evaluate(box => box.indeterminate))
  await capture(page, size + '-connector-output-panel')
  if (size === 'desktop') {
    const viewport = page.viewportSize()
    const message = await linkedReply.elementHandle()
    await resizeDashboard(page, { width: 920, height: viewport.height })
    await page.locator('.ct-output-dialog[aria-modal="true"]').waitFor()
    await resizeDashboard(page, viewport)
    await page.locator('.ct-output-side').waitFor()
    assert(await message.evaluate(el => el.isConnected), 'A resize discarded the open result')
    await message.dispose()
  }
  await press(panel.getByRole('button', { name: '다음 기록' }))
  await panel.locator('article[data-flow="in"]').getByRole('checkbox').waitFor()
  assert(!await panel.locator('article[data-flow="in"]').getByRole('checkbox').isChecked())
  await press(panel.getByRole('button', { name: '기록 상세 닫기' }))
  const current = list.locator('.ct-output-line > button').filter({ hasText: 'design' })
  await current.and(page.locator(':focus')).waitFor()
  await press(current)
  await press(panel.getByRole('button', { name: '이전 기록' }))
  assert(await linkedReply.getByRole('checkbox').isChecked())
  // From an open result only the checked reply enters the question.
  const ask = page.getByRole('dialog', { name: 'Keeper에게 묻기' })
  await press(panel.getByRole('button', { name: '선택한 기록으로 묻기' }))
  await press(ask.getByRole('button', { name: '내용 선택' }))
  await press(ask.getByRole('button', { name: '기록 1 메시지 본문 확인' }))
  await ask.getByRole('checkbox', { name: '기록 1 메시지 본문 포함' }).waitFor()
  assert.deepEqual(await ask.locator('.ct-quote-text pre').allTextContents(), ['새 버전이 올라왔습니다.'])
  await press(ask.getByRole('button', { name: '질문 패널 닫기' }))
  assert(await linkedReply.getByRole('checkbox').isChecked())
  await press(panel.getByRole('button', { name: '기록 상세 닫기' }))
  await panel.waitFor({ state: 'detached' })
  await press(panels.getByRole('button', { name: '상세', exact: true }))
  if (needsFilters) await press(page.getByRole('button', { name: '필터 접기' }))
  assert(await group.evaluate(box => box.indeterminate))
  await press(page.getByRole('button', { name: '선택 해제', exact: true }))
  await press(group)
  await page.locator('.ct-ask-bar').getByText('2건 선택', { exact: true }).waitFor()
  await checkTargetColumns(page)
  await capture(page, size + '-connector-messages')
  const outgoing = page.getByRole('button', { name: '발신', exact: true })
  const foldedMessages = !await outgoing.isVisible()
  if (foldedMessages) await press(page.getByRole('button', { name: '필터 펼치기' }))
  await press(outgoing)
  await thread.waitFor({ state: 'detached' })
  await mention.waitFor({ state: 'detached' })
  const sent = list.locator('article[data-flow="out"]')
  await sent.waitFor()
  assert(await sent.getByRole('checkbox').isChecked(), 'The selected reply must remain visible on its own')
  assert.equal(await list.getByText('HTTP 202', { exact: true }).count(), 0, 'A webhook leaked into outgoing messages')
  await press(page.getByRole('button', { name: '전체 대화', exact: true }))
  await group.waitFor()
  if (foldedMessages) await press(page.getByRole('button', { name: '필터 접기' }))
  await press(messages)
  await hook.waitFor()
  assert(await group.isChecked(), 'Leaving the message filter lost the selected thread')
  await press(page.getByRole('button', { name: '선택 해제', exact: true }))
  await press(page.getByRole('button', { name: '웹훅 문제만' }))
  await hook.waitFor({ state: 'detached' })
  await list.getByText('HTTP 403', { exact: true }).waitFor()
  await press(page.getByRole('button', { name: '웹훅 모두 보기' }))
  await hook.waitFor()
  const coverage = page.getByRole('group', { name: '결정 조회 범위' })
  await press(coverage.locator('summary'))
  await coverage.locator('dl').waitFor()
  await capture(page, size + '-connector-coverage')
  await press(coverage.locator('summary'))
  const earlier = coverage.getByRole('button', { name: '과거 질문 1건 더 보기' })
  await press(earlier)
  const withdrawn = list.locator('article[data-outcome="withdrawn"]')
  await withdrawn.getByText('일정 변경', { exact: true }).waitFor()
  await withdrawn.evaluate(element => element.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-connector-withdrawn')
  await press(coverage.getByRole('button', { name: '질문 이력 24시간으로' }))
  await earlier.waitFor()
  const refusals = coverage.getByRole('button', { name: '거절만 보기' })
  // Filter by service alone. The HTTP 403 is a failed delivery, while
  // Gate can find refusals even when its latest page contains approvals only.
  const services = page.getByRole('navigation', { name: '서비스별 활동' })
  const expand = page.getByRole('button', { name: '필터 펼치기' })
  const wasFolded = await expand.isVisible()
  if (wasFolded) await press(expand)
  await press(services.locator('[data-provider="webhook"]'))
  await group.waitFor({ state: 'detached' })
  await list.getByText('HTTP 403', { exact: true }).waitFor()
  assert.equal(await coverage.count(), 0, 'Webhook receipts alone cannot match a decision')
  await capture(page, size + '-connector-service-filter')
  await press(services.locator('[data-provider="masc-gate"]'))
  await list.locator('.ct-approvals .ct-approval-head').waitFor()
  await refusals.waitFor()
  await press(services.getByRole('button', { name: /모든 서비스/ }))
  await group.waitFor()
  if (wasFolded) await press(page.getByRole('button', { name: '필터 접기' }))
  await press(refusals)
  await page.getByText('Gate 거절 · 최근 24시간 · 3건', { exact: true }).waitFor()
  await list.locator('article[data-outcome="rejected"]').nth(2).waitFor()
  await capture(page, size + '-connector-rejections')
  await press(refusals)
  await group.waitFor()
  await press(group)
  assert(await group.isChecked())
  assert.equal(await toggle.getAttribute('aria-expanded'), 'false')
  await press(toggle)
  const children = thread.getByRole('article').getByRole('checkbox')
  assert(await children.first().isChecked() && await children.last().isChecked())
  await press(children.first())
  assert(await group.evaluate(box => box.indeterminate))
  await press(toggle)
  assert(await group.evaluate(box => box.indeterminate))
  await press(toggle)
  assert(!await children.first().isChecked() && await children.last().isChecked())
  await thread.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-connector-thread-selection')
  await press(page.getByRole('button', { name: '선택 해제', exact: true }))
  assert(!await children.last().isChecked())

  // Keep a wide timeline beside the docked question panel. A filtered source
  // is rendered outside the stream, even when it is a normal Slack message.
  if (size === 'desktop') await resizeDashboard(page, { width: 1840, height: 940 })
  const single = list.locator('[data-ct-nav-index] > article[data-flow="in"]').filter({ has: page.getByRole('checkbox') })
  await press(single.getByRole('checkbox'))
  const tools = page.getByRole('button', { name: '도구 호출', exact: true })
  const folded = !await tools.isVisible()
  if (folded) await press(page.getByRole('button', { name: '필터 펼치기' }))
  await press(tools)
  await single.waitFor({ state: 'detached' })
  assert.equal(await tools.getAttribute('aria-pressed'), 'true')
  if (folded) await press(page.getByRole('button', { name: '필터 접기' }))
  await press(page.getByRole('button', { name: 'Keeper에게 묻기', exact: true }))
  const attachments = page.locator('.ct-attachments')
  await press(attachments.locator('summary'))
  const statusOnly = ask.getByRole('button', { name: '상태만' })
  const input = ask.getByRole('textbox', { name: 'Keeper에게 할 질문' })
  const preview = async () => JSON.parse(await ask.locator('.ct-ask-preview pre').textContent())
  const question = '다음 회의에서 어떤 화면을 확인하면 돼?'
  await input.fill(question)
  assert.equal(await statusOnly.getAttribute('aria-pressed'), 'true')
  await press(ask.getByRole('button', { name: '내용 선택' }))
  await press(attachments.getByRole('button', { name: '기록 1 메시지 본문 확인' }))
  const include = attachments.getByRole('checkbox', { name: '기록 1 메시지 본문 포함' })
  await include.waitFor()
  assert.equal((await preview()).message, question, 'Reading a message granted permission to send it')
  await press(include)
  const request = await preview()
  const quote = JSON.parse(request.message.split('\n').at(-1))
  assert.deepEqual(quote, [{ record: 1, kind: '메시지 본문', text: '다음 회의에서 검색 결과 화면을 같이 봐요.' }])
  assert(!JSON.stringify(request.surface_context).includes(quote[0].text))
  await capture(page, size + '-connector-quote')
  if (size === 'desktop') {
    const viewport = page.viewportSize()
    await resizeDashboard(page, { width: 920, height: viewport.height })
    await page.locator('.ct-ask-dialog[aria-modal="true"]').waitFor()
    assert(await include.isVisible() && await include.isChecked(), 'A resize hid the granted text')
    await resizeDashboard(page, viewport)
    await page.locator('.ct-ask-side').waitFor()
    assert.deepEqual(await preview(), request)
  }
  await press(statusOnly)
  assert.equal((await preview()).message, question, 'Switching back retained a quotation')
  // Exercise the real chat client against an intercepted SSE response.
  const posts = []
  await page.route('**/api/v1/keepers/chat/stream', route => {
    const body = route.request().postDataJSON()
    posts.push(body)
    const events = [runStarted({ operationId: body.request_id, state: 'Running', queuedCount: 0 }),
      { type: 'TEXT_MESSAGE_CONTENT', delta: '다음 회의에서 함께 볼 화면은 **검색 결과 화면**입니다. [기록 1](#ct-record-1)' },
      runFinished()]
    return route.fulfill({ contentType: 'text/event-stream',
      body: events.map(event => new TextDecoder().decode(chatFrame(event))).join('') })
  })
  await press(ask.getByRole('button', { name: '내용 선택' }))
  await press(attachments.getByRole('button', { name: '기록 1 메시지 본문 확인' }))
  await press(include)
  await press(ask.getByRole('button', { name: '보내기', exact: true }))
  const link = ask.getByRole('link', { name: '기록 1', exact: true })
  await link.waitFor()
  assert.equal(posts.length, 1)
  assert.equal(posts[0].name, 'dawn')
  assert.equal(posts[0].message, request.message)
  assert.deepEqual(posts[0].surface_context, request.surface_context)
  assert.equal((await preview()).message, '', 'A second question retained the quotation')
  await capture(page, size + '-connector-answer')
  await press(link)
  const source = page.locator('.ct-cited-outside [data-cited]')
  await source.locator('.ct-message').waitFor()
  const cited = await checkTargetColumns(page)
  assert.equal(cited.checks.length, 2, 'Expected both the selected source and the filtered turn')
  const placement = await source.evaluate(article => {
    const bounds = selector => article.querySelector(selector).getBoundingClientRect()
    const body = bounds('.ct-message')
    return { gap: body.top - bounds('.ct-line').bottom, inset: body.left - bounds('.ct-service').left }
  })
  assert(placement.gap >= -1, 'The cited message was placed beside its header')
  if (size === 'desktop') assert(Math.abs(placement.inset) < 1, 'The cited message did not line up with its service')
  assert.equal(await single.count(), 0, 'Opening a citation removed the active filter')
  console.info('Connector citation', size, JSON.stringify({ ...placement, targets: cited.targets }))
  await capture(page, size + '-connector-citation')

  // Return from a failed call to all the connector calls of that exact
  // turn, including the success before the start of the summary.
  let from
  let until
  await page.route(url => url.origin === origin && url.pathname.endsWith('/activity-summary'), route => {
    const url = new URL(route.request().url())
    from = Number(url.searchParams.get('from'))
    until = Number(url.searchParams.get('until'))
    const keeper = url.pathname.split('/').at(-2)
    const failed = keeper === 'dawn'
    return route.fulfill({ json: {
      keeper, from, until, calls: failed ? 1 : 0, calls_outside_turns: 0,
      truncated: false, ledger_from: 0, counted_from: from, turns: [],
      attention: failed ? [{ kind: 'failed_calls', failure_class: 'runtime_failure', calls: 1 }] : [],
    } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const read = toolCallsRead(route.request().url(), { body: route.request().postData() })
    const turn = read?.turnRef === 'example#27'
    if (read?.keeper !== 'dawn' || (!turn && read.kind !== 'failures')) return route.fallback()
    const call = { tool: 'github_get_pr_info', ts: from, turnRef: 'example#27', durationMs: 5004, outcome: 'FAILED' }
    return route.fulfill({ json: { data: toolCallsData(read, turn
      ? { from: from - 3, until: from + 1, calls: [{ ...call, ts: from - 2, outcome: 'SUCCEEDED' }, call] }
      : { calls: [call] }) } })
  })
  await page.reload()
  await list.locator('.ct-turn-head').waitFor()
  const summary = page.getByRole('button', { name: '요약', exact: true })
  if (!await summary.isVisible()) await press(page.getByRole('button', { name: '필터 펼치기' }))
  await press(summary)
  await press(page.locator('.as-failures'))
  const context = list.getByRole('button', { name: '같은 턴의 호출 보기' })
  await context.waitFor()
  await capture(page, size + '-connector-failures')
  await press(context)
  const both = list.getByRole('group', { name: /턴 #27 · 보이는 호출 2건/ })
  await press(both.locator('.ct-turn-toggle'))
  await both.getByRole('article').last().waitFor()
  assert.equal(await both.getByRole('article').count(), 2)
  await capture(page, size + '-connector-failed-turn')
  await press(page.getByRole('button', { name: '기간의 실패 목록으로' }))
  await context.waitFor()

  const at = Date.parse('2026-12-09T16:45:59+09:00') / 1000
  const fromJack = 'domain:tasks.out.task_done'
  const toJack = 'keeper:dawn.in.inbox'
  const reads = []
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    const query = parseGraphqlRequest(req.url(), { body: req.postData() })
    const data = value => route.fulfill({ json: { data: value } })
    if (query?.op === 'ConnectorPatchActivityQuery') return data({ patchbay: {
      refusedPatches: [], passageRecord: { readError: null, unreadQueues: [], oldestAt: at - 86400, unreadableLineCount: 2 },
      patches: [{ id: 'site', name: '전시 안내', revision: 'e'.repeat(64),
        cables: [{ id: 'send', fromJack, toJack, lastFiredAt: at, passage: null }] }],
    } })
    if (query?.op !== 'PatchbayCablePassagesQuery') return route.fallback()
    reads.push(query.vars)
    return data({ patchbayCablePassages: {
      __typename: 'PatchbayCablePassageLines', total: 2, currentCursor: 'first', nextCursor: null,
      waiting: null, unreadQueues: [], pinnedKeeperReadable: false,
      newest: ['완료 알림', '신청 확인'].map((subjectKey, i) => ({
        at: at - i * 60, subjectKey, channelId: null, keeperName: 'dawn', outcome: 'DELIVERED',
        eventRef: (i ? 'f' : 'd').repeat(64), undelivered: null, refusalDetail: null, inQueue: false,
        patchRevision: i === 0 ? 'e'.repeat(64) : null, verificationId: null, turnHistory: null,
      })),
    } })
  })
  await page.goto(origin + '/dashboard/#' + connectorTimelinePath({ kind: 'patch', id: 'site' }))
  await page.reload()
  const open = list.getByRole('button', { name: '전시 안내 · send · 마지막 신호 · 통과 기록' })
  await open.waitFor()
  assert.equal(reads.length, 0)
  await press(open)
  const log = list.getByRole('region', { name: '이 케이블의 통과 기록' })
  await log.getByText('완료 알림', { exact: true }).waitFor()
  await log.getByText('신청 확인', { exact: true }).waitFor()
  await log.getByText(/읽지 못한 줄 2개/).waitFor()
  assert.equal(await coverage.count(), 0, 'A patch scope cannot match an Ask or a Gate resolution')
  const form = log.getByRole('form', { name: '실행 이력 검색' })
  const search = await form.getByRole('button', { name: '검색', exact: true }).boundingBox()
  const clear = await form.getByRole('button', { name: '초기화', exact: true }).boundingBox()
  assert(search && clear && search.x + search.width <= clear.x && Math.abs(search.y - clear.y) < 1,
    'The two history actions should be usable side by side')
  assert(await form.evaluate(el => el.scrollWidth <= el.clientWidth), 'Passage filters spill outside the form')
  assert.deepEqual(reads.map(({ patchId, cableId, fromJack, toJack }) =>
    [patchId, cableId, fromJack, toJack]), [['site', 'send', fromJack, toJack]])
  await log.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, size + '-connector-cable-history')
  await press(open)
  await log.waitFor({ state: 'detached' })
  await press(open)
  await press(log.getByRole('button', { name: '완료 알림' }))
  await log.getByText('배선 판본 · 최근 읽은 저장본과 같음').waitFor()
  await press(log.getByRole('button', { name: '성과 비교 근거로 선택' }))
  await press(log.getByRole('link', { name: '업무 성과 비교에서 연결하기' }))
  const study = page.getByTestId('patchbay-course')
  await study.getByRole('region', { name: '연결할 신호' }).waitFor()
  assert(!page.url().includes('d'.repeat(64)))
  await study.getByLabel('비교할 업무 조합').selectOption('55')
  const button = name => study.getByRole('button', { name, exact: true })
  // The action bar is above the expanded receipt. Finish the scroll before
  // tapping and verify its centre is reachable on the painted frame.
  const reach = async control => {
    await control.evaluate(async element => {
      element.scrollIntoView({ block: 'center', behavior: 'instant' })
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
      const rect = element.getBoundingClientRect()
      const point = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
      if (!point || !element.contains(point)) throw new Error('Study control covered: ' + element.textContent)
    })
  }
  const useControl = async control => {
    await reach(control)
    await press(control)
  }
  const exported = async () => {
    const download = button('기록 내보내기')
    await reach(download)
    const [file] = await Promise.all([page.waitForEvent('download'), press(download)])
    const path = await file.path()
    assert.ok(path)
    return JSON.parse(await readFile(path, 'utf8'))
  }
  await press(button('과거 기록 비교'))
  await press(button('비교 시작'))
  await study.getByLabel('업무 ID').fill('example-review')
  await study.getByLabel('입력 구분').selectOption('practice')
  await study.getByLabel('관찰한 집단').selectOption('candidate')
  await press(button('업무 등록'))
  await study.getByText('내보내기 형식 · v1', { exact: true }).waitFor()
  const initial = await exported()
  assert.equal(initial.format, 'masc.patchbay.study.v1')
  assert.ok(!('passages' in initial.entries[0]))
  await useControl(button('이 업무에 신호 연결'))
  const linked = study.getByRole('region', { name: '업무의 신호 근거' })
  await linked.getByText(/집계와 업무 상태는 그대로/).waitFor()
  await press(linked.locator('summary').first())
  await press(linked.getByText('경로와 식별값'))
  await linked.getByText('d'.repeat(64)).waitFor()
  await linked.getByText('e'.repeat(64)).waitFor()
  assert.equal(await linked.getByText('완료 알림').count(), 0)
  await study.getByText('측정 0 / 등록 1건').waitFor()
  await linked.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await linked.evaluate(el => el.scrollWidth <= el.clientWidth + 1))
  await capture(page, size + '-connector-study-evidence')
  await useControl(button('비교 닫기'))
  await button('이 탭의 비교 기록 지우기').waitFor()
  await useControl(button('계속 작성'))
  await button('이 탭의 비교 기록 지우기').waitFor({ state: 'detached' })
  await linked.getByText('d'.repeat(64)).waitFor()
  await study.getByText(/내보내기 형식 · v2/).waitFor()
  const attached = await exported()
  assert.equal(attached.format, 'masc.patchbay.study.v2')
  assert.equal(attached.entries[0].passages[0].event, 'd'.repeat(64))
  assert.equal(attached.entries[0].passages[0].patchRevision, 'e'.repeat(64))
  await useControl(linked.getByRole('button', { name: '업무에서 신호 연결 해제' }))
  await study.getByText('내보내기 형식 · v1', { exact: true }).waitFor()
  assert.deepEqual(await exported(), initial)
  await useControl(button('비교 닫기'))
  await useControl(button('이 탭의 비교 기록 지우기'))
  await button('비교 시작').waitFor()

  // A failed read must preserve the saved service. A deep link would keep
  // its own choice even after a confirmed detach and mask this regression.
  await page.goto(origin + '/dashboard/#' + connectorTimelinePath({ kind: 'records' }))
  await list.locator('.ct-turn-head').waitFor()
  if (await expand.isVisible()) await press(expand)
  await press(page.getByRole('button', { name: '전체 활동', exact: true }))
  await group.waitFor()
  const provider = services.locator('button[data-provider="github"]')
  await press(provider)
  const selected = page.getByRole('button', { name: 'GitHub 필터 해제', exact: true })
  await selected.waitFor()
  github.state = null
  await page.reload()
  const retry = page.locator('.ct-notice').getByRole('button', { name: '다시 불러오기', exact: true })
  await retry.waitFor()
  await selected.waitFor()
  const incomplete = page.getByRole('status').filter({ hasText: '조회가 불완전합니다' })
  await incomplete.waitFor()
  assert.equal(await refusals.count(), 0)
  const warning = page.locator('.ct-connection-issue').getByRole('alert')
  await page.locator('.ct-count').filter({ hasText: '조회 불완전' }).waitFor()
  const [messageBox, retryBox] = await Promise.all([warning.boundingBox(), retry.boundingBox()])
  assert(messageBox && retryBox && messageBox.x + messageBox.width < retryBox.x
    && retryBox.x + retryBox.width <= page.viewportSize().width, 'The retry action should be separate and reachable')
  if (size === 'phone') {
    assert(retryBox.height >= 44, 'The retry action needs a phone touch target')
    assert(await incomplete.evaluate(async el => {
      await document.fonts.ready
      const range = document.createRange()
      range.selectNodeContents(el)
      const last = [...range.getClientRects()].at(-1)
      return last && el.contains(document.elementFromPoint(last.left + last.width / 2, last.bottom - 1))
    }), 'The bottom navigation covers the last line of the incomplete result')
  }
  await capture(page, size + '-connector-service-unavailable')

  github.state = 'OFF'
  await press(retry)
  await retry.waitFor({ state: 'detached' })
  await list.locator('.ct-turn-head').waitFor()
  assert.equal(await provider.getAttribute('aria-pressed'), 'true')
  await press(refusals)
  const rejected = list.locator('article[data-outcome="rejected"]')
  await rejected.getByRole('button', { name: 'GitHub만 보기' }).waitFor()
  assert.equal(await rejected.count(), 1, 'Other Gate refusals leaked into the restored service')
  await coverage.getByRole('status').filter({ hasText: '3건 중 1건 일치' }).waitFor()
  await capture(page, size + '-connector-service-restored')
  await press(refusals)
  await list.locator('.ct-turn-head').waitFor()
  await press(selected)
  await group.waitFor()

  // Complete answers of three successful tool calls. A severity belongs
  // to its log line, and an empty Gmail result cannot confirm later labels.
  github.cards = ['Railway', 'Datadog', 'Gmail'].map(providerLabel => ({
    providerLabel, providerId: providerLabel.toLowerCase(), state: 'ON', detail: null,
  }))
  const results = new Map([
    ['logs', { resultType: 'complete', content: [], structuredContent: {
      resultType: 'rows', environment: { name: 'staging' }, warnings: [],
      rows: { columns: ['timestamp', 'level', 'message'].map(name => ({ name })),
        rows: [['16:46:01', 'info', '배포 요청을 받았습니다.'], ['16:46:02', 'error', '목록 조회 시간 초과'],
          ['16:46:03', 'warn', '잠시 후 다시 시도합니다.']], hasMore: { older: false, newer: false } },
    } }],
    ['alerts', { data: [{ attributes: { status: 'emergency', service: 'worker', message: '작업 중단' } },
      { attributes: { status: 'info', service: 'worker', message: '시작' } }] }],
    ['label', {}],
  ])
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const read = toolCallsRead(route.request().url(), { body: route.request().postData() })
    if (read?.kind !== 'recent' || read.keeper !== 'dawn') return route.fallback()
    return route.fulfill({ json: { data: toolCallsData(read, { calls: [
      { tool: 'railway_railql-query', ts: at + 20, executionId: 'logs', durationMs: 50 },
      { tool: 'datadog_search_logs', ts: at + 15, executionId: 'alerts', durationMs: 50 },
      { tool: 'gmail_label_thread', ts: at + 10, executionId: 'label', durationMs: 50,
        input: { threadId: 'demo-35', labelIds: ['INBOX', 'Label_5'], token: 'private-value' } },
    ] }) } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/dawn/tool-result', route => {
    const id = new URL(route.request().url()).searchParams.get('execution_id')
    if (!results.has(id)) return route.fallback()
    const content = JSON.stringify(results.get(id))
    const bytes = new TextEncoder().encode(content).length
    return route.fulfill({ json: { state: 'page', keeper: 'dawn', execution_id: id, recorded_bytes: bytes,
      page: { ok: true, encoding: 'utf-8', content, offset: 0, next_offset: bytes, total_bytes: bytes, eof: true } } })
  })
  await page.reload()
  await list.locator('article[data-flow="tool"]').first().waitFor()
  // On narrow screens the layout switch stays visible when flow filters fold.
  if (!await tools.isVisible()) await press(expand)
  if (await tools.getAttribute('aria-pressed') !== 'true') await press(tools)
  await thread.waitFor({ state: 'detached' })
  await press(openReader)
  const logs = panel.getByRole('region', { name: '조회한 로그' })
  await logs.getByText('배포 요청을 받았습니다.').waitFor()
  await capture(page, size + '-connector-railway')
  await press(logs.getByRole('button', { name: /오류만/ }))
  assert.deepEqual(await logs.locator('pre').allTextContents(), ['목록 조회 시간 초과'])
  await press(panel.getByRole('button', { name: '다음 기록' }))
  await logs.getByText('작업 중단').waitFor()
  await press(logs.getByRole('button', { name: /오류만/ }))
  assert.deepEqual(await logs.locator('pre').allTextContents(), ['작업 중단'])
  await capture(page, size + '-connector-datadog')
  await press(panel.getByRole('button', { name: '다음 기록' }))
  await panel.getByText('Label_5', { exact: true }).waitFor()
  assert(!(await panel.innerText()).includes('private-value'))
  await capture(page, size + '-connector-gmail')
}
