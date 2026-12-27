import assert from 'node:assert/strict'
import { mkdir } from 'node:fs/promises'
import { chromium } from 'playwright'

const origin = process.argv[2]
const output = 'artifacts/dashboard/looks'
await mkdir(output, {recursive:true})
const browser = await chromium.launch()
const issues = []
async function exercise(width, height) {
  const mobile = width < 1440
  const viewport = {width, height}
  const context = await browser.newContext({viewport, screen: viewport, hasTouch:mobile, isMobile:mobile,
    timezoneId:'Asia/Seoul', locale:'ko-KR', reducedMotion:'reduce', serviceWorkers:'block'})
  const page = await context.newPage()
  page.setDefaultTimeout(12000)
  page.on('pageerror', error => issues.push(String(error)))
  const attempts = []
  await context.route('**/*', async route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/discover') return route.fulfill({json:{items:[]}})
    if (url.pathname !== '/request') return route.continue()
    const attempt = {payload:req.postDataJSON()}
    attempts.push(attempt)
    if (attempts.length === 2) {
      attempt.reply = 429
      return route.fulfill({status:429, json:{error:'Too many requests'}})
    }
    const response = await route.fetch()
    attempt.reply = response.status()
    attempt.saved = await response.json()
    if (attempts.length === 1) {
      // The handler has committed and returned its real 201. Only the browser
      // loses the reply. It cannot tell whether the station received the POST.
      return route.abort('failed')
    }
    return route.fulfill({response})
  })
  const submit = page.locator('#request-submit')
  const form = page.locator('#request-form')
  const query = page.locator('#req-query')
  const note = page.locator('#req-note')
  const snapshot = async phase => {
    await form.evaluate(el => el.scrollIntoView({block:'center',behavior:'instant'}))
    await page.evaluate(() => document.fonts.ready)
    const layout = await form.evaluate(root => {
      const data = selector => {
        const node = root.querySelector(selector)
        const {left,right,top,bottom,width,height} = node.getBoundingClientRect()
        return {left,right,top,bottom,width,height,clip:node.scrollWidth - node.clientWidth,
          hit:node.contains(document.elementFromPoint(left + width / 2, top + height / 2))}
      }
      return {overflow:document.documentElement.scrollWidth-innerWidth, form:root.scrollWidth-root.clientWidth,
        submit:data('#request-submit'), feedback:data('#req-feedback'), query:data('#req-query')}
    })
    console.info('Receiver', width, phase, JSON.stringify(layout))
    await page.screenshot({path:output + '/' + width + '-' + phase + '.png', animations:'disabled'})
    assert.equal(layout.overflow, 0)
    assert.equal(layout.form, 0)
    for (const box of [layout.submit, layout.query, layout.feedback]) {
      assert(box.left >= 0 && box.right <= width && box.top >= 0 && box.bottom <= height)
      assert.equal(box.clip, 0)
    }
    if (phase === 'retry') assert(layout.submit.hit)
  }
  try {
    await page.goto(origin + '/?ch=cinema', {waitUntil:'domcontentloaded'})
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await page.locator('#req-listener').fill('손님 ' + width)
    await query.fill('처음 신청')
    await note.fill('첫 줄\n둘째 줄')
    const lost = page.waitForEvent('requestfailed', req => req.url() === origin + '/request')
    await submit.click()
    await lost
    assert.equal(attempts[0].reply, 201)
    assert.equal(attempts[0].saved.accepted, true)
    assert.equal(await query.inputValue(), '처음 신청')
    assert.equal(await note.inputValue(), '첫 줄\n둘째 줄')
    await note.fill('바꾼 사연')
    await page.locator('#request-submit:enabled').waitFor()
    await note.fill('첫 줄  둘째 줄')
    assert(await submit.isDisabled())
    await form.evaluate(el => el.requestSubmit())
    await snapshot('blocked')
    assert.equal(attempts.length, 1)
    await query.fill('다른 신청')
    const refused = page.waitForResponse(resp => resp.url() === origin + '/request' && resp.status() === 429)
    await submit.click()
    await refused
    await page.locator('#request-submit:enabled').waitFor()
    await snapshot('retry')
    assert.equal(await query.inputValue(), '다른 신청')
    await submit.click()
    await page.waitForFunction(() => !document.querySelector('#req-query').value)
    assert.equal(await note.inputValue(), '')
    assert.deepEqual(attempts.map(x=>x.reply), [201,429,201])
    assert.notEqual(attempts[0].saved.request_id, attempts[2].saved.request_id)
    await query.fill('처음 신청')
    await note.fill('첫 줄\n둘째 줄')
    assert(await submit.isDisabled())
    console.info('Receiver requests', width, attempts.map(x=>x.reply))
  } catch (error) {
    console.error('Receiver failure', width, error, attempts.map(a => [a.reply,a.saved?.error]))
    issues.push(String(error))
    await page.screenshot({path:output + '/' + width + '-failure.png'})
  } finally { await context.close() }
}
try {
  for (const [width,height] of [[1440,900],[390,844],[320,568]]) await exercise(width,height)
  assert.deepEqual(issues, [])
} finally { await browser.close() }
