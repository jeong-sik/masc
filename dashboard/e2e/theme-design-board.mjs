import assert from 'node:assert/strict'
import { buffer } from 'node:stream/consumers'
import { designBoardPath, designDraftLink, designStoryLink, keeperPath } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { keeperChats } from '../src/test-support/keeper-chats.ts'
import { measuredIn, placeAt } from '../../tools/design/src/serve/place.ts'
import { tar } from '../../tools/design/src/carry/tar.ts'
import { readDesignArea } from './theme-design-near.mjs'
import { focusTransfers, observeGesture } from './studio-gesture.mjs'
import { exercise } from './design-carry-clock.mjs'

// As long as a note of three directions gets.
const NOTE = '세 방향을 두고 첫째를 그렸습니다. 첫째는 시각표입니다. 시작하는 시각을 맨 위에 가장 크게 두고, 대진과 장소를 그 아래 한 줄씩 놓습니다. '
  + '모습은 체육관 벽에 붙는 경기 시간표에서 왔습니다. 둘째는 대진표입니다. 두 모임의 이름을 양쪽에 크게 세우고, 시각은 그 사이에 작은 글로 적습니다. '
  + '모습은 결승전 포스터에서 왔습니다. 셋째는 약도입니다. 체육관으로 오는 길을 먼저 그리고, 시각과 대진은 길이 끝나는 곳에 적습니다. '
  + '모습은 동네 가게 문에 붙은 찾아오는 길에서 왔습니다. 처음 오는 사람이 가장 먼저 찾는 것이 시각이라서 첫째부터 그렸습니다. '
  + '중계할 주소는 아직 정해지지 않아서 방송의 이름만 적었습니다. 경기장 사진은 받지 못해 넣지 않았습니다. 받으면 시각 옆의 빈 자리에 놓겠습니다. '
  + '점수를 적을 자리는 경기가 끝난 뒤에 장소와 바꿉니다. 둘째와 셋째는 아직 그리지 않았습니다. '
  + '이 시안이 마음에 걸리면 그 가운데 하나에서 다시 시작하겠습니다.'

// Produce real PNG files locally in the same browser. No project data leaves the fixture.
async function card(page, colour, title) {
  await page.setContent(`<html lang="ko"><style>
    * { box-sizing:border-box } body { margin:0; font:16px/1.5 sans-serif }
    article { width:360px; padding:24px; color:white; background:${colour} }
    h1 { margin:28px 0 0; font-size:34px } p { margin:8px 0 }
    footer { border-top:1px solid #ffffff60; margin-top:28px; padding-top:16px }
  </style><article>동네 리그 · 예시<h1>${title}</h1>
    <p>새벽 vs 노을</p><footer>장소　우리 체육관<br>중계　동네 방송</footer></article></html>`)
  const box = page.locator('article')
  const bytes = await box.screenshot()
  const { width, height } = await box.boundingBox()
  const picture = await sha256(bytes)
  // Measure the same heading that is in the PNG. Only this fixture knows the
  // sample markup. The application receives the public projection of its boxes.
  const heading = await box.locator('h1').evaluate(element => {
    const style = getComputedStyle(element)
    const rect = element.getBoundingClientRect()
    // Match readNodes in tools/design/src/eyes/nodes.ts. A 24px inset can
    // otherwise arrive as 23.999998px on a scaled WebKit viewport.
    const tenth = n => Math.round(n * 10) / 10
    return {
      mark: 'e2', within: 'e1', tag: 'h1', words: element.textContent, reads: element.textContent,
      x: tenth(rect.left + scrollX), y: tenth(rect.top + scrollY), w: tenth(rect.width), h: tenth(rect.height),
      size: parseFloat(style.fontSize), weight: Number(style.fontWeight),
      family: style.fontFamily, ink: '#ffffff',
    }
  })
  const facts = {
    nodes: [{ mark: 'e1', tag: 'article', words: '', x: 0, y: 0, w: width, h: height, fill: colour }, heading],
    built: { places: {} }, worn: { looks: {} },
  }
  return { bytes, shot: { width, height, picture, glance: picture, frame: String(width) }, facts, heading }
}

// Playwright retries a click on an inert target. Observe the first frame
// that contains this control instead, before an entrance effect can finish.
async function openForInput(board, selector, open) {
  const reading = await board.evaluateHandle((root, selector) => {
    if (root.querySelector(selector)) throw Error('Control is already present: ' + selector)
    const reachable = control => {
      const rect = control.getBoundingClientRect()
      return control.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    }
    let finish
    const first = new Promise(done => { finish = done })
    const observer = new MutationObserver(() => {
      const control = root.querySelector(selector)
      if (!control) return
      observer.disconnect()
      requestAnimationFrame(() => {
        const preset = root.querySelector('.db-ready-word')
        finish({ accepts: reachable(control), canSend: !!preset && reachable(preset) })
      })
    })
    observer.observe(root, { childList: true, subtree: true })
    return { first, stop: () => observer.disconnect() }
  }, selector)
  try {
    await open()
    await board.locator(selector).waitFor({ state: 'attached' })
    const { accepts, canSend } = await reading.evaluate(sample => sample.first)
    assert(accepts, selector + ' must accept a pointer on its first frame')
    assert(!canSend, 'A second tap must not send a note on the first frame')
  } finally {
    await reading.evaluate(sample => sample.stop())
    await reading.dispose()
  }
}

/** Waits until a piece lies this far from the hole it left. It is a little larger while it is held, so its middle counts. */
async function waitForPiece(page, shift) {
  const seen = await page.waitForFunction(({ x, y }) => {
    const [hole, piece] = ['.db-move-hole', '.db-move-box'].map(part => {
      const box = document.querySelector(part)?.getBoundingClientRect()
      return box && { x: box.x + box.width / 2, y: box.y + box.height / 2 }
    })
    return hole && piece && Math.abs(piece.x - hole.x - x) < 1 && Math.abs(piece.y - hole.y - y) < 1
  }, shift, { timeout: 5000 })
  await seen.dispose()
}

async function dragProposal(page, size, grip, shift) {
  await grip.click({ trial: true })
  const box = await grip.boundingBox()
  const x = Math.round(box.x + box.width / 2), y = Math.round(box.y + box.height / 2)
  if (size === 'phone' && page.context().browser().browserType().name() === 'chromium') {
    const finger = await page.context().newCDPSession(page)
    const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
    try {
      await touch('touchStart', { x, y })
      await touch('touchMove', { x: x + shift.x, y: y + shift.y })
      await touch('touchEnd')
    } finally {
      await finger.detach()
    }
  } else {
    await page.mouse.move(x, y)
    const finish = size === 'desktop' && await observeGesture(grip)
    try {
      await page.mouse.down()
      await page.mouse.move(x + shift.x, y + shift.y, { steps: finish ? 24 : 4 })
      if (finish) await waitForPiece(page, shift)
    } finally {
      await page.mouse.up()
      if (finish) console.info('DESIGN_ARRANGE', JSON.stringify(await finish()))
    }
  }
}

// Enter on Close returns focus to the opener. Its repeat must not open
// the same panel again, but a fresh press should still work.
async function closeAndReopen(page, panel, name, opener) {
  await panel.getByRole('button', { name, exact: true }).focus()
  await page.keyboard.down('Enter')
  try {
    await panel.waitFor({ state: 'detached' })
    const focused = opener.and(page.locator(':focus'))
    await focused.waitFor()
    await page.keyboard.down('Enter')
    assert.equal(await panel.count(), 0, name + ' must stay closed while Enter is held')
    assert.equal(await focused.count(), 1)
  } finally {
    await page.keyboard.up('Enter')
  }
  await page.keyboard.press('Enter')
  await panel.waitFor()
}

