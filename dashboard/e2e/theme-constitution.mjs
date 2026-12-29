// From dashboard/ run agent-check -- pnpm exec tsx e2e/theme-gallery.mjs --constitution
// The gallery owns the browser, the isolated contexts and the example world.
import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { ROUTE } from '../src/routes/paths.ts'

const at = Date.parse('2026-12-24T08:45:00Z') / 1000
const postId = 'p-' + '5'.repeat(32)
const commentId = 'c-' + '8'.repeat(32)
const noticeId = 'c-' + '9'.repeat(32)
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

// The route tour and the reading journey share one example world.
export function constitutionFixture({ op, vars }) {
  switch (op) {
    case 'WorldConstitutionQuery':
      return { worldConstitution: { current: [2, 3], records: [first, amended, last],
        restricted: false, isolatedLines: [], unreadableLines: [] } }
    case 'WorldConstitutionDebateQuery':
      assert.equal(vars.id, nodeId)
      return { node: { __typename: 'BoardComment', id: nodeId, commentId, author: 'rain',
        content: '다음 당번에게도 마지막으로 확인한 시각이 보이면 좋겠습니다.', createdAt: at - 3600, audience: null,
        post: { postId, id: btoa('BoardPost:' + postId), title: '서쪽 부두의 야간 교대', author: 'mist',
          createdAt: at - 7200, closed: null, audience: { __typename: 'BoardAudienceTargets', targets: ['moon'] },
          body: '등불을 함께 돌보기 위한 제안입니다.',
          comments: { edges: [{ node: { id: btoa('BoardComment:' + noticeId), commentId: noticeId, author: 'tide',
            createdAt: at + 60, content: `새 문안을 ${second.article.articleId}로 기록했습니다.` } }],
            pageInfo: { hasPreviousPage: false } } } } }
    case 'WorldConstitutionSeatQuery':
      assert.equal(vars.name, 'dawn')
      return { keepers: { members: [{ name: 'dawn', id: btoa('Keeper:dawn'),
        observation: { __typename: 'KeeperRosterReady', candleBalanceMilli: '87025', group: '항만 기록실' } }] } }
    default: throw new Error('Unknown book read ' + op)
  }
}

async function readIllustration(layer) {
  return layer.evaluate(async element => {
    const url = getComputedStyle(element).backgroundImage.match(/url\(["']?([^"'()]+)["']?\)/)?.[1]
    if (!url) throw new Error('No picture painted on ' + element.className)
    const image = new Image()
    image.src = url
    await image.decode()
    return image.currentSrc
  })
}

// Test the actual rotating paper. Its starting rectangle must cover one
// page without covering the people below it, in either direction.
async function pauseTurn(reader, side) {
  return reader.locator('.cb-leaf').evaluate((leaf, side) => {
    const motion = leaf.getAnimations().find(a => a instanceof CSSAnimation)
    if (!motion) return null
    motion.pause()
    motion.currentTime = 0
    const page = leaf.parentElement.querySelector(side).getBoundingClientRect()
    const start = leaf.getBoundingClientRect()
    for (const edge of ['left', 'right', 'top', 'bottom']) {
      if (Math.abs(start[edge] - page[edge]) > 1) throw new Error('Turning paper misses the ' + edge + ' edge')
    }
    motion.currentTime = motion.effect.getComputedTiming().endTime * .25
    return new DOMMatrixReadOnly(getComputedStyle(leaf).transform).m13
  }, side)
}

export async function checkConstitution({ page, origin, size, capture, choose }) {
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeConstitution)
  const reader = page.getByRole('region', { name: '헌법 열람' })
  const binding = page.getByRole('combobox', { name: '헌법 장정' })
  const cited = reader.getByRole('link', { name: /rain/ })
  await cited.waitFor()
  assert.equal(await cited.getAttribute('href'), `#/knowledge/board/${postId}?comment=${commentId}`)
  const hit = name => reader.getByRole('button', { name, exact: true }).click()
  const panoramas = new Map()
  for (const id of PICTURE_IDS) {
    await choose(id)
    const art = page.locator(`[data-illustration="${id}"] .cb-landscape`)
    await art.waitFor()
    panoramas.set(id, await readIllustration(art))
    assert(await reader.evaluate(el => el.scrollWidth <= el.clientWidth), `${id} overflows ${size}`)
    assert(await cited.isVisible(), 'Changing the dashboard theme lost the open page')
    if (size === 'desktop' || id === 'ink') await capture(page, `${size}-constitution-${id}`)
  }
  assert.equal(new Set(panoramas.values()).size, PICTURE_IDS.length)
  for (const id of PICTURE_IDS) {
    await binding.selectOption(id)
    const art = page.locator(`[data-illustration="${id}"] .cb-landscape`)
    assert.equal(await readIllustration(art), panoramas.get(id))
    assert.equal(await page.locator('html').getAttribute('data-theme-preset'), PICTURE_IDS.at(-1))
    assert(await cited.isVisible(), 'Changing the binding lost the open page')
  }
  await binding.selectOption('')
  await hit('표지 보기')
  await readIllustration(reader.locator('.cb-cover'))
  await capture(page, size + '-constitution-cover')
  await hit('펼치기')
  await cited.waitFor()
  const opening = await pauseTurn(reader, '.cb-right')
  const finishTurn = () => reader.locator('.cb-leaf').evaluate(leaf => {
    for (const animation of leaf.getAnimations()) animation.finish()
  })
  if (size === 'desktop') {
    assert(opening, 'Opening the binding should turn one leaf')
    await capture(page, size + '-constitution-opening', { keepMotion: true })
    await finishTurn()
  } else assert.equal(opening, null, 'Reduced motion should keep the paper still')
  await reader.getByText(/기록 뒤 이 조항 ID를 언급한 댓글/).click()
  const mention = reader.getByRole('link', { name: /tide/ })
  assert.equal(await mention.getAttribute('href'), `#/knowledge/board/${postId}?comment=${noticeId}`)
  await reader.getByText(/기록 뒤 이 조항 ID를 언급한 댓글/).click()
  const seats = reader.getByRole('region', { name: '조항에 참여한 사람들' })
  await hit('촛불 의석 ↓')
  assert(await seats.evaluate(el => el === document.activeElement))
  await seats.getByRole('button', { name: /dawn/ }).click()
  const candle = seats.getByRole('link', { name: /Candle/ })
  await candle.waitFor()
  assert(await candle.evaluate(el => {
    const r = el.getBoundingClientRect()
    return el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
  }), 'Opening a seat should reveal its current Candle record')
  await capture(page, size + '-constitution-seats')
  await hit('다음 조항')
  await reader.getByText(last.article.text, { exact: true }).first().waitFor()
  assert.equal(new URL(page.url()).hash, `#${ROUTE.knowledgeConstitution}/${last.article.articleId}?record=3`)
  await reader.getByRole('article').press('ArrowLeft')
  await cited.waitFor()
  const returning = await pauseTurn(reader, '.cb-left')
  if (size === 'desktop') {
    assert(returning * opening < 0, 'The previous page must turn the other way')
    await finishTurn()
  } else assert.equal(returning, null)
  await reader.locator('.cb-changes summary').click()
  await reader.getByRole('link', { name: /mist/ }).click()
  await reader.getByText(first.article.text, { exact: true }).first().waitFor()
  await reader.getByRole('link', { name: /후속 문안/ }).click()
  await cited.waitFor()
  await page.emulateMedia({ forcedColors: 'active', reducedMotion: 'reduce' })
  await reader.getByRole('article').waitFor()
  assert(await cited.isVisible())
}
