// Draws pages with the engine, lays each over its own picture as the board does, and tells how far the two are the same: on
// screens that have two points (or 1.1, 1.5, 3) for a pixel by themselves, for a person who has set the opposite of what
// the frame asks for.
//
//   node run/real.ts /tmp/out            in Chrome
//   node run/real.ts /tmp/out others     in the other two, with the drawings of the first run
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { build } from 'esbuild'
import { startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { type Job, openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
// @ts-ignore It is taken out of its package a moment before.
import { chromium, firefox, webkit } from './playwright-core/index.mjs'

const [out = '/tmp/out', others] = process.argv.slice(2), HERE = import.meta.dirname, KEPT = '/tmp/zoom-drawn', LIST = join(KEPT, 'list.json')
const say = (line: string) => process.stdout.write(`${line}\n`)
const began = performance.now(), sofar = () => `${Math.round((performance.now() - began) / 1000)} s`
await mkdir(out, { recursive: true }); await mkdir(KEPT, { recursive: true })
const program = await findBrowser(undefined)
if (!program) throw new Error('there is no Chromium')

// -- What the engine draws. --

interface Shot { readonly frame: string; readonly width: number; readonly height: number; readonly picture: string }
interface One { readonly name: string; readonly special: boolean; readonly shots: readonly Shot[] }

async function drawn(): Promise<One[]> {
  if (existsSync(LIST)) return JSON.parse(await readFile(LIST, 'utf8')) as One[]
  const all: One[] = [], fonts = openFonts('/tmp/zoom-fonts'), fetcher = openFetcher(fonts), browser = await startBrowser(program!)
  try {
    const hand = openHand(browser, fonts)
    say(`the engine draws with ${browser.product}`)
    const files = [
      ...(await readdir(join(HERE, 'special'))).toSorted().map(f => ({ path: join(HERE, 'special', f), special: true })),
      // Every second page that a model wrote.
      ...(await readdir(join(HERE, 'pages'))).toSorted().filter((_, i) => (i + (i >> 2)) % 2 === 0).map(f => ({ path: join(HERE, 'pages', f), special: false })),
    ]
    for (const { path, special } of files) {
      const name = basename(path, '.html'), html = await readFile(path, 'utf8')
      const wide = name === 'poster' ? ['1080x1350'] : name === 'long' ? ['390'] : special ? ['390', '390 dark', '1440', '1440 dark'] : ['390', '1440']
      const job: Job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: wide.map(f => readFrame(f)!) }
      try {
        await fetcher.bring(wantedBy([html], new Map()))
        const made = await hand.make(job)
        await writeFile(join(KEPT, `${name}.html`), made.page)
        const shots: Shot[] = []
        for (const { seen, picture } of made.shown) {
          const file = `${name}.${nameOf(seen.frame)}.webp`.replaceAll(' ', '-')
          await writeFile(join(KEPT, file), picture)
          shots.push({ frame: nameOf(seen.frame), width: seen.whole.width, height: seen.whole.height, picture: file })
        }
        all.push({ name, special, shots })
      } catch (problem) { say(`${name} was not drawn: ${String(problem)}`) }
    }
  } finally { await browser.close() }
  await writeFile(LIST, JSON.stringify(all))
  say(`${all.length} pages drawn after ${sofar()}`)
  return all
}

// -- The page of the board, as the server gives it. --

const { outputFiles: [bundle] } = await build({ entryPoints: [join(HERE, 'near.ts')], bundle: true, format: 'iife', write: false, target: 'es2024' })
const NONCE = 'n0nce'
const POLICY = `default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; script-src-attr 'none'; style-src 'self' 'nonce-${NONCE}'; style-src-attr 'unsafe-inline'; object-src 'none'; img-src 'self' data: blob:; media-src 'self' blob:; font-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src http://board.test/dashboard/workshop-preview-frame`
const board = (locked: boolean) => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>board</title>${locked ? `<meta property="csp-nonce" nonce="${NONCE}">` : ''}<style${locked ? ` nonce="${NONCE}"` : ''}>body { margin: 0; background: #888 } #stage { position: relative }</style></head><body><div id="stage"></div><script src="/board.js"></script></body></html>`

type Asked = { html?: string; id?: string; picture?: string; shot: Omit<Shot, 'picture'>; scale: number; zoomed: boolean }
interface Told { points: number; took: number; windows: { index: number; styles: [number, number]; why: string | null; load: number; ready: number; tied: number; inside: { width: number; height: number; dots: number; tall: number; wide: number; dark: boolean; scheme: string; y: number } }[] }

/** `itself`: the screen has its points without being told to. */
async function opened(browser: any, dots: number, { locked = true, itself = false } = {}) {
  const context = await browser.newContext(itself ? { viewport: null } : { viewport: { width: 1480, height: 900 }, deviceScaleFactor: dots }), outside: string[] = [], problems: string[] = []
  await context.route('**/*', async (route: any) => {
    const url = new URL(route.request().url())
    if (url.origin !== 'http://board.test') { outside.push(url.href); return route.abort() }
    if (url.pathname === '/') return route.fulfill({ contentType: 'text/html; charset=utf-8', ...(locked ? { headers: { 'content-security-policy': POLICY } } : {}), body: board(locked) })
    if (url.pathname === '/board.js') return route.fulfill({ contentType: 'text/javascript', body: Buffer.from(bundle!.contents) })
    const file = join(KEPT, basename(decodeURIComponent(url.pathname)))
    return existsSync(file) ? route.fulfill({ contentType: file.endsWith('.webp') ? 'image/webp' : 'text/html; charset=utf-8', body: await readFile(file) }) : route.fulfill({ status: 404, body: '' })
  })
  const page = await context.newPage()
  page.on('console', (m: any) => { if (m.type() === 'error' || m.type() === 'warning') problems.push(m.text()) })
  page.on('pageerror', (e: any) => problems.push(String(e)))
  await page.goto('http://board.test/')
  const cdp = itself ? await context.newCDPSession(page) : undefined
  return {
    page, context, outside, problems,
    size: async (width: number, height: number): Promise<void> => cdp ? cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 0, mobile: false }) : page.setViewportSize({ width, height }),
    shot: async (): Promise<Buffer> => cdp ? Buffer.from((await cdp.send('Page.captureScreenshot', { format: 'png' })).data, 'base64') : page.screenshot({ type: 'png' }),
    /** Whoever looks has set the other of the two colour schemes, and less movement. */
    lay: async (asked: Asked): Promise<Told> => {
      await page.emulateMedia({ colorScheme: asked.shot.frame.endsWith(' dark') ? 'light' : 'dark', reducedMotion: 'reduce' })
      return page.evaluate((a: Asked) => (window as any).lay(a), asked)
    },
    /** A part of the screen, for somebody to look at. */
    look: async (file: string, width: number, height: number): Promise<void> => {
      const clip = { x: 0, y: 0, width, height }
      await writeFile(join(out, `${file}.jpg`), cdp ? Buffer.from((await cdp.send('Page.captureScreenshot', { format: 'jpeg', quality: 80, clip: { ...clip, scale: 1 } })).data, 'base64') : await page.screenshot({ type: 'jpeg', quality: 80, clip }))
    },
    only: (what: string): Promise<void> => page.evaluate((w: string) => (window as any).only(w), what),
  }
}

