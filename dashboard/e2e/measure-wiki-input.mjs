import { strict as assert } from 'node:assert'
import { mkdtemp, readFile, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, loadConfigFromFile, preview } from 'vite'

const previous = await readFile('e2e/wiki-previous-hook.ts.txt', 'utf8')
const hook = resolve('src/workspaces/knowledge/use-wiki-comparison.ts')
const order = ['after']
const styles = {
  base: '',
  lines: '.kn-diff-box pre { word-break: normal; }',
  isolation: '.kn-diff-box { contain: strict; }',
  glyphs: '.kn-diff-box pre { text-rendering: auto; font-kerning: none; font-variant-ligatures: none; }',
  lazy: '.kn-diff-box pre > span { content-visibility: auto; contain-intrinsic-block-size: auto 1lh; }',
}
const cases = [
  ['one-paragraph', 'start', 0], ['one-paragraph', 'end', 0], ['near', 'start', 0],
]
// The first run typed without a delay. Use the same documents and record the
// actual input timestamps separately from the requested inter-key interval.
const delay = 100
const rounds = Object.keys(styles).length
const workerPaths = new Map()
const services = new Map()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of order) {
    let replaced = false
    const source = {
      name: 'source-before', enforce: 'pre',
      load(id) {
        if (mode !== 'before' || id.split('?')[0] !== hook) return null
        replaced = true
        return previous
      }
    }
    const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
    const settings = await loadConfigFromFile({ command: 'build', mode: 'test' }, resolve('vitest.config.ts'))
    assert.ok(settings?.config.define && settings.config.plugins)
    const config = { configFile: false, publicDir: false, logLevel: 'error', define: settings.config.define, build: {
      outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
    } }
    await build({ ...config, plugins: [source, ...settings.config.plugins] })
    assert.equal(replaced, mode === 'before')
    const assets = await readdir(join(outDir, 'assets'))
    const worker = assets.find(name => name.startsWith('wiki-diff-worker-'))
    assert.ok(worker)
    workerPaths.set(mode, worker)
    const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
    services.set(mode, service)
  }
  console.log('WIKI_BUILDS ' + JSON.stringify(Object.fromEntries(workerPaths)))
  for (const [shape, position, hide] of cases) {
    for (let round = 1; round <= rounds; round++) {
      const sequence = [...Object.keys(styles).slice(round - 1), ...Object.keys(styles).slice(0, round - 1)]
      for (const variant of sequence) {
        const mode = 'after'
        const origin = new URL(services.get(mode).resolvedUrls.local[0]).origin
        const context = await browser.newContext({ viewport: { width: 1040, height: 1000 } })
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
          page.on('pageerror', error => {
            errors.push(error.name)
            console.error('Wiki page error', error.message, error.stack?.slice(0, 512))
          })
          page.on('worker', worker => {
            if (worker.url().endsWith(workerPaths.get(mode))) workers++
          })
          await page.goto(origin + '/e2e/measure-wiki-input.html?' +
            new URLSearchParams({ mode: shape, position, hide }))
          const editor = page.getByRole('textbox', { name: '본문' })
          const retry = page.getByRole('button', { name: /내 수정본 저장/ })
          if (styles[variant]) await page.addStyleTag({ content: styles[variant] })
          await retry.waitFor()
          await page.waitForFunction(() => !document.querySelector('.kn-btn-warn').disabled)
          await page.waitForFunction(() => window.receipt.series.length > 0)
          await editor.evaluate((el, position) => {
            el.focus()
            const caret = position === 'end' ? el.value.length : 0
            el.setSelectionRange(caret, caret)
            const starts = []
            const key = []
            const editing = []
            const frames = []
            el.addEventListener('keydown', () => key.push(performance.now()), { capture: true })
            el.addEventListener('beforeinput', () => editing.push(performance.now()), { capture: true })
            let results = 0
            let jobs = 0
            const post = Worker.prototype.postMessage
            Worker.prototype.postMessage = function (...args) {
              jobs++
              return Reflect.apply(post, this, args)
            }
            el.addEventListener('input', () => {
              starts.push(performance.now())
              const i = starts.length - 1
              requestAnimationFrame(() => requestAnimationFrame(() => { frames[i] = performance.now() }))
            }, { capture: true })
            const watcher = new MutationObserver(() => {
              if (starts.length && !document.querySelector('.kn-btn-warn').disabled) results++
              if (starts.length !== 8 || document.querySelector('.kn-btn-warn').disabled) return
              const region = document.querySelector('.kn-diff-box')
              if (region.getAttribute('aria-busy') !== 'false') return
              const comparison = region.textContent
              if (!comparison.includes('abcdefgh')) return
              const end = performance.now()
              window.burst = { results, jobs, key, editing, frames, starts, end,
                lastInput: starts[7] - starts[0], lastToReady: end - starts[7],
                total: end - starts[0], focused: document.activeElement === el,
                fallback: comparison.includes('이 창에서 비교합니다.'),
              }
              watcher.disconnect()
            })
            watcher.observe(document.getElementById('app'), {
              subtree: true, characterData: true, attributes: true, childList: true,
            })
          }, position)
          const start = await sample()
          await page.keyboard.type('abcdefgh', { delay })
          await page.waitForFunction(() => window.burst?.frames[7] && window.receipt.series.at(-1) === 8)
          await page.evaluate(() => new Promise(resolve => requestAnimationFrame(resolve)))
          const end = await sample()
          const ms = name => +((end[name] - start[name]) * 1000).toFixed(1)
          const layout = ms('LayoutDuration')
          const style = ms('RecalcStyleDuration')
          const script = ms('ScriptDuration')
          const extent = await page.evaluate(async () => {
            const region = document.querySelector('.kn-diff-box')
            const edited = region.querySelector('.kn-diff-added')
            const height = region.scrollHeight
            const top = document.querySelector('textarea').getBoundingClientRect().top
            edited.scrollIntoView({ block: 'start' })
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
            const range = document.createRange()
            range.selectNodeContents(edited)
            const found = range.toString().includes('abcdefgh')
            const near = edited.getBoundingClientRect().top <= region.getBoundingClientRect().bottom
            return { height, after: region.scrollHeight, top, near, found, wide: region.scrollWidth > region.clientWidth + 1 }
          })
          assert.equal(extent.found, true)
          assert.equal(extent.near, true)
          await retry.click()
          const state = await page.evaluate(() => ({
            request: window.receipt.submission, bytes: window.receipt.bytes, times: window.burst,
          }))
          assert.deepEqual(errors, [])
          assert.equal(state.times.focused, true)
          assert.equal(state.times.fallback, false)
          const inline = mode === 'after' && ['short', 'terminal-lf', 'one-paragraph'].includes(shape)
          assert.equal(workers, inline ? 0 : 1)
          assert.equal(state.times.jobs === 0, inline)
          assert.deepEqual(state.request, { matched: true, version: 9, hash: 'other' })
          for (const events of ['key', 'editing', 'starts', 'frames']) {
            assert.equal(state.times[events].length, 8)
            assert.ok(state.times[events].every(Number.isFinite))
          }
          const series = await page.evaluate(() => window.receipt.series)
          console.log('WIKI_KEYS ' + JSON.stringify({ delay, shape, position, hide, mode: variant, extent, round, series, browser: browser.version(), workers, layout, style, script, ...state }))
        } catch (error) {
          console.error('Wiki probe input', { shape, mode, position, variant, round })
          throw error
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
