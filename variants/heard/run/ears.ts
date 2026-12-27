// Keeps what a screen reader gets of each page at each width, beside what is
// seen of it there, so that both can be worked on where no browser runs. Tells
// too what it costs to ask for that, and whether a drawing changes by it.
//
//   node run/ears.ts /tmp/out
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import { draw as drawAlone, type Frame, type Seen } from '../src/eyes/look.ts'
import { MARK } from '../src/expand.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { type Job, type Made, openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

type Json = Record<string, unknown>
interface Value { readonly type: string; readonly value?: unknown; readonly sources?: readonly { readonly type: string; readonly value?: Value; readonly attribute?: string; readonly nativeSource?: string; readonly superseded?: boolean }[] }
interface Node {
  readonly nodeId: string; readonly ignored: boolean; readonly role?: Value; readonly name?: Value; readonly description?: Value; readonly value?: Value
  readonly properties?: readonly { readonly name: string; readonly value: Value }[]; readonly ignoredReasons?: readonly { readonly name: string }[]
  readonly parentId?: string; readonly childIds?: readonly string[]; readonly backendDOMNodeId?: number
}
interface Snapshot { readonly strings: readonly string[]; readonly documents: readonly { readonly nodes: { readonly parentIndex: readonly number[]; readonly nodeType: readonly number[]; readonly nodeName: readonly number[]; readonly backendNodeId: readonly number[]; readonly attributes: readonly (readonly number[])[] } }[] }

const out = process.argv[2] ?? '/tmp/out', HERE = import.meta.dirname
const costs = new Map<string, number[]>()
const took = (what: string, ms: number) => { const all = costs.get(what) ?? []; all.push(ms); costs.set(what, all) }
const at = (all: readonly number[], share: number) => all.toSorted((a, b) => a - b)[Math.min(all.length - 1, Math.floor(all.length * share))] ?? 0
const sum = (all: readonly number[]) => all.reduce((a, b) => a + b, 0)

/** One thing that is read out, or was left out, in the order of the tree. */
interface Heard {
  readonly id: string; readonly up: string | undefined; readonly depth: number; readonly role: string; readonly name: string; readonly from: string | undefined
  readonly is: Json; readonly out: readonly string[] | undefined; readonly value: unknown; readonly about: string | undefined
  /** The mark of the nearest marked element, whether it is that itself, and the tag and what is written on it. */
  readonly mark: string | undefined; readonly own: boolean; readonly tag: string | undefined; readonly has: Readonly<Record<string, string>> | undefined; readonly inPage: boolean
}
const WRITTEN = /^(role|aria-.*|alt|title|tabindex|href|type|placeholder|lang|for|id|hidden|inert|disabled|open|scope|headers|autofocus|contenteditable|onclick)$/

function heardIn(nodes: readonly Node[], { strings, documents }: Snapshot): Heard[] {
  const page = documents[0]!.nodes, byNumber = new Map(page.backendNodeId.map((n, i) => [n, i])), byId = new Map(nodes.map(n => [n.nodeId, n])), all: Heard[] = []
  const attributes = (i: number) => { const of = page.attributes[i] ?? [], is: Record<string, string> = {}; for (let k = 0; k + 1 < of.length; k += 2) is[strings[of[k]!]!] = strings[of[k + 1]!] ?? ''; return is }
  const visit = (id: string, up: string | undefined, depth: number): void => {
    const n = byId.get(id)
    if (!n) return
    const role = String(n.role?.value ?? '')
    if (role === 'InlineTextBox') return
    const index = n.backendDOMNodeId === undefined ? undefined : byNumber.get(n.backendDOMNodeId)
    let mark: string | undefined, own = false
    for (let i = index; i !== undefined && i >= 0; i = page.parentIndex[i]) { const m = attributes(i)[MARK]; if (m !== undefined) { mark = m; own = i === index; break } }
    const written = index === undefined || page.nodeType[index] !== 1 ? {} : Object.fromEntries(Object.entries(attributes(index)).filter(([name]) => WRITTEN.test(name)))
    all.push({
      id, up, depth, role, name: String(n.name?.value ?? ''), from: n.name?.sources?.find(s => s.value?.value !== undefined && !s.superseded && s.value.value !== '')?.nativeSource ?? n.name?.sources?.find(s => s.value?.value !== undefined && !s.superseded && s.value.value !== '')?.attribute ?? n.name?.sources?.find(s => s.value?.value !== undefined && !s.superseded)?.type,
      is: Object.fromEntries((n.properties ?? []).filter(p => p.value.value !== undefined).map(p => [p.name, p.value.value])), out: n.ignored ? (n.ignoredReasons ?? []).map(r => r.name) : undefined,
      value: n.value?.value, about: n.description?.value === undefined || n.description.value === '' ? undefined : String(n.description.value),
      mark, own, tag: index === undefined ? undefined : strings[page.nodeName[index]!]?.toLowerCase(), has: Object.keys(written).length ? written : undefined, inPage: index !== undefined,
    })
    for (const k of n.childIds ?? []) visit(k, id, depth + 1)
  }
  const root = nodes.find(n => n.parentId === undefined)
  if (root) visit(root.nodeId, undefined, 0)
  return all
}

