// A draft from close by: its page lies on its picture, as sharp as the screen is, and does nothing there.
import assert from 'node:assert/strict'
import { readPng } from '../../tools/design/src/eyes/png.ts'
import { designDraftLink } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { showPage } from './theme-inspection.mjs'

// All that goes by the window: a first screen of its height, a bar that sticks to its top and one that is fixed to its
// bottom. What a person can have set otherwise than the browser that draws. And lines whose height is left to the letters,
// which come out higher or lower where a page is laid out in other points.
// Use the bakery fixture's grayscale glyph edges in both the full-page
// picture and the scaled frame. The two layers can be composited differently.
const looks = `
  :root { color-scheme: light dark }
  * { box-sizing: border-box; margin: 0 }
  body { font: 16px/1.5 sans-serif; -webkit-font-smoothing: antialiased; color: #17211d; background: #f6f1e4 }
  nav { position: sticky; top: 0; height: 56px; padding: 16px; color: #ffffff; background: light-dark(#0b5d4b, #37206b) }
  header { height: 100vh; padding: 64px 24px; background: #f2b84b }
  h1 { font-size: 72px; line-height: 1.2 }
  section { height: 700px; padding: 32px 24px; border-top: 40px solid #9c3d1f; font-size: 28px }
  aside { padding: 24px; font: 13px sans-serif }
  footer { position: fixed; inset: auto 0 0; height: 64px; padding: 16px 24px; color: #ffffff; background: #5a2a82 }
  @media (prefers-color-scheme: dark) { body { color: #f6f1e4; background: #14201b } header { background: #0e5a66 } }
  @media (prefers-reduced-motion: reduce) { section { height: 100px } }`
const words = `<nav>동네 빵집</nav><header><h1><b>I</b> 바쁜빵</h1></header>
  <section>매일 아침 7시에 굽습니다.</section><section>화요일은 쉽니다.</section>
  <aside>월 7시<br>수 7시<br>목 7시<br>금 7시<br>토 8시<br>일 8시<br><input value="이름"></aside><footer>예약하기</footer>`
const ran = what => `parent.document.documentElement.dataset.ran = '${what}'`
const outside = 'https://outside.invalid'
const wrong = `<div hidden><script>${ran('a script')}</script><img src="data:," onerror="${ran('a handler')}">
  <img src="${outside}/picture.png"><iframe src="${outside}/frame"></iframe></div>`
