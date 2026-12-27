import { strict as assert } from 'node:assert'
import { mkdtemp } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
  outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
} }
await build(config)
const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
const origin = new URL(service.resolvedUrls.local[0]).origin
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of ['short', 'near', 'separate']) {
    const context = await browser.newContext({ viewport: { width: 1040, height: 1000 } })
    try {
      await context.route('**/*', route => new URL(route.request().url()).origin === origin
        ? route.continue() : route.abort('blockedbyclient'))
      const page = await context.newPage()
      const errors = []
      page.on('pageerror', error => errors.push(error.name))
      await page.goto(origin + '/e2e/measure-wiki-input.html?mode=' + mode)
      const editor = page.getByRole('textbox', { name: '본문' })
      const retry = page.getByRole('button', { name: /내 수정본 저장/ })
      await retry.waitFor()
      await page.waitForFunction(() => !document.querySelector('.kn-btn-warn').disabled)
      await editor.evaluate(el => { el.focus(); el.setSelectionRange(0, 0) })
      const keys = mode === 'short' ? ['a', 'Enter', 'b', 'Enter', 'c', 'Enter', 'd', 'Enter'] : [...'abcdefgh']
      for (const [i, key] of keys.entries()) {
        await page.keyboard.press(key)
        await page.waitForFunction(n => window.receipt.series.length === n, i + 1)
      }
      await retry.click()
      const result = await page.evaluate(() => window.receipt)
      console.log('WIKI_MEASURE ' + JSON.stringify({ mode, browser: browser.version(), ...result }))
      assert.deepEqual(errors, [])
      assert.ok(result.series.every(row => row[3]))
      assert.deepEqual(result.submission, {
        matched: true, version: 9, hash: 'other', prefix: mode === 'short' ? 'a\nb\nc\nd\n' : 'abcdefgh',
      })
    } finally {
      await context.close()
    }
  }
} finally {
  await browser.close()
  await service.close()
}
