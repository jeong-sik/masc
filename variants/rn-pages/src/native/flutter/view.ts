// Writes the code of a screen in Flutter from its tree, and that of the
// components that it is made of.
import type { Area } from '../../eyes/layout.ts'
import { fine, naming, number, thousandth } from '../code.ts'
import { lying } from '../drawings.ts'
import { alongEnd, endOf, pushedBy } from '../ends.ts'
import { staysIn, ungridded } from '../plain.ts'
import { canBreak, isHeaped, unshared } from '../rows.ts'
import { type Component, type Drawing, type End, type Field, FILLS, type Free, type Grid, HUGS, isBare, isStack, NARROWEST, type Node, nodesIn, NOWHERE, type Screen, type Sides, type Slot, type Stack, type Use, withEach, type Words } from '../screen.ts'
import { isEmpty, isFill, isHighSeen, isPressed } from '../seen.ts'
import type { Miss } from '../styles.ts'
import { alignedAt, apartBy, type Box, boxed, sideAt, without } from './boxes.ts'
import { type Dart, linesIn, listed, live, made, px, quoted, several, spread, widgetFor, written } from './code.ts'
import { callingsOf, callOf, type Drawn, isShown, type Kept, nameIn, sayingBy, type Takes, TOLD } from './component.ts'
import { ALONG, flexed, isWrap, lineSit, needsLine, sitsIn, usualIn } from './lines.ts'
import { drawnFit, fitOf, type Paints, wornBy } from './looks.ts'
import { fills, insets, isApart, isEven, isHugging, isLoose, isReached, isSameWide, isTick, heldTo, leastIn, partOf, type Place, type Room, roomIn, type Said, type Sized, sizesOf, softIn, wholeBy } from './room.ts'
import type { Theme } from './theme.ts'
import { wording } from './words.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly face: Theme['face']
  readonly drawing: (drawing: Drawing) => Dart
  /** The picture of that file, and the drawing that it is where it is one. */
  readonly paints: Paints
  /** Whether every view tells where it came to lie, for a test. */
  readonly tells: boolean
}
/** A piece of a screen under a name of its own. */
export interface Part { readonly name: string; readonly body: Dart; readonly kept: readonly Kept[] }
/** The ways that one part of the design looks. They are in a file together. */
export interface Group { readonly part: string; readonly drawn: readonly Drawn[] }
/** `held` is what stays on the screen while the page moves, behind it and on it. */
export interface Written { readonly page: Dart; readonly kept: readonly Kept[]; readonly parts: readonly Part[]; readonly held: { readonly under: readonly Dart[]; readonly over: readonly Dart[]; readonly kept: readonly Kept[] }; readonly groups: readonly Group[] }

/** So many lines are easier to read under a name of their own. */
const LONG = 40
const REST = made('Spacer', {})
const SIDES = ['left', 'top', 'right', 'bottom'] as const
/** Where a component stands is for whoever uses it to say. */
const OWN: Place = { in: 'own', across: 'start', wide: 'at most', high: 'at most' }

/** Where it came to lie, or how large it says it is. */
const areaOf = ({ at, width, height }: Node): Area | undefined => at ?? (width.is === 'fixed' && height.is === 'fixed' ? { x: 0, y: 0, w: width.px, h: height.px } : undefined)
/** What can be larger at some of its places than what it holds says where that stands then. */
const roomy = ({ body, fills: sides }: Component): Node => ({ ...body, least: { ...Object.fromEntries(sides.map(side => [side, 0])), ...body.least } })
const hasSlot = ({ kids }: Stack): boolean => kids.some(kid => kid.is === 'slot')
/** What the slider goes from and to that a component has under that name. */
const endsOf = ({ body }: Component, name: string): Field['ends'] => nodesIn(body).find((one): one is Field => one.is === 'field' && one.keeps === name)?.ends
const inOneLine = (node: Node): Node => (node.is === 'words' && node.rows === 1 ? { ...node, straight: true } : withEach(node, inOneLine))
/** A column that was as wide as its words in a browser keeps that width. Here the same letters can come out a hair wider, and would go on in the next line. */
const fitted = (grid: Grid): Grid => { const stays = staysIn(grid); return { ...grid, cells: grid.cells.map(cell => (stays.slice(cell.column, cell.column + cell.across).every(Boolean) ? { ...cell, node: inOneLine(cell.node) } : cell)) } }
const isSame = (one: Dart | undefined, other: Dart | undefined): boolean => one === other || (one !== undefined && other !== undefined && written(one).join('\n') === written(other).join('\n'))

