// Run from dashboard/ with a destination outside the source tree. No application server or credentials.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium, webkit } from 'playwright'
import { build, preview } from 'vite'

const out = resolve(process.argv[2])
await mkdir(out, { recursive: true })
const dist = await mkdtemp(join(tmpdir(), 'lanes-preview-'))
const report = { commit: process.env.GITHUB_SHA, results: [], failures: [] }
const record = entry => { report.results.push(entry); console.log(JSON.stringify(entry)) }

async function exercise(page, id, width, height, keepers, flows) {
  await page.setViewportSize({ width, height })
  await page.evaluate(args => window.probe.show(...args), [id, keepers, flows])
  const measured = await page.evaluate(() => window.probe.measure())
  const { boxes, errors, overflow, stage } = measured
  const visible = boxes.filter(({ box }) => box !== null && box.x >= 0 && box.y >= 0 &&
    box.width > 0 && box.height > 0 && box.x + box.width <= width && box.y + box.height <= height)
  const label = id + '-' + width + '-' + keepers
  record({ label, stage, overflow, errors, visible: visible.length, all: boxes.length })
  const png = await page.screenshot({ path: join(out, label + '.png') })
  assert.deepEqual(errors, [])
  assert.equal(overflow, 0)
  assert.deepEqual(stage, [width, height])
  if (width === 1600 && keepers === 59) {
    // The catalogue's 16:9 preview, from the synthetic screen only.
    const data = await page.evaluate(async source => {
      const image = new Image()
      image.src = 'data:image/png;base64,' + source
      await image.decode()
      const canvas = document.createElement('canvas')
      canvas.width = 400
      canvas.height = 225
      const c = canvas.getContext('2d')
      c.imageSmoothingQuality = 'high'
      c.drawImage(image, 0, 0, 400, 225)
      return canvas.toDataURL('image/webp', 0.91).split(',')[1]
    }, png.toString('base64'))
    await writeFile(join(out, id + '.webp'), Buffer.from(data, 'base64'))
  }
  if (keepers === 0) return
  for (const kind of ['ask', 'flow', 'keeper']) {
    const item = visible.find(i => i.thing.kind === kind)
    assert.ok(item, label + ': no visible ' + kind)
    const { thing, box } = item
    const x = box.x + box.width / 2, y = box.y + box.height / 2
    await page.mouse.click(x, y)
    const last = await page.evaluate(() => window.probe.measure().opening.at(-1))
    assert.deepEqual(last, thing, label + ': press on ' + JSON.stringify({ thing, box, last }))
  }
  await page.mouse.move(0, 0)
}

async function isolated(browser, url, exercisePage) {
  const context = await browser.newContext({ reducedMotion: 'reduce', locale: 'ko-KR' })
  try {
    const page = await context.newPage()
    page.on('pageerror', err => report.failures.push(err.message))
    await page.route('**/*', route => new URL(route.request().url()).origin === url.origin ? route.continue() : route.abort())
    await page.goto(url.href)
    await page.waitForFunction(() => window.probe)
    return await exercisePage(page)
  } finally { await context.close() }
}

async function run(engine, url) {
  const browser = await engine.launch(engine === chromium ? { args: ['--enable-unsafe-swiftshader'] } : {})
  try {
    const ids = await isolated(browser, url, async page => {
      for (const [width, height] of [[1670, 950], [980, 800], [390, 844], [844, 390], [1670, 950]]) {
        await page.setViewportSize({ width, height })
        await page.evaluate(() => window.probe.settle())
        const { viewport, screen, short, mobile } = await page.evaluate(() => window.probe.measure())
        const reading = { browser: engine.name(), window: [width, height], screen, short, mobile, viewport }
        record(reading)
        try {
          assert.deepEqual(viewport, [width, height])
          if (Math.min(...screen) > 0) assert.equal(short, Math.min(...screen))
          if (width === 1670 || width === 390) assert.equal(mobile, width === 390)
        } catch (error) { report.failures.push({ ...reading, reason: error.message }) }
      }
      return page.evaluate(() => window.probe.ids)
    })
    if (engine !== chromium) return
    for (const id of ids) await isolated(browser, url, async page => {
      for (const size of [[1600, 900, 59, 17], [1040, 504, 140, 45], [1304, 730, 4, 2], [1304, 730, 0, 0]]) {
        try { await exercise(page, id, ...size) }
        catch (error) { report.failures.push(id + ': ' + error.message); console.error(error) }
      }
    })
  } finally { await browser.close() }
}

let server
try {
  // The same Relay and virtual modules as the dashboard unit tests, with Vite's real fonts and CSS.
  await build({ configFile: resolve('vitest.config.ts'), build: {
    outDir: dist, minify: false, rollupOptions: { input: resolve('e2e/lanes-stage.html') },
    assetsInlineLimit: 0, target: 'es2022',
  } })
  server = await preview({ configFile: false, build: { outDir: dist }, preview: { host: '127.0.0.1', port: 0 } })
  const url = new URL('e2e/lanes-stage.html', server.resolvedUrls.local[0])
  for (const engine of [chromium, webkit]) await run(engine, url)
  assert.deepEqual(report.failures, [])
} finally {
  await writeFile(join(out, 'report.json'), JSON.stringify(report, null, 2))
  await server?.close()
  await rm(dist, { recursive: true, force: true })
}
