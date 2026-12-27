// Whether every picture that the engine takes is the same, byte by byte, when its browser is started without
// --run-all-compositor-stages-before-draw. With it one browser in ten never draws an empty first page (run 52156555945).
//   node run/same.ts bring OUT                       fetches the fonts that the pages name, so that no round waits for one
//   node run/same.ts draw ROUND PART/PARTS OUT [ONLY]   draws the pages and notes each picture. ROUND is WAY.NAME
//   node run/same.ts count                           names the pages and what is asked about each
//   node run/same.ts tell OUT ONLY ROUND...          holds the rounds against each other, and writes into ONLY which pages differ by the way
// The ways:
//   flag     with it, as until now
//   none     without it. The round none.own gives each page a browser of its own, as the command line does
//   wait     without it, and two frames pass before each picture
//   images   without it, and a large picture is read before a page that holds it is shown
import { createHash } from 'node:crypto'
import { appendFileSync, existsSync, readFileSync } from 'node:fs'
import { chmod, mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join, resolve } from 'node:path'
import { fold } from '../src/board.ts'
import type { Asset } from '../src/compose.ts'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Hand, type Job, openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'
import { PAGES } from './pages.ts'

const HERE = '/tmp/same', RUN = import.meta.dirname, LONGEST = 180_000, STAGES = '--run-all-compositor-stages-before-draw', IMAGES = '--disable-checker-imaging'
const hashOf = (data: Uint8Array | string) => createHash('sha256').update(data).digest('hex').slice(0, 16)
const real = await findBrowser(undefined)
if (!real) throw new Error('there is no browser')

/** What is asked of the engine about one page. */
interface Asked { readonly what: string; readonly work: (hand: Hand, eyes: Browser, job: Job) => Promise<unknown> }
interface Sheet { readonly name: string; readonly job: Job; readonly asked: readonly Asked[] }
interface Shot { readonly what: string; readonly hash: string }
interface Note { readonly key: string; readonly page: string; readonly ms: number; readonly shots: readonly Shot[]; readonly said: string; readonly hung: number; readonly failed?: string }

// ---------------------------------------------------------------- the pages

const text = (...path: string[]) => readFile(join(RUN, ...path), 'utf8')
async function foundationAt(...path: string[]): Promise<Job['foundation']> {
  const read = readFoundation(await text(...path))
  if (!read.ok) throw new Error(`${path.join('/')}: ${read.problems.map(p => `line ${p.line}: ${p.why}`).join('; ')}`)
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(`${path.join('/')}: ${JSON.stringify(order)}`)
  const values = settle(read.value, order.names)
  if (!values.ok) throw new Error(`${path.join('/')}: ${values.problems.map(p => p.why).join('; ')}`)
  return { read: read.value, values: values.value }
}
/** What lies in a folder, in one order. A run about a few pages has no such folder. */
const inside = async (folder: string) => (existsSync(join(RUN, folder)) ? (await readdir(join(RUN, folder))).sort() : [])
const partsAt = async (...path: string[]) => (existsSync(join(RUN, ...path)) ? Promise.all((await readdir(join(RUN, ...path))).sort().map(async file => ({ name: basename(file, '.html'), html: await text(...path, file) }))) : [])

const MAKE: Asked = { what: 'make', work: (hand, _eyes, job) => hand.make(job) }
const last = ({ frames }: Job) => frames.at(-1)!
/** Everything else that can be looked at: from close by, in a state, with longer words, and while it opens. */
const FURTHER: readonly Asked[] = [
  { what: 'close', work: async (hand, eyes, job) => { const seen = await hand.look(job, last(job), undefined, 2); return seen && [seen, await fold(eyes, seen)] } },
  { what: 'hover', work: (hand, _eyes, job) => hand.during(job, last(job), { state: 'hover', at: undefined, scale: 2 }) },
  { what: 'long', work: (hand, _eyes, job) => hand.under(job, last(job), { stress: 'long', at: undefined, scale: 1 }) },
]
const OPENING: Asked = { what: 'moments', work: (hand, _eyes, job) => hand.after(job, job.frames[0]!, { moments: [0, 200, 400, 800, 1600], at: undefined, scale: 1 }) }

