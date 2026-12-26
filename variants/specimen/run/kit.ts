// What every specimen is made of: styles by the names of the foundation, the
// other side of the day, and the names with their values, reasons and drawings.
import { cssName, cssValue, plain } from '../src/css.ts'
import type { Curve, Span, Value } from '../src/expression.ts'
import type { Definition } from '../src/foundation.ts'
import { contrast } from '../src/colour.ts'
import { type Facts, inkOn, laid, type Paint, paperOn, READS, say, saySpan, type Side, sayColour, sayContrast, type Style } from './facts.ts'
import type { Room } from './words.ts'

export const esc = (text: string): string => text.replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)
export const v = (name: string): string => `var(${cssName(name)})`
/** From here on a specimen has two columns. */
export const TWO_COLUMNS = 760
const DARK = '@media (prefers-color-scheme: dark)', NARROW = `@media (max-width: ${TWO_COLUMNS - 1}px)`

const valueOf = ({ values }: Facts, name: string): Value | undefined => values.get(name)?.light
const isLength = (value: Value | undefined): value is Span => value?.kind === 'number' && value.unit === 'px'
/** A distance by its name, or another where the foundation has none. */
export const space = (facts: Facts, name: string, otherwise: string): string => (isLength(valueOf(facts, name)) ? v(name) : otherwise)
const lengthOf = (facts: Facts, name: string, otherwise: Span): Span => { const value = valueOf(facts, name); return isLength(value) ? value : otherwise }

const px = (narrow: number, wide: number): Span => ({ kind: 'number', unit: 'px', narrow, wide })
export const EDGE = px(20, 56)
export const edgeOf = (facts: Facts): string => space(facts, 'edge', 'clamp(20px, 4vw, 56px)')
/** What the margins leave of the screens, less so much on the widest. */
export function roomOf(facts: Facts, less = 0): Room {
  const edge = lengthOf(facts, 'edge', EDGE)
  return { narrow: facts.screen.narrow - 2 * edge.narrow, wide: facts.screen.wide - less - 2 * edge.wide }
}

// -- Styles. --

/** Hangul below this is told as too small to read, and so are Latin letters below the other. */
const LEAST = 12, LEAST_LATIN = 11
export const isTiny = ({ span }: Style, hangul: boolean): boolean => Math.min(span.narrow, span.wide) < (hangul ? LEAST : LEAST_LATIN)
/** The smallest words that can be read: those of the names. */
export const labelOf = ({ styles }: Facts): Style | undefined => styles.findLast(s => Math.min(s.span.narrow, s.span.wide) >= LEAST)
/** The words of running text. */
const TEXT = 16, SMALL_TEXT = 20
export function readingOf(facts: Facts): Style | undefined {
  const text = facts.styles.find(s => s.name === 'text.size') ?? facts.styles.filter(s => s.span.narrow >= LEAST && s.span.wide <= SMALL_TEXT).toSorted((a, b) => Math.abs(a.span.wide - TEXT) - Math.abs(b.span.wide - TEXT))[0]
  return text && text.span.wide <= SMALL_TEXT ? text : labelOf(facts)
}
/** The words of a sentence that is seen from some way off. */
const LOUD = 34
export const loudOf = (facts: Facts): Style | undefined => facts.styles.find(s => s.span.wide <= LOUD && s.span.narrow >= LEAST) ?? labelOf(facts)
/** WCAG 2.2, 1.4.3: from 24px, or from 18.66px in bold. */
export const isLarge = ({ span, heavy }: Style): boolean => { const least = Math.min(span.narrow, span.wide); return least >= 24 || (least >= 18.66 && (heavy ?? 400) >= 700) }

const wearing = ({ name, face, weight, lead, track }: Style): string => [
  `font-size: ${v(name)}`, ...(face ? [`font-family: ${v(face)}`] : []), ...(weight ? [`font-weight: ${v(weight)}`] : []),
  ...(lead ? [`line-height: ${v(lead)}`] : []), ...(track ? [`letter-spacing: ${v(track)}`] : []),
].join('; ')
export const classOf = (style: Style | undefined): string => (style ? `s-${style.name.replaceAll('.', '-')}` : 'plain')
const growing = (facts: Facts) => facts.styles.filter(s => s.span.narrow !== s.span.wide)

/** One letter at the end of its size that the screen does not show just now. */
export const otherEnd = (style: Style, words: string): string =>
  (style.span.narrow === style.span.wide ? '' : `<span class="end end-${style.name.replaceAll('.', '-')}">${esc([...words.replace(/^[^\p{L}\p{N}]+/u, '')][0] ?? '')}</span>`)