// -- How far two pictures are the same. --

const BLOCK = 24, BAD = 20, SHIFTS = [0, 1, -1, 2, -2, 3, -3, 4, -4]
interface Same { mean: number; bad: number; moved: string; first: number }
function compare(a: Pixels, b: Pixels): Same {
  const width = Math.min(a.width, b.width), height = Math.min(a.height, b.height), moves = new Map<string, number>()
  let sum = 0, blocks = 0, bad = 0, first = -1
  const off = (x0: number, y0: number, dx: number, dy: number, step: number) => {
    let d = 0, n = 0
    for (let y = y0; y < y0 + BLOCK; y += step) for (let x = x0; x < x0 + BLOCK; x += step) {
      const u = x + dx, v = y + dy
      if (x >= width || y >= height || u < 0 || v < 0 || u >= width || v >= height) continue
      const p = (y * a.width + x) * a.channels, q = (v * b.width + u) * b.channels
      d += Math.abs(a.data[p]! - b.data[q]!) + Math.abs(a.data[p + 1]! - b.data[q + 1]!) + Math.abs(a.data[p + 2]! - b.data[q + 2]!); n += 3
    }
    return n ? d / n : 0
  }
  for (let y = 0; y < height; y += BLOCK) for (let x = 0; x < width; x += BLOCK) {
    const d = off(x, y, 0, 0, 1)
    sum += d; blocks++
    if (d <= BAD) continue
    bad++
    if (first < 0) first = y
    if (bad > 400) continue
    let best = d, move = 'other'
    for (const dy of SHIFTS) for (const dx of [0, 1, -1, 2, -2]) if (dx || dy) { const o = off(x, y, dx, dy, 2); if (o < best) { best = o; move = `${dx},${dy}` } }
    if (best > d * 0.45) move = 'other'
    moves.set(move, (moves.get(move) ?? 0) + 1)
  }
  return { mean: sum / blocks, bad: (100 * bad) / blocks, moved: [...moves].sort((p, q) => q[1] - p[1]).slice(0, 3).map(([m, n]) => `${m}:${n}`).join(' '), first }
}

