// A person changes a draft by hand. What they move lies in its new place at once, and the studio's drawing of that comes
// after it. A page in a window of its own stands in for the studio: it gives its elements what was said of them, and is
// measured and photographed again.
import assert from 'node:assert/strict'
import { designDraftLink } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { measuredIn } from '../../tools/design/src/serve/place.ts'
import { focusedInStage, waitForPiece } from './theme-design-board.mjs'
import { showPage } from './theme-inspection.mjs'

const HANDLE = '.db-by-hand-frame > .db-move-grip'
const WIDTH = 390, HEIGHT = 1400
/** The colours and sizes that the foundation of this page has names for. */
const NAMES = {
  paper: { kind: 'colour', is: '#f6f1e4' }, navy: { kind: 'colour', is: '#152942' }, sun: { kind: 'colour', is: '#f2b84b' },
  'title.size': { kind: 'number', facet: 'scale', is: '36px' }, 'text.size': { kind: 'number', facet: 'scale', is: '18px' },
}
const GAMES = [['e4', '금 저녁 7시 반 · 새벽 대 노을'], ['e5', '토 오후 2시 · 파도 대 언덕'], ['e6', '일 오전 10시 · 골목 대 시장']]
const SHEET = `<!doctype html><html lang="ko"><meta charset="utf-8"><style>
  * { box-sizing: border-box; margin: 0; padding: 0 }
  main { width: ${WIDTH}px; height: ${HEIGHT}px; padding: 40px 28px; font: 18px/1.5 sans-serif; color: ${NAMES.navy.is}; background: ${NAMES.paper.is} }
  h1 { font-size: 36px }
  ul { display: flex; flex-direction: column; gap: 16px; margin-top: 28px; list-style: none }
  li { padding: 20px; border-radius: 12px; color: ${NAMES.paper.is}; background: ${NAMES.navy.is} }
</style><main data-mark="e1"><h1 data-mark="e2">이번 주 경기</h1>
  <ul data-mark="e3">${GAMES.map(([mark, words]) => `<li data-mark="${mark}">${words}</li>`).join('')}</ul></main></html>`

/** Runs in the page of the stand-in, and tells of it what the engine remembers of a drawing. */
function change({ changes, names }) {
  const at = mark => document.querySelector(`[data-mark="${mark}"]`)
  const px = value => typeof value === 'number' ? `${value}px` : names[value].is
  for (const { kind, mark, where, of, given } of changes) {
    const { style } = at(mark)
    if (kind === 'move') {
      at(of)[where](at(mark))
      continue
    }
    if (given.moved) style.translate = `${given.moved.x}px ${given.moved.y}px`
    if (given.width !== undefined) style.width = px(given.width)
    if (given.size !== undefined) style.fontSize = px(given.size)
    if (given.ground !== undefined) style.backgroundColor = names[given.ground]?.is ?? given.ground
    if (given.ink !== undefined) style.color = names[given.ink]?.is ?? given.ink
  }
  const tenth = n => Math.round(n * 10) / 10
  const hex = (css) => {
    const [red, green, blue, share = 1] = css.match(/[\d.]+/g).map(Number)
    return share === 0 ? undefined : `#${[red, green, blue].map(n => n.toString(16).padStart(2, '0')).join('')}`
  }
  const nodes = [], dresses = [], looks = {}
  for (const element of document.querySelectorAll('[data-mark]')) {
    const { mark } = element.dataset, style = getComputedStyle(element), rect = element.getBoundingClientRect()
    const words = element.children.length === 0 ? element.textContent : ''
    nodes.push({
      mark, within: element.parentElement.closest('[data-mark]')?.dataset.mark, tag: element.localName, words, reads: words,
      x: tenth(rect.left + scrollX), y: tenth(rect.top + scrollY), w: tenth(rect.width), h: tenth(rect.height),
      size: parseFloat(style.fontSize), weight: Number(style.fontWeight), family: style.fontFamily, ink: hex(style.color), fill: hex(style.backgroundColor),
    })
    const sets = style.display === 'flex', width = element.localName === 'main' ? style.width : element.style.width
    looks[mark] = {
      dress: dresses.length, attributes: {}, ...(sets && { lays: `flex ${style.flexDirection}` }),
      ...(getComputedStyle(element.parentElement).display === 'flex' && { sits: { x: 'normal' } }),
      takes: {
        'padding-top': style.paddingTop, 'padding-right': style.paddingRight, 'padding-bottom': style.paddingBottom, 'padding-left': style.paddingLeft,
        ...(sets && { 'row-gap': style.rowGap }), ...(width && { width }),
      },
    }
    dresses.push({ style: { display: style.display, 'line-height': '1.5em', radius: style.borderRadius }, rules: [] })
  }
  return { nodes, names, built: { places: {} }, worn: { rules: [], dresses, looks } }
}

