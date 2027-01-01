// A question of the design studio on the screen: from what to look for to the answer that leaves.
import assert from 'node:assert/strict'
import { devices } from 'playwright'
import { designQuestionLink } from '../src/routes/paths.ts'
import { aDraft, aRound, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperChats } from '../src/test-support/keeper-chats.ts'
import { FACETS } from '../src/workspaces/design-board/design-answers.ts'
import { fullyVisible, isMacWebKit, resizeDashboard, showPage, tabKey } from './theme-inspection.mjs'

// 200 characters are the most that `design_show` takes, of a question and of the reason for it.
const LONGEST_QUESTION = '경기 안내를 동네 게시판에 붙이고 휴대폰으로도 보냅니다. 게시판은 지나가면서 멀리서 보고, '
  + '휴대폰은 버스에서 잠깐 봅니다. 처음 오는 사람도 언제 어디로 가면 되는지 바로 알아야 합니다. '
  + '매주 같은 모습으로 나가니 쉽게 질리지 않아야 하고, 경기가 끝난 뒤에는 같은 자리에 점수도 함께 적습니다. '
  + '둘 가운데 우리 동네 리그에 더 어울리는 것은 어느 쪽인가요?'
const LONGEST_REASON = '고르신 모습으로 이번 시즌의 남은 안내 열두 장을 모두 그립니다. '
  + '게시판에 붙일 종이와 휴대폰으로 보낼 그림이 같은 색과 글자를 씁니다. '
  + '시즌 중간에 바꾸면 다른 모임의 안내로 보일 수 있어서 처음에 한 번만 여쭙습니다. '
  + '둘 다 아니면 어디가 걸리는지 한마디만 적어 주세요. 그 말을 듣고 다시 그려 오겠습니다. 금요일 경기 전까지만 알려 주시면 넉넉합니다.'

const games = [
  ['금 저녁 7시 반', '새벽 대 노을', '우리 체육관'],
  ['토 오후 2시', '파도 대 언덕', '강변 운동장'],
  ['일 오전 10시', '골목 대 시장', '시장 옆 공터'],
].map(([time, teams, place]) => `<li><b>${time}</b><p>${teams}</p><p>${place}</p></li>`).join('')

/** The same games as a list or with the next one first, and by night or at noon. */
const sheet = (build, look) => `<!doctype html><html lang="ko"><meta charset="utf-8"><style>
  * { box-sizing:border-box; margin:0; padding:0 }
  body { min-height:100vh; padding:40px 28px; font:18px/1.5 sans-serif }
  h1 { font-size:36px } b { font-size:26px }
  ul { display:grid; gap:16px; margin-top:28px; list-style:none } li { padding:20px }
  .next ul { grid-template-columns:1fr 1fr }
  .next li:first-child { grid-column:1 / -1; padding-block:80px } .next li:first-child b { font-size:48px }
  .night { color:white; background:#152942 } .night li { border-top:1px solid #ffffff80 }
  .noon { color:#1d1d1b; background:#f4e04d } .noon li { border-radius:28px; background:white }
</style><body class="${build} ${look}"><h1>이번 주 경기</h1><ul>${games}</ul></body></html>`

/** Both readers compare the same images. Draw the three sheets at each fixed
 * viewport before opening the studio. The phone scales the wide page down. */
export async function drawQuestionSheets(browser) {
  const sheets = [sheet('list', 'night'), sheet('next', 'night'), sheet('list', 'noon')]
  const drafts = sheets.map(() => [])
  const files = new Map()
  const boxes = new Map()
  for (const viewport of [{ width: 390, height: 844 }, { width: 1440, height: 900 }]) {
    const { width, height } = viewport
    const tab = await browser.newPage({ viewport })
    try {
      for (const [index, html] of sheets.entries()) {
        await showPage(tab, html)
        const title = await tab.locator('h1').evaluate(async title => {
          await document.fonts.ready
          const { x, y, width, height } = title.getBoundingClientRect()
          const { fontFamily, fontSize, fontWeight } = getComputedStyle(title)
          return { box: { x, y, width, height }, words: title.textContent, font: { family: fontFamily, size: parseFloat(fontSize), weight: Number(fontWeight) } }
        })
        const bytes = await tab.screenshot({ type: 'png', scale: 'css' })
        // The frame dimensions in the PNG header must match what the worker advertises.
        assert.deepEqual([bytes.readUInt32BE(16), bytes.readUInt32BE(20)], [width, height])
        const picture = await sha256(bytes)
        files.set(picture, { type: 'image/png', bytes })
        boxes.set(picture, [
          { mark: 'e1', tag: 'body', label: '', x: 0, y: 0, width, height },
          { mark: 'e2', tag: 'h1', label: title.words, around: 0, ...title.box, font: title.font },
        ])
        drafts[index].push({ width, height, picture, glance: picture, frame: String(width) })
      }
      console.info('Design question sheets:', sheets.length, 'drawn at', width, 'by', height)
    } finally {
      await tab.close()
    }
  }
  return { files, drafts, boxes }
}

