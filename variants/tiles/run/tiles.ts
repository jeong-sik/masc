// Why a picture can lack what the page shows. A browser paints a page in pieces, and this tells how many of them it had
// not painted when it drew what a picture was taken of, in its own words. It takes pages again and again with the browser
// started in one of several ways, tells which lines have no letters where they are painted, and which pictures of
// something that blinks show it as it is at another time. The pictures of the first way are kept, and every other way is held against them.
//   node run/tiles.ts WAY OUT
import { mkdir, chmod, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { gzipSync } from 'node:zlib'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { stopAt } from '../src/eyes/opening.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Job, type Made, openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

interface Way {
  /** What the browser is started with beside the rest, and what without. */
  readonly add?: string; readonly drop?: string; readonly off?: string
  /** What goes before each picture: two frames, the same picture once more, or the size that the picture asks for and two frames of that. */
  readonly frames?: true; readonly again?: true; readonly still?: true
}
const WAIT = '--run-all-compositor-stages-before-draw'
const WAYS: Readonly<Record<string, Way>> = {
  'as-it-is': {},
  'one-thread': { add: '--disable-threaded-compositing', drop: WAIT },
  'no-wait': { drop: WAIT },
  'new-surface': { add: '--enable-features=CDPScreenshotNewSurface' },
  'second': { again: true },
  'after-frames': { frames: true },
  'still': { still: true, frames: true },
  'no-slimming': { off: 'CCSlimming' },
  // What two runs of the first way differ in.
  'once-more': {},
}
const [name = '', folder = '.'] = process.argv.slice(2), out = resolve(folder), way = WAYS[name], first = '/tmp/tiles-first', TIMES = 12, ROUNDS = 3
if (!way) throw new Error(`there is no way called "${name}"`)
await mkdir(first, { recursive: true })

const real = await findBrowser(undefined), program = join(out, `${name}.sh`)
await writeFile(program, `#!/bin/bash
args=()
for one in "$@"; do
  case "$one" in
    ${way.drop ?? '--nothing-is-dropped'}) ;;
    --disable-features=*) args+=("$one${way.off ? `,${way.off}` : ''}") ;;
    *) args+=("$one") ;;
  esac
done
exec "${real}" "\${args[@]}" ${way.add ?? ''}
`)
await chmod(program, 0o755)

interface Event { readonly name: string; readonly ph: string; readonly ts: number; readonly dur?: number; readonly pid: number; readonly tid: number; args?: Record<string, unknown> }
interface Shot { readonly page: number; readonly format: unknown; readonly width: number; readonly height: number; readonly scale: number; readonly data: Buffer }
const CATEGORIES = ['cc', 'benchmark', 'renderer', 'viz', 'disabled-by-default-cc.debug', 'disabled-by-default-cc.debug.scheduler']
let events: Event[] = [], shots: Shot[] = [], isTraced = false, tracing = false, pages = 0
/** In ms, what the tracing itself took. */
let spent = 0

const eyes = await startBrowser(program)
const watched: Browser = {
  ...eyes,
  async open() {
    const page = await eyes.open(), own = isTraced && !tracing, number = pages++
    let metrics: Record<string, unknown> = {}
    if (own) {
      const began = performance.now()
      tracing = true
      page.on('Tracing.dataCollected', ({ value }) => { for (const e of value as Event[]) events.push(e) })
      await page.call('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { recordMode: 'recordUntilFull', includedCategories: CATEGORIES, excludedCategories: ['*'] } })
      spent += performance.now() - began
    }
    return {
      ...page,
      async call(method: string, params: Record<string, unknown> = {}) {
        if (method === 'Emulation.setDeviceMetricsOverride') metrics = params
        if (method !== 'Page.captureScreenshot') return page.call(method, params)
        if (way.still) await page.call('Emulation.setDeviceMetricsOverride', { ...metrics, viewport: params['clip'] })
        if (way.frames) await page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } })
        if (way.again) await page.call(method, params)
        const came = await page.call(method, params), clip = params['clip'] as { width: number; height: number; scale: number }
        shots.push({ page: number, format: params['format'], ...clip, data: Buffer.from(String(came['data']), 'base64') })
        return came
      },
      async close() {
        if (own) {
          const done = page.once('Tracing.tracingComplete'), began = performance.now()
          await page.call('Tracing.end')
          await done
          tracing = false
          spent += performance.now() - began
        }
        await page.close()
      },
    }
  },
}

