import { strict as assert } from 'node:assert'
import { mkdtemp } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const outDir = await mkdtemp(join(tmpdir(), 'wiki-reader-'))
const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
  outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
} }
await build(config)
const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
const origin = new URL(service.resolvedUrls.local[0]).origin
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of ['single', 'burst', 'blocked', 'broken']) {
    const context = await browser.newContext({ viewport: { width: 1040, height: 1000 } })
    try {
      await context.route('**/*', route => {
        const u = new URL(route.request().url())
        if (u.origin !== origin) return route.abort('blockedbyclient')
        if (mode === 'broken' && u.pathname.includes('wiki-diff-worker')) {
          return route.fulfill({ contentType: 'text/javascript', body: "throw new Error('no comparison')" })
        }
        return route.continue()
      })
      const page = await context.newPage()
      const errors = []
      page.on('pageerror', error => {
        if (mode !== 'broken' || error.message !== 'no comparison') errors.push(error.name)
      })
      await page.addInitScript(mode => {
        window.work = []
        window.Worker = class extends Worker {
          constructor(...args) {
            if (mode === 'blocked') throw new DOMException('unavailable', 'SecurityError')
            super(...args)
            this.addEventListener('message', () => window.work.push(['done', performance.now()]))
          }
          postMessage(pair) {
            window.work.push(['input', performance.now(), pair.draft.length])
            super.postMessage(pair)
          }
        }
      }, mode)
      await page.goto(origin + '/e2e/measure-wiki-input.html?mode=separate')
      const editor = page.getByRole('textbox', { name: '본문' })
      const retry = page.getByRole('button', { name: /내 수정본 저장/ })
      const panel = page.getByRole('region', { name: '초안으로 바뀌는 내용' })
      await retry.waitFor()
      await page.waitForFunction(() => !document.querySelector('.kn-btn-warn').disabled)
      await panel.hover()
      await page.mouse.wheel(0, 1540)
      await page.waitForFunction(() => document.querySelector('.kn-diff-box').scrollTop >= 1500)
      const input = mode === 'burst' ? 'abcdefgh' : 'a'
      await editor.evaluate((el, input) => {
        el.focus()
        el.setSelectionRange(0, 0)
        const box = document.querySelector('.kn-diff-box')
        const retry = document.querySelector('.kn-btn-warn')
        const starts = []
        const initial = box.scrollTop
        window.work = []
        let busy = false
        let allowed = false
        let min = initial
        el.addEventListener('input', () => starts.push(performance.now()), { capture: true })
        const watcher = new MutationObserver(() => {
          const panel = document.querySelector('.kn-diff-box')
          min = Math.min(min, panel.scrollTop)
          if (panel.ariaBusy === 'true') {
            busy = true
            if (!retry.disabled) allowed = true
          }
          if (starts.length !== input.length || retry.disabled) return
          const content = panel.querySelector('.kn-diff-added')
          if (!content || !content.textContent.includes(input + '0.')) return
          watcher.disconnect()
          const end = performance.now()
          const elapsed = n => +(n - starts[0]).toFixed(1)
          window.reading = {
            initial, min, end: panel.scrollTop, busy, allowed, focus: document.activeElement === el,
            total: elapsed(end), last: +(end - starts.at(-1)).toFixed(1),
            work: window.work.map(([type, time, size]) => [type, elapsed(time), size]),
            local: panel.textContent.includes('이 창에서 비교합니다.'),
          }
        })
        watcher.observe(document.getElementById('app'), {
          subtree: true, characterData: true, attributes: true, childList: true,
        })
      }, input)
      await page.keyboard.type(input)
      await page.waitForFunction(() => Boolean(window.reading))
      await retry.focus()
      await page.keyboard.press('Enter')
      await page.waitForFunction(() => Boolean(window.replyWithNext))
      const focused = () => panel.evaluate(el => document.activeElement === el)
      for (let i = 0; i < 6 && !await focused(); i++) await page.keyboard.press('Shift+Tab')
      assert.ok(await focused())
      const oldScroll = await panel.evaluate(el => el.scrollTop)
      await page.evaluate(() => window.replyWithNext())
      await page.getByRole('button', { name: /버전 10에 내 수정본 저장/ }).waitFor()
      const held = await focused()
      const reset = await panel.evaluate(el => el.scrollTop)
      await page.keyboard.press('PageDown')
      if (held) await page.waitForFunction(() => document.querySelector('.kn-diff-box').scrollTop > 0)
      const advanced = await panel.evaluate(el => el.scrollTop > 0)
      console.log('WIKI_KEY ' + JSON.stringify({ mode, oldScroll, held, reset, advanced }))
      const { reading, saved } = await page.evaluate(() => ({ reading: window.reading, saved: window.receipt.submission }))
      assert.equal(reading.focus, true)
      assert.equal(reset, 0)
      assert.equal(reading.allowed, false)
      assert.equal(reading.local, ['blocked', 'broken'].includes(mode))
      assert.equal(saved.matched, true)
      assert.equal(saved.version, 9)
      assert.equal(saved.hash, 'other')
      assert.ok(saved.prefix.startsWith(input))
      assert.deepEqual(errors, [])
      console.log('WIKI_PANEL ' + JSON.stringify({ mode, browser: browser.version(), ...reading, matched: saved.matched }))
    } finally {
      await context.close()
    }
  }
} finally {
  await browser.close()
  await service.close()
}
