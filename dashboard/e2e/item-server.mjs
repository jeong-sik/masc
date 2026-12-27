// Exercise the installed dashboard with the two paused Keepers in the HTTP fixture.
import { strict as assert } from 'node:assert'
import { createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { chromium } from 'playwright'

let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, output, sourceSha, keeper, ownedItem, balanceLabel } = JSON.parse(input)
input = ''
const target = new URL(origin)
assert.equal(target.hostname, '127.0.0.1')
assert.equal(target.protocol, 'http:')
assert.equal(target.origin, origin)
assert.equal(workspace, `${output}/workspace`)
const glasses = { glasses: '안경', shades: '선글라스' }
assert.ok(Object.hasOwn(glasses, ownedItem))
const other = ownedItem === 'glasses' ? 'shades' : 'glasses'
const tab = '[data-keeper-tab="portrait-candle"]'
const portrait = 'img.kp-portrait-preview[data-portrait-url]'
const keeperPath = `/keepers/${encodeURIComponent(keeper)}`
const accountPath = `/api/v1${keeperPath}/items`
const phone = { width: 360, height: 844 }
const browser = await chromium.launch({ headless: true })
const requests = []
const resources = []
const captures = []
const completed = []
let stage = 'context'
let pageErrors = 0
let sends = 0

async function capture(page, name) {
  const bytes = await page.screenshot({ path: `${output}/item-server-${name}.png`, timeout: 5000 })
  captures.push({ name: `item-server-${name}`, sha256: createHash('sha256').update(bytes).digest('hex') })
}

async function publish(passed) {
  const result = {
    source_sha: sourceSha, keeper, owned_item: ownedItem,
    scope: 'Native HTTP fixture with synthetic credit. The operator previews and drafts. Keeper tools buy and equip.',
    browser_version: browser.version(), entry_paths: completed,
    page_error_count: pageErrors, chat_submissions: sends, requests, resources, captures, stage, passed,
  }
  await writeFile(`${output}/browser-evidence.json`, JSON.stringify(result, null, 2) + '\n')
}

async function openStore(page, mobile) {
  // A named Keeper uses the shell navigation. The same destination is a link
  // on desktop and an option in the narrow screen picker.
  await page.goto(`${origin}/dashboard/#${keeperPath}/chat`)
  const nav = page.locator('[data-keeper-detail-nav]')
  if (mobile) {
    const picker = nav.getByRole('combobox')
    await picker.selectOption({ label: '초상화 · Candle' })
  } else {
    await nav.getByRole('link', { name: '초상화 · Candle' }).click()
  }
}

async function verifyAccount(page, panel, start) {
  await panel.getByText(balanceLabel, { exact: true }).waitFor()
  const outfit = panel.getByRole('region', { name: '착용 장신구' })
  await outfit.getByText(glasses[ownedItem], { exact: true }).waitFor()
  const filter = panel.getByRole('combobox', { name: '카탈로그 필터' })
  await filter.selectOption('owned')
  const catalog = panel.locator('.kp-catalog')
  const owned = catalog.getByRole('button', { name: glasses[ownedItem] + ' 미리보기', exact: true })
  await owned.waitFor()
  await catalog.getByText(/보유.*착용 중/).waitFor()
  assert.equal(await catalog.getByRole('button').count(), 1)
  await filter.selectOption('')
  await panel.locator(portrait).evaluate(img => img.decode())
  assert.ok(requests.slice(start).some(row => row.path === accountPath && row.status === 200),
    'account read for this entry')
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1),
    'the page fits the viewport')
}

