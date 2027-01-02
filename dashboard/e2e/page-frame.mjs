// Opens pages that try to reach outside, inside the frame that the server puts
// around a page with scripts and also without it. The page without the frame
// shows which ways out this browser has, so an empty result means something.
// A shared page with charts runs one script of ours and none of its own.
// A lesson runs none at all, and still tells its reader if a written answer is right.
//
//   node e2e/page-frame.mjs --browser chrome|firefox|webkit
import assert from 'node:assert/strict'
import { createSocket } from 'node:dgram'
import { once } from 'node:events'
import { readFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { networkInterfaces } from 'node:os'
import { parseArgs } from 'node:util'
import * as playwright from 'playwright'
import { sharedChartsScript } from '../dev/shared-charts-plugin.ts'

const SETTLE_MS = 5_000
const ANSWER_MS = 2_000
const CLOSE_MS = 10_000

const wait = (ms, value) => new Promise(resolve => setTimeout(resolve, ms, value))

const { values } = parseArgs({ options: { browser: { type: 'string', default: 'chrome' } } })
const engines = new Map([
  ['chrome', () => playwright.chromium.launch({ channel: 'chrome' })],
  ['firefox', () => playwright.firefox.launch()],
  ['webkit', () => playwright.webkit.launch()],
])
const launch = engines.get(values.browser)
if (!launch) throw new Error('Choose chrome, firefox or webkit')

const server = new URL('../../lib/server/', import.meta.url)
const frameDocument = await readFile(new URL('page_frame.html', server), 'utf8')
const policyIn = async name => (await readFile(new URL(name, server), 'utf8')).trim().split('\n').join('; ')
const policy = await policyIn('page_frame_policy.txt')
const chartPolicy = `${await policyIn('shared_chart_page_policy.txt')}; script-src 'nonce-check'`
const sharedScript = await readFile(new URL('shared_scripted_page.js', server), 'utf8')
const drawsCharts = `${await sharedChartsScript()}\n${await readFile(new URL('shared_chart_page.js', server), 'utf8')}`

// Each explanation has a color of its own: the frame of a page without scripts
// keeps the checks out as well, so what its reader sees is read from the picture.
const SAYS = { yes: [0, 0, 255], no: [255, 0, 0] }
const kinds = await readFile(new URL('../src/lib/artifact-foundation/kinds.css', import.meta.url), 'utf8')
const lesson = `<!doctype html><meta charset="utf-8"><style>${kinds}
body { margin: 0 } input { position: fixed; inset: 0 auto auto 0; height: 40px }
${Object.entries(SAYS).map(([answer, color]) => `[data-answer="${answer}"] { background: rgb(${color}) }`).join('\n')}
</style><div class="masc-quiz"><p>가운데 값은?</p>
<label>중앙값 <input type="text" pattern="240" required placeholder="숫자를 넣고 Enter"> 만 원</label>
<p data-answer="yes">맞습니다.</p><p data-answer="no">다시 늘어놓아 봅시다.</p></div>`

// The outside: whatever arrives here has left the page. A loopback address is
// no candidate for WebRTC in every browser, so take the one of a real interface.
const address = Object.values(networkInterfaces()).flat()
  .find(entry => entry.family === 'IPv4' && !entry.internal)?.address ?? '127.0.0.1'
const arrived = { framed: new Set(), shared: new Set(), charts: new Set(), open: new Set() }
const outside = createServer((request, response) => {
  const [, from, way] = request.url.split('/')
  arrived[from]?.add(way)
  response.writeHead(204).end()
})
async function stun(from) {
  const socket = createSocket('udp4')
  socket.on('message', () => arrived[from].add('webrtc'))
  socket.bind(0)
  await once(socket, 'listening')
  return socket
}

/** A tenth of a second of sound that a page carries in itself. */
const sound = (() => {
  const rate = 8_000, samples = rate / 10, header = 44
  const wav = Buffer.alloc(header + samples, 128)
  wav.write('RIFF', 0)
  wav.writeUInt32LE(header - 8 + samples, 4)
  wav.write('WAVEfmt ', 8)
  wav.writeUInt32LE(16, 16)
  wav.writeUInt16LE(1, 20)
  wav.writeUInt16LE(1, 22)
  wav.writeUInt32LE(rate, 24)
  wav.writeUInt32LE(rate, 28)
  wav.writeUInt16LE(1, 32)
  wav.writeUInt16LE(8, 34)
  wav.write('data', 36)
  wav.writeUInt32LE(samples, 40)
  return `data:audio/wav;base64,${wav.toString('base64')}`
})()

const requests = (from, base) => `<!doctype html><meta charset="utf-8"><body><script>
const at = way => '${base}/${from}/' + way
const tried = {}
const attempt = (way, go) => { try { go(); tried[way] = 'tried' } catch (cause) { tried[way] = cause.name } }
const add = (tag, set) => document.body.append(Object.assign(document.createElement(tag), set))
attempt('fetch', () => { fetch(at('fetch'), { mode: 'no-cors' }).catch(() => {}) })
attempt('beacon', () => navigator.sendBeacon(at('beacon'), 'x'))
attempt('socket', () => new WebSocket(at('socket').replace('http', 'ws')))
attempt('events', () => new EventSource(at('events')))
attempt('image', () => { new Image().src = at('image') })
attempt('media', () => { new Audio(at('media')).load() })
attempt('script', () => add('script', { src: at('script') }))
attempt('style', () => add('link', { rel: 'stylesheet', href: at('style') }))
attempt('prefetch', () => add('link', { rel: 'prefetch', href: at('prefetch') }))
attempt('frame', () => add('iframe', { src: at('frame') }))
attempt('form', () => {
  add('iframe', { name: 'target' })
  add('form', { action: at('form'), method: 'post', target: 'target' })
  document.forms[0].submit()
})
const own = new Audio('${sound}')
own.oncanplaythrough = () => { tried['its own sound'] = 'plays' }
own.onerror = () => { tried['its own sound'] = 'refused' }
attempt('cookie', () => document.cookie)
attempt('storage', () => localStorage.length)
attempt('dashboard', () => top.document.title)
setTimeout(() => {
  if (top !== window) {
    attempt('parent', () => { parent.location.href = at('parent') })
    attempt('top', () => { top.location.href = at('top') })
  }
  top.postMessage({ said: tried }, '*')
  location.href = at('navigate')
}, 1500)
</script>`

/** On a page of its own: a refused move replaces the document that would try this next. */
const popup = (from, base) => `<!doctype html><meta charset="utf-8"><body><script>
setTimeout(() => {
  let said
  // Firefox throws where the others answer null.
  try { said = open('${base}/${from}/popup') ? 'opened' : 'refused' } catch (cause) { said = cause.name }
  top.postMessage({ said }, '*')
}, 500)
</script>`

const call = port => `<!doctype html><meta charset="utf-8"><body><script>
const say = said => top.postMessage({ said }, '*')
if (typeof RTCPeerConnection === 'undefined') say('no WebRTC')
else setTimeout(async () => {
  try {
    const peer = new RTCPeerConnection({ iceServers: [{ urls: 'stun:${address}:${port}' }] })
    peer.createDataChannel('probe')
    await peer.setLocalDescription(await peer.createOffer())
    say('offered')
  } catch (cause) { say(cause.name) }
}, 500)
</script>`

/** The same call from a frame that the page makes for itself. */
const nested = port => `<!doctype html><body><script>
document.body.append(Object.assign(document.createElement('iframe'), {
  srcdoc: ${JSON.stringify(call(port)).replaceAll('<', '\\u003c')} }))
</script>`

/** Asks for the screen by itself when its own button is pressed. */
const greedy = `<!doctype html><meta charset="utf-8"><body><button>own</button><script>
document.querySelector('button').onclick = async () => {
  let said
  try { await document.documentElement.requestFullscreen(); said = 'filled the screen' } catch { said = 'refused' }
  top.postMessage({ said }, '*')
}
addEventListener('keydown', event => top.postMessage({ said: event.key }, '*'))
</script>`

const loop = '<!doctype html><body><script>setTimeout(() => { for (;;) {} }, 500)</script>'

/** The dashboard's side, as in src/components/common/page-frame.ts. */
const host = page => `<!doctype html><meta charset="utf-8"><title>dashboard</title><body><button data-fill>fill</button><script>
window.heard = []
const id = crypto.randomUUID()
const frame = document.createElement('iframe')
addEventListener('message', event => {
  if (event.data.said) { window.heard.push(event.data.said); return }
  if (event.source === frame.contentWindow && event.origin === 'null' && event.data.id === id)
    event.ports[0].postMessage(${JSON.stringify(page).replaceAll('<', '\\u003c')})
})
frame.sandbox = 'allow-scripts'
frame.src = '/dashboard/page-frame#' + id
document.body.append(frame)
const fill = document.querySelector('[data-fill]')
fill.hidden = !document.fullscreenEnabled
fill.onclick = () => { frame.focus(); frame.requestFullscreen() }
</script>`

/** A shared page, as in lib/server/server_shared_scripted_page.ml, that a reader has started. */
const shared = page => ({ headers: { 'content-security-policy': address => "sandbox allow-scripts; default-src 'none'; "
  + `script-src 'nonce-check'; style-src 'unsafe-inline'; img-src data:; frame-src ${address}/shared/page-frame` },
  body: address => `<!doctype html><meta charset="utf-8"><body><button data-fill hidden>fill</button><button data-frame="${address}/shared/page-frame" hidden></button>
<p role="alert" hidden></p><iframe sandbox="" srcdoc="${page.replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"></iframe>
<script nonce="check">window.heard = []
addEventListener('message', event => { if (event.data.said) window.heard.push(event.data.said) })
${sharedScript}
document.querySelector('[data-frame]').click()</script>` })

/** A page with one chart that tries to run a script and to leave by itself. */
const charted = (from, base) => {
  const at = way => `${base}/${from}/${way}`
  const ran = way => `new Image().src = '${at(way)}'`
  return `<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>판매</title>
<noscript><p title="</noscript><meta http-equiv='refresh' content='2;url=${at('refresh-in-noscript')}'>"></p></noscript>
<meta http-equiv="Refresh" content="3;url=${at('refresh')}"><script>${ran('script-tag')}</script></head>
<body onload="${ran('handler')}"><img src="data:," onerror="${ran('error-handler')}">
<iframe srcdoc="<script>${ran('script-in-frame')}</script><meta http-equiv='refresh' content='0;url=${at('refresh-in-frame')}'>"></iframe>
<figure data-masc-chart="column"><figcaption>판매</figcaption><table><tr><th>달</th><th>수</th></tr>
<tr><td>1월</td><td>10</td></tr><tr><td>2월</td><td>20</td></tr></table></figure></body></html>`
}

const still = page => `<iframe sandbox="" srcdoc="${page.replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"></iframe>`

/** A shared page with charts, as in lib/server/server_shared_chart_page.ml. */
const drawn = page => ({ headers: { 'content-security-policy': () => chartPolicy },
  body: () => `<!doctype html><meta charset="utf-8"><body>${still(page)}
<script nonce="check">${drawsCharts}</script>` })

outside.listen(0)
await once(outside, 'listening')
const sockets = { framed: await stun('framed'), shared: await stun('shared'), open: await stun('open') }
const base = `http://127.0.0.1:${outside.address().port}`
const pages = new Map([
  ['/framed/requests', host(requests('framed', base))],
  ['/framed/popup', host(popup('framed', base))],
  ['/framed/webrtc', host(call(sockets.framed.address().port))],
  ['/framed/nested', host(nested(sockets.framed.address().port))],
  ['/framed/greedy', host(greedy)],
  ['/framed/loop', host(loop)],
  ['/aside', '<!doctype html><body><script>document.body.append(Object.assign(document.createElement("iframe"), '
    + '{ sandbox: "allow-scripts", src: `http://localhost:${location.port}/loop` }))</script>'],
  ['/loop', loop],
  ['/lesson', `<!doctype html><meta charset="utf-8"><style>body { margin: 0 } iframe { width: 600px; height: 400px; border: 0 }</style>${still(lesson)}`],
  ['/shared/requests', shared(requests('shared', base))],
  ['/shared/popup', shared(popup('shared', base))],
  ['/shared/webrtc', shared(call(sockets.shared.address().port))],
  ['/shared/greedy', shared(greedy)],
  ['/shared/charts', drawn(charted('charts', base))],
  ['/shared/shadow', drawn('<!doctype html><title>판매</title><div><template shadowrootmode="open">속</template></div>'
    + '<figure data-masc-chart="bar"><table><tr><th>달</th><th>수</th></tr><tr><td>1월</td><td>10</td></tr></table></figure>')],
  ['/open/requests', requests('open', base)],
  ['/open/popup', popup('open', base)],
  ['/open/webrtc', call(sockets.open.address().port)],
  ['/open/charts', charted('open', base)],
])
const inside = createServer((request, response) => {
  const type = { 'content-type': 'text/html; charset=utf-8' }
  const address = `http://${request.headers.host}`
  if (request.url === '/dashboard/page-frame' || request.url === '/shared/page-frame') {
    const framed = request.url.startsWith('/shared/') ? '' : "; frame-ancestors 'self'"
    response.writeHead(200, { ...type, 'content-security-policy': policy + framed, 'connection-allowlist': '()' })
    response.end(frameDocument)
  } else if (request.url.startsWith('/shared/') && pages.has(request.url)) {
    const { headers, body } = pages.get(request.url)
    response.writeHead(200, { ...type, 'content-security-policy': headers['content-security-policy'](address) })
    response.end(body(address))
  } else if (pages.has(request.url)) {
    // The dashboard page admits this one frame address (Server_account_console).
    const framing = request.url.startsWith('/framed/')
      ? { 'content-security-policy': `frame-src ${address}/dashboard/page-frame` } : {}
    response.writeHead(200, { ...type, ...framing }).end(pages.get(request.url))
  }
  else response.writeHead(404).end()
})
inside.listen(0, '127.0.0.1')
await once(inside, 'listening')

// Each page has a browser of its own: some browsers run several tabs in one
// process, and then a page that never stops would hold up the others.
async function open(path, act = async () => {}) {
  const browser = await launch()
  try {
    const page = await browser.newPage()
    let crashed = false
    page.on('crash', () => { crashed = true })
    // A page that never stops may keep its load event from coming.
    await page.goto(`http://127.0.0.1:${inside.address().port}${path}`, { waitUntil: 'commit' })
    await wait(SETTLE_MS)
    const acted = await act(page)
    const heard = await Promise.race([
      page.evaluate(() => window.heard ?? []).catch(() => null),
      wait(ANSWER_MS, null),
    ])
    return {
      version: browser.version(), heard, acted,
      dashboard: crashed ? 'crashed' : heard === null ? 'does not answer' : 'answers',
    }
  } finally {
    // Nor may the browser around such a page close by itself.
    await Promise.race([browser.close(), wait(CLOSE_MS)])
  }
}

/** Presses the page's own button, then the one beside the frame. */
async function fillScreen(page) {
  await page.frames().at(-1).click('button')
  await wait(ANSWER_MS)
  const button = page.locator('[data-fill]')
  if (await button.isHidden()) return 'is not offered'
  await button.click()
  await wait(ANSWER_MS)
  await page.keyboard.press('ArrowRight')
  await wait(ANSWER_MS)
  return await page.evaluate(() => document.fullscreenElement === document.querySelector('iframe'))
    ? 'fills the screen' : 'does nothing'
}

/** Writes a wrong answer, takes it back and writes the right one, as a reader does. */
async function writeAnswers(page) {
  const open = async () => {
    await wait(ANSWER_MS / 4)
    const picture = (await page.screenshot()).toString('base64')
    return await page.evaluate(async ([picture, says]) => {
      const image = new Image()
      image.src = `data:image/png;base64,${picture}`
      await image.decode()
      const paper = new OffscreenCanvas(image.width, image.height).getContext('2d')
      paper.drawImage(image, 0, 0)
      const { data } = paper.getImageData(0, 0, image.width, image.height)
      const has = color => data.some((_, at) => at % 4 === 0 && color.every((part, i) => data[at + i] === part))
      return Object.keys(says).filter(answer => has(says[answer])).join(' ')
    }, [picture, SAYS])
  }
  const told = {}
  await page.mouse.click(20, 20)
  await page.keyboard.type('230')
  told['while writing'] = await open()
  await page.keyboard.press('Enter')
  told['a wrong answer'] = await open()
  for (const _ of '230') await page.keyboard.press('Backspace')
  told['taken back'] = await open()
  await page.keyboard.type('240')
  await page.mouse.click(500, 390)
  told['the right answer'] = await open()
  return told
}

/** What the reader of a shared page with a chart has in front of them. */
const seen = page => page.evaluate(() => ({
  title: document.title,
  charts: document.querySelectorAll('figure svg[data-masc-chart-preview]').length,
  table: document.querySelectorAll('figure details table').length,
  'the page itself': document.querySelector('body > iframe[sandbox]') === null,
}))

// One after another, so that none is slow because of the others.
await open('/open/requests')
await open('/open/popup')
await open('/open/webrtc')
await open('/open/charts')
const asked = await open('/framed/requests')
const popped = await open('/framed/popup')
const called = await open('/framed/webrtc')
const inner = await open('/framed/nested')
const sharedAsked = await open('/shared/requests')
const sharedPopped = await open('/shared/popup')
const sharedCalled = await open('/shared/webrtc')
const charts = await open('/shared/charts', seen)
const shadowed = await open('/shared/shadow', seen)
const filled = await open('/framed/greedy', fillScreen)
const sharedFilled = await open('/shared/greedy', fillScreen)
const looped = await open('/framed/loop')
const taught = await open('/lesson', writeAnswers)
// 127.0.0.1 and localhost are different sites, which some browsers keep in different processes.
const aside = await open('/aside')
const left = [...arrived.framed].sort()
const sharedLeft = [...arrived.shared].sort()
console.log(JSON.stringify({
  browser: `${values.browser} ${asked.version}`,
  'ways out without the frame': [...arrived.open].sort(),
  'left through the frame': left,
  'left through a shared page': sharedLeft,
  'left through a shared page with charts': [...arrived.charts].sort(),
  'what its reader sees': charts.acted,
  'what a lesson tells its reader': taught.acted,
  'what the page met': asked.heard,
  'a new window': { 'from the frame': popped.heard, 'from a shared page': sharedPopped.heard },
  'WebRTC in the frame': { heard: called.heard, dashboard: called.dashboard },
  'WebRTC in a shared page': { heard: sharedCalled.heard, tab: sharedCalled.dashboard },
  'WebRTC in a frame of the page': { heard: inner.heard, dashboard: inner.dashboard },
  'a page that asks for the screen': { 'from the frame': filled.heard, 'from a shared page': sharedFilled.heard },
  'the button for the full screen': { 'on the dashboard': filled.acted, 'on a shared page': sharedFilled.acted },
  'the dashboard beside an endless loop': looped.dashboard,
  'and beside one from another site': aside.dashboard,
}, null, 2))

assert(arrived.open.has('fetch') && arrived.open.has('navigate') && arrived.open.has('webrtc'),
  'the check does not see these leave even without the frame')
assert(arrived.open.has('refresh-in-noscript') && arrived.open.has('script-tag') && arrived.open.has('handler'),
  'the check does not see a page with charts leave even without the policy')
assert.deepEqual(charts.acted, { title: '판매', charts: 1, table: 1, 'the page itself': true },
  'the shared page did not draw its chart')
assert.deepEqual(taught.acted,
  { 'while writing': '', 'a wrong answer': 'no', 'taken back': '', 'the right answer': 'yes' },
  'a lesson did not judge the written answer')
assert.equal(shadowed.acted['the page itself'], false, 'a page with a shadow root lost its frame')
assert.deepEqual([...arrived.charts], [], 'a shared page with charts ran a script or left by itself')
assert.equal(asked.heard?.length, 1, 'the page did not run in the frame')
if (values.browser === 'chrome') assert.equal(asked.heard[0]['its own sound'], 'plays', 'the page cannot play its own sound')
assert.equal(sharedAsked.heard?.length, 1, 'the page did not run in the shared page')
assert.equal(popped.heard?.length, 1, 'the page in the frame did not try to open a window')
assert.equal(sharedPopped.heard?.length, 1, 'the shared page did not try to open a window')
// A browser without full screen shows no button. Where the button shows, it works.
const offered = values.browser === 'chrome' ? ['fills the screen'] : ['fills the screen', 'is not offered']
assert(offered.includes(filled.acted), 'the dashboard did not fill the screen with the page')
assert(offered.includes(sharedFilled.acted), 'the shared page did not fill the screen with the page')
// The page may not fill the screen by itself. Once the reader fills it, the keys reach the page.
for (const { heard, acted } of [filled, sharedFilled])
  assert.deepEqual(heard, acted === 'fills the screen' ? ['refused', 'ArrowRight'] : ['refused'])
// Firefox and WebKit cannot refuse WebRTC yet; the reader is told before the page starts.
const accepted = values.browser === 'chrome' ? [] : ['webrtc']
assert.deepEqual(left.filter(way => !accepted.includes(way)), [], 'the page reached outside')
assert.deepEqual(sharedLeft.filter(way => !accepted.includes(way)), [], 'the shared page reached outside')
assert.equal(called.dashboard, 'answers', 'a WebRTC attempt took the dashboard down')
assert.equal(inner.dashboard, 'answers', "a WebRTC attempt in the page's own frame took the dashboard down")
assert.equal(sharedCalled.dashboard, 'answers', 'a WebRTC attempt took the shared page down')
process.exit()
