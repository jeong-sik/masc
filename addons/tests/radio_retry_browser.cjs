// Launched against the real receiver and disposable store by radio_retry_browser.py.
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs/promises')
const dashboard = require('node:module').createRequire(path.resolve(__dirname, '../../dashboard/package.json'))
const { chromium } = dashboard('playwright')
const checkPublicReceiver = require('./radio_http_receipts.cjs')
const [cases, publicOrigin, screens] = process.argv.slice(2)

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

async function run() {
  if (screens) await fs.mkdir(screens, { recursive: true })
  const hostname = new URL(publicOrigin).hostname
  const browser = await chromium.launch({ args: ['--host-resolver-rules=MAP ' + hostname + ' 127.0.0.1'] })
  const ids = []
  try {
    const stations = JSON.parse(cases)
    const transition = await checkTransitions(browser, stations[0].origin)
    for (const screen of stations) ids.push(await exercise(browser, screen))
    assert.deepEqual(transition, {
      stillPending: true, sameAnonymous: true, submissions: 2, focused: 'req-feedback',
    })
    const saved = await checkPublicReceiver(browser, publicOrigin, pending)
    console.log(JSON.stringify({ local: ids, public: saved }))
  } finally { await browser.close() }
}
run().catch(error => {
  console.error(error)
  process.exitCode = 1
})
