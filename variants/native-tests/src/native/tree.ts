// Reads the boxes of a page as a tree of rows, columns and grids.
import type { Hex } from '../colour.ts'
import type { Area, LayoutBox, Words as Said } from '../eyes/layout.ts'
import type { Frame } from '../eyes/look.ts'
import type { Loss } from '../loss.ts'
import { folded } from './fold.ts'
import { liesIn, tracksOf } from './grid.ts'
import type { PictureAt } from './grounds.ts'
import { edgesOf, fitOf, lookOf, UNSAID_OF_WORDS } from './looks.ts'
import { type Along, type Cell, type Edge, type End, type Field, type FieldKind, FILLS, type Free, HUGS, leadOf, type Means, NARROWEST, type Node, NOWHERE, type Placed, PLAINLY, type Run, type Screen, type Sides, type Stack } from './screen.ts'
import { acrossOf, alongOf, boundsOf, insetsOf, padOf, type Place, ratioOf, sitsIn, sizeOf } from './sizes.ts'
import { colourOf, edgeWidths, type Miss, px } from './styles.ts'
import { alignOf, displayOf, isFree, isInline, isSized, isWords, type Piece, piecesOf, tidied, typeOf } from './words.ts'

export const SCREEN_JSON = 'screen.json'
export interface Given { readonly frame: Frame; readonly pictureAt: PictureAt }

type Kid = LayoutBox | Said
type Own<N> = N extends Node ? Omit<N, keyof Placed> : never
/** What a kind of node has beside what all of them have. */
type Inner = Own<Node>
interface Holder { readonly at: Area; readonly edges: Sides; readonly hung: { readonly z: number; readonly order: number; readonly free: Free }[] }

const FLOW: Place = { among: 'flow', x: 'stretch', y: 'start' }, LINE: Place = { among: 'line', x: 'start', y: 'baseline' }, FREE: Place = { among: 'free', x: 'start', y: 'start' }
const EMPTY: Own<Stack> = { is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, kids: [] }

/** What a node has beside what all of them have. */
const ownOf = (node: Node): Inner => { const { mark, called, at, width, height, least, most, ratio, apart, pushes, self, look, pad, means, over, under, ...own } = node; return own }
const tenth = (n: number) => Math.round(n * 10) / 10
const isBlank = (kid: Kid): boolean => isWords(kid) && !kid.text.trim()
const middle = ({ y, h }: Area) => y + h / 2
const around = (all: readonly Area[]): Area | undefined => {
  if (!all.length) return undefined
  const x = Math.min(...all.map(a => a.x)), y = Math.min(...all.map(a => a.y))
  return { x, y, w: Math.max(...all.map(a => a.x + a.w)) - x, h: Math.max(...all.map(a => a.y + a.h)) - y }
}
const within = ({ x, y, w, h }: Area, { top, right, bottom, left }: Sides): Area => ({ x: tenth(x + left), y: tenth(y + top), w: tenth(w - left - right), h: tenth(h - top - bottom) })
const flipped = (along: Along): Along => (along === 'start' ? 'end' : along === 'end' ? 'start' : along)
/** The room that a block keeps below itself. That of the last one in it goes through its end, where nothing stands between them. */
function roomBelow({ style, asked, kids }: LayoutBox): number {
  const last = asked['height'] === undefined && !px(style['padding-bottom']) && !px(style['border-bottom-width']) && displayOf({ style } as LayoutBox) === 'block' ? lifted(kids).findLast(kid => !isBlank(kid) && (isWords(kid) || !isFree(kid))) : undefined
  return Math.max(px(style['margin-bottom']), last && !isWords(last) && !isInline(last) ? roomBelow(last) : 0)
}
/** One that has no box of its own gives its place to what it holds. */
const lifted = (kids: readonly Kid[]): readonly Kid[] => kids.flatMap(kid => (isWords(kid) || displayOf(kid) !== 'contents' ? [kid] : lifted(kid.kids)))
/** It holds what is taken out of the row or the column inside it. The point before a thing of a list hangs at that thing. */
const isHolder = ({ style, kids }: LayoutBox): boolean => ['position', 'transform', 'rotate', 'scale', 'translate', 'filter', 'backdrop-filter'].some(p => style[p] !== undefined) || kids.some(kid => !isWords(kid) && kid.tag === '::marker')
/** It is there for those who do not see the page, or for the page to know something. */
const isUnseen = ({ style, at }: LayoutBox): boolean => isFree({ style } as LayoutBox) && ((at !== undefined && at.w <= 1 && at.h <= 1) || Number(style['opacity'] ?? 1) === 0 || style['visibility'] !== undefined)

