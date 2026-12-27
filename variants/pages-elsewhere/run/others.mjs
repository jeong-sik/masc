// node run/others.mjs OUT PACKAGES CHROME: presses through both kinds of a file, and through what a dashboard could show, in Chrome,
// Firefox and WebKit, and in Safari where there is one. What is seen is read from pictures alone. Then it holds each page of the
// three designs against itself in both files.
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdir, readdir, readFile, stat, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { platform } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'
import { readPng } from '../src/eyes/png.ts'
import { framed, scoped, SEALED } from './proto.mjs'
import { AT, AWAY, HOST, KEYS, SIZE, three } from './three.mjs'

const [, , out, packages, chrome] = process.argv, say = line => console.log(line), short = JSON.stringify
const HUNG = Symbol('hung'), within = (ms, work) => Promise.race([work, pause(ms, HUNG, { ref: false })])

// -- What is seen on a picture --
const NEAR = 42, STEP = 4, LEAST = 12
/** The key colours in the corner of a picture where all is. `across` is the width of the window in its own px. Safari writes the colours of its screen, so near is enough. */
export function seenOn(png, across = SIZE.width) {
  const { width, height, channels, data } = readPng(png), scale = width / across, counts = new Map()
  for (let y = 2; y < Math.min(SIZE.height, height / scale); y += STEP) for (let x = 2; x < Math.min(SIZE.width, across); x += STEP) {
    const at = (Math.floor(y * scale) * width + Math.floor(x * scale)) * channels
    const [key] = Object.entries(KEYS).find(([, colour]) => Math.hypot(...colour.map((part, i) => part - data[at + i])) < NEAR) ?? []
    if (key) counts.set(key, (counts.get(key) ?? 0) + 1)
  }
  return Object.keys(KEYS).filter(key => (counts.get(key) ?? 0) >= LEAST).join(' ')
}

// -- A server for the holder of the frame, and for the files --
const requests = [], files = new Map(), otherwise = join(out, 'otherwise')
let kept = 0
await mkdir(otherwise, { recursive: true })
const server = createServer((request, response) => {
  const { pathname } = new URL(request.url, 'http://host')
  requests.push(pathname)
  const [type, body] = pathname === '/dashboard/' ? ['text/html; charset=utf-8', HOST] : pathname === '/away' ? ['text/html; charset=utf-8', AWAY] : files.get(pathname) ?? []
  response.writeHead(body === undefined ? 404 : 200, { 'content-type': type ?? 'text/plain', 'cache-control': 'no-store' }).end(body)
}).listen(0, '127.0.0.1')
await once(server, 'listening')
const origin = `http://127.0.0.1:${server.address().port}`, pages = three(`${origin}/away`), folder = join(out, 'three')
await mkdir(folder, { recursive: true })
const made = { 'scoped.html': scoped(pages), 'framed.html': framed(pages), 'framed-open.html': framed(pages, { policy: `${SEALED}; frame-src 'self' about:` }) }
for (const [name, html] of Object.entries(made)) { files.set(`/files/${name}`, ['text/html; charset=utf-8', html]); await writeFile(join(folder, name), html) }
files.set('/host.js', ['text/javascript', await readFile(new URL('./host.js', import.meta.url), 'utf8')])
files.set('/docs.json', ['application/json', JSON.stringify({ relative: scoped(pages), about: scoped(pages, { base: 'about:srcdoc', outside: 'here' }), 'about-keep': scoped(pages, { base: 'about:srcdoc' }), pages: Object.fromEntries(pages.map(p => [p.id, p.html])) })])

