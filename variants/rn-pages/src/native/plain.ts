// Grids as rows and columns, for toolkits that have no grid. A grid comes apart
// at every line that runs all the way through it and through none of its cells.
// Columns that are as wide as what stands in them stay as wide as they came out,
// because rows of their own would not know of each other.
import { tenth } from './areas.ts'
import { type Along, type Cell, type End, FILLS, FILLS_FROM_CONTENT, type Free, type Grid, type Node, NOWHERE, PLAINLY, type Placed, type Row, type Size, type Stack, type Track } from './screen.ts'

/** Something that comes out a little different from the page. */
export type Say = (what: string, say: string) => void

const sum = (all: readonly number[]) => all.reduce((a, b) => a + b, 0)
const isShare = (track: Track): boolean => track.is === 'fill' && track.share > 0

/** The cells in groups that lie beside each other, from the first on. None reaches out of its group. */
function groupsOf(cells: readonly Cell[], from: 'column' | 'row', many: 'across' | 'down'): readonly (readonly Cell[])[] {
  const groups: Cell[][] = []
  let end = -Infinity
  for (const cell of cells.toSorted((a, b) => a[from] - b[from])) {
    if (cell[from] >= end) groups.push([cell])
    else groups.at(-1)!.push(cell)
    end = Math.max(end, cell[from] + cell[many])
  }
  return groups
}

const isLoose = (track: Track): boolean => track.is === 'hug' || (track.is === 'fill' && !track.share)
const isOneRow = ({ cells }: Grid): boolean => new Set(cells.map(cell => cell.row)).size < 2
/** Whether each of its columns is as wide as what stands in it, and stays as wide as that came out on this frame. */
export const staysIn = (grid: Grid): readonly boolean[] => grid.columns.map(track => !isOneRow(grid) && isLoose(track) && (track.is === 'hug' || grid.columns.some(isShare)))

/** The columns by sizes that are the same in every row. */
function settled(grid: Grid, say: Say): readonly Track[] {
  const { columns, came } = grid, hasShares = columns.some(isShare), stays = staysIn(grid)
  if (isOneRow(grid)) return columns.map(track => (track.is !== 'fill' || track.share ? track : hasShares ? { is: 'hug' } : FILLS_FROM_CONTENT))
  // One alone has all the room there is.
  if (columns.some(track => isLoose(track) && (track.is === 'hug' || columns.length > 1))) say('columns that are as wide as what stands in them', 'They stay as wide as they came out on this frame.')
  return columns.map((track, i) => (stays[i] ? { is: 'fixed', px: came[i] ?? 0 } : isLoose(track) ? { is: 'fill', share: came[i] ?? 1 } : track))
}

/** What some columns beside each other take of a row, with the room between them. */
function widthOf(tracks: readonly Track[], came: readonly number[], gap: number): Size {
  const [only, second] = tracks
  if (only && !second) return only
  const px = tenth(gap * (tracks.length - 1) + sum(tracks.map((track, i) => (track.is === 'fixed' ? track.px : isShare(track) ? 0 : came[i] ?? 0)))), share = sum(tracks.map(track => (track.is === 'fill' ? track.share : 0)))
  return share ? { is: 'fill', share, ...(px ? { from: px } : {}) } : { is: 'fixed', px }
}

/** In a row nothing gets a share before it has what it keeps free inside, and in a grid that is a part of its share. So one that keeps more than the others stands in a cell of its own. */
function evened(kids: readonly Node[]): readonly Node[] {
  const more = kids.map(({ width, pad }) => (width.is !== 'fill' || !width.share || typeof (width.from ?? 0) !== 'number' ? undefined : Math.max(0, pad.left + pad.right - ((width.from as number | undefined) ?? 0)) / width.share)), all = more.filter(n => n !== undefined)
  if (all.length < 2 || Math.max(...all) - Math.min(...all) < 0.1) return kids
  return kids.map((kid, i): Node => (more[i] ? { ...PLAINLY, ...(kid.at ? { at: kid.at } : {}), is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, width: kid.width, height: FILLS, kids: [{ ...kid, width: FILLS }] } : kid))
}

