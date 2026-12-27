// Private WebRTC endpoints inside this browser. The receiver and request database
// are real. The service, model, microphone and outside network are not used.
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import path from 'node:path'
import { createRequire } from 'node:module'
import { pathToFileURL } from 'node:url'
import { execFileSync, spawn } from 'node:child_process'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { once } from 'node:events'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { chromium } from 'playwright'

const [enabled, disabled, caseList, publicOrigin] = process.argv.slice(2)
const shots = 'artifacts/dashboard/looks'
await mkdir(shots, { recursive: true })
// Chromium's ordinary Playwright contexts emulate a focused page even
// after switching tabs. Attach without those overrides and use real,
// disposable browser contexts for each pair of tabs.
const profile = await mkdtemp(join(tmpdir(), 'radio-call-'))
const child = spawn(chromium.executablePath(), [
  '--host-resolver-rules=MAP ' + new URL(publicOrigin).hostname + ' 127.0.0.1', '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1', '--user-data-dir=' + profile,
  '--no-first-run', '--no-default-browser-check', '--disable-background-networking', '--mute-audio',
  '--disable-dev-shm-usage', '--no-sandbox', '--lang=ko-KR', 'about:blank',
], { stdio: ['ignore', 'ignore', 'pipe'] })
const exited = once(child, 'exit')
const endpoint = new Promise((resolve, reject) => {
  createInterface({ input: child.stderr }).on('line', line => {
    if (line.startsWith('DevTools listening on ')) resolve(line.slice('DevTools listening on '.length))
  })
  exited.then(() => reject(new Error('Browser exited before startup')))
})
let browser, driver
const failures = []
const views = new WeakMap()

async function inspectSize(page) {
  const { width, height } = views.get(page)
  const size = await page.evaluate(() => [innerWidth, innerHeight])
  assert.deepEqual(size, [width, height])
  return size
}

async function capture(page, name) {
  const { dev } = views.get(page)
  const size = await inspectSize(page)
  const { data } = await dev.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false })
  const png = Buffer.from(data, 'base64')
  const actual = [png.readUInt32BE(16), png.readUInt32BE(20)]
  console.log('Capture', name, size, actual)
  assert.deepEqual(actual, size)
  await writeFile(shots + '/' + name + '.png', png)
  await inspectSize(page)
}

function endpoints() {
  if (location.protocol !== 'http:') return
  const peers = {}
  const contexts = []
  function silence() {
    const context = new AudioContext()
    const destination = context.createMediaStreamDestination()
    contexts.push({ context, destination })
    return destination.stream
  }
  const probe = window.probe = { peers, callers: [], microphones: [], sent: [], closed: [], trackEnds: [] }
  const NativePeer = window.RTCPeerConnection
  // Retain a reference to each actual caller, so a UI change alone cannot prove hangup.
  window.RTCPeerConnection = class extends NativePeer {
    constructor(...args) { super(...args); probe.callers.push(this) }
  }
  // The input is a silent track. Observe mute and termination on the actual track.
  Object.defineProperty(navigator.mediaDevices, 'getUserMedia', { value: async () => {
    const stream = silence()
    probe.microphones.push(stream.getAudioTracks()[0])
    return stream
  } })
  probe.answer = async ({ role, sdp }) => {
    const pc = new NativePeer({ iceServers: [] })
    peers[role] = { pc }
    pc.ontrack = ({ track }) => {
      peers[role].inbound = track
      track.onended = () => probe.trackEnds.push(role)
    }
    pc.ondatachannel = ({ channel }) => {
      const send = event => channel.send(JSON.stringify(event))
      peers[role].channel = channel
      peers[role].send = send
      channel.onclose = () => probe.closed.push(role)
      channel.onmessage = ({ data }) => {
        const msg = JSON.parse(data)
        probe.sent.push({ role, msg })
        if (msg.type === 'session.close') send({ type: 'session.closed', usage: { seconds: 3 } })
      }
      const start = () => {
        send({ type: 'session.started' })
        send({ type: 'session.output_transcript.delta', delta: role === 'panel' ? '두 번째 목소리입니다.' : '함께 들어 봅시다.' })
      }
      if (channel.readyState === 'open') start()
      else channel.onopen = start
    }
    await pc.setRemoteDescription({ type: 'offer', sdp })
    const stream = silence()
    pc.addTrack(stream.getAudioTracks()[0], stream)
    await pc.setLocalDescription(await pc.createAnswer())
    if (pc.iceGatheringState !== 'complete') await new Promise(resolve => {
      pc.onicegatheringstatechange = () => {
        if (pc.iceGatheringState === 'complete') resolve()
      }
    })
    return { session: { id: 'local-' + role }, transport: { type: 'webrtc', sdp: pc.localDescription.sdp } }
  }
  probe.requestDraft = () => {
    const send = event => peers.listener.send({ type: 'response.event', delegation_id: 'ask', event })
    const response = { id: 'local', usage: { total_tokens: 12 } }
    send({ type: 'response.created', response })
    send({ type: 'response.output_item.done', item: {
      type: 'function_call', call_id: 'draft', name: 'radio_request_draft',
      arguments: JSON.stringify({ query: '연습 신청', note: '직접 보냅니다' }),
    } })
    send({ type: 'response.completed', response })
  }
  probe.cleanup = async () => {
    for (const { pc } of Object.values(peers)) pc.close()
    for (const { context, destination } of contexts) {
      for (const track of destination.stream.getTracks()) track.stop()
      await context.close()
    }
  }
}