const held = asked => `${origin}/dashboard/?${new URLSearchParams(asked)}`, disk = name => pathToFileURL(join(folder, name)).href
const LINKS = 'links', PLACE = 'a place in the page, and on from there', LACKS = 'a form that lacks something', RIGHT = 'a form that is right', OUT = 'a link outside'
/** `only` names the walks that tell something there, and `served` a way that is for a browser that opens nothing from the disk. */
const WAYS = [
  { name: 'one document, from the disk', url: disk('scoped.html'), isFile: true },
  { name: 'frames in a file, from the disk', url: disk('framed.html'), isFile: true },
  { name: 'frames in a file whose policy lets frames in, from the disk', url: disk('framed-open.html'), isFile: true, only: [LINKS, PLACE] },
  { name: 'one document, from a server', url: `${origin}/files/scoped.html`, isFile: true, served: true },
  { name: 'frames in a file, from a server', url: `${origin}/files/framed.html`, isFile: true, served: true },
  { name: 'held, srcdoc, sandbox="", about:srcdoc#', url: held({ way: 'srcdoc', sandbox: '', doc: 'about' }), only: [LINKS, LACKS, RIGHT] },
  { name: 'held, srcdoc, allow-forms, #', url: held({ way: 'srcdoc', sandbox: 'allow-forms', doc: 'relative' }), only: [LINKS, PLACE] },
  { name: 'held, srcdoc, allow-forms, about:srcdoc#', url: held({ way: 'srcdoc', sandbox: 'allow-forms', doc: 'about' }) },
  { name: 'held, srcdoc, allow-forms, links outside kept', url: held({ way: 'srcdoc', sandbox: 'allow-forms', doc: 'about-keep' }), only: [OUT] },
  { name: 'held, blob, allow-forms, #', url: held({ way: 'blob', sandbox: 'allow-forms', doc: 'relative' }) },
  { name: 'held, the pages themselves, allow-same-origin', url: held({ way: 'pages', sandbox: 'allow-same-origin' }) },
  { name: 'held, the pages themselves, allow-same-origin allow-forms', url: held({ way: 'pages', sandbox: 'allow-same-origin allow-forms' }) },
  { name: 'held, the pages themselves, no sandbox', url: held({ way: 'pages' }), only: [LINKS, RIGHT] },
]
const HISTORY = 'the way back of the browser'
/** What is done, and what is to be seen after it. */
const WALKS = [
  [LINKS, [['next', 'b top'], ['next', 'c top'], ['back', 'b top']]],
  [HISTORY, [['next', 'b top'], ['next', 'c top'], ['!history', 'b top']]],
  [PLACE, [['pay', 'a pay'], ['low', 'b top']]],
  ['Tab and Enter', [['!key Tab'], ['!key Enter', 'b top']]],
  [LACKS, [['next', 'b top'], ['go', 'b top wrong']]],
  ['Enter in it', [['next', 'b top'], ['field'], ['!key Enter', 'b top wrong']]],
  [RIGHT, [['next', 'b top'], ['field'], ['!type x'], ['go', 'c top']]],
  ['Enter in that', [['next', 'b top'], ['field'], ['!type x'], ['!key Enter', 'c top']]],
  ['a fold', [['fold', 'a top fold'], ['fold', 'a top']]],
  ['a popover', [['pop', 'a top popover'], ['plain', 'a top'], ['pop', 'a top popover'], ['next', 'b top']]],
  ['a dialog', [['ask', 'a top dialog'], ['next', 'a top dialog'], ['shut', 'a top']]],
  [OUT, [['away', 'a top']]],
  ['a link to another window', [['blank', 'b top']]],
]
const PATIENCE = 1200, result = new Map()

