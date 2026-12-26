// Prints designs in every way that could be the one, and measures each. What it
// finds goes to OUT/<design>/ as files, and to OUT/results.json and OUT/told.txt.
//   node run/probe.ts OUT
import { execFile } from 'node:child_process'
import { appendFileSync, existsSync, mkdirSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { platform } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import type { Asset } from '../src/compose.ts'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import type { Frame } from '../src/eyes/look.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'
import { inPx, openPdf, readPage } from './pdf.ts'
import { raise } from './raise.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(',')
mkdirSync(out, { recursive: true })
const run = promisify(execFile), results: Record<string, unknown> = {}
const say = (line: string) => { console.log(line); appendFileSync(join(out, 'told.txt'), `${line}\n`) }
/** In ms. Nothing here needs as long, so whatever does has stopped. The second is for all sizes of a picture together. */
const LONGEST = 120_000, ALL_SIZES = 400_000
const guarded = async <T>(what: string, work: () => Promise<T>, longest = LONGEST): Promise<T | undefined> => {
  const late = new AbortController()
  try { return await Promise.race([work(), pause(longest, undefined, { signal: late.signal }).then(() => { throw new Error(`took more than ${longest / 1000} s`) })]) } catch (problem) { say(`FAILED ${what}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 3).join(' | ') : String(problem)}`); return undefined }
  finally { late.abort() }
}

const HERE = 'http://sheet.invalid/', PX = 96, NONE = { marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0 }
/** Opens a page as the engine does, with what else it may ask for. */
async function open(browser: Browser, docs: Readonly<Record<string, string>>, { width, height, dark }: Frame, media: string | undefined = 'screen'): Promise<Page> {
  const page = await browser.open(), loads: unknown[] = []
  await page.call('Page.enable')
  page.on('Fetch.requestPaused', ({ requestId, request }) => {
    const { url } = request as { url: string }, body = docs[url]
    if (body === undefined && !url.endsWith('favicon.ico')) say(`  asked for ${url.slice(0, 80)}`)
    const answer = body === undefined ? page.call('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' })
      : page.call('Fetch.fulfillRequest', { requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: 'text/html; charset=utf-8' }, { name: 'Content-Security-Policy', value: "script-src 'none'" }], body: Buffer.from(body).toString('base64') })
    void answer.catch(() => undefined)
  })
  await page.call('Fetch.enable', { patterns: [{ urlPattern: '*' }] })
  page.on('Page.lifecycleEvent', ({ name, loaderId }) => { if (name === 'load') loads.push(loaderId) })
  await page.call('Page.setLifecycleEventsEnabled', { enabled: true })
  await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
  await page.call('Emulation.setEmulatedMedia', { ...(media ? { media } : {}), features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
  const { loaderId } = await page.call('Page.navigate', { url: HERE })
  while (!loads.includes(loaderId)) await page.once('Page.lifecycleEvent')
  await page.run(async () => {
    const all = [document, ...[...document.querySelectorAll('iframe')].flatMap(f => (f.contentDocument ? [f.contentDocument] : []))]
    for (const d of all) { d.body.getBoundingClientRect(); await d.fonts.ready; for (const a of d.getAnimations()) { try { a.finish() } catch { a.pause() } } }
  })
  return page
}

/** A page that shows another one in a window of exactly the frame, `times` as large as it is. */
const host = ({ width, height }: Frame, times: number, title: string) => `<!doctype html><html lang="ko"><meta charset="utf-8"><title>${title}</title><style>@page{size:${width * times}px ${height * times}px;margin:0}html,body{margin:0;padding:0}body{width:${width * times}px;height:${height * times}px;overflow:hidden}iframe{display:block;border:0;width:${width}px;height:${height}px;transform-origin:0 0;${times === 1 ? '' : `transform:scale(${times})`}}</style><iframe data-sheet src="${HERE}page"></iframe></html>`

interface Weight { readonly megabytes: number; readonly worked: number }
const UNITS = [1, 60, 3600, 86_400]
async function weigh(browser: Browser): Promise<Weight> {
  const programs = await browser.programs()
  const { stdout } = await run('ps', ['-o', 'pid=,rss=,time=', '-p', programs.join(',')]).catch(() => ({ stdout: '' }))
  const rows = stdout.split('\n').filter(r => r.trim()).map(r => r.trim().split(/\s+/)), megabytes = rows.reduce((sum, r) => sum + Number(r[1]), 0) / 1024
  // On Linux ps tells whole seconds.
  if (platform() === 'linux') { const ticks = await Promise.all(programs.map(p => readFile(`/proc/${p}/stat`, 'utf8').then(s => { const f = s.slice(s.lastIndexOf(')') + 2).split(' '); return Number(f[11]) + Number(f[12]) }, () => 0))); return { megabytes, worked: ticks.reduce((a, b) => a + b, 0) / 100 } }
  return { megabytes, worked: rows.reduce((sum, r) => sum + r[2]!.split(/[-:]/).reverse().reduce((s, part, i) => s + Number(part) * UNITS[i]!, 0), 0) }
}
interface Cost { readonly ms: number; readonly worked: number; readonly peak: number }
async function weighed<T>(browser: Browser, work: () => Promise<T>): Promise<[T, Cost]> {
  const before = await weigh(browser)
  let peak = before.megabytes, going = true
  const watch = (async () => { while (going) { const now = await weigh(browser).catch(() => undefined); if (now) peak = Math.max(peak, now.megabytes); await pause(40) } })()
  const started = performance.now()
  try { const result = await work(), ms = performance.now() - started; going = false; await watch; return [result, { ms: Math.round(ms), worked: Math.round(((await weigh(browser)).worked - before.worked) * 100) / 100, peak: Math.round(peak) }] }
  finally { going = false }
}
const cost = ({ ms, worked, peak }: Cost) => `${ms} ms, ${worked} s of work, ${peak} MB`

async function print(page: Page, width: number, height: number, more: Record<string, unknown> = {}): Promise<Buffer> {
  const { data } = await page.call('Page.printToPDF', { printBackground: true, displayHeaderFooter: false, ...NONE, paperWidth: width / PX, paperHeight: height / PX, pageRanges: '1', ...more })
  return Buffer.from(String(data), 'base64')
}
const shoot = async (page: Page, { width, height }: Frame, scale: number, fast: boolean) => {
  const { data } = await page.call('Page.captureScreenshot', { format: 'png', optimizeForSpeed: fast, captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale } })
  return Buffer.from(String(data), 'base64')
}