let kept: { readonly width: number; readonly heard: Heard[]; readonly raw: number }[] = [], listening = true
async function listen(page: Page): Promise<void> {
  const timed = async (what: string, method: string, params: Json = {}) => { const from = performance.now(), got = await page.call(method, params).catch((problem: unknown) => ({ failed: String(problem) })); took(what, performance.now() - from); return got }
  const tree = await timed('the tree, the first time', 'Accessibility.getFullAXTree') as unknown as { readonly nodes: readonly Node[] }
  await timed('the tree, once more', 'Accessibility.getFullAXTree')
  const snapshot = await timed('the elements with their numbers', 'DOMSnapshot.captureSnapshot', { computedStyles: [] }) as unknown as Snapshot
  await timed('letting go of the tree', 'Accessibility.disable')
  for (const one of [tree, snapshot]) if ('failed' in one) throw new Error(String(one.failed))
  const from = performance.now(), heard = heardIn(tree.nodes, snapshot)
  took('putting the two together', performance.now() - from)
  const width = await page.run(() => innerWidth)
  kept.push({ width, heard, raw: JSON.stringify(tree).length })
}

const program = await findBrowser(undefined), real = await startBrowser(program!)
let walks: { readonly width: number; readonly stops: readonly string[]; readonly ms: number }[] = []
/** Where the keyboard goes, by going there: the marks of what has the focus after each press of Tab, until it is through. */
async function walk(page: Page): Promise<void> {
  await page.call('Emulation.setFocusEmulationEnabled', { enabled: true })
  const stops: string[] = [], from = performance.now(), MOST = 80, key = { key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9, nativeVirtualKeyCode: 9 }
  for (let i = 0; i < MOST; i++) {
    await page.call('Input.dispatchKeyEvent', { type: 'rawKeyDown', ...key }); await page.call('Input.dispatchKeyEvent', { type: 'keyUp', ...key })
    const now = await page.run((MARK: string) => { const e = document.activeElement; return !e || e === document.body || e === document.documentElement ? null : `${e.closest(`[${MARK}]`)?.getAttribute(MARK) ?? '?'} ${e.localName}` }, MARK)
    if (now === null || (stops.length > 0 && now === stops[0])) break
    stops.push(now)
  }
  const ms = performance.now() - from
  if (stops.length) took('a stop of the keyboard, by going there', ms / stops.length)
  walks.push({ width: await page.run(() => innerWidth), stops, ms })
}

/** The same browser, which is asked for the tree each time that a page has been laid out and read, and walks through the page before it is closed. */
const browser: Browser = { ...real, open: async () => {
  const page = await real.open()
  let read = false
  const run = async (work: (...input: never) => unknown, ...input: readonly unknown[]) => {
    const is = await (page.run as (...all: unknown[]) => Promise<unknown>)(work, ...input)
    if (listening && work.name === 'readWorn') { read = true; await listen(page) }
    return is
  }
  const close = async () => { if (read) await walk(page).catch((problem: unknown) => { console.log(`the keyboard could not be tried: ${String(problem)}`) }); await page.close() }
  return { ...page, run: run as Page['run'], close }
} }