/** Goes one way through every walk in one browser. `drive` opens, presses, types and takes pictures. */
async function walk(browser, drive, ways) {
  const cells = result.get(browser) ?? new Map()
  result.set(browser, cells)
  for (const way of ways) {
    say(`\n== ${browser}: ${way.name}`)
    const failed = [], fine = []
    let hung = 0
    for (const [name, steps] of WALKS) {
      // The pages themselves add nothing to where the browser goes back to.
      if ((way.only && !way.only.includes(name)) || (name === HISTORY && way.url.includes('way=pages'))) continue
      if (hung > 1) { failed.push(name); continue }
      const told = []
      let good = true, end = '', last
      const work = async () => {
        await drive.open(way)
        /** Looks until it is as expected, or for as long as somebody would wait. */
        const look = async expected => { const until = performance.now() + PATIENCE; for (;;) { const saw = seenOn(last = await drive.picture(), await drive.across()); if (saw === expected || performance.now() > until) return saw; await pause(120) } }
        const first = await look('a top')
        if (first !== 'a top') { good = false; told.push(`opens as "${first}"`); return }
        const before = requests.length
        for (const [what, expected] of steps) {
          if (what.startsWith('!key ')) await drive.key(what.slice(5))
          else if (what.startsWith('!type ')) await drive.type(what.slice(6))
          else if (what === '!history') await drive.back()
          else await drive.press(...AT[what])
          if (expected === undefined) { await pause(80); continue }
          const saw = await look(expected)
          if (saw !== expected) { good = false; told.push(`after ${what} "${saw}" and not "${expected}"`); break }
        }
        end = `${await drive.end(way)}${requests.length > before ? `, asked the server for ${requests.slice(before).join()}` : ''}`
      }
      const came = await within(30_000, work().catch(problem => { good = false; told.push(`FAILED ${String(problem?.message ?? problem).split('\n')[0]}`) }))
      if (came === HUNG) { good = false; hung++; told.push('HUNG') }
      ;(good ? fine : failed).push(name)
      if (!good && last && kept++ < 80) await writeFile(join(otherwise, `${browser} ${WAYS.indexOf(way)} ${name}.png`.replace(/[^\w.]+/g, '-')), last)
      if (!good) say(`  OTHERWISE  ${name}: ${told.join('; ')}${end ? `  [${end}]` : ''}`)
      else if (end && way.url.includes('/dashboard/') && name === LINKS) say(`  [${end}]`)
    }
    say(`  as expected: ${fine.join('; ') || 'nothing'}`)
    cells.set(way.name, failed)
  }
}

// -- Browsers that Playwright starts --
const { chromium, firefox, webkit } = await import(pathToFileURL(join(packages, 'playwright-core', 'index.mjs')).href)
/** On a Mac Tab goes from field to field, and with Alt from link to link too. */
function driven(browser, isTouch, tab = 'Tab') {
  let page, context, popups = 0
  return {
    async open(way) {
      await context?.close()
      popups = 0
      context = await browser.newContext({ viewport: SIZE, ...(isTouch ? { hasTouch: true } : {}) })
      page = await context.newPage()
      context.on('page', other => { popups++; void other.close().catch(() => undefined) })
      await page.goto(way.url)
      if (!way.isFile) await page.waitForFunction(() => window.heard?.length > 0, undefined, { timeout: 5000 })
    },
    press: (x, y) => (isTouch ? page.touchscreen.tap(x, y) : page.mouse.click(x, y)),
    key: name => page.keyboard.press(name === 'Tab' ? tab : name), type: words => page.keyboard.type(words),
    back: () => page.evaluate(() => { history.back() }),
    picture: () => page.screenshot({ type: 'png' }), across: async () => SIZE.width,
    async end(way) {
      const stands = await page.evaluate(() => ({ at: location.href, length: history.length, heard: window.heard })).catch(problem => ({ at: String(problem).split('\n')[0] }))
      return `${stands.at === way.url ? 'the address is the same' : `the address is ${stands.at?.slice(-60)}`}, ${stands.length} to go back to${popups ? `, ${popups} windows opened` : ''}${stands.heard ? `, heard ${short(stands.heard)}` : ''}`
    },
    close: () => context?.close(),
  }
}

