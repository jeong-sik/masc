// Whether a picture lacks anything when the browser is started without --run-all-compositor-stages-before-draw. With it
// a window waits without an end for what a frame lacks, and some never draw their first page (run 52156555945: 8 of 48
// browsers with it, 0 of 186 without). It came so that a box that scrolls is not shown without its words. A day later
// CCSlimming was switched off, which took what lies out of sight for painted. So both are tried in all four ways, on
// pages with many such boxes, with large photographs, and on those that lost letters before.
//   node run/without.ts WAY SECONDS OUT
//   first       the flag, as until now: one round, whose pictures all others are held against
//   flag        the same, again and again
//   none        without the flag
//   slim        without the flag and with CCSlimming, as it was before both
//   slim-flag   the flag and CCSlimming
import { chmod, mkdir, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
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

const [name = 'first', seconds = '60', folder = '.'] = process.argv.slice(2), out = resolve(folder), way = name.split('.')[0]!, FIRST = '/tmp/without-first'
if (!['first', 'flag', 'none', 'slim', 'slim-flag'].includes(way)) throw new Error(`there is no way called "${way}"`)
await mkdir(FIRST, { recursive: true })
const STAGES = '--run-all-compositor-stages-before-draw', real = await findBrowser(undefined), program = `/tmp/without-${name}.sh`
await writeFile(program, `#!/bin/bash
args=()
for one in "$@"; do
  case "$one" in
    ${STAGES}) ;;
    --disable-features=*) args+=("${way.startsWith('slim') ? '${one/,CCSlimming/}' : '$one'}") ;;
    *) args+=("$one") ;;
  esac
done
exec "${real}" "\${args[@]}" ${way === 'none' || way === 'slim' ? '' : STAGES}
`)
await chmod(program, 0o755)

/** The least that is a photograph: large, and each of another colour. */
function photograph(hue: number, width = 1800, height = 1200): string {
  const rows = Buffer.alloc((width * 3 + 1) * height)
  for (let y = 0; y < height; y++) for (let x = 0, at = y * (width * 3 + 1) + 1; x < width; x++, at += 3) {
    const light = 8 * Math.round(16 + 11 * Math.sin((x + hue * 40) / 170) * Math.cos(y / (90 + hue * 9)))
    rows[at] = light; rows[at + 1] = (light * (3 + (hue % 4))) / 7; rows[at + 2] = 255 - light
  }
  const part = (kind: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(kind, 'latin1'), data]), all = Buffer.alloc(body.length + 8); all.writeUInt32BE(data.length, 0); body.copy(all, 4); all.writeUInt32BE(crc32(body), body.length + 4); return all }
  const about = Buffer.alloc(13); about.writeUInt32BE(width, 0); about.writeUInt32BE(height, 4); about[8] = 8; about[9] = 2
  return `data:image/png;base64,${Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', about), part('IDAT', deflateSync(rows, { level: 3 })), part('IEND', Buffer.alloc(0))]).toString('base64')}`
}
const WORDS = 'flour water salt oven crust crumb starter rye spelt bran proof fold steam stone basket linen score loaf slice butter'.split(' ')
const line = (n: number, words = 7) => Array.from({ length: words }, (_, i) => WORDS[(n * 5 + i * 3) % WORDS.length]).join(' '), rows = (from: number, count: number) => Array.from({ length: count }, (_, i) => `<p>${from + i}. ${line(from + i)}</p>`).join('')
const BOXES = `<style>
  body { margin: 0; padding: 24px; background: #fdf6e7; color: #2b1d0e; font: 16px/1.6 sans-serif } h1 { font-size: 44px; line-height: 1.1 }
  .list { height: 220px; overflow: auto; background: #fff; border: 1px solid #cbb994; padding: 12px } .list p { margin: 0 0 8px }
  .wide { overflow-x: auto; white-space: pre; background: #1f1a14; color: #f3e6cf; padding: 16px; font: 13px/1.5 monospace }
  .deck { display: flex; gap: 12px; overflow-x: scroll; scroll-snap-type: x mandatory } .deck div { flex: 0 0 240px; scroll-snap-align: start; background: #a83f2a; color: #fff; padding: 20px; border-radius: 16px }
  .in { height: 100px; background: #f2e3c4 } .bar { position: sticky; top: 0; background: #2b1d0e; color: #fff; padding: 4px 8px }
  .up { will-change: transform; background: #2f4858; color: #fff; padding: 20px } .veil { overflow: auto; height: 120px; opacity: .96; background: #fff; border-radius: 20px; padding: 12px }
</style><h1>Slow bread</h1>${Array.from({ length: 9 }, (_, i) => `<section><h2>Batch ${i + 1}</h2>
  <div class="list"><div class="bar">All that ${WORDS[i]} needs</div>${rows(i * 40 + 1, 30)}</div><div class="wide">${line(i, 60)}\n${line(i + 9, 60)}</div>
  <div class="deck">${Array.from({ length: 9 }, (_, k) => `<div>${line(i * 9 + k)}</div>`).join('')}</div>
  <div class="list"><p>${line(i + 3)}</p><div class="list in">${rows(i * 7 + 1, 12)}</div><p>${line(i + 5)}</p></div><div class="up">${line(i + 11)}</div><div class="veil">${rows(i * 5 + 2, 9)}</div></section>`).join('')}`
