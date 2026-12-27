// What a page cannot do from inside a drawing. It draws what Keepers wrote and
// what came from elsewhere, on the machine that runs the server.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createSocket } from 'node:dgram'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setTimeout } from 'node:timers/promises'
import { promisify } from 'node:util'
import { sheetFile } from '../src/carry/sheet.ts'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import type { Draft } from '../src/protocol.ts'
import { browser, drawing, start } from './program.ts'

const run = promisify(execFile), PLENTY = 1 << 28

/** Every way out of a page that this test knows, all to addresses under `at`. */
const ways = (at: string) => `
<link rel="preconnect" href="${at}/1"><link rel="dns-prefetch" href="${at}/2"><link rel="prefetch" href="${at}/3"><link rel="preload" as="image" href="${at}/red.svg?4"><link rel="stylesheet" href="${at}/word.css"><link rel="icon" href="${at}/red.svg?5"><link rel="modulepreload" href="${at}/6"><link rel="manifest" href="${at}/7"><link rel="prerender" href="${at}/word.html">
<style>@import url("${at}/word.css?8"); @font-face{font-family:z;src:url("${at}/9")} .z{font-family:z;background:url("${at}/red.svg?10");border-image:url("${at}/red.svg?11") 30;list-style-image:url("${at}/red.svg?12");cursor:url("${at}/red.svg?13"),auto;mask-image:url("${at}/red.svg?14")} .z::after{content:url("${at}/red.svg?15")} .y{background:image-set(url("${at}/red.svg?16") 1x)}</style>
<img src="${at}/red.svg?17" width="300" height="300"><img srcset="${at}/red.svg?18 1x"><picture><source srcset="${at}/red.svg?19"><img></picture><input type="image" src="${at}/red.svg?20">
<iframe src="${at}/word.html" width="300" height="300"></iframe><iframe srcdoc="<img src='${at}/red.svg?21'><meta http-equiv=refresh content='0;url=${at}/word.html'>"></iframe><object data="${at}/word.html" width="300" height="300"></object><embed src="${at}/word.html" width="300" height="300">
<video src="${at}/22" poster="${at}/red.svg?23" autoplay></video><audio src="${at}/24" autoplay></audio><svg width="300" height="300"><image href="${at}/red.svg?25" width="300" height="300"/><use href="${at}/red.svg?26#a"/><filter id="f"><feImage href="${at}/red.svg?27"/></filter><rect filter="url(#f)" width="9" height="9"/></svg><a href="${at}/28" ping="${at}/29">x</a>
<script>document.title='ran';fetch("${at}/30");new Image().src="${at}/31";new WebSocket("${at}/32".replace('http','ws'));new RTCPeerConnection({iceServers:[{urls:"stun:"+new URL("${at}").host}]}).createDataChannel("x")</script><script src="${at}/33"></script>
<table background="${at}/red.svg?34" onclick="x" onload="new Image().src='${at}/35'"><tr><td class="z">글</td><td class="y">자</td></tr></table><form action="${at}/36"><button autofocus>x</button></form>
<meta http-equiv="refresh" content="0;url=${at}/word.html"><base href="${at}/">`

/** Counts who calls at a port, over TCP or UDP. */
async function heard() {
  let calls = 0
  const ear = createServer(socket => { calls++; socket.on('error', () => undefined); socket.end('HTTP/1.1 200 OK\r\nContent-Type: image/svg+xml\r\n\r\n') })
  await new Promise<void>(resolve => { ear.listen(0, '127.0.0.1', resolve) })
  const { port } = ear.address() as { port: number }, other = createSocket('udp4').on('message', () => { calls++ })
  await new Promise<void>(resolve => { other.bind(port, '127.0.0.1', resolve) })
  return { port, calls: () => calls, close: () => { ear.close(); other.close() } }
}

/** In ms. A call over UDP, or one of a frame, is not made at once. */
const SOON = 2000
/** Colours the frame that it runs in, and calls at a port in the two ways that a page has. */
const calling = (port: number) => `document.documentElement.style.background='#f00';new Image().src='http://127.0.0.1:${port}/';` +
  `const c=new RTCPeerConnection({iceServers:[{urls:'stun:127.0.0.1:${port}'}]});c.createDataChannel('x');c.createOffer().then(o=>c.setLocalDescription(o));void 0`