async function measure(page, width, phase, target) {
  await page.evaluate(() => document.fonts.ready)
  await page.locator('#live-' + target).scrollIntoViewIfNeeded()
  const layout = await page.evaluate(target => {
    const room = document.querySelector('#live-room')
    const control = document.querySelector('#live-' + target)
    const box = el => {
      const { left, top, width, height } = el.getBoundingClientRect()
      return { left, top, width, height }
    }
    const button = box(control)
    const hit = document.elementFromPoint(button.left + button.width / 2, button.top + button.height / 2)
    return {
      doc: document.documentElement.scrollWidth - document.documentElement.clientWidth,
      room: box(room), overflow: room.scrollWidth - room.clientWidth,
      down: room.scrollHeight - room.clientHeight,
      target, button, hit: control.contains(hit), state: room.dataset.call,
      clipped: [...room.querySelectorAll('button,textarea')].filter(el =>
        el.getClientRects().length && el.scrollWidth > el.clientWidth).map(el => el.id),
      focus: document.activeElement.id,
    }
  }, target)
  console.log('Dialog', width, phase, JSON.stringify(layout))
  await capture(page, width + '-' + phase)
  if (layout.doc || layout.overflow || layout.clipped.length || !layout.hit) failures.push([width, phase, layout])
}

async function exercise(width, height, mobile, version) {
  const { browserContextId } = await driver.send('Target.createBrowserContext', { disposeOnDetach: true })
  const context = browser.contexts()[0]
  async function openTab() {
    const received = context.waitForEvent('page')
    const { targetId } = await driver.send('Target.createTarget', { browserContextId, url: 'about:blank', background: false })
    const tab = await received
    const dev = await context.newCDPSession(tab)
    const { targetInfo } = await dev.send('Target.getTargetInfo')
    assert.equal(targetInfo.browserContextId, browserContextId)
    assert.equal(targetInfo.targetId, targetId)
    const { windowId } = await driver.send('Browser.getWindowForTarget', { targetId })
    views.set(tab, { dev, width, height })
    await tab.setViewportSize({ width, height })
    await dev.send('Emulation.setDeviceMetricsOverride', { width, height, screenWidth: width, screenHeight: height,
      deviceScaleFactor: 1, mobile })
    await dev.send('Emulation.setTouchEmulationEnabled', { enabled: mobile })
    await dev.send('Emulation.setTimezoneOverride', { timezoneId: 'Asia/Seoul' })
    await dev.send('Emulation.setLocaleOverride', { locale: 'ko_KR' })
    await tab.bringToFront()
    return { tab, windowId }
  }
  const { tab: page, windowId } = await openTab()
  const sessions = []
  const posts = []
  const pageErrors = []
  let originalReceipt
  page.setDefaultTimeout(15000)
  page.on('pageerror', err => pageErrors.push(err.message))
  await page.addInitScript(endpoints)
  await page.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (![enabled, disabled].includes(url.origin)) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname === '/live/session') {
      const offer = request.postDataJSON()
      sessions.push([url.origin === enabled, offer.channel, offer.role])
      return route.fulfill({ json: await page.evaluate(offer => window.probe.answer(offer), offer) })
    }
    if (url.pathname === '/request') {
      posts.push(request.postDataJSON())
      const reply = await route.fetch()
      if (posts.length === 1) {
        assert.equal(reply.status(), 201)
        originalReceipt = await reply.json()
        assert.equal(originalReceipt.repeated, false)
        return route.abort('failed')
      }
      return route.fulfill({ response: reply })
    }
    return route.continue()
  })
  const live = name => page.locator('#live-' + name)
  const press = key => page.keyboard.press(key)
  const focus = async (phase, wanted) => {
    await inspectSize(page)
    const state = await page.evaluate(() => {
      const el = document.activeElement
      const room = document.querySelector('#live-room')
      const bounds = room.getBoundingClientRect()
      const rect = el.getBoundingClientRect()
      const style = getComputedStyle(el)
      const ring = parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth)
      const x = bounds.left + room.clientLeft
      const y = bounds.top + room.clientTop
      const gaps = { top: rect.top - y - ring, bottom: y + room.clientHeight - rect.bottom - ring,
        left: rect.left - x - ring, right: x + room.clientWidth - rect.right - ring }
      return { id: el.id, tag: el.tagName, control: room.contains(el),
        ring, gaps, visible: el.matches(':focus-visible') && ring > 0 && Object.values(gaps).every(n => n >= 0),
        invalid: document.querySelector('#live-opening').getAttribute('aria-invalid'),
        call: room.dataset.call }
    })
    console.log('Keyboard', width, version, phase, JSON.stringify(state))
    if (state.id !== 'live-' + wanted || !state.visible) failures.push([width, phase, state])
    return state
  }
  const enter = async origin => {
    const info = page.waitForResponse(r => new URL(r.url()).pathname === '/station' && r.status() === 200)
    await page.goto(origin + '/?ch=cinema', { waitUntil: 'domcontentloaded' })
    const { capabilities } = await (await info).json()
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    return capabilities.live_voice
  }
  try {
    if (version === 'regular') {
      assert.equal(await enter(disabled), undefined)
      assert(await live('open').isHidden())
    }
    assert.equal(await enter(enabled), 'ready')
    await page.evaluate(() => {
      window.probe.focus = []
      window.probe.visibility = []
      document.addEventListener('visibilitychange', () => probe.visibility.push(document.visibilityState))
      document.addEventListener('focusin', ev => probe.focus.push(ev.target.id))
    })
    await live('open').focus()
    await press('Enter')
    await live('room').waitFor()
    await focus('opened', 'dismiss')
    await press('Tab')
    await press('Tab')
    assert(await live('studio').evaluate(el => el === document.activeElement))
    await press('Enter')
    await press('Tab')
    await press('Tab')
    assert(await live('start').evaluate(el => el === document.activeElement))
    await press('Enter')
    assert(await live('opening').evaluate(el => el === document.activeElement))
    await page.keyboard.insertText('   ')
    const blank = await focus('blank', 'opening')
    assert.equal(blank.invalid, 'true')
    assert.deepEqual(sessions, [])
    await page.keyboard.insertText('오늘은 어떤 이야기를 할까요?')
    const corrected = await focus('edited', 'opening')
    assert.equal(corrected.call, 'idle')
    assert.equal(corrected.invalid, 'false')
    assert.equal(sessions.length, 0)
    await measure(page, width, version + '-opening', 'start')
    await press('Tab')
    assert(await live('start').evaluate(el => el === document.activeElement))
    await page.keyboard.down('Enter')
    await page.locator('#live-room[data-call=connected]').waitFor()
    await page.keyboard.down('Enter')
    assert.equal(await live('room').getAttribute('data-call'), 'connected')
    if (version === 'tabs') await page.keyboard.up('Enter')
    await page.waitForFunction(() => window.probe.sent.some(x => x.msg.type === 'session.commentary.append'))
    const rehearsal = await page.evaluate(() => ({
      microphones: probe.microphones.length,
      roles: Object.keys(probe.peers).sort(),
      tracks: Object.values(probe.peers).map(p => p.inbound.readyState),
      opening: probe.sent.filter(x => x.msg.type === 'session.commentary.append').map(x => [x.role, x.msg.content]),
    }))
    assert.deepEqual(rehearsal, { microphones: 0, roles: ['host', 'panel'], tracks: ['live', 'live'],
      opening: [['host', '오늘은 어떤 이야기를 할까요?']] })
    assert.equal(posts.length, 0)
    await focus('connected', 'stop')
    await measure(page, width, version + '-rehearsal', 'stop')
    if (version !== 'regular') {
      const next = await openTab()
      assert.equal(next.windowId, windowId)
      const other = next.tab
      await other.setContent('<title>Other tab</title><input autofocus>')
      const hide = async (subject, connections) => {
        await other.bringToFront()
        await other.locator('input').fill(subject)
        const tabState = await page.evaluate(() => [document.visibilityState, document.hasFocus(), probe.visibility])
        console.log('Background', width, version, subject, tabState)
        assert.equal(tabState[0], 'hidden')
        await page.waitForFunction(count => document.hidden && probe.callers.length === count &&
            probe.callers.every(pc => pc.signalingState === 'closed') && !document.getElementById('live-start').hidden,
          connections, { polling: 100 })
        const secondary = await other.evaluate(() => [document.visibilityState, document.hasFocus(),
          document.activeElement.tagName, document.activeElement.value])
        assert.deepEqual(secondary, ['visible', true, 'INPUT', subject])
        await page.bringToFront()
        await page.waitForFunction(() => document.visibilityState === 'visible')
        const got = await page.evaluate(() => ({
          tag: document.activeElement.tagName,
          selection: document.activeElement.id,
          open: document.querySelector('#live-room').open,
          history: probe.visibility, focus: probe.focus,
          calls: probe.callers.map(pc => pc.signalingState),
          tracks: probe.microphones.map(track => track.readyState),
        }))
        console.log('Tab', width, version, subject, JSON.stringify({ secondary, got }))
        await capture(page, width + '-' + version + '-' + subject)
        assert(got.open)
        assert.deepEqual(got.history.slice(-2), ['hidden', 'visible'])
        if (version === 'tabs') {
          assert.equal(got.selection, 'live-start')
          await focus('back-' + subject, 'start')
        } else assert.equal(got.tag, 'BODY')
        assert.equal(posts.length, 0)
      }
      await hide('stop', 2)
      await live('listener').focus()
      await press('Enter')
      await live('start').focus()
      await press('Enter')
      await page.locator('#live-room[data-call=connected]').waitFor()
      await press('Shift+Tab')
      assert.equal(await page.evaluate(() => document.activeElement.id), 'live-mute')
      await hide('mute', 3)
      assert.equal(await page.evaluate(() => probe.microphones[0].readyState), 'ended')
      assert.deepEqual(pageErrors, [])
      await other.close()
      return
    }
    await page.evaluate(() => probe.peers.panel.send({ type: 'session.closed', usage: { seconds: 2 } }))
    await page.waitForFunction(() => probe.callers.length === 2 && probe.callers.every(pc => pc.signalingState === 'closed'))
    assert.deepEqual(await page.evaluate(() => probe.sent.filter(x => x.msg.type === 'session.close').map(x => x.role)), ['host'])
    await focus('ended', 'start')
    await page.keyboard.down('Enter')
    await page.keyboard.up('Enter')
    assert.equal(await page.evaluate(() => window.probe.callers.length), 2)
    assert(await live('start').isVisible())
    console.log('Held Enter did not hang up or restart the call', width)
    const trail = await page.evaluate(() => probe.focus)
    console.log('Focus history', width, version, trail.join(' -> '))
    assert.deepEqual(trail.slice(-3), ['live-stop', 'live-call-state', 'live-start'])
    await measure(page, width, version + '-ended', 'start')
    await live('opening').fill('다음 이야기')
    assert.equal(await live('room').getAttribute('data-call'), 'problem')
    await page.keyboard.press('Escape')
    assert(await live('room').isHidden())
    if (!await live('open').evaluate(el => el === document.activeElement)) {
      failures.push([width, 'Escape focus', await page.evaluate(() => document.activeElement.id)])
    }
    await live('open').click()
    await live('start').click()
    await page.locator('#live-room[data-call=connected]').waitFor()
    await live('mute').click()
    assert.equal(await page.evaluate(() => window.probe.microphones[0].enabled), false)
    await live('mute').click()
    assert.equal(await page.evaluate(() => window.probe.microphones[0].enabled), true)
    await page.evaluate(() => probe.requestDraft())
    await live('apply').waitFor()
    await measure(page, width, 'draft', 'apply')
    assert.equal(posts.length, 0)
    await live('apply').click()
    await page.waitForFunction(() => probe.callers.length === 3 && probe.callers.every(pc => pc.signalingState === 'closed'))
    assert.equal(await page.evaluate(() => probe.microphones[0].readyState), 'ended')
    assert(await live('room').isHidden())
    assert(await page.locator('#req-query').evaluate(el => el === document.activeElement))
    assert.equal(await page.locator('#req-query').inputValue(), '연습 신청')
    assert.equal(await page.locator('#req-note').inputValue(), '직접 보냅니다')
    assert.equal(posts.length, 0)
    await page.locator('#req-listener').fill('청취자 ' + width)
    await page.locator('#request-submit').click()
    await page.locator('#request-retry:enabled[aria-disabled=false]').waitFor()
    assert.equal(posts.length, 1)
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await page.fill('#req-listener', '청취자 ' + width)
    await page.fill('#req-query', '연습 신청')
    await page.fill('#req-note', '직접 보냅니다')
    const accepted = page.waitForResponse(enabled + '/request')
    await page.locator('#request-submit').click()
    const reply = await accepted
    assert.equal(reply.status(), 201)
    const saved = await reply.json()
    assert.equal(saved.repeated, true)
    assert.equal(saved.request_id, originalReceipt.request_id)
    assert.equal(posts.length, 2)
    assert.equal(posts[0].submission_id, posts[1].submission_id)
    await page.locator('#request-submit:enabled').waitFor()
    assert.equal(await page.inputValue('#req-query'), '연습 신청')
    console.log('Recovered the voice draft after lost 201 and reload', width)
    assert.deepEqual(sessions.map(x => x[2]).sort(), ['host', 'listener', 'panel'])
    assert(sessions.every(([local, channel]) => local && channel === 'cinema'))
    assert.deepEqual(pageErrors, [])
    console.log('Calls', width, JSON.stringify({ rehearsal, sessions, posts: posts.length }))
  } catch (error) {
    console.error('Calls failed', width, error, sessions, pageErrors,
      await page.evaluate(() => [document.activeElement?.id, document.querySelector('#live-room')?.dataset.call,
        window.probe?.closed, Object.entries(window.probe?.peers || {}).map(([role, p]) => [role, p.pc.connectionState])]))
    failures.push([width, String(error)])
    await page.screenshot({ path: shots + '/' + width + '-' + version + '-failure.png' })
  } finally {
    await page.evaluate(() => window.probe?.cleanup())
    await driver.send('Target.disposeBrowserContext', { browserContextId })
  }
}