async function previewAndDraft(page, panel) {
  const draft = panel.getByRole('button', { name: '대화 초안에 담기' })
  const image = panel.locator(portrait)
  const initial = await image.getAttribute('src')
  await panel.getByRole('button', { name: '왕관 미리보기', exact: true }).click()
  await panel.getByText('미리보기 · 왕관', { exact: true }).waitFor()
  assert.equal(await draft.count(), 0, 'the crown costs more than this Keeper holds')
  await panel.getByRole('button', { name: glasses[other] + ' 미리보기', exact: true }).click()
  await panel.getByText('미리보기 · ' + glasses[other], { exact: true }).waitFor()
  await page.waitForFunction(({ previous, item, selector }) => {
    const img = document.querySelector(selector)
    return img && img.src !== previous && img.complete && img.naturalWidth > 0
      && new URL(img.dataset.portraitUrl, location.href).searchParams.get('preview') === item
  }, { previous: initial, item: other, selector: tab + ' ' + portrait })
  await image.evaluate(img => img.decode())
  await draft.scrollIntoViewIfNeeded()
  await capture(page, 'preview')
  await draft.click()
  const text = page.getByRole('textbox', { name: 'Keeper 대화 입력', exact: true })
  await text.waitFor()
  assert.equal(await text.inputValue(), `${other} 장신구를 최대 0 milli-Candle에 구매하고 착용해 줘.`)
  await capture(page, 'draft')
}

async function journey(name, viewport, mobile) {
  const context = await browser.newContext({ viewport })
  let page
  try {
    stage = name + '-sign-in'
    await context.route('**/*', route => new URL(route.request().url()).origin === origin
      ? route.continue() : route.abort('blockedbyclient'))
    // As in the installed Patchbay check, use the workspace's local login.
    const key = (await readFile(`${workspace}/.masc/auth/local-operator.key`, 'utf8')).trim()
    const login = await context.request.post(origin + '/api/v1/auth/local-login', {
      headers: { origin }, data: { key }, maxRedirects: 0,
    })
    assert.equal(login.status(), 200)
    page = await context.newPage()
    page.setDefaultTimeout(15000)
    page.on('pageerror', () => { pageErrors++ })
    const started = performance.now()
    const pending = new Map()
    page.on('request', request => {
      const url = new URL(request.url())
      if (url.origin !== origin) return
      if (request.method() === 'POST' && url.pathname === '/api/v1/keepers/chat/stream') sends++
      // Keep asset failures separate from API refusals. Never record query
      // parameters, request bodies, headers or browser storage.
      const row = {
        stage, at_ms: Math.round(performance.now() - started), type: request.resourceType(),
        asset: url.pathname.startsWith('/dashboard/assets/') ? url.pathname.slice('/dashboard/assets/'.length) : null,
        status: null,
      }
      resources.push(row)
      pending.set(request, row)
    })
    page.on('response', response => {
      const row = pending.get(response.request())
      if (row) row.status = response.status()
      pending.delete(response.request())
      const url = new URL(response.url())
      if (url.origin === origin && url.pathname.startsWith('/api/')) {
        requests.push({ path: url.pathname, status: response.status() })
      }
    })
    page.on('requestfailed', request => pending.delete(request))
    const panel = page.locator(tab)
    const start = requests.length
    stage = name + '-navigation'
    await openStore(page, mobile)
    stage = name + '-account'
    await verifyAccount(page, panel, start)
    await capture(page, name)
    if (mobile) {
      stage = name + '-reload'
      const after = requests.length
      await page.reload()
      await verifyAccount(page, panel, after)
      if (name === 'landscape') {
        await capture(page, 'landscape-reloaded')
        stage = 'retained-portrait'
        await page.setViewportSize(phone)
        await verifyAccount(page, panel, after)
        await capture(page, 'retained-portrait')
      }
    } else {
      stage = name + '-preview-and-draft'
      await previewAndDraft(page, panel)
    }
    completed.push(name)
  } catch (error) {
    if (page && !page.isClosed()) {
      await capture(page, 'failure').catch(() => console.error('Item failure screenshot unavailable'))
    }
    // Keep the browser's private diagnostics out of CI logs and artifacts.
    throw new Error(`Item browser failed at ${stage} (${error.name})`)
  } finally {
    await context.close()
  }
}

let finished = false
try {
  await journey('desktop', { width: 1280, height: 900 }, false)
  await journey('mobile', phone, true)
  await journey('landscape', { width: 740, height: 360 }, true)
  stage = 'cleanup'
  await browser.close()
  stage = 'request-results'
  assert.equal(pageErrors, 0)
  assert.equal(sends, 0)
  assert.equal(resources.filter(row => row.status === 429).length, 0, 'rate-limited dashboard requests')
  stage = 'complete'
  await publish(true)
  finished = true
} finally {
  if (!finished) {
    await browser.close().finally(() => publish(false))
  }
}