async function sheets(): Promise<Sheet[]> {
  const assets = new Map<string, Asset>(), all: Sheet[] = [], both = ['390', '1440'].map(frameOf)
  for (const [name, type] of [['photo.jpg', 'image/jpeg'], ['fade.webp', 'image/webp']] as const) if (existsSync(join(HERE, 'assets', name))) assets.set(name, { name, type, data: await readFile(join(HERE, 'assets', name)) })
  // The hard ones first, so that a round that is cut short has them.
  for (const [name, html] of Object.entries(PAGES)) all.push({ name, job: { html: html(), lang: 'ko', foundation: undefined, parts: [], assets, frames: both }, asked: [MAKE, ...FURTHER] })
  for (const file of await inside('drafts')) {
    const name = basename(file, '.html')
    all.push({ name, job: { html: await text('drafts', file), lang: /-(pricing|energy)-/.test(name) ? 'en' : 'ko', foundation: undefined, parts: [], assets, frames: both }, asked: [MAKE] })
  }
  for (const name of await inside('designs')) {
    const at = ['designs', name], own = (await text(...at, 'frames.txt')).split(',').map(f => frameOf(f.trim())), ours = own.some(f => !f.fixed)
    all.push({
      name, job: { html: await text(...at, 'page.html'), lang: 'ko', foundation: existsSync(join(RUN, ...at, 'foundation.txt')) ? await foundationAt(...at, 'foundation.txt') : undefined, parts: await partsAt(...at, 'parts'), assets, frames: own },
      asked: ours && !/-\d$/.test(name) ? [MAKE, ...FURTHER, OPENING] : [MAKE],
    })
  }
  for (const file of (await inside('pages')).filter(f => f.endsWith('.html'))) {
    const name = basename(file, '.html'), plain = /^[xwrv]/.test(name)
    const words = existsSync(join(RUN, 'pages', `${name}.txt`)) ? `${name}.txt` : /^[sp]\d/.test(name) ? 'bread.txt' : plain ? undefined : 'f.txt'
    all.push({ name, job: { html: await text('pages', file), lang: 'ko', foundation: words === undefined ? undefined : await foundationAt('pages', words), parts: name.startsWith('p1') ? await partsAt('parts') : [], assets, frames: both }, asked: /^(\d\d-|hover)/.test(name) ? [MAKE, OPENING] : [MAKE] })
  }
  return all
}

// ---------------------------------------------------------------- bringing what they need

async function bring(): Promise<void> {
  await mkdir(join(HERE, 'assets'), { recursive: true })
  const eyes = await startBrowser(real!), page = await eyes.open()
  const paint = (css: string) => page.run((style: string) => { document.documentElement.style.background = 'none'; document.body.style.cssText = `margin:0;width:640px;height:400px;${style}` }, css)
  const take = async (name: string, format: string) => writeFile(join(HERE, 'assets', name), Buffer.from(String((await page.call('Page.captureScreenshot', { format, quality: 90, clip: { x: 0, y: 0, width: 640, height: 400, scale: 1 } }))['data']), 'base64'))
  await page.call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })
  await paint('background:radial-gradient(circle at 30% 30%,#fc3,transparent 40%),conic-gradient(from 40deg,#248,#3a6,#e33,#248)')
  await take('photo.jpg', 'jpeg')
  await paint('background:linear-gradient(90deg,#248,transparent)')
  await take('fade.webp', 'webp')
  await eyes.close()
  const fetcher = openFetcher(openFonts('/tmp/fonts')), all = await sheets(), missing = new Map<string, string>()
  for (const { job } of all) for (const { family, why } of await fetcher.bring(wantedBy([job.html, ...job.parts.map(p => p.html)], job.foundation?.values ?? new Map()))) missing.set(family, why)
  console.log(`${all.length} pages, ${all.reduce((n, s) => n + s.asked.length, 0)} questions about them (${eyes.product}); fonts that did not come: ${[...missing].map(([family, why]) => `${family} (${why.slice(0, 60)})`).join(', ') || 'none'}`)
}