function founded(text: string | undefined): Job['foundation'] {
  if (text === undefined) return undefined
  const read = readFoundation(text)
  if (!read.ok) throw new Error(read.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  return { read: read.value, values: settled.value }
}
interface One { readonly name: string; readonly job: Omit<Job, 'frames'>; readonly frames: readonly Frame[] }
const text = (path: string) => readFile(path, 'utf8'), frames = (all: string) => all.split(',').map(f => readFrame(f)!)
async function pages(): Promise<One[]> {
  const plain = async (name: string, path: string): Promise<One> => ({ name, job: { html: await text(path), lang: 'ko', foundation: undefined, parts: [], assets: new Map() }, frames: frames('390,1440') })
  const all: One[] = []
  const planted = new URL('../scripts/planted/', import.meta.url).pathname
  for (const f of (await readdir(planted)).filter(f => f.endsWith('.html')).toSorted()) all.push(await plain(`planted-${basename(f, '.html')}`, join(planted, f)))
  for (const f of (await readdir(join(HERE, 'pages'))).filter(f => f.endsWith('.html')).toSorted()) all.push(await plain(`m-${basename(f, '.html')}`, join(HERE, 'pages', f)))
  for (const f of (await readdir(join(HERE, 'designs'))).toSorted()) {
    const folder = join(HERE, 'designs', f), parts = join(folder, 'parts'), pictures = join(folder, 'pictures')
    const assets = existsSync(pictures) ? await Promise.all((await readdir(pictures)).map(async name => [name, { name, type: name.endsWith('.webp') ? 'image/webp' : name.endsWith('.png') ? 'image/png' : 'image/jpeg', data: await readFile(join(pictures, name)) }] as const)) : []
    all.push({
      name: f, frames: frames((await text(join(folder, 'frames.txt'))).trim()),
      job: { html: await text(join(folder, 'page.html')), lang: 'ko', foundation: founded(await text(join(folder, 'foundation.txt'))), assets: new Map(assets), parts: existsSync(parts) ? await Promise.all((await readdir(parts)).map(async p => ({ name: basename(p, '.html'), html: await text(join(parts, p)) }))) : [] },
    })
  }
  // Long ones, for what it costs.
  for (const rows of [500, 2000]) {
    const list = Array.from({ length: rows }, (_, i) => `<li><h2>줄 ${i}</h2><p>통밀과 물, 소금으로 <a href="#r${i}">만든 빵</a></p></li>`).join('')
    all.push({ name: `rows-${rows}`, frames: frames('390'), job: { html: `<main><h1>긴 쪽</h1><ul>${list}</ul></main>`, lang: 'ko', foundation: undefined, parts: [], assets: new Map() } })
  }
  return all
}

/** What is seen, without what only a picture can be held against. */
const seenOf = ({ frame, whole, facts, lines, nodes, measured, unread }: Seen) => ({
  frame, whole, nodes, measured, unread,
  lines: lines.map(({ points: _p, mixed: _m, blanks: _b, ...l }) => l),
  facts: { width: facts.width, height: facts.height, end: facts.end, page: facts.page, boxes: facts.boxes, runs: facts.runs, controls: facts.controls, figures: facts.figures, pictures: facts.pictures, blocks: facts.blocks, typed: facts.typed.map(({ points: _p, mixed: _m, blanks: _b, ...t }) => t), meant: facts.meant },
})

await mkdir(join(out, 'heard'), { recursive: true })
const said: string[] = [], say = (line: string) => { console.log(line); said.push(line) }
say(`${process.platform} ${process.arch}, ${real.product}`)
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts), whole: { name: string; without: number; with: number; frames: number }[] = []
try {
  // -- How a browser takes one thing after the other. --
  const cases = await text(join(HERE, 'cases.html')), alone = await drawAlone(browser, `<!doctype html><html lang="ko"><head><meta charset="utf-8"></head><body>${cases.replace(/<(?!\/|script|br)([a-z][\w-]*)/g, (() => { let n = 0; return (_: string, tag: string) => `<${tag} ${MARK}="e${++n}"` })())}</body></html>`)
  kept = []; walks = []
  await alone.see({ width: 1440, height: 900, fixed: false, dark: false })
  await alone.close()
  const line = ({ depth, role, name, from, is, out: left, value, about, mark, own, tag, has, inPage }: Heard) =>
    `${'  '.repeat(depth)}${left ? `(${role}: ${left.join(', ')})` : role} ${JSON.stringify(name)}${from ? ` by ${from}` : ''} ${JSON.stringify(is)}${value === undefined ? '' : ` value ${JSON.stringify(value)}`}${about ? ` about ${JSON.stringify(about)}` : ''} <${tag ?? '-'}${own ? ` ${mark}` : mark ? ` in ${mark}` : ''}>${has ? ` ${JSON.stringify(has)}` : ''}${inPage ? '' : ' NOT OF THE PAGE'}`
  await writeFile(join(out, 'cases.txt'), `${kept.flatMap(k => k.heard.map(line)).join('\n')}\n\nthe keyboard stops at ${walks.flatMap(w => w.stops).join(', ')}\n`)
  say(`the cases: ${kept[0]?.heard.length} nodes; a button that a script would make is ${kept[0]?.heard.some(h => h.name.includes('made by a script')) ? 'THERE' : 'not there'}`)
  // -- The pages. --
  for (const { name, job, frames } of await pages()) {
    try {
      await fetcher.bring(wantedBy([job.html, ...job.parts.map(p => p.html)], job.foundation?.values ?? new Map()))
      const make = async (listens: boolean): Promise<{ made: Made; ms: number }> => { listening = listens; const from = performance.now(), made = await hand.make({ ...job, frames }); return { made, ms: performance.now() - from } }
      // The first one brings the letters, and is not counted.
      await make(false)
      const plain = await make(false)
      kept = []; walks = []
      const asked = await make(true)
      whole.push({ name, without: plain.ms, with: asked.ms, frames: kept.length })
      for (const { seen, glance } of asked.made.shown) await writeFile(join(out, 'heard', `${name}.${nameOf(seen.frame).replace(' ', '-')}.webp`), glance)
      const same = asked.made.shown.every((s, i) => s.picture.equals(plain.made.shown[i]!.picture)), alike = JSON.stringify(asked.made.bounds) === JSON.stringify(plain.made.bounds)
      await writeFile(join(out, 'heard', `${name}.json.gz`), gzipSync(JSON.stringify({ name, lang: job.lang, heard: kept, walks, shown: asked.made.shown.map(({ seen }) => seenOf(seen)) })))
      say(`${name}: ${kept.map(k => `${k.width} ${k.heard.length} nodes ${Math.round(k.raw / 1000)} KB`).join(', ')}; ${Math.round(plain.ms)} ms without, ${Math.round(asked.ms)} with${same ? '' : '; THE PICTURE CHANGED'}${alike ? '' : '; WHAT IS MEASURED CHANGED'}`)
    } catch (problem) { say(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally {
  await real.close()
  say(`\nms${' '.repeat(34)}   middle  9 of 10     most  times`)
  for (const [what, all] of costs) say(`${what.padEnd(36)} ${at(all, 0.5).toFixed(1).padStart(8)} ${at(all, 0.9).toFixed(1).padStart(8)} ${Math.max(...all).toFixed(1).padStart(8)} ${String(all.length).padStart(6)}`)
  if (whole.length) say(`a draft takes ${(sum(whole.map(w => w.without)) / whole.length).toFixed(0)} ms without and ${(sum(whole.map(w => w.with)) / whole.length).toFixed(0)} with, each tree asked for twice; ${sum(whole.map(w => w.frames))} trees for ${whole.length} drafts`)
  await writeFile(join(out, 'cost.txt'), `${said.join('\n')}\n`)
}