const alongOf = (across: Cell['y']): Along => (across === 'center' || across === 'end' ? across : 'start')
const endOf = (across: Cell['x']): End | 'stretch' => (across === 'baseline' ? 'start' : across)
/** A cell of its own around something, where that is not as wide as the cell. */
const boxed = ({ x, y, node }: Cell, width: Size): Node => {
  const { self, ...inside } = node
  return { ...PLAINLY, ...(node.at ? { at: node.at } : {}), is: 'column', gap: 0, along: alongOf(y), across: endOf(x), scrolls: false, width, height: FILLS, kids: [inside as Node] }
}
/** What stands in a cell, as a thing in a row. */
function placedIn(cell: Cell, width: Size): Node {
  const { x, y, node } = cell, { least, most, apart, pushes, ratio } = node
  const isAsWide = x === 'stretch' && node.width.is === 'fill' && least.width === undefined && most.width === undefined && !apart.left && !apart.right && !pushes.left && !pushes.right && ratio === undefined
  if (!isAsWide) return boxed(cell, width)
  const { self, ...rest } = node
  return { ...rest, width, ...(y === 'stretch' ? {} : { self: y }) } as Node
}
const blank = (width: Size): Node => ({ ...PLAINLY, is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, width, height: { is: 'hug' }, kids: [] })

/** Things in the same cells lie over each other. The highest of them says how high the cell is. */
function layered(cells: readonly Cell[]): Cell {
  const highest = cells.reduce((a, b) => ((b.node.at?.h ?? 0) > (a.node.at?.h ?? 0) ? b : a)), i = cells.indexOf(highest)
  const none = { px: 0 }, over = (cell: Cell): Free => ({ from: { top: none, right: none, bottom: none, left: none }, held: false, node: boxed(cell, FILLS) })
  const base = placedIn(highest, FILLS)
  return { ...highest, x: 'stretch', y: 'stretch', node: { ...base, under: [...cells.slice(0, i).map(over), ...base.under], over: [...base.over, ...cells.slice(i + 1).map(over)] } }
}
/** Cells around each other that no line goes between stand where they came to lie. */
function pinned(cells: readonly Cell[]): Cell {
  const areas = cells.flatMap(({ node: { at } }) => (at ? [at] : [])), x = Math.min(...areas.map(a => a.x)), y = Math.min(...areas.map(a => a.y)), h = Math.max(...areas.map(a => a.y + a.h)) - y, w = Math.max(...areas.map(a => a.x + a.w)) - x
  const free = ({ node }: Cell): Free => ({ from: { top: { px: tenth((node.at?.y ?? y) - y) }, left: { part: Math.round(((node.at?.x ?? x) - x) / w * 1e4) / 1e4 } }, held: false, node: { ...node, apart: NOWHERE, width: { is: 'part', of: Math.round((node.at?.w ?? w) / w * 1e4) / 1e4 }, height: { is: 'hug' } } })
  const [first] = cells as readonly [Cell, ...Cell[]]
  return { ...first, x: 'stretch', y: 'stretch', node: { ...blank(FILLS), height: { is: 'fixed', px: tenth(h) }, over: cells.map(free) } }
}

