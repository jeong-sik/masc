// The public receiver still accepts typed requests at an ordinary HTTP
// address. Route only that test host to the temporary station.
const assert = require('node:assert/strict')

module.exports = async function checkPublicReceiver(browser, origin, pending) {
  const context = await browser.newContext({ serviceWorkers: 'block' })
  const sent = []
  const errors = []
  const ready = '#request-form[lang=ko] #request-submit:enabled'
  await context.route('**/*', async route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname === '/request') sent.push(req.postDataJSON())
    if (url.pathname.startsWith('/live/')) {
      errors.push('Public page attempted to use Live')
      return route.abort()
    }
    return route.continue()
  })
  async function open() {
    const page = await context.newPage()
    page.setDefaultTimeout(10000)
    page.on('pageerror', error => errors.push(String(error)))
    await page.goto(origin + '/?ch=cinema', { waitUntil: 'domcontentloaded' })
    await page.locator(ready).waitFor()
    assert.deepEqual(await page.evaluate(() => [isSecureContext, typeof crypto.subtle]), [false, 'undefined'])
    assert(await page.locator('#live-open').isHidden())
    await page.fill('#req-query', '첫 신청')
    await page.fill('#req-note', '두 번째 탭')
    return page
  }
  try {
    const first = await open()
    // Let the real station commit. Only the caller fails to see the receipt.
    await first.evaluate(() => {
      const fetch = window.fetch.bind(window)
      window.fetch = async (url, options) => {
        const response = await fetch(url, options)
        if (url === '/request') {
          await response.arrayBuffer()
          throw new TypeError('Lost response')
        }
        return response
      }
    })
    const submit = async page => {
      const reply = page.waitForResponse(origin + '/request')
      await page.click('#request-submit')
      const response = await reply
      assert.equal(response.status(), 201)
      return response.json()
    }
    const saved = await submit(first)
    await first.locator('#request-retry:visible[aria-disabled=false]').waitFor()
    assert.equal(saved.repeated, false)
    assert.deepEqual(await pending(first), [sent[0].submission_id])
    await first.close()
    const second = await open()
    await second.fill('#req-query', '첫 신청'.normalize('NFD'))
    const recovered = await submit(second)
    await second.locator(ready).waitFor()
    assert.equal(recovered.repeated, true)
    assert.equal(recovered.request_id, saved.request_id)
    assert.equal(sent.length, 2)
    assert.match(sent[0].submission_id, /^[a-f0-9]{32}$/)
    assert.equal(sent[0].submission_id, sent[1].submission_id)
    assert.deepEqual(await pending(second), [])
    assert.deepEqual(errors, [])
    return saved.request_id
  } finally { await context.close() }
}
