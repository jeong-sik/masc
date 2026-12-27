// What is told of pages as they are heard, and how each reads. Tells too what it
// costs to ask the browser for that, and whether a drawing changes by it: each
// page is drawn three times, twice by a browser that says nothing when it is
// asked what is heard. The first of these brings the fonts and is not timed.
//
//   node run/held.ts /tmp/out
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'
import { aloud } from '../src/aloud.ts'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import { CHECKS } from '../src/eyes/checks.ts'
import type { Frame, Seen } from '../src/eyes/look.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { outline } from '../src/outline.ts'
import { type Hand, type Job, type Made, openHand } from '../src/studio.ts'
import { tell } from '../src/tell.ts'
import { settle } from '../src/values.ts'
import { verdictOf } from '../src/verdict.ts'
import { wantedBy } from '../src/wanted.ts'

type Json = Record<string, unknown>
const out = process.argv[2] ?? '/tmp/out', HERE = import.meta.dirname
const costs = new Map<string, number[]>()
const took = (what: string, ms: number) => { const all = costs.get(what) ?? []; all.push(ms); costs.set(what, all) }
const share = (all: readonly number[], of: number) => all.toSorted((a, b) => a - b)[Math.min(all.length - 1, Math.floor(all.length * of))] ?? 0
const mean = (all: readonly number[]) => all.reduce((a, b) => a + b, 0) / all.length

// -- The pages. --

function founded(text: string): Job['foundation'] {
  const read = readFoundation(text)
  if (!read.ok) throw new Error(read.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  return { read: read.value, values: settled.value }
}
/** A picture that no compression makes smaller, as a photograph is. */
function noise(width: number, height: number, seed: number): Buffer {
  const row = width * 3 + 1, all = Buffer.alloc(height * row)
  let x = seed
  for (let i = 0; i < all.length; i++) if (i % row) { x = (Math.imul(x, 1664525) + 1013904223) >>> 0; all[i] = x >>> 24 }
  const chunk = (type: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(type), data]), whole = Buffer.alloc(body.length + 8); whole.writeUInt32BE(data.length); body.copy(whole, 4); whole.writeUInt32BE(crc32(body), body.length + 4); return whole }
  const head = Buffer.alloc(13)
  head.writeUInt32BE(width, 0); head.writeUInt32BE(height, 4); head.set([8, 2, 0, 0, 0], 8)
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(all, { level: 1 })), chunk('IEND', Buffer.alloc(0))])
}
interface One { readonly name: string; readonly job: Job }
const text = (path: string) => readFile(path, 'utf8'), framesOf = (all: string): readonly Frame[] => all.split(',').map(f => readFrame(f)!)
const bare = (html: string, frames: string, assets: Job['assets'] = new Map()): Job => ({ html, lang: 'ko', foundation: undefined, parts: [], assets, frames: framesOf(frames) })
async function pages(): Promise<One[]> {
  const all: One[] = []
  for (const f of (await readdir(join(HERE, 'pages'))).filter(f => f.endsWith('.html')).toSorted()) all.push({ name: `m-${basename(f, '.html')}`, job: bare(await text(join(HERE, 'pages', f)), '390,1440') })
  for (const name of (await readdir(join(HERE, 'designs'))).toSorted()) {
    const folder = join(HERE, 'designs', name), parts = join(folder, 'parts')
    all.push({ name, job: {
      html: await text(join(folder, 'page.html')), lang: 'ko', foundation: founded(await text(join(folder, 'foundation.txt'))), assets: new Map(), frames: framesOf((await text(join(folder, 'frames.txt'))).trim()),
      parts: existsSync(parts) ? await Promise.all((await readdir(parts)).map(async p => ({ name: basename(p, '.html'), html: await text(join(parts, p)) }))) : [],
    } })
  }
  // Long ones and heavy ones, for what it costs.
  for (const rows of [500, 2000]) {
    const list = Array.from({ length: rows }, (_, i) => `<li><h2>줄 ${i}</h2><p>통밀과 물, 소금으로 <a href="#r${i}">만든 빵</a></p></li>`).join('')
    all.push({ name: `rows-${rows}`, job: bare(`<main><h1>긴 쪽</h1><ul>${list}</ul></main>`, '390') })
  }
  const photos = ['a.png', 'b.png', 'c.png', 'd.png', 'e.png'].map((name, i) => [name, { name, type: 'image/png', data: noise(1000, 700, i + 7) }] as const)
  all.push({ name: 'photographs', job: bare(`<main><h1>사진</h1>${photos.map(([name]) => `<p>오늘의 사진</p><img src="asset:${name}" alt="${name}" style="display:block;width:100%">`).join('')}</main>`, '390,1440', new Map(photos)) })
  return all
}

// -- Two browsers, one of which hears nothing. --

const NOTHING: Readonly<Record<string, Json>> = { 'Accessibility.getFullAXTree': { nodes: [] }, 'DOMSnapshot.captureSnapshot': { strings: [], documents: [] }, 'Accessibility.disable': {} }
const real = await startBrowser((await findBrowser(undefined))!)
const answering = (answer: (page: Page, method: string, params: Json | undefined) => Promise<Json>): Browser => ({ ...real, open: async () => { const page = await real.open(); return { ...page, call: (method, params) => answer(page, method, params) } } })
let now = ''
const deaf = answering((page, method, params) => { const nothing = NOTHING[method]; return nothing ? Promise.resolve(nothing) : page.call(method, params) })
const hearing = answering(async (page, method, params) => {
  if (!NOTHING[method]) return page.call(method, params)
  const from = performance.now(), answer = await page.call(method, params), ms = performance.now() - from
  took(method, ms)
  if (now === 'photographs') took(`${method}, with photographs`, ms)
  return answer
})