/** What a PDF is made of, in a few lines. `times`: how much larger its paper is than its frame. */
function describe(file: Buffer, times = 1) {
  const pdf = openPdf(file), page = pdf.pages[0]!, media = (page.entries.get('/MediaBox') as number[]), it = readPage(pdf, page), place = (b: Parameters<typeof inPx>[0]) => { const p = inPx(b, media[3]!); return { x: p.x / times, y: p.y / times, w: p.w / times, h: p.h / times } }
  const pictures = it.pictures.map(p => ({ kind: p.kind, as: p.as, across: p.across, down: p.down, dots: Math.round(p.dots * times), tag: p.tag, ...place(p.box) }))
  return { bytes: file.length, pages: pdf.pages.length, media, tagged: pdf.root.entries.has('/StructTreeRoot'), letters: it.letters, blends: it.blends, pictures, shadings: it.shadings.map(s => ({ type: s.type, ...place(s.box) })), fonts: [...it.fonts].map(([name, f]) => ({ name, ...f })) }
}
const brief = (d: ReturnType<typeof describe>) => {
  const dots = Map.groupBy(d.pictures, p => p.dots)
  return `${d.bytes} bytes, ${d.pages} page, ${d.media.slice(2).join('x')} pt, ${d.tagged ? 'tagged' : 'no tags'}, ${d.letters} letters, ${d.pictures.length} pictures (${[...dots].sort((a, b) => a[0] - b[0]).slice(0, 8).map(([k, v]) => `${v.length} of ${k} dpi`).join(', ')}), ${d.shadings.length} shadings${d.blends.length ? `, ${d.blends.join(' ')}` : ''}, fonts ${d.fonts.map(f => `${f.name.replace(/^\/\w+\+/, '')} ${f.kind.slice(1)}${f.inside ? '' : ' NOT INSIDE'}`).join('; ')}`
}