const inSight = (target, foot) => target.evaluate(fullyVisible, foot)

/** The place of a pin is on the pages, also after something opened below them. The browser first makes them smaller, and
 *  scrolls in the same frame. The corner of a pin lets the pointer through, so this compares boxes. */
const onStage = pin => pin.evaluate(async pin => {
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
  const { top, bottom } = pin.getBoundingClientRect(), stage = pin.closest('.db-stage').getBoundingClientRect()
  return top >= stage.top && bottom <= stage.bottom
})

/** A panel takes nothing while it comes up, and neither do the ready words in it. */
const settled = panel => panel.evaluate(async element => {
  await Promise.all(element.getAnimations({ subtree: true }).map(({ finished }) => finished))
})

/** A strap cuts off what of its label stands out over the edge. */
const wholeLabel = strap => strap.evaluate(element => {
  const label = element.querySelector('span')
  const edge = element.getBoundingClientRect()
  const { left, right } = label.getBoundingClientRect()
  return left >= edge.left && right <= edge.right && label.scrollWidth <= label.clientWidth + 1
})

/** A finger pushes the row to the left, again as long as that moves it. */
async function swipeToTheEnd(page, row) {
  const finger = await page.context().newCDPSession(page)
  const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
  const push = async () => {
    const { x, y, width, height } = await row.boundingBox()
    const at = share => ({ x: x + width * share, y: y + height / 2 })
    await touch('touchStart', at(0.9))
    for (const share of [0.7, 0.5, 0.3, 0.1]) await touch('touchMove', at(share))
    // Chromium lets a row run on unless the finger rests for 80 ms first, and a running row swallows the next touch.
    await page.waitForTimeout(100)
    await touch('touchEnd')
    return row.evaluate(element => new Promise(resolve =>
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(element.scrollLeft)))))
  }
  try {
    for (let before = 0, now = await push(); now > before; now = await push()) before = now
  } finally {
    await finger.detach()
  }
}

/** A window on a desktop that is so narrow that the board lays itself out as on a phone. */
async function inNarrowWindow(page, look) {
  const wide = page.viewportSize()
  await resizeDashboard(page, { width: 420, height: wide.height })
  try {
    await look()
  } finally {
    await resizeDashboard(page, wide)
  }
}

/** With a mouse that has only a wheel, what lies beyond the edge of a row is out of reach. */
async function wrapsForMouse(row) {
  const { beyond, rows } = await row.evaluate(node => ({
    beyond: node.scrollWidth - node.clientWidth,
    rows: new Set([...node.children].map(child => child.offsetTop)).size,
  }))
  assert.equal(beyond, 0, 'No button may lie beyond the edge of the row')
  assert(rows > 1, 'The window must be too narrow for one row')
}

// Only Chromium exposes a touch-drag session. In the other engines,
// follow the native tab order and check the last target before tapping.
async function reachLastSentence(page, row, sentences) {
  const engine = page.context().browser().browserType().name()
  const before = await row.evaluate(node => node.scrollLeft)
  const hidden = !(await inSight(sentences.last()))
  if (engine === 'chromium') {
    await swipeToTheEnd(page, row)
  } else {
    await sentences.first().focus()
    const count = await sentences.count()
    for (let i = 1; i < count; i++) {
      await page.keyboard.press(tabKey(page))
      await sentences.nth(i).and(page.locator(':focus')).waitFor()
    }
  }
  const last = await sentences.last().elementHandle()
  try {
    const ready = await page.waitForFunction(fullyVisible, last)
    await ready.dispose()
  } finally {
    await last.dispose()
  }
  const after = await row.evaluate(node => node.scrollLeft)
  if (hidden) assert(after > before, 'The row must reveal the last sentence before it is tapped')
  console.info('Design sentence row', engine, engine === 'chromium' ? 'swipe' : tabKey(page), { before, after })
}