/** What the first page drew, in order. An event that has an end of its own gets what is told there. */
function inOrder(): Event[] {
  const redraws = events.filter(e => e.name === 'WidgetBase::ForceRedraw').sort((a, b) => a.ts - b.ts), own = events.filter(e => e.pid === redraws[0]?.pid).sort((a, b) => a.ts - b.ts), open = new Map<number, Event[]>()
  for (const e of own) {
    if (e.ph === 'B') open.set(e.tid, [...(open.get(e.tid) ?? []), e])
    else if (e.ph === 'E') { const began = open.get(e.tid)?.pop(); if (began) began.args = { ...began.args, ...e.args } }
  }
  return own.filter(e => e.ph !== 'E')
}
/** The drawings that lacked pieces, each with the number of the picture that was asked for last. */
function holes(own: readonly Event[]): { readonly shot: number; readonly missing: number }[] {
  const found: { shot: number; missing: number }[] = []
  let shot = -1
  for (const { name, args } of own) {
    if (name === 'WidgetBase::ForceRedraw') shot++
    const missing = name === 'LayerTreeHostImpl::CalculateRenderPasses' ? Number(args?.['missing tiles'] ?? 0) : 0
    if (missing) found.push({ shot, missing })
  }
  return found
}
const drew = (own: readonly Event[]) => own.filter(e => e.name === 'LayerTreeHostImpl::CalculateRenderPasses').length
const TOLD = /ForceRedraw|BeginMainFrame|MainFrameAborted|ReadyTo|[Rr]eady to|ActivateSyncTree|PrepareTiles|ScheduleTasks|RunOnWorkerThread|BeginImplFrame|PrepareToDraw|CalculateRenderPasses|DrawLayers|SubmitCompositorFrame|DidFinishRunning|ScheduledAction|Commit|AssignGpuMemory|CanDraw|activating/
const short = (own: readonly Event[]) => {
  const start = own[0]?.ts ?? 0
  return own.filter(e => TOLD.test(e.name)).map(e => JSON.stringify([Math.round((e.ts - start) / 10) / 100, e.name, Math.round((e.dur ?? 0) / 10) / 100, e.tid, JSON.stringify(e.args ?? {}).slice(0, 400)])).join('\n')
}
const keep = (file: string, text: string) => writeFile(join(out, `${file}.gz`), gzipSync(text))

const FOUNDED: Readonly<Record<string, string>> = { '06-scroll': 'f.txt', '07-trigger': 'f.txt', '09-smil': 'f.txt', bread: 'bread.txt' }
async function decided(file: string | undefined): Promise<Job['foundation']> {
  if (!file) return undefined
  const read = readFoundation(await readFile(`run/pages/${file}`, 'utf8'))
  if (!read.ok) throw new Error('the foundation was not read')
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error('the foundation goes round in a circle')
  const values = settle(read.value, order.names)
  if (!values.ok) throw new Error('the foundation has no values')
  return { read: read.value, values: values.value }
}
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(watched, fonts)
async function jobOf(page: string, frames: readonly string[]): Promise<Job> {
  const html = await readFile(`run/pages/${page}.html`, 'utf8'), foundation = await decided(FOUNDED[page])
  await fetcher.bring(wantedBy([html], foundation?.values ?? new Map()))
  return { html, lang: 'ko', foundation, parts: [], assets: new Map(), frames: frames.map(frameOf) }
}
/** The lines that have no letters on the picture where all letters are painted, or hardly any that are seen. */
const without = (made: Made) => made.shown.flatMap(({ seen }) => seen.lines.filter(l => l.shown && (l.absent || (l.covered ?? 0) > 0.5)).map(l => `${seen.frame.width} ${l.at} "${l.text}"`))
async function takes<T>(work: () => Promise<T>, traced: boolean): Promise<{ readonly came: T; readonly ms: number; readonly own: readonly Event[] }> {
  events = []; shots = []; isTraced = traced; spent = 0
  const began = performance.now()
  try { const came = await work(); return { came, ms: performance.now() - began - spent, own: inOrder() } } finally { isTraced = false }
}

/** How many points differ between two pictures, and by how much at most in one of the three colours. */
function apart(a: Pixels, b: Pixels): string | undefined {
  if (a.width !== b.width || a.height !== b.height) return `${a.width}x${a.height} and ${b.width}x${b.height}`
  let points = 0, most = 0, left = Infinity, top = Infinity, right = 0, bottom = 0
  for (let i = 0; i < a.width * a.height; i++) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (!by) continue
    const x = i % a.width, y = Math.floor(i / a.width)
    points++; most = Math.max(most, by); left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y)
  }
  return points ? `${points} points, by at most ${most}, at x ${left}-${right}, y ${top}-${bottom}` : undefined
}