/** The words that can be seen, in the order of the page. */
const words = (page: Page) => page.run(() => {
  const all: string[] = [], walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = walk.nextNode(); node; node = walk.nextNode()) {
    const e = node.parentElement!
    if (/^(style|script|title|desc)$/.test(e.localName) || !e.checkVisibility()) continue
    const range = document.createRange(); range.selectNodeContents(node)
    const r = range.getBoundingClientRect(), text = (node.textContent ?? '').trim().replace(/\s+/g, ' ')
    if (text && r.width) all.push(text)
  }
  return all
})

const program = (await findBrowser(undefined))!, fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts)
let browser = await startBrowser(program), ended = false
const follow = (one: Browser) => { ended = false; void one.gone.then(() => { if (browser === one) ended = true }) }
follow(browser)
/** The browser, or a new one where a drawing took the last one with it. */
const ready = async () => { if (ended) { say('(a new browser)'); browser = await startBrowser(program); follow(browser) } return browser }
say(`${browser.product} at ${program} on ${platform()}`)
results['product'] = browser.product

// Pictures for the page of single effects: a photograph has no hard edges and a JPEG no alpha.
const assets = new Map<string, Asset>()
await guarded('assets', async () => {
  const page = await browser.open()
  const paint = (css: string) => page.run((style: string) => { document.documentElement.style.background = 'none'; document.body.style.cssText = `margin:0;width:640px;height:400px;${style}` }, css)
  await page.call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })
  const take = async (format: string) => Buffer.from(String((await page.call('Page.captureScreenshot', { format, quality: 90, clip: { x: 0, y: 0, width: 640, height: 400, scale: 1 } })).data), 'base64')
  await paint('background:radial-gradient(circle at 30% 30%,#fc3,transparent 40%),conic-gradient(from 40deg,#248,#3a6,#e33,#248)')
  assets.set('photo.jpg', { name: 'photo.jpg', type: 'image/jpeg', data: await take('jpeg') })
  await paint('background:linear-gradient(90deg,#248,transparent)')
  assets.set('fade.webp', { name: 'fade.webp', type: 'image/webp', data: await take('webp') })
  await page.close()
})

const designs = join(import.meta.dirname, 'designs'), names = (await readdir(designs)).filter(n => existsSync(join(designs, n, 'page.html')) && (!only || only.includes(n))).sort()
interface Sheet { readonly name: string; readonly frame: Frame; readonly html: string }
const sheets: Sheet[] = []
for (const name of names) await guarded(name, async () => {
  await ready()
  const folder = join(designs, name), html = await readFile(join(folder, 'page.html'), 'utf8'), frame = readFrame((await readFile(join(folder, 'frames.txt'), 'utf8')).split(',')[0]!)!
  const parts = existsSync(join(folder, 'parts')) ? await Promise.all((await readdir(join(folder, 'parts'))).map(async f => ({ name: f.replace(/\.html$/, ''), html: await readFile(join(folder, 'parts', f), 'utf8') }))) : []
  let foundation: Parameters<ReturnType<typeof openHand>['make']>[0]['foundation']
  if (existsSync(join(folder, 'foundation.txt'))) {
    const read = readFoundation(await readFile(join(folder, 'foundation.txt'), 'utf8'))
    if (!read.ok) throw new Error(read.problems.map(p => `line ${p.line}: ${p.why}`).join('; '))
    const order = orderOf(needs(read.value))
    if (order.kind === 'missing' || order.kind === 'circle') throw new Error(`the foundation has no order: ${JSON.stringify(order)}`)
    const values = settle(read.value, order.names)
    if (!values.ok) throw new Error(values.problems.map(p => p.why).join('; '))
    foundation = { read: read.value, values: values.value }
  }
  await fetcher.bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
  const [made, took] = await weighed(browser, () => openHand(browser, fonts).make({ html, lang: 'ko', foundation, parts, assets, frames: [frame] }))
  await mkdir(join(out, name), { recursive: true })
  await writeFile(join(out, name, 'page.html'), made.page)
  await writeFile(join(out, name, 'drawing.webp'), made.shown[0]!.picture)
  sheets.push({ name, frame, html: made.page })
  say(`made ${name}: ${made.page.length} characters, ${cost(took)}; fonts ${made.fonts.map(f => `${f.asked}>${f.drew}${f.carried ? '' : ' (not carried)'}`).join(', ')}${made.refused.length ? `; refused ${made.refused.join(', ').slice(0, 200)}` : ''}`)
})