export function common(facts: Facts): string {
  const { definitions } = facts.foundation, has = (name: string) => facts.values.has(name)
  const face = definitions.find(d => valueOf(facts, d.name)?.kind === 'face'), reading = readingOf(facts), room = roomOf(facts)
  const flips = definitions.flatMap(d => { const settled = facts.values.get(d.name); return settled?.dark ? [{ name: d.name, light: settled.light, dark: settled.dark }] : [] })
  const side = (which: Side) => flips.map(f => `${cssName(f.name)}: ${cssValue(f[which], facts.screen)}`).join('; ')
  return [
    `main { ${[...(has('text.face') ? [] : [`font-family: ${face ? v(face.name) : 'system-ui, sans-serif'}`]), ...(has('text.lead') ? [] : ['line-height: 1.45'])].join('; ')} }`,
    ...facts.styles.map(s => `.${classOf(s)} { ${wearing(s)} }`),
    `.names { ${reading ? wearing(reading) : ''} }`,
    `.end { display: inline-block; line-height: 1; margin-inline-start: .3em }`,
    ...growing(facts).map(({ name, span }) => {
      const at = `.end-${name.replaceAll('.', '-')}`, fits = span.wide <= room.narrow
      return `${at} { font-size: ${plain(span.narrow)}px } ${NARROW} { ${at} { ${fits ? `font-size: ${plain(span.wide)}px` : 'display: none'} } }`
    }),
    ...(flips.length ? [`.other { ${side('dark')} }`, `${DARK} { .other { ${side('light')} } }`] : []),
  ].join('\n')
}

// -- Colours. --

/** What a class wears on a colour: `here` as the screen is, `other` as it is not. */
export function worn(facts: Facts, at: string, paint: Paint, ground = true): string {
  const light = inkOn(facts, paint, 'light').css, dark = inkOn(facts, paint, 'dark').css
  const under = paint.light.a < 1 || paint.dark.a < 1 ? `background: linear-gradient(${v(paint.name)}, ${v(paint.name)}), ${facts.paper ? v(facts.paper.name) : 'white'}` : `background: ${v(paint.name)}`
  return [
    `.${at} { ${ground ? `${under}; ` : ''}color: ${light} }`,
    ...(dark === light ? [] : [`.other.${at}, .other .${at} { color: ${dark} }`, `${DARK} { .${at} { color: ${dark} } .other.${at}, .other .${at} { color: ${light} } }`]),
  ].join('\n')
}

/** The name of a colour, its value, and what reads on it with which contrast. Each of those stands there in its own colour, when it can be read so small. */
export function tagOf(facts: Facts, paint: Paint, side: Side, named = true): string {
  const main = inkOn(facts, paint, side), under = (which: Side) => laid(paint[which], paperOn(facts, which)), known = new Map(facts.paints.map(p => [p.name, p]))
  const least = (name: string) => facts.pairs.find(p => p.ground === paint.name && p.ink === name)?.least
  const reads = (name: string | undefined, by: number) => `${name ?? ''} ${sayContrast(by)}${name === undefined || least(name) === undefined ? '' : ` ≥ ${plain(least(name)!)}`}`
  const others = facts.pairs.filter(p => p.ground === paint.name && p.ink !== main.name).flatMap(({ ink }) => {
    const own = known.get(ink)
    if (!own) return []
    const small = (['light', 'dark'] as const).every(which => contrast(own[which], under(which)) >= READS)
    return [`<span${small ? ` style="color: ${v(ink)}"` : ''}>${esc(reads(ink, contrast(own[side], under(side))))}</span>`]
  })
  return [
    ...(named ? [`<span class="n">${esc(paint.name)}</span>`] : []), `<span>${sayColour(paint[side])}</span>`,
    ...(main.name === undefined ? [] : [`<span>${esc(reads(main.name, main.contrast))}</span>`]), ...others,
    ...(facts.foundation.promises.some(p => p.measure === 'area' && p.of[0] === paint.name) && named ? [`<span>area ≤ ${plain(Math.round(paint.share! * 1000) / 10)}%</span>`] : []),
  ].join(' ')
}

// -- Motion, as it is on every sixtieth of a second. --

