// From dashboard/ run agent-check -- pnpm exec tsx e2e/theme-gallery.mjs --constitution
// The gallery owns the browser, the isolated contexts and the example world.
import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'

const at = Date.parse('2026-12-24T08:45:00Z') / 1000
const postId = 'p-' + '5'.repeat(32)
const commentId = 'c-' + '8'.repeat(32)
const nodeId = btoa('BoardComment:' + commentId)
function recorded(sequence, author, text) {
  const articleId = 'a-' + String(sequence).repeat(32)
  const writtenAt = at + sequence
  return { sequence, kind: 'ADDED', by: author, at: writtenAt, previous: [], reason: null,
    article: { articleId, author, text, writtenAt, evidence: [] } }
}
const first = recorded(1, 'mist', '서쪽 부두의 등불은 해가 지기 전에 확인한다.')
const second = recorded(2, 'dawn', '서쪽 부두의 등불을 확인한 사람은 시각과 점검 결과를 게시판에 남겨, 다음 당번이 마지막으로 불을 밝힌 때를 알 수 있게 한다.')
const amended = { ...second, by: 'tide', kind: 'REPLACED', previous: [1],
  reason: '교대할 때 어느 등불을 이미 점검했는지 알 수 없어 두 사람이 같은 길을 걸었다.',
  article: { ...second.article, evidence: [{ reference: 'board:' + commentId, boardNodeId: nodeId }] } }
const last = recorded(3, 'moon', '안개가 걷힌 뒤 처음 출항하는 배는 방파제 밖의 시야를 알려 준다.')

export async function checkConstitution({ page, origin, size, capture }) {
  const worldConstitution = { current: [2, 3], records: [first, amended, last],
    restricted: false, isolatedLines: [], unreadableLines: [] }
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const req = route.request()
    const request = parseGraphqlRequest(req.url(), { body: req.postData() })
    const send = data => route.fulfill({ json: { data } })
    switch (request?.op) {
      case 'WorldConstitutionQuery': return send({ worldConstitution })
      case 'WorldConstitutionDebateQuery':
        assert.equal(request.vars.id, nodeId)
        return send({ node: { __typename: 'BoardComment', id: nodeId, commentId, author: 'rain',
          content: '다음 당번에게도 마지막으로 확인한 시각이 보이면 좋겠습니다.', createdAt: at - 3600, audience: null,
          post: { postId, id: btoa('BoardPost:' + postId), title: '서쪽 부두의 야간 교대', author: 'mist',
            createdAt: at - 7200, closed: null, audience: { __typename: 'BoardAudienceTargets', targets: ['moon'] },
            body: '등불을 함께 돌보기 위한 제안입니다.', comments: { edges: [], pageInfo: { hasPreviousPage: false } } } } })
      case 'WorldConstitutionSeatQuery':
        assert.equal(request.vars.name, 'dawn')
        return send({ keepers: { members: [{ name: 'dawn', id: btoa('Keeper:dawn'),
          observation: { __typename: 'KeeperRosterReady', candleBalanceMilli: '87025', group: '항만 기록실' } }] } })
      default: return route.fallback()
    }
  })
  await page.goto(origin + '/dashboard/?theme=ink#' + ROUTE.knowledgeConstitution)
  const reader = page.getByRole('region', { name: '헌법 열람' })
  const binding = page.getByRole('combobox', { name: '헌법 장정' })
  const cited = reader.getByRole('link', { name: /rain/ })
  await cited.waitFor()
  assert.equal(await cited.getAttribute('href'), `#/knowledge/board/${postId}?comment=${commentId}`)
  const hit = name => reader.getByRole('button', { name, exact: true }).click()
  for (const id of PICTURE_IDS) {
    await binding.selectOption(id)
    await page.locator(`[data-illustration="${id}"] .cb-landscape`).waitFor()
    assert(await reader.evaluate(el => el.scrollWidth <= el.clientWidth), `${id} overflows ${size}`)
    assert(await cited.isVisible(), 'Changing the binding lost the open page')
    if (size === 'desktop' || id === 'ink') await capture(page, `${size}-constitution-${id}`)
  }
  await hit('표지 보기')
  await capture(page, size + '-constitution-cover')
  await hit('펼치기')
  await reader.getByRole('button', { name: /dawn/ }).click()
  await reader.getByRole('link', { name: /Candle/ }).waitFor()
  await capture(page, size + '-constitution-seats')
  await hit('다음 조항')
  await reader.getByText(last.article.text, { exact: true }).first().waitFor()
  assert.equal(new URL(page.url()).hash, `#${ROUTE.knowledgeConstitution}/${last.article.articleId}?record=3`)
  await reader.getByRole('article').press('ArrowLeft')
  await cited.waitFor()
  await reader.locator('.cb-changes summary').click()
  await reader.getByRole('link', { name: /mist/ }).click()
  await reader.getByText(first.article.text, { exact: true }).first().waitFor()
  await reader.getByRole('link', { name: /후속 문안/ }).click()
  await cited.waitFor()
  await page.emulateMedia({ forcedColors: 'active', reducedMotion: 'reduce' })
  await reader.getByRole('article').waitFor()
  assert(await cited.isVisible())
}