// -- Pages against themselves in both files --
const CASES = join(out, 'pages'), protos = join(out, 'protos'), designs = await readdir(CASES).catch(() => []), prepared = new Map()
await mkdir(protos, { recursive: true })
for (const design of designs) {
  const { pages: order } = JSON.parse(await readFile(new URL(`./sheets/${design}/pages.json`, import.meta.url), 'utf8'))
  const all = await Promise.all(order.map(async id => ({ id, html: await readFile(join(CASES, design, `${id}.html`), 'utf8') })))
  const both = { scoped: scoped(all), framed: framed(all) }
  for (const [kind, html] of Object.entries(both)) await writeFile(join(protos, `${design}.${kind}.html`), html)
  prepared.set(design, order)
  const kb = n => `${Math.round(n / 1024)} KB`
  say(`${design}: ${order.length} pages of ${kb(all.reduce((sum, p) => sum + p.html.length, 0))} together, in one document ${kb(both.scoped.length)}, in frames ${kb(both.framed.length)}`)
}
const APART = 24
function apart(one, other) {
  const a = readPng(one), b = readPng(other)
  if (a.width !== b.width || a.height !== b.height) return { share: 1, from: `${a.width}x${a.height} and ${b.width}x${b.height}` }
  let count = 0, top = a.height, bottom = 0
  for (let i = 0; i < a.width * a.height; i++) if ([0, 1, 2].some(c => Math.abs(a.data[i * a.channels + c] - b.data[i * b.channels + c]) > APART)) { count++; const y = Math.floor(i / a.width); top = Math.min(top, y); bottom = Math.max(bottom, y) }
  return { share: count / (a.width * a.height), from: count ? `rows ${top} to ${bottom}` : '' }
}
async function against(name, browser) {
  say(`\n== ${name}: each page against itself in the files, by the part of a screen that differs`)
  const to = join(out, 'apart', name.split(' ')[0].toLowerCase())
  await mkdir(to, { recursive: true })
  for (const size of [{ width: 390, height: 844 }, { width: 1440, height: 900 }]) for (const [design, order] of prepared) {
    const context = await browser.newContext({ viewport: size }), cells = []
    const shoot = async address => { const page = await context.newPage(), began = performance.now(); await page.goto(address); const took = performance.now() - began; await page.evaluate(() => document.fonts.ready.then(() => 0)); await pause(150); const png = await page.screenshot({ type: 'png' }); await page.close(); return { png, took } }
    for (const id of order) {
      const page = await shoot(pathToFileURL(join(CASES, design, `${id}.html`)).href), row = []
      for (const kind of ['scoped', 'framed']) {
        const file = await shoot(`${pathToFileURL(join(protos, `${design}.${kind}.html`)).href}#screen-${id}`), { share, from } = apart(page.png, file.png)
        row.push(`${kind} ${share ? `${(share * 100).toFixed(2)}% (${from})` : 'the same'}, ${Math.round(file.took)} ms`)
        if (share > 0.0005) { await writeFile(join(to, `${design}-${id}-${size.width}-${kind}.png`), file.png); await writeFile(join(to, `${design}-${id}-${size.width}-page.png`), page.png) }
      }
      cells.push(`  ${design} ${id} ${size.width}: ${row.join('; ')}`)
    }
    say(cells.join('\n'))
    await context.close()
  }
}

for (const [name, kind, more] of [['Chrome', chromium, { executablePath: chrome }], ['Firefox', firefox, {}], ['WebKit', webkit, {}]]) {
  const browser = await kind.launch(more).catch(problem => { say(`\n${name} did not start: ${String(problem).split('\n').slice(0, 3).join(' ')}`) })
  if (!browser) continue
  const called = `${name} ${browser.version()}`, tab = kind === webkit ? 'Alt+Tab' : 'Tab', mouse = driven(browser, false, tab)
  await walk(called, mouse, WAYS.filter(w => !w.served)); await mouse.close()
  if (kind !== firefox) { const touch = driven(browser, true, tab); await walk(`${called}, by touch`, touch, WAYS.filter(w => !w.only && !w.isFile)); await touch.close() }
  await against(called, browser).catch(problem => { say(`  FAILED ${problem?.stack}`) })
  await browser.close()
}

