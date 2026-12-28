import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { SETTLE_MS } from '../src/lib/settled-press.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { confirmed, goal, nodeId, proven } from '../src/test-support/inbox-confirmation-journey.ts'
import { graphqlOperation, parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { keeperToolApprovalsData } from '../src/test-support/keeper-tool-approvals.ts'
import { gqlDashboardGateData, gqlDashboardGatePendingItem, gqlKeeperAsksListData } from '../src/test-support/gate-graphql.ts'

export async function checkInboxReturn({ page, origin, size, directory, capture, kind, late, quickFirst, lost }) {
  const name = size + '-inbox-ack-' + kind + (lost ? '-lost' : late ? '-late' : quickFirst ? '-quick' : '')
  const first = kind === 'goal' ? 'Goal a' : kind + '-a'
  const next = kind === 'goal' ? 'Goal b' : kind + '-b'
  const posts = []
  const events = []
  const stats = { size, kind, late, quickFirst, lost, viewport: page.viewportSize(), posts, events }
  const path = kind === 'gate' ? '/api/v1/dashboard/gate/resolve' : '/api/v1/keepers/tool-approval'
  const writesHere = url => url.origin === origin && url.pathname === path
  const isWrite = req => kind === 'goal'
    ? graphqlOperation(req.url(), { body: req.postData() }) === 'GoalConfirmMutation'
    : writesHere(new URL(req.url()))
  const currentList = kind === 'gate' ? 'DashboardGateQuery' : 'KeeperToolApprovalsQuery'
  const { promise: refreshing, resolve: startedRead } = Promise.withResolvers()
  const { promise: fresh, resolve: answerRead } = Promise.withResolvers()
  const now = Math.floor(Date.now() / 1000)
  let accepted = false
  let retrying = false
  let release
  const held = new Promise(resolve => { release = resolve })
  const waiting = type => kind !== type || (lost && accepted) ? [] : accepted ? [next] : [first, next]
  const askedAt = id => now - (id === first ? 120 : 30)

  await page.clock.install()
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const op = graphqlOperation(req.url(), { body: req.postData() })
    const reply = data => route.fulfill({ json: { data } })
    if (lost && accepted && op === currentList) {
      stats.reads = (stats.reads ?? 0) + 1
      if (!retrying) return reply({})
      startedRead()
      await fresh
    }
    if (late && accepted && op === currentList) {
      startedRead()
      await fresh
    }
    if (kind === 'goal') {
      if (op === 'InboxGoalsQuery') {
        const a = goal('a', 'AWAITING_CONFIRMATION', proven('a'))
        const b = goal('b', 'AWAITING_CONFIRMATION', proven('b', '2026-12-08T01:31:00Z'))
        return reply({ planning: { __typename: 'PlanningSnapshot', goals: accepted ? [b] : [a, b] } })
      }
      if (op === 'GoalConfirmMutation') {
        const { input } = parseGraphqlRequest(req.url(), { body: req.postData() }).vars
        posts.push({ method: req.method(), id: input.goalId, decision: input.requestId })
        events.push('sent')
        await held
        accepted = true
        events.push('received')
        return reply({ confirmGoal: { __typename: 'GoalConfirmed', goal: goal('a', 'COMPLETED', confirmed('a')) } })
      }
    }
    if (op === 'KeeperToolApprovalsQuery') return reply(keeperToolApprovalsData(waiting('tool').map(id => ({
      approvalId: id, toolCallId: 'call-' + id, keeperName: 'dawn', tool: id, askedAt: askedAt(id),
    }))))
    if (op === 'KeeperAsksOpenQuery') return reply(gqlKeeperAsksListData())
    if (op === 'DashboardGateQuery') return reply(gqlDashboardGateData({
      generatedAt: new Date(now * 1000).toISOString(),
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueReady',
        items: waiting('gate').map(id => gqlDashboardGatePendingItem({
          approvalId: id, keeperName: 'dawn', toolName: id, sequence: id === first ? 1 : 2,
          requestedAt: askedAt(id), waitingSec: now - askedAt(id),
        })),
      },
    }))
    return route.fallback()
  })
  if (kind !== 'goal') await page.route(writesHere, async route => {
    const req = route.request()
    const body = req.postDataJSON()
    posts.push({ method: req.method(), id: body.approval_id ?? body.id, decision: body.decision })
    events.push('sent')
    await held
    accepted = true
    if (lost) {
      events.push('unknown')
      return route.fulfill({ status: 503, json: { error: 'delivery failed' } })
    }
    events.push('received')
    await route.fulfill({ json: kind === 'gate' ? {
      ok: true, id: body.id, decision: body.decision, rule_id: null, rule_expires_at: null,
      audit_receipts: [{ event: 'resolved', recorded: true }],
    } : { ok: true, settled: true } })
  })

  const heading = page.locator('.wk-inbox-shell .md-detail .wk-heading')
  const button = page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok')
  const strip = page.getByTestId('fast-approval-strip')
  const yes = strip.getByRole('button', { name: /^승인 Y$/ })
  const no = strip.getByRole('button', { name: /^거절 N$/ })
  const jump = strip.getByRole('button', { name: /Shift\+J$/ })
  const buttonBox = button => button.evaluate(btn => {
    const rect = btn.getBoundingClientRect()
    return { disabled: btn.disabled, width: rect.width, height: rect.height,
      hit: btn.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)) }
  })
  const checkStrip = async (stage, tool, disabled) => {
    const title = strip.locator('code.ap-fast-tool')
    await title.filter({ hasText: tool }).waitFor()
    const state = {
      tool: await title.textContent(),
      buttons: [await buttonBox(yes), await buttonBox(no)],
      jump: await buttonBox(jump),
    }
    stats[stage] = state
    assert.equal(state.tool, tool)
    assert.deepEqual(state.buttons.map(btn => btn.disabled), [disabled, disabled])
    assert(state.buttons.every(btn => btn.width > 0 && btn.height > 0 && (disabled || btn.hit)))
    assert.equal(state.jump.disabled, false)
    assert.equal(state.jump.hit, true)
  }
  const open = async () => {
    const row = page.locator('.wk-inbox-shell button.wk-row-btn').filter({ hasText: first })
    await row.waitFor()
    await row.click()
    await heading.filter({ hasText: first }).waitFor()
    assert.equal(await heading.textContent(), first)
  }
  const measure = async step => {
    await button.scrollIntoViewIfNeeded()
    await capture(page, name + '-' + step)
    stats[step] = await button.evaluate(el => {
      const pane = el.closest('.md-detail')
      const rect = el.getBoundingClientRect()
      const heading = pane.querySelector('.wk-heading')
      const target = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
      const current = document.querySelector('.wk-inbox-shell button.wk-row-btn[data-selected=true] .wk-row-title')
      return { heading: heading.textContent, selected: current?.textContent, focus: document.activeElement === heading,
        label: el.innerText.trim(), disabled: el.disabled, x: rect.x, y: rect.y, w: rect.width, h: rect.height, hit: el.contains(target),
        paneWidth: pane.clientWidth, overflow: pane.scrollWidth - pane.clientWidth,
        pageOverflow: document.documentElement.scrollWidth - innerWidth,
        over: Boolean(document.querySelector('[data-testid="inbox-over"]')),
        status: document.querySelector('.wk-inbox-shell .wk-status-pill[role=status]')?.title ?? null }
    })
    events.push(step)
  }
  const go = async path => page.evaluate(hash => { location.hash = hash }, path)
  try {
    await page.goto(origin + '/dashboard/#' + ROUTE.workInbox, { waitUntil: 'domcontentloaded' })
    await open()
    await page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok:enabled').waitFor()
    const onDesktop = kind === 'tool' && size === 'desktop'
    if (onDesktop) await checkStrip('topBefore', first, false)
    // Same press interval as useSettled and the work.test.ts stillClock cases.
    await page.clock.fastForward(SETTLE_MS)
    await Promise.all([
      page.waitForRequest(req => req.method() === 'POST' && isWrite(req)),
      (quickFirst || (lost && onDesktop) ? yes : button).click(),
    ])
    await page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok:disabled').waitFor()
    if (onDesktop) {
      await checkStrip('topSent', first, true)
      await heading.focus()
      await page.keyboard.press('n')
      await no.evaluate(el => el.click())
    }
    if (lost) {
      release()
      const pane = page.locator('.wk-inbox-shell .md-detail')
      const retry = pane.getByRole('button', { name: '승인 목록 다시 읽기' })
      await retry.waitFor()
      const checkPending = async (stage, element) => {
        await element.scrollIntoViewIfNeeded()
        await capture(page, name + '-' + stage)
        const box = await element.evaluate(el => {
          const rect = el.getBoundingClientRect()
          const target = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
          const pane = el.closest('.md-detail')
          return {
            label: el.innerText.trim(), w: rect.width, h: rect.height, hit: el.contains(target),
            paneWidth: pane.clientWidth, overflow: pane.scrollWidth - pane.clientWidth,
            pageOverflow: document.documentElement.scrollWidth - innerWidth,
            heading: pane.querySelector('.wk-heading').textContent,
            actions: pane.querySelectorAll('button.wk-btn-ok, button.wk-btn-danger').length,
            over: !!pane.querySelector('[data-testid="inbox-over"]'),
          }
        })
        stats[stage] = box
        events.push(stage)
        assert.equal(box.actions, 0)
        assert.equal(box.heading, first)
        assert.equal(box.pageOverflow, 0)
        assert.equal(box.overflow, 0)
        assert.equal(box.over, stage === 'ended')
        if (stage === 'retry') assert.equal(box.hit, true)
      }
      await checkPending('retry', retry)
      await heading.focus()
      await page.keyboard.press('n')
      assert.equal(stats.reads, 1)
      retrying = true
      await (onDesktop ? retry.click() : retry.tap())
      await refreshing
      const waiting = pane.getByRole('status').filter({ hasText: '승인 요청을 다시 확인하는 중입니다.' })
      await waiting.waitFor()
      await checkPending('checking', waiting)
      await page.keyboard.press('y')
      answerRead()
      const ended = pane.getByTestId('inbox-over')
      await ended.waitFor()
      await checkPending('ended', ended)
      assert.equal(stats.reads, 2)
      assert.deepEqual(posts, [{ method: 'POST', id: first, decision: 'approve' }])
      assert.deepEqual(events, ['sent', 'unknown', 'retry', 'checking', 'ended'])
      stats.passed = true
      return
    }
    await go(ROUTE.knowledgeBoard)
    await page.locator('button.kn-board-row').first().waitFor()
    await page.locator('.wk-inbox-shell').waitFor({ state: 'detached' })
    events.push('away')
    if (late) {
      const nextRead = page.waitForRequest(req => graphqlOperation(req.url(), { body: req.postData() }) === currentList)
      release()
      await Promise.all([refreshing, nextRead])
      await go(ROUTE.workInbox)
      const oldRow = page.locator('.wk-inbox-shell button.wk-row-btn').filter({ hasText: first })
      await oldRow.waitFor()
      await capture(page, name + '-refresh')
      stats.refresh = await oldRow.evaluate(el => ({
        row: el.querySelector('.wk-row-title').textContent, selected: el.dataset.selected,
        heading: document.querySelector('.wk-inbox-shell .md-detail .wk-heading')?.textContent ?? null,
        over: Boolean(document.querySelector('[data-testid="inbox-over"]')),
        pageOverflow: document.documentElement.scrollWidth - innerWidth,
      }))
      events.push('refresh')
      answerRead()
      const selected = page.locator('.wk-inbox-shell button.wk-row-btn[data-selected=true]').filter({ hasText: next })
      await selected.waitFor()
      if (size !== 'desktop') await selected.click()
      await heading.filter({ hasText: next }).waitFor()
      await page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok:enabled').waitFor()
      await measure('after')
      if (onDesktop) await checkStrip('topAfter', next, false)
      assert.equal(stats.refresh.selected, 'false')
      assert.equal(stats.refresh.heading, null)
      assert.equal(stats.refresh.over, false)
      assert.equal(stats.refresh.pageOverflow, 0)
      assert.equal(stats.after.heading, next)
      assert.equal(stats.after.over, false)
      assert.equal(stats.after.disabled, false)
      assert.equal(stats.after.hit, true)
      assert.equal(stats.after.overflow, 0)
      assert.equal(stats.after.pageOverflow, 0)
      assert.deepEqual(posts, [{ method: 'POST', id: first, decision: 'approve' }])
      assert.deepEqual(events, ['sent', 'away', 'received', 'refresh', 'after'])
      stats.passed = true
      return
    }
    await go(ROUTE.workInbox)
    await open()
    await page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok:disabled').waitFor()
    await page.clock.fastForward(SETTLE_MS)
    if (onDesktop) {
      await checkStrip('topPending', first, true)
      await heading.focus()
      await page.keyboard.press('n')
      await yes.evaluate(el => el.click())
    }
    await button.evaluate(el => el.click())
    await measure('pending')
    assert.equal(accepted, false)
    assert.equal(stats.pending.heading, first)
    assert.equal(stats.pending.disabled, true)
    assert.equal(stats.pending.over, false)
    await heading.focus()
    release()
    await heading.filter({ hasText: next }).waitFor()
    await page.locator('.wk-inbox-shell .md-detail button.wk-btn-ok:enabled').waitFor()
    await measure('after')
    if (onDesktop) await checkStrip('topAfter', next, false)
    assert.equal(stats.after.heading, next)
    assert.equal(stats.after.disabled, false)
    assert.equal(stats.after.over, false)
    assert.equal(stats.after.focus, true)
    if (kind === 'goal') {
      assert.equal(stats.pending.label, '확정 중…')
      assert.equal(stats.after.label, '최종 완료 확정')
      assert.deepEqual(posts, [{ method: 'POST', id: nodeId('a'), decision: 'vr-a' }])
    } else {
      assert.deepEqual(posts, [{ method: 'POST', id: first, decision: 'approve' }])
    }
    assert.deepEqual(events, ['sent', 'away', 'pending', 'received', 'after'])
    for (const m of [stats.pending, stats.after]) {
      assert(m.paneWidth > 0 && m.w > 0 && m.h > 0)
      assert.equal(m.overflow, 0)
      assert.equal(m.pageOverflow, 0)
    }
    assert.equal(stats.after.hit, true)
    stats.passed = true
  } finally {
    release()
    answerRead()
    console.info(name, JSON.stringify(stats))
    await writeFile(join(directory, name + '.json'), JSON.stringify(stats, null, 2))
  }
}