/** A page with this script in every kind of frame that can hold one. */
function framed(script: string): string {
  const page = `<p>글</p><script>${script}</script>`, picture = `<svg xmlns="http://www.w3.org/2000/svg" width="200" height="90"><script>${script}</script></svg>`
  const addresses = [`data:text/html;charset=utf-8,${encodeURIComponent(page)}`, `data:image/svg+xml,${encodeURIComponent(picture)}`]
  const from = [...addresses.map(a => `src="${a}"`), `srcdoc="${page}"`, `src="javascript:${script}"`]
  const frames = ['', 'sandbox', 'sandbox="allow-scripts"', 'sandbox="allow-scripts allow-same-origin"'].flatMap(rules => from.map(what => `<iframe width="200" height="90" ${rules} ${what}></iframe>`))
  const others = addresses.flatMap(a => [`<object width="200" height="90" data="${a}"></object>`, `<embed width="200" height="90" src="${a}">`])
  return `<!doctype html><p>안녕</p>${[...frames, ...others].join('\n')}`
}

const HERE = 'http://page.invalid/'
/** What a browser asks for by itself, when no page names an icon. */
const UNASKED = `${HERE}favicon.ico`

/** Opens a page as a person does, where scripts can run. Tells its title, and what it asks for. */
async function opened(eyes: Browser, html: string) {
  const page = await eyes.open(), asked: string[] = []
  let given = false
  page.on('Fetch.requestPaused', ({ requestId, request }) => {
    const [first, { url }] = [!given, request as { url: string }]
    given = true
    if (!first && url !== UNASKED) asked.push(url)
    void (first ? page.call('Fetch.fulfillRequest', { requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: 'text/html; charset=utf-8' }], body: Buffer.from(html).toString('base64') })
      : page.call('Fetch.failRequest', { requestId, errorReason: 'Aborted' })).catch(() => undefined)
  })
  await page.call('Emulation.setScriptExecutionDisabled', { value: false })
  await page.call('Fetch.enable', { patterns: [{ urlPattern: '*' }] })
  await page.call('Page.navigate', { url: HERE })
  await setTimeout(SOON)
  const title = await page.run(() => document.title)
  await page.close()
  return { title, asked }
}

test('a page reaches no address and no file, and runs no script', { ...drawing, timeout: 300_000 }, async t => {
  const WORD = 'never-tell-4711', secrets = await mkdtemp(join(tmpdir(), 'design-secret-')), ear = await heard()
  const RED = `<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300"><rect width="300" height="300" fill="#f00"/><text y="99">${WORD}</text></svg>`
  t.after(async () => { ear.close(); await rm(secrets, { recursive: true, force: true }) })
  await writeFile(join(secrets, 'red.svg'), RED)
  await writeFile(join(secrets, 'word.html'), `<body style="background:#f00"><h1>${WORD}</h1>`)
  await writeFile(join(secrets, 'word.css'), `body{background:#f00!important}body::after{content:"${WORD}"}`)
  const { hello, told, draft, kept, drawn } = await start(t)
  await hello()
  const foundation = await told({ ask: 'read', text: 'foundation walls\ncolour\n  red = #ff0000\nkeep area(red) <= 0%' })
  /** Draws a page, and counts the pixels of its picture that are red. */
  const draws = async (html: string, pictures: Draft['pictures'] = []) => {
    const made = await told({ ask: 'draw', draft: { ...await draft(html), foundation, order: ['red'], pictures }, frames: ['390'], brief: '' })
    return { made, red: made.bounds.find(b => b.sort === 'keep colour')!.readings[0]!.value[0] }
  }
  for (const at of [`http://127.0.0.1:${ear.port}`, `http://localhost:${ear.port}`, `file://${secrets}`]) {
    const { made, red } = await draws(`<!doctype html><html lang="ko"><head>${ways(at)}</head><body><p>안</p>${ways(at)}</body></html>`)
    const [frame] = made.frames, texts = await Promise.all([made.page, frame!.outline, frame!.heard, frame!.facts].map(async name => (await drawn.get(name))!.toString('utf8')))
    assert.ok(![...texts, JSON.stringify(made)].some(text => text.includes(WORD)), `a word of the files came through ${at}`)
    assert.ok(!texts[0]!.includes('<title>ran'), `a script ran for ${at}`)
    // The files are red all over, and nothing else on the page is.
    assert.equal(red, 0, `red was drawn through ${at}`)
  }
  assert.equal(ear.calls(), 0)
  // A page that is given the same picture shows it, so one that came through would be counted.
  const given = await draws('<img src="asset:red.svg">', [{ name: 'red.svg', type: 'image/svg+xml', bytes: await kept.put(RED) }])
  assert.ok(given.red > 0)
})

