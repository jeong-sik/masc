import { build, preview } from 'vite'
import tailwind from '@tailwindcss/vite'
import { chromium, firefox, webkit } from 'playwright'
import assert from 'node:assert/strict'
import { resolve, join } from 'node:path'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'

const out = resolve(process.argv[2])
await mkdir(out, { recursive: true })
const dist = await mkdtemp(join(tmpdir(), 'keeper-roster-'))
const report = { commit: process.env.GITHUB_SHA, cases: [], failures: [] }

async function exercise(browser, engine, url, accept) {
  const context = await browser.newContext({ locale: 'ko-KR', viewport: { width: 1360, height: 830 }, reducedMotion: 'reduce' })
  const name = engine.name() + (accept ? '-accept' : '-decline')
  const entry = { name }
  report.cases.push(entry)
  try {
    const page = await context.newPage()
    page.setDefaultTimeout(12000)
    page.on('pageerror', error => report.failures.push({ name, error: error.message }))
    await page.route('**/*', route => {
      const where = new URL(route.request().url())
      if (where.origin !== url.origin) return route.abort()
      if (where.pathname.startsWith('/api/') || route.request().method() !== 'GET') {
        return route.fulfill({ status: 503, contentType: 'application/json', body: '{}' })
      }
      return route.continue()
    })
    await page.goto(url.href)
    const row = id => page.locator(`.kp-roster-row[data-keeper="${id}"]`)
    const grip = id => page.locator(`.kp-roster-row[data-keeper="${id}"] + .kp-roster-grip`)
    const from = grip('ada'), to = grip('cy')
    await from.waitFor()
    await to.waitFor()
    await page.evaluate(() => document.fonts.ready)
    const src = await from.boundingBox(), dst = await to.boundingBox()
    const start = await row('ada').getAttribute('data-group-key')
    const target = await row('cy').getAttribute('data-group-key')
    Object.assign(entry, { src, dst, start, target })
    assert.ok(start && target && start !== target)
    const x = src.x + src.width / 2, y = src.y + src.height / 2, end = dst.y + dst.height / 2
    assert.equal(x, dst.x + dst.width / 2)
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x, end, { steps: 18 })
    await page.mouse.move(x, end)
    await page.screenshot({ path: join(out, name + '-hover.png'), clip: { x: 0, y: 0, width: 300, height: 740 } })
    await page.mouse.up()
    await page.waitForFunction(() => window.rosterProbe.observe().sent.length > 0)
    const pending = await page.evaluate(() => window.rosterProbe.observe())
    assert.deepEqual(pending.sent, [{ name: 'ada', group: 'ops' }])
    assert.equal(pending.group, 'art')
    await page.waitForFunction(({ group }) => document.querySelector('.kp-roster-row[data-keeper="ada"]')?.dataset.groupKey === group, { group: target })
    await page.evaluate(success => window.rosterProbe.answer(success), accept)
    await page.waitForFunction(({ group }) => {
      const row = document.querySelector('.kp-roster-row[data-keeper="ada"]')
      return row?.dataset.groupKey === group && !row.hasAttribute('data-moving') && row.nextElementSibling?.matches('.kp-roster-grip')
    }, { group: accept ? target : start })
    const result = await page.evaluate(() => window.rosterProbe.observe())
    Object.assign(entry, result)
    assert.deepEqual(result.sent, pending.sent)
    assert.equal(result.group, accept ? 'ops' : 'art')
    assert.equal(result.reads, accept ? 1 : 0)
    await page.screenshot({ path: join(out, name + '-after.png'), clip: { x: 0, y: 0, width: 300, height: 740 } })
  } catch (e) {
    report.failures.push({ name, error: e.message })
    console.error(e)
    const page = context.pages()[0]
    if (page) {
      entry.observed = await page.evaluate(() => window.rosterProbe?.observe()).catch(() => null)
      await page.screenshot({ path: join(out, name + '-failed.png') }).catch(() => {})
    }
  } finally { console.log(JSON.stringify(entry)); await context.close() }
}
async function keeperView(browser, engine, url) {
  const context = await browser.newContext({ locale: 'ko-KR', viewport: {width: 1360, height: 830}, reducedMotion: 'reduce' })
  const entry = { name: engine.name() + '-full-keeper' }
  report.cases.push(entry)
  try {
    const page = await context.newPage()
    page.setDefaultTimeout(15000)
    page.on('pageerror', error => report.failures.push({ name: entry.name, error: error.message }))
    await page.route('**/*', route => new URL(route.request().url()).origin === url.origin ? route.continue() : route.abort())
    await page.goto(new URL('keeper-view.html', url).href)
    await page.locator('[data-workspace="keepers"] .kp-roster-row[data-keeper="ada"]').waitFor()
    const row = page.locator('.kp-roster-row[data-keeper="ada"]')
    const grip = page.locator('.kp-roster-row[data-keeper="ada"] + .kp-roster-grip')
    await page.evaluate(() => window.keeperProbe.prepare())
    await page.evaluate(() => document.fonts.ready)
    const search = page.locator('.kp-root input[type=search]').first()
    await search.fill('ada')
    await page.locator('.kp-roster-row[data-keeper="cy"]').waitFor({state: 'hidden'})
    await row.waitFor()
    await search.clear()
    await page.locator('.kp-roster-row[data-keeper="cy"]').waitFor()
    entry.visible = await page.locator('.kp-roster-row[data-keeper]').count()
    assert.equal(entry.visible, 4)
    entry.overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    assert.equal(entry.overflow, 0)
    await row.scrollIntoViewIfNeeded()
    Object.assign(entry, { row: await row.boundingBox(), grip: await grip.boundingBox() })
    entry.hit = await row.evaluate(node => {
      const r = node.getBoundingClientRect()
      const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)
      const containers = []
      for (let el = node; el; el = el.parentElement) {
        const { height, width, top } = el.getBoundingClientRect()
        containers.push([el.className, top, width, height, getComputedStyle(el).overflow])
      }
      return { reaches: node.contains(hit), element: hit?.tagName, containers }
    })
    assert.ok(entry.hit.reaches, 'The Keeper row must receive pointer input at its center')
    await page.screenshot({path: join(out, entry.name + '.png')})
    await grip.getByRole('button').click()
    const addGroup = page.getByRole('menuitem', { name: '새 그룹…' })
    await addGroup.waitFor()
    await addGroup.hover()
    entry.item = await addGroup.boundingBox()
    await page.screenshot({path: join(out, entry.name + '-menu.png')})
    await page.keyboard.press('Escape')
    await addGroup.waitFor({ state: 'hidden' })
  } catch (e) {
    report.failures.push({name: entry.name, error: e.message})
    console.error(e)
    const page = context.pages()[0]
    if (page) await page.screenshot({ path: join(out, entry.name + '-failed.png') }).catch(() => {})
  } finally { console.log(JSON.stringify(entry)); await context.close() }
}
async function scenario(browser, engine, url, task, journey) {
  const context = await browser.newContext({ locale: 'ko-KR', viewport: { width: 1360, height: 830 }, reducedMotion: 'reduce' })
  const entry = { name: engine.name() + '-' + task }
  report.cases.push(entry)
  const page = await context.newPage()
  const capture = () => page.screenshot({ path: join(out, entry.name + '.png') })
  try {
    page.setDefaultTimeout(12000)
    page.on('pageerror', error => report.failures.push({ name: entry.name, error: error.message }))
    await page.route('**/*', route => new URL(route.request().url()).origin === url.origin ? route.continue() : route.abort())
    await page.goto(url.href)
    await journey(page, entry)
    await capture()
  } catch (e) {
    report.failures.push({ name: entry.name, error: e.message })
    console.error(e)
    await capture().catch(() => {})
  } finally { console.log(JSON.stringify(entry)); await context.close() }
}