async function demoChecks(browser) {
  const file = pathToFileURL(path.resolve(shots, 'radio-live.html')).href
  for (const [width, height] of [[320, 568], [390, 844], [1280, 900]]) {
    const context = await browser.newContext({ viewport: { width, height }, serviceWorkers: 'block', permissions: [] })
    try {
      const page = await context.newPage()
      page.setDefaultTimeout(8000)
      const errors = [], requests = []
      page.on('pageerror', err => errors.push(err.message))
      page.on('request', req => { if (req.url() !== file) requests.push(req.method()) })
      await context.route(/^https?:/, route => route.abort())
      await page.goto(file)
      await page.click('#live-open')
      await page.click('#live-start')
      await page.locator('#samples button').first().click()
      await page.locator('#live-facts').waitFor({ state: 'visible' })
      await page.locator('#samples button').last().click()
      await page.locator('#live-draft').waitFor({ state: 'visible' })
      assert(await page.locator('#live-room').evaluate(el => el.scrollWidth <= el.clientWidth + 1))
      await page.click('#live-apply')
      assert(await page.inputValue('#song'))
      assert(await page.inputValue('#note'))
      assert.equal(await page.textContent('#total'), '0')
      await page.click('#lost')
      assert.equal(await page.textContent('#total'), '1')
      await page.click('#recover')
      assert.equal(await page.textContent('#total'), '1')
      await page.click('#send')
      assert.equal(await page.textContent('#total'), '2')
      await page.click('#live-open')
      await page.click('#live-studio')
      await page.click('#live-start')
      await page.locator('#samples button').click()
      await page.locator('#samples button').click()
      assert(await page.textContent('#live-left'))
      assert(await page.textContent('#live-right'))
      await page.click('#live-stop')
      await page.click('#live-dismiss')
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
      await page.screenshot({ path: path.join(shots, 'offline-' + width + '.png'), fullPage: true })
      assert.deepEqual(errors, [])
      assert.deepEqual(requests, [])
      console.log('Offline demo: draft, receipt lookup, new request, two voices, no network', width)
    } finally { await context.close() }
  }
}

