// Prints every design with the engine's own `print`, and as Chromium prints it
// by itself, and keeps both for hold.py. Then asks whether it is the same
// twice, and where pictures of one page differ on this system.
//   node run/made.ts OUT
import { execFile } from 'node:child_process'
import { appendFileSync, existsSync, mkdirSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { platform } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { print, type Printed, type Wish } from '../src/carry/print.ts'
import { readSize } from '../src/carry/sizes.ts'
import type { Asset } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw, type Drawing, type Frame } from '../src/eyes/look.ts'
import { readPng } from '../src/eyes/png.ts'
import { FAR, holdLeft, letGo } from '../src/eyes/side.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

const out = process.argv[2]!, only = process.argv[3]?.split(','), run = promisify(execFile)
mkdirSync(out, { recursive: true })
const say = (line: string) => { console.log(line); appendFileSync(join(out, 'told.txt'), `${line}\n`) }
const guarded = async <T>(what: string, work: () => Promise<T>, longest = 180_000): Promise<T | undefined> => {
  const late = new AbortController()
  try { return await Promise.race([work(), pause(longest, undefined, { signal: late.signal }).then(() => { throw new Error(`took more than ${longest / 1000} s`) })]) }
  catch (problem) { say(`FAILED ${what}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 4).join(' | ') : String(problem)}`); return undefined } finally { late.abort() }
}

const program = (await findBrowser(undefined))!, fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts)
let browser = await startBrowser(program), ended = false
const follow = (one: Browser) => { ended = false; void one.gone.then(() => { if (browser === one) ended = true }) }
follow(browser)
const ready = async () => { if (ended) { say('(a new browser)'); browser = await startBrowser(program); follow(browser) } return browser }
say(`${browser.product} on ${platform()}`)

/** The memory of the browser in MB, at its highest while this is made. */
async function weighed<T>(work: () => Promise<T>): Promise<{ readonly came: T; readonly ms: number; readonly peak: number }> {
  const weigh = async () => { const { stdout } = await run('ps', ['-o', 'rss=', '-p', (await browser.programs()).join(',')]).catch(() => ({ stdout: '' })); return stdout.split('\n').reduce((sum, row) => sum + Number(row.trim() || 0), 0) / 1024 }
  let peak = 0, going = true
  const watch = (async () => { while (going) { peak = Math.max(peak, await weigh().catch(() => 0)); await pause(50) } })(), started = performance.now()
  try { const came = await work(), ms = Math.round(performance.now() - started); return { came, ms, peak: Math.round(peak) } } finally { going = false; await watch }
}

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

interface Sheet { readonly name: string; readonly frame: Frame; readonly html: string; readonly wish: Wish }
const designs = join(import.meta.dirname, 'designs'), names = (await readdir(designs)).filter(n => existsSync(join(designs, n, 'page.html')) && (!only || only.includes(n))).sort(), sheets: Sheet[] = []
for (const name of names) await guarded(name, async () => {
  await ready()
  const folder = join(designs, name), text = (file: string) => readFile(join(folder, file), 'utf8'), html = await text('page.html'), frame = readFrame((await text('frames.txt')).split(',')[0]!)!
  const asked = existsSync(join(folder, 'wish.json')) ? JSON.parse(await text('wish.json')) as { bleed?: number; size?: string } : {}, wish: Wish = { bleed: asked.bleed, size: asked.size ? readSize(asked.size) : undefined }
  const parts = existsSync(join(folder, 'parts')) ? await Promise.all((await readdir(join(folder, 'parts'))).map(async f => ({ name: f.replace(/\.html$/, ''), html: await text(join('parts', f)) }))) : []
  let foundation: Parameters<ReturnType<typeof openHand>['make']>[0]['foundation']
  if (existsSync(join(folder, 'foundation.txt'))) {
    const read = readFoundation(await text('foundation.txt'))
    if (!read.ok) throw new Error(read.problems.map(p => `line ${p.line}: ${p.why}`).join('; '))
    const order = orderOf(needs(read.value))
    if (order.kind === 'missing' || order.kind === 'circle') throw new Error(`the foundation has no order: ${JSON.stringify(order)}`)
    const values = settle(read.value, order.names)
    if (!values.ok) throw new Error(values.problems.map(p => p.why).join('; '))
    foundation = { read: read.value, values: values.value }
  }
  await fetcher.bring(wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map()))
  const made = await openHand(browser, fonts).make({ html, lang: 'ko', foundation, parts, assets, frames: [frame] })
  await mkdir(join(out, name), { recursive: true })
  await writeFile(join(out, name, 'page.html'), made.page)
  sheets.push({ name, frame, html: made.page, wish })
})

/** The runs of words that can be seen inside of the frame, as they are drawn. */
const wordsOf = (page: Drawing, { width, height }: Frame) => page.run((wide: number, high: number) => {
  const all: string[] = [], walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = walk.nextNode(); node; node = walk.nextNode()) {
    const e = node.parentElement!, range = document.createRange()
    if (/^(style|script|title|desc)$/.test(e.localName) || !e.checkVisibility()) continue
    range.selectNodeContents(node)
    const r = range.getBoundingClientRect(), text = (node.textContent ?? '').trim().replace(/\s+/g, ' ')
    if (text && r.width && r.left < wide && r.right > 0 && r.top < high && r.bottom > 0) all.push(text)
  }
  return all
}, width, height)