// ---------------------------------------------------------------- drawing them

/** `images` is the commit as it is. `none` lets photographs come later again, and `flag` is the engine as it was before both mends. */
const WAYS: Readonly<Record<string, { readonly more: readonly string[]; readonly less: readonly string[] }>> = { images: { more: [], less: [] }, none: { more: [], less: [IMAGES] }, flag: { more: [STAGES], less: [IMAGES] } }
/** The browser itself where nothing is added, and else a program that starts it with more. */
async function programOf(way: string): Promise<string> {
  const known = WAYS[way]
  if (!known) throw new Error(`there is no way called "${way}"`)
  const { more, less } = known
  if (!more.length && !less.length) return real!
  const file = join(HERE, `browser-${way}.${process.pid}.sh`)
  await writeFile(file, `#!/bin/bash\nargs=()\nfor one in "$@"; do case "$one" in ${less.join('|')}) ;; *) args+=("$one") ;; esac; done\nexec "${real}" "\${args[@]}" ${more.join(' ')}\n`)
  await chmod(file, 0o755)
  return file
}
/** Scripts of a page are switched off, and with them its own calls for a frame. An animation begins with one. */
const twoFrames = (page: Page) => page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } })

/** All that was made, without the pictures, which are held for themselves, and with long words by their hash. */
function plain(value: unknown): unknown {
  if (ArrayBuffer.isView(value)) return hashOf(new Uint8Array(value.buffer, value.byteOffset, value.byteLength))
  if (typeof value === 'string') return value.length > 400 ? hashOf(value) : value
  if (value instanceof Map || value instanceof Set) return [...value].map(plain)
  if (Array.isArray(value)) return value.map(plain)
  if (typeof value === 'object' && value !== null) return Object.fromEntries(Object.entries(value).map(([name, one]) => [name, plain(one)]))
  return typeof value === 'function' ? 'a function' : value
}

const readNotes = async (round: string): Promise<Map<string, Note>> => {
  const folder = join(HERE, round), found = new Map<string, Note>()
  if (!existsSync(folder)) return found
  for (const file of (await readdir(folder)).filter(f => f.endsWith('.jsonl')).sort()) for (const row of (await readFile(join(folder, file), 'utf8')).split('\n').filter(Boolean)) { const note = JSON.parse(row) as Note; found.set(note.key, note) }
  return found
}
const FIRST = 'flag.1', LATE = Symbol('late'), TRIES = 3
/** So many bytes of pictures that look otherwise does one program keep. Where all of them do, a few are enough, and the disk of the machine is small. */
const MOST_KEPT = 700_000_000
const fileOf = (round: string, key: string, i: number) => join(HERE, round, `${key}.${i}.bin`)

