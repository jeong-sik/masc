// How an element stands among what is around it, and how it takes its room
// there. A person is told this, and how something is changed by hand depends
// on it: a thing in a row grows by another property than one in a text.
import type { Placed } from '../eyes/nodes.ts'
import type { Look, Worn } from '../eyes/worn.ts'
import type { Taken } from '../protocol.ts'

type Style = Readonly<Record<string, string>>
export type Sets = 'row' | 'column' | 'grid'
export type Side = 'width' | 'height'

export interface Stands {
  readonly tag: string
  readonly style: Style
  readonly takes: Style
  /** It stands in a line of words, which gives it neither a width nor a height. */
  readonly inWords: boolean
  /** It lies out of the row, the column or the text that it is written in. */
  readonly free: boolean
  /** What sets it beside others. None for one in a text, and for one that lies free. */
  readonly among: Sets | undefined
  /** How it sets what it holds itself. */
  readonly sets: Sets | undefined
  readonly sits: NonNullable<Look['sits']>
}

/** They have a size of their own, also in a line of words. */
const SIZED = /^(img|svg|video|audio|canvas|iframe|object|embed|input|button|select|textarea|progress|meter)$/
/** They take all of the width that there is, where nothing says how wide they are. */
const WIDE = /^(block|flex|grid|flow-root|list-item)$/

const setsOf = (lays: string | undefined): Sets | undefined => (lays === undefined ? undefined : lays.startsWith('grid') ? 'grid' : lays.startsWith('flex column') ? 'column' : 'row')
/** A row says by what a thing sits from top to bottom, a column from left to right, and a grid both. So does the cell of a table, which is none of these. */
const amongOf = (sits: Look['sits'], display: string): Sets | undefined =>
  (sits === undefined || display === 'table-cell' ? undefined : sits.x === undefined ? 'row' : sits.y === undefined ? 'column' : 'grid')

/** None for one without a box, and for a drawing in which this was not measured. */
export function standsOf({ looks, dresses }: Pick<Worn, 'looks' | 'dresses'>, { mark, tag }: Pick<Placed, 'mark' | 'tag'>): Stands | undefined {
  const look = looks[mark]
  if (!look?.takes) return undefined
  const style = dresses[look.dress]?.style ?? {}, display = style['display'] ?? 'block'
  return {
    tag, style, takes: look.takes, inWords: display === 'inline' && !SIZED.test(tag), free: /^(absolute|fixed)$/.test(style['position'] ?? ''),
    among: amongOf(look.sits, display), sets: setsOf(look.lays), sits: look.sits ?? {},
  }
}

/** Whether a row or a column runs along this side. */
export const runsAlong = ({ among }: Stands, side: Side): boolean => among === (side === 'width' ? 'row' : 'column')
/** The edges at the two ends of a side. */
export const endsOf = (side: Side): readonly [string, string] => (side === 'width' ? ['left', 'right'] : ['top', 'bottom'])
/** Whether it is as wide as what holds it where nothing says how wide it is. */
export const isWide = ({ tag, style }: Stands): boolean => WIDE.test(style['display'] ?? 'block') && !SIZED.test(tag) && style['float'] === undefined

/** What puts words of its own to one side or the other, beside `text-align`: those in a row, or in a column that does not stretch them, are as wide as they are long. */
export const alignsBy = ({ sets, takes }: Stands): 'justify-content' | 'align-items' | undefined =>
  (sets === 'row' ? 'justify-content' : sets === 'column' && !/^(normal|stretch)$/.test(takes['align-items'] ?? 'normal') ? 'align-items' : undefined)

/** So many px lie between the things that it sets in a row, a column or a grid. In a grid those between its rows and those between its columns can differ, and then it is the space between columns. */
export const setsApart = ({ sets, takes }: Stands): number => { const px = parseFloat(takes[sets === 'column' ? 'row-gap' : 'column-gap'] ?? ''); return Number.isFinite(px) ? px : 0 }

/** What it was asked for along a side. None in a line of words. */
export function takenOf(at: Stands, side: Side): Taken | undefined {
  const { takes, sits } = at, along = runsAlong(at, side), basis = along ? takes['flex-basis'] : undefined, asked = basis === undefined || basis === 'content' ? takes[side] : basis
  if (at.inWords) return undefined
  if (along && Number(takes['flex-grow'] ?? 0) > 0) return 'fill'
  if (asked !== undefined) return asked === '100%' || /^(stretch|-webkit-fill-available)$/.test(asked) ? 'fill' : /^-?[\d.]+px$/.test(asked) ? 'fixed' : /content/.test(asked) ? 'hug' : 'share'
  if (at.free) return endsOf(side).every(end => takes[end] !== undefined) ? 'fill' : 'hug'
  if (along) return 'hug'
  // Margins that take what is left leave nothing to grow into.
  if (at.among) return /^(normal|stretch|legacy)/.test(sits[side === 'width' ? 'x' : 'y'] ?? '') && !SIZED.test(at.tag) && endsOf(side).every(end => takes[`margin-${end}`] !== 'auto') ? 'fill' : 'hug'
  return side === 'width' && isWide(at) ? 'fill' : 'hug'
}