/** Draws the page with these changes. What it drew is known by the picture. */
async function openEngine(browser, files) {
  const page = await browser.newPage({ viewport: { width: WIDTH, height: 844 } })
  const drawn = new Map()
  return {
    close: () => page.close(),
    factsOf: picture => drawn.get(picture),
    async draw(changes) {
      await showPage(page, SHEET)
      await page.evaluate(() => document.fonts.ready.then(() => undefined))
      const facts = await page.evaluate(change, { changes, names: NAMES })
      // The sheet is the whole page. A picture of an element waits for animation frames, and Firefox gives none to a window
      // that lies behind another of the same size.
      const bytes = await page.screenshot({ fullPage: true, scale: 'css' })
      const picture = await sha256(bytes)
      files.set(picture, { type: 'image/png', bytes })
      drawn.set(picture, facts)
      return { frame: String(WIDTH), width: WIDTH, height: HEIGHT, picture, glance: picture }
    },
  }
}

/** With a finger where the browser has one, and else with the mouse. `held` looks at the screen before it lets go. */
async function carry(page, size, from, by, held = async () => {}) {
  if (size === 'phone' && page.context().browser().browserType().name() === 'chromium') {
    const finger = await page.context().newCDPSession(page)
    const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
    try {
      await touch('touchStart', from)
      for (const share of [0.25, 0.5, 0.75, 1]) await touch('touchMove', { x: from.x + by.x * share, y: from.y + by.y * share })
      await held()
      await touch('touchEnd')
    } finally {
      await finger.detach()
    }
    return
  }
  await page.mouse.move(from.x, from.y)
  await page.mouse.down()
  try {
    await page.mouse.move(from.x + by.x, from.y + by.y, { steps: 12 })
    await held()
  } finally {
    await page.mouse.up()
  }
}

const middleOf = ({ x, y, width, height }) => ({ x: x + width / 2, y: y + height / 2 })

