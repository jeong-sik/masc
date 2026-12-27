// What no words and no surfaces show. A movement stands still: a dot for each
// sixtieth of a second, as those who draw films space it. Where a foundation
// has neither colours nor letters, its spaces part some blocks of ink.
import { plain } from '../css.ts'
import type { Curve, Span, Value } from '../expression.ts'
import type { Definition } from '../foundation.ts'
import { type Facts, reasonsFor } from './facts.ts'
import { type Block, distance, edgeOf, esc, isLength, label, v } from './kit.ts'
import { voiced } from './voice.ts'
import { added, NONE, piled, type Rooms, type Screens, type Tall } from './words.ts'

/** What is drawn, and whose reasons are told beside it. */
export interface Drawn extends Block { readonly told: readonly string[] }

const FRAME = 1000 / 60
/** Past this the dots of a movement would be a line. */
const MOST_MS = 2000
const DOT = 5
/** How far something has come at a time, both from 0 to 1. */
function eased([a, b, c, d]: Curve['points'], time: number): number {
  const at = (one: number, two: number, s: number) => 3 * one * s * (1 - s) ** 2 + 3 * two * s ** 2 * (1 - s) + s ** 3
  let low = 0, high = 1
  const HALVINGS = 30
  for (let i = 0; i < HALVINGS; i++) { const middle = (low + high) / 2; if (at(a, c, middle) < time) low = middle; else high = middle }
  return at(b, d, (low + high) / 2)
}

interface Move { readonly names: readonly string[]; readonly ms: number; readonly points: Curve['points'] | undefined; readonly wears: string }
/** Each time with the curve, where there is one. Where there are more, each curve by itself, in the longest time. */
export function movesOf({ decided: { read, values } }: Facts): Move[] {
  const own = read.definitions.flatMap(({ name }) => { const value = values.get(name)?.light; return value ? [{ name, value }] : [] })
  const times = own.flatMap(({ name, value }) => (value.kind === 'number' && value.unit === 'ms' && value.wide > 0 && value.wide <= MOST_MS ? [{ name, ms: value.wide }] : []))
  const curves = own.flatMap(({ name, value }) => (value.kind === 'curve' ? [{ name, points: value.points }] : [])), [only, ...others] = curves
  const USUAL_MS = 500, longest = Math.max(0, ...times.map(t => t.ms)) || USUAL_MS, one = others.length ? undefined : only
  return [
    ...times.map(({ name, ms }): Move => ({ names: [name, ...(one ? [one.name] : [])], ms, points: one?.points, wears: `transition: opacity ${v(name)}${one ? ` ${v(one.name)}` : ''}` })),
    ...(one && times.length ? [] : curves.map(({ name, points }): Move => ({ names: [name], ms: longest, points, wears: `transition-timing-function: ${v(name)}` }))),
  ]
}
function dots({ names, ms, points, wears }: Move): string {
  const frames = Math.max(1, Math.round(ms / FRAME)), places = Array.from({ length: frames + 1 }, (_, i) => (points ? eased(points, i / frames) : i / frames))
  const low = Math.min(0, ...places), high = Math.max(1, ...places)
  const all = places.map(x => `<circle cx="${plain(((x - low) / (high - low)) * 100)}%" cy="${DOT}" r="${DOT}"/>`).join('')
  return `<svg role="img" aria-label="${esc(names.join(', '))}: ${plain(ms)}ms" width="100%" height="${2 * DOT}" fill="currentColor" style="${wears}">${all}</svg>`
}

const TALLEST = 240
/** A space, a corner or a line, at its size. */
function sizeOf({ facet }: Definition, light: Value | undefined): Span | undefined {
  return (facet === 'space' || facet === 'shape') && isLength(light) && light.narrow >= 0 && light.wide > 0 && light.wide <= TALLEST ? light : undefined
}

/** Everything that this foundation needs a drawing for. */
export function drawingsOf(facts: Facts, rooms: Rooms, screens: Screens): Drawn {
  const { decided: { read, values }, paints, ground } = facts, gap = distance(facts, 'gap').on(screens), wide = distance(facts, 'gap.wide').on(screens), told: string[] = []
  const why = new Map(read.definitions.map(d => [d.name, reasonsFor(d.name, d.because)]))
  /** Names, with the reasons that they have. Each is told once. */
  const named = (names: readonly string[]): Block => {
    const said = names.flatMap(name => (told.includes(name) ? [] : why.get(name) ?? [])).map(reason => voiced(facts, reason, undefined, ground, rooms))
    told.push(...names)
    return { html: `<div class="said">${[...said.map(b => b.html), ...names.map(name => label(name))].join('')}</div>`, tall: added(...said.map(b => b.tall), gap, gap) }
  }
  const DOTS: Tall = [2 * DOT, 2 * DOT, 2 * DOT]
  const moves = movesOf(facts).map((move): Block => { const { html, tall } = named(move.names); return { html: `<div class="move">${html}${dots(move)}</div>`, tall: added(tall, gap, DOTS) } })

  const isAll = !paints.length && !read.definitions.some(d => d.facet === 'type' || d.facet === 'scale')
  const slabs = isAll ? read.definitions.filter(d => sizeOf(d, values.get(d.name)?.light)).map((d): Block => {
    const { html, tall } = named([d.name])
    if (d.facet === 'space') return { html: `<div class="slab" style="margin-block-end: ${v(d.name)}">${html}</div>`, tall: added(tall, gap, gap) }
    // A corner is seen on the block itself, and what else has a length is a line below it.
    const isCorner = /^radius(\.|$)/.test(d.name), line = isCorner ? '' : `<div class="line" style="height: ${v(d.name)}"></div>`
    return { html: `<div class="slab"${isCorner ? ` style="border-radius: ${v(d.name)}"` : ''}>${html}</div>${line}`, tall: added(tall, gap, gap) }
  }) : []
  const parts = [
    ...(slabs.length ? [{ html: `<section class="slabs">${slabs.map(b => b.html).join('\n')}<div class="slab"></div></section>`, tall: added(...slabs.map(b => b.tall)) }] : []),
    ...(moves.length ? [{ html: `<section class="moves">${moves.map(b => b.html).join('\n')}</section>`, tall: piled(moves.map(b => b.tall), wide) }] : []),
  ]
  return { html: parts.map(p => p.html).join('\n'), tall: parts.length ? added(...parts.map(p => p.tall)) : NONE, told }
}

export const drawingStyle = (facts: Facts): string => `.moves { display: grid; gap: ${distance(facts, 'gap.wide').css}; padding: ${distance(facts, 'gap.wide').css} ${edgeOf(facts).css} }
.move { display: grid; gap: ${distance(facts, 'gap').css} } .move svg { overflow: visible }
.slab { background: CanvasText; color: Canvas; padding: .7em ${edgeOf(facts).css}; min-height: 3em; margin-block-end: 1em }
.slab:has(+ .line) { margin-block-end: .3em } .line { background: CanvasText; margin-block-end: 1em }`