async function beforeFix(browser, origin) {
  const context = await browser.newContext({ serviceWorkers: 'block' })
  const prior = execFileSync('git', ['show','07877242a975a7bf72efcea795f0c84483b8c05a:addons/radio/site/request_receipts.js'])
  const posts = []
  await context.route('**/*', async route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname === '/request_receipts.js') return route.fulfill({ body: prior, contentType: 'application/javascript' })
    if (url.pathname === '/request') { posts.push(req.method()); return route.abort() }
    return route.continue()
  })
  try {
    const page = await context.newPage()
    page.setDefaultTimeout(8000)
    await page.goto(origin + '/?ch=cinema', { waitUntil: 'domcontentloaded' })
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    assert.deepEqual(await page.evaluate(() => [isSecureContext,typeof crypto.subtle]), [false, 'undefined'])
    await page.fill('#req-query', '첫 신청')
    await page.click('#request-submit')
    await page.waitForFunction(() => document.querySelector('#req-feedback').textContent && !document.querySelector('#request-submit').disabled)
    const feedback = await page.innerText('#req-feedback')
    assert.equal(await page.inputValue('#req-query'), '첫 신청')
    assert.deepEqual(posts, [])
    console.log('HTTP before the fix: could not send the request', feedback, posts.length)
  } finally { await context.close() }
}