console.log(`\n=== ${name}, ${process.platform}, ${eyes.product}`)
try {
  // The last boat of this page lost its letters, now and then.
  const boats = await jobOf('06-scroll', ['390'])
  let bare = 0, kept = 0
  const each: number[] = []
  for (let i = 0; i < TIMES; i++) {
    const { came, ms, own } = await takes(() => hand.make(boats), true), lost = without(came), gaps = holes(own)
    each.push(Math.round(ms))
    if (lost.length) bare++
    console.log(`  boats ${i}: ${lost.join(', ') || 'all letters'}; ${shots.filter(s => s.page === shots[0]?.page).length} pictures, ${drew(own)} drawings, with pieces missing after picture ${gaps.map(g => `${g.shot} (${g.missing})`).join(', ') || 'none'}`)
    // One of each sort is enough to see how it goes.
    if ((lost.length && kept < 3) || i === 0) { kept++; await keep(`${name}.boats.${i}${lost.length ? '.lost' : ''}.jsonl`, short(own)) }
    if (lost.length && bare === 1) await keep(`${name}.boats.${i}.lost.all.json`, JSON.stringify(own))
  }
  console.log(`boats: letters were lost in ${bare} of ${TIMES}, ${Math.round(each.reduce((a, b) => a + b, 0) / TIMES)} ms each`)

  // It is black and white by turns, for a tenth of a second each.
  const BLINKS = `<style>@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
    #large { height: 300px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif"><div id="pale"></div><p style="margin-bottom: 0">Rye</p><div id="large"></div>`
  const SCREEN = { width: 600, height: 500, fixed: false, dark: false }, SHARE = 1 / 8, PICTURES = 60, TURN = 100, EDGE = 16
  for (let round = 0; round < ROUNDS; round++) {
    const wrong: string[] = []
    const { ms, own } = await takes(async () => {
      const sheet = await draw(watched, compose({ html: BLINKS, lang: 'en', css: '', parts: [], assets: new Map() }).drawn)
      try {
        await sheet.see(SCREEN)
        const { x, y, width, height } = (await sheet.find('#large'))!, before = shots.length
        for (let i = 0; i <= PICTURES; i++) {
          const at = (i * 1000) / PICTURES, isLight = Math.floor(at / TURN) % 2 === 1
          await sheet.run(stopAt, at, true)
          const { data, channels, width: across } = await sheet.pixels({ x: 0, y: 0, width: SCREEN.width, height: SCREEN.height }, SHARE)
          let points = 0, other = 0
          for (let py = Math.ceil((y + EDGE) * SHARE); py < (y + height - EDGE) * SHARE; py++) for (let px = Math.ceil((x + EDGE) * SHARE); px < (x + width - EDGE) * SHARE; px++) {
            points++
            if (data[(py * across + px) * channels]! > 127 !== isLight) other++
          }
          if (other) wrong.push(`${Math.round(at)}ms (picture ${before + i}) in ${other} of ${points} points`)
        }
      } finally { await sheet.close() }
    }, round === 0)
    console.log(`blinks ${round}: ${wrong.length} of ${PICTURES + 1} pictures show it as it is at another time${wrong.length ? `: ${wrong.join('; ')}` : ''}, ${Math.round(ms)} ms${round ? '' : `; ${drew(own)} drawings, with pieces missing after picture ${holes(own).map(g => `${g.shot} (${g.missing})`).join(', ') || 'none'}`}`)
    if (!round) await keep(`${name}.blinks${wrong.length ? '.wrong' : ''}.jsonl`, short(own))
  }

  // Pages of many kinds, each held against the picture of the first way.
  for (const page of ['01-ring', '02-endless', '03-scroll', '04-month', '06-scroll', '07-trigger', '09-smil', 'bread', 'controls', 'hover', 'layers']) {
    const job = await jobOf(page, ['390', '1440']), { came, ms, own } = await takes(() => hand.make(job), true), lost = without(came), said: string[] = []
    for (const { seen: { frame, whole } } of came.shown) {
      const shot = shots.findLast(s => s.format === 'png' && s.scale === 1 && s.width === frame.width && s.height === whole.height)
      if (!shot) { said.push(`${frame.width}: no picture`); continue }
      const file = `${page}.${frame.width}.png`
      if (name === 'as-it-is') { await writeFile(join(first, file), shot.data); await writeFile(join(out, `first.${file}`), shot.data); continue }
      const other = apart(readPng(await readFile(join(first, file))), readPng(shot.data))
      if (other) await writeFile(join(out, `${name}.${file}`), shot.data)
      said.push(`${frame.width}: ${other ?? 'the same'}`)
    }
    console.log(`${page}: ${[...said, `${Math.round(ms)} ms`, `${drew(own)} drawings, ${holes(own).length} of them with pieces missing`, ...(lost.length ? [`without letters: ${lost.join(', ')}`] : [])].join('; ')}`)
  }
} finally { await eyes.close() }
