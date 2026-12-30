// Writes the code of a screen in Jetpack Compose from its tree.
import type { Area } from '../../eyes/layout.ts'
import { call, type Code, fine, naming, number } from '../code.ts'
import { ungridded } from '../plain.ts'
import { type Across, BARE, type Cell, type Drawing, type Edges, type End, FILLS, type Free, type Grid, HUGS, isStack, NARROWEST, type Node, NOWHERE, type Row, type Screen, type Stack, type Track, type Type } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { dp, type Links, made, quoted, viewFor, worn } from './code.ts'
import { linksOf, scaleOf } from './looks.ts'
import { baseOf, heldTo, isEmpty, isFill, isHeaped, isHighSeen, isLoose, isPressed, isShared, kidsOf, paddingOf, type Place, roomIn, sizesOf, softIn } from './room.ts'
import type { Ink } from './theme.ts'
import { type Draw, writing } from './words.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly ink: Ink
  readonly face: (type: Type) => string
  readonly drawing: (drawing: Drawing) => string
  /** What paints the picture of that file. */
  readonly picture: (file: string) => string
  /** Whether every view tells where it came to lie, for a test. */
  readonly tells: boolean
}
/** `on` is what has to be around it, where it is only some of the things that stand there. */
export interface Part { readonly name: string; readonly on?: string; readonly code: Code }
/** `held` is what stays on the screen while the page moves, behind it and on it. */
export interface Written { readonly page: Draw; readonly parts: readonly Part[]; readonly held: { readonly under: Code; readonly over: Code } }

/** So many lines of one part are easier to read under a name of their own. */
const LONG = 40
/** Android has a limit for how long a function is, and people have one before that. */
const MANY = 240
const REST = 'Spacer(Modifier.weight(1f))', FLEX_REST = 'Spacer(Modifier.flex { grow(1f) })'
const ACROSS_ROW = { start: 'Top', center: 'CenterVertically', end: 'Bottom' } as const, ACROSS_COLUMN = { start: 'Start', center: 'CenterHorizontally', end: 'End' } as const
const ALONG = { start: 'Start', center: 'Center', end: 'End', between: 'SpaceBetween', around: 'SpaceAround', evenly: 'SpaceEvenly' } as const
const ACROSS_FLEX = { start: 'Start', center: 'Center', end: 'End', stretch: 'Stretch', baseline: 'Baseline' } as const
const X = { start: 'Start', center: 'Center', end: 'End' } as const, Y = { start: 'Top', center: 'Center', end: 'Bottom' } as const
const SIDES = [['left', 'start'], ['top', 'top'], ['right', 'end'], ['bottom', 'bottom']] as const

/** Where it came to lie, or how large it says it is. */
const areaOf = ({ at, width, height }: Node): Area | undefined => at ?? (width.is === 'fixed' && height.is === 'fixed' ? { x: 0, y: 0, w: width.px, h: height.px } : undefined)
const endOf = (at: Across): End => (at === 'center' || at === 'end' ? at : 'start')
const alongEnd = (along: Stack['along']): End => (along === 'center' || along === 'end' ? along : 'start')
const cornerOf = (x: End, y: End): string => `Alignment.${x === 'center' && y === 'center' ? 'Center' : Y[y] + X[x]}`
/** Where something stands across, with what its margins take. */
const pushedBy = (low: boolean | undefined, high: boolean | undefined, usual: End): End => (low && high ? 'center' : low ? 'end' : high ? 'start' : usual)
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