const rows: string[] = []
const rowOf = (cells: readonly (string | number)[]) => cells.map(c => (typeof c === 'number' ? String(Math.round(c * 100) / 100) : c)).join('\t')
const middle = (all: readonly number[]) => all.toSorted((p, q) => p - q)[all.length >> 1] ?? 0
const all = await drawn()

/** One point of the picture on one of the screen, so that the engine's own drawing is what it has to be like. */
async function same(kind: string, at: Awaited<ReturnType<typeof opened>>, dots: number, zoomed: boolean, ones: readonly One[], keep: boolean) {
  for (const { name, special, shots } of ones) for (const shot of shots) {
    const points = shot.width > 480 ? 1 : Math.max(1, Math.min(2, 16000 / shot.height)), scale = points / dots
    try {
      await at.size(Math.ceil(shot.width * scale), Math.min(8000, Math.ceil(shot.height * scale)))
      const told = await at.lay({ id: `${name}.html`, picture: shot.picture, shot, scale, zoomed }), why = told.windows.find(w => w.why !== null)?.why ?? '', inside = told.windows[0]!.inside
      let is: Same = { mean: -1, bad: -1, moved: '', first: -1 }
      if (!why) {
        await at.only('picture'); const one = await at.shot()
        await at.only('page'); const other = await at.shot()
        is = compare(readPng(one), readPng(other))
        if (keep && (special || is.bad > 1.5)) {
          const file = `${kind}-${dots}-${zoomed ? 'zoomed' : 'plain'}-${name}-${shot.frame.replaceAll(' ', '-')}`, size = [Math.ceil(shot.width * scale), Math.min(1500 / dots, Math.ceil(shot.height * scale))] as const
          await at.look(`${file}-page`, ...size); await at.only('picture'); await at.look(`${file}-picture`, ...size)
        }
      }
      rows.push(rowOf([kind, dots, zoomed ? 'zoomed' : 'plain', name, shot.frame, why || 'stands', inside.tall, shot.height, is.mean, is.bad, is.moved, is.first, told.windows.length, middle(told.windows.map(w => w.ready)), told.took, `${inside.width}x${inside.height}@${Math.round(inside.dots * 1000) / 1000}`, inside.dark ? 'dark' : 'light', inside.scheme, told.windows[0]!.styles.join('/')]))
    } catch (problem) { rows.push(rowOf([kind, dots, zoomed ? 'zoomed' : 'plain', name, shot.frame, `FAILED ${String(problem).split('\n')[0]}`])) }
  }
  say(`${kind} at ${dots}, ${zoomed ? 'zoomed' : 'plain'}: done after ${sofar()}${at.problems.length ? `; it said ${[...new Set(at.problems)].slice(0, 6).join(' | ')}` : ''}${at.outside.length ? `; it asked outside for ${at.outside.slice(0, 5).join(' ')}` : ''}`)
  at.problems.length = 0
}
const HEAD = ['browser', 'dots', 'way', 'page', 'frame', 'stands', 'tall here', 'tall on the picture', 'mean off', '% of blocks off', 'moved', 'first row off', 'windows', 'ms a window', 'ms all', 'inside', 'the system says', 'scheme', 'styles/sheets'].join('\t')
const kept = (name: string) => writeFile(join(out, name), `${HEAD}\n${rows.join('\n')}\n`)
const special = all.filter(o => o.special)

