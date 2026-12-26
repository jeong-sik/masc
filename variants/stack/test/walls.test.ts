// What a page cannot do from inside a drawing. It draws what Keepers wrote and
// what came from elsewhere, on the machine that runs the server.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { startBrowser } from '../src/eyes/browser.ts'
import { STANDALONE_CSP } from '../src/studio.ts'
import { browser, drawing, start } from './program.ts'

const run = promisify(execFile), PLENTY = 1 << 28

/** Every way out of a page that this test knows, all to addresses under `at`. */
const ways = (at: string) => `
<link rel="preconnect" href="${at}/1"><link rel="dns-prefetch" href="${at}/2"><link rel="prefetch" href="${at}/3"><link rel="preload" as="image" href="${at}/red.svg?4"><link rel="stylesheet" href="${at}/word.css"><link rel="icon" href="${at}/red.svg?5"><link rel="modulepreload" href="${at}/6"><link rel="manifest" href="${at}/7">
<style>@import url("${at}/word.css?8"); @font-face{font-family:z;src:url("${at}/9")} .z{font-family:z;background:url("${at}/red.svg?10");border-image:url("${at}/red.svg?11") 30;list-style-image:url("${at}/red.svg?12");cursor:url("${at}/red.svg?13"),auto;mask-image:url("${at}/red.svg?14")} .z::after{content:url("${at}/red.svg?15")} .y{background:image-set(url("${at}/red.svg?16") 1x)}</style>
<img src="${at}/red.svg?17" width="300" height="300"><img srcset="${at}/red.svg?18 1x"><picture><source srcset="${at}/red.svg?19"><img></picture><input type="image" src="${at}/red.svg?20">
<iframe src="${at}/word.html" width="300" height="300"></iframe><iframe srcdoc="<img src='${at}/red.svg?21'><meta http-equiv=refresh content='0;url=${at}/word.html'>"></iframe><object data="${at}/word.html" width="300" height="300"></object><embed src="${at}/word.html" width="300" height="300">
<video src="${at}/22" poster="${at}/red.svg?23" autoplay></video><audio src="${at}/24" autoplay></audio><svg width="300" height="300"><image href="${at}/red.svg?25" width="300" height="300"/><use href="${at}/red.svg?26#a"/><filter id="f"><feImage href="${at}/red.svg?27"/></filter><rect filter="url(#f)" width="9" height="9"/></svg><a href="${at}/28" ping="${at}/29">x</a>
<script>document.title='ran';fetch("${at}/30");new Image().src="${at}/31";new WebSocket("${at}/32".replace('http','ws'));new RTCPeerConnection({iceServers:[{urls:"stun:"+new URL("${at}").host}]}).createDataChannel("x")</script><script src="${at}/33"></script>
<table background="${at}/red.svg?34" onclick="x" onload="new Image().src='${at}/35'"><tr><td class="z">글</td><td class="y">자</td></tr></table><form action="${at}/36"><button autofocus>x</button></form>
<meta http-equiv="refresh" content="0;url=${at}/word.html"><base href="${at}/">`

async function heard() {
  let calls = 0
  const ear = createServer(socket => { calls++; socket.on('error', () => undefined); socket.end('HTTP/1.1 200 OK\r\nContent-Type: image/svg+xml\r\n\r\n') })
  await new Promise<void>(resolve => { ear.listen(0, '127.0.0.1', resolve) })
  return { port: (ear.address() as { port: number }).port, calls: () => calls, close: () => { ear.close() } }
}

