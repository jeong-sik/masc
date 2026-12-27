import { strict as assert } from 'node:assert'
import { mkdtemp, readFile, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const original = resolve('src/workspaces/knowledge/wiki-diff.ts')
const workerPaths = new Map()
const services = new Map()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of ['before', 'after']) {
    const replaced = new Set()
    const snapshot = target => ({
      name: 'source-before', enforce: 'pre',
      load(id) {
        if (id.split('?')[0] !== original) return null
        replaced.add(target)
        return readFile('e2e/measure-wiki-lines.ts.txt', 'utf8')
      },
    })
    const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
    const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
      outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
    } }
    await build({ ...config, plugins: mode === 'before' ? [snapshot('page')] : [],
      worker: { plugins: () => mode === 'before' ? [snapshot('worker')] : [] },
    })
    assert.equal(replaced.size, mode === 'before' ? 2 : 0)
    const assets = await readdir(join(outDir, 'assets'))
    const worker = assets.find(name => name.startsWith('wiki-diff-worker-'))
    assert.ok(worker)
    workerPaths.set(mode, worker)
    const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
    services.set(mode, service)
  }
  assert.notEqual(workerPaths.get('before'), workerPaths.get('after'))
  console.log('WIKI_BUILDS ' + JSON.stringify(Object.fromEntries(workerPaths)))
  const order = ['before', 'after']
  for (const shape of ['separate', 'headings', 'near', 'moved', 'short']) {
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
          page.on('worker', worker => {
            if (worker.url().endsWith(workerPaths.get(mode))) workers++
          })
          await page.goto(origin + '/e2e/measure-wiki-input.html?mode=' + shape)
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
          assert.equal(workers, 1)
          assert.deepEqual(state.request, { matched: true, version: 9, hash: 'other', prefix: 'abcdefgh' })
          console.log('WIKI_LINES ' + JSON.stringify({ shape, mode, round, browser: browser.version(), workers, ...state }))
        } finally {
          await context.close()
        }
      }
    }
  }
} finally {
  await browser.close()
  for (const service of services.values()) await service.close()
}
