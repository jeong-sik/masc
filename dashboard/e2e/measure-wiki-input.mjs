import { strict as assert } from 'node:assert'
import { mkdtemp, readFile, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium } from 'playwright'
import { build, preview } from 'vite'

const original = resolve('src/workspaces/knowledge/wiki-diff.ts')
const stages = new Map([
  ['send', "import { useEffect, useMemo, useRef, useState } from 'react'\nimport type { LineDiffChunk } from './types'\nimport { computeMarkdownLineDiff } from './wiki-diff'\nimport type { WikiComparisonRequest } from './wiki-diff-worker'\n\ninterface Comparison {\n  readonly request: WikiComparisonRequest\n  readonly changes: readonly LineDiffChunk[]\n}\n\nexport function useWikiComparison(server: string | undefined, draft: string) {\n  const request = useMemo(() => server === undefined || server === draft ? null : { server, draft }, [server, draft])\n  const [answer, setAnswer] = useState<Comparison | null>(null)\n  const [local, setLocal] = useState(() => typeof Worker !== 'function')\n  const submit = useRef<((input: WikiComparisonRequest | null) => void) | null>(null)\n\n  useEffect(() => {\n    if (local) return\n    let worker: Worker\n    try {\n      worker = new Worker(new URL('./wiki-diff-worker.ts', import.meta.url), { type: 'module' })\n    } catch {\n      setLocal(true)\n      return\n    }\n    // One pair is in the worker. Edits replace the waiting pair instead of\n    // queuing a comparison for every keystroke.\n    let running: WikiComparisonRequest | null = null\n    let waiting: WikiComparisonRequest | null = null\n    let closed = false\n    const close = () => {\n      if (closed) return\n      closed = true\n      submit.current = null\n      worker.terminate()\n    }\n    const unavailable = () => {\n      if (closed) return\n      close()\n      setLocal(true)\n    }\n    const compare = (input: WikiComparisonRequest | null) => {\n      if (running) {\n        waiting = input\n      } else if (input) {\n        running = input\n        try {\n          worker.postMessage(input)\n        } catch {\n          unavailable()\n        }\n      }\n    }\n    worker.onerror = event => {\n      event.preventDefault()\n      unavailable()\n    }\n    worker.onmessageerror = unavailable\n    worker.onmessage = ({ data }: MessageEvent<readonly LineDiffChunk[]>) => {\n      if (closed || !running) return\n      const completed = running\n      running = null\n      if (waiting) {\n        const next = waiting\n        waiting = null\n        compare(next)\n      } else {\n        setAnswer({ request: completed, changes: data })\n      }\n    }\n    submit.current = compare\n    return close\n  }, [local])\n\n  useEffect(() => {\n    if (!request || !submit.current) {\n      submit.current?.(request)\n      return\n    }\n    const frame = requestAnimationFrame(() => submit.current?.(request))\n    return () => cancelAnimationFrame(frame)\n  }, [request])\n\n  // A late reply can arrive between a render and its effect. Only the\n  // comparison for this pair can be shown or used to retry the write.\n  const changes = useMemo(() => {\n    if (!request) return []\n    if (local) return computeMarkdownLineDiff(request.server, request.draft)\n    return answer?.request === request ? answer.changes : null\n  }, [request, local, answer])\n  return { changes, local }\n}"],
  ['draw', "import { useEffect, useMemo, useRef, useState } from 'react'\nimport type { LineDiffChunk } from './types'\nimport { computeMarkdownLineDiff } from './wiki-diff'\nimport type { WikiComparisonRequest } from './wiki-diff-worker'\n\ninterface Comparison {\n  readonly request: WikiComparisonRequest\n  readonly changes: readonly LineDiffChunk[]\n}\n\nexport function useWikiComparison(server: string | undefined, draft: string) {\n  const request = useMemo(() => server === undefined || server === draft ? null : { server, draft }, [server, draft])\n  const [answer, setAnswer] = useState<Comparison | null>(null)\n  const [local, setLocal] = useState(() => typeof Worker !== 'function')\n  const submit = useRef<((input: WikiComparisonRequest | null) => void) | null>(null)\n\n  useEffect(() => {\n    if (local) return\n    let worker: Worker\n    try {\n      worker = new Worker(new URL('./wiki-diff-worker.ts', import.meta.url), { type: 'module' })\n    } catch {\n      setLocal(true)\n      return\n    }\n    // One pair is in the worker. Edits replace the waiting pair instead of\n    // queuing a comparison for every keystroke.\n    let running: WikiComparisonRequest | null = null\n    let waiting: WikiComparisonRequest | null = null\n    let frame: number | null = null\n    const cancelDraw = () => {\n      if (frame === null) return\n      cancelAnimationFrame(frame)\n      frame = null\n    }\n    let closed = false\n    const close = () => {\n      if (closed) return\n      closed = true\n      submit.current = null\n      cancelDraw()\n      worker.terminate()\n    }\n    const unavailable = () => {\n      if (closed) return\n      close()\n      setLocal(true)\n    }\n    const compare = (input: WikiComparisonRequest | null) => {\n      cancelDraw()\n      if (running) {\n        waiting = input\n      } else if (input) {\n        running = input\n        try {\n          worker.postMessage(input)\n        } catch {\n          unavailable()\n        }\n      }\n    }\n    worker.onerror = event => {\n      event.preventDefault()\n      unavailable()\n    }\n    worker.onmessageerror = unavailable\n    worker.onmessage = ({ data }: MessageEvent<readonly LineDiffChunk[]>) => {\n      if (closed || !running) return\n      const completed = running\n      running = null\n      if (waiting) {\n        const next = waiting\n        waiting = null\n        compare(next)\n      } else {\n        frame = requestAnimationFrame(() => {\n          frame = null\n          setAnswer({ request: completed, changes: data })\n        })\n      }\n    }\n    submit.current = compare\n    return close\n  }, [local])\n\n  useEffect(() => { submit.current?.(request) }, [request])\n\n  // A late reply can arrive between a render and its effect. Only the\n  // comparison for this pair can be shown or used to retry the write.\n  const changes = useMemo(() => {\n    if (!request) return []\n    if (local) return computeMarkdownLineDiff(request.server, request.draft)\n    return answer?.request === request ? answer.changes : null\n  }, [request, local, answer])\n  return { changes, local }\n}"],
])
const hook = resolve('src/workspaces/knowledge/use-wiki-comparison.ts')
const order = ['before', 'after', 'send', 'draw']
const cases = ['separate', 'headings', 'near', 'moved', 'short']
const workerPaths = new Map()
const services = new Map()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
try {
  for (const mode of order) {
    const replaced = new Set()
    const snapshot = target => ({
      name: 'source-before', enforce: 'pre',
      load(id) {
        const path = id.split('?')[0]
        if (stages.has(mode) && path === hook) {
          replaced.add('hook')
          return stages.get(mode)
        }
        if (mode !== 'before' || path !== original) return null
        replaced.add(target)
        return readFile('e2e/measure-wiki-lines.ts.txt', 'utf8')
      },
    })
    const outDir = await mkdtemp(join(tmpdir(), 'wiki-edit-'))
    const config = { configFile: false, publicDir: false, logLevel: 'error', build: {
      outDir, target: 'es2022', rollupOptions: { input: resolve('e2e/measure-wiki-input.html') },
    } }
    await build({ ...config, plugins: [snapshot('page')],
      worker: { plugins: () => mode === 'before' ? [snapshot('worker')] : [] },
    })
    assert.equal(replaced.size, mode === 'before' ? 2 : Number(stages.has(mode)))
    const assets = await readdir(join(outDir, 'assets'))
    const worker = assets.find(name => name.startsWith('wiki-diff-worker-'))
    assert.ok(worker)
    workerPaths.set(mode, worker)
    const service = await preview({ ...config, preview: { host: '127.0.0.1', port: 0 } })
    services.set(mode, service)
  }
  assert.notEqual(workerPaths.get('before'), workerPaths.get('after'))
  console.log('WIKI_BUILDS ' + JSON.stringify(Object.fromEntries(workerPaths)))
  for (const shape of cases) {
    for (let round = 1; round <= 4; round++) {
      const sequence = [[0, 1, 3, 2], [1, 2, 0, 3], [2, 3, 1, 0], [3, 0, 2, 1]][round - 1]
      for (const variant of sequence) {
        const mode = order[variant]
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
              window.burst = { results, jobs,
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
          const start = await sample()
          await page.keyboard.type('abcdefgh')
          await page.waitForFunction(() => Boolean(window.burst))
          const end = await sample()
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
          console.log('WIKI_RENDER ' + JSON.stringify({ shape, mode, round, browser: browser.version(), workers, layout, style, script, ...state }))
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