test('a page reaches no address and no file, and runs no script', { ...drawing, timeout: 300_000 }, async t => {
  const WORD = 'never-tell-4711', secrets = await mkdtemp(join(tmpdir(), 'design-secret-')), ear = await heard()
  t.after(async () => { ear.close(); await rm(secrets, { recursive: true, force: true }) })
  await writeFile(join(secrets, 'red.svg'), `<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300"><rect width="300" height="300" fill="#f00"/><text y="99">${WORD}</text></svg>`)
  await writeFile(join(secrets, 'word.html'), `<body style="background:#f00"><h1>${WORD}</h1>`)
  await writeFile(join(secrets, 'word.css'), `body{background:#f00!important}body::after{content:"${WORD}"}`)
  const { hello, told, draft, drawn } = await start(t)
  await hello()
  const standalone = await startBrowser(browser!)
  t.after(() => standalone.close())
  for (const at of [`http://127.0.0.1:${ear.port}`, `http://localhost:${ear.port}`, `file://${secrets}`]) {
    const made = await told({ ask: 'draw', draft: await draft(`<!doctype html><html lang="ko"><head>${ways(at)}</head><body><p>안</p>${ways(at)}</body></html>`), frames: ['390'], brief: '' })
    const [frame] = made.frames, texts = await Promise.all([made.page, frame!.outline, frame!.facts].map(async name => (await drawn.get(name))!.toString('utf8')))
    const pageHtml = texts[0]!
    assert.ok(![...texts, JSON.stringify(made)].some(text => text.includes(WORD)), `a word of the files came through ${at}`)
    assert.ok(!pageHtml.includes('<title>ran'), `a script ran for ${at}`)
    assert.ok(pageHtml.includes(`<meta http-equiv="Content-Security-Policy" content="${STANDALONE_CSP}">`), 'standalone page.html must carry strict CSP meta')
    assert.doesNotMatch(pageHtml, /http-equiv\s*=\s*["']?refresh/i, 'standalone page.html must strip refresh metas')
    assert.ok(made.notes.some(n => /scripts and event handlers/.test(n)), 'notes must warn when sheet contained scripts')
    // Open the emitted standalone page.html with scripts ENABLED and no Fetch interception to prove CSP seals it.
    const page = await standalone.open()
    try {
      await page.call('Page.enable')
      const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
      const loaded = page.once('Page.loadEventFired')
      await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html: pageHtml })
      await loaded
      const title = await page.run(() => document.title)
      assert.notEqual(title, 'ran', `a script ran in standalone page.html for ${at}`)
    } finally { await page.close() }
    // The files are red all over, and nothing else on the page is.
    assert.ok(!/#f00000|#ff0000|\bred\b/i.test(made.bounds.map(b => b.readings.map(r => r.say).join()).join()), `red was drawn through ${at}`)
  }
  assert.equal(ear.calls(), 0)
})

test('the browser runs in its sandbox and gets nothing of what the server was given', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft, pid } = await start(t, undefined, { ...process.env, GIVEN_TO_THE_SERVER: 'never-tell-4711' })
  await hello()
  await told({ ask: 'draw', draft: await draft('<p>안녕'), frames: ['390'], brief: '' })
  const rows = (await run('ps', ['-axwwo', 'pid=,ppid=,command='], { maxBuffer: PLENTY })).stdout.split('\n').flatMap(row => { const m = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(row); return m ? [{ pid: Number(m[1]), of: Number(m[2]), command: m[3]! }] : [] })
  const under = (one: number): typeof rows => rows.filter(r => r.of === one).flatMap(r => [r, ...under(r.pid)])
  const programs = under(pid), pages = programs.filter(p => p.command.includes('--type=renderer'))
  assert.ok(pages.length > 0)
  for (const { command } of programs) assert.doesNotMatch(command, /--no-sandbox|--disable-setuid-sandbox|--disable-seccomp/)
  for (const { pid: page, command } of pages) {
    if (process.platform === 'linux') assert.match(await readFile(`/proc/${page}/status`, 'utf8'), /^Seccomp:\s+2$/m)
    // On macOS the process that draws is handed the pipe to its sandbox when it starts.
    else assert.match(command, /--seatbelt-client=\d+/)
  }
  for (const { pid: program } of programs) {
    const given = process.platform === 'linux' ? await readFile(`/proc/${program}/environ`, 'utf8') : (await run('ps', ['-Eww', '-o', 'command=', '-p', String(program)], { maxBuffer: PLENTY })).stdout
    assert.doesNotMatch(given, /GIVEN_TO_THE_SERVER/)
  }
})
