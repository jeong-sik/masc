import assert from 'node:assert/strict'
import { SETTLE_MS } from '../src/lib/settled-press.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperToolApprovalsData } from '../src/test-support/keeper-tool-approvals.ts'

/** The first receipt stays visible while the next decision is made. */
export async function checkApprovalNotice({ page, origin, size, capture }) {
  const now = Math.floor(Date.now() / 1000)
  const waits = ['first-tool', 'next-tool'].map((tool, i) => ({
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
