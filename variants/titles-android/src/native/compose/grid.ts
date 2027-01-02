// A grid in the words of Compose, whose tracks are not all that a browser has.
import { call, type Code, fine, number } from '../code.ts'
import { endOf } from '../ends.ts'
import { ungridded } from '../plain.ts'
import { type Cell, eitherWay, FILLS, type Grid, type Node, type Row, type Track } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { dp, type Links } from './code.ts'
import { cornerOf } from './ends.ts'

/** Lines that come more than twice are written once. */
function again(lines: readonly string[]): string[] {
  const all: string[] = []
  for (let i = 0; i < lines.length;) {
    const other = lines.slice(i).findIndex(one => one !== lines[i]), n = other < 0 ? lines.length - i : other
    all.push(...(n > 2 ? [`repeat(${n}) { ${lines[i]} }`] : lines.slice(i, i + n)))
    i += n
  }
  return all
}

const isShare = (track: Track) => track.is === 'fill' && track.share > 0
/** What reaches to the ends of its cell says so. */
const reaching = ({ x, y, node }: Cell): Node => eitherWay(node, one => ({ ...one, ...(x === 'stretch' && one.width.is === 'hug' ? { width: FILLS } : {}), ...(y === 'stretch' && one.height.is === 'hug' ? { height: FILLS } : {}) }))
/** What a grid says of its tracks, what holds a row open that is never lower than something, and what stands in it, with what says where. */
export interface Gridded { readonly config: Code; readonly props: Code; readonly cells: readonly { readonly node: Node; readonly at: Links }[] }
export function griddedIn(grid: Grid, missAt: (node: Node) => Miss): Gridded {
  const { came, height, least, gapX, gapY, cells } = grid, count = Math.max(0, ...cells.map(cell => cell.row + cell.down)), wide = grid.columns.length
  // Columns that no share says anything of take what is left together, on top of what stands in them.
  const loose = grid.columns.filter(track => track.is === 'fill' && !track.share).length, hasShare = grid.columns.some(isShare)
  if (!hasShare && loose > 1) missAt(grid)('columns that are as wide as what stands in them', 'They share the room as they did on this frame.', 'approximated')
  const columns = hasShare || !loose ? grid.columns : grid.columns.map((track, i): Track => (track.is === 'fill' ? { is: 'fill', share: came[i] ?? 1 } : track))
  // `1.fr` alone is never narrower than what stands in the column. Here a share is what is left, whatever stands in it.
  const column = (track: Track) => `column(${track.is === 'fixed' ? dp(track.px) : track.is === 'part' ? `${fine(track.of)}f` : track.is === 'fill' && track.share ? `minmax(0.dp, ${number(track.share)}.fr)` : 'GridTrackSize.Auto'})`
  const row = (one: Row) => `row(${one.is === 'fixed' ? dp(one.px) : one.is === 'fill' && one.share ? `${number(one.share)}.fr` : 'GridTrackSize.Auto'})`
  const isHigh = height.is !== 'hug' || least.height !== undefined
  if (!isHigh && (grid.rows ?? []).filter(isShare).length > 1) missAt(grid)('rows that are as high as each other', 'Each is as high as what stands in it.', 'approximated')
  if (isHigh && !grid.rows && count > 1) missAt(grid)('rows that take what is left on top of what stands in them', 'They share the height of the grid instead.', 'approximated')
  // Nothing here is a row that is never lower than something. What reaches from its top to its bottom is, or else something that nobody sees.
  const leastOf = ({ row, down }: Cell) => { const one = down === 1 ? grid.rows?.[row] : undefined; return one && one.is !== 'fixed' ? one.least : undefined }, holds = (cell: Cell) => cell.y === 'stretch' && cell.node.height.is !== 'fixed' && leastOf(cell) !== undefined
  const props = (grid.rows ?? []).flatMap((one, i) => (one.is === 'fixed' || one.least === undefined || cells.some(cell => cell.row === i && holds(cell)) ? [] : [`Spacer(Modifier.gridItem(row = ${i + 1}, column = 1).height(${dp(one.least)}))`]))
  const rows = grid.rows?.map(row) ?? (isHigh ? Array<string>(count).fill('row(1.fr)') : [])
  const gap = gapX === gapY ? (gapX ? [`gap(${dp(gapX)})`] : []) : gapX && gapY ? [`gap(row = ${dp(gapY)}, column = ${dp(gapX)})`] : gapX ? [`columnGap(${dp(gapX)})`] : [`rowGap(${dp(gapY)})`], config = [...again(columns.map(column)), ...again(rows), ...gap]
  // Things find their places by themselves where each takes the next.
  const isNext = !props.length && cells.every((cell, i) => cell.across === 1 && cell.down === 1 && cell.column === i % wide && cell.row === Math.floor(i / wide))
  return {
    config, props,
    cells: cells.map(cell => {
      const { x, y, node } = cell, own = reaching(cell), low = holds(cell) ? Math.max(own.least.height ?? 0, leastOf(cell) ?? 0) : undefined, corner = cornerOf(endOf(x), endOf(y)), { pushes } = node, isAt = corner !== 'Alignment.TopStart' && !pushes.left && !pushes.right
      if (y === 'baseline') missAt(node)('one line of words beside each other', 'In a grid with several rows each stands at the top of its row.', 'approximated')
      const at = call('gridItem', [...(isNext ? [] : [`row = ${cell.row + 1}`, `column = ${cell.column + 1}`]), cell.down > 1 && `rowSpan = ${cell.down}`, cell.across > 1 && `columnSpan = ${cell.across}`, isAt && `alignment = ${corner}`])
      // A grid makes the columns that something lies across as wide as its words on one line.
      const widens = cell.across > 1 && columns.slice(cell.column, cell.column + cell.across).some(isShare)
      return { node: low === undefined ? own : eitherWay(own, one => ({ ...one, least: { ...one.least, height: low } })), at: [...(at === 'gridItem()' ? [] : [`.${at}`]), ...(widens ? ['.gives()'] : [])] }
    }),
  }
}

/** Things above each other, or beside each other, need no grid. */
export function plainly(grid: Grid, missAt: (node: Node) => Miss): Node {
  const { columns, cells, rows, ...placed } = grid, [cell, second] = cells, { came, gapX, gapY, ...rest } = placed
  if (cell && !second && columns.length === 1 && !rows) return { ...rest, is: 'column', gap: 0, along: endOf(cell.y), across: cell.x, scrolls: false, kids: [reaching(cell)] }
  return columns.length === 1 || cells.every(one => one.row === cells[0]!.row && one.down === cells[0]!.down) ? ungridded(grid, (what, say) => missAt(grid)(what, say, 'approximated')) : grid
}
