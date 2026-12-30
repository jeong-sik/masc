// The columns of a grid, and the cell that each thing in it came to lie in.
import type { Area, LayoutBox } from '../eyes/layout.ts'
import type { Grid, Track } from './screen.ts'
import { listed, px } from './styles.ts'

const trackOf = (value: string, came: number): Track => {
  const [, most] = /^minmax\((.*)\)$/s.exec(value) ? listed(value.slice('minmax('.length, -1)) : [undefined, value], is = most ?? value
  if (is.endsWith('fr')) return { is: 'fill', share: px(is) }
  if (/^[\d.]+px$/.test(is)) return { is: 'fixed', px: px(is) }
  if (is.endsWith('%')) return { is: 'part', of: px(is) / 100 }
  if (/^(auto|min-content|max-content|fit-content.*)$/.test(is)) return is === 'auto' ? { is: 'fill', share: 0, from: 'content' } : { is: 'hug' }
  return { is: 'fixed', px: came }
}
const NAMES = /\[[^\]]*\]/g
/** The columns as they were asked for. A grid that makes as many as there is room for has as many as it came to. */
export function tracksOf({ style, asked }: LayoutBox): Pick<Grid, 'columns' | 'came'> {
  const came = (style['grid-template-columns'] ?? '').replace(NAMES, ' ').match(/[\d.]+(?=px)/g)?.map(Number) ?? []
  const said = listed((asked['grid-template-columns'] ?? '').replace(NAMES, ' ').replace(/\s+/g, ' ').trim(), ' ').flatMap(one => {
    const [, times, of = ''] = /^repeat\(\s*([^,]+),(.*)\)$/s.exec(one) ?? []
    if (times === undefined) return [one]
    const each = listed(of.trim(), ' ')
    return /^\d+$/.test(times) ? Array.from({ length: Number(times) }, () => each).flat() : Array.from({ length: Math.max(1, Math.round(came.length / each.length)) }, () => each).flat()
  })
  // Columns that nobody asked for hold what found no other, and share what is left.
  const tracks = came.map((w, i): Track => (said[i] === undefined ? { is: 'fill', share: 0, from: 'content' } : trackOf(said[i], w)))
  // One that holds something wide does not get smaller than that, and then the shares are not what was asked for.
  const each = tracks.flatMap((t, i) => (t.is === 'fill' && t.share ? [came[i]! / t.share] : []))
  return { came, columns: Math.max(...each) - Math.min(...each) > 1 ? tracks.map((t, i) => (t.is === 'fill' && t.share ? { is: 'fill', share: came[i]! } : t)) : tracks }
}

/** Where the tracks of one side begin and end, from the edge of what they fill. */
function linesOf(tracks: string | undefined, gap: number, from: number): readonly (readonly [number, number])[] {
  let at = from
  return (tracks ?? '').replace(NAMES, ' ').match(/[\d.]+(?=px)/g)?.map(Number).map(size => { const one = [at, at + size] as const; at += size + gap; return one }) ?? []
}
export interface Lies { readonly column: number; readonly row: number; readonly across: number; readonly down: number }
/** The cells that something lies in, by where it lies. It can be smaller than its cell, but never begins before it or ends after it. */
export function liesIn(at: Area, box: LayoutBox, inside: { readonly x: number; readonly y: number }, gaps: { readonly x: number; readonly y: number }): Lies {
  const SLACK = 1, one = (lines: readonly (readonly [number, number])[], from: number, to: number) => {
    const first = Math.max(0, lines.findLastIndex(([start]) => start <= from + SLACK)), last = lines.findIndex(([, end], i) => i >= first && end >= to - SLACK)
    return { first, many: Math.max(1, (last < 0 ? first : last) - first + 1) }
  }
  const x = one(linesOf(box.style['grid-template-columns'], gaps.x, inside.x), at.x, at.x + at.w), y = one(linesOf(box.style['grid-template-rows'], gaps.y, inside.y), at.y, at.y + at.h)
  return { column: x.first, row: y.first, across: x.many, down: y.many }
}