const FRAME = 1000 / 60, LONGEST_DRAWN = 5000, HIGH = 64, WIDEST = 320, PER_MS = 0.5, DOT = 2
function eased([a, b, c, d]: Curve['points'], time: number): number {
  const at = (one: number, two: number, s: number) => 3 * one * s * (1 - s) ** 2 + 3 * two * s ** 2 * (1 - s) + s ** 3
  let low = 0, high = 1
  const STEPS = 30
  for (let i = 0; i < STEPS; i++) { const middle = (low + high) / 2; if (at(a, c, middle) < time) low = middle; else high = middle }
  return at(b, d, (low + high) / 2)
}
export function motionOf(facts: Facts): ReadonlyMap<string, string> {
  const all = facts.foundation.definitions.flatMap(d => { const value = valueOf(facts, d.name); return d.facet === 'motion' && value ? [{ name: d.name, value }] : [] })
  const curves = all.flatMap(({ name, value }) => (value.kind === 'curve' ? [{ name, points: value.points }] : [])), curve = curves[0]
  const times = all.flatMap(({ name, value }) => (value.kind === 'number' && value.unit === 'ms' && value.wide > 0 ? [{ name, ms: value.wide }] : [])), short = times.filter(t => t.ms <= LONGEST_DRAWN)
  const scale = Math.min(PER_MS, WIDEST / Math.max(1, ...short.map(t => t.ms)))
  const drawing = (label: string, points: Curve['points'] | undefined, ms: number, wide: number) => {
    const frames = Math.max(2, Math.round(ms / FRAME)), places = Array.from({ length: frames + 1 }, (_, i) => ({ x: i / frames, y: points ? eased(points, i / frames) : 0 }))
    const low = Math.min(0, ...places.map(p => p.y)), high = points ? Math.max(1, ...places.map(p => p.y)) : 0, tall = points ? HIGH : 0
    const dots = places.map(({ x, y }) => `<circle cx="${plain(DOT + x * wide)}" cy="${plain(DOT + (high === low ? 0 : ((high - y) / (high - low)) * tall))}" r="${DOT}"/>`).join('')
    return `<svg role="img" aria-label="${esc(label)}" width="${Math.ceil(wide + 2 * DOT)}" height="${tall + 2 * DOT}" fill="currentColor">${dots}</svg>`
  }
  const drawn = new Map(short.map(({ name, ms }) => [name, drawing(`${name}, one dot for each sixtieth of a second`, curve?.points, ms, ms * scale)]))
  const UNIT = 480
  for (const c of curves) if (c !== curve || !short.length) drawn.set(c.name, drawing(c.name, c.points, UNIT, UNIT * PER_MS))
  return drawn
}

// -- Every name that no colour field tells, with its value and its reason. --

const CORNER = /radius|corner|round/, MOST_DRAWN = 200
function lengthDrawn({ name, facet }: Definition, value: Value): string {
  if (value.kind === 'shadow') return `<span class="mark cast" style="box-shadow: ${v(name)}"></span>`
  if (!isLength(value) || value.narrow < 0 || value.wide > MOST_DRAWN) return ''
  if (facet === 'space') return `<span class="mark gap" style="width: ${v(name)}"></span>`
  if (facet === 'shape') return CORNER.test(name) ? `<span class="mark corner" style="border-radius: ${v(name)}"></span>` : `<span class="mark stroke" style="border-top-width: ${v(name)}"></span>`
  return ''
}

export function ledger(facts: Facts, told: ReadonlySet<string>): string {
  const motion = motionOf(facts), { definitions, promises } = facts.foundation
  const rows = definitions.filter(d => !told.has(d.name)).flatMap(d => {
    const settled = facts.values.get(d.name)
    if (!settled) return []
    const { light, dark } = settled, value = `${light.kind === 'number' ? saySpan(light) : say(light)}${dark ? `, in the dark ${say(dark)}` : ''}`
    const moves = light.kind === 'number' && light.unit === 'ms' && light.wide > 0 ? ` style="transition: opacity ${v(d.name)}"` : ''
    const patch = light.kind === 'colour' ? `<span class="mark patch" style="background: ${v(d.name)}"></span>` : ''
    return [`<p${moves}>${motion.get(d.name) ?? ''}<span class="n">${esc(d.name)}</span> ${patch}${lengthDrawn(d, light)}<span>${esc(value)}</span>${d.because ? ` <span class="y">${esc(d.because)}</span>` : ''}</p>`]
  })
  const kept = promises.map(p => `<p><span class="n">keep ${esc(p.text)}</span>${p.because ? ` <span class="y">${esc(p.because)}</span>` : ''}</p>`)
  return [...rows, ...kept].join('\n')
}

export function ledgerStyle(facts: Facts): string {
  const measure = facts.values.has('measure') ? v('measure') : '30em', head = facts.values.has('head.weight') ? `font-weight: ${v('head.weight')}` : 'font-weight: inherit'
  const soft = facts.pairs.some(p => p.ink === 'ink.soft' && p.ground === 'paper') ? `color: ${v('ink.soft')}` : 'color: inherit'
  return `.names { columns: ${measure}; column-gap: ${space(facts, 'gap.wide', '2em')} }
.names p { break-inside: avoid; padding-inline-start: 1em; text-indent: -1em; padding-block-end: .5em; text-wrap: pretty }
.names .n { ${head} } .names .y { ${soft} }
.names .mark { display: inline-block; text-indent: 0; margin-inline: .25em .5em; vertical-align: baseline }
.names .gap { height: .8em; border: solid currentColor; border-width: 0 1px; box-sizing: content-box }
.names .corner, .names .cast { width: 3em; height: 1.4em; max-width: 110px; max-height: 44px; background: currentColor; vertical-align: -.3em }
.names .cast { background: ${facts.paper ? v('paper') : 'transparent'} }
.names .stroke { width: 3em; border: solid currentColor; border-width: 0; vertical-align: .3em }
.names .patch { width: 1.6em; height: 1em; vertical-align: -.1em }
.names svg { margin-block: .4em; max-width: 100% }`
}

/** The names that a text names, for whoever keeps count. */
export const namesOf = (paints: readonly (Paint | undefined)[]): string[] => paints.flatMap(p => (p ? [p.name] : []))