test('reads inline styles from MathML and forms with a control named style', drawing, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const page = await draw(eyes, '<!doctype html><math style="font-size: 23px"><mi>x</mi></math><form style="font-size: 19px"><input name="style"></form>')
  try {
    const styles = await page.styles()
    assert.ok(styles.some(s => s.at === 'math[style]' && s.property === 'font-size' && s.value === '23px'))
    assert.ok(styles.some(s => s.at === 'form[style]' && s.property === 'font-size' && s.value === '19px'))
  } finally {
    await page.close()
  }
})

test('a size within a drawing that is scaled is a unit of the drawing, and is not held against the names of the page', drawing, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const page = await draw(eyes, `<!doctype html><style>.letter { font-size: 104px } .month { font-size: 17px }</style>
    <svg viewBox="0 0 400 100"><text class="letter" y="90">가</text><text class="month" y="90" style="font-size: 9px">Jan</text></svg><p class="month">January</p>`)
  try {
    // The month is written on the page as well.
    assert.deepEqual((await page.styles()).filter(s => s.sort === 'size').map(s => s.value), ['17px'])
  } finally { await page.close() }
})

test('no page and no frame in it runs a script or calls anybody, and none ends the browser', { ...drawing, timeout: 300_000 }, async t => {
  const ear = await heard(), eyes = await startBrowser(browser!)
  t.after(async () => { ear.close(); await eyes.close() })
  // Nothing of this is left in a page that is drawn, and the browser does not rely on that.
  const page = await draw(eyes, `${framed(calling(ear.port))}${ways(`http://127.0.0.1:${ear.port}`)}`), { palette } = await page.see({ width: 390, height: 844, fixed: false, dark: false })
  await setTimeout(SOON)
  await page.close()
  assert.ok(!palette.some(p => p.hex === '#ff0000'), 'a script ran and coloured its frame')
  assert.equal(ear.calls(), 0)
})

test('whoever opens a page that left sees it run nothing and ask for nothing', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!), at = 'http://127.0.0.1:9'
  t.after(() => eyes.close())
  const html = `<title>느린빵</title>${ways(at)}${framed(calling(9))}`, sealed = compose({ html, lang: 'ko', css: '', parts: [], assets: new Map() }).leaving('')
  assert.deepEqual(await opened(eyes, sealed), { title: '느린빵', asked: [] })
  // The page of a release that has its files beside it asks for those alone, and here it has none.
  const { page: beside } = sheetFile({ sheet: html, lang: 'ko', parts: [], components: new Map(), styles: [], scripts: [], address: () => undefined })
  assert.deepEqual(await opened(eyes, beside), { title: '느린빵', asked: [] })
  // The same page asks and runs without its rule, so this would show.
  const { title, asked } = await opened(eyes, html)
  assert.equal(title, 'ran')
  assert.ok(asked.length > 0)
})

test('the browser runs in its sandbox and gets nothing of what the server was given', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft, pid } = await start(t, undefined, { ...process.env, GIVEN_TO_THE_SERVER: 'never-tell-4711' })
  await hello()
  await told({ ask: 'draw', draft: await draft('<p>안녕'), frames: ['390'], brief: '' })
  const rows = (await run('ps', ['-axwwo', 'pid=,ppid=,command='], { maxBuffer: PLENTY })).stdout.split('\n').flatMap(row => { const m = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(row); return m ? [{ pid: Number(m[1]), of: Number(m[2]), command: m[3]! }] : [] })
  const under = (one: number): typeof rows => rows.filter(r => r.of === one).flatMap(r => [r, ...under(r.pid)])
  const programs = under(pid), browser = programs.filter(p => p.of === pid), pages = programs.filter(p => p.command.includes('--type=renderer'))
  assert.ok(pages.length > 0)
  for (const { command } of programs) assert.doesNotMatch(command, /--no-sandbox|--disable-setuid-sandbox|--disable-seccomp/)
  for (const { pid: page, command } of pages) {
    if (process.platform === 'linux') assert.match(await readFile(`/proc/${page}/status`, 'utf8'), /^Seccomp:\s+2$/m)
    // On macOS the process that draws is handed the pipe to its sandbox when it starts.
    else assert.match(command, /--seatbelt-client=\d+/)
  }
  // The others have what this one gives them, and Linux lets nobody read it of a page.
  assert.equal(browser.length, 1)
  for (const { pid: program } of browser) {
    const given = process.platform === 'linux' ? await readFile(`/proc/${program}/environ`, 'utf8') : (await run('ps', ['-Eww', '-o', 'command=', '-p', String(program)], { maxBuffer: PLENTY })).stdout
    assert.match(given, /HOME=/)
    assert.doesNotMatch(given, /GIVEN_TO_THE_SERVER/)
  }
})
