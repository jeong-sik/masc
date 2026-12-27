// Holds what `differ` says against what really differs. Invented pages are
// changed by edits that nobody chose, two at a time and each of them alone. What
// only the first edit moves has to lead back to that one and not to the other.
//
//   node run/measure.ts /tmp/out [pairs for each page] [seed]
//
// missing  what differs and is not told        made      what is told and does not differ
// blamed   told as asked for by nobody, although nothing but the edits happened
// lines    two said to have been in one line that were not, or that still are
// untold   an edit that the answer does not name
// missed, false   what hangs on none of the two edits that made it, or on the other one too
//
// It ends with 1 when any of the first five is not 0. The last two are only told.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { differ, inFrame } from '../src/difference/differ.ts'
import type { Finding } from '../src/difference/finding.ts'
import { paired } from '../src/difference/laid.ts'
import { told } from '../src/difference/told.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { elements } from '../src/nodes.ts'
import { orderOf } from '../src/order.ts'
import { remember, type Remembered } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { type Applied, dice, type Marks, pairs, type State } from './edits.ts'

const [out = '/tmp/out', many = '16', seed = '1'] = process.argv.slice(2), PAGES = join(import.meta.dirname, 'pages'), NOTES = 200
const LOST = /^(\S+) (\S+) (left|right|centre|top|bottom|middle|baseline)$/, SEEN = 0.5, near = (a: number, b: number) => Math.abs(a - b) < 0.75

