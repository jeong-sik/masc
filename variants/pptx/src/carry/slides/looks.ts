// What a style says of letters: their font, their size, what fills them and
// the lines around, below and through them. A slide has a word for most of it.
import type { Region } from '../../eyes/look.ts'
import { boundsOf } from './areas.ts'
import { dimmed, type Fill, layersOf } from './fills.ts'
import type { Odd, Tell } from './odd.ts'
import { clearOf, type Laid, type Property, px, type Read } from './read.ts'
import type { Paint } from './theme.ts'
import { type Dress, stackOf } from './typefaces.ts'
import { listed } from './values.ts'

/** Lengths are px of the page as it lies flat. */
export interface Look {
  readonly dress: Dress
  readonly size: number
  readonly spacing: number
  /** There is none for letters that are clear inside. */
  readonly fill: Fill | undefined
  /** A line along the edge of each letter, half of it inside. */
  readonly line: { readonly width: number; readonly paint: Paint } | undefined
  /** It has a paint where that is another one than that of its letters. */
  readonly under: { readonly kind: string; readonly paint: Paint | undefined } | undefined
  readonly struck: string | undefined
  readonly small: boolean
  readonly link: string | undefined
}

const calledAs = ({ name, attribute }: Laid): string => { const id = attribute('id'); return `${name}${id ? `#${id}` : ''}${(attribute('class') ?? '').split(/\s+/).filter(Boolean).slice(0, 2).map(one => `.${one}`).join('')}` }
/** What the sheet calls this. Words are called by the element that they stand in. */
export function called(one: Laid): string {
  if (one.name.startsWith('#')) return one.parent ? called(one.parent) : 'the page'
  if (one.name.startsWith('::')) return `${one.parent ? called(one.parent) : ''}${one.name}`
  return one.name === 'body' || one.name === 'html' ? 'the page' : calledAs(one)
}

/** All that something stands in, from the inside out. */
export function* around(one: Laid): Generator<Laid> { for (let up = one.parent; up; up = up.parent) yield up }

/** Where a link leads outside of the sheet. */
export function linkOf(one: Laid): string | undefined {
  for (const { name, attribute } of [one, ...around(one)]) if (name === 'a') { const to = attribute('href')?.trim() ?? ''; return /^(https?:\/\/|mailto:|tel:)/i.test(to) ? to : undefined }
  return undefined
}

/** Words of a drawing have the colours that it paints them with. */
export const isDrawn = ({ pieces }: Laid): boolean => pieces.some(({ base }) => base !== undefined)

/** What fills letters or their lines in a drawing and is no colour: https://www.w3.org/TR/SVG2/painting.html#SpecifyingPaint. */
const PATTERN = /^(url|context)/
type Filled = { readonly fill: Fill | undefined } | 'patterned'

/** The box whose ground is cut out by these letters, and shows through them where they are clear: https://www.w3.org/TR/css-backgrounds-4/#valdef-background-clip-text. */
const cutting = (one: Laid): Laid | undefined => around(one).find(up => listed(up.style('background-clip')).includes('text'))

/** `runs` are all words that are painted together. A gradient goes through those of one box as if they were one letter. */
function fillOf(one: Laid, runs: readonly Laid[], read: Read, sheet: Region): Filled {
  const inDrawing = isDrawn(one), says = one.style(inDrawing ? 'fill' : '-webkit-text-fill-color')
  if (PATTERN.test(says)) return 'patterned'
  const own = says === 'none' ? undefined : read.paintOf(says), alpha = own ? own.alpha * (inDrawing ? Number(one.style('fill-opacity')) : 1) : 0, plain: Fill | undefined = own && alpha ? { kind: 'plain', paint: { ...own, alpha } } : undefined, box = inDrawing || alpha === 1 ? undefined : cutting(one)
  if (!box) return { fill: plain }
  const letters = boundsOf(runs.filter(run => cutting(run) === box).flatMap(run => run.pieces.flatMap(({ box: { x, y, width, height } }) => [[x, y], [x + width, y + height]] as const))), layers = layersOf(box, box, letters, letters, sheet, read), [layer] = layers ?? []
  // Letters have one fill. What is more than that would lie one on the other.
  return !layers || layers.length > 1 || layer?.box || (layer && plain) ? 'patterned' : { fill: layer?.fill ?? plain }
}

function lineOf(one: Laid, { paintOf }: Read): Look['line'] | 'patterned' {
  const inDrawing = isDrawn(one), says = one.style(inDrawing ? 'stroke' : '-webkit-text-stroke-color'), width = px(one, inDrawing ? 'stroke-width' : '-webkit-text-stroke-width')
  if (!width || says === 'none') return undefined
  if (PATTERN.test(says)) return 'patterned'
  const own = paintOf(says), paint = { ...own, alpha: own.alpha * (inDrawing ? Number(one.style('stroke-opacity')) : 1) }
  return paint.alpha ? { width, paint } : undefined
}

/** The colour of a line at words. One that a style leaves open is that along the edge of its letters, or else that of the letters (DecorationColorIncludingFallback in computed_style.cc). */
function crossingOf(one: Laid, { paintOf }: Read): Paint {
  const own = one.style('color'), says = one.style('text-decoration-color'), edge = one.style('-webkit-text-stroke-color'), isEdged = px(one, '-webkit-text-stroke-width') > 0 && edge !== own && paintOf(edge).alpha > 0
  return paintOf(says !== own ? says : isEdged ? edge : one.style('-webkit-text-fill-color'))
}

/** The lines below and through words. They go on through all that stands in the flow of the element that has them: https://www.w3.org/TR/css-text-decor-4/#line-decoration. */
function crossed(one: Laid, fill: Fill | undefined, read: Read, tell: Tell): Pick<Look, 'under' | 'struck'> {
  let under: Look['under'], struck: string | undefined
  for (const up of around(one)) {
    const lines = up.style('text-decoration-line'), kind = up.style('text-decoration-style'), paint = crossingOf(up, read), isOwn = isDrawn(one) || (fill?.kind === 'plain' ? fill.paint.colour === paint.colour && fill.paint.alpha === paint.alpha : !paint.alpha)
    // One that is clear is seen by nobody, unless its letters are clear as well and something shows through them.
    if (lines !== 'none' && (paint.alpha || isOwn)) {
      if (lines.includes('underline')) under ??= { kind, paint: isOwn ? undefined : paint }
      if (lines.includes('line-through')) struck ??= kind
      if (lines.includes('overline')) tell('overlined', called(up))
      if (up.style('text-decoration-thickness') !== 'auto' || up.style('text-underline-offset') !== 'auto') tell('underlined', called(up))
    }
    if (/^inline-/.test(up.style('display')) || /^(absolute|fixed)$/.test(up.style('position')) || up.style('float') !== 'none') break
  }
  return { under, struck }
}

/** How letters look. There is no look for those that are filled with a pattern, a picture or a gradient that is not straight. */
export function lookOf(one: Laid, runs: readonly Laid[], read: Read, sheet: Region, tell: Tell): Look | undefined {
  const filled = fillOf(one, runs, read, sheet), line = lineOf(one, read)
  if (filled === 'patterned' || line === 'patterned') return undefined
  const says = (odd: Odd, usual: string, ...properties: readonly Property[]) => { if (properties.some(property => !usual.split('|').includes(one.style(property)))) tell(odd, called(one)) }
  says('gaps', '0px', 'word-spacing')
  says('features', 'normal', 'font-variant-numeric', 'font-feature-settings')
  says('features', 'normal|small-caps|all-small-caps', 'font-variant-caps')
  says('drawn', '100%', 'font-stretch')
  says('drawn', 'normal', 'font-variation-settings')
  says('emphasis', 'none', 'text-emphasis-style')
  if (filled.fill?.kind === 'gradient') tell('through', called(one))
  if (line) tell('lined', called(one))
  const clear = clearOf(one), dim = (paint: Paint): Paint => ({ ...paint, alpha: paint.alpha * clear }), { under, struck } = crossed(one, filled.fill, read, tell)
  return {
    dress: { stack: stackOf(one.style('font-family')), weight: Number(one.style('font-weight')), italic: one.style('font-style') !== 'normal' }, size: px(one, 'font-size'), spacing: px(one, 'letter-spacing'),
    fill: filled.fill && dimmed(filled.fill, clear), line: line && { ...line, paint: dim(line.paint) }, under: under && { ...under, paint: under.paint && dim(under.paint) }, struck, small: /small-caps/.test(one.style('font-variant-caps')), link: linkOf(one),
  }
}
