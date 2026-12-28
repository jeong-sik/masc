import { strict as assert } from 'node:assert'
import { mkdtemp, readFile, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, loadConfigFromFile, preview } from 'vite'

const previous = new Map(await Promise.all(['wiki-conflict.ts','knowledge.css'].map(async name =>
  [resolve('src/workspaces/knowledge/', name), await readFile('e2e/previous-' + name + '.txt', 'utf8')])))
const order = ['before', 'after']
const cases = [
  ['short', 'start', 0], ['near', 'start', 0],
  ['one-paragraph', 'start', 0], ['one-paragraph', 'end', 0],
  ['separate', 'start', 0], ['split', 'start', 0],
]
// The first run typed without a delay. Use the same documents and record the
// actual input timestamps separately from the requested inter-key interval.
const delay = 100
const rounds = 6
const workerPaths = new Map()
const services = new Map()
const failedReads = []
const readings = new Map()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of order) {
    const replaced = new Set()
    const source = {
      name: 'source-before', enforce: 'pre',
      load(id) {
        const path = id.split('?')[0]
        if (mode !== 'before' || !previous.has(path)) return null
        replaced.add(path)
        return previous.get(path)
      }
    }
    const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
    const settings = await loadConfigFromFile({ command: 'build', mode: 'test' }, resolve('vitest.config.ts'))
    assert.ok(settings?.config.define && settings.config.plugins)
    const config = { configFile: false, publicDir: false, logLevel: 'error', define: settings.config.define, build: {
      outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
    } }
    await build({ ...config, plugins: [source, ...settings.config.plugins] })
    assert.equal(replaced.size, mode === 'before' ? 2 : 0)
    const assets = await readdir(join(outDir, 'assets'))
    const worker = assets.find(name => name.startsWith('wiki-diff-worker-'))
    assert.ok(worker)
    workerPaths.set(mode, worker)
    const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
    services.set(mode, service)
  }
  assert.equal(workerPaths.get('before'), workerPaths.get('after'))
  console.log('WIKI_BUILDS ' + JSON.stringify(Object.fromEntries(workerPaths)))
  for (const [shape, position, hide] of cases) {
    for (let round = 1; round <= rounds; round++) {
      const sequence = round % 2 ? [0, 1] : [1, 0]
      for (const variant of sequence) {
        const mode = order[variant]
        const origin = new URL(services.get(mode).resolvedUrls.local[0]).origin
        const context = await browser.newContext({ viewport: { width: 1040, height: 1000 } })
        try {
          await context.route('**/*', route => new URL(route.request().url()).origin === origin
            ? route.continue() : route.abort('blockedbyclient'))
          const page = await context.newPage()
          await context.grantPermissions(['clipboard-read','clipboard-write'], { origin })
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
          // Selection and Ctrl+C have their own input events.
          const times = await page.evaluate(() => window.burst)
          for (const events of ['key', 'editing', 'starts', 'frames']) {
            assert.equal(times[events].length, 8)
            assert.ok(times[events].every(Number.isFinite))
          }
          const ms = name => +((end[name] - start[name]) * 1000).toFixed(1)
          const layout = ms('LayoutDuration')
          const style = ms('RecalcStyleDuration')
          const script = ms('ScriptDuration')
          const typing = await page.evaluate(() => ({
            height: document.querySelector('.kn-diff-box').scrollHeight,
            visibility: getComputedStyle(document.querySelector('.kn-diff-body pre > .kn-diff-added')).contentVisibility,
            top: document.querySelector('textarea').getBoundingClientRect().top,
          }))
          const panel = page.locator('.kn-diff-box')
          const reader = round % 2 === 1 ? 'pointer' : 'keyboard'
          if (reader === 'pointer') await panel.hover()
          else await panel.evaluate(region => region.focus({ preventScroll: true }))
          const ready = await panel.evaluate(region => region.scrollHeight)
          if (reader === 'keyboard') {
            await page.keyboard.press('End')
            await page.waitForFunction(() => {
              const region = document.querySelector('.kn-diff-box')
              return Math.abs(region.scrollHeight - region.clientHeight - region.scrollTop) <= 1
            })
          }
          const scroll = await page.evaluate(async () => {
            const region = document.querySelector('.kn-diff-box')
            const editor = document.querySelector('textarea')
            const edited = document.querySelector('.kn-diff-body pre > .kn-diff-added')
            const height = region.scrollHeight
            const top = editor.getBoundingClientRect().top
            const visibility = getComputedStyle(edited).contentVisibility
            const selection = window.getSelection()
            const render = () => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))
            if (document.activeElement !== region) region.scrollTop = region.scrollHeight
            await render()
            const atEnd = Math.abs(region.scrollHeight - region.clientHeight - region.scrollTop) <= 1
            const bottom = region.scrollHeight
            // Only scroll the comparison. scrollIntoView also scrolls the
            // document, moving the textarea independently of diff layout.
            region.scrollTop += edited.getBoundingClientRect().top - region.getBoundingClientRect().top - region.clientTop
            await render()
            const box = region.getBoundingClientRect()
            const text = edited.getBoundingClientRect()
            const range = document.createRange()
            range.selectNodeContents(edited)
            const expected = range.toString()
            selection.removeAllRanges()
            selection.addRange(range)
            const selected = selection.rangeCount === 1 && selection.getRangeAt(0).toString() === expected
            return { height, bottom, visibility, top, after:region.scrollHeight, atEnd,
              editorAfter:editor.getBoundingClientRect().top,
              expectedSize:expected.length, selectedSize:selection.toString().length,
              width:region.clientWidth, contentWidth:region.scrollWidth,
              reachable:text.top < box.bottom && text.bottom > box.top,
              wide:region.scrollWidth > region.clientWidth + 1, selected,
              editorAtRest:top===editor.getBoundingClientRect().top,
              changed:expected.includes('abcdefgh') }
          })
          if (shape === 'one-paragraph') assert.equal(typing.visibility, mode === 'before' ? 'visible' : 'auto')
          assert.equal(scroll.visibility, 'visible')
          assert.equal(scroll.atEnd, true)
          assert.equal(scroll.top, typing.top)
          assert.deepEqual([ready, scroll.height, scroll.bottom], Array(3).fill(scroll.after))
          scroll.typing = typing
          scroll.reader = reader
          await page.keyboard.press('Control+c')
          const reading = await page.evaluate(async () => {
            const source = document.querySelector('.kn-diff-body pre > .kn-diff-added').textContent
            return { source, rendered: window.getSelection().toString(), clipboard: await navigator.clipboard.readText() }
          })
          const pair = JSON.stringify([shape, position, round])
          const other = readings.get(pair)
          const matches = !other || (scroll.after === other.height && reading.source === other.source && reading.rendered === other.rendered
            && reading.clipboard === other.clipboard)
          if (other) readings.delete(pair)
          else readings.set(pair, { ...reading, height: scroll.after })
          // Keep the exact saved input check below. Separately compare the text
          // in the selected DOM Range, the visible selection, and Control+C.
          const { source, rendered, clipboard } = reading
          const copied = clipboard === rendered && clipboard.includes('abcdefgh')
          scroll.finalLineBreak = source.endsWith('\n') && rendered === source.slice(0, -1)
          scroll.exactClipboard = clipboard === source
          scroll.clipboardChars = clipboard.length
          scroll.identical = matches
          if (!scroll.reachable || !scroll.changed || !scroll.selected || !scroll.editorAtRest || scroll.wide
              || !copied || !matches || !(scroll.exactClipboard || scroll.finalLineBreak)) {
            failedReads.push({ shape, position, round, mode, scroll, copied, endings:
              [source, rendered, clipboard].map(t => t.slice(-5)) })
          }
          await retry.click()
          const state = { times, ...await page.evaluate(() => ({
            request: window.receipt.submission, bytes: window.receipt.bytes,
          })) }
          assert.deepEqual(errors, [])
          assert.equal(state.times.focused, true)
          assert.equal(state.times.fallback, false)
          const inline = ['short', 'terminal-lf', 'one-paragraph'].includes(shape)
          assert.equal(workers, inline ? 0 : 1)
          assert.equal(state.times.jobs === 0, inline)
          assert.deepEqual(state.request, { matched: true, version: 9, hash: 'other' })
          const series = await page.evaluate(() => window.receipt.series)
          console.log('WIKI_KEYS ' + JSON.stringify({ delay, shape, position, hide, mode, round, series, scroll, copied, browser: browser.version(), workers, layout, style, script, ...state }))
        } catch (error) {
          console.error('Wiki probe input', { shape, mode, position, hide, round })
          throw error
        } finally {
          await context.close()
        }
      }
    }
  }
  assert.equal(readings.size, 0)
  assert.equal(failedReads.length, 0, JSON.stringify(failedReads.slice(0, 3)))
} finally {
  await browser.close()
  for (const service of services.values()) await service.close()
}
