/** Run from dashboard with node e2e/flow-frames.mjs. Needs Playwright Chromium, no server or login. */
import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

async function checkQuestion(page, view) {
  const selector = view === 'cult' ? '.letter:not([hidden]) p' : '.slip:not(.folded) p'
  const change = async text => {
    const target = await page.evaluate(value => window.question(value), text)
    await page.waitForFunction(({ selector, text }) => {
      const host = document.getElementById('stage').firstElementChild
      return host.shadowRoot.querySelector(selector)?.textContent === text
    }, { selector, text })
    const bounds = await page.locator('#stage ' + selector).evaluate(el => {
      const box = el.getBoundingClientRect()
      const parent = el.closest('.letter, .slip')
      const head = parent.querySelector('h2, h3').getBoundingClientRect()
      const foot = parent.querySelector('.foot')
      const end = (foot ?? parent).getBoundingClientRect()
      const style = getComputedStyle(el)
      return {
        x: box.x + box.width / 2, y: box.y + box.height / 2, width: box.width, height: box.height,
        headGap: box.top - head.bottom, bottomGap: (foot ? end.top : end.bottom) - box.bottom,
        overflow: el.scrollWidth - el.clientWidth, size: parseFloat(style.fontSize),
        line: parseFloat(style.lineHeight), clamped: Number(style.webkitLineClamp) > 0,
      }
    })
    console.log(JSON.stringify({ view, question: target.id, ...bounds }))
    assert.ok(bounds.width > 0 && bounds.height >= bounds.line - 1, view + ' hid the question')
    assert.ok(bounds.headGap >= 0 && bounds.bottomGap >= 0 && bounds.overflow <= 1, view + ' covered a question control')
    return { target, ...bounds }
  }
  const first = await change('보낼까요?')
  const long = await change('소식이도착한후어느쪽으로전할까요'.repeat(32))
  assert.ok(!first.clamped && long.clamped && first.size > long.size, view + ' did not adapt to wrapping')
  const before = await page.evaluate(() => window.frameProbe().opens)
  await page.mouse.click(long.x, long.y)
  await page.waitForFunction(n => window.frameProbe().opens > n, before)
  assert.deepEqual(await page.evaluate(() => window.frameProbe().opened), long.target)
  const last = await change('다시 열까요?')
  assert.ok(!last.clamped && last.size === first.size, view + ' retained a stale question size')
}