const kept = new Map<string, Map<string, Buffer>[]>(), keep = (name: string, printed: Printed) => { kept.set(name, [...kept.get(name) ?? [], new Map(printed.files.map(f => [f.name, f.data]))]) }
const results: Record<string, unknown> = {}
for (const { name, frame, html, wish } of sheets) await guarded(name, async () => {
  await ready()
  const { width, height, dark } = frame, at = (file: string) => join(out, name, file), page = await draw(browser, html)
  say(`\n== ${name} ${width}x${height}${dark ? ' dark' : ''}`)
  await page.wants(frame)
  await writeFile(at('words.json'), JSON.stringify(await wordsOf(page, frame)))
  if (existsSync(join(designs, name, 'cells.json'))) await writeFile(at('cells.json'), await readFile(join(designs, name, 'cells.json')))
  const left = await page.run(holdLeft, FAR), { data: twice } = await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: left, y: 0, width, height, scale: 2 } })
  if (left) await page.run(letGo)
  await writeFile(at('at2.png'), Buffer.from(String(twice), 'base64'))
  // As it comes when nobody makes the page ready for it.
  await page.run((w: number, h: number) => { document.head.appendChild(document.createElement('style')).textContent = `@page{size:${w}px ${h}px!important;margin:0!important}` }, width, height)
  await page.call('Emulation.setEmulatedMedia', { media: 'screen', features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
  await page.settle()
  const { data } = await page.call('Page.printToPDF', { printBackground: true, preferCSSPageSize: true, marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0, paperWidth: width / 96, paperHeight: height / 96, pageRanges: '1' })
  await writeFile(at('before.pdf'), Buffer.from(String(data), 'base64'))
  await page.close()

  const { came, ms, peak } = await weighed(() => print(browser, html, frame, wish))
  keep(name, came)
  for (const { name: file, data: bytes } of came.files) await writeFile(at(file.endsWith('.pdf') ? 'made.pdf' : /x\.png$/.test(file) ? 'large.png' : 'at1.png'), bytes)
  for (const line of came.say) say(`  ${line}`)
  for (const l of came.lost) say(`  lost in ${l.in}, ${l.what} (${l.outcome}): ${l.say}`)
  say(`  ${came.files.map(f => `${f.name} ${(f.data.length / 1e6).toFixed(2)} MB`).join(', ')}; all of it ${ms} ms, ${peak} MB of memory; as it came ${(String(data).length * 0.75 / 1e6).toFixed(2)} MB`)
  results[name] = { frame, wish, ms, peak, say: came.say, lost: came.lost, files: came.files.map(f => [f.name, f.data.length]) }
  // For hold.py: how much of the page lies around the sheet.
  await writeFile(at('about.json'), JSON.stringify({ width, height, around: /to cut off\.$/.test(came.say.at(-1) ?? '') ? Math.ceil((wish.bleed! / 25.4) * 96) : 0 }))
})
await writeFile(join(out, 'results.json'), JSON.stringify(results, undefined, 1))

/** Where two pictures of one size differ, and by how much. */
function apart(one: Buffer, other: Buffer): string {
  if (one.equals(other)) return ''
  const a = readPng(one), b = readPng(other), n = a.channels
  if (a.width !== b.width || a.height !== b.height || n !== b.channels) return 'of another size'
  let count = 0, most = 0, left = Infinity, top = Infinity, right = -1, low = -1
  for (let i = 0; i < a.data.length; i += n) {
    let far = 0
    for (let c = 0; c < n; c++) far = Math.max(far, Math.abs(a.data[i + c]! - b.data[i + c]!))
    if (!far) continue
    const x = (i / n) % a.width, y = Math.floor(i / n / a.width)
    count++; most = Math.max(most, far); left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); low = Math.max(low, y)
  }
  return count ? `${count} of ${a.width * a.height} px by up to ${most}, in ${left},${top}-${right},${low}` : 'in its bytes alone'
}

/** The ones that the first run drew several times. */
const KNOWN = ['card', 'effects', 'laundry-3', 'slide', 'tasteful-poster-fable', 'h12-layers']
say('\n== the same twice')
for (const round of ['again', 'in another browser']) {
  if (round !== 'again' && !ended) { const old = browser; browser = await startBrowser(program); follow(browser); await old.close() }
  // A browser that has drawn nothing before, and in the other order, is the harder question, so it is asked of every design.
  for (const { name, frame, html, wish } of round === 'again' ? sheets.filter(s => KNOWN.includes(s.name)) : sheets.toReversed()) await guarded(`${name}, ${round}`, async () => {
    await ready()
    keep(name, await print(browser, html, frame, wish))
    const [first, now] = [kept.get(name)![0]!, kept.get(name)!.at(-1)!], other: string[] = []
    for (const [file, bytes] of first) { const is = now.get(file); if (!is) other.push(`${file} is gone`); else if (!is.equals(bytes)) other.push(`${file} differs: ${/\d\.png$/.test(file) ? apart(bytes, is) : `${bytes.length} and ${is.length} bytes`}`) }
    say(`${name} ${round}: ${other.length ? other.join('; ') : 'the same bytes'}`)
    kept.set(name, [first])
  })
}

say('\n== pictures of one page: how large, how long, how much memory, and whether the second is the first')
const LADDER = [1, 2, 3, 4, 6]
for (const { name, frame, html } of sheets.filter(s => KNOWN.includes(s.name))) await guarded(`${name}, larger and larger`, async () => {
  await ready()
  const page = await draw(browser, html), { width, height } = frame
  await page.wants(frame)
  for (const scale of LADDER) {
    const shoot = async () => Buffer.from(String((await page.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale } })).data), 'base64')
    const { came: [first, second], ms, peak } = await weighed(async () => [await shoot(), await shoot()] as const)
    say(`${name} x${scale}: ${width * scale}x${height * scale}, ${((width * height * scale * scale) / 1e6).toFixed(1)} million px, ${(first.length / 1e6).toFixed(2)} MB, ${Math.round(ms / 2)} ms each, ${peak} MB of memory; ${apart(first, second) || 'the same twice'}`)
  }
  await page.close()
}, 400_000)
await browser.close()
