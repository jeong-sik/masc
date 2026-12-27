// Tries out one page as a person does on the board, in three browsers, and tells what came of each thing that was pressed.
//
//   node run/tries.ts /tmp/out
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { build } from 'esbuild'
import { findBrowser } from '../src/find-browser.ts'
// @ts-ignore It is taken out of its package a moment before.
import { chromium, firefox, webkit } from './playwright-core/index.mjs'

const [out = '/tmp/out'] = process.argv.slice(2), HERE = import.meta.dirname
const say = (line: string) => process.stdout.write(`${line}\n`)
await mkdir(out, { recursive: true })

const { outputFiles: [bundle] } = await build({ entryPoints: [join(HERE, 'open.ts')], bundle: true, format: 'iife', write: false, target: 'es2024' })
const BOARD = 'http://board.test', ELSEWHERE = 'http://elsewhere.test', NONCE = 'n0nce'
// As lib/server/server_account_console.ml sends it, and as tools/design/src/compose.ts writes it into every page.
const POLICY = `default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; script-src-attr 'none'; style-src 'self' 'nonce-${NONCE}'; style-src-attr 'unsafe-inline'; object-src 'none'; img-src 'self' data: blob:; media-src 'self' blob:; font-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src ${BOARD}/dashboard/workshop-preview-frame`
const SEALED = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'">`
const board = (isLocked: boolean) => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>board</title>${isLocked ? `<meta property="csp-nonce" nonce="${NONCE}">` : ''}<style${isLocked ? ` nonce="${NONCE}"` : ''}>body { margin: 0; background: #888 } #stage { position: relative; height: 820px; overflow: hidden }</style></head><body><div id="stage"></div><script src="/board.js"></script></body></html>`

const PLAIN = 'rgb(255, 255, 255)', POINTED = 'rgb(242, 184, 75)', MARKED = 'rgb(11, 93, 75)'
const pageWith = (seal: string) => `<!doctype html><html lang="ko"><head>${seal}<meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>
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
  section { width: 100%; height: 1200px; margin-top: 900px; padding: 24px; background: #f6f1e4 }
  body:has(#hours:target) a[href="#hours"] { background: ${MARKED} }
  @media (prefers-color-scheme: dark) { body { background: #14201b } }</style></head><body><main>
  <input id="first" autofocus aria-label="처음">
  <button id="order">예약하기</button> <button id="more">자세히</button> <label>이름 <input id="name"></label>
  <label>전화 <input id="phone" pattern="[0-9\\-]+"></label>
  <button id="opens" popovertarget="menu">메뉴</button> <ul id="menu" popover><li>호밀빵</li><li>소금빵</li></ul>
  <button id="asks" commandfor="ask" command="show-modal">취소하기</button>
  <dialog id="ask"><p>예약을 취소할까요?</p><button id="shuts" commandfor="ask" command="close">닫기</button>
    <form method="dialog"><button id="keeps">그대로 두기</button></form></dialog>
  <details id="fold"><summary id="unfolds">언제 굽나요</summary><p>매일 아침 7시</p></details>
  <a id="orders" href="/orders">주문 보기</a> <a id="shop" href="${ELSEWHERE}/shop" target="_self">가게</a> <a id="whole" href="${ELSEWHERE}/whole" target="_top">전체</a>
  <a id="place" href="#hours">영업시간</a>
  <svg width="120" height="44"><a id="drawn" href="#hours"><rect width="120" height="44" fill="#cccccc"/></a></svg>
  <svg width="120" height="44"><a id="map" href="${ELSEWHERE}/map"><rect width="120" height="44" fill="#bbbbbb"/></a></svg>
  <form action="${ELSEWHERE}/send" method="post" target="_self"><label>인원 <input id="guests" name="guests" required></label> <button id="sends">보내기</button></form>
  <form action="/api/send" method="post" target="_self"><button id="posts">여기로 보내기</button></form>
  <form action="/api/find"><button id="finds">찾기</button></form>
  <form target="_self"><button id="bare">다음</button></form>
  <form action="${ELSEWHERE}/top" method="post" target="_top"><button id="tops">전체로 보내기</button></form>
  <i></i><section id="hours">화요일은 쉽니다.</section></main></body></html>`

interface Way { readonly isLocked: boolean; readonly isSealed: boolean; readonly sandbox: string; readonly isRaw: boolean }
const AS_IT_IS: Way = { isLocked: true, isSealed: true, sandbox: 'allow-same-origin allow-forms', isRaw: false }

/** The board with the page in it, and hands for it. `told` gets a line for each thing that was tried. */
async function on(browser: any, way: Way, frame: '390' | '1440', told: Map<string, string>, before = '') {
  const context = await browser.newContext({ viewport: { width: 1000, height: 820 } }), asked: string[] = [], said: string[] = []
  let isThere = false
  await context.route('**/*', async (route: any) => {
    const request = route.request(), url = new URL(request.url())
    if (isThere) { asked.push(`${request.method()} ${url.href}`); return route.fulfill({ contentType: 'text/html; charset=utf-8', body: '<!doctype html><title>elsewhere</title><p>elsewhere' }) }
    if (url.pathname === '/board.js') return route.fulfill({ contentType: 'text/javascript', body: Buffer.from(bundle!.contents) })
    return route.fulfill({ contentType: 'text/html; charset=utf-8', ...(way.isLocked ? { headers: { 'content-security-policy': POLICY } } : {}), body: board(way.isLocked) })
  })
  const page = await context.newPage()
  page.on('console', (m: any) => { if (m.type() === 'error' || m.type() === 'warning') said.push(m.text().slice(0, 220)) })
  page.on('pageerror', (e: any) => said.push(String(e).slice(0, 220)))
  // Whoever looks has set the other of the two colour schemes.
  await page.emulateMedia({ colorScheme: 'dark' })
  await page.goto(`${BOARD}/`)
  isThere = true
  const lay = (from = 0, more = '') => page.evaluate((job: any) => (window as any).open_(job), {
    html: pageWith((way.isSealed ? SEALED : '') + more), frame, width: Number(frame), scale: frame === '390' ? 0.9 : 0.65, from, sandbox: way.sandbox, isRaw: way.isRaw,
  })
  const there = (): Promise<any> => page.evaluate(() => (window as any).there())
  let last: any
  const becomes = async (isSo: (now: any) => boolean, ms = 3000): Promise<boolean> => {
    for (const end = Date.now() + ms; Date.now() < end; await page.waitForTimeout(50)) { last = await there(); if (last.lost === undefined && isSo(last)) return true }
    return false
  }
  const reach = (id: string): Promise<{ x: number; y: number }> => page.evaluate((which: string) => (window as any).reach(which), id)
  const press = async (id: string, how: { button?: string; key?: string } = {}) => {
    const { x, y } = await reach(id)
    if (how.key) await page.keyboard.down(how.key)
    await page.mouse.click(x, y, { button: how.button ?? 'left' })
    if (how.key) await page.keyboard.up(how.key)
  }
  const step = async (name: string, act: () => Promise<unknown>) => {
    // What led away before must not make the rest fail.
    if ((await there()).lost !== undefined) await lay()
    try { told.set(before + name, String(await act())) } catch (problem) { told.set(before + name, `FAILED ${String(problem).split('\n')[0]!.slice(0, 160)}`) }
  }
  /** What becomes of it after something was pressed that must lead nowhere. */
  const nowhere = async (id: string, how?: { button?: string; key?: string }): Promise<string> => {
    const were = asked.length, first = await there()
    await press(id, how)
    await page.waitForTimeout(400)
    const now = await there(), pages = context.pages().length, went = asked.slice(were)
    for (const other of context.pages()) if (other !== page) await other.close()
    return went.length === 0 && pages === 1 && now.lost === undefined && now.isSame && now.inside === first.inside && now.address === first.address && now.name === first.name
      ? 'nowhere' : `AWAY ${JSON.stringify({ went, pages, inside: now.lost ?? now.inside, address: now.address, isSame: now.isSame })}`
  }
  const look = (what: string) => page.screenshot({ path: join(out, `${what}.jpg`), type: 'jpeg', quality: 70 })
  return { page, context, asked, said, lay, there, becomes, reach, press, step, nowhere, look, last: () => last }
}

const yes = (is: boolean) => (is ? 'yes' : 'NO')

async function whole(kind: string, browser: any, frame: '390' | '1440'): Promise<Map<string, string>> {
  const told = new Map<string, string>(), at = await on(browser, AS_IT_IS, frame, told, `${frame}: `), { page, step, press, becomes, there, reach } = at
  await step('its window', async () => { const { width, height } = await at.lay(); return `${width}x${height}` })
  await step('light, for whoever has set dark', async () => yes((await there()).ground === PLAIN))
  await step('what moves goes on', async () => { const { time } = await there(); return yes(time !== null && await becomes(now => now.time > time)) })
  await step('who has the focus when it has come', async () => { const { focus, inFocus } = await there(); return `${focus} ${inFocus || '-'}` })
  await step('a pointer over a button', async () => { const { x, y } = await reach('order'); await page.mouse.move(x, y); return yes(await becomes(({ order }) => order === POINTED)) })
  await step('the same under (hover: hover)', async () => { const { x, y } = await reach('more'); await page.mouse.move(x, y); return yes(await becomes(({ more }) => more === POINTED, 1000)) })
  await step('a wheel scrolls it', async () => { await page.mouse.wheel(0, 300); return yes(await becomes(({ row }) => row > 100)) })
  await step('takes words', async () => { await press('name'); await page.keyboard.type('mina'); return yes(await becomes(({ name }) => name === 'mina')) })
  await step('a field that is left wrong says so', async () => { await press('phone'); await page.keyboard.type('no'); await page.keyboard.press('Tab'); return yes(await becomes(({ isLeft }) => isLeft)) })
  await step('popovertarget opens a menu', async () => { await press('opens'); const is = await becomes(({ menu }) => menu); await at.look(`${kind}-${frame}-menu`); return yes(is) })
  await step('Escape closes the menu', async () => { await page.keyboard.press('Escape'); return yes(await becomes(({ menu }) => !menu)) })
  for (const [way, close] of [['command="close"', () => press('shuts')], ['method="dialog"', () => press('keeps')], ['Escape', () => page.keyboard.press('Escape')]] as const) {
    await step(`command="show-modal" opens a dialog, and ${way} closes it`, async () => {
      await press('asks')
      const opens = await becomes(({ asks }) => asks)
      if (way === 'Escape') await at.look(`${kind}-${frame}-dialog`)
      await close()
      const closes = await becomes(({ asks }) => !asks, 1500)
      // It would cover all that comes after it.
      if (!closes) { await press('shuts'); await becomes(({ asks }) => !asks) }
      return `${yes(opens)} ${yes(closes)}`
    })
  }
  await step('a fold opens', async () => { await press('unfolds'); return yes(await becomes(({ folds }) => folds)) })
  await step('an empty field is told of, and gets the focus', async () => { await press('sends'); const is = await becomes(({ lacks }) => lacks === 'guests'); await page.waitForTimeout(300); await at.look(`${kind}-${frame}-empty`); return yes(is) })
  await step('and is typed into at once', async () => { await page.keyboard.type('4'); return yes(await becomes(({ guests, lacks }) => guests === '4' && lacks === null)) })
  for (const [id, what] of [
    ['sends', 'a full form to elsewhere, into its own window'], ['posts', 'a form to the board itself, into its own window'], ['finds', 'a form to the board itself'], ['bare', 'a form that names no place, into its own window'], ['tops', 'a form to elsewhere, into the whole window'],
    ['orders', 'a link to the board itself'], ['shop', 'a link to elsewhere, into its own window'], ['whole', 'a link to elsewhere, into the whole window'], ['map', 'a link of a drawing'],
  ] as const) await step(`leads: ${what}`, () => at.nowhere(id))
  // Whoever does this asks for another tab in so many words.
  await step('leads: a link to elsewhere, pressed with Control', () => at.nowhere('shop', { key: 'ControlOrMeta' }))
  await step('leads: the same with the middle button', () => at.nowhere('shop', { button: 'middle' }))
  for (const [id, what] of [['place', 'a link to a place of the page'], ['drawn', 'the same from a drawing']] as const) {
    await step(what, async () => {
      const first = await there()
      if (id === 'drawn') await at.lay().then(() => press('name')).then(() => page.keyboard.type('mina'))
      const were = at.asked.length
      await press(id)
      const goes = await becomes(({ isTarget, row }) => isTarget && row > 800), now = at.last()
      await page.waitForTimeout(400)
      const { loads, isSame, name, inside } = await there()
      return goes && loads === 1 && isSame && name === 'mina' && at.asked.length === were && now.address === first.address
        ? `goes there without loading again (${inside})` : `ELSE ${JSON.stringify({ goes, loads, isSame, name, inside, went: at.asked.slice(were), row: now?.row, isTarget: now?.isTarget })}`
    })
    await step(`${what}: the link is marked by a[href="#hours"]`, async () => yes((await there()).place === MARKED))
  }
  await step('going back after that', async () => {
    const first = await there()
    await page.evaluate(() => { history.back() })
    await page.waitForTimeout(600)
    const now = await there()
    return JSON.stringify({ inside: now.lost ?? now.inside, row: `${first.row} to ${now.row}`, isSame: now.isSame, loads: now.loads, name: now.name, board: now.address === first.address })
  })
  await step('opens at a row', async () => String((await at.lay(700)).row))
  for (const [what, from] of [['from elsewhere', `${ELSEWHERE}/far.woff2`], ['that is broken', 'data:font/woff2;base64,AAAA']] as const) {
    await step(`opens with a font ${what}`, async () => {
      const first = Date.now(), face = `<style>@font-face { font-family: Far; src: url("${from}") } body { font-family: Far, sans-serif !important }</style>`
      const came = await Promise.race([at.lay(0, face), new Promise(resolve => { setTimeout(resolve, 8000, null) })])
      return came === null ? 'IT WAITS for more than 8 s' : `yes${Date.now() - first < 3000 ? '' : `, after ${Date.now() - first} ms`}`
    })
  }
  await step('ran a script', async () => yes((await there()).title !== 'board'))
  told.set(`${frame}: asked for in all`, at.asked.length === 0 ? 'nothing' : at.asked.join(' '))
  say(`${kind} ${frame} said: ${JSON.stringify([...new Set(at.said)])}`)
  await at.context.close()
  return told
}

/** What each lock is good for: the same with one of them gone. */
async function without(kind: string, browser: any): Promise<Map<string, string>> {
  const told = new Map<string, string>()
  for (const [name, way] of [
    ['a sandbox without forms', { ...AS_IT_IS, sandbox: 'allow-same-origin' }], ['no policy of the board', { ...AS_IT_IS, isLocked: false }],
    ['no policy of the page', { ...AS_IT_IS, isSealed: false }], ['neither policy', { ...AS_IT_IS, isLocked: false, isSealed: false }],
  ] as const) {
    const at = await on(browser, way, '390', told, `${name}: `), { step, press, becomes, page } = at
    await at.lay()
    await step('method="dialog" closes a dialog', async () => {
      await press('asks')
      if (!await becomes(({ asks }) => asks)) return 'it did not open'
      await press('keeps')
      const closes = await becomes(({ asks }) => !asks, 1000)
      if (!closes) await press('shuts')
      return yes(closes)
    })
    await step('an empty field is told of', async () => { await press('sends'); return yes(await becomes(({ lacks }) => lacks === 'guests', 1000)) })
    await step('a full form to elsewhere', async () => { await press('guests'); await page.keyboard.type('4'); return at.nowhere('sends') })
    await step('a form to the board itself', () => at.nowhere('posts'))
    await step('a form that names no place', () => at.nowhere('bare'))
    say(`${kind}, ${name}, said: ${JSON.stringify([...new Set(at.said)])}`)
    await at.context.close()
  }
  // The same page in an iframe alone. That is why the board writes the links anew.
  const at = await on(browser, { ...AS_IT_IS, isRaw: true }, '390', told, 'an iframe alone: ')
  await at.lay()
  await at.step('a link to a place of the page', async () => {
    await at.press('place')
    await at.page.waitForTimeout(800)
    const now = await at.there()
    return JSON.stringify({ inside: now.lost ?? now.inside, isTarget: now.isTarget, isSame: now.isSame, loads: now.loads, went: at.asked, pages: at.context.pages().length })
  })
  await at.lay()
  await at.step('a full form into its own window', async () => {
    await at.press('guests')
    await at.page.keyboard.type('4')
    const what = await at.nowhere('sends')
    await at.look(`${kind}-alone-sent`)
    return what
  })
  await at.context.close()
  return told
}

const program = await findBrowser(undefined), columns: { readonly kind: string; readonly told: Map<string, string> }[] = []
for (const [kind, launch] of [
  ['chrome', () => chromium.launch(program ? { executablePath: program } : {})], ['firefox', () => firefox.launch()], ['webkit', () => webkit.launch()],
] as const) {
  try {
    const browser = await launch(), told = new Map<string, string>()
    say(`${kind} ${browser.version()}`)
    try {
      for (const part of [() => whole(kind, browser, '390'), () => whole(kind, browser, '1440'), () => without(kind, browser)]) {
        for (const [name, what] of await part().catch((problem: unknown) => new Map([[`a part of it: ${kind}`, String(problem).split('\n')[0]!]]))) told.set(name, what)
      }
    } finally { await browser.close() }
    columns.push({ kind: `${kind} ${browser.version()}`, told })
  } catch (problem) { say(`${kind}: ${String(problem)}`) }
}
const names = [...new Set(columns.flatMap(({ told }) => [...told.keys()]))]
const rows = [['what', ...columns.map(({ kind }) => kind)], ...names.map(name => [name, ...columns.map(({ told }) => told.get(name) ?? '-')])]
await writeFile(join(out, 'tries.tsv'), `${rows.map(row => row.join('\t')).join('\n')}\n`)
for (const [name, ...cells] of rows) say(new Set(cells).size === 1 ? `ALIKE ${name}: ${cells[0]}` : `DIFFERS ${name}: ${cells.map((cell, i) => `${columns[i]!.kind.split(' ')[0]} ${cell}`).join(' | ')}`)