export async function checkFlowFrames(browser, base) {
  const initial = { width: 1304, height: 730 }
  const resized = { width: 1040, height: 620 }
  const opaque = new Set(['glass', 'ink'])
  const ambient = new Set(['quiet', 'dusk'])
  // The first page supplies the same ordered catalogue used by the picker.
  let views
  for (let index = 0; !views || index < views.length; index++) {
    const context = await browser.newContext({ viewport: initial, reducedMotion: 'reduce', deviceScaleFactor: 1 })
    try {
      const page = await context.newPage()
      const failures = []
      page.on('pageerror', error => failures.push(error.message))
      const url = new URL('e2e/flow-frames.html', base)
      await page.route('**/*', route => new URL(route.request().url()).origin === url.origin ? route.continue() : route.abort())
      await page.goto(url.href)
      if (!views) {
        views = await page.evaluate(() => window.frameViews)
        for (const name of opaque) assert.ok(views.includes(name), 'missing ' + name)
      }
      const view = views[index]
      // Include every registered drawing in the same read-only host. Each
      // gets a fresh document with no workspace, cards or edit callbacks.
      await page.evaluate(options => window.mountView(options), { id: view, opaque: opaque.has(view), ambient: ambient.has(view) })
      for (const size of opaque.has(view) || ambient.has(view) ? [initial, resized] : [initial]) {
        await page.setViewportSize(size)
        await page.waitForFunction(({ width, height }) => {
          const state = window.frameProbe?.()
          return state?.visible && state.width === width && state.height === height && state.box
        }, size)
        const state = await page.evaluate(() => window.frameProbe())
        if (opaque.has(view)) assert.equal(state.visibleAtMount, false, view + ' exposed the empty opaque buffer')
        assert.equal(state.sheets, 0, view + ' installed styles in the host document')
        console.log({ view, ...state })
      }
      const { target, box } = await page.evaluate(() => window.frameProbe())
      if (ambient.has(view)) {
        const result = await page.evaluate(() => window.finishTurn())
        console.log({ view, ...result })
        assert.equal(result.ticks, 0, view + ' repainted an unchanged scene for a clock tick')
        assert.equal(result.updates, 1, view + ' should repaint once for a scene change')
        assert.equal(result.needsAnotherFrame, false, view + ' requested animation')
        assert.equal(result.changed, true, view + ' did not show the end of the turn')
        assert.deepEqual(result.box, box, view + ' shifted the target after a turn')
      }
      await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
      await page.waitForFunction(() => window.frameProbe().opened !== null)
      assert.deepEqual(await page.evaluate(() => window.frameProbe().opened), target)
      if (opaque.has(view) || view === 'cult') {
        // Keep one flow focused across renames. Wait for the actual DOM transition,
        // including renderers that prepare a new scene over several draws.
        const name = '모두가전해준소식'.repeat(12)
        const label = page.locator('#stage .flow-caption')
        await page.evaluate(name => window.focusTitle(name), name)
        await label.waitFor({ state: 'visible' })
        const bounds = await label.evaluate(el => {
          const { left, top, right, bottom } = el.getBoundingClientRect()
          return {
            left, top, right, bottom, text: el.textContent,
            overflow: el.scrollWidth - el.clientWidth, extraHeight: el.scrollHeight - el.clientHeight,
          }
        })
        assert.ok(bounds.text.includes(name), view + ' omitted part of a clipped title')
        const { width, height } = page.viewportSize()
        assert.ok(bounds.left >= 0 && bounds.top >= 0 && bounds.right <= width && bounds.bottom <= height, view + ' caption outside')
        assert.ok(bounds.overflow <= 1 && bounds.extraHeight <= 1, view + ' clipped its caption')
        await page.evaluate(() => window.focusTitle('소식…'))
        await label.waitFor({ state: 'hidden' })
      }
      if (view === 'machine') {
        const tag = await page.locator('#stage .tag').first().boundingBox()
        assert.ok(tag, 'no delivery tag')
        const openAt = async x => {
          const before = await page.evaluate(() => window.frameProbe().opens)
          await page.mouse.click(x, tag.y + tag.height / 2)
          await page.waitForFunction(n => window.frameProbe().opens > n, before)
          return page.evaluate(() => window.frameProbe().opened)
        }
        const centre = await openAt(tag.x + tag.width / 2)
        const edge = await openAt(tag.x + tag.width - 1)
        console.log({ view, tag, centre, edge })
        assert.equal(centre.kind, 'flow')
        assert.deepEqual(edge, centre)
      }
      if (view === 'machine' || view === 'cult') await checkQuestion(page, view)
      assert.deepEqual(await page.evaluate(() => window.closeView()), { mounted: 0, fonts: 0, sheets: 0 })
      assert.deepEqual(failures, [])
    } finally { await context.close() }
  }
}

async function run() {
  const dist = await mkdtemp(join(tmpdir(), 'flow-frames-'))
  let server, browser
  try {
    await build({ configFile: false, build: {
      outDir: dist, target: 'es2022', rollupOptions: { input: resolve('e2e/flow-frames.html') },
    } })
    server = await preview({ configFile: false, build: { outDir: dist }, preview: { host: '127.0.0.1', port: 0 } })
    browser = await chromium.launch({ args: ['--enable-unsafe-swiftshader'] })
    await checkFlowFrames(browser, server.resolvedUrls.local[0])
  } finally {
    await browser?.close()
    await server?.close()
    await rm(dist, { recursive: true, force: true })
  }
}

if (resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await run()
