// Drafts that are tried out: pointed at, typed into, opened and scrolled in the place of their pictures. Nothing that is
// pressed there leads away, and the pins are where they were when the pictures come back.
import assert from 'node:assert/strict'
import { devices } from 'playwright'
import { readPng } from '../../tools/design/src/eyes/png.ts'
import { designDraftLink } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { UNDER_THE_END } from '../src/workspaces/design-board/design-lie.ts'
import { outside, sealed, wrong } from './theme-design-near.mjs'

const PLAIN = 'rgb(255, 255, 255)', POINTED = 'rgb(242, 184, 75)', MARKED = 'rgb(11, 93, 75)'
const looks = `
  * { box-sizing: border-box; margin: 0 }
  body { font: 16px/1.5 sans-serif; color: #17211d; background: ${PLAIN} }
  main { display: grid; gap: 12px; justify-items: start; padding: 24px }
  button, input, summary { min-height: 44px; padding: 0 20px; border: 2px solid; font: inherit; color: inherit; background: ${PLAIN} }
  summary { line-height: 40px }
  a { line-height: 32px }
  #order:hover { background: ${POINTED} }
  @media (hover: hover) { #more:hover { background: ${POINTED} } }
  #menu, #ask { margin: auto; padding: 24px; border: 2px solid; background: ${PLAIN} }
  i { width: 24px; height: 24px; background: ${MARKED}; animation: turn 2s linear infinite }
  @keyframes turn { to { rotate: 360deg } }
  section { width: 100%; height: 900px; margin-top: 900px; padding: 24px; background: #f6f1e4 }
  body:has(#hours:target) a[href="#hours"] { background: ${MARKED} }
  footer { position: fixed; inset: auto 0 0; height: 56px; padding: 16px 24px; background: #f6f1e4 }
  @media (prefers-color-scheme: dark) { body { background: #14201b } }
  @media (prefers-reduced-motion: reduce) { i { animation: none } }`
const words = `<main>
  <button id="order">예약하기</button> <button id="more">자세히</button> <label>이름 <input id="name"></label>
  <button id="opens" popovertarget="menu">메뉴</button> <ul id="menu" popover><li>호밀빵</li><li>소금빵</li></ul>
  <button id="asks" commandfor="ask" command="show-modal">취소하기</button>
  <dialog id="ask"><p>예약을 취소할까요?</p><button id="shuts" commandfor="ask" command="close">닫기</button>
    <form method="dialog"><button id="keeps">그대로 두기</button></form></dialog>
  <details id="fold"><summary id="unfolds">언제 굽나요</summary><p>매일 아침 7시</p></details>
  <a id="orders" href="/orders">주문 보기</a> <a id="shop" href="${outside}/shop" target="_self">가게</a> <a id="place" href="#hours">영업시간</a>
  <form action="${outside}/send" method="post" target="_self"><label>인원 <input id="guests" required></label> <button id="sends">보내기</button></form>
  <form action="/api/v1/orders" method="post" target="_self"><button id="books">주문하기</button></form>
  <form target="_self"><button id="bare">다음</button></form> <i></i>
  <section id="hours">화요일은 쉽니다.</section></main><footer>동네 빵집</footer>`
const pageWith = (head, body) => `<!doctype html>
<html lang="ko"><head>${head}<meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>${looks}</style></head><body>${body}</body></html>`