async function checkPublishedFiles({ page, size, capture, studio, files, kept, start }) {
  const component = 'components/Schedule.tsx'
  const sources = new Map([
    [component, `import './Schedule.css'

export function Schedule() {
  return (
    <article className="game">
      <h1>오후 2시</h1>
      <p>새벽 vs 노을</p>
    </article>
  )
}
`],
    ['components/Schedule.css', '.game { background: var(--night); color: white; }'],
    ['tokens.json', JSON.stringify({ night: { $type: 'color', $value: { colorSpace: 'srgb', components: [0.08, 0.16, 0.26] } } })],
  ])
  const parts = Array.from(sources, ([path, value]) => ({ name: kept.design + '/' + path, data: Buffer.from(value) }))
  const bytes = tar(parts), sha = await sha256(bytes)
  const entries = await Promise.all(parts.map(async ({ name, data }) => ({
    path: name.slice(kept.design.length + 1), from: bytes.indexOf(data), bytes: data.length, sha: await sha256(data), text: true,
  })))
  entries.sort((a, b) => a.from - b.from)
  files.set(sha, { type: 'application/x-tar', bytes, entries })
  kept.releases = [{ version: '1.0.0', draft: 1, kind: 'first', at: kept.drafts[0].at + 1, who: kept.owner, chosen: null, tar: sha, bytes: bytes.length }]
  await page.reload()
  const open = page.getByRole('button', { name: '파일 보기', exact: true })
  await open.scrollIntoViewIfNeeded()
  await capture(page, size + '-design-published')
  assert(!studio.calls.some(action => action.kind === 'release_files'))
  await open.click()
  const dialog = page.getByRole('dialog', { name: '1.0.0 파일' })
  const select = dialog.getByRole('combobox', { name: '파일 선택' })
  await select.waitFor()
  const reads = () => studio.calls.flatMap(action => action.of ?? []).filter(one => one.sha === sha)
  assert.equal(reads().length, 0)
  for (const [path, source] of sources) {
    await select.selectOption(path)
    const save = dialog.getByRole('link', { name: '이 파일 받기' })
    await save.waitFor()
    assert.equal(await dialog.locator('pre').textContent(), source)
    assert(await dialog.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
    if (path === component) await capture(page, size + '-design-release-files')
    const downloaded = page.waitForEvent('download')
    await save.click()
    const file = await downloaded
    assert.equal(file.suggestedFilename(), path.split('/').at(-1))
    assert.deepEqual(await buffer(await file.createReadStream()), Buffer.from(source))
  }
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  assert.equal(reads().reduce((sum, one) => sum + one.most, 0),
    parts.reduce((sum, part) => sum + part.data.length, 0))
  const bundled = page.waitForEvent('download')
  await page.getByRole('button', { name: '전체 내려받기', exact: true }).click()
  const archive = await bundled
  assert.equal(archive.suggestedFilename(), kept.design + '-1.0.0.tar')
  assert.deepEqual(await buffer(await archive.createReadStream()), bytes)
  start?.()
  await page.getByRole('link', { name: '시안 1 비교', exact: true }).click()
  await page.locator('figure[data-draft="1"] img.db-page[src]').first().evaluate(image => image.decode())
  console.info(size, 'release files opened and downloaded with identical React, CSS and token bytes')
  console.info(size, 'release files, full archive and draft comparison were all reachable')
}

// Expand an offscreen draft after a return. Its neighbours must follow
// the text when the grid wraps to one column behind the open picture.
async function checkLongNote(page, board, card, draft) {
  const viewport = page.viewportSize()
  const fold = card.getByRole('button', { name: '접기', exact: true })
  const expand = card.getByRole('button', { name: '더 보기', exact: true })
  await card.scrollIntoViewIfNeeded()
  const height = () => card.evaluate(node => node.getBoundingClientRect().height)
  const compact = await height()
  await expand.click()
  await fold.waitFor()
  assert(await height() > compact, 'An expanded note must grow beyond its previous height')
  await card.locator(':scope > a').click()
  await board.locator('figure[data-draft="' + draft + '"] img.db-page[src]').first().waitFor()
  try {
    await page.setViewportSize({ width: 760, height: viewport.height })
    await page.goBack()
    await card.scrollIntoViewIfNeeded()
    await fold.waitFor()
    assert(await card.evaluate(node => {
      const bounds = node.getBoundingClientRect()
      const next = node.nextElementSibling.getBoundingClientRect()
      const content = node.querySelector(':scope > div').getBoundingClientRect()
      return content.bottom <= bounds.bottom + 1 && next.top >= bounds.bottom
    }), 'Returning to a narrower history must keep the note inside its own row')
    const tall = await height()
    await fold.click()
    await expand.waitFor()
    assert(await height() < tall, 'Folding the note must give the space back to the list')
    console.info('DESIGN_NOTE Open, return in one column and fold')
  } finally {
    await page.setViewportSize(viewport)
  }
}

async function scrollHistory({ page, board, installation, designs, cards, capture }) {
  // Keep the assets identical across revisions to isolate the cost of
  // scrolling the board from the cost of downloading and decoding images.
  const design = 'season', count = 160
  const drafts = Array.from({ length: count }, (_, i) => {
    const n = count - i
    return aDraft(n, [cards[i % cards.length].shot], { from: n === 1 ? null : 1, note: i === count / 2 ? NOTE : '' })
  })
  const pins = drafts.map(({ n, shots: [shot] }) => ({
    id: n, draft: n, frame: shot.frame, picture: shot.picture, x: 12, y: 40, say: String(n), at: 1798000000,
  }))
  designs.push({ design, owner: 'dawn', brief: design, frames: [pins[0].frame], drafts, pins, rounds: [] })
  try {
    await page.goto(new URL('/dashboard/#' + designStoryLink(installation, design), page.url()).href)
    const table = board.locator('.db-table')
    await table.locator('.db-drawn .db-leaf img').first().waitFor()
    const scroll = async (table, step) => {
      const height = table.clientHeight, end = table.scrollHeight - height
      if (!height || end <= 0) throw new Error('Expected a scrollable design history')
      const stride = step || height
      const last = step ? 24 : Math.ceil(end / height)
      const gaps = []
      if (step) {
        table.scrollTop = 0
        await new Promise(requestAnimationFrame)
      }
      let previous = await new Promise(requestAnimationFrame)
      for (let i = step ? 1 : 0; i <= last; i++) {
        table.scrollTop = i * stride
        const now = await new Promise(requestAnimationFrame)
        gaps.push(now - previous)
        previous = now
      }
      return gaps
    }
    const gaps = await table.evaluate(scroll, 0)
    console.info('DESIGN_HISTORY', JSON.stringify({ count, gaps }))
    const oldest = table.locator('.db-drawn').last()
    assert(await oldest.evaluate(node => {
      const { top, bottom } = node.getBoundingClientRect()
      return top < innerHeight && bottom > 0
    }), 'The oldest draft should be reachable')
    const sibling = table.locator('.db-drawn').nth(count - 2).locator('.db-branch-link').last()
    assert.equal(await sibling.getAttribute('href'), '#' + designDraftLink(installation, design, 2, { compare: count }))
    const pin = oldest.locator('.db-remark')
    assert.equal(await pin.getAttribute('href'), '#' + designDraftLink(installation, design, 1, { frame: pins[0].frame }))
    // Revisit the oldest card with its image already on the shelf. A new
    // remark from the worker still has to reach the correct card.
    const thumbnail = oldest.locator(':scope > a img')
    const url = await thumbnail.evaluate(image => image.src)
    const saved = await thumbnail.evaluateHandle(image => image)
    await oldest.locator(':scope > a').click()
    await board.locator('figure[data-draft="1"] img.db-page[src]').first().evaluate(image => image.decode())
    assert.equal(await table.isVisible(), false)
    assert.equal(await saved.evaluate(image => image.isConnected && image.getClientRects().length === 0), true)
    const more = { ...pins.at(-1), id: count + 1, x: 18, say: '여기서 다시 시작' }
    pins.push(more)
    await page.goBack()
    const added = oldest.getByRole('link', { name: new RegExp(more.say) })
    await added.waitFor()
    assert(await thumbnail.evaluate((image, previous) => image === previous, saved))
    await saved.dispose()
    assert.equal(await added.getAttribute('href'), '#' + designDraftLink(installation, design, 1, { frame: more.frame }))
    assert(await thumbnail.evaluate(async (image, original) => {
      await image.decode()
      const { top, bottom } = image.getBoundingClientRect()
      return image.src === original && top < innerHeight && bottom > 0
    }, url), 'Back should restore the same picture in view without fetching another copy')
    // The browser chooses the rendering margin. Report how many distant
    // pictures it skipped without requiring a specific margin or timing.
    const pending = await table.evaluate(root => {
      const images = [...root.querySelectorAll('.db-drawn > a img')]
      if (!images[0]?.checkVisibility) return null
      return images.filter(img => !img.checkVisibility({ contentVisibilityAuto: true })).length
    })
    console.info('DESIGN_RETURN', JSON.stringify({ count, pending }))
    if (page.context().browser().browserType().name() === 'chromium') {
      assert(pending > 0, 'Returning to the last draft should skip rendering distant pictures')
      assert(await thumbnail.evaluate(img => img.checkVisibility({ contentVisibilityAuto: true })),
        'The restored picture must render immediately')
    }
    // The oldest card just got a new note. Use its unchanged neighbour
    // to exercise a retained link that already has keyboard focus.
    const next = table.locator('.db-drawn > a').nth(count - 2)
    await next.focus()
    assert(await next.evaluate(a => document.activeElement === a))
    await next.click()
    await board.locator('figure[data-draft="2"] img.db-page[src]').first().evaluate(image => image.decode())
    assert(await table.evaluate(root => {
      const link = root.querySelector('.db-drawn > a')
      link.focus({ preventScroll: true })
      return root.hidden && !root.contains(document.activeElement)
    }), 'A hidden history must not take focus from the opened draft')
    await page.goBack()
    await next.waitFor()
    console.info('DESIGN_REOPEN Focused thumbnail opened and returned')
    if (!await page.evaluate(() => CSS.supports('overflow-clip-margin', '8px'))) {
      const previousScroll = await table.evaluate(root => root.scrollTop)
      await page.keyboard.press('Tab')
      await next.focus()
      assert(await next.evaluate(link => {
        const leaf = link.querySelector('.db-leaf')
        if (!leaf || !link.matches(':focus-visible') || !link.closest('.db-drawn[data-measured]')) return false
        const ring = getComputedStyle(leaf, '::after')
        return ring.content !== 'none' && ring.borderTopStyle === 'solid'
          && ring.borderTopWidth === '3px' && ring.boxShadow !== 'none'
      }), 'A retained thumbnail must paint its keyboard ring above the picture')
      await capture(page, 'desktop-design-history-keyboard-focus')
      await table.evaluate((root, top) => { root.scrollTop = top }, previousScroll)
    }
    const step = 36
    const short = await table.evaluate(scroll, step)
    assert(Math.abs(await table.evaluate(root => root.scrollTop) - step * short.length) < 1)
    console.info('DESIGN_SCROLL', JSON.stringify({ step, gaps: short }))
    const focus = await table.locator('.db-drawn > a').evaluateAll(focusTransfers)
    assert(Math.abs(await table.evaluate(root => root.scrollTop) - step * short.length) < 1,
      'Inspecting focus without scrolling must leave the same drafts in view')
    console.info('DESIGN_FOCUS', JSON.stringify(focus))
    // Chromium includes links in the default tab order on this desktop.
    // Keep the mouse over the same picture when returning by keyboard.
    if (page.context().browser().browserType().name() === 'chromium') {
      await table.evaluate(root => { root.scrollTop = 0 })
      const link = table.locator('.db-drawn > a').first()
      await link.hover()
      assert(await link.evaluate(a => getComputedStyle(a.querySelector('.db-leaf')).outlineStyle !== 'none'))
      await link.focus()
      await page.keyboard.press('Tab')
      await page.keyboard.press('Shift+Tab')
      const focused = await link.evaluate(a => a.matches(':hover:focus-visible')
        && getComputedStyle(a).outlineStyle !== 'none'
        && getComputedStyle(a.querySelector('.db-leaf')).outlineStyle === 'none')
      assert(focused, 'Leave the keyboard focus ring unobstructed by the thumbnail hover outline')
    }
    await capture(page, 'desktop-design-history')
    await checkLongNote(page, board, table.locator('.db-drawn').nth(count / 2), count / 2)
    // This time the design goes away while the reader is in the draft.
    await oldest.locator(':scope > a').click()
    await board.locator('figure[data-draft="1"] img.db-page[src]').first().waitFor()
  } finally {
    designs.pop()
  }
  await page.goBack()
  const history = board.locator('.db-table')
  await history.getByRole('alert').waitFor()
  assert.equal(await history.locator('.db-drawn, .db-leaf, .db-remark').count(), 0)
  console.info('DESIGN_REMOVED Back discarded the missing design and its remarks')
}

/** The tip of a pin, from the corner of its box. */
const TIP = { x: 10, y: 40 }
/** Where the tip of a pin is on the drawing, from what the person sees. */
const tipOf = (pin, shot) => pin.evaluate((button, { shot, tip }) => {
  const handle = button.getBoundingClientRect()
  const sheet = button.parentElement.getBoundingClientRect()
  return {
    x: (handle.left + tip.x - sheet.left) * shot.width / sheet.width,
    y: (handle.top + tip.y - sheet.top) * shot.height / sheet.height,
  }
}, { shot, tip: TIP })

// Hold the pointer still as the enlarged picture scrolls underneath.
async function dragToEdge({ page, pin, shot, properties }) {
  await pin.hover()
  const start = await pin.evaluate((button, { height, tip }) => {
    const handle = button.getBoundingClientRect()
    const sheet = button.parentElement.getBoundingClientRect()
    const stage = button.closest('.db-stage')
    return {
      x: handle.left + handle.width / 2, bottom: stage.getBoundingClientRect().top + stage.clientHeight - 8,
      tip, size: sheet.height / height, top: stage.scrollTop, height, started: performance.now(),
    }
  }, { height: shot.height, tip: TIP.y })
  assert(Math.abs(start.size - 2) < 0.01)
  let shown
  await page.mouse.down()
  try {
    await page.mouse.move(start.x, start.bottom)
    const end = await page.waitForFunction(({ top, tip, size, height, started }) => {
      const button = document.querySelector('.db-stage button[data-in-hand]')
      const sheet = button.parentElement.getBoundingClientRect()
      const scrolled = button.closest('.db-stage').scrollTop - top
      const y = Math.round((button.getBoundingClientRect().top + tip - sheet.top) / size)
      return scrolled > 0 && y === height - 1 && { y, scrolled, elapsed: performance.now() - started }
    }, start, { timeout: 10_000 })
    shown = await end.jsonValue()
    await end.dispose()
  } catch (error) {
    console.error('DESIGN_EDGE', start, await pin.evaluateAll(([button]) => button && ({
      top: button.closest('.db-stage').scrollTop,
      sheet: button.parentElement.getBoundingClientRect().toJSON(),
      handle: button.getBoundingClientRect().toJSON(),
    })))
    await page.mouse.up()
    throw error
  }
  await page.mouse.up()
  // Under the heading there is only the page itself.
  await properties.getByRole('button', { name: '본문', pressed: true }).waitFor()
  const drop = Math.round((await tipOf(pin, shot)).y)
  assert.equal(drop, shown.y)
  console.info('DESIGN_EDGE', JSON.stringify({ ...shown, drop }))
}

/** Holds the heading of the enlarged picture at the bottom edge of the stage. The page scrolls on under it, until the
 *  heading is at the end of the page and both are in sight. */
async function carryToEdge({ page, picture, heading, shot, hold }) {
  const afterDrop = await picture.evaluate(async image => {
    const stage = image.closest('.db-stage')
    stage.scrollTop = 0
    await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
    return stage.scrollTop
  })
  assert.equal(afterDrop, 0, 'Revealing the dropped pin must not undo a new scroll')
  const size = (await picture.boundingBox()).width / shot.width
  const from = { x: (heading.x + heading.w / 2) * size, y: (heading.y + heading.h / 2) * size }
  await picture.hover({ position: from })
  const sheet = await picture.boundingBox()
  const { edge, top } = await picture.evaluate(image => {
    const stage = image.closest('.db-stage')
    return { edge: stage.getBoundingClientRect().top + stage.clientHeight - 8, top: stage.scrollTop }
  })
  const x = sheet.x + from.x, y = sheet.y + from.y
  const room = Math.floor(shot.height - heading.y - heading.h) * size
  assert(edge - y < room, `The end of the page has to be out of reach before the stage scrolls: ${edge - y} of ${room}`)
  await page.mouse.move(x, y)
  await page.mouse.down()
  try {
    await page.mouse.move(x, edge, { steps: 12 })
    await waitForPiece(page, { x: 0, y: room })
    const seen = await page.waitForFunction(top => {
      const piece = document.querySelector('.db-move-box'), stage = piece.closest('.db-stage')
      const { bottom } = piece.parentElement.getBoundingClientRect()
      const past = stage.getBoundingClientRect().top + stage.clientHeight - bottom
      return past >= 0 && { scrolled: stage.scrollTop - top, past, below: bottom - piece.getBoundingClientRect().bottom }
    }, top, { timeout: 5000 })
    const end = await seen.jsonValue()
    await seen.dispose()
    console.info('DESIGN_CARRY_EDGE', JSON.stringify(end))
    // One step of the scrolling goes at most 36 pixels.
    assert(end.scrolled > 0 && end.past <= 36 && Math.abs(end.below) <= size, 'The heading should end with the page, in sight')
    await hold()
  } finally {
    await page.mouse.up()
  }
  await waitForPiece(page, { x: 0, y: room })
}

// At 400% the page can scroll with the editor closed. Dropping the title
// while still scrolling makes the editor take the space under the pointer.
async function dropWhileScrolling(page, picture, heading, shot) {
  await page.evaluate(()=>{
    window.keyReport=[]
    document.addEventListener('keydown', e=>{
      const entry={key:e.key,code:e.code,target:e.target.className}
      window.keyReport.push(entry)
      queueMicrotask(()=>{entry.prevented=e.defaultPrevented})
    }, true)
  })
  await page.getByRole('region', { name: '시안', exact: true }).press('=')
  console.info('STAGE_KEY '+JSON.stringify(await picture.evaluate(img=>({keys:window.keyReport,width:img.clientWidth,active:document.activeElement?.className,zoom:document.querySelector('.db-zoom-now')?.textContent}))))
  await page.waitForFunction(width => document.querySelector('figure[data-draft="1"] img.db-page').clientWidth === width,
    shot.width * 4, { timeout: 5000 })
  const start = await picture.evaluate((image, heading) => {
    const stage = image.closest('.db-stage'), area = stage.getBoundingClientRect()
    const middle = (heading.x + heading.w / 2) * 4
    stage.scrollTop = 0
    stage.scrollLeft += image.getBoundingClientRect().left + middle - area.left - stage.clientWidth / 2
    const sheet = image.getBoundingClientRect()
    return { x: sheet.left + middle, y: sheet.top + (heading.y + heading.h / 2) * 4,
      edge: area.top + stage.clientHeight - 8 }
  }, heading)
  await page.mouse.move(start.x, start.y)
  await page.mouse.down()
  try {
    await page.mouse.move(start.x, start.edge)
    await page.waitForFunction(() => {
      const stage = document.querySelector('.db-stage')
      return stage.scrollTop > 0 && stage.scrollTop + stage.clientHeight < stage.scrollHeight
    }, null, { timeout: 5000 })
  } finally {
    await page.mouse.up()
  }
  const revealed = await page.waitForFunction(() => {
    const grip = document.querySelector('.db-move-grip')
    if (!grip || grip.closest('button') !== document.activeElement) return false
    const stage = grip.closest('.db-stage'), area = stage.getBoundingClientRect()
    const box = grip.getBoundingClientRect()
    return box.top >= area.top && box.bottom <= area.top + stage.clientHeight
      && box.left >= area.left && box.right <= area.left + stage.clientWidth
      && { top: box.top, bottom: box.bottom, edge: area.top + stage.clientHeight, scrolled: stage.scrollTop }
  }, null, { timeout: 5000 })
  console.info('DESIGN_DROP', JSON.stringify(await revealed.jsonValue()))
  await revealed.dispose()
}

export async function checkDesignBoard({ page, origin, size, capture, trial }) {
  let comparison=false,reads=0,failed=[],ready=0,responses=0,events=[],begin
  const installation = 'studio', design = 'neighbourhood', owner = 'dawn'
  const cards = [await card(page, '#152942', '오후 2시'), await card(page, '#155445', '토요일 경기')]
  const reference = await card(page, '#713d24', '토요일 오후 2시')
  const files = new Map(cards.map(({ shot, bytes }) => [shot.picture, { type: 'image/png', bytes }]))
  const pinTarget = (shot, x, y) => {
    const { facts } = cards.find(card => card.shot.picture === shot.picture)
    const hit = placeAt(facts, x, y)
    return { mark: hit.mark, on: hit.say }
  }
  const kept = {
    design, owner, brief: '동네 리그 일정', rounds: [], frames: [cards[0].shot.frame],
    drafts: cards.map(({ shot }, index) => aDraft(index + 1, [shot], { who: owner, note: index === 0 ? NOTE : '' })).reverse(),
  }
  const designs = [kept]
  const studio = designStudio({ installation, files, pinTarget, designs })
  const messages = [], readings = []
  const chats = keeperChats()
  // A word on a picture is a message of its own, and has the number of the word. The other messages are requests.
  const isWord = id => id.startsWith('design-word.')
  const words = () => [...chats.kept].filter(([id]) => isWord(id)).map(([, message]) => message)
  const goalId = 'weekend-league'
  // A draft already names its author. Only the roster can say whether a
  // message may be addressed to them. Exercise both response orders.
  const roster = Promise.withResolvers()
  if (size !== 'phone') roster.resolve()
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    const op = graphqlOperation(request.url(), { body: request.postData() })
    if (op === 'KeeperRosterRelayQuery') return roster.promise.then(() => route.fallback())
    if (op === 'LaneAddonsRelayQuery') return route.fulfill({ json: studio.addons() })
    if (op === 'PulseGoalsQuery') return route.fulfill({ json: { data: { goals: {
      __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [{
        id: btoa('Goal:' + goalId), goalId, title: '동네 리그 일정 공유', phase: { kind: 'EXECUTING', resumePhase: null },
        linkedKeeperNames: ['mist', owner], linkedTaskSummary: { total: 2, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0, updatedAt: '2026-12-27T09:00:00Z',
      }],
    } } } })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
    const { action } = request.postDataJSON().arguments
    if(comparison&&action.kind==='design'){
      reads++
      events.push(['design',Date.now()-begin])
      if(reads===1&&trial.delay)await new Promise(done=>setTimeout(done,trial.delay))
    }
    // Only the two neighbourhood drafts have measured headings. Other
    // histories reuse draft numbers and pictures in a different order.
    // The fixture worker checks their draft, frame and picture together.
    if (action.kind === 'elements' && action.design === design) {
      readings.push(action.picture)
      const card = cards[action.draft - 1]
      assert.equal(action.picture, card.shot.picture)
      assert.equal(action.frame, card.shot.frame)
      return route.fulfill({ json: { status: 'confirmed', result: measuredIn(card.facts) } })
    }
    const result = await studio.fetch(request.url(), { body: request.postData() })
    await route.fulfill({ status: result.status, json: await result.json() })
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/keepers/'), async route => {
    const request = route.request()
    const answer = chats.fetch(request.url(), { body: request.postData() })
    if (answer === undefined) return route.fallback()
    if (new URL(request.url()).pathname === '/api/v1/keepers/chat/stream') {
      const body = request.postDataJSON()
      if (!isWord(body.request_id)) messages.push(body)
    }
    await route.fulfill({
      status: answer.status, contentType: answer.headers.get('content-type'), body: Buffer.from(await answer.arrayBuffer()),
    })
  })
  if(trial?.testClose){
    roster.resolve()
    const url=origin+'/dashboard/#'+designDraftLink(installation,design,1)
    const shot=cards[0].shot
    const remark={id:90,who:'mist',draft:1,frame:shot.frame,picture:shot.picture,x:40,y:180,say:'장소가 시각보다 먼저 보여야 합니다',at:kept.drafts[0].at}
    kept.pins=[remark]
    await page.goto(origin+'/dashboard/#'+designStoryLink(installation,design))
    const board=page.locator('.db-room')
    await board.getByRole('link',{name:remark.who+'의 메모 보기: '+remark.say}).waitFor({timeout:10000})
    let success=false,atLink,withNote
    const start=()=>{
      comparison=true
      begin=Date.now()
      const isReading=r=>new URL(r.url()).pathname==='/api/v1/lane-addons/operator'&&r.postDataJSON()?.arguments?.action?.kind==='design'
      page.on('domcontentloaded',()=>{ready++;events.push(['new-document',Date.now()-begin])})
      page.on('pageerror',error=>events.push(['pageerror',Date.now()-begin,error.message.slice(0,160)]))
      page.on('requestfailed',r=>{if(isReading(r)){failed.push(r.failure()?.errorText);events.push(['failed',Date.now()-begin])}})
      page.on('requestfinished',r=>{if(isReading(r)){responses++;events.push(['finished',Date.now()-begin])}})
    }
    try{
      await checkPublishedFiles({page,size,capture:async()=>{},studio,files,kept,start})
      atLink=Date.now()-begin
      events.push(['link-open',atLink])
      assert.equal(page.url(),url)
      if(trial.duplicate)await page.goto(url)
      const primary=board.locator('figure[data-draft="1"]')
      await primary.locator('img.db-page[src]').evaluate(image=>image.decode())
      await primary.getByRole('button',{name:remark.who+'의 말: '+remark.say}).click({timeout:5000})
      await board.getByRole('group',{name:'남긴 말'}).getByText('mist ·').waitFor({timeout:5000})
      withNote=Date.now()-begin
      await board.getByRole('region',{name:'요소 속성'}).waitFor({timeout:5000})
      const said=board.getByRole('group',{name:'남긴 말'})
      const pin=primary.getByRole('button',{name:remark.who+'의 말: '+remark.say})
      const code=said.getByRole('button',{name:'코드 연결'})
      const dialog=page.getByRole('dialog',{name:'코드 연결'})
      const next=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))))
      async function held(name,panel,target,button) {
        const close=panel.getByRole('button',{name:button,exact:true})
        await close.waitFor({timeout:4000})
        await close.focus()
        await page.evaluate(()=>{
          window.trackedKeys?.abort()
          window.trackedKeys=new AbortController()
          window.typed=[]
          window.addEventListener('keydown',e=>{
            if(e.key==='Enter')window.typed.push([e.repeat,e.target.className,e.target.textContent.slice(0,12)])
          },{capture:true,signal:window.trackedKeys.signal})
        })
        const requests=()=>studio.calls.filter(x=>x.kind==='element_sources').length
        const n=requests()
        let reopened,typed
        await page.keyboard.down('Enter')
        try{
          await panel.waitFor({state:'detached',timeout:3000})
          await target.and(page.locator(':focus')).waitFor({timeout:3000})
          await page.keyboard.down('Enter')
          await next()
          reopened=await panel.count()
          typed=(await page.evaluate(()=>window.typed)).slice(-2)
        }finally{await page.keyboard.up('Enter')}
        const extra=requests()-n
        if(reopened){await close.click({timeout:3000});await panel.waitFor({state:'detached',timeout:3000})}
        await target.press('Enter')
        await panel.waitFor({timeout:4000})
        assert.equal(reopened,0);assert.equal(extra,0)
        console.info('RESTORED_ENTER '+JSON.stringify({size,name,typed,reopened,extra,afterFreshPress:await panel.count(),writes:studio.calls.filter(a=>['pin','set_element_sources'].includes(a.kind)).length}))
      }
      await held('remark',said,pin,'그만두기')
      await code.press('Enter')
      await dialog.getByLabel('화면 코드',{exact:true}).waitFor({timeout:4000})
      await held('source',dialog,code,'닫기')
      await dialog.getByLabel('화면 코드',{exact:true}).waitFor({timeout:4000})
      await capture(page,size+'-design-opened-by-enter')
      success=true
      if(!trial.duplicate){assert.equal(ready,0);assert.equal(reads,1);assert.equal(responses,1);assert.equal(failed.length,0)}
    }finally{
      console.info('DESIGN_LINK_FLOW '+JSON.stringify({...trial,atLink,withNote,ready,reads,responses,failed,events,success}))
    }
    return
  }
  await page.goto(origin + '/dashboard/#' + designDraftLink(installation, design, 1))
  const board = page.locator('.db-room')
  const press = name => board.getByRole('button', { name, exact: true }).click()
  const decoded = locator => locator.locator('img.db-page[src]').evaluate(image => image.decode())
  const primary = board.locator('figure[data-draft="1"]')
  await decoded(primary)
  if(trial?.variant)return exercise({page,trial,primary,card:cards[0],press,board,readings,studio,waitForPiece,capture})
  await press('구현 링크 추가')
  const built = 'https://league.example.org/games'
  await board.getByLabel('구현 화면 주소').fill(built)
  await press('링크 저장')
  const implementation = board.getByRole('link', { name: '구현 화면 · league.example.org', exact: true })
  await implementation.waitFor()
  await page.reload()
  await decoded(primary)
  assert.equal(await implementation.getAttribute('href'), built)
  await capture(page, size + '-design-implementation')
  await board.getByLabel('비교할 버전').selectOption('2')
  await decoded(board.locator('figure[data-draft="2"]'))
  await capture(page, size + '-design-versions')
  const pictureFits = pane => {
    const picture = pane.querySelector('img.db-page').getBoundingClientRect()
    const stage = pane.closest('.db-stage').getBoundingClientRect()
    return picture.height > 0 && picture.top >= stage.top && picture.bottom <= stage.bottom + 1
  }
  assert(await primary.evaluate(pictureFits), 'A long note must leave all of the picture in the window')
  await press('더 보기')
  await board.getByText(NOTE).waitFor()
  await capture(page, size + '-design-note')
  await press('접기')
  await press('화면 가져오기')
  const url = 'https://example.org/schedule'
  await board.getByLabel('원본 링크').fill(url)
  await board.locator('input[type=file]').setInputFiles({ name: 'first.png', mimeType: 'image/png', buffer: cards[1].bytes })
  await press('가져오기')
  const source = board.getByRole('figure', { name: '참고 화면' })
  await decoded(source)
  const first = await source.locator('img.db-page').getAttribute('src')
  await press('참고 화면 변경')
  const transfer = size === 'phone' ? 'paste' : 'drop'
  const editor = board.getByRole('group', { name: '참고 화면 가져오기' })
  const filename = 'example.png'
  const received = await editor.evaluate((area, { transfer, filename, bytes }) => {
    const init = { bubbles: true, cancelable: true }
    const event = transfer === 'paste'
      ? new ClipboardEvent('paste', { ...init, clipboardData: new DataTransfer() })
      : new DragEvent('drop', { ...init, dataTransfer: new DataTransfer() })
    // Firefox creates its own clipboard for a constructed paste event.
    // Fill the store the listener will read, even when it differs from the initializer.
    const data = transfer === 'paste' ? event.clipboardData : event.dataTransfer
    const file = new File([Uint8Array.from(atob(bytes), c => c.charCodeAt(0))], filename, { type: 'image/png' })
    data.items.add(file)
    area.dispatchEvent(event)
    return event.defaultPrevented
  }, { transfer, filename, bytes: reference.bytes.toString('base64') })
  assert(received, transfer + ' should be handled by the reference editor')
  await editor.getByText(filename, { exact: true }).waitFor()
  await press('가져오기')
  await editor.waitFor({ state: 'detached' })
  const replacement = source.getByRole('img', { name: filename, exact: true })
  await replacement.evaluate(image => image.decode())
  assert.notEqual(await replacement.getAttribute('src'), first, transfer + ' must replace the preview')
  assert.equal(await board.getByRole('link', { name: /원본 열기/ }).getAttribute('href'), url)
  if (size === 'phone') await press('참고 화면 보기')
  await capture(page, size + '-design-reference')
  assert.equal(await implementation.getAttribute('href'), built)
  assert(await source.evaluate(pictureFits), 'Keep the reference in view with both links and a long note')
  if (size === 'phone') await press('시안 1 보기')
  const { heading, shot } = cards[0]
  const picture = primary.locator('img.db-page')
  const properties = board.getByRole('region', { name: '요소 속성' })
  const coordinates = async (dx = 0, dy = 0) => {
    const position = properties.locator('.db-geometry')
    const result = await position.evaluate(panel => {
      const visible = [...panel.querySelectorAll('data')].map(value => {
        const rect = value.getBoundingClientRect()
        const area = value.closest('.db-hand').getBoundingClientRect()
        if (!rect.width || rect.left < area.left || rect.right > area.right
          || rect.top < area.top || rect.bottom > area.bottom) throw Error('An element coordinate was clipped')
        return Number(value.innerText)
      })
      return visible
    })
    assert.deepEqual(result, [heading.x + dx, heading.y + dy],
      'Show the original element position plus the move, independent of the pin and zoom')
  }
  // Choosing from the list and clicking the picture must inspect the same
  // box, even with an unrelated imported reference in the other pane.
  await openForInput(board, '.db-pick-sheet select', () => press('요소 속성'))
  const picker = board.getByRole('region', { name: '요소 선택' })
  const chooseElement = picker.getByRole('combobox', { name: '시안 1 요소 선택' })
  await chooseElement.locator('option[value="' + heading.mark + '"]').waitFor({ state: 'attached' })
  assert.equal(await picker.getByRole('combobox').count(), 1)
  await capture(page, size + '-design-picker')
  if (size === 'desktop' && process.platform === 'linux' && page.context().browser().browserType().name() === 'chromium') {
    // Each arrow changes a closed native select on Linux.
    await chooseElement.focus()
    await page.keyboard.press('ArrowDown')
    assert.deepEqual(await chooseElement.evaluate(el => [document.activeElement === el, el.value]), [true, heading.within])
    assert.equal(await properties.count(), 0)
    await page.keyboard.press('ArrowDown')
    assert.deepEqual(await chooseElement.evaluate(el => [document.activeElement === el, el.value]), [true, heading.mark])
    await capture(page, 'desktop-design-key-choice')
    await page.keyboard.down('Enter')
    try {
      await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
      const pin = board.locator('.db-pin[data-in-hand="true"]')
      assert(await pin.evaluate(el => el === document.activeElement))
      // The held Enter that chose the heading must not start a note.
      await page.keyboard.down('Enter')
      assert(await pin.evaluate(el => el === document.activeElement))
    } finally {
      await page.keyboard.up('Enter')
    }
    await coordinates()
    assert.equal(studio.calls.filter(action => action.kind === 'pin').length, 0)
    await press('그만두기')
    await picker.waitFor()
  }
  await chooseElement.selectOption(heading.mark)
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  await coordinates()
  assert.equal(studio.calls.filter(action => action.kind === 'pin').length, 0)
  await press('그만두기')
  await picker.waitFor()
  await press('요소 속성')
  await picker.waitFor({ state: 'detached' })
  const scale = (await picture.boundingBox()).width / shot.width
  const point = { x: (heading.x + heading.w / 2) * scale, y: (heading.y + heading.h / 2) * scale }
  if(typeof trial==='string'){
    await picture.click({position:point})
    await properties.getByRole('button',{name:heading.reads,pressed:true}).waitFor()
    const pos=await board.evaluate((el,trial)=>{
      const sel=trial==='code'||trial==='later'?'.db-source-button':trial==='send'?'.db-ready-word':'.db-arrange-toggle'
      const rect=el.querySelector(sel).getBoundingClientRect()
      return {x:Math.floor(rect.left+rect.width/2),y:Math.floor(rect.top+6)}
    },trial)
    await press('그만두기')
    await properties.waitFor({state:'detached'})
    const initial=trial==='different'?{x:80,y:pos.y}:pos
    const spot=await picture.evaluate((image,{initial,point})=>{
      const d=image.getBoundingClientRect()
      window.pairLog=[]
      for(const kind of ['pointerdown','click']){
        window.addEventListener(kind,e=>window.pairLog.push({kind,x:e.clientX,y:e.clientY,ms:e.timeStamp,n:e.detail,who:e.target.closest('button')?.className||e.target.className,label:e.target.textContent?.slice(0,9)}),true)
      }
      return {left:d.left,top:d.top,right:d.right,bottom:d.bottom,title:d.top+point.y,isPicture:document.elementFromPoint(initial.x,initial.y)===image}
    },{initial,point})
    assert(spot.isPicture,'The first tap must land on the picture '+JSON.stringify({initial,spot}))
    const codeReads=()=>studio.calls.filter(a=>a.kind==='element_sources').length
    const start=codeReads()
    await page.touchscreen.tap(initial.x,initial.y)
    const next=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>done())))
    await next()
    if(trial==='later')await page.evaluate(()=>new Promise(done=>setTimeout(done,360)))
    const under=await page.evaluate(({x,y})=>document.elementFromPoint(x,y)?.closest('button')?.className||document.elementFromPoint(x,y)?.className,pos)
    await page.touchscreen.tap(pos.x,pos.y)
    await next()
    await next()
    const log=await page.evaluate(()=>window.pairLog)
    const taps=log.filter(x=>x.kind==='click')
    const outcome={trial,initial,pos,spot,under,log,gap:taps.length===2?taps[1].ms-taps[0].ms:null,code:await page.getByRole('dialog',{name:'코드 연결'}).count(),requests:codeReads()-start,move:await board.getByRole('group',{name:'배치와 부품 제안'}).count(),sent:studio.calls.filter(a=>a.kind==='pin').length}
    console.info('TWO_TAPS '+JSON.stringify(outcome))
    await capture(page,'phone-tap-'+trial)
    assert.equal(outcome.sent,0)
    assert.equal(outcome.move,Number(trial==='different'))
    assert.equal(outcome.code,Number(trial==='later'))
    assert.equal(outcome.requests,Number(trial==='later'))
    return
  }
  const tapped=await picture.evaluate((image,point)=>{
    const d=image.getBoundingClientRect(),s=image.closest('.db-stage').getBoundingClientRect()
    return {x:d.x+point.x,y:d.y+point.y,left:Math.max(d.left,s.left),top:Math.max(d.top,s.top),right:Math.min(d.right,s.right),bottom:Math.min(d.bottom,s.bottom)}
  },point)
  await openForInput(board, '.db-arrange-toggle', () => picture.click({ position: point }))
  console.info('DESIGN_TAP_ZONE '+JSON.stringify(await board.evaluate((root,{tapped,size})=>{
    const zones=['.db-pin-editor .db-sign','.db-arrange-toggle','.db-ready-word','.db-say > .db-key'].map(key=>{
      const e=root.querySelector(key),d=e.getBoundingClientRect()
      const layer=e.closest('.db-hand').getBoundingClientRect()
      const dx=Math.max(0,Math.min(d.right,layer.right,tapped.right)-Math.max(d.left,layer.left,tapped.left))
      const dy=Math.max(0,Math.min(d.bottom,layer.bottom,tapped.bottom)-Math.max(d.top,layer.top,tapped.top))
      return [key,Math.round(d.x),Math.round(d.y),Math.round(d.width),Math.round(d.height),Math.round(dx*dy)]
    })
    return {size,tapped,zones,target:document.elementFromPoint(tapped.x,tapped.y)?.className}
  },{tapped,size})))
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  await coordinates()
  assert((await properties.innerText()).includes(heading.size + 'px'))
  assert.equal(await properties.locator('.db-contrast dd').innerText(), '14.71∶1')
  assert(await properties.locator('dd').evaluateAll(fields =>
    fields.length > 0 && fields.every(value => parseFloat(getComputedStyle(value).fontSize) >= 18)))
  assert.equal(await board.locator('button.db-pin[data-way=kept]').count(), 0)
  assert.equal(await board.locator('.db-selection-box').count(), 1)
  const outline = primary.locator('.db-selection-box')
  const selected = await outline.boundingBox()
  const drawn = await picture.boundingBox()
  for (const [actual, measured] of [[selected.x - drawn.x, heading.x], [selected.y - drawn.y, heading.y],
    [selected.width, heading.w], [selected.height, heading.h]]) assert(Math.abs(actual - measured * scale) < 1)
  assert(await properties.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  if (size === 'phone') {
    assert(await implementation.evaluate(link => {
      const rect = link.getBoundingClientRect()
      const stage = link.closest('.db-stage').getBoundingClientRect()
      return rect.height > 0 && rect.top >= stage.top && rect.bottom <= stage.bottom
    }), 'The implementation link should stay in view while reading the properties')
    assert.equal(await board.locator('.db-versions :disabled:visible').count(), 0)
    assert(await primary.locator('.db-selection-box').evaluate(box => {
      const selected = box.getBoundingClientRect()
      const stage = box.closest('.db-stage').getBoundingClientRect()
      return selected.top >= stage.top && selected.bottom <= stage.bottom
    }), 'The measured element should stay in view above its properties')
  }
  await capture(page, size + '-design-inspect')
  assert(!studio.calls.some(action => action.kind === 'element_sources'))
  await press('코드 연결')
  const dialog = page.getByRole('dialog', { name: '코드 연결' })
  const viewCode = 'https://code.example.org/team/ui/card.tsx#L26'
  const behaviorCode = 'https://code.example.org/team/copy.ts#L84'
  await dialog.getByLabel('화면 코드', { exact: true }).fill(viewCode)
  await dialog.getByLabel('동작 코드', { exact: true }).fill(behaviorCode)
  await dialog.getByRole('button', { name: '연결 저장' }).click()
  const savedSource = dialog.getByRole('link', { name: /화면 코드 열기/ })
  await savedSource.waitFor()
  assert.equal(await savedSource.getAttribute('href'), viewCode)
  assert.equal(await dialog.getByRole('link', { name: /동작 코드 열기/ }).getAttribute('href'), behaviorCode)
  assert.equal(studio.calls.find(action => action.kind === 'set_element_sources').mark, heading.mark)
  assert(await dialog.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1 && panel.scrollHeight <= panel.clientHeight + 1))
  await capture(page, size + '-design-sources')
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await properties.getByRole('button', { name: '코드 연결' }).waitFor()
  const selectParent = size === 'desktop' && await observeGesture(properties)
  try {
    await press('본문')
  } finally {
    if (selectParent) console.info('DESIGN_PARENT', JSON.stringify(await selectParent()))
  }
  await press('코드 연결')
  assert.equal(await dialog.getByLabel('화면 코드', { exact: true }).inputValue(), '')
  await dialog.getByRole('button', { name: '닫기' }).click()
  assert.equal(await properties.locator('.db-contrast').count(), 0)
  assert((await outline.boundingBox()).height > selected.height)
  await press(heading.reads)
  assert.equal(messages.length, 0)
  if (size === 'desktop') {
    const ready = board.getByRole('button', { name: '더 크게', exact: true })
    await primary.locator('button.db-pin[data-in-hand="true"]').focus()
    await page.keyboard.down('Enter')
    try {
      assert(await ready.evaluate(button => button === document.activeElement))
      await page.keyboard.down('Enter')
      assert.equal(await ready.and(page.locator(':focus')).count(), 1, 'Holding Enter on a pin must not submit a note')
    } finally {
      await page.keyboard.up('Enter')
    }
    assert.equal(studio.calls.filter(action => action.kind === 'pin').length, 0)
    await page.keyboard.press('Enter')
  } else {
    await press('더 크게')
  }
  const savedPin = primary.locator('button.db-pin[data-way=kept]')
  await savedPin.click()
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  // The Keeper that drew the picture has the word already, with the address of the heading.
  const said = board.getByRole('group', { name: '남긴 말' })
  const arrived = said.getByText(`${owner}에게 보냈습니다.`, { exact: true })
  await arrived.waitFor()
  await capture(page, size + '-design-word')
  assert.equal(await said.getByRole('link', { name: '대화 보기' }).getAttribute('href'), '#' + keeperPath(owner, 'chat'))
  assert.deepEqual(words().map(({ keeper, state }) => [keeper, state]), [[owner, 'Queued']])
  assert(words()[0].message.includes(`${design}/1#${heading.mark}`) && words()[0].message.includes('더 크게'))
  const sourceButton = said.getByRole('button', { name: '코드 연결' })
  if (size === 'desktop') {
    await closeAndReopen(page, said, '그만두기', savedPin)
    await sourceButton.press('Enter')
    await dialog.getByLabel('동작 코드', { exact: true }).waitFor()
    await closeAndReopen(page, dialog, '닫기', sourceButton)
  } else {
    await sourceButton.click()
  }
  assert.equal(await dialog.getByLabel('동작 코드', { exact: true }).inputValue(), behaviorCode)
  await dialog.getByRole('button', { name: '닫기' }).click()
  assert.deepEqual(studio.calls.filter(action => action.kind === 'pin').map(action => action.picture), [shot.picture])
  const cancelled = page.waitForResponse(response => new URL(response.url()).pathname.endsWith('/cancel'))
  await press('빼기')
  await savedPin.waitFor({ state: 'detached' })
  await cancelled
  assert.deepEqual(words().map(({ state }) => state), ['Cancelled'], 'A word that is taken back must not reach the Keeper')
  if (size === 'desktop') {
    const select = await observeGesture(board)
    try {
      await picture.click({ position: point })
      await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
    } finally {
      console.info('DESIGN_SELECT', JSON.stringify(await select()))
    }
    const pin = primary.locator('button[data-in-hand]')
    await pin.hover()
    const before = await pin.boundingBox(), from = await tipOf(pin, shot)
    const x = before.x + before.width / 2, y = before.y + before.height / 2
    const distance = Math.round(32 * scale)
    const finish = await observeGesture(board)
    try {
      await page.mouse.down()
      await page.mouse.move(x + distance, y, { steps: 24 })
      const preview = await pin.boundingBox()
      assert(Math.abs(preview.x - before.x - distance) < 2)
    } finally {
      await page.mouse.up()
      console.info('DESIGN_GESTURE', JSON.stringify(await finish()))
    }
    await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
    const drop = await tipOf(pin, shot)
    assert(Math.abs(drop.x - from.x - distance / scale) < 2)
    console.info('DESIGN_PIN', JSON.stringify(drop))
    await press('확대 200%')
    await dragToEdge({ page, pin, shot, properties })
    // The properties stay open below. Without them the whole page would be in reach.
    await carryToEdge({ page, picture, heading, shot, hold: () => capture(page, size + '-design-carried-on') })
    await press('그만두기')
    await properties.waitFor({ state: 'detached' })
    await dropWhileScrolling(page, picture, heading, shot)
    await press('그만두기')
    await properties.waitFor({ state: 'detached' })
    await press('확대 맞춤')
    await board.locator('.db-stage').evaluate(stage => stage.scrollTo(0, 0))
  }
  const zoom = (await picture.boundingBox()).width / shot.width
  const shift = { x: Math.round(12 * zoom), y: Math.round(16 * zoom) }
  const proposal = board.getByRole('group', { name: '배치와 부품 제안' })
  if (size === 'desktop') {
    // Chosen with a click, the heading goes along with the next press at the same place. No button opens the proposal,
    // and the pin that the click left there does not stand in the way.
    const drawn = await picture.boundingBox()
    const x = drawn.x + point.x, y = drawn.y + point.y
    await page.mouse.move(x, y)
    await primary.locator('.db-selection-box[data-over]').waitFor()
    await capture(page, size + '-design-over')
    await page.mouse.down()
    await primary.locator('.db-selection-box:not([data-over])').waitFor()
    await page.mouse.up()
    await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
    try {
      await page.mouse.down()
      const half = { x: Math.round(shift.x / 2), y: Math.round(shift.y / 2) }
      await page.mouse.move(x + half.x, y + half.y, { steps: 12 })
      await waitForPiece(page, half)
      await page.mouse.move(x + shift.x, y + shift.y, { steps: 12 })
      await waitForPiece(page, shift)
      assert.equal(await proposal.count(), 0)
      await capture(page, size + '-design-carried')
    } finally {
      await page.mouse.up()
    }
    await proposal.getByRole('status').getByText(heading.reads).waitFor()
    await waitForPiece(page, shift)
    await coordinates(Math.round(shift.x / zoom), Math.round(shift.y / zoom))
    await press('그만두기')
    await properties.waitFor({ state: 'detached' })
  }
  await picture.click({ position: point })
  await press('배치·부품 제안')
  const grip = primary.getByRole('button', { name: '선택한 요소 이동' })
  // Send arrows to the actual focus owner, without focusing the handle in the test.
  await grip.and(page.locator(':focus')).waitFor()
  await page.keyboard.press('ArrowRight')
  await coordinates(1, 0)
  await page.keyboard.press('ArrowLeft')
  await coordinates()
  const proposed = board.getByRole('button', { name: '제안 남기기' })
  assert(await proposed.isDisabled())
  await dragProposal(page, size, grip, shift)
  await waitForPiece(page, shift)
  await coordinates(Math.round(shift.x / zoom), Math.round(shift.y / zoom))
  assert.equal(readings.filter(picture => picture === shot.picture).length, 1,
    'One answer of the studio serves every press, pin and move on a picture')
  await board.getByRole('combobox', { name: '그룹과 겹치는 순서' }).selectOption('front')
  await board.getByRole('checkbox', { name: '부품으로 만들기' }).check()
  await board.getByLabel('직접 쓰기').fill('더 크게')
  const suggestion = await proposal.getByRole('status').innerText()
  assert(suggestion.includes(heading.reads) && suggestion.includes('한 단계 앞으로') && suggestion.includes('부품'))
  assert.equal(studio.calls.filter(action => action.kind === 'pin').length, 1)
  assert.equal(messages.length, 0)
  await capture(page, size + '-design-arrange')
  await proposed.click()
  await savedPin.waitFor()
  const [original, moved] = studio.calls.filter(action => action.kind === 'pin')
  for (const key of ['draft', 'frame', 'picture', 'x', 'y']) assert.equal(moved[key], original[key])
  assert.equal(moved.say, suggestion + '\n더 크게')
  await savedPin.click()
  await properties.getByRole('button', { name: heading.reads, pressed: true }).waitFor()
  await arrived.waitFor()
  assert.equal(words().length, 2)
  assert(words()[1].message.includes(suggestion))
  assert.equal(messages.length, 0)
  await press('그만두기')
  await properties.waitFor({ state: 'hidden' })
  assert(await board.getByRole('button', { name: '더 보기', exact: true }).isVisible())
  if (size === 'phone') await press('참고 화면 보기')
  const recipient = board.getByRole('combobox', { name: '받는 Keeper' })
  const author = `option[value="${owner}"]`
  const chooseAuthor = async () => {
    // A native option need not be visible while its select is closed.
    await recipient.locator(author + ':enabled').waitFor({ state: 'attached' })
    await recipient.selectOption(owner)
    assert.equal(await recipient.inputValue(), owner)
  }
  try {
    await press('수정 요청')
    await board.getByLabel('수정할 내용').fill('중계를 대진 옆에 놓아 주세요.')
    assert.equal(await recipient.inputValue(), '')
    assert(await board.getByRole('button', { name: '수정 요청 보내기' }).isDisabled())
    assert.equal(await board.getByRole('link', { name: '대화 보기' }).count(), 0)
    if (size === 'phone') {
      // isDisabled follows the enclosing label to its select. The select is
      // enabled while the author option inside it is still unavailable.
      await board.getByText('받을 Keeper를 확인하고 있습니다.', { exact: true }).waitFor()
      assert(await recipient.locator(author).evaluate(option => option.disabled),
        'Wait for the roster before offering the author')
      await capture(page, size + '-design-recipient-pending')
    }
  } finally {
    roster.resolve()
  }
  await chooseAuthor()
  await board.getByRole('button', { name: '수정 요청 보내기', disabled: false }).waitFor()
  assert.equal(messages.length, 0)
  const margins = await primary.evaluate(pane => {
    const picture = pane.querySelector('img.db-page').getBoundingClientRect()
    const clip = pane.querySelector('.db-clip').getBoundingClientRect()
    const stage = pane.closest('.db-stage').getBoundingClientRect()
    return {
      above: picture.top - stage.top, below: stage.bottom - picture.bottom,
      left: picture.left - stage.left, right: stage.right - picture.right,
      clip: clip.top - picture.bottom,
    }
  })
  console.info(size, 'design revision margins', JSON.stringify(margins))
  assert(margins.above >= 0 && margins.below >= -1 && margins.left >= -1 && margins.right >= -1 && margins.clip >= 0,
    'The example game time, location and broadcast must be visible while writing the request')
  await capture(page, size + '-design-request')
  const overflow = await board.locator('.db-versions, .db-hand, .db-bar').evaluateAll(nodes =>
    nodes.filter(node => node.scrollWidth > node.clientWidth + 1).map(node => node.className))
  assert.deepEqual(overflow, [])
  await press('요청 접기')
  await board.getByRole('button', { name: '자세히', exact: true }).waitFor()
  await board.getByRole('button', { name: '섞기', exact: true }).waitFor()
  await press('수정 요청')
  assert.equal(await board.getByLabel('수정할 내용').inputValue(), '중계를 대진 옆에 놓아 주세요.')
  await press('수정 요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 1)
  assert.equal(messages[0].name, owner)
  assert(messages[0].message.includes(design + '/1') && messages[0].message.includes('더 크게'))
  assert(messages[0].message.includes(suggestion) && messages[0].message.includes(heading.mark))
  console.info(size, 'placement proposal at original pin and explicit revision passed')
  assert(!messages[0].message.includes(url) && !messages[0].message.includes(built) && !messages[0].attachments)
  assert(!messages[0].message.includes(viewCode) && !messages[0].message.includes(behaviorCode))
  console.info(size, 'private element links on the heading and its saved pin stayed out of the revision')
  assert.equal(studio.answers.length, 0)
  console.info(size, 'design comparison, import and revision passed')

  // What another Keeper said of the draft has its name, in the history and on the picture.
  const remark = {
    id: 90, who: 'mist', draft: 1, frame: shot.frame, picture: shot.picture, x: 40, y: Math.round(heading.y + heading.h + 60),
    say: '장소가 시각보다 먼저 보여야 합니다', at: kept.drafts[0].at,
  }
  kept.pins = [...kept.pins, remark]
  await page.goto(origin + '/dashboard/#' + designStoryLink(installation, design))
  await board.locator('.db-leaf img').first().evaluate(image => image.decode())
  await board.getByRole('link', { name: `${remark.who}의 메모 보기: ${remark.say}` }).waitFor()
  await capture(page, size + '-design-story')
  await checkPublishedFiles({ page, size, capture, studio, files, kept })
  // The comparison link already opened this draft. Navigating to the same
  // URL can reload the document while it is refreshing the saved pins.
  assert.equal(page.url(), origin + '/dashboard/#' + designDraftLink(installation, design, 1))
  await primary.getByRole('button', { name: `${remark.who}의 말: ${remark.say}` }).click()
  await said.getByText(remark.who + ' ·').waitFor()
  await capture(page, size + '-design-keeper-word')
  assert.equal(words().length, 2, 'Nobody is sent the words of a Keeper')
  console.info(size, 'words of a person went to the Keeper, and those of a Keeper stayed on the picture')
  if (size === 'desktop') await scrollHistory({ page, board, installation, designs, cards, capture })
  await page.goto(origin + '/dashboard/#' + designBoardPath(installation))
  await board.locator('.db-leaf img').first().evaluate(image => image.decode())
  assert.equal(await board.getByRole('textbox').count(), 0)
  await capture(page, size + '-design-home')
  await press('새 디자인 요청')
  const brief = '휴대폰에서 오늘 경기의 장소와 중계를 한눈에 보게 해 주세요.'
  await board.getByRole('textbox').fill(brief)
  await board.getByRole('combobox', { name: /관련 Goal/ }).selectOption(goalId)
  await chooseAuthor()
  assert.deepEqual(await recipient.evaluate(picker => Array.from(picker.options, row => row.value).slice(0, 3)), ['', owner, 'mist'])
  const start = board.locator('.db-start')
  assert(await start.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  const opened = await capture(page, size + '-design-start')
  if (size === 'phone') {
    // Opening the form pushes the thumbnail below the viewport. Its shadow
    // used to cut a hole in the header above the form.
    readDesignArea(opened, size + '-design-start', page.viewportSize(), await page.evaluate(() => devicePixelRatio))
  }
  assert.equal(messages.length, 1)
  await press('요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 2)
  assert.equal(messages[1].name, owner)
  assert(messages[1].message.includes(brief) && messages[1].message.includes(goalId))
  assert.notEqual(messages[0].request_id, messages[1].request_id)

  await press('기존 시안 변경')
  await board.getByRole('combobox', { name: '디자인' }).selectOption(design)
  await board.getByRole('combobox', { name: '기준 시안' }).selectOption('2')
  const revision = board.getByLabel('수정할 내용')
  await revision.fill('두 번째 시안에서 날짜만 옮겨 주세요.')
  assert.equal(await recipient.inputValue(), '')
  assert(await board.getByRole('button', { name: '수정 요청 보내기' }).isDisabled())
  assert(await revision.evaluate(field => {
    const rect = field.getBoundingClientRect()
    const style = getComputedStyle(field)
    const extent = parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset)
    for (let node = field.parentElement; node; node = node.parentElement) {
      if (getComputedStyle(node).overflowX === 'visible') continue
      const clip = node.getBoundingClientRect()
      if (rect.left - extent < clip.left || rect.right + extent > clip.right) return false
    }
    return field.matches(':focus-visible') && extent > 0
  }), 'The revision field needs room for its focus ring on both sides')
  assert.equal(await board.getByRole('link', { name: '시안 2 보기' }).getAttribute('href'),
    '#' + designDraftLink(installation, design, 2))
  await capture(page, size + '-design-change')
  await chooseAuthor()
  await board.getByRole('button', { name: '수정 요청 보내기', disabled: false }).waitFor()
  assert.equal(messages.length, 2)
  await press('기본 컴포넌트')
  const parts = '경기 카드와 복사 버튼의 기본, 눌림, 완료 상태를 보여 주세요.'
  const entry = board.getByRole('textbox', { name: /컴포넌트/ })
  assert.equal(await entry.inputValue(), '')
  await entry.fill(parts)
  await chooseAuthor()
  assert.equal(messages.length, 2)
  assert(await start.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
  await capture(page, size + '-design-components')
  await press('요청 보내기')
  await board.getByText(/서버가 접수했습니다/).waitFor()
  assert.equal(messages.length, 3)
  assert.equal(messages[2].name, owner)
  assert(messages[2].message.includes(parts) && !messages[2].message.includes(goalId))
  await press('기존 시안 변경')
  assert.equal(await board.getByLabel('수정할 내용').inputValue(), '두 번째 시안에서 날짜만 옮겨 주세요.')
  assert.equal(await recipient.inputValue(), owner)
  console.info(size, 'explicit revision recipient on the board and on a draft passed')
  await press('새 화면')
  assert.equal(messages.length, 3)
  console.info(size, 'independent briefs for a new screen, a revision and components passed')
  const chat = board.getByRole('link', { name: '대화 보기' })
  assert.equal(await chat.getAttribute('href'), '#' + keeperPath(owner, 'chat'))
  studio.stop('gone')
  await chat.click()
  await page.locator('.kp-chat-feed .kp-msg').first().waitFor()
  await page.reload()
  const composer = page.locator('.kp-chat-main .kp-composer textarea.kp-textarea')
  await composer.fill('다음 경기는 언제인가요?')
  assert.equal(await composer.inputValue(), '다음 경기는 언제인가요?')
  assert.equal(await board.count(), 0)
  console.info(size, 'new design request and ordinary chat without the studio passed')
}
