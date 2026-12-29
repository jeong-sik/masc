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
const messages = [
  { id: 'question', role: 'user', speaker_authority: 'owner', ts: 1, content: '다음 업데이트 준비는 어디까지 됐어?' },
  { id: 'call', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate',
    content: JSON.stringify({ target: peer }), execution_id: 'demo-call' },
  { id: 'answer', role: 'assistant', ts: 3, turn_ref: turn, content: '개발과 검수 담당자에게 각각 확인을 요청했습니다.' },
]
const text = '구현과 코드 검토를 마쳤습니다. 모바일 검증이 끝나면 적용할 수 있습니다.'

export async function checkDelegatedReplies({ page, origin, size, capture }) {
  const base = '/api/v1/keepers/' + keeper + '/'
  const requests = []
  const replies = []
  let allowed = true
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const path = new URL(route.request().url()).pathname.slice(base.length)
    if (path === 'turn-records') return route.fulfill({ json: emptyTurnRecords(keeper) })
    if (path === 'chat/history/page') return route.fulfill({ json: { messages, has_more: false, next_cursor: null } })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const req = route.request()
    if (req.method() !== 'POST') return route.fallback()
    const { operationName, variables } = req.postDataJSON()
    const send = data => route.fulfill({ json: { data: { keeperTurnCollaboration: data } } })
    if (operationName === 'KeeperTurnCollaborationQuery') {
      requests.push(variables)
      return send({ partial: !allowed, branches: allowed ? [sent, stillWorking] : [] })
    }
    if (operationName === 'KeeperChatDelegationReplyQuery') {
      replies.push(variables)
      return send({ reply: { status: 'AVAILABLE', text } })
    }
    return route.fallback()
  })
  await page.goto(origin + '/dashboard/#' + keeperPath(keeper, 'chat'))
  const list = page.getByRole('list', { name: '위임한 작업' })
  await list.waitFor()
  assert.deepEqual(requests, [{ keeper, turn }])
  assert.deepEqual(replies, [])
  assert.deepEqual(await list.getByRole('listitem').evaluateAll(rows => rows.map(row => row.dataset.state)),
    ['SUCCEEDED', 'RUNNING'])
  await list.getByRole('button', { name: '동료 답변 보기' }).click()
  const answer = list.getByRole('region', { name: peer + '의 답변' })
  await answer.waitFor()
  assert.deepEqual(replies, [{ keeper, turn, peer, operation, execution }])
  assert.equal(await answer.textContent(), text)
  await page.evaluate(() => document.fonts.ready)
  await answer.scrollIntoViewIfNeeded()
  const layout = await list.evaluate(root => {
    const boxes = [...root.querySelectorAll('button')].map(button => button.getBoundingClientRect())
    const rows = [root, ...root.querySelectorAll('li,button,[role=region]')]
    return {
      overflow: Math.max(...rows.map(row => row.scrollWidth - row.clientWidth)),
      outside: boxes.filter(box => box.left < 0 || box.right > innerWidth).length,
      overlap: boxes.some((a, i) => boxes.slice(i + 1).some(b =>
        a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom)),
    }
  })
  await capture(page, size + '-delegated-reply')
  assert.deepEqual(layout, { overflow: 0, outside: 0, overlap: false })
  allowed = false
  await page.getByRole('button', { name: '위임 기록 새로고침' }).click()
  await list.waitFor({ state: 'detached' })
  assert.equal(await page.getByText(text).count(), 0)
  assert.deepEqual(replies, [{ keeper, turn, peer, operation, execution }])
  console.info('Delegated answer', size, { reads: requests.length, replies: replies.length, layout })
}
