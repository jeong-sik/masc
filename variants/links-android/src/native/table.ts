// A table, which is a grid whose rows wear something too.
import type { LayoutBox } from '../eyes/layout.ts'
import { around, tenth, within } from './areas.ts'
import type { PictureAt } from './grounds.ts'
import { edgesOf, lookOf } from './looks.ts'
import { type Cell, type Edge, EMPTY, type End, FILLS, HUGS, type Inner, type Node, ownOf, PLAINLY } from './screen.ts'
import { FLOW, type Place, sizeOf } from './sizes.ts'
import { displayOf, isWords, type Kid } from './words.ts'

/** How everything in it is read. */
interface Reads { readonly nodeOf: (box: LayoutBox, place: Place) => Node; readonly pictureAt: PictureAt }
/** A table is a grid whose columns are as wide as what stands in all its rows makes them, so they are told by the shares that they came to. */
export function tableOf(box: LayoutBox, { nodeOf, pictureAt }: Reads): Inner {
  // Rows and groups of them have edges only where those of all cells are drawn as one. The edge of a group is that of its first row, or of its last.
  const isOne = box.style['border-collapse'] === 'collapse', edgeOf = (one: LayoutBox, side: 'top' | 'bottom') => (isOne ? edgesOf(one.style)[side] : undefined)
  const rowsOf = (kids: readonly Kid[]): readonly { readonly row: LayoutBox; readonly behind: readonly LayoutBox[]; readonly top: Edge | undefined; readonly bottom: Edge | undefined }[] => kids.flatMap(kid => {
    if (isWords(kid)) return []
    const top = edgeOf(kid, 'top'), bottom = edgeOf(kid, 'bottom')
    if (displayOf(kid) === 'table-row') return [{ row: kid, behind: [kid], top, bottom }]
    const held = /^table-.*group$/.test(displayOf(kid)) ? rowsOf(kid.kids) : []
    return held.map((one, i) => ({ ...one, behind: [...one.behind, kid], top: one.top ?? (i ? undefined : top), bottom: one.bottom ?? (i < held.length - 1 ? undefined : bottom) }))
  })
  const rows = rowsOf(box.kids), all = rows.flatMap(({ row, behind }, r) => row.kids.flatMap(kid => (isWords(kid) || displayOf(kid) !== 'table-cell' || !kid.at ? [] : [{ cell: kid, at: kid.at, behind, r }])))
  const starts = [...new Set(all.map(({ at }) => Math.round(at.x)))].toSorted((a, b) => a - b), right = Math.max(...all.map(({ at }) => at.x + at.w)), first = all[0]
  const beside = first && all.find(({ r, at }) => r === first.r && at.x > first.at.x), below = first && all.find(({ r, at }) => r > first.r && at.x < first.at.x + first.at.w), gapX = first && beside ? Math.max(0, tenth(beside.at.x - first.at.x - first.at.w)) : 0
  const cells = all.map(({ cell, at, behind, r }): Cell => {
    const node = nodeOf(cell, { among: 'grid', x: 'stretch', y: 'stretch' }), sits: End = cell.style['vertical-align'] === 'top' || cell.style['vertical-align'] === 'baseline' || cell.style['vertical-align'] === undefined ? 'start' : cell.style['vertical-align'] === 'bottom' ? 'end' : 'center'
    const column = starts.findIndex(x => Math.abs(x - at.x) <= 1), across = Math.max(1, starts.filter(x => x > at.x + 1 && x < at.x + at.w - 1).length + 1), down = Number(cell.attributes['rowspan'] ?? 1) || 1
    // A row has no box in a grid, so its cells wear what it does.
    const looks = behind.map(one => lookOf(one, one.at ?? at, pictureAt, () => undefined).look), top = rows[r]!.top, bottom = (rows[r + down - 1] ?? rows[r]!).bottom
    const look = { ...node.look, ground: [...node.look.ground, ...looks.flatMap(l => l.ground)], edges: { ...(top ? { top } : {}), ...(bottom ? { bottom } : {}), ...node.look.edges } }
    const least = node.height.is === 'fixed' ? { ...node.least, height: node.height.px } : node.least, sized = { ...node, look, least, width: FILLS, height: FILLS }
    const isAlone = node.is === 'column' || sits === 'start'
    return { column, row: r, across, down, x: 'stretch', y: 'stretch', node: node.is === 'column' ? { ...sized, ...ownOf(node), along: sits } as Node : isAlone ? sized : { ...sized, ...EMPTY, along: sits, kids: [{ ...PLAINLY, ...(cell.at ? { at: within(cell.at, node.pad) } : {}), width: FILLS, height: HUGS, ...ownOf(node) } as Node] } }
  })
  // A column stays as wide as itself or one of its cells asked to be, where it came out so.
  const columnsOf = (kids: readonly Kid[]): readonly LayoutBox[] => kids.flatMap(kid => (isWords(kid) ? [] : displayOf(kid) === 'table-column' ? Array.from({ length: Number(kid.attributes['span'] ?? 1) || 1 }, () => kid) : displayOf(kid) === 'table-column-group' ? columnsOf(kid.kids) : []))
  const cols = columnsOf(box.kids), wants = (one: LayoutBox | undefined, w: number) => { const size = one && sizeOf(one, 'width', FLOW, () => undefined); return size?.is === 'fixed' && Math.abs(size.px - w) <= 1 }
  const widths = starts.map((x, i) => { const w = tenth((starts[i + 1] ?? right + gapX) - x - gapX); return { w, asked: wants(cols[i], w) || all.some(({ cell, at }) => Math.abs(at.x - x) <= 1 && wants(cell, w)) } }), isOpen = widths.some(one => !one.asked)
  const grid: Inner = { is: 'grid', columns: widths.map(({ w, asked }) => (asked && isOpen ? { is: 'fixed', px: w } : { is: 'fill', share: w })), came: widths.map(({ w }) => w), gapX, gapY: first && below ? Math.max(0, tenth(below.at.y - first.at.y - first.at.h)) : 0, cells }
  const captions = box.kids.flatMap(kid => (!isWords(kid) && displayOf(kid) === 'table-caption' ? [nodeOf(kid, FLOW)] : [])), at = around(all.map(({ at }) => at))
  return captions.length ? { ...EMPTY, kids: [...captions, { ...PLAINLY, ...(at ? { at } : {}), width: FILLS, height: HUGS, ...grid }] } : grid
}