const LADDER = [1, 2, 3, 4, 5, 6, 8], WEIGHED = new Set(['laundry-3', 'slide', 'card', 'tasteful-poster-fable'])
for (const { name, frame, html } of sheets) {
  const { width, height } = frame, at = (file: string) => join(out, name, file), of: Record<string, unknown> = (results[name] = { frame })
  say(`\n== ${name} ${width}x${height}${frame.dark ? ' dark' : ''}`)
  await guarded(`${name}, pictures`, async () => {
    await ready()
    const page = await open(browser, { [HERE]: html }, frame, undefined)
    await writeFile(at('words.json'), JSON.stringify(await words(page)))
    if (name === 'effects') await writeFile(at('cells.json'), await readFile(join(designs, name, 'cells.json')))
    const sizes: unknown[] = []
    for (const scale of WEIGHED.has(name) ? LADDER : [1, 4]) for (const fast of WEIGHED.has(name) ? [true, false] : [false]) {
      if (Math.max(width, height) * scale > 16_000) continue
      if (ended) break
      await guarded(`${name} at ${scale}`, async () => {
        const [png, took] = await weighed(browser, () => shoot(page, frame, scale, fast))
        sizes.push({ scale, fast, bytes: png.length, ...took })
        say(`png x${scale}${fast ? ' for speed' : ''}: ${width * scale}x${height * scale}, ${(png.length / 1e6).toFixed(2)} MB, ${cost(took)}`)
        if (!fast && (scale === 1 || scale === 4)) await writeFile(at(`at${scale}.png`), png)
      })
    }
    of['png'] = sizes
    await page.close()
  }, ALL_SIZES)

  const printed: Record<string, unknown> = (of['pdf'] = {})
  const keep = async (variant: string, times: number, work: () => Promise<Buffer>) => guarded(`${name} ${variant}`, async () => {
    const [file, took] = await weighed(browser, work)
    await writeFile(at(`${variant}.pdf`), file)
    const d = describe(file, times)
    printed[variant] = { ...d, ...took }
    say(`pdf ${variant}: ${cost(took)}; ${brief(d)}`)
  })
  const title = html.match(/<title>([^<]*)/)?.[1] ?? name
  await guarded(`${name}, direct`, async () => {
    await ready()
    const page = await open(browser, { [HERE]: html }, frame)
    await keep('plain', 1, () => print(page, width, height))
    await page.run((w: number, h: number) => { const s = document.createElement('style'); s.textContent = `@page{size:${w}px ${h}px!important;margin:0!important}`; document.head.append(s) }, width, height)
    await keep('sized', 1, () => print(page, width, height, { preferCSSPageSize: true }))
    await keep('sized-all', 1, () => print(page, width, height, { preferCSSPageSize: true, pageRanges: '' }))
    await keep('sized-untagged', 1, () => print(page, width, height, { preferCSSPageSize: true, generateTaggedPDF: false }))
    const [raised, took] = await weighed(browser, () => raise(browser, page))
    say(`raised: ${raised.found.grounds.length} grounds, ${raised.found.shapes.length} shapes, ${raised.made} pictures of ${raised.bytes} bytes, ${cost(took)}${raised.found.skipped.length ? `; skipped ${raised.found.skipped.join(', ')}` : ''}`)
    for (const g of raised.found.grounds.slice(0, 40)) say(`   ${g.id}${g.pseudo} ${g.kind} ${g.layer} ${g.width}x${g.height}${g.tiled ? ' tiled' : ''}${g.fades ? ' fades' : ''} ${g.image.slice(0, 70)}`)
    of['raised'] = { ...raised.found, grounds: raised.found.grounds.length, took }
    await keep('sized-raised', 1, () => print(page, width, height, { preferCSSPageSize: true }))
    await writeFile(at('raised.png'), await shoot(page, frame, 1, false))
    await page.close()
  }, ALL_SIZES)
  await guarded(`${name}, media print`, async () => {
    await ready()
    const page = await open(browser, { [HERE]: html }, frame, undefined)
    await keep('as-print', 1, () => print(page, width, height))
    await page.close()
  })
  for (const times of [1, 2, 4]) await guarded(`${name}, framed ${times}`, async () => {
    await ready()
    const page = await open(browser, { [HERE]: host(frame, times, title), [`${HERE}page`]: html }, { ...frame, width: width * times, height: height * times })
    if (times < 4) await keep(`framed${times}`, times, () => print(page, width * times, height * times, { preferCSSPageSize: true }))
    await raise(browser, page)
    await keep(`framed${times}-raised`, times, () => print(page, width * times, height * times, { preferCSSPageSize: true }))
    await page.close()
  }, ALL_SIZES)
  await writeFile(join(out, 'results.json'), JSON.stringify(results, undefined, 1))
}