export async function checkDesignByHand({ page, origin, size, capture }) {
  const installation = 'studio', design = 'weekend', isPhone = size === 'phone'
  const files = new Map(), previews = []
  const engine = await openEngine(page.context().browser(), files)
  try {
    const own = await engine.draw([])
    const kept = {
      design, owner: 'dawn', brief: '이번 주 경기 안내', rounds: [], frames: [own.frame], drafts: [aDraft(1, [own], { who: 'dawn' })],
    }
    let shown = own
    const answer = result => Response.json({ status: 'confirmed', result })
    const studio = designStudio({ installation, files, designs: [kept], async between(_, body) {
      const action = body.arguments?.action
      if (action?.kind === 'elements') return answer(measuredIn(engine.factsOf(action.picture)))
      if (action?.kind === 'hand_preview') {
        previews.push(action.changes)
        shown = await engine.draw(action.changes)
        const { picture, width, height } = shown
        return answer({ ...measuredIn(engine.factsOf(picture)), picture, width, height })
      }
      if (action?.kind === 'hand_apply') {
        kept.drafts = [aDraft(2, [await engine.draw(action.changes)], { from: 1, who: 'operator', note: action.note }), ...kept.drafts]
        return answer({ draft: 2, from: 1, state: 'drawn' })
      }
    } })
    await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
      const request = route.request()
      return graphqlOperation(request.url(), { body: request.postData() }) === 'LaneAddonsRelayQuery'
        ? route.fulfill({ json: studio.addons() }) : route.fallback()
    })
    await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
      const request = route.request()
      const result = await studio.fetch(request.url(), { body: request.postData() })
      await route.fulfill({ status: result.status, json: await result.json() })
    })
    await page.goto(origin + '/dashboard/#' + designDraftLink(installation, design, 1))

    const board = page.locator('.db-room')
    const press = name => board.getByRole('button', { name, exact: true }).click()
    const field = name => board.getByRole('textbox', { name, exact: true })
    const type = async (name, value) => {
      await field(name).fill(value)
      await field(name).press('Enter')
    }
    /** The fields say that the chosen element lies here. */
    const liesAt = (...place) => page.waitForFunction(place => ['X', 'Y'].every((side, index) =>
      Number(document.querySelector(`.db-by-hand input[aria-label="${side}"]`)?.value) === place[index]), place, { timeout: 5000 })
      .catch(async error => {
        const seen = await Promise.all(['X', 'Y'].map(side => field(side).inputValue()))
        throw new Error(`The fields should say ${place}, and say ${seen}`, { cause: error })
      })
    const panel = board.getByRole('group', { name: '요소 고치기' })
    const primary = board.locator('figure[data-draft="1"]')
    const picture = primary.locator('img.db-page')
    const frame = primary.locator('.db-by-hand-frame')
    const node = mark => engine.factsOf(shown.picture).nodes.find(one => one.mark === mark)
    /** The page on display is the studio's own drawing of all that was changed, and the frame lies around the element there. */
    const settled = async (count, mark) => {
      await page.waitForFunction(count => {
        const row = document.querySelector('.db-changes')
        return row?.textContent.includes(`고친 것 ${count}개`) && row.querySelector('[role=status]').textContent === ''
          && !document.querySelector('.db-aside')
      }, count)
      await picture.evaluate(image => image.decode())
      const seen = await frame.evaluate((element, width) => {
        const box = element.getBoundingClientRect(), sheet = element.closest('.db-sheet').getBoundingClientRect(), scale = sheet.width / width
        return { x: (box.x - sheet.x) / scale, y: (box.y - sheet.y) / scale, w: box.width / scale, h: box.height / scale }
      }, WIDTH)
      const drawn = node(mark)
      for (const side of ['x', 'y', 'w', 'h']) {
        assert(Math.abs(seen[side] - drawn[side]) < 1.5, `The frame is not around ${mark}: ${side} ${seen[side]}, drawn at ${drawn[side]}`)
      }
      for (const row of [panel, board.locator('.db-changes')]) {
        assert(await row.evaluate(one => one.scrollWidth <= one.clientWidth + 1), 'The fields need room for all of their width')
      }
    }
    /** All of it is taken back, and the panel closed. The page as it is needs no other drawing. */
    const clear = async (heading) => {
      await settled(1, heading.mark)
      const asked = previews.length
      await press('모두 취소')
      await liesAt(heading.x, heading.y)
      shown = own
      await press('그만두기')
      await panel.waitFor({ state: 'detached' })
      assert.equal(previews.length, asked)
    }
    await picture.evaluate(image => image.decode())
    if (!isPhone) {
      const heading = node('e2')
      await carryToEdge({ page, picture, heading, hold: () => capture(page, size + '-design-by-hand-edge') })
      await focusedInStage(page, HANDLE)
      await liesAt(heading.x, HEIGHT - heading.h)
      await clear(heading)
      await dropWhileScrolling(page, picture, heading)
      await clear(heading)
      await page.keyboard.press('0')
      await board.getByRole('button', { name: '확대 맞춤', pressed: true }).waitFor()
      await board.locator('.db-stage').evaluate(stage => stage.scrollTo({ top: 0 }))
    }

    // The second game goes before the first one: with a mouse without anything before that, and with a finger by the handle.
    const first = node('e4'), second = node('e5')
    const sheet = await picture.boundingBox(), scale = sheet.width / WIDTH
    const at = { x: (second.x + second.w / 2) * scale, y: (second.y + second.h / 2) * scale }
    if (isPhone) {
      await picture.click({ position: at })
      await press('직접 고치기')
      await panel.waitFor()
      await focusedInStage(page, HANDLE)
      await capture(page, size + '-design-by-hand-handle')
      // With room above the first game nothing scrolls while the finger goes there.
      await picture.evaluate((image, y) => {
        const stage = image.closest('.db-stage')
        stage.scrollTop += image.getBoundingClientRect().top + y - stage.getBoundingClientRect().top - 60
      }, first.y * scale)
    }
    const taken = isPhone ? middleOf(await primary.locator(HANDLE).boundingBox()) : { x: sheet.x + at.x, y: sheet.y + at.y }
    // Its middle has to pass that of the first one, and to stay in the list. The line between two games has no height.
    const up = { x: 0, y: -Math.round((second.y - first.y + 14) * scale) }
    const landing = () => primary.locator('.db-landing').waitFor({ state: 'attached' })
    if (!isPhone) {
      const asked = previews.length
      await carry(page, size, taken, up, async () => {
        await landing()
        await page.keyboard.press('Escape')
        await primary.locator('.db-move-box').waitFor({ state: 'detached' })
      })
      assert.equal(previews.length, asked, 'What was given up while it was held is no change')
    }
    await carry(page, size, taken, up, async () => {
      await landing()
      if (!isPhone) await waitForPiece(page, up)
      await capture(page, size + '-design-by-hand-carried')
    })
    await settled(1, 'e5')
    assert.deepEqual(previews.at(-1), [{ kind: 'move', mark: 'e5', where: 'before', of: 'e4' }])
    if (!isPhone) {
      const [now, fields] = await Promise.all([picture.boundingBox(), panel.boundingBox()])
      for (const side of ['x', 'y', 'width']) assert.equal(now[side], sheet[side], 'The page stays where it was when the fields open')
      assert(fields.x >= now.x + now.width, 'The fields open beside a page that leaves room for them')
    }
    await capture(page, size + '-design-by-hand')

    // The arrow keys go on from there, and the numbers count from the page or from the box around it.
    await frame.and(page.locator(':focus')).waitFor()
    await page.keyboard.press('ArrowRight')
    await page.keyboard.press('Shift+ArrowDown')
    await settled(2, 'e5')
    await liesAt(first.x + 1, first.y + 10)
    await press('부모 기준')
    await liesAt(1, 10)
    await primary.locator('.db-distance[data-side="top"] > b').waitFor()
    await capture(page, size + '-design-by-hand-around')
    await press('시안 기준')

    await type('글자 크기', '24')
    await settled(3, 'e5')
    await board.getByRole('combobox', { name: '배경색 이름' }).selectOption('sun')
    await board.getByRole('combobox', { name: '글자색 이름' }).selectOption('navy')
    await settled(5, 'e5')
    const narrower = 60, edge = primary.locator('.db-stretch[data-edge="right"]')
    await edge.scrollIntoViewIfNeeded()
    await carry(page, size, middleOf(await edge.boundingBox()), { x: -narrower, y: 0 })
    await settled(6, 'e5')
    const width = Number(await field('폭').inputValue())
    assert(Math.abs(width - (second.w - narrower / scale)) <= 1, `Drawn ${narrower} to the left, it is ${width} wide instead of ${second.w}`)
    assert.deepEqual(previews.at(-1).at(-1), {
      kind: 'give', mark: 'e5', frame: own.frame, every: false,
      given: { moved: { x: 1, y: 10 }, size: 24, ground: 'sun', ink: 'navy', width },
    })
    await capture(page, size + '-design-by-hand-given')

    // The last step goes back and comes again, without another drawing.
    const asked = previews.length
    await page.keyboard.press('ControlOrMeta+z')
    await page.waitForFunction(width => document.querySelector('input[aria-label="폭"]').value === String(width), second.w)
    await page.keyboard.press('ControlOrMeta+Shift+z')
    await page.waitForFunction(width => document.querySelector('input[aria-label="폭"]').value === String(width), width)
    assert.equal(previews.length, asked)

    await press('새 시안으로 만들기')
    const link = designDraftLink(installation, design, 2, { compare: 1, frame: own.frame })
    await page.waitForURL(url => url.hash === '#' + link)
    await board.locator('figure[data-draft="2"] img.db-page').evaluate(image => image.decode())
    assert.equal(await board.locator('.db-changes').count(), 0)
    assert(!studio.calls.some(({ kind }) => kind === 'pin'), 'What is changed by hand is no word to a Keeper')
    await capture(page, size + '-design-by-hand-kept')
    console.info(size, 'a draft changed by hand became a new draft,', previews.length, 'drawings on the way')
  } finally {
    await engine.close()
  }
}

