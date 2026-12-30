// The normal dashboard, its network layer and actual observer run against
// the theme fixtures. Only these synthetic operations are answered here.
import assert from 'node:assert/strict'
import { keeperPath } from '../src/routes/paths.ts'
import { emptyTurnRecords } from '../src/test-support/keeper-prompt-turns.ts'

const keeper = 'dawn'
const turn = 'source#41'
const peer = 'product-developer'
const operation = 'a'.repeat(64)
const execution = 'peer#9'
const sent = {
  relation: 'DISPATCHED', peer, operationRef: operation, state: 'SUCCEEDED',
  createdAt: 2, startedAt: 3, settledAt: 20,
  execution: { turnRef: execution, openedAt: 3, closedAt: 19 },
  returns: [{ turnRef: 'source#502', openedAt: 30, closedAt: 37 }],
}
const stillWorking = {
  ...sent, peer: 'product-mobile-web-integration-reviewer', operationRef: 'b'.repeat(64),
  state: 'RUNNING', settledAt: null, execution: null, returns: [],
}
const queued = {
  ...stillWorking, peer: 'product-design', operationRef: 'c'.repeat(64),
  state: 'QUEUED', startedAt: null,
}
const messages = [
  { id: 'question', role: 'user', speaker_authority: 'owner', ts: 1, content: '다음 업데이트 준비는 어디까지 됐어?' },
  ...[sent, stillWorking, queued].map(({ peer: target }, index) => ({
    id: 'call-' + index, role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate',
    content: JSON.stringify({ target }), execution_id: 'demo-call-' + index,
  })),
  { id: 'answer', role: 'assistant', ts: 3, turn_ref: turn, content: '개발과 검수, 디자인 담당자에게 각각 확인을 요청했습니다.' },
]
const text = '구현과 코드 검토를 마쳤습니다. 모바일 검증이 끝나면 적용할 수 있습니다.'
const waiting = [
  { ...messages[0], delivery_key: { kind: 'operation', operation_id: 'review' },
    transcript_slot: { kind: 'accepted_user' } },
  { id: 'delivery', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate',
    content: JSON.stringify({ target: peer }), delivery_key: { kind: 'operation', operation_id: 'review' },
    transcript_slot: { kind: 'tool_delivery', ordinal: 0 } },
  { id: 'waiting', role: 'assistant', ts: 3, turn_ref: turn, content: '개발 담당자에게 검토를 요청하려면 승인이 필요합니다.',
    delivery_key: { kind: 'operation_native', operation_id: 'review', continuation_id: 'paused' },
    transcript_slot: { kind: 'terminal_result' } },
]

function measure(container) {
  return container.evaluate(root => {
    const boxes = [...root.querySelectorAll('button')].map(button => button.getBoundingClientRect())
    const rows = [root, ...root.querySelectorAll('li,button,[role=region]')]
    return {
      overflow: Math.max(...rows.map(row => row.scrollWidth - row.clientWidth)),
      outside: boxes.filter(box => box.left < 0 || box.right > innerWidth).length,
      overlap: boxes.some((a, i) => boxes.slice(i + 1).some(b =>
        a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom)),
    }
  })
}

