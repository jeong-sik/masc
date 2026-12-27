// Launched by radio_request_browser.py against the disposable receiver.
const assert = require('node:assert/strict')
const path = require('node:path')
const dashboard = require('node:module').createRequire(path.resolve(__dirname, '../../dashboard/package.json'))
const { chromium } = dashboard('playwright')
const [origin, viewports, screens] = process.argv.slice(2)

async function measure(page, submit, phase) {
  await page.evaluate(() => document.fonts.ready)
  await submit.evaluate(button => button.form.scrollIntoView({ block: 'center', behavior: 'instant' }))
  const state = await submit.evaluate(button => {
    const style = getComputedStyle(button)
    const { width, height, left, top } = button.getBoundingClientRect()
    const nodes = [document.documentElement, button.form, button, document.querySelector('#req-feedback')]
    return {
      disabled: button.disabled, cursor: style.cursor, edge: style.borderTopStyle,
      fill: style.backgroundColor, width, height,
      overflow: nodes.some(node => node.scrollWidth > node.clientWidth),
      reachable: button.contains(document.elementFromPoint(left + width / 2, top + height / 2)),
    }
  })
  const name = page.viewportSize().width + '-' + phase
  console.info(name, JSON.stringify(state))
  if (screens) await page.screenshot({ path: path.join(screens, name + '.png'), animations: 'disabled' })
  assert.equal(state.overflow, false)
  assert(state.reachable)
  return state
}

async function exercise(browser, { width, height, mobile }) {
  const viewport = { width, height }
  const context = await browser.newContext({
    viewport, screen: viewport, isMobile: mobile, hasTouch: mobile,
    locale: 'ko-KR', timezoneId: 'Asia/Seoul', serviceWorkers: 'block', reducedMotion: 'reduce',
  })
  const page = await context.newPage()
  const errors = []
  page.on('pageerror', error => errors.push(error))
  const refusal = Promise.withResolvers()
  const requests = []
  await context.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({ json: { items: [] } })
    if (url.pathname !== '/request') return route.continue()
    requests.push(request.postDataJSON())
    if (requests.length > 1) return route.continue()
    // Hold the first reply until the form has been exercised while sending.
    await refusal.promise
    return route.fulfill({ status: 429, json: { error: 'Too many requests' } })
  })
  try {
    await page.goto(origin + '/?ch=cinema', { waitUntil: 'domcontentloaded' })
    const submit = page.locator('#request-submit')
    const query = page.locator('#req-query')
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await page.locator('#req-listener').fill('손님 ' + width)
    await query.fill('신청곡')
    const sending = page.waitForRequest(origin + '/request')
    await submit.click()
    await sending
    const pending = await measure(page, submit, 'pending')
    assert(pending.disabled)
    await submit.evaluate(button => button.form.requestSubmit())
    refusal.resolve()
    await page.locator('#request-submit:enabled').waitFor()
    const retry = await measure(page, submit, 'retry')
    assert(!retry.disabled)
    assert.equal(requests.length, 1)
    assert.equal(await query.inputValue(), '신청곡')
    assert.notEqual(pending.cursor, retry.cursor)
    assert.notEqual(pending.edge, retry.edge)
    assert.notEqual(pending.fill, retry.fill)
    assert.deepEqual([pending.width, pending.height], [retry.width, retry.height])

    const accepted = page.waitForResponse(origin + '/request')
    await submit.click()
    assert.equal((await accepted).status(), 201)
    await page.waitForFunction(() => !document.querySelector('#req-query').value)
    assert.equal(requests.length, 2)
    assert.deepEqual(requests[1], requests[0])
    assert.deepEqual(errors, [])
  } finally {
    refusal.resolve()
    await context.close()
  }
}

async function run() {
  const browser = await chromium.launch()
  try {
    for (const viewport of JSON.parse(viewports)) await exercise(browser, viewport)
  } finally {
    await browser.close()
  }
}

run().catch(error => {
  console.error(error)
  process.exitCode = 1
})
