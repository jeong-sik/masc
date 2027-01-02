// A grid of one column is a column, as most of those on a page are. One that is
// higher than what stands in it stays a grid: its rows share what is left on
// top of what they hold, and nothing in a column does that by itself.
import { type Across, type Cell, eitherWay, FILLS, type Grid, HUGS, leadOf, type Node, type Screen, type Stack, turned, withEach } from './screen.ts'

const isHigh = ({ height, least }: Node): boolean => height.is !== 'hug' || least.height !== undefined
/** Each of its cells is a row that is as high as what stands in it, and as wide as all of it. */
const isColumn = ({ width, columns: [only, more], rows, cells }: Grid): boolean =>
  only !== undefined && more === undefined && (only.is === 'fill' || (only.is === 'hug' && width.is === 'hug')) && rows === undefined && cells.length > 0 && new Set(cells.map(cell => cell.row)).size === cells.length && cells.every(cell => cell.row < cells.length && cell.down === 1)
const mostOf = (all: readonly Across[]): Across => [...Map.groupBy(all, across => across).values()].reduce((a, b) => (b.length > a.length ? b : a))[0]!
const acrossOf = ({ x }: Cell): Across => (x === 'baseline' ? 'start' : x)

/** What it is as a column that is as high as what stands in it, or as one that has `room` for the only thing in it. */
function columnOf({ columns, came, rows, gapX, gapY, cells, ...placed }: Grid, room: boolean): Stack {
  const across = mostOf(cells.map(acrossOf)), [first] = cells
  return {
    ...placed, is: 'column', gap: cells.length > 1 ? gapY : 0, along: room && (first?.y === 'center' || first?.y === 'end') ? first.y : 'start', across, scrolls: false,
    kids: cells.toSorted((a, b) => a.row - b.row).map((cell): Node => eitherWay(cell.node, one => {
      const { width, height, pushes, self, ...rest } = one, { top, bottom, ...aside } = pushes, own = acrossOf(cell)
      return { ...rest, width: own === 'stretch' && width.is === 'hug' ? FILLS : width, height: !room && height.is === 'fill' ? HUGS : height, pushes: room ? pushes : aside, ...(own === across ? {} : { self: own }) } as Node
    })),
  }
}

/** How high it is by itself, where only words, rows and columns have a say in that. */
function ownHeight(node: Node): number | undefined {
  const { height, least, pad, at } = node, each = (kids: readonly Node[]): readonly (number | undefined)[] => kids.map(kid => { const its = ownHeight(kid); return its === undefined ? its : its + kid.apart.top + kid.apart.bottom })
  const both = (all: readonly (number | undefined)[], of: (known: readonly number[]) => number): number | undefined => { const known = all.filter(one => one !== undefined); return known.length === all.length ? of(known) : undefined }
  if (height.is === 'fixed') return height.px
  const inside = node.is === 'words' ? node.rows * leadOf(node.runs) : node.is === 'row' && node.wraps === undefined ? both(each(node.kids), all => Math.max(0, ...all)) : node.is === 'column' ? both(each(node.kids), all => all.reduce((a, b) => a + b, node.gap * Math.max(0, all.length - 1))) : undefined
  return inside === undefined ? (height.is === 'hug' ? at?.h : undefined) : Math.max(least.height ?? 0, inside + pad.top + pad.bottom)
}

/** What stands in a column is as high as that says, so this goes from the outside in. A part of the design is the same view at all of its places, however high each of them is: `packs` hears of a grid in one that had more room than its rows need. */
export function columned(screen: Screen, packs: (grid: Grid) => void): Screen {
  const asColumn = (node: Node, isOfPart: boolean): Node => {
    if (node.is !== 'grid' || !isColumn(node)) return node
    if (!isHigh(node)) return columnOf(node, false)
    if (node.cells.length === 1) return columnOf(node, true)
    if (!isOfPart) return node
    const made = columnOf(node, false), own = ownHeight({ ...made, height: HUGS })
    if (own !== undefined && node.at && node.at.h > own + 1.5) packs(node)
    return made
  }
  const inPart = (node: Node): Node => withEach(asColumn(node, true), inPart), turn = (node: Node): Node => (node.use ? inPart(node) : withEach(asColumn(node, false), turn))
  return turned(screen, turn)
}