/** What came of each way on each screen, in a line. */
function inShort(): void {
  const cells = rows.map(r => r.split('\t'))
  for (const [key, these] of Map.groupBy(cells, r => r.slice(0, 3).join(' '))) {
    const stands = these.filter(r => r[5] === 'stands'), off = stands.map(r => Number(r[9])).toSorted((p, q) => p - q)
    const why = Map.groupBy(these.filter(r => r[5] !== 'stands'), r => r[5]!.replace(/^it is .*/, 'height').replace(/^its window .*/, 'window'))
    say(`IN SHORT ${key}: ${stands.length} of ${these.length} stand; blocks off, the middle ${middle(off)}%, nine of ten under ${off[Math.floor(off.length * 0.9)] ?? 0}%, the most ${off.at(-1) ?? 0}%; ${middle(stands.map(r => Number(r[13])))} ms a window`)
    for (const [what, which] of why) say(`   not, ${what}: ${which.map(r => `${r[3]} ${r[4]}${what === 'height' ? ` ${r[6]}/${r[7]}` : ''}`).join(', ')}`)
    const far = stands.filter(r => Number(r[9]) > 5)
    if (far.length) say(`   far off: ${far.map(r => `${r[3]} ${r[4]} ${r[9]}%`).join(', ')}`)
  }
}

/** Whether a stage that has stopped at each draft until now can be scrolled across in the frame in which it no longer does. */
async function snaps(kind: string, browser: any): Promise<void> {
  const page = await browser.newPage()
  await page.setContent(`<!doctype html><style>
    #stage { width: 400px; height: 300px; overflow: auto } #stage[data-one] { scroll-snap-type: x mandatory; scrollbar-width: none } #stage[data-zoomed] { scroll-snap-type: none }
    #ground { position: relative; width: 400px; height: 900px } .stop { position: absolute; top: 0; bottom: 0; left: 0; width: 400px; scroll-snap-align: start; scroll-snap-stop: always }
    #sheet { width: 400px; height: 900px; background: linear-gradient(90deg, red, blue) }</style><div id="stage"><div id="ground"><i class="stop"></i><div id="sheet"></div></div></div>`)
  for (const when of ['at once', 'when it has grown']) {
    const told = await page.evaluate(async (when: string) => {
      const stage = document.getElementById('stage')!, ground = document.getElementById('ground')!, sheet = document.getElementById('sheet')!, frame = () => new Promise(requestAnimationFrame)
      const stop = document.querySelector('.stop') ?? Object.assign(document.createElement('i'), { className: 'stop' })
      delete stage.dataset.zoomed; stage.dataset.one = ''; ground.style.width = sheet.style.width = '400px'; ground.prepend(stop); stage.scrollLeft = 0
      for (let i = 0; i < 4; i++) await frame()
      const watcher = new ResizeObserver(() => { if (when !== 'at once' && stage.dataset.zoomed !== undefined) stage.scrollLeft = 60 })
      watcher.observe(sheet)
      for (let i = 0; i < 4; i++) await frame()
      delete stage.dataset.one; stage.dataset.zoomed = ''; ground.style.width = sheet.style.width = '500px'; stop.remove()
      if (when === 'at once') stage.scrollLeft = 60
      const then = stage.scrollLeft
      await frame()
      const next = stage.scrollLeft
      for (let i = 0; i < 4; i++) await frame()
      watcher.disconnect()
      return { then, next, last: stage.scrollLeft, asked: 60 }
    }, when)
    say(`SNAP ${kind}, scrolled ${when}: ${JSON.stringify(told)}`)
  }
  await page.close()
}