export async function checkDesignQuestion({ page, origin, size, capture, sheets }) {
  const installation = 'studio', owner = 'dawn'
  const { files, drafts: [list, next, noon], boxes } = sheets
  const asked = (design, [one, other], round) => ({
    design, owner, brief: '동네 리그 일정', frames: one.map(({ frame }) => frame),
    drafts: [aDraft(2, other, { who: owner }), aDraft(1, one, { who: owner })],
    rounds: [aRound(design, 1, { 1: one, 2: other }, [1, 2], { who: owner, ...round })],
  })
  const designs = [
    asked('next-match', [list, next], {
      question: '어느 쪽에서 다음 경기를 더 빨리 찾으셨나요?', differ: ['scale', 'space'],
      decides: { what: 'build', say: '배치를 골라 주세요. 무엇이 먼저 보이고 어떻게 놓였는지 보면 됩니다.' },
    }),
    // The fullest that a question gets: all the words that it may have, and every facet as a reason.
    asked('match-day', [list, noon], {
      question: LONGEST_QUESTION, because: LONGEST_REASON, differ: FACETS,
      decides: { what: 'look', say: '모습을 골라 주세요. 색과 글자, 모양을 보면 됩니다.' },
    }),
  ]
  const studio = designStudio({ installation, files, designs })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    return graphqlOperation(request.url(), { body: request.postData() }) === 'LaneAddonsRelayQuery'
      ? route.fulfill({ json: studio.addons() }) : route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/lane-addons/'), async route => {
    const request = route.request()
    const { action } = request.postDataJSON()?.arguments ?? {}
    if (action?.kind === 'elements') {
      return route.fulfill({ json: { status: 'confirmed', result: { elements: boxes.get(action.picture), colours: [], sizes: [] } } })
    }
    const answer = await studio.fetch(request.url(), { body: request.postData() })
    if (answer === undefined) return route.fallback()
    return route.fulfill({ status: answer.status, json: await answer.json() })
  })
  // A word that is opened asks what became of its message. On a question it leaves with the answer, so there is none.
  const chats = keeperChats()
  await page.route(url => url.origin === origin && url.pathname.startsWith(`/api/v1/keepers/${owner}/chat/operations/`), async route => {
    const answer = chats.fetch(route.request().url())
    return route.fulfill({ status: answer.status, json: await answer.json() })
  })

  const board = page.locator('.db-room')
  const named = name => board.getByRole('button', { name, exact: true })
  const press = target => size === 'phone' ? target.tap() : target.click()
  const ready = {}
  for (const { design, rounds: [{ round, ask, question, because, order, shown, decides: { what, say } }] } of designs) {
    const keep = step => capture(page, `${size}-design-question-${what}-${step}`)
    await page.goto(origin + '/dashboard/#' + designQuestionLink(installation, { design, round }))
    const heading = board.getByRole('heading', { name: question, exact: true })
    await heading.waitFor()
    for (const draft of order) {
      await board.locator(`figure[data-draft="${draft}"] img.db-page[src]`).evaluate(image => image.decode())
    }
    await keep('asked')
    const line = board.getByText(say, { exact: true })
    const [first, second] = [await line.boundingBox(), await heading.boundingBox()]
    assert(first.y + first.height <= second.y, 'What to look for comes before the question')
    assert(await inSight(line), 'What to look for must be in the window')
    if (because !== null) {
      const reason = board.getByText(because, { exact: true })
      assert(second.y + second.height <= (await reason.boundingBox()).y, 'Why the Keeper asks comes after the question')
      assert(await inSight(reason), 'Why the Keeper asks must be in the window')
    }
    // Who sees nothing but words does not know that there are drafts below them.
    const drawn = board.locator(`figure[data-draft="${order[0]}"] img.db-page[src]`)
    const lies = await drawn.evaluate((image) => {
      const { top, width } = image.getBoundingClientRect()
      return { top, page: image.naturalWidth, scale: width / image.naturalWidth }
    })
    const [, title] = boxes.get(shown[order[0]].find(({ width }) => width === lies.page).picture)
    const room = (await board.locator('.db-beam').boundingBox()).y - lies.top
    assert(room >= (title.y + title.height) * lies.scale, 'The title of the first draft must be in the window')

    // A press on a picture asks for words, and leaves the answers and the pictures where they can be seen.
    const position = { x: (title.x + title.width / 2) * lies.scale, y: (title.y + title.height / 2) * lies.scale }
    await (size === 'phone' ? drawn.tap({ position }) : drawn.click({ position }))
    const bigger = named('더 크게')
    await bigger.waitFor()
    await settled(board.locator('.db-pin-editor'))
    // The room changes its height here, and a Mac may then show the stage's scrollbar for a while. It takes no room of
    // its own: its 15px lie on the last 5px of the clip, which ends 10px above the edge of the stage.
    const underScrollbar = size !== 'phone' && isMacWebKit(page) ? 5 : 0
    const together = 'The words about a place and the answers must be in the window together'
    assert(await inSight(bigger), together)
    assert(await inSight(board.locator('.db-clip').first(), underScrollbar), together)
    const pin = board.locator('.db-pin[data-in-hand]')
    assert(await onStage(pin), 'The place that was pressed must stay in view')
    await keep('place')
    await press(named('요소 속성'))
    await board.getByRole('region', { name: '요소 속성' }).waitFor()
    await keep('properties')
    assert(await onStage(pin), 'What the numbers are of must stay in view')
    await press(named('요소 속성'))
    await press(named('그만두기'))
    await bigger.waitFor({ state: 'detached' })
    if (size === 'desktop') {
      await inNarrowWindow(page, async () => {
        await drawn.click()
        await bigger.waitFor()
        await settled(board.locator('.db-pin-editor'))
        await keep('place-narrow')
        await wrapsForMouse(board.locator('.db-ready'))
        await press(named('그만두기'))
        await bigger.waitFor({ state: 'detached' })
      })
    }

    // A word at the lower end of the view is not lost under what opens about it.
    const lower = { x: 40 * lies.scale, y: 500 * lies.scale }
    await (size === 'phone' ? drawn.tap({ position: lower }) : drawn.click({ position: lower }))
    await bigger.waitFor()
    await settled(board.locator('.db-pin-editor'))
    await press(bigger)
    const left = named('남긴 말: 더 크게')
    await left.evaluate(pin => {
      const stage = pin.closest('.db-stage')
      stage.scrollTop += pin.getBoundingClientRect().bottom + 8 - stage.getBoundingClientRect().bottom
    })
    await press(left)
    await named('요소 속성').waitFor()
    await keep('left')
    assert(await onStage(left), 'The word that is open must stay in view')
    await press(named('빼기'))
    await left.waitFor({ state: 'detached' })
    await press(named('쓰는 법'))
    const help = board.getByRole('region', { name: '쓰는 법', exact: true })
    assert(await inSight(help.getByRole('listitem').last()), 'What to do on this screen must be in the window')
    await keep('help')
    await press(named('쓰는 법 닫기'))

    await press(named('다 별로입니다'))
    const hand = board.locator('.db-hand')
    await settled(hand)
    const row = board.getByRole('group', { name: '자주 하는 말' })
    const sentences = row.getByRole('button')
    const scale = named('글자 크기')
    const handIn = named('맡기기')
    ready[what] = await sentences.count()
    assert(await inSight(sentences.first()), 'A no must show what it may mean')
    assert(await inSight(handIn), 'A no must leave the button that hands it in within the window')
    assert(await wholeLabel(scale), 'The name of a reason must not be cut off')
    await keep('none')
    if (size === 'desktop') {
      await inNarrowWindow(page, async () => {
        await settled(hand)
        await keep('none-narrow')
        await wrapsForMouse(row)
        assert(await inSight(handIn), 'The sentences must leave the button that hands them in within a narrow window')
      })
    }

    // With two sentences the words need more room.
    await press(scale)
    await press(sentences.first())
    if (size === 'phone') {
      await reachLastSentence(page, row, sentences)
      await keep('pushed')
    }
    const last = sentences.last()
    assert(await inSight(last), 'The last sentence must be within reach')
    await press(last)
    await last.and(board.getByRole('button', { pressed: true })).waitFor()
    const words = board.getByRole('textbox', { name: '하고 싶은 말' })
    const written = await words.inputValue() + ' 제목은 지금이 좋습니다.'
    await words.fill(written)
    assert(await inSight(handIn), 'The words must leave the button that hands them in within the window')
    await keep('words')
    if (size === 'phone') {
      // The browser of a phone keeps a part of the screen for its own bars.
      const screen = page.viewportSize()
      await resizeDashboard(page, devices['iPhone 14'].viewport)
      assert(await inSight(handIn), 'A short window must keep the button that hands them in, too')
      await keep('short')
      await resizeDashboard(page, screen)
    }
    console.info(size, 'design question', what, { room: Math.round(room), ready: ready[what],
      hand: await hand.evaluate(({ scrollHeight, clientHeight }) => ({ scrollHeight, clientHeight })) })

    await press(handIn)
    const said = board.getByRole('group', { name: '답', exact: true })
    await said.waitFor()
    const { answers } = studio.answers.find(({ ask_id }) => ask_id === ask)
    assert.equal(answers.find(({ question_id }) => question_id === 'words').response.text, written)
    assert(await wholeLabel(said.locator('[data-facet=scale]')), 'The name of a given reason must not be cut off')
    await keep('answered')
  }
  assert(ready.look > ready.build, 'A question about the look has more sentences ready')
  console.info(size, 'design questions, sentences that lie ready and answers in own words passed')
}