async function retryScreens(browser, cases, publicOrigin) {
  const require = createRequire(new URL('../../addons/tests/radio_retry_browser.cjs', import.meta.url))
  const checkPublicReceiver = require('./radio_http_receipts.cjs')
  const screens = shots
async function pending(page) {
  return page.evaluate(async () => {
    const open = indexedDB.open('radio-request-receipts')
    const db = await new Promise((resolve, reject) => {
      open.onsuccess = () => resolve(open.result)
      open.onerror = () => reject(open.error)
    })
    try {
      const rows = db.transaction('pending').objectStore('pending')
      const read = req => new Promise((resolve, reject) => {
        req.onsuccess = () => resolve(req.result)
        req.onerror = () => reject(req.error)
      })
      const [keys, values] = await Promise.all([read(rows.getAllKeys()), read(rows.getAll())])
      const signer = keys.indexOf('signer')
      const key = values[signer]
      if (isSecureContext) {
        if (!(key instanceof CryptoKey) || key.extractable || key.algorithm.name !== 'HMAC')
          throw new Error('Expected a private origin key')
      } else if (!(key instanceof Uint8Array) || key.byteLength !== 32) {
        throw new Error('Expected one random origin key for HTTP')
      }
      return keys.flatMap((k, i) => {
        if (i === signer) return []
        if (!(k instanceof ArrayBuffer) || k.byteLength !== 32 || !/^[a-f0-9]{32}$/.test(values[i]))
          throw new Error('Unexpected stored request data')
        return [values[i]]
      })
    } finally { db.close() }
  })
}

async function measure(page, phase) {
  const form = page.locator('#request-form')
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  await form.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  const layout = await form.evaluate(node => {
    const buttons = [...node.querySelectorAll('.form-row button')].filter(b => !b.hidden)
    if (buttons.length !== 1) throw new Error('Expected a single action')
    const [button] = buttons
    const message = node.querySelector('#req-feedback')
    const r = button.getBoundingClientRect()
    const m = message.getBoundingClientRect()
    return {
      width: innerWidth, height: innerHeight, button: r.toJSON(), message: m.toJSON(),
      action: button.id, disabled: button.disabled, edge: getComputedStyle(button).borderTopStyle,
      reachable: button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)),
      overflow: [document.documentElement, node, button, message].map(el => el.scrollWidth - el.clientWidth),
      overlap: r.right > m.left && r.left < m.right && r.bottom > m.top && r.top < m.bottom,
    }
  })
  console.error(phase, JSON.stringify(layout))
  if (screens) await page.screenshot({ path: path.join(screens, layout.width + '-' + phase + '.png'), animations: 'disabled' })
  assert.deepEqual(layout.overflow, [0, 0, 0, 0])
  assert(layout.reachable && !layout.overlap)
  for (const rect of [layout.button, layout.message])
    assert(rect.left >= 0 && rect.right <= layout.width && rect.top >= 0 && rect.bottom <= layout.height)
  return layout
}