export async function checkDelegatedReplies({ page, origin, size, capture }) {
  const base = '/api/v1/keepers/' + keeper + '/'
  const requests = []
  const directRead = { keeper, turn, followApproval: false }
  const replies = []
  let allowed = true
  let afterApproval = false
  const later = 'source#44'
  let design = queued
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const url = new URL(route.request().url())
    const path = url.pathname.slice(base.length)
    if (path === 'turn-records') return route.fulfill({ json: emptyTurnRecords(keeper) })
    // The original operation settled without an answer. On reopening,
    // the stream observer also asks for that operation and its last run.
    if (afterApproval && path === 'chat/operations/review') return route.fulfill({ json: {
      schema: 'masc.keeper_chat_operation.v1', operation_id: 'review', state: 'Succeeded', outcome_ref: 'source#43',
    } })
    if (afterApproval && path === 'chat/events' && url.searchParams.get('operation_id') === 'review') {
      return route.fulfill({ json: {
        schema: 'masc.keeper_chat_events.v2', has_more: false, next_since_seq: 1,
        events: [{ event: { type: 'RUN_STARTED' } }, { event: { type: 'RUN_FINISHED' } }],
      } })
    }
    if (path === 'chat/history/page') return route.fulfill({
      json: { messages: afterApproval ? waiting : messages, has_more: false, next_cursor: null },
    })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    if (req.method() !== 'POST') return route.fallback()
    const { operationName, variables } = req.postDataJSON()
    const send = data => route.fulfill({ json: { data: { keeperTurnCollaboration: data } } })
    if (operationName === 'KeeperTurnCollaborationQuery') {
      requests.push(variables)
      if (afterApproval) {
        if (!allowed) return send(null)
        if (variables.turn === later) return send({ partial: false, branches: [sent] })
        return send({ partial: false, branches: [], approvalHandoff: {
          turns: [{ turnRef: later, openedAt: 3, closedAt: 4 }], pending: false,
        } })
      }
      return send({ partial: !allowed, branches: allowed ? [sent, stillWorking, design] : [] })
    }
    if (operationName === 'KeeperChatDelegationReplyQuery') {
      replies.push(variables)
      return send({ reply: allowed ? { status: 'AVAILABLE', text } : null })
    }
    return route.fallback()
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'chat'))
  const list = page.getByRole('list', { name: '위임한 작업' })
  await list.waitFor()
  // The activity group is closed initially. Opening it exposes the three
  // tool summaries without requesting any of the delegates' answers.
  const group = page.getByTestId('chat-tool-group')
  const toggle = group.locator('summary.kp-activity-group-summary')
  const summaries = group.getByTestId('chat-delegate-card').locator('summary.kp-block-summary')
  await toggle.click()
  await summaries.last().waitFor()
  assert.equal(await summaries.count(), 3)
  assert.equal(await summaries.locator('.kp-block-preview').count(), 0)
  await toggle.click()
  await summaries.first().waitFor({ state: 'hidden' })
  assert.deepEqual(requests, [directRead])
  assert.deepEqual(replies, [])
  assert.deepEqual(await list.getByRole('listitem').evaluateAll(rows => rows.map(row => row.dataset.state)),
    ['SUCCEEDED', 'RUNNING', 'QUEUED'])
  const designRow = list.getByRole('listitem').filter({ hasText: queued.peer })
  assert.equal(await designRow.getByText('요청자 수신 미확인').count(), 1)
  await list.getByRole('button', { name: '동료 답변 보기' }).click()
  const answer = list.getByRole('region', { name: peer + '의 답변' })
  await answer.waitFor()
  assert.deepEqual(replies, [{ keeper, turn, peer, operation, execution }])
  assert.equal(await answer.textContent(), text)
  await page.evaluate(() => document.fonts.ready)
  await answer.scrollIntoViewIfNeeded()
  const layout = await measure(list)
  await capture(page, size + '-delegated-reply')
  assert.deepEqual(layout, { overflow: 0, outside: 0, overlap: false })
  const refresh = page.getByRole('button', { name: '위임 기록 새로고침' })
  const evidence = page.locator('.kp-chat-delegations')
  // Clearing a failed read would also remove the list. Require the response
  // that still authorizes the source turn but no longer reveals the peer.
  allowed = false
  await refresh.click()
  await evidence.getByRole('status').filter({ hasText: '일부 기록을 확인할 수 없습니다.' }).waitFor()
  assert.deepEqual(requests, [directRead, directRead])
  await list.waitFor({ state: 'detached' })
  assert.equal(await page.getByText(text).count(), 0)
  assert.deepEqual(replies, [{ keeper, turn, peer, operation, execution }])
  // Access can also change between the metadata read and opening a reply.
  design = { ...queued, state: 'CANCELLED', settledAt: 44 }
  allowed = true
  await refresh.click()
  await list.waitFor()
  assert.equal(await designRow.getAttribute('data-state'), 'CANCELLED')
  assert.equal(await designRow.getByText('요청자 수신 미확인').count(), 0)
  assert.equal(await list.getByText('요청자 수신 미확인').count(), 1)
  assert.deepEqual(requests, [directRead, directRead, directRead])
  assert.equal(replies.length, 1)
  allowed = false
  await list.getByRole('button', { name: '동료 답변 보기' }).click()
  await list.getByRole('status').filter({ hasText: '이 위임의 답변을 확인할 수 없습니다.' }).waitFor()
  assert.deepEqual(replies, Array.from({ length: 2 }, () => ({ keeper, turn, peer, operation, execution })))
  assert.equal(await answer.count(), 0)
  assert.equal(await page.getByText(text).count(), 0)
  assert.equal(await list.getByRole('button', { name: '답변 다시 조회' }).count(), 0)
  await capture(page, size + '-delegated-reply-revoked')
  console.info('Delegated answer', size, { reads: requests.length, replies: replies.length, layout })

  // A different request handed its decision to another turn. Opening
  // this history must not open that turn's work or the peer's answer.
  requests.length = 0
  replies.length = 0
  afterApproval = true
  allowed = true
  await page.reload()
  const follow = evidence.getByRole('button', { name: '이 턴의 위임 보기' })
  await follow.waitFor()
  const original = page.getByTestId('chat-delegate-card').locator('summary.kp-block-summary')
  const unconfirmed = original.getByText('실행 미확인', { exact: true })
  await unconfirmed.waitFor()
  const firstRead = { keeper, turn, followApproval: true }
  const nextRead = { keeper, turn: later, followApproval: false }
  assert.deepEqual(requests, [firstRead])
  assert.deepEqual(replies, [])
  assert.equal(await list.count(), 0)
  await follow.click()
  await list.waitFor()
  assert.deepEqual(requests, [firstRead, nextRead])
  assert.deepEqual(replies, [])
  await list.getByRole('button', { name: '동료 답변 보기' }).click()
  await answer.waitFor()
  assert.deepEqual(replies, [{ keeper, turn: later, peer, operation, execution }])
  assert.equal(await answer.textContent(), text)
  // A different turn ran the delegation. Its reply cannot confirm this delivery.
  assert.ok(await unconfirmed.isVisible())
  await page.evaluate(() => document.fonts.ready)
  await answer.scrollIntoViewIfNeeded()
  const handoffLayout = await measure(evidence)
  await capture(page, size + '-approval-delegated-reply')
  assert.deepEqual(handoffLayout, { overflow: 0, outside: 0, overlap: false })
  allowed = false
  await refresh.click()
  await evidence.getByRole('alert').waitFor()
  assert.equal(await page.getByText(text).count(), 0)
  assert.equal(await list.count(), 0)
  assert.deepEqual(requests, [firstRead, nextRead, firstRead])
  console.info('Delegation after approval', size, { reads: requests.length, replies: replies.length, handoffLayout })
}
