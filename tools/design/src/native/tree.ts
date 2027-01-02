// Reads the boxes of a page as a tree of rows, columns and grids.
import type { Hex } from '../colour.ts'
import type { Area, LayoutBox, Style, Words as Said } from '../eyes/layout.ts'
import type { Frame } from '../eyes/look.ts'
import { few, type Loss, type Outcome } from '../loss.ts'
import { isAlike } from './alike.ts'
import { around, lined, middle, taken, tenth } from './areas.ts'
import { choosing } from './choices.ts'
import { arrowOf, fieldOf, isField, roomIn, rowsHigh } from './fields.ts'
import { columned } from './columns.ts'
import { lyingAsPicture } from './drawings.ts'
import { add, folded } from './fold.ts'
import { foldingOf, isShut, isStanding, moreIn, padIn, type Titled, titleOf } from './folding.ts'
import { hasTracks, liesIn, packingOf, tracksOf } from './grid.ts'
import type { PictureAt } from './grounds.ts'
import { fitOf, lookOf, ringOf, UNSAID_OF_WORDS } from './looks.ts'
import { aloud, isUnseen, meansOf } from './means.ts'
import { givingWay } from './rows.ts'
import { type Along, EMPTY, endOf, FILLS, FILLS_FROM_CONTENT, type Free, HUGS, type Inner, leadOf, NARROWEST, type Node, NOWHERE, type Placed, PLAINLY, type Run, type Screen, type Sides, type Size, turned } from './screen.ts'
import { acrossOf, alongOf, areaOf, boundsOf, FLOW, FREE, insetsOf, padOf, type Place, ratioOf, sitsIn, sizeOf, standsIn } from './sizes.ts'
import { colourOf, edgeWidths, type Miss, px } from './styles.ts'
import { tableOf } from './table.ts'
import { lettingThrough } from './touches.ts'
import { BLANK, turning } from './turning.ts'
import { boxesIn, goingWithWidth } from './widths.ts'
import { alignOf, displayOf, framed, isFree, isInline, isSized, isWords, type Kid, knownBy, type Piece, piecesOf, tidied, typeOf } from './words.ts'

export const SCREEN_JSON = 'screen.json', SCREEN_TYPES = 'screen.d.ts'
/** `others` is the same page at other widths, and `uses` are the parts that stand in it, by the marks of the elements that name them. */
export interface Given { readonly frame: Frame; readonly pictureAt: PictureAt; readonly others?: readonly LayoutBox[]; readonly uses?: ReadonlyMap<string, string> }

interface Holder { readonly box?: LayoutBox; readonly at: Area; readonly edges: Sides; readonly hung: { readonly box: LayoutBox; readonly z: number; readonly order: number; readonly free: Free }[] }

const LINE: Place = { among: 'line', x: 'start', y: 'baseline' }

const isBlank = (kid: Kid): boolean => isWords(kid) && !kid.text.trim()
/** Its area without what it keeps free there. */
const insideOf = (box: LayoutBox, { top, right, bottom, left }: Sides): Area => { const { x, y, w, h } = areaOf(box); return { x: x + left, y: y + top, w: w - left - right, h: h - top - bottom } }
const flipped = (along: Along): Along => (along === 'start' ? 'end' : along === 'end' ? 'start' : along)
/** What a block and the last one in it keep below themselves, as far as that goes through its end because nothing stands between them. Of a part that is closed only the title stands there. */
function marginsBelow(box: LayoutBox): readonly number[] {
  const { style, asked, tag, kids } = box, title = tag === 'details' && isShut(box) ? titleOf(box) : undefined
  const last = asked['height'] === undefined && !px(style['padding-bottom']) && !px(style['border-bottom-width']) && displayOf(box) === 'block' ? title ?? lifted(kids).findLast(isStanding) : undefined
  return [px(style['margin-bottom']), ...(last && !isWords(last) && !isInline(last) ? marginsBelow(last) : [])]
}
/** The largest of them is the room of all, and what is below zero takes off from that. */
const roomBelow = (box: LayoutBox): number => { const all = marginsBelow(box); return Math.max(0, ...all) + Math.min(0, ...all) }
/** One that has no box of its own gives its place to what it holds. */
const lifted = (kids: readonly Kid[]): readonly Kid[] => kids.flatMap(kid => (isWords(kid) || displayOf(kid) !== 'contents' ? [kid] : lifted(kid.kids)))
/** It holds what is taken out of the row or the column inside it. What hangs beside a thing of a list hangs at that thing. */
const isHolder = ({ style, kids }: LayoutBox): boolean => ['position', 'transform', 'rotate', 'scale', 'translate', 'filter', 'backdrop-filter'].some(p => style[p] !== undefined) || kids.some(kid => !isWords(kid) && kid.tag === '::marker' && isFree(kid))
/** Whether a touch goes through it to what lies behind it, and through all that it holds as well. */
const isPassing = ({ style }: LayoutBox): boolean => style['pointer-events'] === 'none', isAllPassing = (box: LayoutBox): boolean => isPassing(box) && (box.tag === 'progress' || box.kids.every(kid => isWords(kid) || isAllPassing(kid)))
/** What says how the things in an element are laid out, how words that stand among them look, and whether a touch goes through. */
const LAYS = /^(display|pointer-events|flex-(direction|wrap)|(justify|align)-(content|items)|(row|column)-gap|grid-.*|overflow-x|color|direction|font-.*|line-height|letter-spacing|word-.*|text-.*|-webkit-text-fill-color)$/
/** A browser balances no more lines than these. */
const MOST_BALANCED = 6

