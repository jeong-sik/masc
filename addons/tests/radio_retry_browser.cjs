// Launched against the real receiver and disposable store by radio_retry_browser.py.
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs/promises')
const dashboard = require('node:module').createRequire(path.resolve(__dirname, '../../dashboard/package.json'))
const { chromium } = dashboard('playwright')
const [cases, screens] = process.argv.slice(2)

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
  const form = page.locator('#request-form')
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  await form.evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
  const layout = await form.evaluate(node => {
    const button = node.querySelector('#request-retry')
    const message = node.querySelector('#req-feedback')
    const r = button.getBoundingClientRect()
    const m = message.getBoundingClientRect()
    return {
      width: innerWidth, height: innerHeight, retry: r.toJSON(), message: m.toJSON(),
      reachable: button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)),
      overflow: [document.documentElement, node, button, message].map(el => el.scrollWidth - el.clientWidth),
      overlap: r.right > m.left && r.left < m.right && r.bottom > m.top && r.top < m.bottom,
    }
  })
  console.error(phase, JSON.stringify(layout))
  if (screens) await page.screenshot({ path: path.join(screens, layout.width + '-' + phase + '.png'), animations: 'disabled' })
  assert.deepEqual(layout.overflow, [0, 0, 0, 0])
  assert(layout.reachable && !layout.overlap)
  for (const rect of [layout.retry, layout.message])
    assert(rect.left >= 0 && rect.right <= layout.width && rect.top >= 0 && rect.bottom <= layout.height)
}

async function exercise(browser, { origin, width, height }) {
  const viewport = { width, height }
  const context = await browser.newContext({
    viewport, screen: viewport, isMobile: width !== 1280, hasTouch: width !== 1280,
    locale: 'ko-KR', timezoneId: 'Asia/Seoul', serviceWorkers: 'block', reducedMotion: 'reduce',
  })
  const late = Promise.withResolvers()
  const errors = []
  const requests = []
  const url = origin + '/?ch=cinema'
  const ready = page => page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
  const retry = page => page.locator('#request-retry[aria-disabled=false]')
  const sent = page => page.waitForFunction(() =>
    !document.querySelector('#req-query').value && !document.querySelector('#request-submit').disabled)
  async function fill(page, note = '첫 줄\n둘째 줄') {
    await ready(page)
    await page.fill('#req-listener', '손님')
    await page.fill('#req-query', '신청곡')
    await page.fill('#req-note', note)
  }
  async function open() {
    const page = await context.newPage()
    page.on('pageerror', e => errors.push(String(e)))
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
      const entry = { id: req.postDataJSON().submission_id }
      const n = requests.push(entry)
      // Both tabs must have committed their reservations before either POST
      // receives a response. Hold the second tab's receipt across another use.
      if (n === 2) both.resolve()
      if (n <= 2) await both.promise
      if (n === 3) return route.fulfill({ status: 429, json: { error: 'Try later' } })
      const response = await route.fetch()
      entry.status = response.status()
      entry.receipt = await response.json()
      if (n <= 2 && req.frame().page() === heldPage) await late.promise
      else if (n <= 2 || n === 5) return route.abort('failed')
      return route.fulfill({ response })
    })
    const first = await open()
    heldPage = await open()
    await fill(first)
    await fill(heldPage, '첫 줄  둘째 줄')
    await Promise.all([first.click('#request-submit'), heldPage.click('#request-submit')])
    await retry(first).waitFor()
    assert.equal(requests.length, 2)
    const old = requests[0].id
    assert.match(old, /^[a-f0-9]{32}$/)
    assert.equal(requests[1].id, old)
    assert.deepEqual(await pending(first), [old])
    await measure(first, 'unconfirmed')
    await first.locator('#request-form').evaluate(f => f.requestSubmit())
    const refusal = first.waitForResponse(r => r.url() === origin + '/request' && r.status() === 429)
    await retry(first).click()
    await refusal
    await retry(first).waitFor()
    await measure(first, 'refused')
    assert.deepEqual(await pending(first), [old])
    await first.reload({ waitUntil: 'domcontentloaded' })
    await fill(first)
    await first.click('#request-submit')
    await sent(first)
    assert.deepEqual(await pending(first), [])
    assert.deepEqual(requests.map(r => r.id), Array(4).fill(old))

    // A deliberate new request for the same song gets a new ID. Lose its
    // response too, then deliver the *old* receipt to the other tab.
    await fill(first)
    await first.click('#request-submit')
    await retry(first).waitFor()
    const next = requests[4].id
    assert.notEqual(next, old)
    late.resolve()
    await sent(heldPage)
    assert.deepEqual(await pending(first), [next])
    const other = await open()
    await fill(other)
    await other.click('#request-submit')
    await sent(other)
    await retry(first).focus()
    await first.keyboard.press('Enter')
    await sent(first)
    assert(await first.locator('#req-query').evaluate(e => document.activeElement === e))
    assert.deepEqual(await pending(first), [])
    assert.deepEqual(requests.slice(4).map(r => r.id), Array(3).fill(next))
    for (const i of [0, 1, 3, 4, 5, 6]) {
      assert.equal(requests[i].status, 201)
      assert.equal(requests[i].receipt.accepted, true)
      assert.deepEqual(requests[i].receipt, requests[i < 4 ? 0 : 4].receipt)
    }
    assert.deepEqual(errors, [])
    return [requests[0].receipt.request_id, requests[4].receipt.request_id]
  } catch (error) {
    console.error(width, requests.map(r => r.status), errors)
    if (screens) for (const [i, page] of context.pages().entries())
      await page.screenshot({ path: path.join(screens, width + '-failed-' + i + '.png') })
    throw error
  } finally {
    late.resolve()
    await context.close()
  }
}

async function run() {
  if (screens) await fs.mkdir(screens, { recursive: true })
  const browser = await chromium.launch()
  const ids = []
  try {
    for (const screen of JSON.parse(cases)) ids.push(await exercise(browser, screen))
    console.log(JSON.stringify(ids))
  } finally { await browser.close() }
}
run().catch(error => {
  console.error(error)
  process.exitCode = 1
})