function founded(text: string | undefined) {
  if (text === undefined) return undefined
  const read = readFoundation(text)
  if (!read.ok) throw new Error(read.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  return { read: read.value, values: settled.value }
}

// -- What really differs, read from the facts themselves and not by the code that is on trial. --
interface Real { readonly mark: string; readonly was: string | undefined; readonly gone: boolean; readonly dx: number; readonly dy: number; readonly dw: number; readonly dh: number; readonly words: boolean; readonly rows: boolean; readonly look: number }
function real(before: Remembered, after: Remembered, marks: Marks): Real[] {
  const to = new Map(marks), now = new Map(after.nodes.map(n => [n.mark, n])), still = new Set<string>(), found: Real[] = []
  const none = { gone: false, dx: 0, dy: 0, dw: 0, dh: 0, words: false, rows: false, look: 0 }, r = (n: number) => Math.round(n * 10) / 10
  const wear = ({ worn: { looks, dresses } }: Remembered, mark: string) => { const look = looks[mark]; return { look, dress: look && dresses[look.dress] } }
  for (const n of before.nodes) {
    const mark = to.get(n.mark), m = now.get(mark ?? '')
    if (!mark || !m) { found.push({ ...none, mark: mark ?? `was ${n.mark}`, was: n.mark, gone: true }); continue }
    still.add(mark)
    const a = wear(before, n.mark), b = wear(after, mark)
    let look = Number(a.look?.paints !== b.look?.paints)
    for (const side of ['style', 'before', 'after'] as const) {
      const p = a.dress?.[side] ?? {}, q = b.dress?.[side] ?? {}
      for (const key of new Set([...Object.keys(p), ...Object.keys(q)])) if (p[key] !== q[key]) look++
    }
    const one = { ...none, mark, was: n.mark, dx: r(m.x - n.x), dy: r(m.y - n.y), dw: r(m.w - n.w), dh: r(m.h - n.h), words: n.words !== m.words, rows: n.words !== '' && n.words === m.words && n.rows !== m.rows, look }
    if ([one.dx, one.dy, one.dw, one.dh].some(d => Math.abs(d) >= SEEN) || one.words || one.rows || look) found.push(one)
  }
  for (const n of after.nodes) if (!still.has(n.mark)) found.push({ ...none, mark: n.mark, was: undefined })
  return found
}

const far = ({ what }: Finding, side: 'right' | 'down' | 'wide' | 'high'): number => {
  if ('text' in what) return 0
  if ('right' in what) return side === 'right' || side === 'down' ? what[side] : 0
  const step = side === 'wide' || side === 'high' ? what[side] : undefined
  return step ? step[1] - step[0] : 0
}
const framed = (before: Remembered, after: Remembered, marks: Marks) => {
  const names = new Set(Object.keys({ ...before.names, ...after.names }).filter(n => before.names[n]?.is !== after.names[n]?.is || before.names[n]?.text !== after.names[n]?.text))
  return inFrame(before, after, paired([before], [after], marks), names)
}

/** Where an element has an edge of this side: that of its box, and that of its words. */
function edges({ nodes, lined, worn }: Remembered, mark: string, side: string): readonly (number | undefined)[] {
  const n = nodes.find(o => o.mark === mark), l = lined[mark]
  if (!n) return []
  switch (side) {
    case 'left': return [n.x, l?.x]
    case 'right': return [n.x + n.w, l?.right]
    case 'centre': return [n.x + n.w / 2, l && (l.x + l.right) / 2]
    case 'top': return [n.y]
    case 'bottom': return [n.y + n.h]
    case 'middle': return [n.y + n.h / 2]
    default: return [worn.looks[mark]?.line?.[2]]
  }
}
/** Whether two had an edge in one line and have not any more, or one ends beyond the other now. */
function parted(before: Remembered, after: Remembered, marks: Marks, key: string, say: string): boolean {
  const [, a = '', b = '', side = ''] = LOST.exec(key) ?? [], back = new Map(marks.map(([was, is]) => [is, was])), [wa = '', wb = ''] = [back.get(a), back.get(b)]
  const [a0, b0, a1, b1] = [edges(before, wa, side), edges(before, wb, side), edges(after, a, side), edges(after, b, side)]
  return a0.some((p, i) => b0.some((q, j) => {
    const r = a1[i], s = b1[j]
    if (p === undefined || q === undefined || r === undefined || s === undefined) return false
    return say.includes('now ends beyond') ? Math.sign(p - q) !== Math.sign(r - s) || Math.abs(p - q) <= SEEN : Math.abs(p - q) <= 2 * SEEN && Math.abs(r - s) >= 2 * SEEN
  }))
}

/** The element that tells how a text is broken: of what runs along in one, that is the element around it. */
function broken({ nodes, worn: { looks, dresses } }: Remembered, mark: string): string {
  const { within } = nodes.find(n => n.mark === mark) ?? {}, dress = dresses[looks[mark]?.dress ?? -1]
  return within && dress?.style['display'] === 'inline' ? broken({ nodes, worn: { looks, dresses } } as Remembered, within) : mark
}

/** What an answer leaves out, makes up, or tells without a cause although all of it comes of the edits. */
function wrong(before: Remembered, after: Remembered, { marks, edited }: Applied, holder: ReadonlyMap<string, string | undefined>) {
  const { findings, laid } = framed(before, after, marks), truth = real(before, after, marks), by = Map.groupBy(findings.filter(f => f.thing), f => f.thing!.mark)
  const missing: string[] = [], made: string[] = [], known = new Map(truth.map(t => [t.mark, t]))
  for (const t of truth) {
    const has = (kinds: readonly string[], test: (f: Finding) => boolean = () => true) => (by.get(t.mark) ?? []).some(f => kinds.includes(f.kind) && test(f))
    if (t.gone || t.was === undefined) { if (!has(['wrote', 'shown'])) missing.push(`${t.mark} ${t.gone ? 'gone' : 'new'}`); continue }
    if (Math.abs(t.dx) >= SEEN && !has(['place'], f => near(far(f, 'right'), t.dx))) missing.push(`${t.mark} dx ${t.dx}`)
    if (Math.abs(t.dy) >= SEEN && !has(['place'], f => near(far(f, 'down'), t.dy))) missing.push(`${t.mark} dy ${t.dy}`)
    if (Math.abs(t.dw) >= SEEN && !has(['size'], f => near(far(f, 'wide'), t.dw))) missing.push(`${t.mark} dw ${t.dw}`)
    if (Math.abs(t.dh) >= SEEN && !has(['size'], f => near(far(f, 'high'), t.dh))) missing.push(`${t.mark} dh ${t.dh}`)
    if (t.words && !has(['wrote', 'words'])) missing.push(`${t.mark} words`)
    if (t.rows && !(by.get(broken(after, t.mark)) ?? []).some(f => f.kind === 'lines')) missing.push(`${t.mark} lines`)
    if (t.look && !has(['letters', 'colour', 'look']) && !has(['place'], f => f.key.endsWith(' dress'))) missing.push(`${t.mark} ${t.look} of its look`)
  }
  for (const f of findings) {
    const { thing, kind, key, untold } = f
    if (untold || !thing || laid.page.includes(thing) || !['place', 'size'].includes(kind) || / (aside|reach|dress)$/.test(key)) continue
    const t = known.get(thing.mark), ok = t && (kind === 'place' ? near(far(f, 'right'), t.dx) || near(far(f, 'down'), t.dy) : near(far(f, 'wide'), t.dw) || near(far(f, 'high'), t.dh))
    if (!ok) made.push(`${key} ${JSON.stringify(f.what)}`)
  }
  const started = performance.now(), { changes } = differ([before], [after], marks)
  times.push(performance.now() - started)
  const sorted = told(edited, changes), loose = sorted.unasked.filter(c => !LOST.test(c.key)), said = new Set(sorted.asked.map(c => c.key))
  const back = new Map(marks.map(([was, is]) => [is, was])), tells = [...sorted.asked, ...sorted.followed], names = (say: string, mark: string) => new RegExp(`\\b${mark}\\b`).test(say)
  const isGone = (mark: string) => tells.some(c => c.key.startsWith('was ') && / (?:is|are) gone/.test(c.say) && names(c.say, mark))
  /** By its own key; as one of several that are gone, or within one that is; as one of two that changed places; or by what is gone from it. */
  const named = (key: string): boolean => {
    if (said.has(key)) return true
    const was = key.startsWith('was ') ? key.slice(4) : undefined, around = was && holder.get(was)
    if (was) return isGone(was) || (!!around && named(`was ${around}`))
    return tells.some(c => / changed places| (?:was|were) moved /.test(c.say) && names(c.say, key)) || [...holder].some(([mark, by]) => by !== undefined && by === back.get(key) && isGone(mark))
  }
  return {
    truth: truth.length, missing, made, sorted, changes,
    blamed: loose.filter(c => !c.key.endsWith(' pixels')).map(c => `${c.say.slice(0, 200)} [${c.key} <- ${c.because.join(', ')}]`),
    pixels: loose.filter(c => c.key.endsWith(' pixels')).map(c => c.say.slice(0, 200)),
    lines: changes.filter(c => LOST.test(c.key) && !parted(before, after, marks, c.key, c.say)).map(c => `${c.say.slice(0, 200)} [${c.key}]`),
    untold: edited.filter(key => !named(key)),
  }
}

/** The keys of an edit that was made alone, in the text where both are made. */
function carried(one: Applied, both: Applied): string[] {
  const back = new Map(one.marks.map(([was, is]) => [is, was])), to = new Map(both.marks), old = new Set(both.marks.map(([, is]) => is)), nth = (mark: string) => Number(/^e(\d+)$/.exec(mark)?.[1] ?? NaN)
  const fresh = both.edited.filter(e => /^e\d+$/.test(e) && !old.has(e)).map(nth)
  return one.edited.map(e => {
    const was = back.get(e)
    if (was || !/^e\d+$/.test(e)) return was ? to.get(was) ?? e : e
    // A new one stands before the same element as when it was put there alone.
    const next = one.marks.filter(([, is]) => nth(is) > nth(e)).sort((p, q) => nth(p[1]) - nth(q[1])).map(([was]) => to.get(was)).find(Boolean), before = fresh.filter(n => !next || n < nth(next))
    return before.length ? `e${Math.max(...before)}` : e
  })
}

const sums = { answers: 0, differing: 0, missing: 0, made: 0, blamed: 0, lost: 0, lines: 0, pixels: 0, untold: 0, right: 0, missed: 0, false: 0, 'only together': 0 }
const notes: string[] = [], answers: string[] = [], sizes: { raw: number; zipped: number }[] = [], times: number[] = [], failed: string[] = []

/** What each change hangs on when both edits are made, held against what either does alone. */
function held(before: Remembered, facts: readonly [Remembered, Remembered, Remembered], alone: readonly [Applied, Applied], both: Applied): string[] {
  const { findings, trace } = framed(before, facts[2], both.marks), wrongs: string[] = [], by = (after: Remembered, marks: Marks) => new Map(real(before, after, marks).flatMap(t => (t.was === undefined ? [] : [[t.was, t] as const])))
  const [ra, rb, rab] = [by(facts[0], alone[0].marks), by(facts[1], alone[1].marks), by(facts[2], both.marks)], was = new Map([...rab.values()].map(t => [t.mark, t.was!])), [ea, eb] = [carried(alone[0], both), carried(alone[1], both)]
  for (const f of findings) {
    if (f.untold || !f.thing || !['place', 'size', 'letters', 'colour', 'look'].includes(f.kind) || / (aside|reach)$/.test(f.key)) continue
    const mark = was.get(f.thing.mark), measured = f.kind === 'place' || f.kind === 'size'
    if (mark === undefined) continue
    const amount = (t: Real | undefined) => (!t ? 0 : f.kind === 'place' ? (far(f, 'right') ? t.dx : t.dy) : f.kind === 'size' ? (far(f, 'wide') ? t.dw : t.dh) : t.look), [da, db] = [amount(ra.get(mark)), amount(rb.get(mark))]
    // Of two that both changed how it looks, nobody can count which did what.
    if (!measured && da && db) continue
    if (Math.abs(da) < SEEN && Math.abs(db) < SEEN) { sums['only together']++; continue }
    const roots = new Set([...trace(f.key).roots].flatMap(root => [root, ...trace(root).because])), leads = (keys: readonly string[]) => keys.some(key => roots.has(key))
    const missed = (Math.abs(da) >= SEEN && !leads(ea)) || (Math.abs(db) >= SEEN && !leads(eb)), more = (Math.abs(da) < SEEN && leads(ea)) || (Math.abs(db) < SEEN && leads(eb))
    if (!missed && !more) { sums.right++; continue }
    if (missed) sums.missed++; else sums.false++
    wrongs.push(`${missed ? 'MISSED' : 'FALSE'} ${f.key}: a (${ea.join(' ')}) ${da}, b (${eb.join(' ')}) ${db}, and it hangs on ${[...roots].join(' ') || 'nothing'}`)
  }
  return wrongs
}

const half = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)] ?? 0
mkdirSync(out, { recursive: true })
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/fonts-of-the-measurement'))
try {
  const drawn = async ({ html, text }: State, frame: string): Promise<Remembered> => {
    const foundation = founded(text), made = await hand.make({ html, lang: 'en', foundation, parts: [], assets: new Map(), frames: [readFrame(frame)!] })
    const kept = JSON.stringify(remember(made.shown[0]!, foundation?.values ?? new Map(), made.parts.built))
    sizes.push({ raw: Buffer.byteLength(kept), zipped: gzipSync(kept).length })
    return JSON.parse(kept) as Remembered
  }
  for (const [n, file] of readdirSync(PAGES).filter(f => f.endsWith('.html')).sort().entries()) {
    const page = file.replace('.html', ''), decided = join(PAGES, `${page}.txt`), from: State = { html: readFileSync(join(PAGES, file), 'utf8'), text: existsSync(decided) ? readFileSync(decided, 'utf8') : undefined }
    const roll = dice(Number(seed) * 1000 + n), befores = new Map<string, Remembered>(), was = { ...sums }, holder = new Map(elements(from.html).map(e => [e.mark, e.holder]))
    for (const [i, { a, b, alone, both }] of pairs(from, Number(many), roll).entries()) {
      const frame = roll() < 0.4 ? '390' : '1280', name = `${page} ${i + 1} at ${frame} (${a.say} | ${b.say})`
      try {
        const before = befores.get(frame) ?? await drawn(from, frame)
        befores.set(frame, before)
        const facts = [await drawn(alone[0].state, frame), await drawn(alone[1].state, frame), await drawn(both.state, frame)] as const, said: string[] = []
        for (const [which, after, applied] of [['a', facts[0], alone[0]], ['b', facts[1], alone[1]], ['both', facts[2], both]] as const) {
          const found = wrong(before, after, applied, holder)
          sums.answers++; sums.differing += found.truth; sums.lost += found.changes.filter(c => LOST.test(c.key)).length
          for (const kind of ['missing', 'made', 'blamed', 'lines', 'pixels', 'untold'] as const) { sums[kind] += found[kind].length; said.push(...found[kind].slice(0, 8).map(one => `  ${which} ${kind.toUpperCase()} ${one}`)) }
          const lines = (title: string, all: readonly { readonly say: string }[]) => (all.length ? [` ${title}`, ...all.map(c => `   ${c.say}`)] : [])
          answers.push(`== ${name}, ${which}`, ...lines('asked', found.sorted.asked), ...lines('so', found.sorted.followed), ...lines('not asked for', found.sorted.unasked), '')
        }
        said.push(...held(before, facts, alone, both).slice(0, 12).map(w => `  ${w}`))
        if (said.length) notes.push(name, ...said)
      } catch (problem) { failed.push(`${name}: ${problem instanceof Error ? problem.stack ?? problem.message : String(problem)}`) }
    }
    console.log(page, JSON.stringify(Object.fromEntries(Object.entries(sums).map(([key, value]) => [key, value - was[key as keyof typeof sums]]))))
  }
} finally { await browser.close() }
console.log('all   ', JSON.stringify(sums))
console.log(`facts of one drawing: ${half(sizes.map(s => s.raw))} bytes, zipped ${half(sizes.map(s => s.zipped))}, at most ${Math.max(...sizes.map(s => s.raw))} (${sizes.length} drawings); an answer took ${half(times).toFixed(1)}ms, at most ${Math.max(...times).toFixed(1)}ms`)
if (failed.length) console.log(`FAILED ${failed.length}\n${failed.slice(0, 5).join('\n')}`)
console.log(notes.slice(0, NOTES).join('\n'))
if (notes.length > NOTES) console.log(`${notes.length - NOTES} more lines in notes.txt`)
if (failed.length || !sums.answers || (['missing', 'made', 'blamed', 'lines', 'untold'] as const).some(kind => sums[kind])) process.exitCode = 1
writeFileSync(join(out, 'answers.txt'), answers.join('\n'))
writeFileSync(join(out, 'notes.txt'), notes.join('\n'))
