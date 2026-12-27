import { strict as assert } from 'node:assert'
import { mkdtemp, readFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const originals = new Map([
  [resolve('src/workspaces/knowledge/wiki-conflict.ts'), 'e2e/measure-wiki-original.ts.txt'],
  [resolve('src/workspaces/knowledge/knowledge.css'), 'e2e/measure-wiki-original.css.txt'],
])
const services = new Map()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of ['before', 'after']) {
    const replaced = new Set()
    const snapshot = {
      name: 'source-before', enforce: 'pre',
      load(id) {
        const path = originals.get(id.split('?')[0])
        if (!path) return null
        replaced.add(path)
        return readFile(path, 'utf8')
      },
    }
    const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
    const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
      outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
    } }
    await build({ ...config, plugins: mode === 'before' ? [snapshot] : [] })
    assert.equal(replaced.size, mode === 'before' ? originals.size : 0)
    const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
    services.set(mode, service)
  }
  const order = ['before', 'after']
  for (let round = 1; round <= 4; round++) {
    for (const mode of round % 2 ? order : [...order].reverse()) {
      const origin = new URL(services.get(mode).resolvedUrls.local[0]).origin
      const context = await browser.newContext({ viewport: { width: 1040, height: 1000 } })
      try {
        await context.route('**/*', route => new URL(route.request().url()).origin === origin
          ? route.continue() : route.abort('blockedbyclient'))
        const page = await context.newPage()
        const errors = []
        let workers = 0
        page.on('pageerror', error => errors.push(error.name))
        page.on('worker', () => { workers++ })
        await page.goto(origin + '/e2e/measure-wiki-input.html?mode=separate')
        const editor = page.getByRole('textbox', { name: '본문' })
        const retry = page.getByRole('button', { name: /내 수정본 저장/ })
        await retry.waitFor()
        await page.waitForFunction(() => !document.querySelector('.kn-btn-warn').disabled)
        await editor.evaluate(el => {
          el.focus()
          el.setSelectionRange(0, 0)
          const starts = []
          el.addEventListener('input', () => starts.push(performance.now()), { capture: true })
          const watcher = new MutationObserver(() => {
            if (starts.length !== 8 || document.querySelector('.kn-btn-warn').disabled) return
            const comparison = document.querySelector('.kn-diff-box').textContent
            if (!comparison.includes('abcdefgh')) return
            const end = performance.now()
            window.burst = {
              lastInput: starts[7] - starts[0], lastToReady: end - starts[7],
              total: end - starts[0], focused: document.activeElement === el,
              fallback: comparison.includes('이 창에서 비교합니다.'),
            }
            watcher.disconnect()
          })
          watcher.observe(document.getElementById('app'), {
            subtree: true, characterData: true, attributes: true, childList: true,
          })
        })
        await page.keyboard.type('abcdefgh')
        await page.waitForFunction(() => Boolean(window.burst))
        await retry.click()
        const state = await page.evaluate(() => ({
          request: window.receipt.submission, bytes: window.receipt.bytes, times: window.burst,
        }))
        assert.deepEqual(errors, [])
        assert.equal(state.times.focused, true)
        assert.equal(state.times.fallback, false)
        assert.equal(workers, mode === 'after' ? 1 : 0)
        assert.deepEqual(state.request, { matched: true, version: 9, hash: 'other', prefix: 'abcdefgh' })
        console.log('WIKI_BURST ' + JSON.stringify({ mode, round, browser: browser.version(), workers, ...state }))
      } finally {
        await context.close()
      }
    }
  }
} finally {
  await browser.close()
  for (const service of services.values()) await service.close()
}