// -- Safari itself, and that of a phone, by the driver that comes with it --
async function safari(name, wants, port, ways) {
  const driver = spawn('safaridriver', ['-p', String(port)], { stdio: 'ignore' })
  const call = async (method, path, body) => {
    const answer = await fetch(`http://127.0.0.1:${port}${path}`, { method, ...(body ? { headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {}), signal: AbortSignal.timeout(240_000) }), { value } = await answer.json()
    if (!answer.ok) throw new Error(`${path}: ${value?.error} ${value?.message}`)
    return value
  }
  let at
  try {
    for (let i = 0; i < 50; i++) { if (await call('GET', '/status').then(() => true, () => false)) break; await pause(200) }
    const session = await call('POST', '/session', { capabilities: { alwaysMatch: wants } }), isTouch = wants.platformName === 'iOS'
    at = `/session/${session.sessionId}`
    const called = `${name} ${session.capabilities.browserVersion}`, run = (script, args = []) => call('POST', `${at}/execute/sync`, { script, args })
    if (!isTouch) await call('POST', `${at}/window/rect`, { x: 0, y: 0, width: 1000, height: 800 })
    const act = actions => call('POST', `${at}/actions`, { actions }), KEYED = { Tab: '\uE004', Enter: '\uE007' }, ALT = '\uE00A'
    const typed = keys => act([{ type: 'key', id: 'k', actions: [...keys].flatMap(value => [{ type: 'keyDown', value }, { type: 'keyUp', value }]) }])
    await walk(called, {
      async open(way) { await call('POST', `${at}/url`, { url: way.url }); if (!way.isFile) for (let i = 0; i < 50 && !(await run('return !!(window.heard && window.heard.length)')); i++) await pause(100) },
      press: (x, y) => act([{ type: 'pointer', id: 'p', parameters: { pointerType: isTouch ? 'touch' : 'mouse' }, actions: [{ type: 'pointerMove', duration: 0, origin: 'viewport', x, y }, { type: 'pointerDown', button: 0 }, { type: 'pause', duration: 40 }, { type: 'pointerUp', button: 0 }] }]),
      key: key => (key === 'Tab' ? act([{ type: 'key', id: 'k', actions: [{ type: 'keyDown', value: ALT }, { type: 'keyDown', value: KEYED.Tab }, { type: 'keyUp', value: KEYED.Tab }, { type: 'keyUp', value: ALT }] }]) : typed([KEYED[key]])), type: typed, back: () => call('POST', `${at}/back`, {}),
      picture: async () => Buffer.from(await call('GET', `${at}/screenshot`), 'base64'), across: () => run('return innerWidth'),
      async end(way) { const stands = await run('return { at: location.href, length: history.length, heard: window.heard }'); return `${stands.at === way.url ? 'the address is the same' : `the address is ${stands.at.slice(-60)}`}, ${stands.length} to go back to${stands.heard ? `, heard ${short(stands.heard)}` : ''}` },
    }, ways)
  } catch (problem) { say(`\n${name} went no further: ${String(problem?.message ?? problem).split('\n')[0]}`) }
  finally { if (at) await call('DELETE', at).catch(() => undefined); driver.kill() }
}
if (platform() === 'darwin') {
  const served = WAYS.filter(w => !w.url.startsWith('file:'))
  if (await within(420_000, safari('Safari', { browserName: 'safari' }, 4711, served)) === HUNG) say('Safari HUNG')
  if (await within(600_000, safari('Safari of a phone', { browserName: 'Safari', platformName: 'iOS', 'safari:useSimulator': true, 'safari:deviceType': 'iPhone' }, 4712, served.filter(w => !w.isFile))) === HUNG) say('Safari of a phone HUNG')
}

say('\n==== what went otherwise than expected, by the walk')
for (const { name } of WAYS) say(`  ${name}\n${[...result].flatMap(([browser, cells]) => (cells.has(name) ? [`      ${browser}: ${cells.get(name).join('; ') || 'nothing'}`] : [])).join('\n')}`)
await writeFile(join(out, 'others.json'), JSON.stringify([...result].map(([browser, cells]) => ({ browser, ways: Object.fromEntries(cells) })), null, 1))
server.close(); server.closeAllConnections()
for (const name of ['scoped', 'framed']) for (const design of prepared.keys()) say(`${design}.${name}.html ${(await stat(join(protos, `${design}.${name}.html`))).size} bytes`)
process.exit(0)