if (others) {
  for (const [kind, type] of [['webkit', webkit], ['firefox', firefox]] as const) {
    try {
      const browser = await type.launch()
      say(`${kind} ${browser.version()}`)
      await snaps(kind, browser).catch((problem: unknown) => say(`SNAP ${kind}: ${String(problem)}`))
      { // Whose sheet is it that the policy of the board refuses?
        const at = await opened(browser, 2)
        say(`SHEETS ${kind}: the mark of the board is ${JSON.stringify(await at.page.evaluate(() => { const meta = document.querySelector<HTMLMetaElement>('meta[property="csp-nonce"]')!; return [meta.nonce, meta.getAttribute('nonce')] }))}`)
        at.problems.length = 0
        await at.page.evaluate(() => { new DOMParser().parseFromString('<!doctype html><style>p { color: red }</style><p>', 'text/html') })
        await at.page.waitForTimeout(200)
        say(`SHEETS ${kind}: a page that is only read, and shown nowhere: ${JSON.stringify(at.problems)}`)
        for (const [what, html] of [['marked', `<!doctype html><html><head><style nonce="${NONCE}">p { color: red }</style></head><body><p>a`], ['not marked', '<!doctype html><html><head><style>p { color: red }</style></head><body><p>a']] as const) {
          at.problems.length = 0
          const colour = await at.page.evaluate(async (text: string) => {
            const frame = document.createElement('iframe')
            frame.setAttribute('sandbox', 'allow-same-origin'); frame.srcdoc = text
            const loaded = new Promise(resolve => { frame.onload = resolve })
            document.body.append(frame); await loaded
            const is = getComputedStyle(frame.contentDocument!.querySelector('p')!).color
            frame.remove()
            return is
          }, html)
          say(`SHEETS ${kind}: ${what}, in an iframe, its words are ${colour}: ${JSON.stringify(at.problems)}`)
        }
        await at.context.close()
      }
      for (const zoomed of [true, false]) { const at = await opened(browser, 2); await same(kind, at, 2, zoomed, [...special, ...all.filter(o => !o.special).slice(0, 10)], !zoomed); await at.context.close() }
      await browser.close()
    } catch (problem) { say(`${kind}: ${String(problem)}`) }
  }
  await kept('others.tsv'); inShort()
  process.exit(0)
}

// The flags that Playwright gives a browser for tests, and which an ordinary one has not.
const ignoreDefaultArgs = ['--hide-scrollbars', '--font-render-hinting=none', '--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4']
const launch = (args: string[] = []) => chromium.launch({ executablePath: program, headless: true, ignoreDefaultArgs, args })
const browser = await launch()
say(`Chrome ${browser.version()} looks`)
await snaps('chrome', browser).catch((problem: unknown) => say(`SNAP chrome: ${String(problem)}`))

{ // Locks.
  const outsideOf = 'http://outside.test', SEALED = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'">`
  const bad = `<script>parent.document.title = 'a script ran'</script><img src="x" onerror="parent.document.title = 'a handler ran'"><svg onload="parent.document.title = 'a drawing ran'"></svg>
    <img src="${outsideOf}/image.png"><link rel="stylesheet" href="${outsideOf}/sheet.css"><style>@import "${outsideOf}/import.css"; body { margin: 0; background: url(${outsideOf}/ground.png) } a, button { display: block; width: 300px; height: 60px; background: #ddd }</style>
    <a id="link" href="${outsideOf}/link">link</a><a id="new" target="_blank" href="${outsideOf}/new">new</a><a id="top" target="_top" href="${outsideOf}/top">top</a><a id="js" href="javascript:parent.document.title='a link ran'">js</a>
    <form action="${outsideOf}/form"><button id="send">send</button></form><form action="javascript:parent.document.title='a form ran'"><button id="run">run</button></form><iframe src="${outsideOf}/inner"></iframe><input autofocus>`
  for (const [what, locked, seal, refresh] of [['all locks', true, SEALED, true], ['no policy of the board', false, SEALED, true], ['the sandbox alone', false, '', false], ['the sandbox alone, and it goes elsewhere', false, '', true]] as const) {
    const at = await opened(browser, 1, { locked }), shot = { frame: '390', width: 390, height: 844 }
    await at.page.setViewportSize({ width: 390, height: 844 })
    const html = `<!doctype html><html><head>${seal}${refresh ? `<meta http-equiv="refresh" content="0;url=${outsideOf}/refresh">` : ''}</head><body>${bad}<div style="height:200px"></div></body></html>`
    const told = await at.lay({ html, shot, scale: 1, zoomed: true }).catch((e: unknown) => String(e).split('\n')[0])
    const state = () => at.page.evaluate(() => ({ title: document.title, at: (window as any).frames().map((f: HTMLIFrameElement) => { try { return f.contentWindow!.location.href } catch { return 'another origin' } }), focus: document.activeElement?.tagName }))
    const first = await state()
    for (let y = 30; y < 500; y += 30) await at.page.mouse.click(100, y)
    for (let i = 0; i < 12; i++) { await at.page.keyboard.press('Tab'); await at.page.keyboard.press('Enter') }
    await at.page.waitForTimeout(300)
    const pressed = await state(), pages = at.context.pages().length, asked = [...at.outside]
    // Nobody can do this from outside but the board itself.
    const forced = await at.page.evaluate(() => { const page = (window as any).frames()[0]?.contentDocument; for (const id of ['js', 'run', 'send', 'new', 'top']) page?.getElementById(id)?.click(); return !!page })
    await at.page.waitForTimeout(300)
    say(`LOCKS ${what}: ${JSON.stringify({ why: typeof told === 'string' ? told : told.windows[0]!.why, first, pressed, pages, asked, forced, afterForced: await state(), askedThen: at.outside, says: [...new Set(at.problems)].map(p => p.slice(0, 160)) })}`)
    await at.context.close()
  }
}

