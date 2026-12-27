// Private WebRTC endpoints inside this browser. The receiver and request database
// are real. The service, model, microphone and outside network are not used.
import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { once } from 'node:events'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { chromium } from 'playwright'

const [enabled, disabled] = process.argv.slice(2)
const previous = execFileSync('git', ['show', '3cdff47c2e9aa8afd3d9f2f0eb6927e63dcc5722:addons/radio/site/live_room.js'])
const shots = 'artifacts/dashboard/looks'
await mkdir(shots, { recursive: true })
// Chromium's ordinary Playwright contexts emulate a focused page even
// after switching tabs. Attach without those overrides and use real,
// disposable browser contexts for each pair of tabs.
const profile = await mkdtemp(join(tmpdir(), 'radio-call-'))
const child = spawn(chromium.executablePath(), [
  '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1', '--user-data-dir=' + profile,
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
  let usedPrevious = false
  page.setDefaultTimeout(15000)
  page.on('pageerror', err => pageErrors.push(err.message))
  await page.addInitScript(endpoints)
  await page.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (![enabled, disabled].includes(url.origin)) return route.abort()
    if (version === 'prior' && url.pathname === '/live_room.js') {
      usedPrevious = true
      return route.fulfill({ response: await route.fetch(), body: previous })
    }
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname === '/live/session') {
      const offer = request.postDataJSON()
      sessions.push([url.origin === enabled, offer.channel, offer.role])
      return route.fulfill({ json: await page.evaluate(offer => window.probe.answer(offer), offer) })
    }
    if (url.pathname === '/request') posts.push(request.postDataJSON())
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
    assert.equal(usedPrevious, version === 'prior')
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
    await press('Enter')
    await page.locator('#live-room[data-call=connected]').waitFor()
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
    const accepted = page.waitForResponse(enabled + '/request')
    await page.locator('#request-submit').click()
    assert.equal((await accepted).status(), 201)
    await page.waitForFunction(() => !document.querySelector('#req-query').value)
    assert.equal(posts.length, 1)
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

try {
  browser = await chromium.connectOverCDP(await endpoint, { noDefaults: true, isLocal: true })
  driver = await browser.newBrowserCDPSession()
  for (const viewport of [[1280, 900, false], [390, 844, true], [320, 568, true]]) {
    for (const version of ['prior', 'tabs', 'regular']) await exercise(...viewport, version)
  }
  assert.deepEqual(failures, [])
} finally {
  await driver?.send('Browser.close').catch(() => {})
  await browser?.close().catch(() => {})
  if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM')
  await exited
  await rm(profile, { recursive: true, force: true })
}