/** What there is for what something holds, also on the narrowest phone. */
interface Inside { readonly wide: Said; readonly high: Said; readonly room?: Room; readonly least: number }
/** What a box holds, and where in it that stands. */
interface Held { readonly view?: Dart; readonly at?: readonly [x: End, y: End] }
/** A component with where in it things stand that it is given. */
interface Slotted extends Drawn { readonly slots: ReadonlyMap<string, Place> }
interface Known extends Group { readonly drawn: readonly Slotted[] }
interface Around { readonly names: Names; /** The width of the frame. */ readonly wide: number; readonly componentAt: (name: string) => Slotted; readonly missAt: (node: Node) => Miss; /** The component that this is the view of. */ readonly own?: Component; /** Names that its pieces cannot have. */ readonly taken?: readonly string[] }
interface Writing { readonly rootOf: (node: Node, place: Place) => Dart; readonly freeOf: (one: Free) => Dart; readonly slots: ReadonlyMap<string, Place>; readonly parts: readonly Part[]; readonly kept: readonly Kept[] }

function writing({ names: { face, drawing, paints, tells }, wide: frame, componentAt, missAt, own, taken = [] }: Around): Writing {
  const parts: Part[] = [], kept: Kept[] = [], oncePart = naming(), slots = new Map<string, Place>(), takes: Takes = { takes: own?.takes ?? [], callings: callingsOf(own?.takes ?? []) }, says = sayingBy(takes), nameOf = (name: string) => nameIn(takes, name), narrow = NARROWEST / frame
  const { words, field, keptBy } = wording({ ink: paints.ink, face, says, own: takes, once: naming(), keep: one => kept.push(one) }, missAt)
  for (const name of taken) oncePart(name)

  // -- Rows and columns --
  /** The room that something has where it stands, and what says to the row or the column around it how to set it there. */
  const placing = (node: Node, place: Place, isSoft: boolean): readonly [Place, (view: Dart) => Dart] => {
    const { width, height, self, pushes } = node, { shares } = place, plainly = (view: Dart) => view
    const grown = (share: number, view: Dart): Dart => { const flex = Math.round(share * shares!); return made('Expanded', { flex: flex !== 1 && String(flex), child: view }) }
    if (place.in === 'row') return isFill(width) && shares !== undefined ? [{ ...place, wide: 'exactly' }, view => grown(width.share, view)] : isSoft ? [{ ...place, wide: 'at most' }, view => made('Flexible', { child: view })] : [place, plainly]
    if (place.in !== 'column') return [place, plainly]
    const isGrown = isFill(height) && shares !== undefined, around = isGrown ? (view: Dart) => grown(height.share, view) : plainly
    // What takes all of the width stands nowhere else.
    const x = place.wide !== 'at most' || fills(node, 'width') ? undefined : pushedBy(pushes.left, pushes.right, endOf(self ?? place.across))
    if (x === undefined || x === endOf(place.across)) return [isGrown ? { ...place, high: 'exactly' } : place, around]
    return [isGrown ? { ...place, high: 'at most' } : place, view => around(alignedAt(x, isGrown ? 'start' : 'center', view))]
  }
  const rowOf = (row: Stack, { wide, high, room, least }: Inside): Dart => {
    const { kids, gap, along, across, width } = row, soft = softIn(row, least), isFull = kids.some(kid => isFill(kid.width)), isTall = high === 'exactly' && kids.every(kid => fills(kid, 'height')), sits = isTall ? 'stretch' : sitsIn(row) ?? 'start'
    const shares = isFull && wide !== 'nothing' ? { shares: wholeBy(kids.flatMap(kid => (isFill(kid.width) ? [kid.width.share] : []))) } : {}
    let before = 0
    const held = kids.flatMap(kid => {
      const { left, right } = isFull || wide === 'nothing' ? {} as Node['pushes'] : kid.pushes, place: Place = { in: 'row', across, wide: 'nothing', high: isTall ? 'exactly' : high === 'nothing' ? high : 'at most', ...shares, ...(room ? { room: { ...room, w: room.w - before, least: room.least - before } } : {}) }
      before += (kid.at?.w ?? 0) + kid.apart.left + kid.apart.right + gap
      return [...(left ? [REST] : []), viewOf(kid, place, kid === soft), ...(right ? [REST] : [])]
    })
    return made('Row', {
      mainAxisSize: width.is === 'hug' && wide === 'at most' && 'MainAxisSize.min', mainAxisAlignment: !isFull && wide !== 'nothing' && along !== 'start' && `MainAxisAlignment.${ALONG[along]}`,
      crossAxisAlignment: sits !== 'center' && `CrossAxisAlignment.${sits}`, textBaseline: sits === 'baseline' && 'TextBaseline.alphabetic', spacing: gap !== 0 && px(gap), children: several(held),
    })
  }
  /** One thing of a line, which the line reads its share from. */
  const lined = (kid: Node, place: Place): Dart => {
    const sits = lineSit(kid, place.across), view = viewOf(kid, { ...place, high: sits === 'stretch' ? 'exactly' : 'nothing' })
    return kid.is === 'slot' ? view : flexed(kid, sits, place.usual ?? 'start', nameOf, view)
  }
  const lineOf = (row: Stack, { wide, room }: Inside): Dart => {
    const { kids, gap, along, across, wraps, width } = row, isFull = kids.some(kid => isFill(kid.width)), more = room ? { room } : {}
    if (isWrap(row)) {
      const at = sitsIn(row)
      return made('Wrap', { alignment: along !== 'start' && `WrapAlignment.${ALONG[along]}`, crossAxisAlignment: at !== 'start' && `WrapCrossAlignment.${at}`, spacing: gap !== 0 && px(gap), runSpacing: wraps !== 0 && px(wraps!), children: several(kids.map(kid => viewOf(kid, { in: 'box', across: 'start', wide: 'at most', high: 'nothing', ...more }))) })
    }
    const usual = usualIn(row), rest = made('Flexed', { grow: '1', from: '0', child: made('SizedBox.shrink', {}) }), place: Place = { in: 'line', across, wide: 'exactly', high: 'nothing', usual, ...more }
    const held = kids.flatMap(kid => { const { left, right } = isFull ? {} as Node['pushes'] : kid.pushes; return [...(left ? [rest] : []), lined(kid, place), ...(right ? [rest] : [])] })
    return made('Line', {
      mainAxisSize: width.is === 'hug' && wide !== 'exactly' && 'MainAxisSize.min', mainAxisAlignment: along !== 'start' && `MainAxisAlignment.${ALONG[along]}`, crossAxisAlignment: usual !== 'start' && `CrossAxisAlignment.${usual}`,
      spacing: gap !== 0 && px(gap), runSpacing: wraps !== undefined && px(wraps), children: several(held),
    })
  }
  const columnOf = (column: Stack, { wide, high, room }: Inside): Dart => {
    const { kids, gap, along, across, height, least } = column, isWide = isEven(column, wide), hasEnd = high === 'exactly', shared = hasEnd ? kids.flatMap(kid => (isFill(kid.height) ? [kid.height.share] : [])) : []
    if (hasEnd && isHeaped(column)) missAt(column)('things that share what is left of a height on top of what they need', 'They are as high as each other for their shares.', 'approximated')
    const place: Place = { in: 'column', across, wide: isWide ? 'exactly' : wide === 'nothing' ? wide : 'at most', high: 'nothing', ...(shared.length ? { shares: wholeBy(shared) } : {}), ...(room ? { room } : {}) }, x = isWide ? 'stretch' : endOf(across)
    return made('Column', {
      mainAxisSize: height.is === 'hug' && high === 'at most' && 'MainAxisSize.min', mainAxisAlignment: (hasEnd || least.height !== undefined) && !shared.length && along !== 'start' && `MainAxisAlignment.${ALONG[along]}`,
      crossAxisAlignment: x !== 'center' && `CrossAxisAlignment.${x}`, spacing: gap !== 0 && px(gap),
      children: several(kids.flatMap(kid => [...(hasEnd && kid.pushes.top ? [REST] : []), viewOf(kid, place), ...(hasEnd && kid.pushes.bottom ? [REST] : [])])),
    })
  }
  const foldsOf = ({ kids: [title, ...rest], folds, gap, across }: Stack, { wide, room }: Inside): Dart => {
    const place: Place = { in: 'column', across: 'start', wide: wide === 'nothing' ? wide : 'at most', high: 'nothing', ...(room ? { room } : {}) }
    return made('Folds', { title: title ? viewOf(title, { ...place, in: 'box' }) : made('SizedBox.shrink', {}), isOpen: folds === 'open' && 'true', spacing: gap !== 0 && px(gap), children: several(rest.map(kid => viewOf({ ...kid, self: kid.self ?? across }, place))) })
  }

  // -- One thing in a box --
  /** Where it stands is for the box to say, unless that ends with it. */
  const standing = ({ width, height }: Node, x: End, y: End, view: Dart, { wide, high }: Inside): Held => {
    const hugs = { wide: wide === 'at most' && width.is === 'hug', high: high === 'at most' && height.is === 'hug' }
    return hugs.wide || hugs.high ? { view: alignedAt(x, y, view, hugs) } : { view, at: [x, y] }
  }
  const looser = (said: Said): Said => (said === 'exactly' ? 'at most' : said)
  const boxOf = (stack: Stack, one: Node, inside: Inside): Held => {
    const { is, along, across, least } = stack, { wide, high, room } = inside, isRow = is === 'row', { self = across, pushes } = one, said = { width: wide, height: high }
    const x = pushedBy(pushes.left, pushes.right, isRow ? alongEnd(along) : endOf(self)), y = pushedBy(pushes.top, pushes.bottom, isRow ? endOf(self) : alongEnd(along))
    // What holds one thing and no more is as large as that, whichever of them says it. One that can be larger lets it know.
    const isHeld = (name: 'width' | 'height') => stack[name].is === 'hug' && said[name] !== 'exactly' && isFill(one[name]), isRoomy = (name: 'width' | 'height') => isHeld(name) && least[name] !== undefined
    const kid = { ...one, pushes: {}, ...(isHeld('width') ? { width: HUGS } : {}), ...(isHeld('height') ? { height: HUGS } : {}), least: { ...(isRoomy('width') ? { width: 0 } : {}), ...(isRoomy('height') ? { height: 0 } : {}), ...one.least } } as Node
    const isAside = (wide === 'exactly' || least.width !== undefined) && !fills(one, 'width') && !(x === 'start' && (one.width.is === 'part' || isSameWide(one))), isBelow = (high === 'exactly' || least.height !== undefined) && !fills(one, 'height') && !(y === 'start' && (one.height.is === 'part' || (one.height.is === 'hug' && !isHighSeen(one)))), more = room ? { room } : {}
    if (!isAside && !isBelow) return { view: viewOf(kid, { in: 'box', across: 'start', wide, high, ...more }) }
    return standing(stack, x, y, viewOf(kid, { in: 'box', across: 'start', wide: looser(wide), high: looser(high), ...more }), inside)
  }
  const stackOf = (stack: Stack, inside: Inside): Held => {
    const [only, second] = stack.kids
    if (stack.folds) return { view: foldsOf(stack, inside) }
    if (!only) return {}
    // What a component is given can be several things.
    if (!second && !stack.scrolls && stack.wraps === undefined && !hasSlot(stack)) return boxOf(stack, only, inside)
    return { view: stack.is === 'column' ? columnOf(stack, inside) : needsLine(stack, inside.least) ? lineOf(stack, inside) : rowOf(stack, stack.scrolls ? { ...inside, wide: 'nothing' } : inside) }
  }
  /** Words in a box that is higher than they are stand where their author has them. */
  const wordsIn = (node: Words, inside: Inside): Held => {
    const view = words(node, node.means.heading !== undefined && node.means.label === undefined && !isPressed(node))
    return node.down && (inside.high === 'exactly' || node.least.height !== undefined) ? standing(node, node.align, node.down, view, inside) : { view }
  }
  const named = ({ means }: Node, name: string) => (means.label === undefined || means.silent ? { excludeFromSemantics: 'true' } : { [name]: says(means.label, means.made) })

  // -- What stands freely --
  const freeOf = ({ from, node }: Free, lines: Sides = NOWHERE): Dart => {
    const { width, height, least, most, pushes } = node, at = Object.fromEntries(SIDES.flatMap(side => { const one = from[side]; return one && 'px' in one ? [[side, one.px - lines[side]]] : [] })) as Partial<Record<(typeof SIDES)[number], number>>
    const shown = { ...node, pushes: {}, apart: NOWHERE } as Node, x = pushedBy(pushes.left, pushes.right, from.left ? 'start' : 'end'), y = pushedBy(pushes.top, pushes.bottom, from.top ? 'start' : 'end'), isIn = { ...node, apart: node.apart }
    if (width.is === 'part' || height.is === 'part' || SIDES.some(side => { const one = from[side]; return one && 'part' in one })) return pinned({ from, node: isIn, held: from.left !== undefined || from.top !== undefined } as Free, at, x, y)
    // What is as wide as all of it goes on beyond one end as far as it begins after the other. Words that can go on in the next line end where the box does.
    const isBound = width.is === 'hug' && canBreak(node), both = (low: number | undefined, high: number | undefined, size: Node['width'], bound: boolean) => (isFill(size) ? [low ?? -(high ?? 0), high ?? -(low ?? 0)] : bound ? [low ?? 0, high ?? 0] : [low, high])
    const [left, right] = both(at.left, at.right, width, isBound), [top, bottom] = both(at.top, at.bottom, height, false), isAcross = left !== undefined && right !== undefined, isDown = top !== undefined && bottom !== undefined
    const isAside = (isAcross && !fills(node, 'width')) || (isDown && !fills(node, 'height')), end = (is: boolean): Said => (!is ? 'nothing' : isAside ? 'at most' : 'exactly'), place: Place = { in: 'free', across: 'start', wide: end(isAcross), high: end(isDown) }
    const view = viewOf({ ...shown, apart: node.apart, least, most } as Node, place), child = isAside ? alignedAt(x, y, view) : view, sides = { left, top, right, bottom }
    return Object.values(sides).every(one => one === 0) ? made('Positioned.fill', { child }) : made('Positioned', { ...Object.fromEntries(Object.entries(sides).map(([side, one]) => [side, one !== undefined && px(one)])), child })
  }
  /** Where a part of a side says it. */
  const pinned = ({ from, node }: Free, at: Partial<Record<(typeof SIDES)[number], number>>, x: End, y: End): Dart => {
    const { width, height, least, most } = node, given: Record<string, Dart> = {}, shares: Record<string, Dart> = {}
    for (const side of SIDES) {
      const one = from[side], part = one && 'part' in one ? one.part : 0
      if (part) shares[side] = fine(part)
      if (one && (at[side] || !part)) given[side] = px(at[side] ?? 0)
    }
    for (const name of ['width', 'height'] as const) {
      const size = node[name]
      // Between two sides it is that by itself.
      if (size.is === 'fill' && !(name === 'width' ? from.left && from.right : from.top && from.bottom)) shares[name] = '1'
      if (size.is === 'part') { shares[name] = partOf(size, nameOf); if (size.and) given[name] = px(size.and) }
      if (size.is === 'fixed') given[name] = px(heldTo(node, name, size.px))
    }
    const own = (limits: Node['least']): Node['least'] => ({ ...(width.is !== 'fixed' && limits.width !== undefined ? { width: limits.width } : {}), ...(height.is !== 'fixed' && limits.height !== undefined ? { height: limits.height } : {}) })
    const area = areaOf(node), whole = { ...node, ...(area ? { at: area } : {}), pushes: {}, width: width.is === 'hug' ? width : FILLS, height: height.is === 'hug' ? height : FILLS, least: own(least), most: own(most) } as Node
    // Something that has a limit takes no more than that of the room it is given.
    const isLimited = (['width', 'height'] as const).some(name => node[name].is !== 'hug' && whole.most[name] !== undefined), view = viewOf(whole, { in: 'free', across: 'start', wide: width.is === 'hug' || isLimited ? 'at most' : 'exactly', high: height.is === 'hug' ? 'nothing' : isLimited ? 'at most' : 'exactly' })
    return made('Positioned.fill', { child: made('Pinned', { ...given, parts: Object.keys(shares).length > 0 && made('Parts', shares), child: isLimited ? alignedAt(x, y, view) : view }) })
  }

  // -- What something is, and how large --
  /** What a test calls the element with that mark. That of a component comes after the place that it stands at. */
  const toldAt = (mark: string): Dart => (!own ? quoted(mark) : live(mark ? `'$${TOLD}/${mark}'` : TOLD))
  /** What a size asks for that a box cannot say of itself. */
  const sizedBy = ({ limits, ratio, part, out }: Sized, view: Dart): Dart => {
    const shaped = ratio === undefined ? view : made('AspectRatio', { aspectRatio: thousandth(ratio), child: view }), held = ratio !== undefined && limits ? made('ConstrainedBox', { constraints: limits, child: shaped }) : shaped
    if (out) return made('OverflowBox', { ...(out.width === undefined ? {} : { minWidth: px(out.width), maxWidth: px(out.width) }), ...(out.height === undefined ? {} : { minHeight: px(out.height), maxHeight: px(out.height) }), alignment: 'Alignment.topLeft', fit: 'OverflowBoxFit.deferToChild', child: held })
    if (!part) return held
    if (part.width?.and || part.height?.and) return made('Part', { width: part.width && partOf(part.width, nameOf), height: part.height && partOf(part.height, nameOf), moreWidth: Boolean(part.width?.and) && px(part.width!.and!), moreHeight: Boolean(part.height?.and) && px(part.height!.and!), child: held })
    return made('FractionallySizedBox', { alignment: 'Alignment.topLeft', widthFactor: part.width && partOf(part.width, nameOf), heightFactor: part.height && partOf(part.height, nameOf), child: held })
  }
  /** What it is for whoever does not see it, and what a tap on it does. */
  const meant = (node: Node, view: Dart): Dart => {
    const { is, means: { heading, label, made: its, whole, done, by, silent, link, does } } = node, isPicture = is === 'picture' || is === 'drawing', name = label === undefined || isPicture || is === 'field' ? undefined : says(label, its)
    if (isPressed(node)) return made('Press', { onTap: does !== undefined && live(nameOf(does)), isLink: link !== undefined && 'true', label: name, child: view })
    if (silent) return isPicture ? view : made('ExcludeSemantics', { child: view })
    const isHeading = heading !== undefined && !(is === 'words' && label === undefined), value = done !== undefined && live(`percent(${by ? `share(${nameOf(by.takes)}, ${number(by.of)})` : fine(done)})`)
    if (!name && !isHeading && !value) return view
    // A name takes the place of the words in it, and goes before them where it is that of a group.
    const holds = isStack(node) || is === 'grid', isAlone = whole || (name !== undefined && (isHeading || !holds)), isGroup = (name !== undefined && !isAlone) && 'true'
    const said = made('Semantics', { container: isGroup, explicitChildNodes: isGroup, label: name, header: isHeading && 'true', value: value && !by ? quoted(`${Math.round(done! * 100)}%`) : value, excludeSemantics: isAlone && 'true', child: view })
    return isHeading && !isAlone && isStack(node) && node.kids.length > 1 ? made('MergeSemantics', { child: said }) : said
  }
  /** Something with all that it wears. */
  function dressed(node: Exclude<Node, Slot>, place: Place): Dart {
    const { look, mark, pad, over: above, under: below, width, height, least } = node, miss = missAt(node), sized = sizesOf(node, place), isScrolled = isStack(node) && node.scrolls, isPicture = node.is === 'picture' || node.is === 'drawing', area = areaOf(node)
    // A picture stays inside its own box by itself, and so does what goes on to the side.
    const worn = wornBy((isPicture || isScrolled) && !look.corners.some(Boolean) ? { ...look, cuts: false } : look, area, width.is === 'fixed' && height.is === 'fixed', paints, miss)
    const free = without(pad, worn.kept), rest = isEmpty(node) && height.is === 'fixed' && width.is !== 'hug' ? NOWHERE : free, isHug = isHugging(node, sized.wide), isTall = isReached(node, sized.high)
    const inside: Inside = { wide: isHug ? 'exactly' : sized.wide, high: isTall ? 'exactly' : sized.high, ...roomIn(node, narrow), least: leastIn(node, place, narrow) }
    let box: Box = { width: sized.width, height: sized.height, limits: sized.ratio === undefined ? sized.limits : undefined, padding: isApart(rest) ? insets(rest) : undefined, cuts: worn.corners || look.cuts ? (isPicture || isScrolled) && !worn.corners ? false : look.cuts : false, corners: worn.corners, behind: worn.behind, above: worn.above }
    const inner = ((): Held => {
      switch (node.is) {
        case 'row': case 'column': return stackOf(node, inside)
        case 'grid': return {}
        case 'words': return wordsIn(node, inside)
        case 'field': {
          if (isShown(node.kind)) return { view: field(node, undefined) }
          // A tap beside its words is one on the field, so it has that room itself.
          const { padding, ...bare } = box, room = area && node.kind !== 'long text' ? Math.max(0, (area.h - worn.kept.top - worn.kept.bottom - node.type.lead) / 2) : undefined
          box = bare
          return { view: field(node, room === undefined ? padding : insets({ ...rest, top: room, bottom: room })) }
        }
        case 'drawing': case 'picture': {
          // The box around a drawing says how large it is: it would find a width of its own for its height.
          if (node.is === 'drawing') {
            const { fit, x, y } = lying(node.svg), isOver = !look.cuts
            return { view: made('SvgPicture', { fit: fit !== 'contain' && fitOf(fit), alignment: !(x === 'center' && y === 'center') && sideAt(x, y), allowDrawingOutsideViewBox: isOver && 'true', ...named(node, 'semanticsLabel'), clipBehavior: isOver && 'Clip.none' }, [drawing(node)]) }
          }
          const file = node.picture
          if (file === undefined) return {}
          const svg = paints.svgs.get(file), fit = svg === undefined ? node.fit : drawnFit(svg, node.fit)
          if (svg !== undefined) return { view: made('SvgPicture', { fit: fit !== 'contain' && fitOf(fit), ...named(node, 'semanticsLabel') }, [paints.drawing(file)]) }
          const isPlain = !box.padding && !box.limits && !box.behind && !box.above && !above.length && !below.length, sizes = isPlain ? { width: box.width, height: box.height } : {}
          if (isPlain) box = { cuts: box.cuts, corners: box.corners }
          return { view: made('Image', { image: paints.picture(file), ...sizes, fit: fitOf(fit), ...named(node, 'semanticLabel') }) }
        }
      }
    })()
    let view = inner.view
    if (view && isHug) view = made('IntrinsicWidth', { child: view })
    if (view && isTall) view = made('IntrinsicHeight', { child: view })
    if (view && isScrolled) { view = made('SingleChildScrollView', { scrollDirection: 'Axis.horizontal', padding: box.padding, child: view }); box = { ...box, padding: undefined } }
    if (above.length || below.length || worn.things.length) {
      // What stands on it, or behind what it holds, changes nothing of how large it is.
      const held = view === undefined && !box.padding ? (box.width && box.height ? [] : [made('SizedBox.shrink', {})]) : [boxed({ padding: box.padding, at: inner.at, child: view })], isGiven = inside.wide === 'exactly' || inside.high === 'exactly' || least.width !== undefined || least.height !== undefined
      view = made('Stack', { clipBehavior: 'Clip.none', fit: isGiven && view !== undefined && 'StackFit.passthrough', children: listed([...worn.things, ...below.map(one => freeOf(one, worn.kept)), ...held, ...above.map(one => freeOf(one, worn.kept))]) })
      box = { ...box, padding: undefined }
    } else box = { ...box, at: inner.at }
    const whole = meant(node, boxed({ ...box, child: view })), { opacity, turn } = look, faint = opacity === 1 ? whole : made('Opacity', { opacity: thousandth(opacity), child: whole })
    const at = turn && (['x', 'y'] as const).map(name => (turn.about[name] === 0.5 ? 'center' : turn.about[name] === 0 ? 'start' : turn.about[name] === 1 ? 'end' : undefined)) as (End | undefined)[] | undefined
    const about = turn && at && !(at[0] === 'center' && at[1] === 'center') && (at[0] && at[1] ? `Alignment.${{ start: 'top', center: 'center', end: 'bottom' }[at[1]]}${{ start: 'Left', center: 'Center', end: 'Right' }[at[0]]}` : made('Alignment', {}, [thousandth(turn.about.x * 2 - 1), thousandth(turn.about.y * 2 - 1)]))
    const turned = turn ? made('Turned', { degrees: turn.degrees !== 0 && number(turn.degrees), scale: turn.scale !== 1 && thousandth(turn.scale), x: turn.x !== 0 && px(turn.x), y: turn.y !== 0 && px(turn.y), about, child: faint }) : faint
    // Nobody sees some sizes, and what holds such a thing can make it larger than it was.
    const isLooseHere = isLoose(node, place) || (place.wide === 'exactly' && isSameWide(node)), isLowHere = !isHighSeen(node) && (isFill(height) || (place.high === 'exactly' && height.is === 'hug'))
    return sizedBy(sized, tells && mark !== undefined ? made('Told', { wide: isLooseHere && 'false', high: isLowHere && 'false', child: turned }, [toldAt(mark)]) : turned)
  }
  /** What a box holds that neither says nor shows anything, and holds that alone. */
  const aloneIn = (node: Node, place: Place): Node | undefined => {
    if (!isStack(node) || node.kids.length !== 1 || hasSlot(node) || node.folds || node.scrolls || node.wraps !== undefined || !['column', 'row', 'box'].includes(place.in) || !isBare(node.look) || isApart(node.pad) || Object.keys(node.means).length > 0 || (tells && node.mark !== undefined)) return undefined
    const { width, height, limits, ratio, part, out } = sizesOf(node, place)
    if (width || height || limits || ratio || part || out) return undefined
    const kid = node.kids[0]!, isRow = node.is === 'row', x = isRow ? alongEnd(node.along) : endOf(kid.self ?? node.across), y = isRow ? endOf(kid.self ?? node.across) : alongEnd(node.along)
    if (x !== 'start' || y !== 'start' || Object.values(kid.pushes).some(Boolean)) return undefined
    // Where all of a room has to be filled, that would show on something that is smaller than the box around it.
    if ((place.wide === 'exactly' && !isFill(kid.width) && !isSameWide(kid)) || (place.high === 'exactly' && !isFill(kid.height) && (kid.height.is !== 'hug' || isHighSeen(kid)))) return undefined
    /** It takes the share of the box, where it fills that. */
    const sizeIn = (name: 'width' | 'height', isAll: boolean) => (isFill(kid[name]) || (isAll && isFill(node[name])) ? node[name] : kid[name])
    return { ...kid, self: place.across, width: sizeIn('width', place.wide === 'exactly'), height: sizeIn('height', place.high === 'exactly') }
  }
  /** A component has its look from its own view. Only its room there, and what it is given, is said of it. */
  const calledAt = (node: Node, use: Use, { component, slots: inside }: Slotted, place: Place): Dart => {
    const its = sizesOf(roomy(component), OWN), here = sizesOf(node, place), more = (name: 'width' | 'height' | 'limits') => (isSame(here[name], its[name]) ? undefined : here[name])
    const called = callOf(component, {
      use, says, own: takes, told: tells ? toldAt(use.at) : undefined, keeps: ({ keeps, ...start }, { name, of }) => keptBy(keeps, of, { ...start, ends: endsOf(component, name) }),
      shows: (slot, { nodes }) => { const at = inside.get(slot)!; return nodes.map(one => (at.in === 'line' ? lined(one, at) : viewOf(one, at))) },
    })
    return sizedBy(here, boxed({ width: more('width'), height: more('height'), limits: here.ratio === undefined ? more('limits') : undefined, child: called }))
  }
  const flat = (grid: Grid): Stack => ungridded(fitted(grid), (what, say) => missAt(grid)(what, say, 'approximated'))
  function rootOf(node: Node, place: Place): Dart {
    if (node.use?.is !== undefined) return calledAt(node, node.use, componentAt(node.use.is), place)
    if (node.is === 'grid') return rootOf(flat(node), place)
    return node.is === 'slot' ? spread(nameOf(node.takes)) : dressed(node.is === 'column' ? unshared(node) : node, place)
  }
  function viewOf(whole: Node, place: Place, isSoft = false): Dart {
    // What it is given has a room of its own at each of its places.
    if (whole.is === 'slot') { const { room, ...its } = place; slots.set(whole.takes, its); return spread(nameOf(whole.takes)) }
    const isUse = whole.use?.is !== undefined, node = whole.is === 'grid' && !isUse ? flat(whole) : whole, [its, around] = placing(node, place, isSoft)
    const alone = isUse || isApart(node.apart) || node.over.length || node.under.length ? undefined : aloneIn(node, its)
    if (alone) return viewOf(alone, place, isSoft)
    const from = kept.length, body = rootOf(node, its)
    if (own || linesIn(body) <= LONG) return around(apartBy(node.apart, body))
    const name = oncePart(`_${widgetFor(node.called ?? '') ?? 'Section'}`)
    parts.push({ name, body, kept: kept.splice(from) })
    return around(apartBy(node.apart, made(name, {})))
  }
  return { rootOf, freeOf, slots, parts, kept }
}