async function partial(page, entry) {
  const row = page.locator('.kp-roster-row[data-keeper="ada"]')
  await row.waitFor()
  entry.previous = await row.getAttribute('data-group-key')
  await page.getByRole('button', { name: 'ada 그룹 옮기기' }).click()
  await page.getByRole('menuitem', { name: '새 그룹…' }).click()
  const form = page.getByTestId('keeper-new-group')
  await form.getByRole('textbox').fill('Night Shift')
  entry.form = await form.boundingBox()
  await page.screenshot({ path: join(out, entry.name + '-form.png') })
  await form.getByRole('textbox').press('Enter')
  await page.waitForFunction(() => window.rosterProbe.observe().reads > 0)
  await page.waitForFunction(group => {
    const r = document.querySelector('.kp-roster-row[data-keeper="ada"]')
    return r?.dataset.groupKey === group && !r.hasAttribute('data-moving')
  }, entry.previous)
  Object.assign(entry, await page.evaluate(() => window.rosterProbe.observe()))
  assert.deepEqual(entry.created, ['night-shift'])
  assert.deepEqual(entry.changes, [{ kind: 'created', groupId: 'night-shift' }])
  assert.deepEqual(entry.sent, Array.from({ length: 2 }, () => ({ name: 'ada', group: 'night-shift' })))
  assert.equal(entry.toast, 'error')
  assert.equal(entry.group, 'art')
  assert.equal(entry.reads, 1)
  assert.equal(await form.count(), 0)
  assert.equal(await page.locator('.kp-roster-row[data-group-key=":night-shift"]').count(), 0)
  await page.screenshot({ path: join(out, entry.name + '-unassigned.png') })
  await page.evaluate(() => window.rosterProbe.unlock())
  await page.getByRole('button', { name: 'ada 그룹 옮기기' }).click()
  await page.getByRole('menuitem', { name: '새 그룹…' }).click()
  await form.getByRole('textbox').fill('Night Shift')
  await form.getByRole('textbox').press('Enter')
  await page.waitForFunction(() => window.rosterProbe.observe().reads === 2)
  await page.locator('.kp-roster-row[data-keeper="ada"][data-group-key=":night-shift"]:not([data-moving])').waitFor()
  entry.retry = await page.evaluate(() => window.rosterProbe.observe())
  assert.deepEqual(entry.retry.created, ['night-shift'])
  assert.deepEqual(entry.retry.sent, [...entry.sent, { name: 'ada', group: 'night-shift' }])
  assert.deepEqual(entry.retry.changes, [...entry.changes, { kind: 'updated', keeperName: 'ada', groupId: 'night-shift' }])
  assert.equal(entry.retry.group, 'night-shift')
  assert.equal(entry.retry.toast, 'success')
}

