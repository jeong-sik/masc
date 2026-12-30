// From dashboard/ run agent-check -- pnpm exec tsx e2e/theme-gallery.mjs --constitution
// The gallery owns the browser, the isolated contexts and the example world.
import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { contrastRatio } from '../src/lib/srgb-contrast.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'

const day = 86400
const at = Math.floor(Date.now() / 1000) - 5 * day
const postId = 'p-' + '5'.repeat(32)
const commentId = 'c-' + '8'.repeat(32)
const noticeId = 'c-' + '9'.repeat(32)
const nodeId = btoa('BoardComment:' + commentId)
function recorded(sequence, author, text, writtenAt = at + sequence) {
  const articleId = 'a-' + String(sequence).repeat(32)
  return { sequence, kind: 'ADDED', by: author, at: writtenAt, previous: [], reason: null,
    article: { articleId, author, text, writtenAt, evidence: [] } }
}
const first = recorded(1, 'mist', '서쪽 부두의 등불은 해가 지기 전에 확인한다.', at - 16 * day)
const second = recorded(2, 'dawn', '서쪽 부두의 등불을 확인한 사람은 시각과 점검 결과를 게시판에 남겨, 다음 당번이 마지막으로 불을 밝힌 때를 알 수 있게 한다.')
const amended = { ...second, by: 'tide', kind: 'REPLACED', previous: [1],
  reason: '교대할 때 어느 등불을 이미 점검했는지 알 수 없어 두 사람이 같은 길을 걸었다.',
  article: { ...second.article, evidence: [{ reference: 'board:' + commentId, boardNodeId: nodeId }] } }
const last = recorded(3, 'moon', '안개가 걷힌 뒤 처음 출항하는 배는 방파제 밖의 시야를 알려 준다.', at + 3 * day)
const withdrawal = { sequence: 4, kind: 'REMOVED', at: at + 4 * day, by: 'tide', previous: [],
  article: null, reason: '임시로 쓰던 나루가 문을 닫아 야간 당번을 두지 않는다.' }