export function screenOf(root: LayoutBox, { frame, pictureAt, others = [], uses = new Map() }: Given): { readonly screen: Screen; readonly lost: readonly Loss[] } {
  const lost = new Map<string, Loss>(), order = new Map<LayoutBox, number>(), openedBy = new Map<LayoutBox, LayoutBox>()
  /** `by` is the part that somebody has to open to see it. */
  const count = (box: LayoutBox, by?: LayoutBox): void => {
    const folding = foldingOf(box), titles = new Set<Kid>(folding ? [folding.here.title, folding.there.title] : []), isPart = folding !== undefined || (box.tag === 'details' && isShut(box))
    order.set(box, order.size)
    if (by) openedBy.set(box, by)
    for (const kid of folding ? [...titles, ...folding.rest] : box.kids) if (!isWords(kid)) count(kid, isPart && !titles.has(kid) && !kid.tag.startsWith('::') ? box : by)
  }
  count(root)
  /** Whether it is only there once that part is open. */
  const isInside = (box: LayoutBox | undefined, part: LayoutBox): boolean => { const by = box && openedBy.get(box); return by !== undefined && (by === part || isInside(by, part)) }
  const missAt = ({ mark, tag }: Pick<LayoutBox, 'mark' | 'tag'>): Miss => (what, say, outcome = 'dropped') => { const one = { in: SCREEN_JSON, what: `${mark ?? tag}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  /** What is told once for all the words that have it. */
  const unsaid = new Map<string, { readonly marks: Set<string>; readonly say: string; readonly outcome: Outcome }>()
  const unsay = (what: string, { mark, tag }: Pick<LayoutBox, 'mark' | 'tag'>, say = 'Nothing here says it.', outcome: Outcome = 'dropped') => { const one = unsaid.get(what) ?? { marks: new Set(), say, outcome }; one.marks.add(mark ?? tag); unsaid.set(what, one) }
  /** Those that nobody sees whose words something around them says. */
  const heard = new Set<LayoutBox>()
  const page: Holder = { at: { x: 0, y: 0, w: frame.width, h: frame.height }, edges: NOWHERE, hung: [] }, holders: Holder[] = [page]

  const hang = (box: LayoutBox): void => {
    if (isUnseen(box)) {
      const words = isSized(box) || heard.has(box) ? '' : aloud([box])
      if (isSized(box)) missAt(box)('a control that nobody sees', 'The page hides it and shows its state by its styles. Only the state of this drawing is here.')
      else if (words) missAt(box)('words that only a screen reader has', `It reads "${words.slice(0, 60)}" there, and nothing here says it.`)
      return
    }
    const held = box.style['position'] === 'fixed', holder = held ? page : holders.at(-1)!, doors: LayoutBox[] = []
    let by = openedBy.get(box)
    // What it lies on can be seen without some of the parts that it is in.
    for (; by && by !== holder.box && !isInside(holder.box, by); by = openedBy.get(by)) doors.push(by)
    const isGone = doors.some(isShut), opens = by !== undefined && by === holder.box
    if (doors.length) missAt(box)('what opens, and lies on something around its part', isGone ? 'Nothing opens it here.' : 'It stays there when its part is closed.', isGone ? 'dropped' : 'approximated')
    if (isGone || (opens && !titleOf(by!))) return
    holder.hung.push({ box, z: Number(box.style['z-index'] ?? 0) || 0, order: order.get(box) ?? 0, free: { from: insetsOf(box, holder, missAt(box)), held, ...(opens ? { opens } : {}), node: nodeOf(box, FREE) } })
  }
  /** Those that no other node will come to: what stands freely among its things, or inside a line of its words. */
  const hangIn = (kids: readonly Kid[]): void => { for (const kid of kids) if (!isWords(kid)) { if (isFree(kid)) hang(kid); else if (displayOf(kid) === 'inline' && !isSized(kid) || displayOf(kid) === 'contents') hangIn(kid.kids) } }
  const hungOf = (holder: Holder | undefined): Pick<Placed, 'over' | 'under'> => {
    const all = (holder?.hung ?? []).toSorted((a, b) => a.z - b.z || a.order - b.order)
    const isUnder = ({ z, free }: Holder['hung'][number]) => z < 0 && !free.opens
    return { over: all.filter(h => !isUnder(h)).map(h => h.free), under: all.filter(isUnder).map(h => h.free) }
  }

  // -- Words, and what stands in a line with them. --
  /** `room` is what a line of them has. One that is wider is a long word that found no place to go on in the next line. */
  const wordsFrom = (runs: readonly Run[], box: LayoutBox, rows: number, wide: number, room = Infinity): Inner => {
    const { style } = box
    for (const [property, what] of UNSAID_OF_WORDS) if (style[property] !== undefined) unsay(what, box)
    const clamp = Number(style['-webkit-line-clamp']), dots = style['text-overflow'] === 'ellipsis', straight = style['text-wrap-mode'] === 'nowrap', isOver = rows === 1 && wide > room + 0.5
    // One line here can be two on the narrowest phone.
    const breaks = !straight && !isOver && (rows > 1 || wide > room - (frame.width - NARROWEST)), isBalanced = breaks && rows <= MOST_BALANCED && style['text-wrap-style'] === 'balance' && !runs.some(run => run.text.includes('\n'))
    if (breaks && style['text-wrap-style'] === 'pretty') unsay('no last line of one short word', box, 'Each line ends where the toolkit ends it.', 'approximated')
    return { is: 'words', runs, align: alignOf(style), rows, wide: tenth(wide), straight: straight || isOver, ...(isBalanced ? { balanced: true } : {}), byWord: style['word-break'] === 'keep-all', ...(clamp ? { mostRows: clamp } : straight && dots ? { mostRows: 1 } : {}) }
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
      return runs.length ? wordsFrom(runs, box, rows, wide, inside.w) : EMPTY
    }
    const nodes: Node[] = [], raises: number[] = []
    let some: Piece[] = [], last: Area & { readonly to: number } | undefined
    // Words that go on in another line begin beside what stands before them, and that line begins further out.
    const put = (node: Node, raised = 0, from = node.at?.x, to = node.at && node.at.x + node.at.w) => {
      const at = node.at, level = at && last && at.y < last.y + last.h && at.y + at.h > last.y, left = from === undefined ? 0 : level ? from - last!.to : nodes.length || align !== 'start' ? 0 : from - inside.x
      nodes.push({ ...node, apart: { ...node.apart, left: tenth(left), right: 0 } })
      raises.push(raised)
      if (at && to !== undefined) last = { ...at, to }
    }
    const say = () => {
      const runs = tidied(some.flatMap(p => ('run' in p ? [p.run] : []))), seen = some.flatMap(p => ('run' in p && p.at ? [{ ...p, at: p.at }] : [])), at = around(seen.map(p => p.at)), rows = rowsIn(some, leadOf(runs)), end = seen.at(-1)
      if (runs.length) put({ ...PLAINLY, ...(at ? { at: lined(at, rows * leadOf(runs)) } : {}), width: HUGS, height: HUGS, ...wordsFrom(runs, box, rows, at?.w ?? 0) }, 0, seen[0]?.from ?? seen[0]?.at.x, end && (end.to ?? end.at.x + end.at.w))
      some = []
    }
    for (const piece of pieces) if ('run' in piece) some.push(piece); else { say(); put(framed(nodeOf(piece.whole, LINE), piece.whole), piece.raised) }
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
    const kids = lifted(box.kids).filter(kid => isWords(kid) || !isFree(kid)), stands = standsIn(box)
    if (!kids.every(isInline)) return blocksOf(box, inside)
    const inner = lineOf(kids, box, inside), took = inner.is === 'row' ? around(inner.kids.flatMap(({ at }) => (at ? [at] : []))) : undefined
    if (inner.is === 'words' && stands !== 'start') return { ...inner, down: stands }
    return stands !== 'start' && took && inside.h > took.h + 1 ? { ...EMPTY, along: stands, kids: [{ ...PLAINLY, at: { ...inside, y: took.y, h: took.h }, width: FILLS, height: HUGS, ...inner }] } : inner
  }
  /** What `alone` is stands in no line with others, as the title of what opens. */
  const blocksOf = (box: LayoutBox, inside: Area, alone?: LayoutBox): typeof EMPTY => {
    const kids = lifted(box.kids).filter(kid => isWords(kid) || !isFree(kid)), stands = standsIn(box), groups: (LayoutBox | Kid[])[] = []
    for (const kid of kids) {
      const last = groups.at(-1)
      if (!isWords(kid) && !isInline(kid)) groups.push(kid)
      else if (Array.isArray(last) && last[0] !== alone) last.push(kid)
      // Spaces between blocks are nothing.
      else if (!isBlank(kid)) groups.push([kid])
    }
    let below = inside.y
    const nodes = groups.flatMap((group): readonly Node[] => {
      if (!Array.isArray(group)) {
        const node = asWide(nodeOf(group, FLOW), inside.w), gap = node.at ? node.at.y - below : px(group.style['margin-top'])
        below = node.at ? node.at.y + node.at.h : below + gap + areaOf(group).h
        return [{ ...node, apart: { ...node.apart, top: tenth(gap) } }]
      }
      const seen = around(group.flatMap(k => (k.at ? [k.at] : []))), inner = lineOf(group, box, { ...inside, y: seen?.y ?? below, h: seen?.h ?? 0 })
      const { y, h } = (inner.is === 'words' ? seen && lined(seen, inner.rows * leadOf(inner.runs)) : inner.is === 'row' ? around(inner.kids.flatMap(({ at, apart }) => (at ? [taken(at, apart)] : []))) : seen) ?? { y: below, h: 0 }, gap = y - below
      below = y + h
      return [{ ...PLAINLY, at: { x: inside.x, y: tenth(y), w: inside.w, h: tenth(h) }, width: FILLS, height: HUGS, ...inner, apart: { ...NOWHERE, top: tenth(gap) } }]
    })
    // The room below the last one is its own where nothing else asked for it.
    const last = groups.at(-1), left = inside.y + inside.h - below, own = last && !Array.isArray(last) ? roomBelow(last) : 0, room = own > 0 ? Math.min(left, own) : Math.max(left, own), end = nodes.at(-1)
    if (end && room * own > 0 && Math.abs(left) > 0.5 && box.asked['height'] === undefined) nodes[nodes.length - 1] = { ...end, apart: { ...end.apart, bottom: tenth(room) } }
    if (stands === 'start') return { ...EMPTY, kids: nodes }
    // What is above the first one is its own room, and a part of what is left.
    const [first, ...others] = nodes, [group] = groups, top = group && !Array.isArray(group) ? px(group.style['margin-top']) : 0
    return { ...EMPTY, along: stands, kids: first ? [{ ...first, apart: { ...first.apart, top } }, ...others] : [] }
  }

  // -- Rows and columns, and grids. --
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
    const isSoft = (i: number): boolean => { const thing = things[i]!; return !Array.isArray(thing) && (thing as LayoutBox).style['flex-shrink'] === undefined }
    const kids = is === 'row' && style['flex-wrap'] === undefined && !scrolls ? givingWay(nodes, isSoft, narrowly(inside), px(style[gap])) : nodes
    if (is === 'column' && style['flex-wrap'] !== undefined) missAt(box)('a column that goes on beside itself', 'All of it stands in one column.')
    return { is, gap: px(style[gap]), along: back ? flipped(along) : along, across, ...(style['flex-wrap'] !== undefined && is === 'row' ? { wraps: px(style[lines]) } : {}), scrolls, kids: back ? kids.toReversed() : kids }
  }
  /** Lines of code, or a table that is wider than a phone. */
  const rolled = (box: LayoutBox, inner: Inner, inside: Area): Inner => {
    if (!scrollsIn(box) || !(inner.is === 'words' || inner.is === 'grid' || ((inner.is === 'row' || inner.is === 'column') && !inner.scrolls))) return inner
    const held = inner.is === 'words' ? [] : inner.is === 'grid' ? inner.cells.map(cell => cell.node) : inner.kids, wide = inner.is === 'words' ? inner.wide : Math.max(0, ...held.map(({ at }) => (at ? at.x + at.w - inside.x : 0)))
    if (inner.is === 'words' ? !inner.straight || wide <= narrowly(inside) : wide <= inside.w + 1) return inner
    return { ...EMPTY, is: 'row', across: 'start', scrolls: true, kids: [{ ...PLAINLY, width: inner.is === 'words' ? HUGS : { is: 'fixed', px: tenth(wide) }, height: HUGS, ...inner }] }
  }
  const gridOf = (box: LayoutBox, inside: Area): Inner => {
    const { style } = box, packing = packingOf(box, inside), { x, y } = packing, gapX = tenth(x?.gap ?? px(style['column-gap'])), gapY = tenth(y?.gap ?? px(style['row-gap'])), place: Place = { among: 'grid', x: acrossOf(style['justify-items'], 'stretch'), y: acrossOf(style['align-items'], 'stretch') }
    const cells = thingsIn(box).map((thing, i) => {
      const node = thingOf(thing, box, place), { apart, at } = node, own = Array.isArray(thing) ? place : { x: sitsIn(thing as LayoutBox, 'width', place), y: sitsIn(thing as LayoutBox, 'height', place) }
      const lies = at && hasTracks(box) ? liesIn({ x: at.x - apart.left, y: at.y - apart.top, w: at.w + apart.left + apart.right, h: at.h + apart.top + apart.bottom }, box, inside, packing) : { column: 0, row: i, across: 1, down: 1 }
      return { ...lies, x: own.x, y: own.y, node }
    })
    const tracks = tracksOf(box), grid: Inner = { is: 'grid', ...tracks, gapX, gapY, cells }
    if (!hasTracks(box) && cells.some(({ node: { at } }, i) => { const above = cells[i - 1]?.node.at; return at !== undefined && above !== undefined && at.y < above.y + above.h - 1 })) missAt(box)('the columns of a fieldset', 'All of it stands in one column.')
    if (!x && !y) return grid
    if (/space-/.test(`${x && style['justify-content']} ${y && style['align-content']}`)) missAt(box)('room that is shared out between columns or rows', 'They stand as far apart as they came out on this frame.', 'approximated')
    // Columns that would share what is left hold on to what they have here.
    const columns = x ? tracks.columns.map(track => (track.is === 'fill' && !track.share ? HUGS : track)) : tracks.columns
    return { ...EMPTY, along: y?.sits ?? 'start', across: x?.sits ?? 'stretch', kids: [{ ...PLAINLY, width: x ? HUGS : FILLS, height: y ? HUGS : FILLS_FROM_CONTENT, ...grid, columns }] }
  }

  // -- Any of them. --
  const placedOf = (box: LayoutBox, place: Place, area: Area): Omit<Placed, 'over'> => {
    const { style, asked, mark, attributes, tag } = box, miss = missAt(box), width = sizeOf(box, 'width', place, miss), height = sizeOf(box, 'height', place, miss), { among } = place, isPicture = /^(img|svg|video|canvas)$/.test(tag)
    const ratio = ratioOf(box) ?? (isPicture && width.is !== 'fixed' && asked['height'] === undefined && area.h ? area.w / area.h : undefined), sits = among === 'row' ? sitsIn(box, 'height', place) : among === 'column' ? sitsIn(box, 'width', place) : undefined
    const margin = (side: keyof Sides) => (among === 'free' || (among === 'flow' && (side === 'top' || side === 'bottom')) ? 0 : asked[`margin-${side}`] === 'auto' ? 0 : px(style[`margin-${side}`]))
    const { look, pieces } = lookOf(box, area, pictureAt, miss), { means, heard: said } = meansOf(box)
    for (const one of said) heard.add(one)
    const part = mark === undefined ? undefined : uses.get(mark)
    if (tag.startsWith('::') && attributes['content'] !== undefined) miss('what the styles write there', `It is ${attributes['content']}, and nothing here says it.`)
    if (style['position'] === 'sticky') miss('a place that it holds while the page moves', 'It moves with the page.')
    return {
      ...knownBy(box), ...(part === undefined ? {} : { use: { part, at: mark! } }), ...(box.at ? { at: box.at } : {}), width, height: ratio !== undefined && isPicture ? HUGS : height, least: boundsOf(box, 'min', miss), most: boundsOf(box, 'max', miss),
      ...(ratio === undefined ? {} : { ratio }), apart: { top: margin('top'), right: margin('right'), bottom: margin('bottom'), left: margin('left') },
      pushes: Object.fromEntries((['top', 'right', 'bottom', 'left'] as const).filter(side => asked[`margin-${side}`] === 'auto').map(side => [side, true as const])),
      ...(sits !== undefined && sits !== (among === 'row' ? place.y : place.x) ? { self: sits } : {}), look: style['visibility'] === undefined ? look : { ...look, opacity: 0 }, pad: roomIn(box), means, under: pieces, through: !isPassing(box) ? 'nothing' : isAllPassing(box) ? 'all' : 'itself',
    }
  }
  /** What of it lies on something around it. */
  const hungFrom = (box: LayoutBox): Holder['hung'] => { const own = new Set(boxesIn(box)); return holders.flatMap(({ hung }) => hung.filter(one => own.has(one.box))) }
  /** What somebody has to open lies as it does then. Of the title there is what is here, with what stands in the place of some of it the other way. */
  const foldsOf = (box: LayoutBox, inside: Area): Inner => {
    const folding = foldingOf(box), miss = missAt(box), isOpen = !isShut(box), folds = isOpen ? 'open' : 'closed'
    if (!folding) { if (isOpen) return flowOf(box, inside); miss('a part that is closed and has no title', 'Nothing here opens it.'); return EMPTY }
    const { here, there, open, closed, rest } = folding
    /** What stands in it while it is as `one`. What it keeps free only then is above the first of them, below the last, and beside each. */
    const stacked = (one: Titled, kids: readonly Kid[]): typeof EMPTY => {
      const laid = blocksOf({ ...one.box, kids: [one.title, ...kids] }, insideOf(one.box, padOf(one.box.style)), one.title), { top, bottom, ...beside } = moreIn(folding, one), end = laid.kids.length - 1
      return { ...laid, kids: laid.kids.map((kid, i) => ({ ...kid, apart: add(kid.apart, { ...beside, top: i ? 0 : top, bottom: i < end ? 0 : bottom }) })) }
    }
    const opened = stacked(open, rest), [line, ...others] = opened.kids, [shut] = open === closed ? [line] : stacked(closed, []).kids
    if (!line || !shut) return { ...opened, folds }
    // What the last thing in it keeps below itself is in the part as well, or goes through its end. What is there around the part was seen as it is here.
    const beyond = ({ box: one }: Titled, last: Node | undefined): number => (last?.apart.bottom ? px(one.style['margin-bottom']) : roomBelow(one)), more = beyond(open, opened.kids.at(-1)) - beyond(closed, shut)
    // What is free below the title of a part that is closed is so either way, and the first thing that it opens comes so much closer. What there is more of below the part while it is open goes with the last one.
    const last = others.length - 1, below = shut.apart.bottom - (isOpen ? more : 0), end = isOpen ? 0 : more
    const kept = others.map((kid, i) => ({ ...kid, apart: { ...kid.apart, top: tenth(kid.apart.top - (i ? 0 : below)), bottom: tenth(kid.apart.bottom + (i === last ? end : 0)) } }))
    const closer = (one: Node): Node => (others.length ? { ...one, apart: { ...one.apart, bottom: tenth(below) } } : one)
    // Of a line with nothing but the title in it, only the title opens something.
    const isInLine = !others.length && line.is === 'row' && isInline(open.title)
    const titleOn = (one: Node): Node => { const only = isInLine && one.is === 'row' ? one.kids[0] : undefined; return only ? { ...only, apart: add(one.apart, only.apart) } : one }
    const asOpen = titleOn(closer(line)), asClosed = titleOn(closer(shut)), [mine, its] = isOpen ? [asOpen, asClosed] : [asClosed, asOpen], title = turning(mine, its, isOpen ? 'closed' : 'open')

    const held = hungFrom(here.title), besides = here === there ? held : hungFrom(there.title), on = (hung: Holder['hung']): Node => ({ ...BLANK, over: hung.map(({ free }) => free) })
    if (besides !== held) for (const { hung } of holders) hung.splice(0, hung.length, ...hung.filter(one => !besides.includes(one)))
    if (!title || (here === there && box.otherwise)) miss('a title that changes when its part opens or closes', 'It stays as it was seen here.', 'approximated')
    else if (!isAlike(on(held), on(besides))) miss('a title that changes when its part opens or closes', 'What of it lies on something around it stays as it was seen here.', 'approximated')
    const wears = (one: LayoutBox): Node => ({ ...BLANK, look: lookOf(one, areaOf(box), pictureAt, () => undefined).look }), asks = ({ box: { asked } }: Titled): string => JSON.stringify(asked)
    if (!isAlike(wears(here.box), wears(there.box)) || asks(here) !== asks(there)) miss('a part that looks another way once it opens or closes', 'It stays as it was seen here, and only its title goes with that.', 'approximated')
    return { ...opened, ...(isInLine ? { across: alignOf(box.style) } : {}), kids: [title ?? mine, ...kept], folds }
  }
  /** The title of a group of fields stands above all of them, also where these stand in a row or a grid. */
  const groupOf = (box: LayoutBox, inside: Area, laid: () => Inner): Inner => {
    const { style, asked, kids } = box, title = kids.find((kid): kid is LayoutBox => !isWords(kid) && kid.tag === 'legend' && !isFree(kid) && kid.style['float'] === undefined)
    if (title && edgeWidths(style).top) missAt(box)('a title on the line of a frame', 'It stands below that line.', 'approximated')
    if (!title?.at || !/(flex|grid)$/.test(displayOf(box))) return laid()
    const from = title.at.y + title.at.h + px(title.style['margin-bottom']) + px(style['padding-top']), own = (all: Style): Style => Object.fromEntries(Object.entries(all).filter(([property]) => LAYS.test(property)))
    const fields: LayoutBox = { tag: box.tag, at: { ...inside, y: from, h: Math.max(0, inside.y + inside.h - from) }, style: own(style), asked: own(asked), attributes: {}, kids: lifted(kids).filter(kid => kid !== title && (isWords(kid) || !isFree(kid))) }
    return flowOf({ ...box, style: {}, kids: [title, fields] }, inside)
  }
  function innerOf(box: LayoutBox, inside: Area): Inner {
    const { tag, drawing, still, style, attributes } = box, display = displayOf(box)
    if (drawing !== undefined && still !== undefined) { missAt(box)(`a drawing with a ${/<(mask|pattern|marker)\b/.exec(drawing)?.[1] ?? 'filter'}`, 'It is a picture here, since not every toolkit draws all of that.', 'approximated'); return { is: 'picture', picture: pictureAt(still, 'drawing'), fit: lyingAsPicture(drawing) } }
    if (drawing !== undefined) return { is: 'drawing', svg: drawing }
    if (tag === 'img') return { is: 'picture', picture: pictureAt(attributes['src'] ?? ''), fit: fitOf(style['object-fit']) }
    if (tag === 'input' && /^(submit|button|reset)$/.test(attributes['type'] ?? '')) return { ...wordsFrom([{ text: attributes['value'] ?? '', type: typeOf(style, box.tall) }], box, 1, inside.w), down: 'center' } as Inner
    // The styles of the page have another look for one of these that is ticked.
    if (tag === 'input' && attributes['appearance'] === 'none' && /^(checkbox|radio)$/.test(attributes['type'] ?? '')) { missAt(box)('a box to tick that the page draws itself', 'It looks as it did in this drawing, and nothing changes when it is pressed.', 'approximated'); return EMPTY }
    if (isField(box)) return fieldOf(box, missAt(box))
    // Where nobody knows how far it is, only one that the browser draws in its own way has something in it: its edge.
    if (tag === 'progress' && attributes['value'] === undefined && box.kids.some(part => !isWords(part) && part.kids.length)) missAt(box)('a bar that goes to and fro', 'It stands still and is empty.', 'approximated')
    if (isSized(box) && !/^(button|progress)$/.test(tag)) {
      missAt(box)(tag, 'Its place is here, and nothing shows in it.')
      return attributes['poster'] ? { is: 'picture', picture: pictureAt(attributes['poster']), fit: fitOf(style['object-fit'] ?? 'contain') } : EMPTY
    }
    if (tag === 'details') return foldsOf(box, inside)
    const laid = (): Inner => (/flex$/.test(display) ? flexOf(box, inside) : /grid$/.test(display) ? gridOf(box, inside) : /^(inline-)?table$/.test(display) ? tableOf(box, { nodeOf, pictureAt }) : flowOf(box, inside))
    return tag === 'fieldset' ? groupOf(box, inside, laid) : laid()
  }
  function nodeOf(box: LayoutBox, place: Place): Node {
    const { style } = box, area = areaOf(box), folding = foldingOf(box), pad = folding ? padIn(folding) : padOf(style), placed = placedOf(box, place, area)
    const holder: Holder | undefined = isHolder(box) ? { box, at: folding ? areaOf(folding.open.box) : area, edges: edgeWidths(style), hung: [] } : undefined
    if (holder) holders.push(holder)
    const inside = insideOf(box, pad), inner = rolled(box, innerOf(box, inside), inside)
    hangIn(folding ? [folding.here.title, ...folding.rest] : box.kids)
    if (holder) holders.pop()
    if (/auto|scroll/.test(style['overflow-y'] ?? '') && box.kids.some(({ at }) => at && at.y + at.h > area.y + area.h + 1)) missAt(box)('a part that is scrolled by itself', 'What found no room in it is cut off.')
    const hung = hungOf(holder), ring = ringOf(style, placed.look.corners, area), arrow = arrowOf(box)
    if (ring && placed.look.cuts) missAt(box)('a line around it', 'What is outside of it is cut off here, and so is that.')
    // Every toolkit has a slider that is as high as a finger. It takes the room of the one on the page.
    const came = (side: Size, px: number): Size => (inner.is === 'field' && inner.kind === 'range' && side.is === 'hug' ? { is: 'fixed', px } : side)
    // A field for many lines is as high as its rows say, and grows with what somebody writes in it. One that fills a higher row has that height from there.
    const least = inner.is === 'field' && inner.kind === 'long text' && placed.height.is !== 'fixed' ? { ...placed.least, height: placed.height.is === 'hug' ? area.h : Math.max(placed.least.height ?? 0, tenth(Math.min(area.h, rowsHigh(box)))) } : placed.least
    return { ...placed, ...(folding ? { pad } : {}), width: came(placed.width, area.w), height: came(placed.height, area.h), least, over: [...hung.over, ...(arrow ? [arrow] : []), ...(ring && !placed.look.cuts ? [ring] : [])], under: [...placed.under, ...hung.under], ...inner }
  }

  const [first] = root.kids, body = first && !isWords(first) ? first : root, top = nodeOf(body, FLOW), WHITE: Hex = '#ffffff'
  // The canvas takes the colour of html, or else of body.
  if (body !== root && root.style['background-image'] && root.style['background-image'] !== 'none') {
    missAt(root)('the background image of the document', 'The screen has a solid colour behind its body.')
  }
  const ground = colourOf(root.style['background-color']) ?? colourOf(body.style['background-color']) ?? WHITE
  const look = { ...top.look, ground: top.look.ground.filter(paint => paint.is !== 'colour' || paint.colour !== ground) }
  // What stays on the screen behind the page shows through it, down to its end.
  const hung = hungOf(page), whole = around([root, body].flatMap(({ at }) => (at ? [at] : []))), ends = whole && !hung.under.length ? endOf(top, whole) : undefined
  for (const { box, what } of goingWithWidth(root, others)) unsay(what, box, `Here it is as on a screen ${frame.width} wide.`, 'approximated')
  const read: Screen = { frame: { width: frame.width, height: frame.height, dark: frame.dark }, lang: root.attributes['lang'] ?? '', fonts: [], ground, ...(ends && ends !== ground ? { ends } : {}), body: { ...top, look, apart: { ...top.apart, top: tenth(body.at?.y ?? 0) } }, ...hung, components: [] }
  const inColumns = columned(read, grid => unsay('rows that share the height of a part', { tag: 'grid', ...grid }, 'They stand at the top of it, so that it is one component at all of its places.', 'approximated'))
  const chosen = choosing(folded(inColumns), one => unsay('one of several to choose from', { tag: 'input', ...one }, 'It stays on the screen while the page moves, and does not go off when one that stands elsewhere goes on.', 'approximated'))
  for (const [what, { marks, say, outcome }] of unsaid) lost.set(what, { in: SCREEN_JSON, what: `${few([...marks])}: ${what}`, outcome, say })
  return { screen: turned(chosen, node => lettingThrough(node)), lost: [...lost.values()] }
}