// -- What changes. --

const HEARD = new Set(['named', 'keyboard', 'heading', 'main', 'table', 'spelled', 'language']), LIMITS = CHECKS.filter(({ check, kind }) => HEARD.has(kind) || check === 'picture.named')
/** What is seen, without what only the points of a picture can be held against. */
const wordsOf = <T extends object>(all: readonly T[]) => all.map(one => Object.fromEntries(Object.entries(one).filter(([key]) => !/^(points|mixed|blanks)$/.test(key))))
const plain = ({ seen: { frame, whole, facts, lines, nodes, unread, measured } }: { readonly seen: Seen }): unknown => JSON.parse(JSON.stringify({
  frame, whole, nodes, unread, lines: wordsOf(lines), facts: { ...facts, typed: wordsOf(facts.typed) }, measured: measured.filter(m => !LIMITS.some(l => l.check === m.check)),
}))
const brief = (value: unknown) => (JSON.stringify(value) ?? 'nothing').slice(0, 60)
function* differences(a: unknown, b: unknown, path: string): Generator<string> {
  if (Object.is(a, b)) return
  if (typeof a !== 'object' || typeof b !== 'object' || a === null || b === null) { yield `${path}: ${brief(a)} and ${brief(b)}`; return }
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) yield* differences(Reflect.get(a, key), Reflect.get(b, key), `${path}.${key}`)
}
// Not every engine names the check of a bound, but each says its text.
const boundsOf = (made: Made) => JSON.parse(JSON.stringify(made.bounds.filter(b => !LIMITS.some(l => l.text === b.text)))) as unknown
function changes(one: Made, other: Made): string[] {
  const all = [...differences(boundsOf(one), boundsOf(other), 'bounds')]
  for (const [i, a] of one.shown.entries()) {
    const b = other.shown[i]!, at = nameOf(a.seen.frame)
    if (!a.picture.equals(b.picture)) all.push(`${at}: another picture`)
    all.push(...differences(plain(a), plain(b), at))
  }
  return all
}

await mkdir(join(out, 'pages'), { recursive: true })
const said: string[] = [], say = (line: string) => { console.log(line); said.push(line) }
say(`${process.platform} ${process.arch}, ${real.product}`)
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hands = { deaf: openHand(deaf, fonts), hearing: openHand(hearing, fonts) }
const timed = async (which: keyof typeof hands, job: Job): Promise<Made> => {
  const from = performance.now(), made = await (hands[which] satisfies Hand).make(job)
  took(`a draft, ${which}${now === 'photographs' ? ', with photographs' : ''}`, performance.now() - from)
  return made
}
let told = 0
try {
  for (const [nth, { name, job }] of (await pages()).entries()) {
    now = name
    try {
      await fetcher.bring(wantedBy([job.html, ...job.parts.map(p => p.html)], job.foundation?.values ?? new Map()))
      const first = await hands.deaf.make(job)
      // One after the other in turn, so that neither is always the warmer one.
      const early = nth % 2 ? await timed('hearing', job) : undefined, silent = await timed('deaf', job), made = early ?? await timed('hearing', job)
      const alone = changes(first, silent), by = changes(silent, made)
      const lines = LIMITS.flatMap(({ check, text }) => {
        const bound = made.bounds.find(b => b.text === text), verdict = bound && verdictOf(bound, bound.readings.filter(r => r.meant === undefined))
        return verdict?.kind === 'broken' ? verdict.by.map(r => `${check}: ${r.say}`) : []
      })
      if (lines.length) told++
      say(`== ${name}${alone.length ? `; two silent ones differ in ${alone.length}: ${alone.slice(0, 4).join('; ')}` : ''}${by.length ? `; HEARING CHANGES ${by.length}: ${by.slice(0, 6).join('; ')}` : ''}`)
      for (const line of lines) say(`   ${line}`)
      await writeFile(join(out, 'pages', `${name}.report.txt`), `${tell(made)}\n`)
      await writeFile(join(out, 'pages', `${name}.heard.txt`), `${made.shown.map(({ seen }) => `# ${nameOf(seen.frame)}\n${aloud(seen)}`).join('\n\n')}\n`)
      await writeFile(join(out, 'pages', `${name}.outline.txt`), `${made.shown.map(({ seen }) => outline({ ...seen, carried: made.carried }, job.foundation?.values)).join('\n\n')}\n`)
    } catch (problem) { say(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally {
  await real.close()
  say(`\n${told} pages are told something as they are heard\n\nms${' '.repeat(52)}  middle  9 of 10     most     mean  times`)
  for (const [what, all] of costs) say(`${what.padEnd(54)} ${[share(all, 0.5), share(all, 0.9), Math.max(...all), mean(all)].map(ms => ms.toFixed(1).padStart(8)).join(' ')} ${String(all.length).padStart(6)}`)
  await writeFile(join(out, 'held.txt'), `${said.join('\n')}\n`)
}