const PHOTOS = `<style>
  body { margin: 0; background: #14110d; color: #fff; font: 20px/1.5 sans-serif } img { display: block; width: 100% } .cover { height: 520px; display: grid; place-content: center; font-size: 52px; background: center / cover }
  .strip { display: flex; overflow-x: auto; height: 260px } .strip img { width: 420px; height: 260px; object-fit: cover; flex: none } p { padding: 0 24px }
</style><div class="cover" style="background-image:url(${photograph(1)})">Slow bread</div><p>${line(1, 20)}</p><img src="${photograph(2)}" alt=""><p>${line(2, 20)}</p>
  <div class="strip"><img src="${photograph(3)}" alt=""><img src="${photograph(4)}" alt=""><img src="${photograph(5)}" alt=""></div><p>${line(3, 20)}</p><div class="cover" style="background-image:url(${photograph(6)})">Four o'clock</div>`

interface Shot { readonly format: unknown; readonly width: number; readonly height: number; readonly scale: number; readonly data: Buffer }
let shots: Shot[] = []
const watched = (eyes: Browser): Browser => ({ ...eyes, async open() {
  const page = await eyes.open()
  return { ...page, async call(method: string, params: Record<string, unknown> = {}) {
    const came = await page.call(method, params)
    if (method === 'Page.captureScreenshot') shots.push({ format: params['format'], ...params['clip'] as { width: number; height: number; scale: number }, data: Buffer.from(String(came['data']), 'base64') })
    return came
  } }
} })

const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), read = readFoundation(await readFile('run/pages/f.txt', 'utf8'))
if (!read.ok) throw new Error('the foundation was not read')
const order = orderOf(needs(read.value))
if (order.kind !== 'ordered') throw new Error('the foundation goes round in a circle')
const values = settle(read.value, order.names)
if (!values.ok) throw new Error('the foundation has no values')
const jobs: { readonly page: string; readonly job: Job }[] = []
for (const page of ['boxes', 'photos', 'layers', '06-scroll', '03-scroll', 'controls']) {
  const html = page === 'boxes' ? BOXES : page === 'photos' ? PHOTOS : await readFile(`run/pages/${page}.html`, 'utf8'), foundation = page === '06-scroll' ? { read: read.value, values: values.value } : undefined
  await fetcher.bring(wantedBy([html], foundation?.values ?? new Map()))
  jobs.push({ page, job: { html, lang: 'ko', foundation, parts: [], assets: new Map(), frames: ['390', '1440'].map(frameOf) } })
}

