// The sheet again, with the names of its foundation where its values stood.
// Every other letter stays as it was, and so does the picture.
import { type Colour, toHex } from '../colour.ts'
import { cssName } from '../css.ts'
import type { Definition } from '../foundation.ts'
import { type Declaration, deep, parted, type Span, type Term } from '../syntax.ts'
import { beside, REST, unsaid } from './beside.ts'
import type { Decision } from './decisions.ts'
import { paints, refersTo } from './decides.ts'
import type { Sheets } from './drawn.ts'
import { solids } from './lines.ts'
import { type Edit, inPage, isApart, type Place, type Region, spliced } from './places.ts'
import type { Reading } from './readings.ts'
import { isOld, share, solid, valueOf } from './value.ts'

export interface Renaming {
  /** Those that the foundation holds. */
  readonly decisions: readonly Decision[]
  /** By its name, how each is written there. */
  readonly lines: ReadonlyMap<string, Definition>
  /** Declarations of custom properties that the foundation keeps now. */
  readonly gone: ReadonlySet<Declaration>
  /** Values that stay as they are written, because with a name in their place the page came out otherwise. */
  readonly spared: ReadonlySet<Place>
  /** The page on the wide screen. */
  readonly wide: Reading
}
export interface Rewritten {
  readonly sheet: string
  /** Colours of gradients in drawings, which stay. */
  readonly stops: number
  /** Comments that went with what they stood beside. */
  readonly notes: readonly string[]
}

/** The colours of a gradient in a drawing run in the space of old colours, and nothing there can say so. A name would let them run in another one. */
const STOP = 'stop-color'

export function rewrite({ source, regions, said }: Sheets, { decisions, lines, gone, spared, wide }: Renaming): Rewritten {
  const own = new Map<string, string>(), written = new Map<Place, string>()
  for (const { name, choices } of decisions) for (const c of choices) if (c.own === undefined) for (const p of c.places) written.set(p, name); else own.set(c.own, name)
  const edits = new Map<Region, Edit[]>(regions.map(r => [r, []])), notes: string[] = []
  const put = (region: Region, from: number, to: number, text: string) => { const list = edits.get(region); if (list && !list.some(e => e.from < to && from < e.to)) list.push({ from, to, text }) }
  let stops = 0

  for (const region of regions) for (const d of region.declarations) {
    const name = own.get(d.property)
    if (gone.has(d)) {
      const { from, to } = wholeLine(region.text, d), note = unsaid(beside(region.text, d), lines.get(name ?? ''))
      if (note) notes.push(`${name ?? d.property} ${note}`)
      put(region, from, to, '')
      continue
    }
    if (name !== undefined && !isApart(d)) put(region, d.from, d.from + d.property.length, cssName(name))
    if (d.property === STOP) stops++
    for (const term of deep(d.terms)) {
      const property = refersTo(term), called = property === undefined ? undefined : own.get(property), [first] = term.kind === 'call' ? term.inside : []
      if (property === undefined || called === undefined || !first) continue
      if (d.property === STOP) put(region, term.from, term.to, wide.rooted[property] ?? '')
      else put(region, first.from, first.to, cssName(called))
    }
  }

  // The same colour with less strength follows the named one, where that is the same in the dark.
  const steady = solids(decisions.filter(d => !d.dark))
  const sheer = (p: Place): Colour | undefined => {
    const value = p.names.length || p.sort !== 'colour' ? undefined : valueOf('colour', p.text, wide.comes)
    return value?.kind === 'colour' && value.colour.a > 0 && value.colour.a < 1 ? value.colour : undefined
  }
  for (const p of said.flatMap(s => s.places)) {
    if (spared.has(p) || p.declaration.property === STOP) continue
    const name = written.get(p), colour = name === undefined ? sheer(p) : undefined, base = colour && steady.get(toHex(solid(colour)))
    if (name !== undefined) put(p.region, p.from, p.to, `var(${cssName(name)})`)
    else if (colour && base) put(p.region, p.from, p.to, `rgb(from var(${cssName(base)}) r g b / ${share(colour.a)})`)
  }

  for (const [region, list] of edits) {
    const changed = [...list]
    for (const d of region.declarations) if (!gone.has(d)) for (const term of deep(d.terms)) {
      if (term.kind !== 'call' || !term.name.endsWith('gradient') || !changed.some(e => e.from >= term.from && e.to <= term.to)) continue
      const all = [...paints(term.inside)].map(t => { const property = refersTo(t); return property === undefined ? region.text.slice(t.from, t.to) : wide.rooted[property] ?? '' })
      const edit = all.every(isOld) ? inSrgb(term.inside) : undefined
      if (edit) list.push(edit)
    }
  }
  const tidied = (region: Region): Region => (region.kind === 'sheet' ? { ...region, written: text => region.written(tidy(text, notes)) } : region)
  return { sheet: spliced(source, [...edits].flatMap(([region, list]) => (list.length ? [inPage(tidied(region), list)] : []))), stops, notes }
}

const PRELUDE = /^(?:to|at|from|circle|ellipse|closest-side|closest-corner|farthest-side|farthest-corner)$/i
/** Where a gradient says in which space it runs. Old colours run in sRGB, and named ones would run in another space. */
function inSrgb(inside: readonly Term[]): Edit | undefined {
  const [first = []] = parted(inside, ','), [start] = first, last = first.at(-1)
  if (!start || !last || first.some(t => t.kind === 'word' && t.text.toLowerCase() === 'in')) return undefined
  const isPrelude = (start.kind === 'number' && first.every(t => t.kind !== 'hash')) || (start.kind === 'word' && PRELUDE.test(start.text))
  return isPrelude ? { from: last.to, to: last.to, text: ' in srgb' } : { from: start.from, to: start.from, text: 'in srgb, ' }
}

/** A declaration, and the line that it has to itself. */
function wholeLine(text: string, { from, to }: Span): Span {
  const [, before] = /(?:^|\n)([ \t]*)$/.exec(text.slice(0, from)) ?? [], [after] = REST.exec(text.slice(to)) ?? []
  if (before !== undefined && after !== undefined) return { from: from - before.length, to: Math.min(text.length, to + after.length + 1) }
  // What begins the next line belongs to that one.
  return { from, to: to + (/^[ \t]*/.exec(text.slice(to))?.[0].length ?? 0) }
}

/** A rule for the page itself, or one that says when others hold, with nothing in it, and what ends before it. */
const EMPTY = /(^|[{};]|\*\/)(\s*)(?:(?::root|html|body|:host)[^{};*/]*|@media[^{}]*)\{\s*(?:\/\*[^*]*\*\/\s*)*\}[ \t]*\n?/g
/** Rules that lost all that they held go too, and what they say beside goes into the notes. */
function tidy(sheet: string, notes: string[]): string {
  const without = (text: string) => text.replace(EMPTY, (rule, end: string, space: string) => { notes.push(...rule.match(/\/\*[^*]*\*\//g) ?? []); return end + space.slice(0, space.lastIndexOf('\n') + 1) })
  let text = sheet
  for (let next = without(text); next !== text; next = without(text)) text = next
  return text
}