/** `taken` are the names that the file of the screen has already. */
export function writeScreen({ frame, body, over, under, components }: Screen, names: Names, missAt: (node: Node, own?: Component) => Miss, taken: readonly string[]): Written {
  const groups = new Map<string, Known>()
  /** Whoever uses one has to know where in it things stand, so it is written before that, with all the ways that its part looks. */
  const componentAt = (name: string): Slotted => {
    const { part } = components.find(one => one.name === name)!, known = groups.get(part)
    if (known) return known.drawn.find(one => one.component.name === name)!
    const drawn = components.filter(one => one.part === part).toSorted((a, b) => (a.name < b.name ? -1 : 1)).map((own): Slotted => {
      const { rootOf, slots, kept } = writing({ names, wide: frame.width, componentAt, missAt: node => missAt(node, own), own })
      return { component: own, body: rootOf(roomy(own), OWN), slots, kept }
    })
    groups.set(part, { part, drawn })
    return componentAt(name)
  }
  const { rootOf, freeOf, parts, kept } = writing({ names, wide: frame.width, componentAt, missAt, taken: [...taken, ...components.map(one => one.name)] })
  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).map(one => freeOf(one)), behind = free(under, false), above = free(over, false), { pushes, apart, most, width } = body
  const main = apartBy(apart, rootOf(body, { in: 'box', across: 'start', wide: 'at most', high: 'nothing', room: { w: frame.width, least: NARROWEST } }))
  // On a wider screen a page that is only so wide stands where its margins send it.
  const placed = most.width !== undefined || width.is === 'fixed' ? alignedAt(pushedBy(pushes.left, pushes.right, 'start'), 'start', main) : main
  const page = behind.length || above.length ? made('Stack', { clipBehavior: 'Clip.none', children: listed([...behind, placed, ...above]) }) : placed, inPage = kept.length, held = { under: free(under, true), over: free(over, true) }
  return { page, kept: kept.slice(0, inPage), parts, held: { ...held, kept: kept.slice(inPage) }, groups: [...groups.values()] }
}
