import assert from 'node:assert/strict'
import { SETTLE_MS } from '../src/lib/settled-press.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperToolApprovalsData } from '../src/test-support/keeper-tool-approvals.ts'

async function openQueue({ page, origin, size }, tools) {
  const now = Math.floor(Date.now() / 1000)
  const waits = tools.map((tool, i) => ({
    approvalId: tool, keeperName: 'dawn', toolCallId: 'call-' + tool, tool, askedAt: now - 60 + i,
  }))
  const decisions = []
  await page.clock.install()
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'KeeperToolApprovalsQuery') return route.fallback()
    const pending = waits.filter(wait => !decisions.some(d => d.approval_id === wait.approvalId))
    return route.fulfill({ json: { data: keeperToolApprovalsData(pending) } })
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/tool-approval', route => {
    const request = route.request()
    assert.equal(request.method(), 'POST')
    decisions.push(request.postDataJSON())
    return route.fulfill({ json: { settled: true } })
  })
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeBoard, { waitUntil: 'domcontentloaded' })
  const strip = page.getByTestId('fast-approval-strip')
  const title = strip.locator('.ap-fast-tool')
  const press = button => size === 'phone' ? button.tap() : button.click()
  await title.filter({ hasText: waits[0].tool }).waitFor()
  return { waits, decisions, strip, title, press }
}

/** The first receipt stays visible while the next decision is made. */
export async function checkApprovalNotice({ page, origin, size, capture }) {
  const { waits, decisions, strip, title, press } = await openQueue({ page, origin, size }, ['first-tool', 'next-tool'])
  await page.clock.fastForward(SETTLE_MS)
  await press(strip.getByRole('button', { name: /^승인( Y)?$/ }))
  await title.filter({ hasText: waits[1].tool }).waitFor()
  const receipt = page.locator('.ap-toast--success').filter({ hasText: waits[0].tool })
  // Focus pauses dismissal. A slow run must not succeed by outliving the notice.
  await receipt.getByRole('button', { name: '닫기' }).focus()
  await page.clock.fastForward(SETTLE_MS)
  await capture(page, size + '-inbox-next-under-notice')
  const notice = await receipt.boundingBox()
  const line = await strip.boundingBox()
  assert(notice && line)
  const gap = notice.y - (line.y + line.height)
  const buttons = await strip.getByRole('button').evaluateAll(controls => controls.map(button => {
    const { x, y, width, height } = button.getBoundingClientRect()
    const hit = document.elementFromPoint(x + width / 2, y + height / 2)
    return { label: button.innerText.trim(), width, height, reachable: button.contains(hit) && !button.matches(':disabled') }
  }))
  console.info('Approval notice', size, JSON.stringify({ line, notice, gap, buttons }))
  assert(gap >= 0, 'The receipt must start below the waiting line')
  assert.equal(buttons.length, 3)
  assert(buttons.every(button => button.reachable))
  await press(strip.getByRole('button', { name: /^거절( N)?$/ }))
  await page.locator('.ap-toast--warning').filter({ hasText: waits[1].tool }).waitFor()
  assert.deepEqual(decisions, waits.map((wait, i) => ({
    name: wait.keeperName, tool_call_id: wait.toolCallId, approval_id: wait.approvalId,
    decision: i === 0 ? 'approve' : 'deny',
  })))
}