/** Where two pictures of one size differ, and by how much. */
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
const bare = (made: Made) => made.shown.flatMap(({ seen }) => seen.lines.filter(l => l.shown && (l.absent || (l.covered ?? 0) > 0.5)).map(l => `${seen.frame.width} "${l.text.slice(0, 30)}"`))

const LATE = Symbol('late'), LONGEST = 90_000, OF_ONE_BROWSER = 6, KEPT = 3
const within = async <T>(work: Promise<T>): Promise<T | typeof LATE> => { let clock: NodeJS.Timeout | undefined; work.catch(() => undefined); try { return await Promise.race([work, new Promise<typeof LATE>(done => { clock = setTimeout(done, LONGEST, LATE) })]) } finally { clearTimeout(clock) } }
const told = new Map<string, { rounds: number; lost: number; other: number; ms: number[] }>(), end = performance.now() + Number(seconds) * 1000
let hung = 0, browsers = 0, product = '', kept = 0
rounds: while (performance.now() < end) {
  const eyes = await startBrowser(program), hand = openHand(watched(eyes), fonts)
  product = eyes.product; browsers++
  try {
    for (let i = 0; i < (way === 'first' ? 1 : OF_ONE_BROWSER); i++) for (const { page, job } of jobs) {
      if (way !== 'first' && performance.now() > end) break rounds
      const about = told.get(page) ?? { rounds: 0, lost: 0, other: 0, ms: [] }, began = performance.now()
      told.set(page, about); shots = []
      const made = await within(hand.make(job))
      if (made === LATE) { hung++; console.log(`HUNG: ${page}, browser ${browsers}, its drawing ${i + 1}`); continue rounds }
      about.rounds++; about.ms.push(performance.now() - began)
      // What the first round lacked, too, such as a line below a bar, is no loss.
      const all = bare(made), known = join(FIRST, `${page}.lost.json`), others: string[] = []
      if (way === 'first') await writeFile(known, JSON.stringify(all))
      const before = JSON.parse(await readFile(known, 'utf8')) as string[], lost = way === 'first' ? all : all.filter(l => !before.includes(l))
      for (const { seen: { frame, whole } } of made.shown) {
        const shot = shots.findLast(s => s.format === 'png' && s.scale === 1 && s.width === frame.width && s.height === whole.height), file = join(FIRST, `${page}.${frame.width}.png`)
        if (!shot) { others.push(`${frame.width}: no picture`); continue }
        if (way === 'first') { await writeFile(file, shot.data); continue }
        const reference = await readFile(file), other = reference.equals(shot.data) ? undefined : apart(readPng(reference), readPng(shot.data))
        if (!other) continue
        others.push(`${frame.width}: ${other}`)
        if (kept < KEPT) { kept++; await writeFile(join(out, `${name}.${page}.${frame.width}.${about.rounds}.png`), shot.data); await writeFile(join(out, `first.${page}.${frame.width}.png`), reference) }
      }
      if (lost.length) about.lost++
      if (others.length) about.other++
      if (lost.length || others.length) console.log(`  ${page} ${about.rounds}: ${[...(lost.length ? [`${lost.length} without letters: ${lost.slice(0, 4).join(', ')}`] : []), ...others].join('; ')}`)
    }
    if (way === 'first') break
  } catch (problem) { console.log(`browser ${browsers}: ${String(problem).slice(0, 300)}`) } finally { await eyes.close() }
}
const middle = (all: number[]) => Math.round(all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)] ?? 0)
console.log(`in short, ${name}: ${hung} hung, ${browsers} browsers (${product}); of each page how often it was drawn, lost letters, looked otherwise, and ms: ${[...told].map(([page, t]) => `${page} ${t.rounds}, ${t.lost}, ${t.other}, ${middle(t.ms)}`).join(' | ')}`)
process.exit(0)