function meansOf({ tag, attributes, drawing }: LayoutBox): Means {
  const role = attributes['role'], level = role === 'heading' ? Number(attributes['aria-level'] ?? 2) : Number(/^h([1-6])$/.exec(tag)?.[1] ?? 0), title = drawing && /<title[^>]*>([^<]*)</.exec(drawing)?.[1]
  const label = attributes['aria-label'] ?? (attributes['alt'] || undefined) ?? title, isButton = tag === 'button' || role === 'button' || (tag === 'input' && /^(submit|button|reset)$/.test(attributes['type'] ?? ''))
  return {
    ...(level ? { heading: level } : {}), ...(isButton ? { button: true } : {}), ...(tag === 'a' && attributes['href'] !== undefined ? { link: attributes['href'] } : {}), ...(label ? { label } : {}),
    ...(attributes['aria-hidden'] === 'true' || attributes['alt'] === '' || (isSized({ tag }) && drawing && !label) ? { silent: true } : {}),
  }
}

const BALANCED = 'lines about as long as each other', FEW = 3
const KINDS: Readonly<Record<string, FieldKind>> = { checkbox: 'check', radio: 'one of', range: 'range', color: 'other', file: 'other', date: 'other', time: 'other' }

export function screenOf(root: LayoutBox, { frame, pictureAt }: Given): { readonly screen: Screen; readonly lost: readonly Loss[] } {
  const lost = new Map<string, Loss>(), order = new Map<LayoutBox, number>()
  const count = (box: LayoutBox): void => { order.set(box, order.size); for (const kid of box.kids) if (!isWords(kid)) count(kid) }
  count(root)
  const missAt = ({ mark, tag }: Pick<LayoutBox, 'mark' | 'tag'>): Miss => (what, say, outcome = 'dropped') => { const one = { in: SCREEN_JSON, what: `${mark ?? tag}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  /** What is told once for all the words that have it. */
  const unsaid = new Map<string, readonly string[]>()
  const page: Holder = { at: { x: 0, y: 0, w: frame.width, h: frame.height }, edges: NOWHERE, hung: [] }, holders: Holder[] = [page]

  const hang = (box: LayoutBox): void => {
    if (isUnseen(box)) { if (isSized(box)) missAt(box)('a control that nobody sees', 'The page hides it and shows its state by its styles. Only the state of this drawing is here.'); return }
    const held = box.style['position'] === 'fixed', holder = held ? page : holders.at(-1)!
    holder.hung.push({ z: Number(box.style['z-index'] ?? 0) || 0, order: order.get(box) ?? 0, free: { from: insetsOf(box, holder), held, node: nodeOf(box, FREE) } })
  }
  /** Those that no other node will come to: what stands freely among its things, or inside a line of its words. */
  const hangIn = (kids: readonly Kid[]): void => { for (const kid of kids) if (!isWords(kid)) { if (isFree(kid)) hang(kid); else if (displayOf(kid) === 'inline' && !isSized(kid) || displayOf(kid) === 'contents') hangIn(kid.kids) } }
  const hungOf = (holder: Holder | undefined): Pick<Placed, 'over' | 'under'> => {
    const all = (holder?.hung ?? []).toSorted((a, b) => a.z - b.z || a.order - b.order)
    return { over: all.filter(h => h.z >= 0).map(h => h.free), under: all.filter(h => h.z < 0).map(h => h.free) }
  }

  // -- Words, and what stands in a line with them. --
  /** `isOver` is one long word that found no place to go on in the next line. */
  const wordsFrom = (runs: readonly Run[], { style, mark, tag }: LayoutBox, rows: number, wide: number, isOver = false): Inner => {
    for (const [property, what] of UNSAID_OF_WORDS) if (style[property] !== undefined) unsaid.set(what, [...(unsaid.get(what) ?? []), mark ?? tag])
    if (rows > 1 && style['text-wrap-style'] === 'balance') unsaid.set(BALANCED, [...(unsaid.get(BALANCED) ?? []), mark ?? tag])
    const clamp = Number(style['-webkit-line-clamp']), dots = style['text-overflow'] === 'ellipsis', straight = style['text-wrap-mode'] === 'nowrap'
    return { is: 'words', runs, align: alignOf(style), rows, wide: tenth(wide), straight: straight || isOver, byWord: style['word-break'] === 'keep-all', ...(clamp ? { mostRows: clamp } : straight && dots ? { mostRows: 1 } : {}) }
  }
  const rowsIn = (pieces: readonly Piece[], lead: number): number => {
    const said = pieces.flatMap(p => ('run' in p && p.at ? [p] : [])), area = around(said.map(p => p.at!)), one = said.find(p => p.rows === 1)?.at?.h ?? lead
    return said.length === 1 ? said[0]!.rows : area && lead ? Math.max(1, Math.round((area.h - one) / lead) + 1) : 1
  }
  /** `inside` is the room that the line has. */
  const lineOf = (kids: readonly Kid[], box: LayoutBox, inside: Area): Inner => {
    const { style } = box, miss = missAt(box), align = alignOf(style), first = piecesOf(kids, { style }, false, () => undefined), goesOn = rowsIn(first, typeOf(style, undefined).lead) > 1, pieces = piecesOf(kids, { style }, goesOn, miss)
    if (style['text-indent'] !== undefined) miss('a first line that begins further in', 'All of its lines begin at the same place.')
    if (!pieces.some(p => 'whole' in p)) {
      const runs = tidied(pieces.flatMap(p => ('run' in p ? [p.run] : [])))
      const rows = runs.length ? rowsIn(pieces, leadOf(runs)) : 0, wide = around(pieces.flatMap(p => ('run' in p && p.at ? [p.at] : [])))?.w ?? 0
      return runs.length ? wordsFrom(runs, box, rows, wide, rows === 1 && wide > inside.w + 0.5) : EMPTY
    }
    const nodes: Node[] = [], raises: number[] = []
    let some: Piece[] = [], last: Area | undefined
    const put = (node: Node, raised = 0) => {
      const at = node.at, level = at && last && at.y < last.y + last.h && at.y + at.h > last.y, left = !at ? 0 : level ? at.x - last!.x - last!.w : nodes.length || align !== 'start' ? 0 : at.x - inside.x
      nodes.push({ ...node, apart: { ...node.apart, left: tenth(left), right: 0 } })
      raises.push(raised)
      last = at ?? last
    }
    const say = () => {
      const runs = tidied(some.flatMap(p => ('run' in p ? [p.run] : []))), at = around(some.flatMap(p => ('run' in p && p.at ? [p.at] : [])))
      if (runs.length) put({ ...PLAINLY, ...(at ? { at } : {}), width: HUGS, height: HUGS, ...wordsFrom(runs, box, rowsIn(some, leadOf(runs)), at?.w ?? 0) })
      some = []
    }
    for (const piece of pieces) if ('run' in piece) some.push(piece); else { say(); put(nodeOf(piece.whole, LINE), piece.raised) }
    say()
    const placed = nodes.flatMap(n => (n.at ? [n.at] : [])), worded = nodes.filter(n => n.is === 'words'), rows = placed.reduce((n, at, i) => (i && at.y >= placed[i - 1]!.y + placed[i - 1]!.h - 1 ? n + 1 : n), 1)
    if (goesOn && nodes.length > 1) miss('words that go around something', 'What stands in their line stands beside all of them here.', 'approximated')
    const isLevel = placed.length > 1 && placed.every(at => Math.abs(middle(at) - middle(placed[0]!)) < 1.5)
    // On the line of the words each stands as far off it as it was set. Without words every thing stands where the line put it.
    const kept = isLevel ? nodes : worded.length ? nodes.map((n, i) => (Math.abs(raises[i]!) < 0.5 ? n : { ...n, look: { ...n.look, turn: { degrees: 0, scale: 1, x: 0, about: { x: 0.5, y: 0.5 }, ...n.look.turn, y: tenth((n.look.turn?.y ?? 0) - raises[i]!) } } })) : nodes.map((n, i) => (n.at && rows === 1 ? { ...n, apart: { ...n.apart, top: tenth(n.at.y - inside.y), bottom: i ? 0 : tenth(Math.max(0, inside.y + inside.h - n.at.y - n.at.h)) } } : n))
    return { is: 'row', gap: 0, along: align, across: isLevel ? 'center' : worded.length ? 'baseline' : 'start', scrolls: false, ...(rows > 1 ? { wraps: 0 } : {}), kids: kept }
  }

  // -- Blocks above each other. --
  /** Some are not as wide as their room although nothing says so, as the title of a group of fields. */
  const asWide = (node: Node, room: number): Node => {
    const { at, width, apart, most } = node, free = room - apart.left - apart.right
    return width.is === 'fill' && at && most.width === undefined && at.w < free - 1 ? { ...node, width: HUGS } : node
  }
  const flowOf = (box: LayoutBox, inside: Area): Inner => {
    const kids = lifted(box.kids).filter(kid => isWords(kid) || !isFree(kid))
    if (kids.every(isInline)) return lineOf(kids, box, inside)
    const groups: (LayoutBox | Kid[])[] = []
    for (const kid of kids) {
      const last = groups.at(-1)
      if (!isWords(kid) && !isInline(kid)) groups.push(kid)
      else if (Array.isArray(last)) last.push(kid)
      // Spaces between blocks are nothing.
      else if (!isBlank(kid)) groups.push([kid])
    }
    let below = inside.y
    const nodes = groups.flatMap((group): readonly Node[] => {
      if (!Array.isArray(group)) {
        const node = asWide(nodeOf(group, FLOW), inside.w), gap = node.at ? node.at.y - below : px(group.style['margin-top'])
        below = node.at ? node.at.y + node.at.h : below + gap + px(group.style['height'])
        return [{ ...node, apart: { ...node.apart, top: tenth(gap) } }]
      }
      // A browser puts the letters of a line in the middle of it, on a whole px above that.
      const inner = lineOf(group, box, { ...inside, y: below }), seen = around(group.flatMap(k => (k.at ? [k.at] : []))), lead = inner.is === 'words' ? leadOf(inner.runs) : 0, h = inner.is === 'words' ? inner.rows * lead : seen?.h ?? 0
      const y = !seen ? below : inner.is === 'words' ? seen.y - Math.floor((h - seen.h) / 2) : seen.y, gap = y - below
      below = y + h
      return [{ ...PLAINLY, at: { x: inside.x, y: tenth(y), w: inside.w, h: tenth(h) }, width: FILLS, height: HUGS, ...inner, apart: { ...NOWHERE, top: tenth(gap) } }]
    })
    // The room below the last one is its own where nothing else asked for it.
    const last = groups.at(-1), left = inside.y + inside.h - below, own = last && !Array.isArray(last) ? roomBelow(last) : 0, end = nodes.at(-1)
    if (end && own > 0 && left > 0.5 && box.asked['height'] === undefined) nodes[nodes.length - 1] = { ...end, apart: { ...end.apart, bottom: tenth(Math.min(left, own)) } }
    return { ...EMPTY, kids: nodes }
  }

  // -- Rows and columns, grids, and tables. --
  /** What stands in a row, a column or a grid: every element, and every piece of words between them. */
  const thingsIn = (box: LayoutBox): readonly (LayoutBox | readonly Said[])[] => {
    const things: (LayoutBox | Said[])[] = []
    for (const kid of lifted(box.kids)) {
      const last = things.at(-1)
      if (!isWords(kid)) { if (!isFree(kid)) things.push(kid) }
      else if (Array.isArray(last)) last.push(kid)
      else things.push([kid])
    }
    const orderOf = (thing: LayoutBox | Said[]) => (Array.isArray(thing) ? 0 : px(thing.style['order']))
    return things.filter(thing => !Array.isArray(thing) || !thing.every(isBlank)).toSorted((a, b) => orderOf(a) - orderOf(b))
  }
  const thingOf = (thing: LayoutBox | readonly Said[], box: LayoutBox, place: Place): Node => {
    if (!Array.isArray(thing)) return nodeOf(thing as LayoutBox, place)
    const at = around((thing as readonly Said[]).flatMap(w => (w.at ? [w.at] : [])))
    return { ...PLAINLY, ...(at ? { at } : {}), width: HUGS, height: HUGS, ...lineOf(thing as readonly Said[], box, at ?? page.at) }
  }
  const scrollsIn = ({ style }: LayoutBox): boolean => /auto|scroll/.test(style['overflow-x'] ?? '')
  /** As wide as it would be on the narrowest phone, where it is as wide as the screen. */
  const narrowly = ({ w }: Area): number => w - Math.max(0, frame.width - NARROWEST)
  const flexOf = (box: LayoutBox, inside: Area): Inner => {
    const { style } = box, direction = style['flex-direction'] ?? 'row', is = direction.startsWith('column') ? 'column' : 'row', across = acrossOf(style['align-items'], 'stretch'), along = alongOf(style['justify-content'])
    const place: Place = is === 'row' ? { among: 'row', x: 'start', y: across } : { among: 'column', x: across, y: 'start' }, things = thingsIn(box), back = direction.endsWith('reverse')
    const [gap, lines] = is === 'row' ? ['column-gap', 'row-gap'] as const : ['row-gap', 'column-gap'] as const, nodes = things.map(thing => thingOf(thing, box, place)), scrolls = scrollsIn(box)
    const asked = nodes.reduce((sum, { width, apart }) => sum + (width.is === 'fixed' ? width.px : 0) + apart.left + apart.right, px(style[gap]) * (nodes.length - 1)), isTight = is === 'row' && style['flex-wrap'] === undefined && !scrolls && asked > narrowly(inside)
    const kids = !isTight ? nodes : nodes.map((node, i): Node => { const thing = things[i]!; return node.width.is === 'fixed' && !Array.isArray(thing) && (thing as LayoutBox).style['flex-shrink'] === undefined ? { ...node, width: { ...node.width, gives: true } } : node })
    if (is === 'column' && style['flex-wrap'] !== undefined) missAt(box)('a column that goes on beside itself', 'All of it stands in one column.')
    return { is, gap: px(style[gap]), along: back ? flipped(along) : along, across, ...(style['flex-wrap'] !== undefined && is === 'row' ? { wraps: px(style[lines]) } : {}), scrolls, kids: back ? kids.toReversed() : kids }
  }
  /** Lines of code, or a table that is wider than a phone. */
  const rolled = (box: LayoutBox, inner: Inner, inside: Area): Inner => {
    if (!scrollsIn(box) || inner.is === 'picture' || inner.is === 'drawing' || inner.is === 'field' || (inner.is !== 'words' && inner.is !== 'grid' && inner.scrolls)) return inner
    const held = inner.is === 'words' ? [] : inner.is === 'grid' ? inner.cells.map(cell => cell.node) : inner.kids, wide = inner.is === 'words' ? inner.wide : Math.max(0, ...held.map(({ at }) => (at ? at.x + at.w - inside.x : 0)))
    if (inner.is === 'words' ? !inner.straight || wide <= narrowly(inside) : wide <= inside.w + 1) return inner
    return { ...EMPTY, is: 'row', across: 'start', scrolls: true, kids: [{ ...PLAINLY, width: inner.is === 'words' ? HUGS : { is: 'fixed', px: tenth(wide) }, height: HUGS, ...inner }] }
  }
  const gridOf = (box: LayoutBox, inside: Area): Inner => {
    const { style } = box, gapX = px(style['column-gap']), gapY = px(style['row-gap']), place: Place = { among: 'grid', x: acrossOf(style['justify-items'], 'stretch'), y: acrossOf(style['align-items'], 'stretch') }
    const cells = thingsIn(box).map((thing, i) => {
      const node = thingOf(thing, box, place), { apart, at } = node, own = Array.isArray(thing) ? place : { x: sitsIn(thing as LayoutBox, 'width', place), y: sitsIn(thing as LayoutBox, 'height', place) }
      const lies = at ? liesIn({ x: at.x - apart.left, y: at.y - apart.top, w: at.w + apart.left + apart.right, h: at.h + apart.top + apart.bottom }, box, inside, { x: gapX, y: gapY }) : { column: 0, row: i, across: 1, down: 1 }
      return { ...lies, x: own.x, y: own.y, node }
    })
    return { is: 'grid', ...tracksOf(box), gapX, gapY, cells }
  }
  /** A table is a grid whose columns are as wide as what stands in all its rows makes them, so they are told by the shares that they came to. */
  const tableOf = (box: LayoutBox): Inner => {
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
  const fieldOf = ({ tag, attributes, style }: LayoutBox): Inner => {
    const type = attributes['type'] ?? 'text', kind: FieldKind = tag === 'textarea' ? 'long text' : tag === 'select' ? 'choice' : tag === 'input' ? KINDS[type] ?? 'text' : 'other'
    return { is: 'field', kind, type: typeOf(style, undefined), value: attributes['value'] ?? '', hint: attributes['placeholder'] ?? '', on: attributes['checked'] !== undefined } satisfies Own<Field>
  }

  // -- Any of them. --
  const placedOf = (box: LayoutBox, place: Place, area: Area): Omit<Placed, 'over'> => {
    const { style, asked, mark, attributes, tag } = box, miss = missAt(box), width = sizeOf(box, 'width', place, miss), height = sizeOf(box, 'height', place, miss), { among } = place, isPicture = /^(img|svg|video|canvas)$/.test(tag)
    const ratio = ratioOf(box) ?? (isPicture && width.is !== 'fixed' && asked['height'] === undefined && area.h ? area.w / area.h : undefined), sits = among === 'row' ? sitsIn(box, 'height', place) : among === 'column' ? sitsIn(box, 'width', place) : undefined
    const margin = (side: keyof Sides) => (among === 'free' || (among === 'flow' && (side === 'top' || side === 'bottom')) ? 0 : asked[`margin-${side}`] === 'auto' ? 0 : px(style[`margin-${side}`]))
    const called = attributes['id'] ?? attributes['class']?.trim().split(/\s+/)[0], { look, pieces } = lookOf(box, area, pictureAt, miss)
    if (tag.startsWith('::') && attributes['content'] !== undefined) miss('what the styles write there', `It is ${attributes['content']}, and nothing here says it.`)
    if (style['position'] === 'sticky') miss('a place that it holds while the page moves', 'It moves with the page.')
    return {
      ...(mark === undefined ? {} : { mark }), ...(called ? { called } : {}), ...(box.at ? { at: box.at } : {}), width, height: ratio !== undefined && isPicture ? HUGS : height, least: boundsOf(box, 'min', miss), most: boundsOf(box, 'max', miss),
      ...(ratio === undefined ? {} : { ratio }), apart: { top: margin('top'), right: margin('right'), bottom: margin('bottom'), left: margin('left') },
      pushes: Object.fromEntries((['top', 'right', 'bottom', 'left'] as const).filter(side => asked[`margin-${side}`] === 'auto').map(side => [side, true as const])),
      ...(sits !== undefined && sits !== (among === 'row' ? place.y : place.x) ? { self: sits } : {}), look: style['visibility'] === undefined ? look : { ...look, opacity: 0 }, pad: padOf(style), means: meansOf(box), under: pieces,
    }
  }
  /** What somebody has to open lies as it does then, and only the title of it was seen. */
  const foldsOf = (box: LayoutBox, inside: Area): Inner => {
    const isOpen = box.attributes['open'] !== undefined, title = box.kids.find((kid): kid is LayoutBox => !isWords(kid) && kid.tag === 'summary'), rest = box.kids.filter(kid => kid !== title), last = rest.findLast(kid => !isBlank(kid))
    if (!title) { if (!isOpen) missAt(box)('a part that is closed and has no title', 'Nothing here opens it.'); return isOpen ? flowOf(box, inside) : EMPTY }
    const inner = flowOf({ ...box, kids: [title, ...rest] }, inside)
    if (inner.is !== 'column') return inner
    if (title.changes) missAt(title)('a title that changes when its part opens or closes', 'It stays as it was seen here.', 'approximated')
    const own = isOpen || !last || isWords(last) ? 0 : roomBelow(last), kids = inner.kids.map((kid, i) => (own && i && i === inner.kids.length - 1 ? { ...kid, apart: { ...kid.apart, bottom: own } } : kid))
    return { ...inner, kids, folds: isOpen ? 'open' : 'closed' }
  }
  function innerOf(box: LayoutBox, inside: Area): Inner {
    const { tag, drawing, style, attributes } = box, display = displayOf(box)
    if (drawing !== undefined) return { is: 'drawing', svg: drawing }
    if (tag === 'img') return { is: 'picture', picture: pictureAt(attributes['src'] ?? ''), fit: fitOf(style['object-fit']) }
    if (tag === 'input' && /^(submit|button|reset)$/.test(attributes['type'] ?? '')) return wordsFrom([{ text: attributes['value'] ?? '', type: typeOf(style, undefined) }], box, 1, inside.w)
    if (isSized(box) && tag !== 'button') return fieldOf(box)
    if (tag === 'details') return foldsOf(box, inside)
    return /flex$/.test(display) ? flexOf(box, inside) : /grid$/.test(display) ? gridOf(box, inside) : /^(inline-)?table$/.test(display) ? tableOf(box) : flowOf(box, inside)
  }
  function nodeOf(box: LayoutBox, place: Place): Node {
    const { style } = box, area = box.at ?? { x: 0, y: 0, w: px(style['width']), h: px(style['height']) }, pad = padOf(style), placed = placedOf(box, place, area)
    const holder: Holder | undefined = isHolder(box) ? { at: area, edges: edgeWidths(style), hung: [] } : undefined
    if (holder) holders.push(holder)
    const inside = { x: area.x + pad.left, y: area.y + pad.top, w: area.w - pad.left - pad.right, h: area.h - pad.top - pad.bottom }, inner = rolled(box, innerOf(box, inside), inside)
    hangIn(box.kids)
    if (holder) holders.pop()
    if (/auto|scroll/.test(style['overflow-y'] ?? '') && box.kids.some(({ at }) => at && at.y + at.h > area.y + area.h + 1)) missAt(box)('a part that is scrolled by itself', 'What found no room in it is cut off.')
    const hung = hungOf(holder)
    return { ...placed, over: hung.over, under: [...placed.under, ...hung.under], ...inner }
  }

  const [first] = root.kids, body = first && !isWords(first) ? first : root, top = nodeOf(body, FLOW), WHITE: Hex = '#ffffff'
  // The canvas takes the colour of html, or else of body.
  const ground = colourOf(root.style['background-color']) ?? colourOf(body.style['background-color']) ?? WHITE
  const look = { ...top.look, ground: top.look.ground.filter(paint => paint.is !== 'colour' || paint.colour !== ground) }
  for (const [what, marks] of unsaid) {
    const all = [...new Set(marks)], more = all.length - FEW
    lost.set(what, { in: SCREEN_JSON, what: `${all.slice(0, FEW).join(', ')}${more > 0 ? ` and ${more} more` : ''}: ${what}`, outcome: what === BALANCED ? 'approximated' : 'dropped', say: what === BALANCED ? 'A line of theirs ends where there is no more room.' : 'Nothing here says it.' })
  }
  return { screen: folded({ frame: { width: frame.width, height: frame.height, dark: frame.dark }, lang: root.attributes['lang'] ?? '', ground, body: { ...top, look, apart: { ...top.apart, top: tenth(body.at?.y ?? 0) } }, ...hungOf(page) }), lost: [...lost.values()] }
}
