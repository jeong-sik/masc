// The columns and the rows of a grid, and the cell that each thing in it came
// to lie in.
import type { Area, LayoutBox } from '../eyes/layout.ts'
import type { End, Grid, Row, Track } from './screen.ts'
import { alongOf } from './sizes.ts'
import { isPx, listed, px } from './styles.ts'

const trackOf = (value: string, came: number): Track => {
  const [, most] = /^minmax\((.*)\)$/s.exec(value) ? listed(value.slice('minmax('.length, -1)) : [undefined, value], is = most ?? value
  if (is.endsWith('fr')) return { is: 'fill', share: px(is) }
  if (/^[\d.]+px$/.test(is)) return { is: 'fixed', px: px(is) }
  if (is.endsWith('%')) return { is: 'part', of: px(is) / 100 }
  if (/^(auto|min-content|max-content|fit-content.*)$/.test(is)) return is === 'auto' ? { is: 'fill', share: 0, from: 'content' } : { is: 'hug' }
  return { is: 'fixed', px: came }
}
const NAMES = /\[[^\]]*\]/g
const cameTo = (value: string | undefined): readonly number[] => (value ?? '').replace(NAMES, ' ').match(/[\d.]+(?=px)/g)?.map(Number) ?? []
/** The sizes of tracks as they were asked for, one after the other. As many as there is room for are as many as there came to be. */
const saidIn = (value: string | undefined, many: number): readonly string[] => listed((value ?? '').replace(NAMES, ' ').replace(/\s+/g, ' ').trim(), ' ').flatMap(one => {
  const [, times, of = ''] = /^repeat\(\s*([^,]+),(.*)\)$/s.exec(one) ?? []
  if (times === undefined) return [one]
  const each = listed(of.trim(), ' ')
  return /^\d+$/.test(times) ? Array.from({ length: Number(times) }, () => each).flat() : Array.from({ length: Math.max(1, Math.round(many / each.length)) }, () => each).flat()
})
const rowOf = (value: string, came: number): Row => {
  const [low = value, high = value] = /^minmax\((.*)\)$/s.test(value) ? listed(value.slice('minmax('.length, -1)) : [], least = isPx(low) && px(low) ? { least: px(low) } : {}
  if (high.endsWith('fr')) return { is: 'fill', share: px(high), ...least }
  if (isPx(high) || high.endsWith('%')) return { is: 'fixed', px: isPx(high) ? Math.max(px(high), least.least ?? 0) : came }
  return { is: 'hug', ...least }
}
/** Its rows, where one of them is not simply as high as what stands in it. Those that nobody spoke of are as the page has all such rows. */
function rowsOf({ style, asked }: LayoutBox): readonly Row[] | undefined {
  const came = cameTo(style['grid-template-rows']), said = saidIn(asked['grid-template-rows'], came.length), more = saidIn(asked['grid-auto-rows'], 1)
  const rows = came.map((h, i) => rowOf(said[i] ?? more[(i - said.length) % more.length] ?? 'auto', h))
  return rows.some(row => row.is !== 'hug' || row.least !== undefined) ? rows : undefined
}
/** Of a fieldset a browser does not tell how large its tracks came to be. */
export const hasTracks = ({ style }: LayoutBox): boolean => style['grid-template-rows'] !== undefined
/** The columns as they were asked for, and the rows. */
export function tracksOf(box: LayoutBox): Pick<Grid, 'columns' | 'came' | 'rows'> {
  if (!hasTracks(box)) return { came: [], columns: [{ is: 'fill', share: 0, from: 'content' }] }
  const { style, asked } = box, came = cameTo(style['grid-template-columns']), said = saidIn(asked['grid-template-columns'], came.length), rows = rowsOf(box)
  // Columns that nobody asked for hold what found no other, and share what is left.
  const tracks = came.map((w, i): Track => (said[i] === undefined ? { is: 'fill', share: 0, from: 'content' } : trackOf(said[i], w)))
  // One that holds something wide does not get smaller than that, and then the shares are not what was asked for.
  const each = tracks.flatMap((t, i) => (t.is === 'fill' && t.share ? [came[i]! / t.share] : []))
  return { came, ...(rows ? { rows } : {}), columns: Math.max(...each) - Math.min(...each) > 1 ? tracks.map((t, i) => (t.is === 'fill' && t.share ? { is: 'fill', share: came[i]! } : t)) : tracks }
}

/** How the tracks of one side stand in a grid that is larger than all of them: at which end, where the first begins, and how far they are apart. */
export interface Packed { readonly sits: End; readonly from: number; readonly gap: number }
export interface Packing { readonly x?: Packed; readonly y?: Packed }
function packedIn(says: string | undefined, tracks: readonly number[], gap: number, room: number): Packed | undefined {
  const many = tracks.length, left = room - tracks.reduce((sum, size) => sum + size, gap * (many - 1))
  // Without a word they take all of it.
  if (says === undefined || /^(normal|stretch)$/.test(says) || !many || left <= 1) return undefined
  switch (alongOf(says)) {
    case 'start': return { sits: 'start', from: 0, gap }
    case 'center': return { sits: 'center', from: left / 2, gap }
    case 'end': return { sits: 'end', from: left, gap }
    case 'between': return { sits: 'start', from: 0, gap: gap + (many > 1 ? left / (many - 1) : 0) }
    case 'around': return { sits: 'center', from: left / many / 2, gap: gap + left / many }
    case 'evenly': return { sits: 'center', from: left / (many + 1), gap: gap + left / (many + 1) }
  }
}
export function packingOf({ style }: LayoutBox, inside: Pick<Area, 'w' | 'h'>): Packing {
  const x = packedIn(style['justify-content'], cameTo(style['grid-template-columns']), px(style['column-gap']), inside.w), y = packedIn(style['align-content'], cameTo(style['grid-template-rows']), px(style['row-gap']), inside.h)
  return { ...(x ? { x } : {}), ...(y ? { y } : {}) }
}

/** Where the tracks of one side begin and end, from the edge of what they fill. */
function linesOf(tracks: string | undefined, gap: number, from: number): readonly (readonly [number, number])[] {
  let at = from
  return cameTo(tracks).map(size => { const one = [at, at + size] as const; at += size + gap; return one })
}
export interface Lies { readonly column: number; readonly row: number; readonly across: number; readonly down: number }
/** The cells that something lies in, by where it lies. It can be smaller than its cell, but never begins before it or ends after it. */
export function liesIn(at: Area, { style }: LayoutBox, inside: { readonly x: number; readonly y: number }, { x: aside, y: down }: Packing): Lies {
  const SLACK = 1, one = (lines: readonly (readonly [number, number])[], from: number, to: number) => {
    const first = Math.max(0, lines.findLastIndex(([start]) => start <= from + SLACK)), last = lines.findIndex(([, end], i) => i >= first && end >= to - SLACK)
    return { first, many: Math.max(1, (last < 0 ? first : last) - first + 1) }
  }
  const x = one(linesOf(style['grid-template-columns'], aside?.gap ?? px(style['column-gap']), inside.x + (aside?.from ?? 0)), at.x, at.x + at.w), y = one(linesOf(style['grid-template-rows'], down?.gap ?? px(style['row-gap']), inside.y + (down?.from ?? 0)), at.y, at.y + at.h)
  return { column: x.first, row: y.first, across: x.many, down: y.many }
}
