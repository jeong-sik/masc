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
let server
try {
  await build({ configFile: resolve('vitest.config.ts'), plugins: [tailwind()], build: {
    outDir: dist, minify: false, rollupOptions: { input: resolve('e2e/roster-stage.html') },
    assetsInlineLimit: 0, target: 'es2022',
  } })
  server = await preview({ configFile: false, build: { outDir: dist }, preview: { host: '127.0.0.1', port: 0 } })
  const url = new URL('e2e/roster-stage.html', server.resolvedUrls.local[0])
  for (const engine of [chromium, firefox, webkit]) {
    const browser = await engine.launch()
    try {
      await exercise(browser, engine, url, true)
      await exercise(browser, engine, url, false)
    } finally { await browser.close() }
  }
  assert.deepEqual(report.failures, [])
} finally {
  await writeFile(join(out, 'report.json'), JSON.stringify(report, null, 2))
  await server?.close()
  await rm(dist, { recursive: true, force: true })
}