/** Where the heading is pressed, and how far down the pointer can go while the stage scrolls. */
const headingOn = (picture, heading, scale) => picture.evaluate((image, { heading, scale }) => {
  const stage = image.closest('.db-stage'), area = stage.getBoundingClientRect()
  const middle = (heading.x + heading.w / 2) * scale
  stage.scrollTop = 0
  if (stage.hasAttribute('data-zoomed')) stage.scrollLeft += image.getBoundingClientRect().left + middle - area.left - stage.clientWidth / 2
  const sheet = image.getBoundingClientRect()
  return { x: sheet.left + middle, y: sheet.top + (heading.y + heading.h / 2) * scale, edge: area.top + stage.clientHeight - 8 }
}, { heading, scale })

/** Holds the heading at the bottom edge of the stage. The page scrolls on under it, until the heading is at the end of the
 *  page and both are in sight. */
async function carryToEdge({ page, picture, heading, hold }) {
  const scale = (await picture.boundingBox()).width / WIDTH
  const { x, y, edge } = await headingOn(picture, heading, scale)
  const room = Math.floor(HEIGHT - heading.y - heading.h) * scale
  assert(edge - y < room, `The end of the page has to be out of reach before the stage scrolls: ${edge - y} of ${room}`)
  await page.mouse.move(x, y)
  await page.mouse.down()
  try {
    await page.mouse.move(x, edge, { steps: 12 })
    await waitForPiece(page, { x: 0, y: room })
    const seen = await page.waitForFunction(() => {
      const piece = document.querySelector('.db-move-box'), stage = piece.closest('.db-stage')
      const { bottom } = piece.parentElement.getBoundingClientRect()
      const past = stage.getBoundingClientRect().top + stage.clientHeight - bottom
      return past >= 0 && { scrolled: stage.scrollTop, past, below: bottom - piece.getBoundingClientRect().bottom }
    }, null, { timeout: 5000 })
    const end = await seen.jsonValue()
    await seen.dispose()
    console.info('DESIGN_CARRY_EDGE', JSON.stringify(end))
    // One step of the scrolling goes at most 36 pixels.
    assert(end.scrolled > 0 && end.past <= 36 && Math.abs(end.below) <= scale, 'The heading should end with the page, in sight')
    await hold()
  } finally {
    await page.mouse.up()
  }
}

// At 400% the page can scroll with the panel closed. Dropping the heading while still scrolling makes the panel take the
// space under the pointer.
async function dropWhileScrolling(page, picture, heading) {
  // After the mouse closes the panel, the next key must reach the stage without clicking the drawing again or focusing it
  // from the test.
  await page.getByRole('region', { name: '시안', exact: true }).and(page.locator(':focus')).waitFor()
  for (let times = 0; times < 2; times++) await page.keyboard.press('=')
  await page.waitForFunction(width => document.querySelector('figure[data-draft="1"] img.db-page').clientWidth === width, WIDTH * 4,
    { timeout: 5000 })
  const { x, y, edge } = await headingOn(picture, heading, 4)
  await page.mouse.move(x, y)
  await page.mouse.down()
  try {
    await page.mouse.move(x, edge)
    await page.waitForFunction(() => {
      const stage = document.querySelector('.db-stage')
      return stage.scrollTop > 0 && stage.scrollTop + stage.clientHeight < stage.scrollHeight
    }, null, { timeout: 5000 })
  } finally {
    await page.mouse.up()
  }
  console.info('DESIGN_DROP', JSON.stringify(await focusedInStage(page, HANDLE)))
}
