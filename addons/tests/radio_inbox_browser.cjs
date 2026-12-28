// Called by radio_request_browser.cjs with two separate browser profiles and a disposable station.
const assert = require('node:assert/strict')
const path = require('node:path')

async function capture(page, screens, label, selector, action) {
  await page.locator(selector).evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  const layout = await page.locator(action).evaluate(button => {
    const r = button.getBoundingClientRect()
    return {
      reachable: button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)),
      overflow: [document.documentElement, button, button.parentElement].some(el => el.scrollWidth > el.clientWidth),
    }
  })
  const name = page.viewportSize().width + '-' + label
  console.error(name, JSON.stringify(layout))
  if (screens) await page.screenshot({ path: path.join(screens, name + '.png'), animations: 'disabled' })
  assert(layout.reachable && !layout.overflow)
}

async function checkStoredReceipt(page, id) {
  const privateOnly = await page.evaluate(async expected => {
    const read = req => new Promise((resolve, reject) => {
      req.onsuccess = () => resolve(req.result)
      req.onerror = () => reject(req.error)
    })
    const db = await read(indexedDB.open('radio-request-receipts'))
    try {
      const rows = await read(db.transaction('inbox').objectStore('inbox').getAll())
      return rows.length === 1 && rows[0].id === expected && rows[0].channel instanceof ArrayBuffer
        && Object.values(rows[0]).every(value => typeof value !== 'string' || value === expected)
        && !location.href.includes(expected) && !document.body.innerHTML.includes(expected)
    } finally { db.close() }
  }, id)
  assert(privateOnly)
}

async function empty(page) {
  await page.waitForFunction(() => document.querySelector('#request-inbox').open
    && document.querySelector('#inbox-items[aria-busy=false]:empty')
    && document.querySelector('#inbox-footer').hidden && document.querySelector('#inbox-status').textContent)
}

async function show(page, state, button = '#inbox-refresh') {
  await page.click(button)
  await page.locator(`#inbox-items[aria-busy=false] > li[data-state="${state}"]`).waitFor()
  assert.equal(await page.locator('#inbox-items > li').count(), 1)
  assert.equal(await page.locator('#inbox-items h4').textContent(), '신청곡')
}

async function send(page, origin) {
  await page.fill('#req-listener', '나래')
  await page.fill('#req-query', '신청곡')
  await page.fill('#req-note', '공개하지 않을 사연')
  const reply = page.waitForResponse(origin + '/request')
  await page.click('#request-submit')
  const response = await reply
  assert.equal(response.status(), 201)
  return response.json()
}

module.exports = async function checkInbox({ browser, first, origin, options, advance, screens }) {
  const context = await browser.newContext(options)
  const page = await context.newPage()
  const errors = []
  const sent = [], checked = [], recordings = new Set()
  page.setDefaultTimeout(12000)
  page.on('pageerror', error => errors.push(error.message))
  await context.route('**/*', async route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname === '/request') sent.push(req.postDataJSON().submission_id)
    if (url.pathname === '/request/status') {
      const body = req.postDataJSON()
      if (url.search || req.method() !== 'POST' || body.channel !== 'cinema') errors.push('Unexpected lookup')
      checked.push(...body.submission_ids)
    }
    if (url.pathname.startsWith('/replays/voice/')) recordings.add(url.pathname)
    if (url.pathname === '/react' || url.pathname === '/live/session') errors.push('Unexpected write')
    return route.continue()
  })
  try {
    const url = origin + '/?ch=cinema'
    await page.goto(url, { waitUntil: 'domcontentloaded' })
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await page.click('#my-requests')
    await empty(page)
    assert.equal(checked.length, 0)
    // Let the station commit, then lose the response before the page sees it.
    await page.evaluate(() => {
      const original = window.fetch.bind(window)
      window.fetch = async (url, options) => {
        const response = await original(url, options)
        if (url === '/request') {
          await response.arrayBuffer()
          throw new TypeError('Lost response')
        }
        return response
      }
    })
    const receipt = await send(page, origin)
    assert.equal(receipt.repeated, false)
    await page.locator('#request-retry:visible[aria-disabled=false]').waitFor()
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await show(page, 'received', '#my-requests')
    await checkStoredReceipt(page, sent[0])
    assert.equal(sent.length, 1)
    const segment = await advance('queue')
    await show(page, 'queued')
    await advance('start')
    await show(page, 'playing')
    assert.equal(await page.locator('.inbox-replay').count(), 0)
    await advance('finish')
    await show(page, 'finished')
    await capture(page, screens, 'inbox', '#request-inbox', '.inbox-replay')

    // The first profile requested the same song. Only the second one got a reply.
    await first.bringToFront()
    await show(first, 'received', '#my-requests')
    assert.equal(await first.locator('.inbox-replay').count(), 0)
    await page.bringToFront()
    const recording = '/replays/voice/' + segment + '.mp3'
    await page.click('.inbox-replay')
    await page.waitForFunction(src => {
      const audio = document.querySelector('#replay-audio')
      return audio.currentSrc === src && !audio.paused && audio.currentTime > 0
    }, origin + recording)
    await capture(page, screens, 'inbox-replay', '#replay', '#replay-close')
    await page.click('#replay-close')
    await page.locator('#tune.is-tuned').waitFor()
    await page.click('#tune')

    // The public programme still has its opening line. It must not replace the withdrawn reply.
    await advance('withdraw')
    await page.click('.inbox-replay')
    await page.locator('.inbox-replay').waitFor({ state: 'detached' })
    assert(await page.locator('#replay').isHidden())
    assert.deepEqual([...recordings], [recording])
    const channels = page.locator('#channels button[aria-pressed=false]')
    await channels.filter({ hasText: 'Main Stream' }).click()
    await page.waitForURL(origin + '/?ch=main')
    await empty(page)
    await channels.filter({ hasText: 'Cinema Wave' }).click()
    await page.waitForURL(url)
    await page.locator('#inbox-items[aria-busy=false] > li[data-state="finished"]').waitFor()
    assert.equal(await page.locator('.inbox-replay').count(), 0)
    assert(checked.length > 0 && checked.every(id => id === sent[0]))

    await page.click('#inbox-clear')
    await page.click('#inbox-cancel')
    await page.locator('#inbox-items[aria-busy=false] > li[data-state="finished"]').waitFor()
    await page.click('#inbox-clear')
    await page.click('#inbox-confirm')
    await empty(page)
    assert.equal(sent.length, 1)
    const recovered = await send(page, origin)
    assert.equal(recovered.repeated, true)
    assert.equal(recovered.request_id, receipt.request_id)
    assert(sent.length === 2 && sent[0] === sent[1])
    await page.locator('#request-submit:enabled').waitFor()
    await empty(page)
    assert.deepEqual(errors, [])
  } finally { await context.close() }
}