say('\n== the same bytes')
const day = (file: Buffer) => Buffer.from(file.toString('latin1').replace(/\(D:\d{14}[^)]*\)/g, all => '#'.repeat(all.length)), 'latin1')
const differs = (a: Buffer, b: Buffer) => { const places: string[] = []; let count = a.length === b.length ? 0 : Math.abs(a.length - b.length); for (let i = 0; i < Math.min(a.length, b.length); i++) if (a[i] !== b[i]) { count++; if (places.length < 6) { places.push(`${i}: ${JSON.stringify(a.toString('latin1', Math.max(0, i - 30), i + 30))}`); i += 60 } } return count ? `${count} bytes differ (${a.length} and ${b.length}) at ${places.join(' ; ')}` : 'the same' }
const again = sheets.filter(s => ['laundry-3', 'slide', 'card', 'tasteful-poster-fable', 'effects'].includes(s.name))
const kept = new Map<string, Buffer[]>()
for (const round of [1, 2, 3]) {
  // The third round is another browser, which has drawn nothing before.
  if (round === 3 && !ended) { const old = browser; browser = await startBrowser(program); follow(browser); await old.close() }
  await ready()
  for (const { name, frame, html } of round === 3 ? again.toReversed() : again) await guarded(`${name}, again`, async () => {
    const direct = await open(browser, { [HERE]: html }, frame)
    await direct.run((w: number, h: number) => { const s = document.createElement('style'); s.textContent = `@page{size:${w}px ${h}px!important;margin:0!important}`; document.head.append(s) }, frame.width, frame.height)
    const files = [await print(direct, frame.width, frame.height, { preferCSSPageSize: true })]
    await raise(browser, direct)
    files.push(await print(direct, frame.width, frame.height, { preferCSSPageSize: true }), await shoot(direct, frame, 1, false), await shoot(direct, frame, 3, false))
    await direct.close()
    const framed = await open(browser, { [HERE]: host(frame, 1, name), [`${HERE}page`]: html }, frame)
    files.push(await print(framed, frame.width, frame.height, { preferCSSPageSize: true }))
    await framed.close()
    for (const [i, file] of files.entries()) kept.set(`${name} ${['sized', 'raised', 'png x1', 'png x3', 'framed'][i]}`, [...(kept.get(`${name} ${['sized', 'raised', 'png x1', 'png x3', 'framed'][i]}`) ?? []), file])
  })
}
for (const [what, [a, b, c]] of kept) if (a && b && c) say(`${what}: again ${differs(day(a), day(b))}; in another browser ${differs(day(a), day(c))}; with its dates ${differs(a, c)}`)

await browser.close()
await writeFile(join(out, 'results.json'), JSON.stringify(results, undefined, 1))
