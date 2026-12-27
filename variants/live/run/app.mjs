// node run/app.mjs OUT SCRIPT CHROME PACKAGES: serves a small app that draws itself, opens each of its
// screens, and takes it with the script of the skill. It ends with 1 when a file holds what must not leave
// the page, when anything was asked for on the way, or when the answer keeps quiet about what is missing.
import { createServer } from 'node:http'
import { once } from 'node:events'
import { readdir, readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { png } from './png.mjs'
import { open, rested, take } from './take.mjs'

const [, , out, scriptAt, program, packages] = process.argv
const { chromium } = await import(pathToFileURL(join(packages, 'playwright-core', 'index.mjs')).href)
const script = await readFile(scriptAt, 'utf8'), site = new URL('./site/', import.meta.url)

const PASSWORD = 'slow-crust-4417', SEEN = 'shown-crust-8802', TABLE = 'token-in-the-address-3310'
/** None of these may be in a file or in an answer. */
const SECRETS = [PASSWORD, SEEN, TABLE, 'token-in-the-head-7731', 'token-in-a-field-9042', 'token-in-a-note-1187', 'token-in-an-attribute-6604', 'token-in-a-header-2093', 'address-of-a-bill-5521', 'address-of-a-map-7714']

// -- The app, as masc serves its dashboard: its files for a year, and nothing from anywhere else but one other origin. --

const loaf = (r, g, b, isSeeded) => png(640, 480, (x, y) => {
  const u = x / 640 - 0.5, v = y / 480 - 0.55, light = Math.hypot(u, v * 1.4) < 0.32 ? 1 - 1.4 * Math.hypot(u, v) : 0.3 + 0.2 * (y / 480)
  const seed = isSeeded && Math.sin(x / 7) * Math.sin(y / 5) > 0.86 ? 0.3 : 0
  return [r, g, b].map(part => part * (light + seed))
})
const icon = (colour, size) => `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 40 40"><rect x="3" y="9" width="34" height="25" rx="4" fill="${colour}"/><path d="M9 34v-9a11 11 0 0 1 22 0v9" fill="#2a2018"/></svg>`
const PICTURES = {
  '/pictures/oven.png': loaf(214, 138, 74, false), '/pictures/seeds.png': loaf(228, 196, 140, true), '/pictures/fig.png': loaf(150, 70, 96, true), '/pictures/salt.png': loaf(238, 214, 176, false),
  '/pictures/oven.svg': icon('#a34f1b', 40), '/pictures/sticker.svg': icon('#c9a227', 40),
}
const label = png(96, 60, (x, y) => ((x + y) % 24 < 12 ? [20, 90, 160] : [240, 240, 240]))
const TYPES = { css: 'text/css', js: 'text/javascript', html: 'text/html; charset=utf-8', png: 'image/png', svg: 'image/svg+xml', woff2: 'font/woff2' }
const typeOf = path => TYPES[path.split('.').at(-1)]

const calls = []
let font
const serve = async answers => {
  const server = createServer((request, response) => {
    const { pathname } = new URL(request.url, 'http://app')
    calls.push(pathname)
    answers(pathname).then(({ body, headers }) => response.writeHead(200, headers).end(body), () => response.writeHead(404, { 'cache-control': 'no-store' }).end())
  }).listen(0, '127.0.0.1')
  await once(server, 'listening')
  return { server, origin: `http://127.0.0.1:${server.address().port}` }
}
const other = await serve(async path => ({ body: path === '/label.png' ? label : await readFile(new URL(`.${path}`, site)), headers: { 'content-type': typeOf(path), 'cache-control': 'public, max-age=3600' } }))
const POLICY = `default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline' ${other.origin}; img-src 'self' data: blob: ${other.origin}; font-src 'self' data:; connect-src 'self'`
/** Under /unkept/ stands the same app, of which a browser may keep nothing. */
const UNKEPT = '/unkept'
const own = await serve(async asked => {
  const isKept = !asked.startsWith(UNKEPT), path = isKept ? asked : asked.slice(UNKEPT.length)
  if (path === '/') {
    const page = (await readFile(new URL('./index.html', site), 'utf8')).replace('@OTHER@', other.origin)
    return { body: isKept ? page : page.replace('href="/desk.css"', `href="${UNKEPT}/desk.css"`), headers: { 'content-type': TYPES.html, 'cache-control': 'no-store', 'content-security-policy': POLICY } }
  }
  const body = path.startsWith('/fonts/') ? font : PICTURES[path] ?? await readFile(new URL(`.${path}`, site))
  if (!body) throw new Error(`there is no ${path}`)
  return { body, headers: { 'content-type': typeOf(path), 'cache-control': isKept ? 'public, max-age=31536000, immutable' : 'no-store' } }
})

// -- What a person does before the page is taken. --

const blur = page => page.evaluate(() => document.activeElement?.blur())
async function fill(page) {
  await page.fill('[name=who]', '윤서')
  await page.selectOption('[name=day]', '토요일')
  await page.fill('[name=pass]', PASSWORD)
  await page.fill('[name=password-seen]', SEEN)
  await page.fill('[name=words]', '껍질이 <바삭한> 쪽으로 & "두 장" 얇게</textarea>')
  await page.check('[name=cut]')
  await page.check('[name=bag]')
  await blur(page)
}
const ELSEWHERE = [/the style sheet http:\/\/127\.0\.0\.1:\d+\/foreign\.css, which no script may read/], TYPED = [/2x what is typed into a secret field/]
const VALUED = 'a name in a style sheet, with its value of now in its place', NAMED = 'a picture that a style names'
/** Each with what its answer has to tell. */
const SCREENS = [
  { name: 'today', at: '#/today', act: async () => undefined, told: [...ELSEWHERE, /a picture of another origin/, new RegExp(NAMED)] },
  { name: 'order', at: '#/order', act: fill, told: [...ELSEWHERE, ...TYPED] },
  { name: 'asked', at: '#/order', act: async page => { await fill(page); await page.click('.form .button'); await blur(page) }, told: [...ELSEWHERE, ...TYPED] },
  { name: 'shelf', at: `#/shelf?table=${TABLE}`, act: async page => { await page.click('main .button'); await blur(page) }, told: [...ELSEWHERE, /what the shadow root of shelf-tag draws/, /what iframe draws/, new RegExp(VALUED)] },
]

const wrong = []
/** Opens a screen, takes it, and says what is not right about it. */
async function check(context, { name, at, act, told }, folder, { path = '/', text = script } = {}) {
  const page = await context.newPage(), [today] = at.slice(2).split('?')
  try {
    await page.goto(`${own.origin}${path}${at}`)
    await page.waitForSelector(`body[data-ready=${today}]`)
    await act(page)
    // A button under the pointer looks another way, and the file has no pointer.
    await page.mouse.move(0, 0)
    await rested(page)
    const before = calls.length, { html, answer, asked, isAsItWas, took, file } = await take(page, text, join(out, folder), name), since = calls.slice(before)
    const not = (isRight, words) => { if (!isRight) wrong.push(`${folder}/${name}: ${words}`) }
    not(isAsItWas, 'the live page looks another way after it was taken')
    not(!since.length, `a server was asked for ${since.join(', ')}`)
    for (const secret of SECRETS) not(!html.includes(secret) && !JSON.stringify(answer).includes(secret), `it gives away "${secret}"`)
    for (const address of asked) not(address.startsWith(own.origin) || address.startsWith('blob:'), `it asked for ${address}`)
    for (const words of told) not(words.test(answer.about), `the answer does not say ${words}`)
    not(html.includes(`<!-- ${answer.about.replace(/-(?=-)/g, '- ')} -->`), 'the file does not say what the answer says')
    not(answer.bytes === Buffer.byteLength(html), `it counts ${answer.bytes} bytes of ${Buffer.byteLength(html)}`)
    not(!/<script|<noscript|<link|<base/i.test(html), 'something that runs or loads is in it')
    console.log(`${folder}/${name}: ${took} ms, ${answer.bytes} bytes as ${file}. ${answer.about}`)
    return answer
  } catch (problem) { wrong.push(`${folder}/${name}: ${problem instanceof Error ? problem.stack : problem}`) }
  finally { await page.close() }
}
const DESK = { width: 1440, height: 900 }, PHONE = { width: 390, height: 844 }

const browser = await open(chromium, program)
console.log(`Chrome ${browser.version()}`)
for (const [size, viewport] of [['1440', DESK], ['390', PHONE]]) {
  const context = await browser.newContext({ viewport })
  for (const screen of SCREENS) await check(context, { ...screen, name: `${screen.name}-${size}` }, 'app')
  await context.close()
}
const dark = await browser.newContext({ viewport: DESK, colorScheme: 'dark' })
await check(dark, { ...SCREENS[0], name: 'today-1440-dark' }, 'app')
await dark.close()

// These are only read, and not held against a picture.
const [today, , , shelf] = SCREENS, plain = await browser.newContext({ viewport: DESK })
await check(plain, { ...today, name: 'no-room', told: [/8x a picture of another origin, out of sight or too large/] }, 'more', { text: script.replace('let room = 400000', 'let room = 0') })
await check(plain, { ...today, name: 'unkept', told: [new RegExp(`4x ${VALUED}`), new RegExp(`2x ${NAMED}`)] }, 'more', { path: `${UNKEPT}/` })
// Twice from one tab, as a Keeper does who takes a screen in two states.
const again = await plain.newPage()
await again.goto(`${own.origin}/${shelf.at}`)
await again.waitForSelector('body[data-ready=shelf]')
await rested(again)
for (const name of ['first', 'second', 'third']) await take(again, script, join(out, 'more'), name).then(({ file }) => console.log(`more/${name}: came as ${file}`), problem => wrong.push(`more/${name}: ${problem}`))
await plain.close()

const files = join(packages, 'gaegu', 'files')
font = await readFile(join(files, (await readdir(files)).find(name => name.includes('latin-400') && name.endsWith('.woff2'))))
const lettered = await browser.newContext({ viewport: DESK })
await check(lettered, { ...today, name: 'font', told: [/a font file of "?Desk Hand"?/] }, 'more')
await browser.close()
for (const { server } of [own, other]) { server.closeAllConnections(); server.close() }

for (const line of wrong) console.log(`FAILED ${line}`)
process.exitCode = wrong.length ? 1 : 0
