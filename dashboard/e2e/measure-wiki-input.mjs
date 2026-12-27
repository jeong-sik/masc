import { strict as assert } from 'node:assert'
import { mkdtemp, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const delay = 100
const rounds = 6
const shapes = ['separate', 'headings', 'near', 'short', 'wrapped']
const outDir = await mkdtemp(join(tmpdir(), 'wiki-flow-'))
const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
  outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
} }
await build(config)
const assets = await readdir(join(outDir, 'assets'))
const workerPath = assets.find(name => name.startsWith('wiki-diff-worker-'))
assert.ok(workerPath)
const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
const origin = new URL(service.resolvedUrls.local[0]).origin
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const shape of shapes) {
    for (let round = 1; round <= rounds; round++) {
      for (const mode of round % 2 ? ['full', 'skip'] : ['skip', 'full']) {
        const width = shape === 'wrapped' ? 390 : 1040
        const context = await browser.newContext({ viewport: { width, height: 1000 } })
        try {
          await context.route('**/*', route => new URL(route.request().url()).origin === origin
            ? route.continue() : route.abort('blockedbyclient'))
          const page = await context.newPage()
          const session = await context.newCDPSession(page)
          await session.send('Performance.enable')
          const sample = async () => {
            const { metrics } = await session.send('Performance.getMetrics')
            return Object.fromEntries(metrics.map(v => [v.name, v.value]))
          }
          const errors = []
          let workers = 0
          page.on('pageerror', error => errors.push(error.name))
          page.on('worker', worker => {
            if (worker.url().endsWith(workerPath)) workers++
          })
          await page.goto(origin + '/e2e/measure-wiki-input.html?mode=' + shape + '&layout=' + mode)
          const editor = page.getByRole('textbox', { name: '본문' })
          const retry = page.getByRole('button', { name: /내 수정본 저장/ })
          await retry.waitFor()
          await page.waitForFunction(() => !document.querySelector('.kn-btn-warn').disabled)
          await editor.evaluate(el => {
            el.focus()
            el.setSelectionRange(0, 0)
            const starts = []
            let results = 0
            let jobs = 0
            const post = Worker.prototype.postMessage
            Worker.prototype.postMessage = function (...args) {
              jobs++
              return Reflect.apply(post, this, args)
            }
            el.addEventListener('input', () => starts.push(performance.now()), { capture: true })
            const watcher = new MutationObserver(() => {
              if (starts.length && !document.querySelector('.kn-btn-warn').disabled) results++
              if (starts.length !== 8 || document.querySelector('.kn-btn-warn').disabled) return
              const comparison = document.querySelector('.kn-diff-box').textContent
              if (!comparison.includes('abcdefgh')) return
              const end = performance.now()
              window.burst = { results, jobs, inputs: starts.map(now => now - starts[0]),
                lastInput: starts[7] - starts[0], lastToReady: end - starts[7],
                total: end - starts[0], focused: document.activeElement === el,
                fallback: comparison.includes('이 창에서 비교합니다.'),
              }
              watcher.disconnect()
            })
            watcher.observe(document.querySelector('.kn-btn-warn'), { attributeFilter: ['disabled'] })
          })
          const panel = page.getByRole('region', { name: '초안으로 바뀌는 내용' })
          const settle = async () => page.evaluate(async () => {
            for (let i = 0; i < 3; i++) await new Promise(resolve => requestAnimationFrame(resolve))
          })
          await settle()
          await panel.evaluate(el => { el.scrollTop = 0 })
          const start = await sample()
          await page.keyboard.type('abcdefgh', { delay })
          await page.waitForFunction(() => Boolean(window.burst))
          await settle()
          const end = await sample()
          const extent = () => panel.evaluate(el => ({
            height: el.scrollHeight, top: el.scrollTop, bottom: el.scrollHeight - el.scrollTop - el.clientHeight,
            groups: el.querySelectorAll('pre > span').length,
            auto: [...el.querySelectorAll('pre > span')].filter(span =>
              span.style.contentVisibility === 'auto' && span.style.containIntrinsicBlockSize).length,
            enabled: el.getAttribute('aria-busy') === 'false',
          }))
          const first = await extent()
          // A single navigation to the advertised end should reach the last line.
          await panel.evaluate(el => { el.scrollTop = el.scrollHeight })
          await settle()
          const down = await extent()
          await panel.evaluate(el => { el.scrollTop = 0 })
          await settle()
          const up = await extent()
          assert.ok(first.enabled && down.enabled && up.enabled)
          assert.ok(first.groups > 0)
          assert.equal(first.auto, mode === 'full' ? 0 : first.groups)
          assert.equal(up.top, 0)
          const ms = name => +((end[name] - start[name]) * 1000).toFixed(1)
          const layout = ms('LayoutDuration')
          const style = ms('RecalcStyleDuration')
          const script = ms('ScriptDuration')
          await retry.click()
          const state = await page.evaluate(() => ({
            request: window.receipt.submission, bytes: window.receipt.bytes, times: window.burst,
          }))
          assert.deepEqual(errors, [])
          assert.equal(state.times.focused, true)
          assert.equal(state.times.fallback, false)
          assert.equal(workers, 1)
          assert.deepEqual(state.request, { matched: true, version: 9, hash: 'other', prefix: 'abcdefgh' })
          assert.equal(state.times.inputs.length, 8)
          console.log('WIKI_LAYOUT ' + JSON.stringify({ width, first, down, up, delay, shape, mode, round, browser: browser.version(), workers, layout, style, script, ...state }))
        } finally {
          await context.close()
        }
      }
    }
  }
} finally {
  await browser.close()
  await service.close()
}