async function drawAll(round: string, part: number, parts: number, only: ReadonlySet<string> | undefined): Promise<void> {
  const way = round.split('.')[0]!, program = await programOf(way), fonts = openFonts('/tmp/fonts'), own = round.endsWith('.own'), folder = join(HERE, round)
  await mkdir(folder, { recursive: true })
  const first = round === FIRST ? undefined : await readNotes(FIRST), mine = (await sheets()).filter(s => !only || only.has(s.name)).filter((_, i) => i % parts === part)
  let eyes: Browser | undefined, taken: { readonly what: string; readonly data: Buffer }[] = [], browsers = 0, hangs = 0, kept = 0
  const watched = (one: Browser): Browser => ({ ...one, async open() {
    const page = await one.open()
    return { ...page, async call(method: string, params: Record<string, unknown> = {}) {
      if (method !== 'Page.captureScreenshot') return page.call(method, params)
      if (way === 'wait') await twoFrames(page)
      const into = taken, came = await page.call(method, params), { x, y, width, height, scale } = params['clip'] as { x: number; y: number; width: number; height: number; scale: number }, near = (n: number) => Math.round(n * 100) / 100
      into.push({ what: `${String(params['format'])} of ${near(width)}x${near(height)} at ${near(x)},${near(y)}, x${near(scale)}`, data: Buffer.from(String(came['data']), 'base64') })
      return came
    } }
  } })
  for (const { name, job, asked } of mine) for (const { what, work } of asked) {
    const key = `${name}.${what}`, known = first?.get(key)
    let hung = 0, failed: string | undefined, made: unknown, ms = 0
    for (let attempt = 0; attempt < TRIES; attempt++) {
      if (!eyes) { eyes = await startBrowser(program); browsers++ }
      const using = eyes, began = performance.now()
      taken = []; failed = undefined
      const working = (async () => { const seen = watched(using); return work(openHand(seen, fonts), seen, job) })()
      working.catch(() => undefined)
      let clock: NodeJS.Timeout | undefined
      const came = await Promise.race([working, new Promise<typeof LATE>(done => { clock = setTimeout(done, LONGEST, LATE) })]).catch((problem: unknown) => { failed = String(problem).slice(0, 300); return undefined }).finally(() => { clearTimeout(clock) })
      ms = Math.round(performance.now() - began)
      if (came === LATE) { hung++; hangs++; failed = 'it hung each time'; console.log(`HUNG: ${key}, after ${taken.length} pictures`) } else made = came
      if (came === LATE || failed !== undefined || own) { eyes = undefined; await using.close() }
      if (came !== LATE) break
    }
    const shots = taken.map(({ what, data }) => ({ what, hash: hashOf(data) })), said = JSON.stringify(plain(made)) ?? 'nothing', saidHash = hashOf(said)
    for (const [i, { data }] of taken.entries()) {
      if (shots[i]!.hash === known?.shots[i]?.hash || (first && kept > MOST_KEPT)) continue
      kept += data.length
      await writeFile(fileOf(round, key, i), data)
    }
    if (saidHash !== known?.said) await writeFile(join(folder, `${key}.json`), said)
    const note: Note = { key, page: name, ms, shots, said: saidHash, hung, ...(failed === undefined ? {} : { failed }) }
    appendFileSync(join(folder, `${part}.jsonl`), `${JSON.stringify(note)}\n`)
  }
  await eyes?.close()
  console.log(`${round} ${part}/${parts}: ${mine.length} pages in ${browsers} browsers, ${hangs} hung`)
}

// ---------------------------------------------------------------- holding them against each other

interface Apart { readonly points: number; readonly say: string }
/** Where two pictures differ, and by how much. */
function apart(a: Pixels, b: Pixels): Apart {
  if (a.width !== b.width || a.height !== b.height) return { points: Infinity, say: `${a.width}x${a.height} and ${b.width}x${b.height}` }
  let points = 0, clear = 0, most = 0, left = Infinity, top = Infinity, right = 0, bottom = 0
  for (let i = 0; i < a.width * a.height; i++) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (!by) continue
    const x = i % a.width, y = Math.floor(i / a.width)
    points++; if (by > 8) clear++
    most = Math.max(most, by); left = Math.min(left, x); right = Math.max(right, x); top = Math.min(top, y); bottom = Math.max(bottom, y)
  }
  return { points, say: points ? `${points} of ${a.width * a.height} points, ${clear} of them by more than 8, at most by ${most}, at x ${left}-${right}, y ${top}-${bottom}` : 'not a point, only other bytes' }
}
/** Where what was told of two drawings first parts. */
function otherAt(a: unknown, b: unknown, path = ''): string | undefined {
  if (Object.is(a, b)) return undefined
  if (typeof a === 'object' && a !== null && typeof b === 'object' && b !== null) {
    for (const name of new Set([...Object.keys(a), ...Object.keys(b)])) { const at = otherAt((a as Record<string, unknown>)[name], (b as Record<string, unknown>)[name], `${path}/${name}`); if (at) return at }
    return undefined
  }
  return `${path}: ${JSON.stringify(a)?.slice(0, 120)} and ${JSON.stringify(b)?.slice(0, 120)}`
}