async function addons(page, entry) {
  const search = page.getByTestId('addon-filter-input')
  const press = page.locator('button[data-module-id="press"]')
  const atlas = page.locator('button[data-module-id="atlas"]')
  await press.waitFor()
  await atlas.waitFor()
  await page.evaluate(() => document.fonts.ready)
  await page.keyboard.press('/')
  await page.waitForFunction(() => document.activeElement?.dataset.testid === 'addon-filter-input')
  await search.fill('ATLAS')
  await press.waitFor({state: 'hidden'})
  await atlas.waitFor()
  entry.filtered = await page.locator('button[data-module-id]').count()
  assert.equal(entry.filtered, 1)
  await search.press('Escape')
  await press.waitFor()
  assert.equal(await search.inputValue(), '')
  await press.click()
  await page.locator('button[data-module-id="press"][aria-pressed="true"]').waitFor()
  await page.getByRole('button', { name: '연결도', exact: true }).click()
  await page.locator('[data-testid="addon-rack"][data-view="diagram"]').waitFor()
  await atlas.click()
  await page.locator('button[data-module-id="atlas"][aria-pressed="true"]').waitFor()
  entry.press = await press.boundingBox()
  entry.atlas = await atlas.boundingBox()
  entry.overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
  assert.equal(entry.overflow, 0)
}

let server
try {
  await build({ configFile: resolve('vitest.config.ts'), plugins: [tailwind()], build: {
    outDir: dist, minify: false, rollupOptions: { input: [resolve('e2e/roster-stage.html'), resolve('e2e/keeper-view.html')] },
    assetsInlineLimit: 0, target: 'es2022',
  } })
  server = await preview({ configFile: false, build: { outDir: dist }, preview: { host: '127.0.0.1', port: 0 } })
  const url = new URL('e2e/roster-stage.html', server.resolvedUrls.local[0])
  for (const engine of [chromium, firefox, webkit]) {
    const browser = await engine.launch()
    try {
      await keeperView(browser, engine, url)
      await exercise(browser, engine, url, true)
      await exercise(browser, engine, url, false)
      await scenario(browser, engine, url, 'partial', partial)
      await scenario(browser, engine, new URL('keeper-view.html?addons', url), 'addons', addons)
    } finally { await browser.close() }
  }
  assert.deepEqual(report.failures, [])
} finally {
  await writeFile(join(out, 'report.json'), JSON.stringify(report, null, 2))
  await server?.close()
  await rm(dist, { recursive: true, force: true })
}