// Lose a request before it reaches the station. A late station response
// changes the display language, then the programme changes while Space is down.
async function checkTransitions(browser, origin) {
  const context = await browser.newContext({ locale: 'en-US', serviceWorkers: 'block' })
  const station = Promise.withResolvers()
  const attempts = []
  const errors = []
  let reading = false
  try {
    const page = await context.newPage()
    page.on('pageerror', error => errors.push(String(error)))
    await context.route('**/*', async route => {
      const req = route.request()
      const url = new URL(req.url())
      if (url.origin !== origin) return route.abort()
      switch (url.pathname) {
        case '/station':
          await station.promise
          return route.continue()
        case '/events': return route.fulfill({ status: 204 })
        case '/discover': return route.fulfill({ json: { items: [] } })
        case '/on-air': {
          const response = await route.fetch()
          const data = await response.json()
          if (reading) data.show = { ...data.show, format: 'reading' }
          return route.fulfill({ response, json: data })
        }
        case '/request':
          attempts.push(req.postDataJSON())
          return route.abort('failed')
        default: return route.continue()
      }
    })
    const retry = page.locator('#request-retry:visible[aria-disabled=false]')
    const send = async lang => {
      await page.locator('#request-form[lang=' + lang + '] #request-submit:enabled').waitFor()
      await page.fill('#req-query', '첫 신청')
      await page.click('#request-submit')
      await retry.waitFor()
    }
    await page.goto(origin + '/?ch=cinema', { waitUntil: 'domcontentloaded' })
    await send('en')
    station.resolve()
    await page.locator('#request-form[lang=ko]').waitFor()
    const stillPending = await retry.isVisible()
    await page.reload({ waitUntil: 'domcontentloaded' })
    await send('ko')
    const sameAnonymous = attempts[0].submission_id === attempts[1].submission_id
      && attempts[0].listener === attempts[1].listener
    reading = true
    const lookup = page.getByRole('button', { name: '접수증만 확인', exact: true })
    await lookup.focus()
    await page.keyboard.down('Space')
    reading = false
    await page.getByRole('button', { name: '같은 신청 다시 시도', exact: true }).waitFor()
    await page.keyboard.up('Space')
    await retry.waitFor()
    const result = { stillPending, sameAnonymous, submissions: attempts.length,
      focused: await page.evaluate(() => document.activeElement.id) }
    console.error('Pending request across language and reading changes', result)
    assert.deepEqual(errors, [])
    return result
  } finally {
    station.resolve()
    await context.close()
  }
}