/** A short window still admits a real Tab traversal, dismissal and navigation. */
export async function checkApprovalStack({ page, origin, size, capture }) {
  const phone = size === 'phone'
  const tools = Array.from({ length: 5 }, (_, i) =>
    'record-' + (i + 1) + '-' + 'a_long_tool_name_to_wrap_'.repeat(5))
  const remaining = 'waiting-for-a-decision'
  const { waits, decisions, strip, title, press } =
    await openQueue({ page, origin, size }, [...tools, remaining])
  const host = page.locator('.ap-toast-host')
  const close = host.getByRole('button', { name: '닫기' })
  const expected = waits.slice(0, -1).map(wait => ({
    name: wait.keeperName, tool_call_id: wait.toolCallId, approval_id: wait.approvalId, decision: 'approve',
  }))
  const captureStep = step => capture(page, size + '-inbox-stacked-' + step)
  const metrics = { viewport: page.viewportSize(), phone, steps: [] }
  const observe = async (step, active) => {
    const state = await host.evaluate((node, step) => {
      const box = node.getBoundingClientRect()
      const stage = node.closest('.ap-stage').getBoundingClientRect()
      const line = document.querySelector('[data-testid="fast-approval-strip"]').getBoundingClientRect()
      const buttons = [...node.querySelectorAll('button.ap-toast-close')]
      const focused = buttons.indexOf(document.activeElement)
      const reachable = element => {
        const r = element.getBoundingClientRect()
        return element.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2))
      }
      const actions = [...document.querySelectorAll('.ap-fast-actions button')]
      const cards = [...node.querySelectorAll('.ap-toast')]
      return {
        step, count: cards.length, height: node.clientHeight, contentHeight: node.scrollHeight, offset: node.scrollTop,
        focused, center: focused >= 0 && reachable(buttons[focused]),
        stripHit: actions.map(reachable), gap: box.top - line.bottom, bottom: stage.bottom - box.bottom,
        horizontal: Math.max(document.documentElement.scrollWidth - innerWidth, node.scrollWidth - node.clientWidth,
          ...cards.map(card => card.scrollWidth - card.clientWidth)),
      }
    }, step)
    metrics.steps.push(state)
    assert.equal(state.focused, active)
    assert(state.center)
    assert.deepEqual(state.stripHit, [true, true, true])
    assert(state.height > 0 && state.contentHeight > state.height)
    assert(state.gap >= 0 && state.bottom >= 0)
    assert.equal(state.horizontal, 0)
    return state
  }
  // Stop elapsed time from dismissing a toast while the test is moving focus.
  // Advance the same settle interval used by the real approval control for each new request.
  try {
    await page.clock.pauseAt(new Date((await page.evaluate(() => Date.now())) + SETTLE_MS))
    for (let i = 0; i < tools.length; i++) {
      if (i) await page.clock.fastForward(SETTLE_MS)
      await press(strip.getByRole('button', { name: /^승인( Y)?$/ }))
      await title.filter({ hasText: waits[i + 1].tool }).waitFor()
    }
    assert.deepEqual(decisions, expected)
    await page.evaluate(() => document.fonts.ready.then(() => undefined))
    assert.equal(await close.count(), tools.length)
    await close.first().focus()
    const first = await observe('first', 0)
    await captureStep('first')
    for (let i = 1; i < tools.length; i++) {
      await page.keyboard.press('Tab')
      await observe('tab-' + i, i)
    }
    const last = metrics.steps.at(-1)
    assert(last.offset > first.offset)
    await captureStep('last')
    const receipt = host.locator('.ap-toast').filter({ hasText: tools.at(-1) })
    if (phone) await receipt.getByRole('button', { name: '닫기' }).tap()
    else await page.keyboard.press('Enter')
    await receipt.waitFor({ state: 'detached' })
    metrics.afterClose = await close.count()
    assert.equal(metrics.afterClose, tools.length - 1)
    // A navigation gesture here must not decide the sixth request.
    if (phone) await strip.getByRole('button', { name: '승인 · 질문' }).tap()
    else await page.keyboard.press('Shift+j')
    await page.clock.resume()
    await page.locator('.wk-inbox-shell').waitFor()
    await page.locator('.wk-inbox-shell button.wk-row-btn').filter({ hasText: remaining }).waitFor({ state: 'attached' })
    assert.deepEqual(decisions, expected)
    metrics.hash = new URL(page.url()).hash
    const path = new URL(metrics.hash.slice(1), origin).pathname
    assert(path === ROUTE.workInbox || path.startsWith(ROUTE.workInbox + '/'))
    metrics.remaining = await title.textContent()
    assert.equal(metrics.remaining, remaining)
    await captureStep('inbox')
    metrics.passed = true
  } finally {
    metrics.sent = decisions.map(d => d.decision)
    console.info('Stacked approval notices', size, JSON.stringify(metrics))
  }
}