export async function checkDesignTry({ page, origin, size, capture }) {
  const label = `${size}-design-try`, isPhone = size === 'phone'
  const installation = 'studio', design = 'slow-bread', owner = 'dawn'
  // The wide one is on display first, and the person has set the opposite of what both are drawn in.
  const frames = isPhone ? ['390'] : ['1440', '390']
  const files = new Map(), shots = [], pins = []
  await page.emulateMedia({ colorScheme: 'light' })
  for (const frame of frames) {
    await page.setViewportSize(frame === '390' ? { width: 390, height: 844 } : { width: 1440, height: 900 })
    await page.setContent(pageWith('', words))
    const bytes = await page.screenshot({ fullPage: true, scale: 'css' })
    const { width, height } = readPng(bytes), picture = await sha256(bytes)
    files.set(picture, { type: 'image/png', bytes })
    shots.push({ frame, width, height, picture, glance: picture })
    pins.push({ id: pins.length + 1, draft: 2, frame, picture, x: 200, y: 60, say: '더 크게', at: 1_798_000_000 })
  }
  await page.setViewportSize(isPhone ? { width: 390, height: 844 } : { width: 1440, height: 900 })
  await page.emulateMedia({ colorScheme: 'dark' })
  const text = Buffer.from(pageWith(sealed, words + wrong)), itsPage = await sha256(text)
  files.set(itsPage, { type: 'text/html', bytes: text })
  const studio = designStudio({
    installation, files,
    designs: [{
      design, owner, brief: '동네 빵집', rounds: [], frames, pins,
      drafts: [aDraft(2, shots, { from: 1, who: owner, page: itsPage }), aDraft(1, shots, { who: owner, page: itsPage })],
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

  // What the server says of forms and frames holds in the pages, too. The rest of its policy has no say in what is pressed.
  await page.route(url => url.origin === origin && url.pathname === '/dashboard/', async route => {
    const response = await route.fetch()
    const policy = "base-uri 'none'; form-action 'none'; frame-src 'none'"
    await route.fulfill({ response, headers: { ...response.headers(), 'content-security-policy': policy } })
  })

  await page.goto(origin + '/dashboard/#' + designDraftLink(installation, design, 2))
  const address = page.url()
  /** Where the dashboard or a page in it was led. Forms and links do that, and the dashboard asks for its own things otherwise. */
  const led = []
  page.on('request', request => { if (request.isNavigationRequest()) led.push(`${request.method()} ${request.url()}`) })
  const board = page.locator('.db-room')
  const use = name => {
    const key = board.getByRole('button', { name, exact: true })
    return isPhone ? key.tap() : key.click()
  }
  const pin = board.locator('figure[data-draft="2"] .db-pin')
  /** Where the pin is on the picture of its frame, in pixels of the page. */
  const pinned = frame => pin.evaluate((element, frame) => {
    const sheet = element.closest('.db-sheet').getBoundingClientRect(), box = element.getBoundingClientRect()
    return [box.left - sheet.left, box.top - sheet.top].map(way => Math.round(way * frame / sheet.width))
  }, Number(frame))
  /** What became of the page of the newer draft, as whoever tries it out sees it. */
  const there = () => page.evaluate(() => {
    const view = document.querySelector('figure[data-draft="2"] iframe').contentWindow, inside = view.document
    const colour = id => view.getComputedStyle(inside.getElementById(id)).backgroundColor
    return {
      address: view.location.href, row: Math.round(view.scrollY),
      name: inside.getElementById('name').value, guests: inside.getElementById('guests').value,
      /** The field that a person is sent to, because it is empty. */
      lacks: inside.activeElement?.matches(':user-invalid') ? inside.activeElement.id : null,
      order: colour('order'), more: colour('more'), place: colour('place'),
      ground: view.getComputedStyle(inside.body).backgroundColor,
      menu: inside.getElementById('menu').matches(':popover-open'), asks: inside.getElementById('ask').matches(':modal'),
      folds: inside.getElementById('fold').open,
      moving: inside.getAnimations().filter(({ playState }) => playState === 'running').map(({ currentTime }) => currentTime),
    }
  })
  /** Waits for the page to become so. A failure says how it was at last. */
  const becomes = async (what, isSo) => {
    let last
    for (const end = Date.now() + 5000; Date.now() < end; await page.waitForTimeout(50)) {
      last = await there()
      if (isSo(last)) return last
    }
    return assert.fail(`${label}: ${what}, and it was ${JSON.stringify(last)}`)
  }
  /** So many pages of this width are there to be tried out. */
  const opened = (width, count) => page.waitForFunction(([width, count]) =>
    [...document.querySelectorAll('.db-tried iframe')].filter(one =>
      getComputedStyle(one).visibility === 'visible' && one.contentWindow.innerWidth === width).length === count, [width, count])
  /** What must not lie on each other, or out of the view: the window, and what is at the foot of the stage. */
  const lying = () => page.evaluate(() => {
    const box = element => { const { left, top, right, bottom } = element.getBoundingClientRect(); return { left, top, right, bottom } }
    const stage = document.querySelector('.db-stage')
    return {
      stage: box(stage), window: box(stage.querySelector('figure[data-draft="2"] iframe')),
      key: box(document.querySelector('.db-try')), clips: [...stage.querySelectorAll('.db-clip')].map(box),
    }
  })
  /** A finger in the window moves the page. What lay behind the foot of the stage would be out of reach. */
  const whole = async when => {
    let last
    for (const end = Date.now() + 5000; Date.now() < end; await page.waitForTimeout(50)) {
      last = await lying()
      if (last.window.top > last.stage.top - 1 && last.window.bottom < last.stage.bottom - UNDER_THE_END + 1) return last
    }
    return assert.fail(`${label}: all of the window must be in view ${when}, and it was ${JSON.stringify(last)}`)
  }
  /** The window of the newer draft lies there again. */
  const lies = box => page.waitForFunction(box => {
    const now = document.querySelector('figure[data-draft="2"] iframe').getBoundingClientRect()
    return Object.entries(box).every(([side, at]) => Math.abs(now[side] - at) < 1)
  }, box)
  /** Brings a thing into the upper half of its page, and gives the point of the screen where it is. */
  const reach = async id => {
    const at = await page.evaluate(id => {
      const frame = document.querySelector('figure[data-draft="2"] iframe'), view = frame.contentWindow
      const element = view.document.getElementById(id)
      view.scrollBy({ top: element.getBoundingClientRect().top - view.innerHeight / 4, behavior: 'instant' })
      const outer = frame.getBoundingClientRect(), box = element.getBoundingClientRect(), scale = outer.width / view.innerWidth
      const x = outer.left + (box.left + Math.min(box.width, 60) / 2) * scale, y = outer.top + (box.top + box.height / 2) * scale
      return { x, y, isPage: document.elementFromPoint(x, y) === frame }
    }, id)
    assert(at.isPage, `${label}: ${id} must be in reach of a hand`)
    return at
  }
  const press = async id => {
    const { x, y } = await reach(id)
    await (isPhone ? page.touchscreen.tap(x, y) : page.mouse.click(x, y))
  }
  /** A finger goes over the window, from one place to another in shares of it. */
  const push = async (from, to) => {
    const { left, top, right, bottom } = (await lying()).window
    const finger = await page.context().newCDPSession(page)
    const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
    const at = share => ({
      x: left + (right - left) * (from[0] + (to[0] - from[0]) * share), y: top + (bottom - top) * (from[1] + (to[1] - from[1]) * share),
    })
    await touch('touchStart', at(0))
    for (const share of [0.25, 0.5, 0.75, 1]) await touch('touchMove', at(share))
    // It rests, so that nothing runs on after it.
    await page.waitForTimeout(100)
    await touch('touchEnd')
    await finger.detach()
  }

  await pin.waitFor()
  const before = await pinned(frames[0])
  await use('써 보기')
  if (isPhone) return askSwipes({ page, use, opened, press, push, capture, label })
  for (const frame of frames) {
    const isWide = frame === '1440'
    // The second one is turned to while the drafts are tried out.
    if (frame !== frames[0]) await use('휴대폰 390')
    await opened(Number(frame), isPhone ? 1 : 2)
    assert.equal(await pin.count(), 0, 'The pins rest')
    const { stage, window, key: itsKey, clips } = await whole(`at ${frame}`)
    console.info(label, frame, 'the stage, the window, the key and the clips:', JSON.stringify({ stage, window, key: itsKey, clips }))
    assert(clips.every(({ left, right }) => right < itsKey.left || left > itsKey.right), 'The key must lie beside the clips')
    await capture(page, `${label}-${frame}`)
    const first = await there()
    assert.equal(first.ground, PLAIN, 'A light frame is light for whoever has set dark')
    if (isPhone) assert.deepEqual(first.moving, [], 'Who asked for less movement gets less')
    else await becomes('what moves must go on moving', ({ moving }) => moving.length === 1 && moving[0] > first.moving[0])

    if (!isPhone) {
      for (const [id, colour] of [['order', POINTED], ['more', isWide ? POINTED : PLAIN]]) {
        const { x, y } = await reach(id)
        await page.mouse.move(x, y)
        await page.waitForTimeout(100)
        assert.equal((await there())[id], colour, `${label}: ${id} at ${frame}, with a pointer over it`)
      }
      await page.mouse.wheel(0, 300)
      await becomes('a wheel must scroll the page', ({ row }) => row > 0)
      await page.mouse.wheel(0, -900)
      await becomes('a wheel must scroll the page back', ({ row }) => row === 0)
    } else {
      await push([0.5, 0.7], [0.5, 0.3])
      await becomes('a finger must scroll the page', ({ row }) => row > 0)
      assert.deepEqual((await lying()).window, window, 'A finger that scrolls the page must not move its window')

      // The question gets shorter then, and the stage lower.
      await use('수정 요청')
      await board.getByRole('group', { name: '시안 수정 요청' }).waitFor()
      const beside = await whole('while a change is asked for')
      await capture(page, `${label}-${frame}-asking`)
      await use('요청 접기')
      await lies(window)
      const phone = page.viewportSize()
      await page.setViewportSize(devices['iPhone 14'].viewport)
      const low = await whole('on a telephone that shows its address')
      await capture(page, `${label}-${frame}-low`)
      console.info(label, frame, 'the window beside a request, and on a lower telephone:', JSON.stringify([beside.window, low.window]))
      await page.setViewportSize(phone)
      await lies(window)
    }

    await press('name')
    await page.keyboard.type('보리')
    await becomes('what is typed must be there', ({ name }) => name === '보리')
    if (isPhone) {
      // What was typed is still there when this draft comes back.
      await use('시안 1 보기')
      await opened(390, 2)
      await use('시안 2 보기')
      await lies(window)
    }
    await press('opens')
    await becomes('the menu must open', ({ menu }) => menu)
    await capture(page, `${label}-${frame}-menu`)
    await page.keyboard.press('Escape')
    await becomes('the menu must close', ({ menu }) => !menu)
    for (const way of ['shuts', 'keeps']) {
      await press('asks')
      await becomes('the dialog must open', ({ asks }) => asks)
      await press(way)
      await becomes(`the dialog must close by ${way}`, ({ asks }) => !asks)
    }
    await press('unfolds')
    await becomes('the fold must open', ({ folds }) => folds)

    const were = led.length
    await press('sends')
    await becomes('an empty field must be told of', ({ lacks }) => lacks === 'guests')
    await page.keyboard.type('4')
    // The form is full now, and all three want their answer in this window.
    for (const id of ['sends', 'books', 'bare', 'orders', 'shop']) {
      await press(id)
      // Long enough for a window or another page to come.
      await page.waitForTimeout(300)
      const { address: inside, name, guests } = await there()
      assert.deepEqual([inside, name, guests, page.url(), page.context().pages().length], ['about:srcdoc', '보리', '4', address, 1],
        `${label}: ${id} must lead nowhere`)
      assert.deepEqual(led.slice(were), [], `${label}: ${id} must ask for nothing`)
    }
    await press('place')
    const { row } = await becomes('a link to a place of the page must lead there', now => now.address === 'about:srcdoc#hours' && now.row > 300)
    await becomes('the link to the place that is open must be marked', ({ place }) => place === MARKED)
    assert.equal(page.url(), address)
    assert.equal((await there()).name, '보리')
    assert.equal(await page.evaluate(() => document.documentElement.dataset.ran), undefined)

    if (frame !== frames.at(-1)) continue
    await use('그림으로')
    await pin.waitFor()
    assert.equal(await board.locator('.db-tried').count(), 0)
    const back = await page.evaluate(frame => {
      const sheet = document.querySelector('figure[data-draft="2"] .db-sheet').getBoundingClientRect()
      return (document.querySelector('.db-stage').getBoundingClientRect().top - sheet.top) * frame / sheet.width
    }, Number(frame))
    assert(Math.abs(back - row) < 3, `${label}: the picture must be at row ${row}, and was at ${back}`)
    if (frames.length > 1) await use('넓은 화면 1440')
    await pin.waitFor()
    assert.deepEqual(await pinned(frames[0]), before, 'The pin is where it was')
    await capture(page, `${label}-back`)
  }
  console.info(label, 'drafts that were tried out passed')
}

/** Only to find out: what a push to the side does over the drafts, and what is between them and the stage. */
async function askSwipes({ page, use, opened, press, push, capture, label }) {
  await opened(390, 1)
  const chain = await page.evaluate(() => {
    const rows = [], frame = document.querySelector('figure[data-draft="2"] iframe')
    const say = (element, view) => {
      const s = view.getComputedStyle(element)
      return `${element.tagName.toLowerCase()}.${String(element.className).split(' ').join('.') || element.id} overflow ${s.overflowX} ${s.overflowY}, overscroll ${s.overscrollBehaviorX} ${s.overscrollBehaviorY}, touch ${s.touchAction}, snap ${s.scrollSnapType}, ${s.position}, wide ${element.scrollWidth}/${element.clientWidth} at ${Math.round(element.scrollLeft)}, high ${element.scrollHeight}/${element.clientHeight} at ${Math.round(element.scrollTop)}, transform ${s.transform}, contain ${s.contain} ${s.containerType}, will ${s.willChange}, events ${s.pointerEvents}, inert ${element.inert}`
    }
    for (let e = frame.contentDocument.querySelector('main'); e; e = e.parentElement) rows.push(say(e, frame.contentWindow))
    rows.push('--- the iframe')
    for (let e = frame; e; e = e.parentElement) rows.push(say(e, window))
    return rows
  })
  for (const row of chain) console.info('CHAIN', row)
  console.info('CHAIN view', JSON.stringify(await page.evaluate(() => ({ scale: visualViewport.scale, wide: visualViewport.width, layout: innerWidth, dpr: devicePixelRatio }))))

  const listen = () => page.evaluate(() => {
    const stage = document.querySelector('.db-stage'), heard = window.heard = [], track = window.track = []
    const tell = (where, type) => { const last = heard.at(-1), name = `${where}:${type}`; if (last?.[0] === name) last[1] += 1; else heard.push([name, 1]) }
    window.stops?.abort(); const { signal } = window.stops = new AbortController()
    stage.addEventListener('scroll', () => { track.push(Math.round(stage.scrollLeft)) }, { signal })
    const types = ['touchstart', 'touchmove', 'touchend', 'touchcancel', 'pointerdown', 'pointercancel', 'pointerup', 'click', 'contextmenu', 'dragstart']
    for (const type of types) window.addEventListener(type, () => tell('out', type), { capture: true, passive: true, signal })
    const inside = document.querySelector('figure[data-draft="2"] iframe')?.contentWindow
    for (const type of inside ? types : []) inside.addEventListener(type, () => tell('in', type), { capture: true, passive: true, signal })
  })
  /** From one point of the screen to another. */
  const drag = async ([x1, y1], [x2, y2], { steps = 4, pause = 0 } = {}) => {
    const finger = await page.context().newCDPSession(page)
    const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
    const at = share => ({ x: x1 + (x2 - x1) * share, y: y1 + (y2 - y1) * share })
    await touch('touchStart', at(0))
    for (let i = 1; i <= steps; i++) { await touch('touchMove', at(i / steps)); if (pause > 0) await page.waitForTimeout(pause) }
    await page.waitForTimeout(100)
    await touch('touchEnd')
    await finger.detach()
  }
  const across = [[78, 276], [351, 276]]
  const ask = async (what, { before = async () => {}, style, act = () => drag(...across) } = {}) => {
    try {
      const node = style ? await page.addStyleTag({ content: style }) : null
      await use('시안 2 보기')
      await page.waitForFunction(() => Math.abs(document.querySelector('.db-stage').scrollLeft - 390) < 1)
      await before()
      await listen()
      await act()
      await page.waitForTimeout(900)
      const got = await page.evaluate(() => {
        const [x, y] = [78, 276], over = document.elementFromPoint(x, y), inside = over?.tagName === 'IFRAME' ? over.contentDocument.elementFromPoint(x, y - over.getBoundingClientRect().top) : null
        return { left: Math.round(document.querySelector('.db-stage').scrollLeft), track: window.track.filter((at, i, all) => at !== all[i - 1]).slice(0, 14), heard: window.heard.map(([name, n]) => n > 1 ? `${name}x${n}` : name).join(' '), over: `${over?.tagName}.${over?.className}`, inside: inside?.outerHTML.slice(0, 60), pages: document.querySelectorAll('.db-tried iframe[data-open]').length }
      })
      console.info('SWIPE', got.left < 195 ? 'THE NEXT ONE' : 'THE SAME ONE', '|', what, '|', JSON.stringify(got))
      await node?.evaluate(element => element.remove())
    } catch (problem) { console.info('SWIPE FAILED |', what, '|', String(problem).split('\n')[0]) }
  }
  const down = () => push([0.5, 0.7], [0.5, 0.3])
  const type = async words => { await press('name'); await page.keyboard.type(words) }
  // First as it went when it failed.
  await ask('windows: after a push down and 보리 in the field', { before: async () => { await down(); await type('보리') } })
  await capture(page, `${label}-asked`)
  await ask('windows: at once again')
  await ask('windows: small steps', { act: () => drag(...across, { steps: 20, pause: 16 }) })
  await ask('windows: after a push down', { before: down })
  await ask('windows: after mina in the field', { before: () => type('mina') })
  await ask('windows: after a tap on a button', { before: () => press('order') })
  await ask('windows: from the words of the foot', { act: () => drag([78, 525], [351, 525]) })
  await ask('windows: below the window', { act: () => drag([90, 565], [360, 565]) })
  for (const [name, style] of [
    ['the stage holds nothing back', '.db-stage { overscroll-behavior: auto !important }'], ['the stage does not snap', '.db-stage { scroll-snap-type: none !important }'],
    ['the ground does not clip', '.db-ground { overflow-x: visible !important }'], ['the box of the window clips', '.db-tried { overflow: clip !important }'],
    ['the sheet does not stick or clip', '.db-sheet { position: relative !important; clip-path: none !important }'], ['no corner', '.db-corner { display: none !important }'],
    ['the room contains nothing', '.db-room { container: none !important; contain: none !important }'],
  ]) await ask(`windows: ${name}`, { style })
  await use('그림으로')
  await page.locator('figure[data-draft="2"] .db-pin').waitFor()
  await ask('pictures')
  await ask('pictures: small steps', { act: () => drag(...across, { steps: 20, pause: 16 }) })
  await ask('pictures: below them', { act: () => drag([90, 565], [360, 565]) })
  await ask('pictures: the sheet does not stick or clip', { style: '.db-sheet { position: relative !important; clip-path: none !important }' })
  await ask('pictures: the stage does not snap', { style: '.db-stage { scroll-snap-type: none !important }' })
}