export function writeScreen({ frame, body, over, under }: Screen, { ink, face, drawing, picture, tells }: Names, missAt: (node: Node) => Miss): Written {
  const parts: Part[] = [], once = naming(), oncePart = naming(), { words, field } = writing({ ink, face, once }, missAt), narrow = NARROWEST / frame.width

  /** Things that stand beside each other in something, in several functions where they are many. */
  const together = (on: string, { called = '' }: Node, kids: readonly Code[]): Code => {
    if (kids.flat().length <= MANY) return kids.flat()
    const some: Code[] = []
    for (const kid of kids) { const last = some.at(-1); if (last && last.length + kid.length <= MANY / 2) some.splice(-1, 1, [...last, ...kid]); else some.push(kid) }
    return some.map(code => { const name = oncePart(`${viewFor(called) ?? 'Section'}Part`); parts.push({ name, on, code }); return `${name}()` })
  }

  // -- Rows and columns --
  const spaced = ({ is, along, gap }: Pick<Stack, 'is' | 'along' | 'gap'>, hasRoom: boolean): string | undefined => {
    const at = hasRoom ? along : 'start', end = alongEnd(at), to = is === 'row' ? ACROSS_COLUMN[end] : ACROSS_ROW[end], name = is === 'row' ? 'horizontalArrangement' : 'verticalArrangement'
    if (at === 'between') return `${name} = ${gap ? `between(${dp(gap)})` : 'Arrangement.SpaceBetween'}`
    if (at === 'around' || at === 'evenly') return `${name} = Arrangement.${ALONG[at]}`
    return gap ? `${name} = ${call('Arrangement.spacedBy', [dp(gap), end !== 'start' && `Alignment.${to}`])}` : end === 'start' ? undefined : `${name} = Arrangement.${is === 'column' && end === 'end' ? 'Bottom' : ALONG[end]}`
  }
  const rowOf = (row: Stack): Draw => {
    const { kids, across, width, least } = row, soft = softIn(row, frame.width), isFull = kids.some(kid => isFill(kid.width)), { room } = row.scrolls ? {} as Pick<Place, 'room'> : roomIn(row, narrow)
    let taken = 0
    const held = together('RowScope', row, kids.map(kid => {
      const { left, right } = isFull ? {} as Node['pushes'] : kid.pushes, place: Place = { in: 'row', across, hugs: false, ...(room ? { room: { ...room, w: room.w - taken, least: room.least - taken } } : {}) }
      taken += (kid.at?.w ?? 0) + kid.apart.left + kid.apart.right + row.gap
      return [...(left ? [REST] : []), ...viewOf(kid, place, kid === soft), ...(right ? [REST] : [])]
    }))
    return (links, on) => made('Row', [worn(links, on, ''), spaced(row, width.is !== 'hug' || least.width !== undefined), (across === 'center' || across === 'end') && `verticalAlignment = Alignment.${ACROSS_ROW[across]}`], held)
  }
  /** Things that give way to each other, or go on in the next line. */
  const flexOf = (row: Stack): Draw => {
    const { kids, gap, along, across, wraps } = row, isHigh = across !== 'stretch' || kids.some(kid => isFill(kid.height) && isHighSeen(kid)), isFull = kids.some(kid => isFill(kid.width))
    const config = [
      ...(wraps === undefined ? [] : ['wrap(FlexWrap.Wrap)']), ...(wraps !== undefined && wraps !== gap ? [`gap(row = ${dp(wraps)}, column = ${dp(gap)})`] : gap ? [`gap(${dp(gap)})`] : []),
      ...(along === 'start' ? [] : [`justifyContent(FlexJustifyContent.${ALONG[along]})`]), ...(across === 'start' || !isHigh ? [] : [`alignItems(FlexAlignItems.${ACROSS_FLEX[across]})`]),
    ]
    const held = together('FlexBoxScope', row, kids.map(kid => { const { left, right } = isFull ? {} as Node['pushes'] : kid.pushes; return [...(left ? [FLEX_REST] : []), ...viewOf(kid, { in: 'flex', across: isHigh ? across : 'start', hugs: false }), ...(right ? [FLEX_REST] : [])] }))
    return (links, on) => made('FlexBox', [worn(links, on, ''), config.length > 0 && { head: 'config =', held: config }], held)
  }
  const columnOf = (column: Stack): Draw => {
    const { kids, gap, across, height, least } = column, hasRoom = height.is !== 'hug' || least.height !== undefined, isFlex = hasRoom && isHeaped(column), rest = isFlex ? FLEX_REST : REST, place: Place = { in: isFlex ? 'flex column' : 'column', across, hugs: !hasRoom, ...roomIn(column, narrow) }
    const held = together(isFlex ? 'FlexBoxScope' : 'ColumnScope', column, kids.map(kid => [...(hasRoom && kid.pushes.top ? [rest] : []), ...viewOf(kid, place), ...(hasRoom && kid.pushes.bottom ? [rest] : [])]))
    if (isFlex) return (links, on) => made('FlexBox', [worn(links, on, ''), { head: 'config =', held: ['direction(FlexDirection.Column)', ...(gap ? [`gap(${dp(gap)})`] : []), ...(across === 'center' || across === 'end' ? [`alignItems(FlexAlignItems.${ACROSS_FLEX[across]})`] : [])] }], held)
    return (links, on) => made('Column', [worn(links, on, ''), spaced(column, hasRoom), (across === 'center' || across === 'end') && `horizontalAlignment = Alignment.${ACROSS_COLUMN[across]}`], held)
  }
  /** One thing alone stands somewhere in what holds it. */
  const boxOf = (stack: Stack, kid: Node): Draw => {
    const { is, along, across, height, least } = stack, { self = across, pushes } = kid, isRow = is === 'row', isHug = height.is === 'hug'
    const x = pushedBy(pushes.left, pushes.right, isRow ? alongEnd(along) : endOf(self)), y = pushedBy(pushes.top, pushes.bottom, isRow ? endOf(self) : alongEnd(along)), corner = cornerOf(x, y)
    const held = viewOf({ ...kid, pushes: {} }, { in: 'box', across: 'start', hugs: isHug, ...roomIn(stack, narrow) }), isReached = isHug && least.height !== undefined && isFill(kid.height) && isFill(kid.width) && isHighSeen(kid)
    return (links, on) => made('Box', [worn(links, on, ''), corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`, isReached && 'propagateMinConstraints = true'], held)
  }
  const foldsOf = ({ kids: [title, ...rest], folds, gap, across }: Stack): Draw => {
    const place: Place = { in: 'column', across, hugs: true }, head = title ? viewOf(title, { ...place, in: 'box' }) : [], held = rest.flatMap(kid => viewOf(kid, place))
    return (links, on) => made('Folds', [{ head: 'title =', held: head }, worn(links, on), folds === 'open' && 'isOpen = true', gap !== 0 && `gap = ${dp(gap)}`], held)
  }
  const stackOf = (stack: Stack): Draw => {
    const [only, second] = stack.kids
    if (stack.folds) return foldsOf(stack)
    if (!only) return (links, on) => made('Spacer', [worn(links, on, '') ?? 'Modifier'])
    if (!second && !stack.scrolls && stack.wraps === undefined) return boxOf(stack, only)
    return stack.is === 'column' ? columnOf(stack) : isShared(stack) ? flexOf(stack) : rowOf(stack)
  }

  // -- Grids --
  const isShare = (track: Track) => track.is === 'fill' && track.share > 0
  const gridOf = (grid: Grid): Draw => {
    const { came, height, least, gapX, gapY, cells } = grid, count = Math.max(0, ...cells.map(cell => cell.row + cell.down)), wide = grid.columns.length
    // Columns that no share says anything of take what is left together, on top of what stands in them.
    const loose = grid.columns.filter(track => track.is === 'fill' && !track.share).length, hasShare = grid.columns.some(isShare)
    if (!hasShare && loose > 1) missAt(grid)('columns that are as wide as what stands in them', 'They share the room as they did on this frame.', 'approximated')
    const columns = hasShare || !loose ? grid.columns : grid.columns.map((track, i): Track => (track.is === 'fill' ? { is: 'fill', share: came[i] ?? 1 } : track)), many = columns.filter(isShare).length > 1
    const share = (n: number, isMany: boolean) => (isMany ? `minmax(0.dp, ${number(n)}.fr)` : `${number(n)}.fr`)
    const column = (track: Track) => `column(${track.is === 'fixed' ? dp(track.px) : track.is === 'part' ? `${fine(track.of)}f` : isShare(track) && track.is === 'fill' ? share(track.share, many) : 'GridTrackSize.Auto'})`
    const row = (one: Row) => `row(${one.is === 'fixed' ? dp(one.px) : one.is === 'fill' && one.share ? share(one.share, false) : 'GridTrackSize.Auto'})`
    const isHigh = height.is !== 'hug' || least.height !== undefined
    if (isHigh && !grid.rows && count > 1) missAt(grid)('rows that take what is left on top of what stands in them', 'They share the height of the grid instead.', 'approximated')
    // Nothing here is a row that is never lower than something. What reaches from its top to its bottom is, or else something that nobody sees.
    const leastOf = ({ row, down }: Cell) => { const one = down === 1 ? grid.rows?.[row] : undefined; return one && one.is !== 'fixed' ? one.least : undefined }, holds = (cell: Cell) => cell.y === 'stretch' && cell.node.height.is !== 'fixed' && leastOf(cell) !== undefined
    const props = (grid.rows ?? []).flatMap((one, i) => (one.is === 'fixed' || one.least === undefined || cells.some(cell => cell.row === i && holds(cell)) ? [] : [`Spacer(Modifier.gridItem(row = ${i + 1}, column = 1).height(${dp(one.least)}))`]))
    const rows = grid.rows?.map(row) ?? (isHigh ? Array<string>(count).fill('row(1.fr)') : [])
    const gap = gapX === gapY ? (gapX ? [`gap(${dp(gapX)})`] : []) : gapX && gapY ? [`gap(row = ${dp(gapY)}, column = ${dp(gapX)})`] : gapX ? [`columnGap(${dp(gapX)})`] : [`rowGap(${dp(gapY)})`], config = [...again(columns.map(column)), ...again(rows), ...gap]
    // Things find their places by themselves where each takes the next.
    const isNext = !props.length && cells.every((cell, i) => cell.across === 1 && cell.down === 1 && cell.column === i % wide && cell.row === Math.floor(i / wide))
    const held = together('GridScope', grid, [...props.map(one => [one]), ...cells.map(cell => {
      const { x, y, node } = cell, own = reaching(cell), low = holds(cell) ? Math.max(own.least.height ?? 0, leastOf(cell) ?? 0) : undefined, corner = cornerOf(endOf(x), endOf(y)), { pushes } = node, isAt = corner !== 'Alignment.TopStart' && !pushes.left && !pushes.right
      if (y === 'baseline') missAt(node)('one line of words beside each other', 'In a grid with several rows each stands at the top of its row.', 'approximated')
      const at = call('gridItem', [...(isNext ? [] : [`row = ${cell.row + 1}`, `column = ${cell.column + 1}`]), cell.down > 1 && `rowSpan = ${cell.down}`, cell.across > 1 && `columnSpan = ${cell.across}`, isAt && `alignment = ${corner}`])
      return viewOf(low === undefined ? own : { ...own, least: { ...own.least, height: low } }, { in: 'grid', across: 'start', hugs: false }, false, at === 'gridItem()' ? [] : [`.${at}`])
    })])
    return (links, on) => made('Grid', [{ head: 'config =', held: config }, worn(links, on)], held)
  }
  /** What reaches to the ends of its cell says so. */
  const reaching = ({ x, y, node }: Cell): Node => ({ ...node, ...(x === 'stretch' && node.width.is === 'hug' ? { width: FILLS } : {}), ...(y === 'stretch' && node.height.is === 'hug' ? { height: FILLS } : {}) })
  /** Things above each other, or beside each other, need no grid. */
  const plainly = (grid: Grid): Node => {
    const { columns, cells, rows, ...placed } = grid, [cell, second] = cells, { came, gapX, gapY, ...rest } = placed
    if (cell && !second && columns.length === 1 && !rows) return { ...rest, is: 'column', gap: 0, along: endOf(cell.y), across: cell.x, scrolls: false, kids: [reaching(cell)] }
    return columns.length === 1 || cells.every(one => one.row === cells[0]!.row && one.down === cells[0]!.down) ? ungridded(grid, (what, say) => missAt(grid)(what, say, 'approximated')) : grid
  }

  // -- What stands freely --
  const freeOf = ({ from, node }: Free, edges: Edges = {}): Code => {
    const { width, height, least, most, pushes } = node, given: string[] = [], parts: string[] = [], edge = (side: keyof Edges) => edges[side]?.width ?? 0
    const isPart = width.is === 'part' || height.is === 'part' || SIDES.some(([side]) => { const at = from[side]; return at && 'part' in at })
    for (const [side, name] of SIDES) {
      const at = from[side]
      if (!at) continue
      // A part of a side is one of the room inside the edges.
      const part = 'part' in at ? at.part : 0, px = 'px' in at ? at.px - (isPart ? edge(side) : 0) : 0
      if (part) parts.push(`${name} = ${fine(part)}f`)
      if (px || !part) given.push(`${name} = ${dp(px)}`)
    }
    const told = (name: 'width' | 'height') => {
      const size = node[name]
      // Between two sides it is that by itself.
      if (size.is === 'fill' && !(name === 'width' ? from.left && from.right : from.top && from.bottom)) parts.push(`${name} = 1f`)
      if (size.is === 'part') parts.push(`${name} = ${fine(size.of)}f`)
      if (size.is === 'fixed' || (size.is === 'part' && size.and)) given.push(`${name} = ${dp(size.is === 'fixed' ? heldTo(node, name, size.px) : size.and!)}`)
    }
    told('width')
    told('height')
    const own = (limits: Node['least']): Node['least'] => ({ ...(width.is !== 'fixed' && limits.width !== undefined ? { width: limits.width } : {}), ...(height.is !== 'fixed' && limits.height !== undefined ? { height: limits.height } : {}) })
    const at = areaOf(node), whole: Node = { ...node, ...(at ? { at } : {}), width: width.is === 'hug' ? width : FILLS, height: height.is === 'hug' ? height : FILLS, least: own(least), most: own(most) }
    // Something that has a limit takes no more than that of the room it is given.
    const isLimited = (['width', 'height'] as const).some(name => node[name].is !== 'hug' && (whole.least[name] ?? whole.most[name]) !== undefined), corner = cornerOf(pushedBy(pushes.left, pushes.right, from.left ? 'start' : 'end'), pushedBy(pushes.top, pushes.bottom, from.top ? 'start' : 'end'))
    const held = isLimited ? made('Box', [corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`], viewOf(whole, { in: 'box', across: 'start', hugs: height.is === 'hug' })) : viewOf(whole, { in: 'free', across: 'start', hugs: false })
    return made('Pinned', [...given, parts.length > 0 && `parts = Parts(${parts.join(', ')})`, worn(isPart ? paddingOf({ top: edge('top'), right: edge('right'), bottom: edge('bottom'), left: edge('left') }) : [])], held)
  }

  /** What it is for whoever does not see it. */
  const saidBy = ({ is, means: { heading, label, whole, done, silent } }: Node): Links => {
    // A picture is called something where it is made, and one that has no name says nothing.
    const isShown = is === 'picture' || is === 'drawing', holds = is === 'row' || is === 'column' || is === 'grid'
    if (silent) return isShown ? [] : ['.clearAndSetSemantics {}']
    const all = [...(heading === undefined ? [] : ['heading()']), ...(label === undefined || isShown || is === 'field' ? [] : [`contentDescription = ${quoted(label)}`]), ...(done === undefined ? [] : [`progressBarRangeInfo = ProgressBarRangeInfo(${fine(done)}f, 0f..1f)`])]
    return all.length ? [`.${whole ? 'clearAndSetSemantics' : holds && heading !== undefined ? 'semantics(mergeDescendants = true)' : 'semantics'} { ${all.join('; ')} }`] : []
  }
  /** What tells the row, the column or the grid around it how to set it. */
  const placedBy = (node: Node, { in: way, across, hugs }: Place, isSoft: boolean): Links => {
    const { width, height, self, pushes } = node, at = self ?? across
    if (way === 'row') return [
      ...(isFill(width) ? [`.weight(${number(width.share)}f)`] : isSoft ? ['.weight(1f, fill = false)'] : []),
      ...(at === 'baseline' ? ['.alignByBaseline()'] : self !== undefined && at !== across && at !== 'stretch' ? [`.align(Alignment.${ACROSS_ROW[endOf(at)]})`] : []),
    ]
    if (way === 'column') {
      // What takes all of the width stands nowhere else.
      const x = isFill(width) && node.most.width === undefined ? endOf(across) : pushedBy(pushes.left, pushes.right, endOf(at))
      return [...(isFill(height) && !hugs ? [`.weight(${number(height.share)}f)`] : []), ...(x === endOf(across) ? [] : [`.align(Alignment.${ACROSS_COLUMN[x]})`])]
    }
    if (way === 'flex column') {
      const x = isFill(width) && node.most.width === undefined ? endOf(across) : pushedBy(pushes.left, pushes.right, endOf(at)), from = isFill(height) ? height.from ?? 0 : undefined
      const all = [...(isFill(height) ? [`grow(${number(height.share)}f)`] : []), ...(typeof from === 'number' ? [`basis(${dp(from + node.apart.top + node.apart.bottom)})`] : []), ...(x === endOf(across) ? [] : [`alignSelf(FlexAlignSelf.${ACROSS_FLEX[x]})`])]
      return all.length ? [`.flex { ${all.join('; ')} }`] : []
    }
    if (way !== 'flex') return []
    const base = baseOf(node), beside = node.apart.left + node.apart.right, isStiff = (width.is === 'fixed' && !width.gives) || (node.is === 'words' && node.straight)
    const all = [
      ...(isFill(width) ? [`grow(${number(width.share)}f)`, ...(typeof base === 'number' ? [`basis(${dp(base)})`] : base === 'content' ? [] : [`basis(${fine(base.of)}f)`])] : width.is === 'part' ? [`basis(${width.and || beside ? `(flexBoxMainAxisMaxPx * ${fine(width.of)}f).toDp() + ${dp((width.and ?? 0) + beside)}` : `${fine(width.of)}f`})`] : width.is === 'fixed' && width.gives ? [`basis(${dp(width.px + beside)})`] : []),
      ...(isStiff ? ['shrink(0f)'] : []),
      // One that has a height of its own is not made higher.
      ...(at !== across ? [`alignSelf(FlexAlignSelf.${ACROSS_FLEX[at]})`] : across === 'stretch' && !isFill(height) ? ['alignSelf(FlexAlignSelf.Start)'] : []),
    ]
    // A picture that is a part of the row is no wider than that, whatever its file has.
    return [...(all.length ? [`.flex { ${all.join('; ')} }`] : []), ...(width.is === 'part' && (node.is === 'picture' || node.is === 'drawing') ? ['.gives()'] : [])]
  }

  /** Something without what it wears and where it stands. */
  const drawOf = (node: Node): Draw => {
    switch (node.is) {
      case 'row': case 'column': return stackOf(node)
      case 'grid': return gridOf(node)
      // Words in a box that is higher than they are, or lower, stand where their author has them.
      case 'words': return node.down && (node.height.is !== 'hug' || node.least.height !== undefined) ? (links, on) => words(node)([...links, node.down === 'center' ? '.wrapContentHeight(unbounded = true)' : '.wrapContentHeight(Alignment.Bottom, unbounded = true)'], on) : words(node)
      case 'field': return field(node)
      case 'drawing': return (links, on) => made('Image', [`Drawings.${drawing(node)}`, says(node), worn(links, on)])
      case 'picture': return node.picture === undefined ? (links, on) => made('Spacer', [worn(links, on, '') ?? 'Modifier']) : (links, on) => made('Image', [picture(node.picture!), says(node), worn(links, on), node.fit !== 'contain' && `contentScale = ${scaleOf(node.fit)}`])
    }
  }
  const says = ({ means }: Node): string => (means.label === undefined || means.silent ? 'null' : quoted(means.label))

  /** Which of its sides nobody sees the end of, so that it does not matter how long they are. */
  const unseenIn = (node: Node, place: Place): readonly string[] => [...(isLoose(node, place) ? ['wide = false'] : []), ...(isFill(node.height) && !isHighSeen(node) ? ['high = false'] : [])]
  /** How large something is, how it looks, and what it is for. */
  const wearsOf = (node: Node, place: Place): Links => {
    const { look, over: above, mark } = node, isTapped = isPressed(node), isCovered = above.length > 0 || kidsOf(node).some(({ apart }) => Object.values(apart).some(n => n < 0))
    // A picture stays inside its own box by itself.
    const shown = (node.is === 'picture' || node.is === 'drawing') && !look.corners.some(Boolean) ? { ...look, cuts: false } : look
    return [
      ...sizesOf(node, place), ...(tells && mark !== undefined ? [`.${call('tells', [quoted(mark), ...unseenIn(node, place)])}`] : []), ...linksOf(shown, areaOf(node), { ink, picture }, { taps: isTapped, covered: isCovered }, missAt(node)),
      ...(isTapped ? ['.clickable(role = Role.Button) {}'] : []), ...saidBy(node), ...(isStack(node) && node.scrolls ? ['.horizontalScroll(rememberScrollState())'] : []),
    ]
  }
  /** Something with all that it wears. */
  function dressed(node: Node, place: Place): Draw {
    const { look, over: above, under: below, pad, height, width } = node, own = wearsOf(node, place)
    // Something with nothing in it is as large as what it keeps free, unless it has a size.
    const inside = isEmpty(node) && height.is === 'fixed' && width.is !== 'hug' ? [] : paddingOf(pad)
    if (!above.length && !below.length) { const plain = drawOf(node); return (links, on) => plain([...links, ...own, ...inside], on) }
    // What stands on it, or behind what it holds, changes nothing of how large it is.
    const bare = { ...node, look: BARE, over: [], under: [], means: {}, apart: NOWHERE, pushes: {} } as Node, free = (all: readonly Free[]) => all.flatMap(one => freeOf(one, look.edges))
    const inner = isEmpty(node) ? [] : drawOf(bare)(inside, 'Modifier'), held = [...free(below), ...inner, ...free(above)]
    return (links, on) => made('Box', [worn([...links, ...own, ...(inner.length ? [] : inside)], on, ''), inner.length > 0 && 'propagateMinConstraints = true'], held)
  }
  /** What a box holds that neither says nor shows anything, and holds that alone. */
  const aloneIn = (node: Node, { in: way, across }: Place): Node | undefined => {
    if (!isStack(node) || node.kids.length !== 1 || node.folds || node.scrolls || node.wraps !== undefined || !['column', 'row', 'box'].includes(way)) return undefined
    const kid = node.kids[0]!, { pushes } = kid, isRow = node.is === 'row', x = isRow ? alongEnd(node.along) : endOf(kid.self ?? node.across), y = isRow ? endOf(kid.self ?? node.across) : alongEnd(node.along)
    if (x !== 'start' || y !== 'start' || Object.values(pushes).some(Boolean)) return undefined
    return { ...kid, self: across, ...(isFill(kid.width) && node.width.is === 'hug' ? { width: HUGS } : {}), ...(isFill(kid.height) && node.height.is === 'hug' ? { height: HUGS } : {}) }
  }
  /** `outside` is what the grid around it says of it. */
  function viewOf(whole: Node, place: Place, isSoft = false, outside: Links = []): Code {
    const node = whole.is === 'grid' ? plainly(whole) : whole, outer = [...outside, ...placedBy(node, place, isSoft), ...paddingOf(node.apart)], alone = outer.length || node.over.length || node.under.length || wearsOf(node, place).length || paddingOf(node.pad).length ? undefined : aloneIn(node, place)
    if (alone) return viewOf(alone, place)
    const draw = dressed(node, place), code = draw(outer, 'Modifier')
    if (code.length <= LONG) return code
    const name = oncePart(viewFor(node.called ?? '') ?? 'Section')
    parts.push({ name, code: draw([], 'modifier') })
    return made(name, [worn(outer, 'Modifier', '')])
  }

  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).flatMap(one => freeOf(one)), behind = free(under, false), above = free(over, false)
  const root = body.is === 'grid' ? plainly(body) : body, { pushes, apart } = root, main = dressed(root, { in: 'box', across: 'start', hugs: true })
  // On a wider screen a page that is only so wide stands where its margins send it.
  const isNarrow = root.most.width !== undefined || root.width.is === 'fixed', corner = cornerOf(pushedBy(pushes.left, pushes.right, 'start'), 'start')
  const page: Draw = (links, on) => (behind.length || above.length || isNarrow ? made('Box', [worn(isNarrow ? [...links, '.fillMaxWidth()'] : links, on, ''), isNarrow && corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`], [...behind, ...main(paddingOf(apart), 'Modifier'), ...above]) : main([...links, ...paddingOf(apart)], on))
  return { page, parts, held: { under: free(under, true), over: free(over, true) } }
}
