// What a person gives an element by hand, said as CSS.
import { fromHex } from '../colour.ts'
import { cssName, plain } from '../css.ts'
import type { Extent, Given } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { termsOf } from '../syntax.ts'
import { alignsBy, endsOf, isWide, runsAlong, type Side, type Stands, standsOf } from './stands.ts'

/** The drawing that the person had before them. */
export type Drawn = Pick<Remembered, 'frame' | 'nodes' | 'worn' | 'names'>
/** By their properties. One without a value takes back what was said of it by hand before. */
export type Said = Readonly<Record<string, string | undefined>>

const px = (n: number): string => `${plain(n)}px`
const inPx = (value: string | undefined): number | undefined => { const [, n] = /^(-?[\d.]+)px$/.exec(value ?? '') ?? []; return n === undefined ? undefined : Number(n) }
/** So many px more than it was. A share of something stays one. */
const more = (was: string | undefined, by: number): string => {
  if (was === undefined) return px(by)
  const n = inPx(was)
  return n === undefined ? `calc(${was} + ${px(by)})` : px(n + by)
}

function movedBy({ inWords, style, takes }: Stands, { x, y }: NonNullable<Given['moved']>): Said {
  // Nothing in a line of words can be put aside by `translate`.
  if (inWords) return { ...(style['position'] === undefined ? { position: 'relative' } : {}), left: more(takes['left'], x), top: more(takes['top'], y) }
  const was = takes['translate'] ?? '', [right, down, near] = termsOf(was).map(({ from, to }) => was.slice(from, to))
  return { translate: [more(right, x), more(down, y), ...(near === undefined ? [] : [near])].join(' ') }
}

function extent(at: Stands, side: Side, to: Extent): Said {
  const along = runsAlong(at, side), least = `min-${side}`, most = `max-${side}`, self = side === 'width' && at.among === 'grid' ? 'justify-self' : 'align-self'
  // It neither grows nor shrinks in a row, and no longer stretches across one.
  const own: Said = along ? { flex: 'none' } : at.among ? { [self]: undefined } : {}
  if (typeof to === 'number') {
    const low = inPx(at.takes[least]), high = inPx(at.takes[most])
    return {
      ...own, [side]: px(to), ...(low !== undefined && low > to ? { [least]: '0px' } : {}), ...(high !== undefined && high < to ? { [most]: 'none' } : {}),
      ...(at.takes['box-sizing'] === undefined ? {} : { 'box-sizing': 'border-box' }),
    }
  }
  const before: Said = { ...own, [least]: undefined, [most]: undefined }
  if (to === 'hug') return { ...before, [side]: 'fit-content' }
  if (along) return { ...before, [side]: 'auto', flex: '1 1 0%', [least]: '0px' }
  if (at.among && endsOf(side).every(end => at.takes[`margin-${end}`] !== 'auto')) return { ...before, [side]: 'auto', [self]: 'stretch' }
  return { ...before, [side]: side === 'width' && !at.among && !at.free && isWide(at) ? 'auto' : '100%' }
}

const ENDS = { start: 'flex-start', center: 'center', end: 'flex-end' } as const

/** How the style of an element says all of this, or why it cannot. */
export function saidOf(given: Given, mark: string, drawn: Drawn): { readonly said: Said } | { readonly why: string } {
  const node = drawn.nodes.find(n => n.mark === mark), at = node && standsOf(drawn.worn, node), no = (why: string) => ({ why })
  if (!node) return no(`there is no ${mark} in the drawing at ${drawn.frame}`)
  if (!at) return no(`the drawing at ${drawn.frame} does not say how ${mark} takes its room; draw it again`)
  const { moved, width, height, pads, gap, radius, opacity, ground, ink, size, weight, lead, tracking, align } = given
  if (at.inWords && (width !== undefined || height !== undefined)) return no(`${mark} stands in a line of words, which gives it neither a width nor a height`)
  if (gap !== undefined && !at.sets) return no(`${mark} sets nothing in a row, a column or a grid, so there is no gap in it`)
  const { names } = drawn, colour = (name: string): string | undefined => (names[name]?.kind === 'colour' ? `var(${cssName(name)})` : fromHex(name) && name)
  const behind = ground && colour(ground), letters = ink && colour(ink), odd = [ground, ink].find(name => name !== undefined && !colour(name))
  if (odd !== undefined) return no(`"${odd}" is no colour of the foundation, and none such as #1a2b3c`)
  if (typeof size === 'string' && inPx(names[size]?.is) === undefined) return no(`"${size}" is no size of the foundation; write one of its names, or a number of px`)
  const by = alignsBy(at)
  return { said: {
    ...(moved && movedBy(at, moved)),
    ...(width !== undefined && extent(at, 'width', width)), ...(height !== undefined && extent(at, 'height', height)),
    ...(pads && { padding: pads.map(px).join(' ') }), ...(gap !== undefined && { gap: px(gap) }),
    ...(radius !== undefined && { 'border-radius': px(radius) }), ...(opacity !== undefined && { opacity: plain(opacity) }),
    ...(behind && { background: behind }),
    // Letters can be filled by a property of their own, which wins over their colour.
    ...(letters && { color: letters, ...(at.style['-webkit-text-fill-color'] === undefined ? {} : { '-webkit-text-fill-color': letters }) }),
    ...(size !== undefined && { 'font-size': typeof size === 'number' ? px(size) : `var(${cssName(size)})` }), ...(weight !== undefined && { 'font-weight': plain(weight) }),
    ...(lead !== undefined && { 'line-height': plain(lead) }), ...(tracking !== undefined && { 'letter-spacing': `${plain(tracking)}em` }),
    ...(align && { 'text-align': align, ...(by && { [by]: ENDS[align] }) }),
  } }
}