async function tell(out: string, onlyFile: string, rounds: readonly string[]): Promise<void> {
  const notes = new Map<string, Map<string, Note>>()
  for (const round of rounds) notes.set(round, await readNotes(round))
  const first = notes.get(FIRST)!, others = rounds.filter(r => r !== FIRST), lines: string[] = [], kept: string[] = []
  let reader: { readonly eyes: Browser; readonly page: Page } | undefined
  const pixelsOf = async (data: Buffer): Promise<Pixels> => {
    if (data.toString('latin1', 1, 4) === 'PNG') return readPng(data)
    if (!reader) { const eyes = await startBrowser(real!); reader = { eyes, page: await eyes.open() } }
    const url = await reader.page.run(async (from: string) => {
      const image = new Image(), canvas = document.createElement('canvas')
      image.src = from; await image.decode()
      canvas.width = image.naturalWidth; canvas.height = image.naturalHeight
      canvas.getContext('2d')!.drawImage(image, 0, 0)
      return canvas.toDataURL('image/png')
    }, `data:image/webp;base64,${data.toString('base64')}`)
    return readPng(Buffer.from(url.slice(url.indexOf(',') + 1), 'base64'))
  }
  const counted = new Map(rounds.map(round => [round, { questions: 0, pictures: 0, other: 0, pages: new Set<string>(), said: 0, hung: 0, failed: 0, ms: [] as number[] }]))
  const byWay = new Map<string, number>(), byChance = new Set<string>(), sayings: string[] = []
  let pictures = 0, points = 0
  const until = performance.now() + 150_000
  for (const [key, one] of first) {
    pictures += one.shots.length
    for (const round of rounds) {
      const note = notes.get(round)!.get(key), count = counted.get(round)!
      if (!note) continue
      count.questions++; count.pictures += note.shots.length; count.hung += note.hung; count.ms.push(note.ms); if (note.failed !== undefined) { count.failed++; lines.push(`${key}, ${round}: FAILED ${note.failed}`) }
      if (note.said !== one.said) {
        count.said++
        if (sayings.length < 400) sayings.push(`${key}, ${round} says otherwise at ${otherAt(JSON.parse(readFileSync(join(HERE, FIRST, `${key}.json`), 'utf8')), JSON.parse(readFileSync(join(HERE, round, `${key}.json`), 'utf8'))) ?? 'no place that was found'}`)
      }
    }
    const most = Math.max(...rounds.map(r => notes.get(r)!.get(key)?.shots.length ?? 0))
    for (let i = 0; i < most; i++) {
      const groups = new Map<string, string[]>()
      for (const round of rounds) { const note = notes.get(round)!.get(key); if (note) { const is = note.shots[i]?.hash ?? 'no picture'; groups.set(is, [...(groups.get(is) ?? []), round]) } }
      if (groups.size < 2) continue
      const like = one.shots[i]?.hash ?? 'no picture', flagged = new Set([...groups].filter(([, rs]) => rs.some(r => r.startsWith('flag.'))).map(([hash]) => hash))
      const way = [...groups].some(([hash, rs]) => !flagged.has(hash) && rs.some(r => !r.startsWith('flag.')))
      if (flagged.size > 1) byChance.add(key)
      if (way) byWay.set(one.page, (byWay.get(one.page) ?? 0) + 1)
      for (const round of others) if (notes.get(round)!.has(key) && (notes.get(round)!.get(key)!.shots[i]?.hash ?? 'no picture') !== like) { const count = counted.get(round)!; count.other++; count.pages.add(one.page) }
      for (const [hash, rs] of groups) if (hash !== like) {
        const what = notes.get(rs[0]!)!.get(key)!.shots[i]?.what, head = `${key} ${i}, ${one.shots[i]?.what ?? 'none'}: ${groups.get(like)!.join(' ')} | ${rs.join(' ')}: `
        if (hash === 'no picture' || like === 'no picture' || what !== one.shots[i]!.what) { lines.push(`${head}${what ?? 'no such picture'}`); continue }
        const there = rs.find(r => existsSync(fileOf(r, key, i)))
        if (there === undefined || performance.now() > until) { lines.push(`${head}other bytes, which were not looked at`); continue }
        const before = await readFile(fileOf(FIRST, key, i)), after = await readFile(fileOf(there, key, i)), by = apart(await pixelsOf(before), await pixelsOf(after)), type = before.toString('latin1', 1, 4) === 'PNG' ? 'png' : 'webp'
        points = Math.max(points, by.points)
        lines.push(`${head}${by.say}`)
        if (way && by.points > 0 && kept.length < 8 && before.length + after.length < 6_000_000) { kept.push(`${key}.${i}`); await writeFile(join(out, `${key}.${i}.${FIRST}.${type}`), before); await writeFile(join(out, `${key}.${i}.${there}.${type}`), after) }
      }
    }
  }
  await reader?.eyes.close()
  const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)] ?? 0, sum = (all: readonly number[]) => Math.round(all.reduce((a, b) => a + b, 0) / 1000)
  await writeFile(join(out, `differs.${rounds.length}.txt`), [...lines, ...sayings].join('\n'))
  await writeFile(onlyFile, [...byWay.keys()].join('\n'))
  for (const line of lines.slice(0, 70)) console.log(line)
  if (lines.length > 70) console.log(`(${lines.length - 70} more lines are in differs.${rounds.length}.txt)`)
  console.log('--- what it says of the pages'); for (const line of sayings.slice(0, 25)) console.log(line); if (sayings.length > 25) console.log(`(${sayings.length - 25} more)`)
  console.log(`--- in short: ${first.size} questions, ${pictures} pictures in ${FIRST}`)
  for (const [round, c] of counted) console.log(`${round}: ${c.questions} questions, ${c.pictures} pictures, ${round === FIRST ? 'which the others are held against' : `${c.other} with other bytes on ${c.pages.size} pages, ${c.said} told otherwise`}; ${c.hung} hung, ${c.failed} failed; median ${middle(c.ms)} ms, in all ${sum(c.ms)} s`)
  console.log(`pages that also differ with the flag alone: ${byChance.size}${byChance.size ? ` (${[...byChance].slice(0, 12).join(', ')})` : ''}`)
  console.log(`pages with a picture that no round with the flag gave: ${byWay.size}${byWay.size ? ` (${[...byWay].slice(0, 30).map(([name, n]) => `${name} ${n}`).join(', ')}); most points in one: ${points}` : ''}`)
}

// ----------------------------------------------------------------

const [verb, ...rest] = process.argv.slice(2)
if (verb === 'bring') await bring()
else if (verb === 'count') for (const { name, job, asked } of await sheets()) console.log(`${name} ${job.frames.map(f => `${f.width}${f.fixed ? `x${f.height}` : ''}${f.dark ? ' dark' : ''}`).join(',')} ${asked.map(a => a.what).join(' ')}${job.foundation ? ', with a foundation' : ''}${job.parts.length ? `, ${job.parts.length} parts` : ''}`)
else if (verb === 'draw') {
  const [round = FIRST, share = '0/1', , only] = rest, [part = 0, parts = 1] = share.split('/').map(Number)
  await drawAll(round, part, parts, only ? new Set((await readFile(only, 'utf8')).split('\n').filter(Boolean)) : undefined)
} else if (verb === 'tell') { const [out = '.', only = join(HERE, 'only.txt'), ...rounds] = rest; await tell(resolve(out), only, rounds) } else throw new Error(`there is no "${verb}"`)
process.exit(0)