const sealed = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'">
  <meta http-equiv="refresh" content="0;url=${outside}/refresh">`
const pageWith = (head, body) => `<!doctype html>
<html lang="ko"><head>${head}<meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>${looks}</style></head><body>${body}</body></html>`

/** How far the colours of two pictures are apart in each field of so many points, the furthest last. In a field the edges of letters weigh little, and a thing at another place much. */
function apart([one, other], field) {
  assert(Number.isInteger(field) && field > 0, 'Compare whole device pixels')
  assert.equal(other.width, one.width)
  assert.equal(other.height, one.height)
  const fields = []
  for (let top = 0; top + field <= one.height; top += field) {
    for (let left = 0; left + field <= one.width; left += field) {
      const sums = [0, 0, 0]
      for (let y = top; y < top + field; y++) {
        for (let x = left; x < left + field; x++) {
          const at = y * one.width + x
          for (const c of [0, 1, 2]) sums[c] += one.data[at * one.channels + c] - other.data[at * other.channels + c]
        }
      }
      fields.push(Math.max(...sums.map(Math.abs)) / field ** 2)
    }
  }
  assert(fields.length > 0 && fields.every(Number.isFinite), 'Compare every sampled field')
  return fields.sort((a, b) => a - b)
}

/** How many points of the middle row are neither ink nor paper where the letter ends. The row begins inside the letter. */
function pointsAcross(picture) {
  const middle = Math.floor(picture.height / 2) * picture.width
  const row = Array.from({ length: picture.width }, (_, x) => picture.data[(middle + x) * picture.channels])
  const ink = row[0]
  const paper = row.reduce((most, value) => (Math.abs(value - ink) > Math.abs(most - ink) ? value : most), ink)
  assert(Math.abs(paper - ink) > 99, 'There must be a letter')
  const share = row.map(value => (value - ink) / (paper - ink))
  return share.findIndex(part => part > 0.9) - share.findIndex(part => part > 0.1)
}

/** A missing part of a snapshot is transparent even over the board's solid background. */
export function readDesignArea(png, label, clip, dots) {
  const pixels = readPng(png)
  assert.equal(pixels.width, clip.width * dots)
  assert.equal(pixels.height, clip.height * dots)
  if (pixels.channels === 4) {
    let missing = 0
    for (let i = 3; i < pixels.data.length; i += 4) {
      if (pixels.data[i] === 0) missing++
    }
    assert.equal(missing, 0, `${label} is missing ${missing} pixels in ${JSON.stringify(clip)}`)
  }
  return pixels
}

export async function checkDesignNear({ page, origin, size, journey, capture, deviceScaleFactor }) {
  const label = `${size}-${journey}`
  const installation = 'studio', design = 'slow-bread', owner = 'bakery'
  const [frame, drawnIn, setTo] = size === 'phone' ? ['390', 'light', 'dark'] : ['1440 dark', 'dark', 'light']
  await page.emulateMedia({ colorScheme: drawnIn, reducedMotion: 'no-preference' })
  await showPage(page, pageWith('', words))
  const letter = await page.locator('b').boundingBox()
  // As the engine draws a wide page, with one point for a pixel on every screen.
  const picture = await page.screenshot({ fullPage: true, scale: 'css' })
  // Whoever looks at it has set the opposite of both.
  await page.emulateMedia({ colorScheme: setTo, reducedMotion: 'reduce' })
  const { width, height } = readPng(picture)
  const text = Buffer.from(pageWith(sealed, words + wrong))
  const shot = { frame, width, height, picture: await sha256(picture), glance: await sha256(picture) }
  const itsPage = await sha256(text)
  const sideBySide = size === 'desktop' && deviceScaleFactor === 2
  const drafts = [aDraft(1, [shot], { who: owner, page: itsPage })]
  if (sideBySide) drafts.unshift(aDraft(2, [shot], { who: owner, page: itsPage }))
  const studio = designStudio({
    installation,
    files: new Map([[shot.picture, { type: 'image/png', bytes: picture }], [itsPage, { type: 'text/html', bytes: text }]]),
    designs: [{
      design, owner, brief: '동네 빵집', rounds: [], frames: [frame], drafts,
    }],
  })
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
  const stage = board.locator('.db-stage')
  const drawn = board.locator('figure[data-draft="1"] img.db-page')
  await drawn.evaluate(image => image.decode())
  // The blank page in mobile WebKit still fits a wide desktop viewport.
  // Read the ratio only after the dashboard has applied its viewport meta.
  const dots = await page.evaluate(() => window.devicePixelRatio)
  console.info(label, 'device pixels per CSS pixel', dots)
  assert.equal(dots, deviceScaleFactor)
  /** The page lies over a draft that fits only where the screen has more points than the picture. */
  const fitting = () => page.waitForFunction(isSharp => (document.querySelector('.db-near') !== null) === isSharp, dots > 1)
  await fitting()
  /** Where the middle of the letter is on the screen. */
  const middle = async () => {
    const box = await drawn.boundingBox()
    const scale = box.width / width
    return { scale, x: box.x + (letter.x + letter.width / 2) * scale, y: box.y + (letter.y + letter.height / 2) * scale }
  }
  /** The browser has drawn what was asked of it. */
  const settled = () => page.evaluate(() => new Promise(resolve => { requestAnimationFrame(() => requestAnimationFrame(resolve)) }))

  if (size !== 'phone') {
    const zoomTo = name => board.getByRole('button', { name }).click()
    const start = await drawn.boundingBox(), view = await stage.boundingBox()
    const left = to => page.waitForFunction(to =>
      Math.abs(document.querySelector('figure[data-draft="1"] img.db-page').getBoundingClientRect().left - to) < 2, to)
    await page.mouse.move(view.x + view.width / 2, view.y + view.height / 2)
    // Drafts that fit go past the edge of the stage with two fingers, both ways.
    await page.mouse.wheel(-240, 0)
    await left(start.x + 240)
    await page.mouse.wheel(480, 0)
    await left(start.x - 240)
    await zoomTo('확대 맞춤')
    await left(start.x)
    await zoomTo('확대 전체')
    await page.waitForFunction(() => {
      const view = document.querySelector('.db-stage').getBoundingClientRect()
      return [...document.querySelectorAll('figure[data-draft] .db-sheet')].every(sheet => {
        const { left, right, bottom } = sheet.getBoundingClientRect()
        return left > view.left && right < view.right && bottom < view.bottom
      })
    })
    // Fingers that go together make them smaller still.
    const whole = (await drawn.boundingBox()).width
    await page.mouse.move(view.x + view.width / 2, view.y + view.height / 2)
    await page.keyboard.down('ControlOrMeta')
    try {
      await page.mouse.wheel(0, 20)
      await page.waitForFunction(was => document.querySelector('figure[data-draft="1"] img.db-page').getBoundingClientRect().width < was - 1, whole)
    } finally {
      await page.keyboard.up('ControlOrMeta')
    }
    await zoomTo('확대 맞춤')
    await left(start.x)
    await stage.evaluate(node => { node.scrollTop = 0 })
    await fitting()
  }

  if (size === 'phone') {
    await board.getByRole('button', { name: '확대 200%' }).click()
    const { y } = await middle(), view = await stage.boundingBox()
    await stage.evaluate((node, by) => { node.scrollTop += by }, y - view.y - view.height / 2)
  } else {
    const at = await middle()
    // A pointer is at a whole pixel, and the letter up to one beside it.
    const pointer = { x: Math.round(at.x), y: Math.round(at.y) }
    const off = []
    let now = at
    const wheel = await stage.evaluateHandle(node => {
      const turns = []
      const record = e => turns.push([e.deltaY, e.ctrlKey, e.metaKey, e.defaultPrevented, e.isTrusted])
      node.addEventListener('wheel', record, { passive: true })
      return { turns, stop: () => node.removeEventListener('wheel', record) }
    })
    let turns
    let overPreview = false
    try {
      while (now.scale < 4 && off.length < 40) {
        // At 2x the first wheel turn already lands over a preview. At 1x
        // the first turn opens it. Exercise the visible frame in both cases.
        if (!overPreview && now.scale * dots > 1) {
          const visible = await page.waitForFunction(({ x, y }) =>
            [...document.querySelectorAll('.db-near-window')].some(frame => {
              const box = frame.getBoundingClientRect()
              return getComputedStyle(frame).visibility === 'visible'
                && x >= box.left && x < box.right && y >= box.top && y < box.bottom
            }), pointer)
          await visible.dispose()
          overPreview = true
        }
        // mouse.wheel returns before the browser has delivered the event.
        // Keep the modifier down until the stage has received this turn.
        await page.keyboard.down('ControlOrMeta')
        try {
          await page.mouse.move(pointer.x, pointer.y)
          await page.mouse.wheel(0, -20)
          const delivered = await page.waitForFunction(
            ({ wheel, before }) => wheel.turns.length > before, { wheel, before: off.length })
          await delivered.dispose()
          await settled()
        } finally {
          await page.keyboard.up('ControlOrMeta')
        }
        now = await middle()
        const grown = now.scale / at.scale
        off.push(Math.hypot(now.x - pointer.x - (at.x - pointer.x) * grown, now.y - pointer.y - (at.y - pointer.y) * grown))
      }
    } finally {
      turns = await wheel.evaluate(({ stop, turns }) => { stop(); return turns })
      console.info(label, 'wheel delta, Control, Meta, consumed, trusted', JSON.stringify(turns), 'scale', now.scale)
      await wheel.dispose()
    }
    assert.equal(turns.length, off.length)
    assert(overPreview, 'The wheel must zoom through an open preview')
    assert(turns.every(([, control, meta, consumed, trusted]) => trusted && (control || meta) && consumed),
      'The stage must receive and consume each original modified wheel turn')
    console.info(label, 'a letter under the pointer is off by', off.map(by => by.toFixed(1)).join(', '), 'pixels, turn by turn')
    assert(now.scale >= 4, 'The wheel must bring the draft near')
    assert(Math.max(...off) < 2, `The letter must stay under the pointer, and was ${Math.max(...off)} pixels off`)
  }

  /** All of the draft that is in view is its page, and no longer only its picture. */
  const covered = (count = 1) => page.waitForFunction(count => {
    const view = document.querySelector('.db-stage').getBoundingClientRect()
    const pages = [...document.querySelectorAll('.db-near')]
    return pages.length === count && pages.every(layer => {
      const sheet = layer.getBoundingClientRect()
      let to = Math.max(view.top, sheet.top)
      const windows = [...layer.querySelectorAll('.db-near-window')].filter(one => getComputedStyle(one).visibility === 'visible')
      for (const { top, bottom } of windows.map(one => one.getBoundingClientRect()).sort((a, b) => a.top - b.top)) {
        if (top <= to + 1) to = Math.max(to, bottom)
      }
      return to >= Math.min(view.bottom, sheet.bottom) - 1
    })
  }, count)
  const sample = async (clip, layer) => readDesignArea(
    await page.screenshot({ fullPage: true, clip, caret: 'initial' }), `${label}: ${layer}`, clip, dots)
  const pictureOnly = async read => {
    const away = await page.addStyleTag({ content: '.db-near { visibility: hidden }' })
    try {
      await settled()
      return await read()
    } finally {
      await away.evaluate(style => style.remove())
      await away.dispose()
      await settled()
    }
  }
  /** A part of the screen with the page, and with the picture alone. */
  const pictured = async (...sides) => {
    // A part that begins between two points of the screen comes out soft.
    const clip = await page.evaluate(([x, y, width, height]) => ({
      x: Math.round(x + scrollX), y: Math.round(y + scrollY),
      width: Math.round(width), height: Math.round(height),
    }), sides)
    const near = await sample(clip, 'page')
    return [near, await pictureOnly(() => sample(clip, 'picture'))]
  }

  await covered()
  // Before any part of it is looked at: right after a small one, a picture of the whole can lack some of it.
  await capture(page, label)
  assert.equal(await page.evaluate(() => document.documentElement.dataset.ran), undefined)
  const { scale, x, y } = await middle()
  // On its right the letter has only paper. From close by, the page begins to the left of the stage, and the menu lies there.
  const [near, far] = (await pictured(x, y - 4, letter.width * scale, 8)).map(pointsAcross)
  console.info(label, `points across the edge of a letter at ${Math.round(scale * 100)}%:`, near, 'on the page,', far, 'on the picture')
  assert(near <= 2, 'A letter must be sharp')
  assert(await page.evaluate(({ x, y }) => document.elementFromPoint(x, y).matches('img.db-page'), { x, y }),
    'Whoever points at the page points at the picture')

  /** Holds the page against its picture from the top to the end. */
  const compare = async (count = 1) => {
    for (const share of count === 1 ? [0, 0.36, 0.7, 1] : [0.36]) {
      await stage.evaluate((node, { share, count }) => {
        if (count === 2) node.scrollLeft = (node.scrollWidth - node.clientWidth) / 2
        node.scrollTop = share * (node.scrollHeight - node.clientHeight)
      }, { share, count })
      await settled()
      await covered(count)
      const view = await stage.boundingBox()
      const fields = apart(await pictured(view.x, view.y, view.width, view.height), 40 * dots)
      const most = fields.at(-1), nearly = fields[Math.floor(fields.length * 0.95)]
      console.info(label, `${Math.round((await middle()).scale * 100)}%, ${Math.round(share * 100)}% down: the colours of ${fields.length} fields are at most ${most} apart, and 95% of them ${nearly}`)
      const aligned = nearly < 8 && most < 48
      // Pair the failure screenshot with its picture at the same scroll offset.
      if (!aligned) await pictureOnly(() => capture(page, label + '-picture'))
      assert(aligned, 'The page must lie on its picture')
    }
  }
  await compare()
  await capture(page, label + '-end')

  await board.getByRole('button', { name: '확대 맞춤' }).click()
  await fitting()
  if (dots > 1) {
    await compare()
    await capture(page, label + '-fitting')
  }
  if (sideBySide) {
    // At half size the two drawings just fit across, and end in view. Below
    // them is only the mat. If zoom changes the vertical gutter, the stage can
    // keep switching between fitting and panning, moving the seam under a
    // stationary pointer.
    const viewport = page.viewportSize()
    const shell = viewport.width - (await stage.boundingBox()).width
    await page.setViewportSize({ width: shell + width + 4, height: Math.ceil(height / 2) + 600 })
    await board.getByLabel('비교할 버전').selectOption('2')
    await board.getByRole('button', { name: '나란히', pressed: true }).waitFor()
    await board.getByRole('button', { name: '확대 50%' }).click()
    await settled()
    const observed = await stage.evaluate(async node => {
      const pages = [...node.querySelectorAll('img.db-page')]
      const positions = []
      for (let i = 0; i < 8; i++) {
        await new Promise(requestAnimationFrame)
        positions.push(pages.map(image => image.getBoundingClientRect().left))
      }
      const { bottom } = node.getBoundingClientRect()
      return { width: node.offsetWidth, below: pages.map(image => Math.round(image.getBoundingClientRect().bottom - bottom)), positions }
    })
    assert.equal(observed.width, width + 4)
    assert(observed.below.every(by => by <= 0), `Both drawings must end in view, and go on for ${observed.below} pixels`)
    assert.equal(observed.positions[0].length, 2)
    for (const pair of observed.positions) {
      assert.deepEqual(pair, observed.positions[0], 'The drawings must stay still at the zoom boundary')
    }

    // Both previews cross the end of their first window. Compare the
    // visible portions of both pages against the same original pictures.
    await page.setViewportSize({ width: viewport.width + 400, height: viewport.height })
    await board.getByRole('button', { name: '확대 맞춤' }).click()
    await settled()
    await compare(2)
    await board.getByRole('button', { name: '확대 200%' }).click()
    await page.keyboard.press('=')
    await settled()
    assert(Math.abs((await middle()).scale - 4) < 0.01)
    await compare(2)
  }
  console.info(label, 'a draft from close by passed')
}