async function exercise(browser, { origin, width, height, track }) {
  const viewport = { width, height }
  const context = await browser.newContext({
    viewport, screen: viewport, isMobile: width !== 1280, hasTouch: width !== 1280,
    locale: 'ko-KR', timezoneId: 'Asia/Seoul', serviceWorkers: 'block', reducedMotion: 'reduce',
  })
  const late = Promise.withResolvers()
  const refuse = Promise.withResolvers()
  const errors = []
  const requests = []
  const url = origin + '/?ch=cinema'
  const ready = page => page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
  const retry = page => page.locator('#request-retry:enabled[aria-disabled=false]')
  const lookup = page => page.locator('#request-lookup:enabled[aria-disabled=false]')
  async function recovered(page) {
    await ready(page)
    assert.equal(await page.inputValue('#req-query'), '신청곡')
    assert.equal(await page.inputValue('#req-note'), '첫 줄\n둘째 줄')
  }
  async function choose(page, title) {
    const item = { provider: 'catalog', id: track, artist: '연주자', title }
    await page.route('**/discover*', route => route.fulfill({ json: { items: [item] } }))
    await ready(page)
    await page.fill('#req-listener', '손님')
    await page.fill('#req-note', '')
    await page.fill('#req-query', '목록 검색')
    await page.press('#req-query', 'Enter')
    await page.locator('#discover-results button').click()
    assert.equal(await page.inputValue('#req-track-id'), track)
  }
  async function fill(page, note = '첫 줄\n둘째 줄') {
    await ready(page)
    await page.fill('#req-listener', '손님')
    await page.fill('#req-query', '신청곡')
    await page.fill('#req-note', note)
  }
  async function open(reading = false) {
    const page = await context.newPage()
    page.on('pageerror', e => errors.push(String(e)))
    // A page can still show a reading after the station reopens. It must
    // not admit a new request when the listener only checks for a receipt.
    if (reading) await page.route('**/on-air*', async route => {
      const response = await route.fetch()
      const data = await response.json()
      data.show = { ...data.show, format: 'reading' }
      return route.fulfill({ response, json: data })
    })
    await page.goto(url, { waitUntil: 'domcontentloaded' })
    return page
  }

  try {
    let heldPage
    const both = Promise.withResolvers()
    await context.route('**/*', async route => {
      const req = route.request()
      const target = new URL(req.url())
      if (target.origin !== origin) return route.abort()
      if (target.pathname === '/discover') return route.fulfill({ json: { items: [] } })
      if (target.pathname !== '/request') return route.continue()
      const payload = req.postDataJSON()
      const entry = { id: payload.submission_id, lookup: payload.receipt_only, held: req.frame().page() === heldPage }
      const n = requests.push(entry)
      // Both tabs must have committed their reservations before either POST
      // receives a response. Hold the second tab's receipt across another use.
      if (n === 2) both.resolve()
      if (n <= 2) await both.promise
      if (n === 3) {
        await refuse.promise
        return route.fulfill({ status: 429, json: { error: 'Try later' } })
      }
      const response = await route.fetch()
      entry.status = response.status()
      entry.receipt = await response.json()
      if (n <= 2 && entry.held) await late.promise
      else if (n <= 2 || n === 5 || n === 8) return route.abort('failed')
      return route.fulfill({ response })
    })
    const first = await open()
    heldPage = await open()
    await fill(first)
    await fill(heldPage, '첫 줄  둘째 줄')
    // The receiver stores a single composed spelling for these visible strings.
    for (const field of ['#req-query', '#req-listener', '#req-note']) {
      await heldPage.fill(field, (await heldPage.inputValue(field)).normalize('NFD'))
    }
    await Promise.all([first.click('#request-submit'), heldPage.click('#request-submit')])
    await retry(first).waitFor()
    assert.equal(requests.length, 2)
    const old = requests[0].id
    assert.match(old, /^[a-f0-9]{32}$/)
    assert.equal(requests[1].id, old, 'Equivalent Korean spellings must reserve one request')
    assert.deepEqual(await pending(first), [old])
    const sending = await measure(heldPage, 'pending')
    assert(sending.disabled)
    const unconfirmed = await measure(first, 'unconfirmed')
    assert.equal(unconfirmed.action, 'request-retry')
    assert.equal(unconfirmed.button.height, sending.button.height)
    await first.locator('#request-form').evaluate(f => f.requestSubmit())
    const retrying = first.waitForRequest(origin + '/request')
    const refusal = first.waitForResponse(r => r.url() === origin + '/request' && r.status() === 429)
    await retry(first).focus()
    await first.keyboard.press('Enter')
    await retrying
    await first.locator('#request-retry:focus[aria-busy=true]').waitFor()
    await first.keyboard.press('Enter')
    await measure(first, 'retrying')
    assert.equal(requests.length, 3)
    refuse.resolve()
    await refusal
    await retry(first).waitFor()
    assert(await retry(first).evaluate(e => document.activeElement === e))
    await measure(first, 'refused')
    assert.deepEqual(await pending(first), [old])
    // Keep the reading tab on an offer to check the first request. The
    // listener will confirm it and ask again before returning to this tab.
    const other = await open(true)
    await other.locator('#request-form[lang=ko] #request-submit:disabled').waitFor()
    await other.fill('#req-listener', '손님')
    await other.fill('#req-query', '신청곡')
    await other.locator('#req-feedback[aria-busy=false]').waitFor()
    assert(await other.locator('#request-retry').isHidden())
    assert(await other.locator('#request-lookup').isHidden())
    await other.locator('#request-form').evaluate(f => f.requestSubmit())
    assert.equal(requests.length, 3)
    await other.fill('#req-note', '첫 줄\n둘째 줄')
    await lookup(other).waitFor()
    assert(await other.locator('#request-retry').isHidden())
    await measure(other, 'earlier')
    await first.bringToFront()
    await first.reload({ waitUntil: 'domcontentloaded' })
    await fill(first)
    await first.click('#request-submit')
    await recovered(first)
    const again = await measure(first, 'recovered')
    assert.equal(again.action, 'request-submit')
    assert.equal(again.button.height, unconfirmed.button.height)
    assert.deepEqual(await pending(first), [])
    assert.deepEqual(requests.map(r => r.id), Array(4).fill(old))

    // A deliberate new request for the same song gets a new ID. Lose its
    // response too, then deliver the *old* receipt to the other tab.
    await first.click('#request-submit')
    await retry(first).waitFor()
    const next = requests[4].id
    assert.notEqual(next, old)
    late.resolve()
    await ready(heldPage)
    const delayed = requests.find(r => r.held)
    assert.equal(await heldPage.inputValue('#req-query'), delayed.receipt.repeated ? '신청곡'.normalize('NFD') : '')
    assert.deepEqual(await pending(first), [next])
    await other.bringToFront()
    await other.locator('#req-feedback[aria-busy=false]').waitFor()
    await measure(other, 'reading')
    await lookup(other).click()
    await other.locator('#request-submit:visible:disabled').waitFor()
    assert.equal(requests[5].lookup, true)
    assert.equal(requests[5].id, next)
    assert.equal(requests[5].receipt.request_id, requests[4].receipt.request_id)
    assert(await other.locator('#request-submit').isDisabled())
    assert.equal(await other.inputValue('#req-query'), '신청곡')
    await measure(other, 'checked')
    const result = await other.locator('#req-feedback').innerText()
    await first.bringToFront()
    await retry(first).focus()
    // Hold Enter through the response and send another keydown before keyup.
    await first.keyboard.down('Enter')
    await recovered(first)
    assert(await first.locator('#req-feedback').evaluate(e => document.activeElement === e))
    await first.keyboard.down('Enter')
    await first.keyboard.up('Enter')
    await first.keyboard.press('Enter')
    await measure(first, 'retry-complete')
    await other.bringToFront()
    await other.locator('#req-feedback[aria-busy=false]').waitFor()
    assert.equal(await other.locator('#req-feedback').innerText(), result)
    await measure(other, 'returned')
    await first.bringToFront()
    assert.deepEqual(await pending(first), [])
    assert.deepEqual(requests.slice(4).map(r => r.id), Array(3).fill(next))
    assert.deepEqual(requests.slice(0, 2).map(r => r.receipt.repeated).sort(), [false, true])
    for (const i of [0, 1, 3, 4, 5, 6]) {
      assert.equal(requests[i].status, 201)
      const receipt = requests[i].receipt
      assert.equal(receipt.accepted, true)
      assert.equal(receipt.request_id, requests[i < 4 ? 0 : 4].receipt.request_id)
      if (i >= 3) assert.equal(receipt.repeated, i !== 4)
    }
    // These two catalogue results label the same verified track differently.
    // The original request was stored even though its response was lost.
    await first.reload({ waitUntil: 'domcontentloaded' })
    await choose(first, '이전 제목')
    await first.click('#request-submit')
    await retry(first).waitFor()
    const restored = await open()
    await choose(restored, '변경된 제목')
    assert.notEqual(await first.inputValue('#req-query'), await restored.inputValue('#req-query'))
    await restored.click('#request-submit')
    await ready(restored)
    assert.equal(requests.length, 9)
    const [saved, replayed] = requests.slice(7)
    assert.equal(saved.status, 201)
    assert.equal(saved.receipt.repeated, false)
    assert.equal(replayed.status, 201)
    assert.equal(replayed.id, saved.id)
    assert.deepEqual(replayed.receipt, { ...saved.receipt, repeated: true })
    assert.equal(await restored.inputValue('#req-track-id'), track)
    assert.deepEqual(await pending(restored), [])
    assert.deepEqual(errors, [])
    return [requests[0].receipt.request_id, requests[4].receipt.request_id, saved.receipt.request_id]
  } catch (error) {
    console.error(width, requests.map(r => r.status), errors)
    if (screens) for (const [i, page] of context.pages().entries())
      await page.screenshot({ path: path.join(screens, width + '-failed-' + i + '.png') })
    throw error
  } finally {
    refuse.resolve()
    late.resolve()
    await context.close()
  }
}

  const ids = []
  {
    const stations = JSON.parse(cases)
    const transition = await checkTransitions(browser, stations[0].origin)
    for (const screen of stations) ids.push(await exercise(browser, screen))
    assert.deepEqual(transition, {
      stillPending: true, sameAnonymous: true, submissions: 2, focused: 'req-feedback',
    })
    const saved = await checkPublicReceiver(browser, publicOrigin, pending)

    return { local: ids, public: saved }
  }
}

try {
  browser = await chromium.connectOverCDP(await endpoint, { noDefaults: true, isLocal: true })
  driver = await browser.newBrowserCDPSession()
  for (const viewport of [[1280, 900, false], [390, 844, true], [320, 568, true]]) {
    for (const version of ['tabs', 'regular']) await exercise(...viewport, version)
  }
  assert.deepEqual(failures, [])
  const results = []
  for (const [name, run] of [['offline', () => demoChecks(browser)], ['prior', () => beforeFix(browser, publicOrigin)]]) {
    try { await run() } catch (error) {
      console.error('Extra test failed', name, error)
      results.push(name)
    }
  }
  const ids = await retryScreens(browser, caseList, publicOrigin)
  assert.deepEqual(results, [])
  await writeFile(shots + '/requests.json', JSON.stringify(ids))
} finally {
  await driver?.send('Browser.close').catch(() => {})
  await browser?.close().catch(() => {})
  if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM')
  await exited
  await rm(profile, { recursive: true, force: true })
}