/** How many points lie between paper and ink where a row crosses the edge of a letter. */
function edges({ width, height, channels, data }: Pixels): string {
  const light = (x: number, y: number) => { const p = (y * width + x) * channels; return (data[p]! * 2 + data[p + 1]! * 5 + data[p + 2]!) / 8 }, found: number[] = []
  let low = 255, high = 0
  for (let y = 0; y < height; y += 3) for (let x = 0; x < width; x += 3) { const l = light(x, y); low = Math.min(low, l); high = Math.max(high, l) }
  const dark = low + (high - low) * 0.1, bright = high - (high - low) * 0.1
  for (let y = 0; y < height; y += 2) {
    let since = -1, was = ''
    for (let x = 0; x < width; x++) {
      const l = light(x, y), is = l <= dark ? 'ink' : l >= bright ? 'paper' : ''
      if (!is) { if (was && since < 0) since = x; continue }
      if (was && is !== was) found.push(since < 0 ? 0 : x - since)
      was = is; since = -1
    }
  }
  return `${found.length} edges, ${middle(found)} points wide in the middle, ${Math.round((100 * found.filter(f => f <= 2).length) / Math.max(1, found.length))}% of them 2 or less`
}

await browser.close()

/** A browser on a screen that has so many points for a pixel by itself, and is not told to have them. */
async function real(dots: number, look: (at: Awaited<ReturnType<typeof opened>>) => Promise<void>): Promise<void> {
  const own = await launch([`--force-device-scale-factor=${dots}`])
  try {
    const at = await opened(own, dots, { itself: true })
    say(`on such a screen devicePixelRatio is ${await at.page.evaluate(() => devicePixelRatio)}`)
    await look(at)
  } catch (problem) { say(`FAILED on ${dots}: ${String(problem)}`) } finally { await own.close(); await kept('real.tsv') }
}

await real(2, async at => {
  await same('real', at, 2, true, all, true)
  await same('real', at, 2, false, all, true)
})
await real(2, async at => { // Sharpness.
  await at.size(1200, 800)
  for (const [name, frame] of [['hero', '390'], ['hero', '1440 dark'], ['lead', '390'], ['lead', '1440']] as const) for (const scale of [0.5, 1, 4, 8]) {
    const shot = all.find(o => o.name === name)?.shots.find(s => s.frame === frame)
    if (!shot) continue
    const told = await at.lay({ id: `${name}.html`, picture: shot.picture, shot, scale, zoomed: true }), to = name === 'hero' ? 1000 : 40
    await at.page.evaluate(([x, y]: number[]) => window.scrollTo(x!, y!), [20 * scale, to * scale])
    const looks: Record<string, string> = {}
    for (const what of ['picture', 'page']) {
      await at.only(what)
      looks[what] = edges(readPng(await at.shot()))
      if (scale === 4) await at.look(`sharp-${name}-${frame.replaceAll(' ', '-')}-${what}`, 1200, 800)
    }
    say(`SHARP ${name} ${frame} at ${scale * 100}% on 2: the picture has ${looks.picture}; the page has ${looks.page}; ${told.windows.map(w => w.why ?? 'stands').join(', ')}`)
  }
})
await real(1, async at => { await same('real', at, 1, true, all, false) })
for (const dots of [1.5, 3, 1.1]) await real(dots, async at => {
  await same('real', at, dots, true, special, false)
  await same('real', at, dots, false, special, false)
})
await kept('real.tsv'); inShort()
say(`all done after ${sofar()}`)
