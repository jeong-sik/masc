// Launched against the real receiver and disposable store by radio_retry_browser.py.
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs/promises')
const dashboard = require('node:module').createRequire(path.resolve(__dirname, '../../dashboard/package.json'))
const { chromium } = dashboard('playwright')
const [cases, screens] = process.argv.slice(2)

const { spawn } = require('node:child_process')
const { createInterface } = require('node:readline')
const { once } = require('node:events')
const { tmpdir } = require('node:os')
const { join } = path
const { mkdtemp, rm } = fs
const views = new WeakMap()
let driver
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
      if (!(key instanceof CryptoKey) || key.extractable || key.algorithm.name !== 'HMAC')
        throw new Error('Expected a private origin key')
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
  await page.bringToFront()
  await page.waitForFunction(() => document.hasFocus() && document.visibilityState === 'visible')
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
  const { dev, width, height } = views.get(page)
  assert.deepEqual([layout.width, layout.height], [width, height])
  if (screens) {
    const { data } = await dev.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false })
    const bytes = Buffer.from(data, 'base64')
    assert.deepEqual([bytes.readUInt32BE(16), bytes.readUInt32BE(20)], [width, height])
    await fs.writeFile(path.join(screens, width + '-' + phase + '.png'), bytes)
  }
  assert.deepEqual(layout.overflow, [0, 0, 0, 0])
  assert(layout.reachable && !layout.overlap)
  for (const rect of [layout.button, layout.message])
    assert(rect.left >= 0 && rect.right <= layout.width && rect.top >= 0 && rect.bottom <= layout.height)
  return layout
}

async function exercise(browser, { origin, width, height, track }) {
  const mobile = width !== 1280
  const windows = new Set()
  const tabs = []
  let routeRequest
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
    windows.add(windowId)
    assert.equal(windows.size, 1)
    return tab
  }
  const late = Promise.withResolvers()
  const refuse = Promise.withResolvers()
  const errors = []
  const requests = []
  const url = origin + '/?ch=cinema'
  const ready = page => page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
  const retry = page => page.locator('#request-retry:enabled[aria-disabled=false]')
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
    const page = await openTab()
    tabs.push(page)
    await page.route('**/*', routeRequest)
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
    routeRequest = async route => {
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
    }
    const first = await open()
    await fill(first)
    heldPage = await open()
    await fill(heldPage, '첫 줄  둘째 줄')
    // Only one actual tab has a window to paint into. Dispatch both real
    // form submissions without waiting for a frame in the background tab.
    await Promise.all([first, heldPage].map(page => page.evaluate(() =>
      document.querySelector('#request-form').requestSubmit())))
    await first.bringToFront()
    await retry(first).waitFor()
    assert.equal(requests.length, 2)
    const old = requests[0].id
    assert.match(old, /^[a-f0-9]{32}$/)
    assert.equal(requests[1].id, old)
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
    await other.locator('#request-form').evaluate(f => f.requestSubmit())
    assert.equal(requests.length, 3)
    await other.fill('#req-note', '첫 줄\n둘째 줄')
    await retry(other).waitFor()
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
    await heldPage.bringToFront()
    late.resolve()
    await ready(heldPage)
    const delayed = requests.find(r => r.held)
    assert.equal(await heldPage.inputValue('#req-query'), delayed.receipt.repeated ? '신청곡' : '')
    assert.deepEqual(await pending(first), [next])
    await other.bringToFront()
    await other.locator('#req-feedback[aria-busy=false]').waitFor()
    await measure(other, 'reading')
    await retry(other).click()
    await other.locator('#request-submit:visible:disabled').waitFor()
    assert.equal(requests[5].lookup, true)
    assert.equal(requests[5].id, next)
    assert.equal(requests[5].receipt.request_id, requests[4].receipt.request_id)
    assert(await other.locator('#request-submit').isDisabled())
    assert.equal(await other.inputValue('#req-query'), '신청곡')
    await measure(other, 'checked')
    await other.evaluate(() => {
      window.transitions = []
      for (const name of ['focus', 'blur']) addEventListener(name, event => {
        if (event.isTrusted && event.target === window) transitions.push(event.type)
      })
    })
    const result = await other.locator('#req-feedback').innerText()
    await first.bringToFront()
    await first.waitForFunction(() => document.hasFocus())
    assert.deepEqual(await other.evaluate(() => [document.visibilityState, document.hasFocus()]), ['hidden', false])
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
    await other.waitForFunction(() => document.hasFocus() && document.visibilityState === 'visible')
    const transitions = await other.evaluate(() => window.transitions)
    console.error('Native window events', width, transitions)
    assert(transitions.includes('blur') && transitions.at(-1) === 'focus')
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
    await first.bringToFront()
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
    if (screens) for (const [i, page] of tabs.entries())
      await page.screenshot({ path: path.join(screens, width + '-failed-' + i + '.png') })
    throw error
  } finally {
    refuse.resolve()
    late.resolve()
    await driver.send('Target.disposeBrowserContext', { browserContextId })
  }
}

async function run() {
  if (screens) await fs.mkdir(screens, { recursive: true })
  // Chromium's ordinary Playwright contexts emulate a focused page even
  // after switching tabs. Attach without those overrides and use real,
  // disposable browser contexts for each pair of tabs.
  const profile = await mkdtemp(join(tmpdir(), 'radio-keyboard-'))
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
  let browser
  const ids = []
  try {
    browser = await chromium.connectOverCDP(await endpoint, { noDefaults: true, isLocal: true })
    driver = await browser.newBrowserCDPSession()
    for (const screen of JSON.parse(cases)) ids.push(await exercise(browser, screen))
    console.log(JSON.stringify(ids))
  } finally {
    await driver?.send('Browser.close').catch(() => {})
    await browser?.close().catch(() => {})
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM')
    await exited
    await rm(profile, { recursive: true, force: true })
  }
}
run().catch(error => {
  console.error(error)
  process.exitCode = 1
})