type Own = Omit<Stack, keyof Placed>
interface Rows extends Pick<Grid, 'gapX' | 'gapY'> { readonly rows: readonly Row[]; /** How high the ones that share came out, for a share of one. */ readonly unit: number }
/** How high some rows above each other are together, with the room between them. `isHigh` says that there is a height to give to them: to those that share it, or else to all that hug. */
function heightOf(rows: readonly Row[], { rows: all, gapY, unit }: Rows, isHigh: boolean): Pick<Placed, 'height' | 'least'> {
  const px = tenth(gapY * (rows.length - 1) + sum(rows.map(row => (row.is === 'fixed' ? row.px : row.is === 'fill' && !isHigh ? Math.max(row.share * unit, row.least ?? 0) : row.least ?? 0)))), share = sum(rows.map(row => (row.is === 'fill' ? row.share : 0)))
  if (rows.length && rows.every(row => row.is === 'fixed')) return { height: { is: 'fixed', px }, least: {} }
  return { height: !isHigh || (!share && all.some(row => row.is === 'fill')) ? { is: 'hug' } : share ? { is: 'fill', share, from: 'content' } : FILLS_FROM_CONTENT, least: rows.some(row => row.is !== 'hug' || row.least !== undefined) && px ? { height: px } : {} }
}
/** The cells of some columns, as rows above each other. */
function rowsOf(cells: readonly Cell[], first: number, tracks: readonly Track[], came: readonly number[], grid: Rows, isHigh: boolean, say: Say): Own {
  const rows = groupsOf(cells, 'row', 'down'), row = (group: readonly Cell[]): Own => {
    const kids: Node[] = []
    let at = first
    const upTo = (column: number) => { if (column > at) kids.push(blank(widthOf(tracks.slice(at - first, column - first), came.slice(at - first, column - first), grid.gapX))); at = column }
    for (const some of groupsOf(group, 'column', 'across')) {
      const from = Math.min(...some.map(c => c.column)), to = Math.max(...some.map(c => c.column + c.across)), here = tracks.slice(from - first, to - first), widths = came.slice(from - first, to - first), width = widthOf(here, widths, grid.gapX)
      upTo(from)
      at = to
      const [only, second] = some as readonly [Cell, ...Cell[]]
      if (!second) kids.push(placedIn(only, width))
      else if (some.length < cells.length) kids.push({ ...PLAINLY, width, height: FILLS, ...rowsOf(some, from, here, widths, grid, true, say) })
      else {
        const isSame = some.every(c => c.column === only.column && c.row === only.row && c.across === only.across && c.down === only.down)
        if (!isSame) say('cells around each other', 'No line goes between all of them, so each stands where it came to lie on this frame.')
        kids.push(placedIn(isSame ? layered(some) : pinned(some), width))
      }
    }
    upTo(first + tracks.length)
    return { is: 'row', gap: grid.gapX, along: 'start', across: 'stretch', scrolls: false, kids: evened(kids) }
  }
  /** By itself a row says nothing of its height where that is what stands in it, or what the grid has. */
  const highOf = (group: readonly Cell[]) => { const top = Math.min(...group.map(c => c.row)), high = heightOf(grid.rows.slice(top, Math.max(...group.map(c => c.row + c.down))), grid, isHigh); return { ...high, isSaid: high.height.is === 'fixed' || high.least.height !== undefined } }
  const [only, second] = rows
  if (only && !second && !highOf(only).isSaid) return row(only)
  return {
    is: 'column', gap: grid.gapY, along: 'start', across: 'stretch', scrolls: false,
    kids: rows.map((group): Node => {
      const inner = row(group), [kid, more] = inner.kids, { height, least, isSaid } = highOf(group)
      if (isSaid) return { ...PLAINLY, width: FILLS, height, least, ...inner }
      // One that reaches from the first column to the last needs no row around it.
      return kid && !more ? { ...kid, height: isHigh && kid.height.is === 'fill' ? height : kid.height.is === 'fill' ? { is: 'hug' } : kid.height } : { ...PLAINLY, width: FILLS, height, ...inner }
    }),
  }
}

export function ungridded(grid: Grid, say: Say): Stack {
  const { columns, came, rows = [], gapX, gapY, cells, ...placed } = grid, isHigh = grid.height.is !== 'hug' || grid.least.height !== undefined
  // The highest thing in a row that shares says how high each of them came out.
  const unit = Math.max(0, ...cells.map(({ row, down, node: { at } }) => { const one = rows[row]; return down === 1 && at && one?.is === 'fill' && one.share ? at.h / one.share : 0 }))
  if (unit && !isHigh) say('rows that are as high as the highest of them', 'They stay as high as they came out on this frame, or get higher one by one.')
  return { ...placed, ...rowsOf(cells, 0, settled(grid, say), came, { gapX, gapY, rows, unit }, isHigh, say) }
}