// The route tour and the reading journey share one example world.
export function constitutionFixture({ op, vars }) {
  switch (op) {
    case 'WorldConstitutionQuery':
      return { worldConstitution: { current: [2, 3], records: [first, amended, last, withdrawal],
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
      if (vars.name === 'rain') return { keepers: { members: [] } }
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

// The leaf deliberately ignores pointer events. A hit test would still
// find the paragraph through a completely opaque sheet. Measure the ink
// in the browser's painted first line on both sides of the spine.
async function checkTurningText({ page, reader, capture, direction }) {
  const article = reader.locator('.cb-article')
  const heading = reader.locator('.cb-right > h2')
  const sides = direction === 'next' ? [heading, article] : [article, heading]
  for (const [index, progress] of [0.1, 0.75].entries()) {
    await reader.locator('.cb-leaf').evaluate((leaf, fraction) => {
      const motion = leaf.getAnimations().find(a => a instanceof CSSAnimation)
      motion.currentTime = motion.effect.getComputedTiming().endTime * fraction
    }, progress)
    const frame = await capture(page, `desktop-constitution-${direction}-${index}`, { keepMotion: true })
    const pixels = await sides[index].evaluate(async (element, png) => {
      const range = document.createRange()
      range.selectNodeContents(element)
      const rect = range.getClientRects()[0]
      const image = new Image()
      image.src = 'data:image/png;base64,' + png
      await image.decode()
      const scale = image.naturalWidth / innerWidth
      const canvas = document.createElement('canvas')
      canvas.width = rect.width * scale
      canvas.height = rect.height * scale
      const ctx = canvas.getContext('2d')
      ctx.drawImage(image, -rect.left * scale, -rect.top * scale)
      return Array.from(ctx.getImageData(0, 0, canvas.width, canvas.height).data)
    }, frame.toString('base64'))
    let lightest = 0, darkest = Infinity
    for (let i = 0; i < pixels.length; i += 4) {
      const light = contrastRatio([0, 0, 0], [pixels[i] / 255, pixels[i + 1] / 255, pixels[i + 2] / 255])
      lightest = Math.max(lightest, light)
      darkest = Math.min(darkest, light)
    }
    const ratio = lightest / darkest
    console.info('Constitution text contrast during turn', direction, progress, ratio)
    assert(ratio >= 4.5, `The ${direction} turn covered the text at ${progress}`)
  }
}

function debateRequest(req) {
  const request = parseGraphqlRequest(req.url(), { body: req.postData() })
  return request?.op === 'WorldConstitutionDebateQuery' ? request : null
}

// The authenticated observer can replace any Board event with this opaque
// notice. Read the new body while keeping the actual open disclosure and
// the selected witness, even after scrolling away from the benches.
async function checkDiscussionUpdate({ page, origin, reader, seats, notifyBoard }) {
  const thread = reader.locator('.cb-full-thread')
  await thread.locator('summary').click()
  const witness = seats.getByRole('button', { name: /rain/ })
  await witness.click()
  const member = seats.getByRole('region', { name: /rain/ })
  await member.waitFor()
  await member.getByRole('status').waitFor({ state: 'detached' })
  const opened = await thread.elementHandle()
  const seated = await member.elementHandle()
  const viewport = page.locator('.cb-root')
  await viewport.evaluate(el => { el.scrollTop = 0 })
  const update = '교대할 때 마지막 점검 시각도 알려 주세요.'
  await page.route(url => url.origin === origin && url.pathname === '/graphql', async route => {
    const request = debateRequest(route.request())
    if (!request) return route.fallback()
    const data = constitutionFixture(request)
    data.node.post.body = update
    return route.fulfill({ json: { data } })
  })
  notifyBoard({ type: 'board_changed', event_type: 'board.changed' })
  await thread.getByText(update).waitFor()
  assert(await opened.evaluate(el => el.isConnected && el.open))
  assert(await seated.evaluate(el => el.isConnected))
  assert.equal(await witness.getAttribute('aria-expanded'), 'true')
  assert.equal(await viewport.evaluate(el => el.scrollTop), 0, 'A new post body must not scroll to a witness')
}

export async function checkConstitution({ page, origin, size, capture, choose, notifyBoard }) {
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeConstitution)
  const reader = page.getByRole('region', { name: '헌법 열람' })
  const binding = page.getByRole('button', { name: /^헌법 장정/ })
  const picker = page.getByRole('dialog', { name: '헌법 장정' })
  const option = id => picker.locator(`[data-theme-option="${id}"]`)
  const bind = async id => {
    await binding.click()
    await option(id).click()
    await picker.waitFor({ state: 'detached' })
    assert(await binding.evaluate(button => document.activeElement === button))
  }
  const cited = reader.getByRole('link', { name: /rain/ })
  await cited.waitFor()
  assert.equal(await pauseTurn(reader, '.cb-right'), null, 'Entering the book must not turn a cover')
  assert.equal(await cited.getAttribute('href'), `#/knowledge/board/${postId}?comment=${commentId}`)
  const hit = name => reader.getByRole('button', { name, exact: true }).click()
  const paper = reader.locator('.cb-article')
  const details = reader.locator('.cb-origin')
  const notes = reader.getByText('원장 정보', { exact: true })
  assert(!await details.isVisible())
  await notes.click()
  assert.equal(await details.locator('code').first().innerText(), second.article.articleId)
  assert.equal(await details.locator('code').last().innerText(), amended.article.evidence[0].reference)
  await notes.click()
  assert(!await details.isVisible())
  const history = reader.getByText('변경 연표', { exact: true })
  await history.click()
  const entries = reader.getByRole('region', { name: '변경 연표' })
  await entries.waitFor()
  assert.equal(await entries.getByRole('button').count(), 3)
  await entries.getByText(/철회 기록 보기/).click()
  await entries.getByText(withdrawal.reason).waitFor()
  assert.equal(await paper.innerText(), second.article.text)
  await capture(page, size + '-constitution-chronicle')
  await entries.getByRole('button', { name: /추가.*등불/ }).click()
  await reader.getByRole('link', { name: /후속 문안/ }).waitFor()
  assert.equal(await paper.innerText(), first.article.text)
  assert(!await entries.isVisible())
  await reader.getByRole('link', { name: /후속 문안/ }).click()
  await cited.waitFor()
  await page.locator('.cb-root').evaluate(el => { el.scrollTop = 0 })
  const panoramas = new Map()
  for (const id of PICTURE_IDS) {
    await choose(id)
    const art = page.locator(`[data-illustration="${id}"] .cb-landscape`)
    await art.waitFor()
    panoramas.set(id, await readIllustration(art))
    assert(await reader.evaluate(el => el.scrollWidth <= el.clientWidth), `${id} overflows ${size}`)
    const reading = await reader.innerText()
    for (const value of [second.article.articleId, commentId]) assert(!reading.includes(value), 'Closed book notes exposed ' + value)
    assert(await cited.isVisible(), 'Changing the dashboard theme lost the open page')
    if (size === 'desktop' || id === 'ink') await capture(page, `${size}-constitution-${id}`)
  }
  assert.equal(new Set(panoramas.values()).size, PICTURE_IDS.length)
  await binding.click()
  await picker.waitFor()
  assert(await option('').evaluate(button => button === document.activeElement))
  const jackets = await Promise.all(PICTURE_IDS.map(id => readIllustration(option(id).locator('.cb-jacket'))))
  assert.equal(new Set(jackets).size, PICTURE_IDS.length)
  assert(await picker.evaluate(el => el.scrollWidth <= el.clientWidth))
  await capture(page, size + '-constitution-bindings')
  await page.keyboard.press('End')
  assert(await option(PICTURE_IDS.at(-1)).evaluate(button => button === document.activeElement))
  await page.keyboard.press('Escape')
  await picker.waitFor({ state: 'detached' })
  assert(!new URL(page.url()).hash.includes('picture='))
  for (const id of PICTURE_IDS) {
    await bind(id)
    const art = page.locator(`[data-illustration="${id}"] .cb-landscape`)
    assert.equal(await readIllustration(art), panoramas.get(id))
    assert.equal(await page.locator('html').getAttribute('data-theme-preset'), PICTURE_IDS.at(-1))
    assert(await cited.isVisible(), 'Changing the binding lost the open page')
    assert.equal(new URL(page.url()).hash, `#${ROUTE.knowledgeConstitution}/${second.article.articleId}?record=2&picture=${id}`)
  }
  await bind('ink')
  await hit('다음 조항')
  await paper.filter({ hasText: last.article.text }).waitFor()
  await page.reload()
  await paper.filter({ hasText: last.article.text }).waitFor()
  assert.equal(await readIllustration(reader.locator('.cb-landscape')), panoramas.get('ink'))
  await hit('이전 조항')
  await cited.waitFor()
  await bind('')
  assert(!new URL(page.url()).hash.includes('picture='))
  await hit('목차')
  const search = reader.getByRole('searchbox')
  await search.waitFor()
  await capture(page, size + '-constitution-index')
  await search.fill(commentId)
  const found = reader.getByRole('region', { name: '헌법 목차' }).getByRole('button')
  assert.equal(await found.count(), 1)
  assert(!(await found.innerText()).includes(commentId))
  await search.press('Escape')
  assert(!await search.isVisible())
  await hit('목차')
  await search.fill('moon')
  await reader.getByRole('region', { name: '헌법 목차' }).getByRole('button', { name: /moon/ }).click()
  await paper.filter({ hasText: last.article.text }).waitFor()
  const contents = reader.getByRole('button', { name: '목차', exact: true })
  assert(await contents.evaluate(el => document.activeElement === el))
  await page.keyboard.press('ArrowLeft')
  await cited.waitFor()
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
  async function checkTurn(direction, { measureInk = false } = {}) {
    const next = direction === 'next'
    const rotation = await pauseTurn(reader, next ? '.cb-right' : '.cb-left')
    if (size !== 'desktop') return assert.equal(rotation, null)
    assert(next ? rotation * opening > 0 : rotation * opening < 0,
      next ? 'The next page must turn from the right' : 'The previous page must turn from the left')
    if (measureInk) await checkTurningText({ page, reader, capture, direction })
    await finishTurn()
  }
  await reader.getByText(/기록 뒤 이 조항 ID를 언급한 댓글/).click()
  const mention = reader.getByRole('link', { name: /tide/ })
  assert.equal(await mention.getAttribute('href'), `#/knowledge/board/${postId}?comment=${noticeId}`)
  const token = reader.getByRole('button', { name: '조항 원문 표시' })
  await token.click()
  const expanded = reader.getByRole('button', { name: second.article.articleId + ' 접기' })
  assert.equal(await expanded.innerText(), second.article.articleId)
  await expanded.click()
  assert(await token.isVisible())
  await reader.getByText(/기록 뒤 이 조항 ID를 언급한 댓글/).click()
  const seats = reader.getByRole('region', { name: '조항에 참여한 사람들' })
  await hit('촛불 의석')
  assert(await seats.evaluate(el => el === document.activeElement))
  await seats.getByRole('button', { name: /dawn/ }).click()
  const candle = seats.getByRole('link', { name: /Candle/ })
  await candle.waitFor()
  assert(await candle.evaluate(el => {
    const r = el.getBoundingClientRect()
    return el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
  }), 'Opening a seat should reveal its current Candle record')
  await capture(page, size + '-constitution-seats')
  const landscape = await reader.locator('.cb-landscape').elementHandle()
  await hit('다음 조항')
  await paper.filter({ hasText: last.article.text }).waitFor()
  assert.equal(new URL(page.url()).hash, `#${ROUTE.knowledgeConstitution}/${last.article.articleId}?record=3`)
  assert(await landscape.evaluate(el => el.isConnected), 'Turning replaced the painted illustration')
  await checkTurn('next', { measureInk: true })
  const gate = Promise.withResolvers()
  const replies = []
  const graphql = url => url.origin === origin && url.pathname === '/graphql'
  const delayDebate = async route => {
    const request = debateRequest(route.request())
    if (!request) return route.fallback()
    const data = constitutionFixture(request)
    // A short reply can fit on the facing page without stretching the spread.
    data.node.content = Array.from({ length: 12 }, (_, i) =>
      `${i + 1}번 등불도 교대 때 다시 확인했습니다. ${data.node.content}`).join(' ')
    const reply = gate.promise.then(() => route.fulfill({ json: { data } }))
    replies.push(reply)
    await reply
  }
  await page.route(graphql, delayDebate)
  const textTop = () => paper.evaluate(el => el.getBoundingClientRect().top)
  const debateHeight = () => reader.locator('.cb-right').evaluate(el => el.getBoundingClientRect().height)
  let waitingTop, waitingHeight
  try {
    await Promise.all([
      page.waitForRequest(req => debateRequest(req) !== null),
      reader.getByRole('article').press('ArrowLeft'),
    ])
    await reader.locator('.cb-right [role=status]').waitFor()
    assert(await landscape.evaluate(el => el.isConnected))
    waitingTop = await textTop()
    waitingHeight = await debateHeight()
    await checkTurn('back', { measureInk: true })
  } finally {
    gate.resolve()
    // unroute passes on a request that has no answer yet, and answering it
    // after that throws.
    await Promise.all(replies)
    await page.unroute(graphql, delayDebate)
  }
  await cited.waitFor()
  const settledHeight = await debateHeight()
  const settledTop = await textTop()
  console.info('Constitution discussion', size, { waitingHeight, settledHeight, waitingTop, settledTop })
  assert(settledHeight > waitingHeight, 'The delayed discussion did not stretch its page')
  assert(Math.abs(settledTop - waitingTop) <= 1, 'A late discussion moved the article')
  // Both editions occupy the first slot of their own shelf. Only the
  // change of shelf tells us which page should turn.
  await reader.locator('.cb-changes summary').click()
  await reader.getByRole('link', { name: /mist/ }).click()
  await paper.filter({ hasText: first.article.text }).waitFor()
  await checkTurn('back')
  await reader.getByRole('link', { name: /후속 문안/ }).click()
  await cited.waitFor()
  await checkTurn('next')
  await checkDiscussionUpdate({ page, origin, reader, seats, notifyBoard })
  await page.emulateMedia({ forcedColors: 'active', reducedMotion: 'reduce' })
  await reader.getByRole('article').waitFor()
  assert(await cited.isVisible())
  await binding.click()
  await picker.getByText(/고대비/).waitFor()
  assert.equal(await picker.locator('.cb-jacket').count(), 0)
  await option('ink').click()
  await picker.waitFor({ state: 'detached' })
  assert(await cited.isVisible())
  assert(!await page.locator('.cb-root').getAttribute('data-illustration'))
}
