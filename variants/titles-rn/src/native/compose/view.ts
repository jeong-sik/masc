// Writes the code of a screen in Jetpack Compose from its tree, and that of the
// components that it is made of.
import type { Area } from '../../eyes/layout.ts'
import { type Choices, choicesOf } from '../choices.ts'
import { block, call, type Code, either, fine, naming, number, openedAs } from '../code.ts'
import { alongEnd, endOf, pushedBy } from '../ends.ts'
import { isHeaped, isShared } from '../rows.ts'
import { BARE, type Component, type Drawing, type Edges, eitherWay, type Field, FILLS, type Free, type Grid, HUGS, isStack, NARROWEST, type Node, nodesIn, NOWHERE, type Screen, type Slot, type Stack, type Use } from '../screen.ts'
import { type Choice, chosenIn, isChoice, isCovered, isEmpty, isFill, isHighSeen, isOpening, isPressed, isWritten, kidsOf, liftOf } from '../seen.ts'
import type { Miss } from '../styles.ts'
import { isThrough, tellPressed } from '../touches.ts'
import { eitherOf, isTurning } from '../turning.ts'
import { dp, type Links, made, nameFor, quoted, viewFor, worn } from './code.ts'
import { callOf, type Drawn, tapOf, TOLD } from './component.ts'
import { ACROSS_COLUMN, ACROSS_FLEX, ACROSS_ROW, ALONG, cornerOf, placedBy, spaced } from './ends.ts'
import { griddedIn, plainly } from './grid.ts'
import { linksOf, scaleOf } from './looks.ts'
import { LONG, piecesOf } from './pieces.ts'
import { remembering } from './remembered.ts'
import { heldTo, isLoose, paddingOf, partOf, type Place, roomIn, sizesOf, softIn } from './room.ts'
import type { Ink, Theme } from './theme.ts'
import { type Draw, wording } from './words.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly ink: Ink
  readonly face: Theme['face']
  readonly drawing: (drawing: Drawing) => string
  /** What paints the picture of that file. */
  readonly picture: (file: string) => string
  /** Whether every view tells where it came to lie, for a test. */
  readonly tells: boolean
}
/** `on` is what has to be around it, where it is only some of the things that stand there. */
export interface Part { readonly name: string; readonly on?: string; readonly code: Code }
/** The ways that one part of the design looks. They are in a file together. */
export interface Group { readonly part: string; readonly drawn: readonly Drawn[] }
/** `held` is what stays on the screen while the page moves, behind it and on it. */
export interface Written { readonly page: Draw; readonly parts: readonly Part[]; readonly held: { readonly under: Code; readonly over: Code }; readonly groups: readonly Group[] }

/** What is only there while that is so. */
const shownWhile = (name: string, held: Code): Code => block(`if (${name})`, held)
const REST = 'Spacer(Modifier.weight(1f))', FLEX_REST = 'Spacer(Modifier.flex { grow(1f) })'
/** Nothing but what it wears. A Spacer draws none of that where it only says how high it is at least. */
const blank: Draw = (links, on) => made('Box', [worn(links, on, '') ?? 'Modifier'])
const SIDES = [['left', 'start'], ['top', 'top'], ['right', 'end'], ['bottom', 'bottom']] as const
/** Where a component stands is for whoever uses it to say. */
const OWN: Place = { in: 'own', across: 'start', hugs: false }
/** What lets something say how it is set there. */
const SCOPES: Readonly<Record<Place['in'], string | undefined>> = { 'column': 'ColumnScope', 'flex column': 'FlexBoxScope', 'row': 'RowScope', 'flex': 'FlexBoxScope', 'grid': 'GridScope', 'box': undefined, 'free': undefined, 'own': undefined }

/** Where it came to lie, or how large it says it is. */
const areaOf = ({ at, width, height }: Node): Area | undefined => at ?? (width.is === 'fixed' && height.is === 'fixed' ? { x: 0, y: 0, w: width.px, h: height.px } : undefined)
/** What can be larger at some of its places than what it holds says where that stands then. */
const roomy = ({ body, fills }: Component): Node => ({ ...body, least: { ...Object.fromEntries(fills.map(side => [side, 0])), ...body.least } })
const hasSlot = ({ kids }: Stack): boolean => kids.some(kid => kid.is === 'slot')
/** What the slider goes from and to that a component has under that name. */
const endsOf = ({ body }: Component, name: string): Field['ends'] => nodesIn(body).find((one): one is Field => one.is === 'field' && one.keeps === name)?.ends

/** A component with where in it things stand that it is given. */
interface Slotted extends Drawn { readonly slots: ReadonlyMap<string, Place> }
interface Known extends Group { readonly drawn: readonly Slotted[] }
interface Around { readonly names: Names; readonly choices: Choices; /** The width of the frame. */ readonly wide: number; readonly componentAt: (name: string) => Slotted; readonly missAt: (node: Node) => Miss; /** The component that this is the view of. */ readonly own?: Component; /** Names that its pieces cannot have. */ readonly taken?: readonly string[] }
interface Writing { /** What keeps which one of these groups is on. Somebody asks for that before anything of them is written. */ readonly keeping: (groups: readonly string[]) => Code; readonly rootOf: (node: Node, place: Place) => Draw; /** `isBar` stays on the screen, over the page. */ readonly freeOf: (one: Free, edges?: Edges, isBar?: boolean) => Code; readonly slots: ReadonlyMap<string, Place>; readonly parts: readonly Part[] }

function writing({ names: { ink, face, drawing, picture, tells }, choices, wide: frame, componentAt, missAt, own, taken = [] }: Around): Writing {
  const parts: Part[] = [], once = naming(), oncePart = naming(), slots = new Map<string, Place>(), chosen = new Map<string, string>(), takes = own?.takes ?? [], { remember, closable } = remembering(), { says, words, field, keptBy } = wording({ ink, face, once, chosen, takes, remember }, missAt), narrow = NARROWEST / frame
  /** What the code calls whether the part is open whose title it writes, and the name of that which is only there for titles. */
  let isOpen = '', told = ''
  for (const name of ['modifier', ...takes.map(one => one.name)]) once(name)
  for (const name of taken) oncePart(name)

  const keeping: Writing['keeping'] = groups => groups.filter(among => !chosen.has(among)).map(among => {
    const name = once(nameFor(among) ?? 'choice')
    chosen.set(among, name)
    return `var ${name} by rememberSaveable { mutableStateOf(${quoted(choices.first(among))}) }`
  })
  /** A piece of a component would not know what that is given, one of a group not which of them is on, one of what closes not what is remembered before that, and one of a title not whether its part is open. */
  const isHere = (one: Node | undefined): boolean => own !== undefined || (one !== undefined && (choices.isTorn(one) || choices.isClosable(one) || isTurning(one)))
  /** Things that stand beside each other in something, in several functions where they are many. What is said before the first of these `nodes` is no thing. */
  const together = (on: string, node: Node, nodes: readonly Node[], kids: readonly Code[]): Code => piecesOf(kids, i => isHere(nodes[i - kids.length + nodes.length])).flatMap(({ code, stays }) => {
    if (stays) return code
    const name = oncePart(`${viewFor(node.called ?? '') ?? 'Section'}Part`)
    parts.push({ name, on, code })
    return [`${name}()`]
  })

  // -- Rows and columns --
  /** What something opens in it lies over what comes after it. */
  const lifting = (kids: readonly Node[], i: number): Links => { const lift = liftOf(kids, i); return lift ? [`.zIndex(${lift}f)`] : [] }
  const rowOf = (row: Stack): Draw => {
    const { kids, across, width, least } = row, soft = softIn(row, frame), isFull = kids.some(kid => isFill(kid.width)), { room } = row.scrolls ? {} as Pick<Place, 'room'> : roomIn(row, narrow)
    let taken = 0
    const held = together('RowScope', row, kids, kids.map((kid, i) => {
      const { left, right } = isFull ? {} as Node['pushes'] : kid.pushes, place: Place = { in: 'row', across, hugs: false, ...(room ? { room: { ...room, w: room.w - taken, least: room.least - taken } } : {}) }
      taken += (kid.at?.w ?? 0) + kid.apart.left + kid.apart.right + row.gap
      return [...(left ? [REST] : []), ...viewOf(kid, place, kid === soft, lifting(kids, i)), ...(right ? [REST] : [])]
    }))
    return (links, on) => made('Row', [worn(links, on, ''), spaced(row, width.is !== 'hug' || least.width !== undefined), (across === 'center' || across === 'end') && `verticalAlignment = Alignment.${ACROSS_ROW[across]}`], held)
  }
  /** Things that give way to each other, or go on in the next line. */
  const flexOf = (row: Stack): Draw => {
    const { kids, gap, along, across, wraps } = row, isHigh = across !== 'stretch' || hasSlot(row) || kids.some(kid => isFill(kid.height) && isHighSeen(kid)), isFull = kids.some(kid => isFill(kid.width))
    const config = [
      ...(wraps === undefined ? [] : ['wrap(FlexWrap.Wrap)']), ...(wraps !== undefined && wraps !== gap ? [`gap(row = ${dp(wraps)}, column = ${dp(gap)})`] : gap ? [`gap(${dp(gap)})`] : []),
      ...(along === 'start' ? [] : [`justifyContent(FlexJustifyContent.${ALONG[along]})`]), ...(across === 'start' || !isHigh ? [] : [`alignItems(FlexAlignItems.${ACROSS_FLEX[across]})`]),
    ]
    const held = together('FlexBoxScope', row, kids, kids.map((kid, i) => { const { left, right } = isFull ? {} as Node['pushes'] : kid.pushes; return [...(left ? [FLEX_REST] : []), ...viewOf(kid, { in: 'flex', across: isHigh ? across : 'start', hugs: false }, false, lifting(kids, i)), ...(right ? [FLEX_REST] : [])] }))
    return (links, on) => made('FlexBox', [worn(links, on, ''), config.length > 0 && { head: 'config =', held: config }], held)
  }
  const columnOf = (column: Stack): Draw => {
    const { kids, gap, across, height, least } = column, hasRoom = height.is !== 'hug' || least.height !== undefined, isFlex = hasRoom && isHeaped(column), rest = isFlex ? FLEX_REST : REST, place: Place = { in: isFlex ? 'flex column' : 'column', across, hugs: !hasRoom, ...roomIn(column, narrow) }
    const held = together(isFlex ? 'FlexBoxScope' : 'ColumnScope', column, kids, kids.map((kid, i) => [...(hasRoom && kid.pushes.top ? [rest] : []), ...viewOf(kid, place, false, lifting(kids, i)), ...(hasRoom && kid.pushes.bottom ? [rest] : [])]))
    if (isFlex) return (links, on) => made('FlexBox', [worn(links, on, ''), { head: 'config =', held: ['direction(FlexDirection.Column)', ...(gap ? [`gap(${dp(gap)})`] : []), ...(across === 'center' || across === 'end' ? [`alignItems(FlexAlignItems.${ACROSS_FLEX[across]})`] : [])] }], held)
    return (links, on) => made('Column', [worn(links, on, ''), spaced(column, hasRoom), (across === 'center' || across === 'end') && `horizontalAlignment = Alignment.${ACROSS_COLUMN[across]}`], held)
  }
  /** One thing alone stands somewhere in what holds it. */
  const boxOf = (stack: Stack, kid: Node, around = (held: Code): Code => held): Draw => {
    const { is, along, across, height, least } = stack, { self = across, pushes } = kid, isRow = is === 'row', isHug = height.is === 'hug'
    const x = pushedBy(pushes.left, pushes.right, isRow ? alongEnd(along) : endOf(self)), y = pushedBy(pushes.top, pushes.bottom, isRow ? endOf(self) : alongEnd(along)), corner = cornerOf(x, y)
    const held = viewOf(eitherWay(kid, one => ({ ...one, pushes: {} })), { in: 'box', hugs: isHug, ...(isRow ? { across: 'start' } : { across, alone: true }), ...roomIn(stack, narrow) }), isReached = isHug && least.height !== undefined && isFill(kid.height) && isFill(kid.width) && isHighSeen(kid)
    return (links, on) => made('Box', [worn(links, on, ''), corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`, isReached && 'propagateMinConstraints = true'], around(held))
  }
  /** What `write` makes of the title of something that opens. One that changes with that is told of it, `by` a name that nothing else has. */
  const titled = <T>(title: Node, write: () => T, opened?: string): { readonly head: T; readonly by: string } => {
    const before = isOpen, by = opened === undefined && isTurning(title) ? (told ||= once('isOpen')) : ''
    isOpen = opened ?? by
    const head = write()
    isOpen = before
    return { head, by }
  }
  /** `opened` keeps whether somebody has opened it, where something opens over what is around it. */
  const foldsOf = (stack: Stack, opened?: string): Draw => {
    const { kids: [title, ...rest], folds, gap, across } = stack, place: Place = { in: 'column', across, hugs: true }, { head, by } = title ? titled(title, () => viewOf(title, { ...place, in: 'box', ...(opened === undefined ? {} : { alone: true }) }), opened) : { head: [], by: '' }, write = () => together('ColumnScope', stack, rest, rest.map((kid, i) => viewOf(kid, place, false, lifting(rest, i))))
    if (opened !== undefined) {
      const held = write(), button = (around: Code): Draw => (links, on) => made('Box', [worn([...links, `.opens(${opened}) { ${opened} = it }`], on, ''), 'propagateMinConstraints = true'], around)
      if (title && !held.length && across !== 'stretch') return titled(title, () => boxOf(stack, title, around => button(around)([], 'Modifier')), opened).head
      return held.length ? (links, on) => made('Column', [worn(links, on, ''), gap !== 0 && `verticalArrangement = Arrangement.spacedBy(${dp(gap)})`], [...button(head)([], 'Modifier'), ...shownWhile(opened, held)]) : button(head)
    }
    const [before, held] = closable(write)
    return (links, on) => [...before, ...made('Folds', [{ head: 'title =', takes: by, held: head }, worn(links, on), folds === 'open' && 'isOpen = true', gap !== 0 && `gap = ${dp(gap)}`], held)]
  }
  const stackOf = (stack: Stack, opened?: string): Draw => {
    const [only, second] = stack.kids
    if (stack.folds) return foldsOf(stack, opened)
    if (!only) return blank
    // What a component is given can be several things, and nobody knows whether they have to give way to each other.
    if (!second && !stack.scrolls && stack.wraps === undefined && !hasSlot(stack)) return boxOf(stack, only)
    return stack.is === 'column' ? columnOf(stack) : isShared(stack) || (hasSlot(stack) && !stack.scrolls) ? flexOf(stack) : rowOf(stack)
  }

  const gridOf = (grid: Grid): Draw => {
    const { config, props, cells } = griddedIn(grid, missAt), nodes = cells.map(cell => cell.node), held = together('GridScope', grid, nodes, [...props.map(one => [one]), ...cells.map(({ node, at }, i) => viewOf(node, { in: 'grid', across: 'start', hugs: false }, false, [...at, ...lifting(nodes, i)]))])
    return (links, on) => made('Grid', [{ head: 'config =', held: config }, worn(links, on)], held)
  }

  // -- What stands freely --
  const freeOf: Writing['freeOf'] = (one, edges = {}, isBar = false) => {
    const ways = eitherOf(one.node, node => freeOf({ ...one, node }, edges, isBar))
    if (ways) return either(`(${isOpen})`, ways)
    const { from, node, opens } = one, { width, height, least, most, pushes } = node, given: string[] = [], parts: string[] = [], edge = (side: keyof Edges) => edges[side]?.width ?? 0
    const isPart = width.is === 'part' || height.is === 'part' || SIDES.some(([side]) => { const at = from[side]; return at && 'part' in at })
    for (const [side, name] of SIDES) {
      const at = from[side]
      if (!at) continue
      // A part of a side is one of the room inside the edges.
      const part = 'part' in at ? at.part : 0, px = 'px' in at ? at.px - (isPart ? edge(side) : 0) : at.and ?? 0
      if (part) parts.push(`${name} = ${fine(part)}f`)
      if (px || !part) given.push(`${name} = ${dp(px)}`)
    }
    const told = (name: 'width' | 'height') => {
      const size = node[name]
      // Between two sides it is that by itself.
      if (size.is === 'fill' && !(name === 'width' ? from.left && from.right : from.top && from.bottom)) parts.push(`${name} = 1f`)
      if (size.is === 'part') parts.push(`${name} = ${partOf(size)}`)
      if (size.is === 'fixed' || (size.is === 'part' && size.and)) given.push(`${name} = ${dp(size.is === 'fixed' ? heldTo(node, name, size.px) : size.and!)}`)
    }
    told('width')
    told('height')
    const own = (limits: Node['least']): Node['least'] => ({ ...(width.is !== 'fixed' && limits.width !== undefined ? { width: limits.width } : {}), ...(height.is !== 'fixed' && limits.height !== undefined ? { height: limits.height } : {}) })
    const at = areaOf(node), whole: Node = { ...node, ...(at ? { at } : {}), width: width.is === 'hug' ? width : FILLS, height: height.is === 'hug' ? height : FILLS, least: own(least), most: own(most), ...(opens || isBar ? { through: 'nothing' as const } : {}) }
    // Something that has a limit takes no more than that of the room it is given.
    const isLimited = (['width', 'height'] as const).some(name => node[name].is !== 'hug' && (whole.least[name] ?? whole.most[name]) !== undefined), corner = cornerOf(pushedBy(pushes.left, pushes.right, from.left ? 'start' : 'end'), pushedBy(pushes.top, pushes.bottom, from.top ? 'start' : 'end'))
    const held = isLimited ? made('Box', [corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`], viewOf(whole, { in: 'box', across: 'start', hugs: height.is === 'hug' })) : viewOf(whole, { in: 'free', across: 'start', hugs: false })
    return made('Pinned', [...given, parts.length > 0 && `parts = Parts(${parts.join(', ')})`, worn(isPart ? paddingOf({ top: edge('top'), right: edge('right'), bottom: edge('bottom'), left: edge('left') }) : [])], held)
  }

  /** What it is for whoever does not see it. */
  const saidBy = ({ is, means: { heading, label, made: its, whole, done, by, silent } }: Node): Links => {
    // A picture is called something where it is made, and one that has no name says nothing.
    const isShown = is === 'picture' || is === 'drawing', holds = is === 'row' || is === 'column' || is === 'grid'
    if (silent) return isShown ? [] : ['.clearAndSetSemantics {}']
    const all = [...(heading === undefined ? [] : ['heading()']), ...(label === undefined || isShown || is === 'field' ? [] : [`contentDescription = ${says(label, its)}`]), ...(done === undefined ? [] : [`progressBarRangeInfo = ProgressBarRangeInfo(${partOf({ is: 'part', of: done, ...(by ? { by } : {}) })}, 0f..1f)`])]
    return all.length ? [`.${whole ? 'clearAndSetSemantics' : holds && heading !== undefined ? 'semantics(mergeDescendants = true)' : 'semantics'} { ${all.join('; ')} }`] : []
  }
  /** Something without what it wears and where it stands. */
  const drawOf = (node: Exclude<Node, Slot>, opened?: string): Draw => {
    switch (node.is) {
      case 'row': case 'column': return stackOf(node, opened)
      case 'grid': return gridOf(node)
      // Words in a box that is higher than they are, or lower, stand where their author has them.
      case 'words': return node.down && (node.height.is !== 'hug' || node.least.height !== undefined) ? (links, on) => words(node)([...links, node.down === 'center' ? '.wrapContentHeight(unbounded = true)' : '.wrapContentHeight(Alignment.Bottom, unbounded = true)'], on) : words(node)
      case 'field': return field(node)
      case 'drawing': return (links, on) => made('Image', [`Drawings.${drawing(node)}`, calling(node), worn(links, on)])
      case 'picture': return node.picture === undefined ? blank : (links, on) => made('Image', [picture(node.picture!), calling(node), worn(links, on), node.fit !== 'contain' && `contentScale = ${scaleOf(node.fit)}`])
    }
  }
  const calling = ({ means }: Node): string => (means.label === undefined || means.silent ? 'null' : says(means.label, means.made))

  /** What a test calls the element with that mark. That of a component comes after the place that it stands at. */
  const toldAt = (mark: string): string => (!own ? quoted(mark) : mark ? `"$${TOLD}/${mark}"` : TOLD)
  /** Which of its sides nobody sees the end of, so that it does not matter how long they are. */
  const unseenIn = (node: Node, place: Place): readonly string[] => [...(isLoose(node, place) ? ['wide = false'] : []), ...(isFill(node.height) && !isHighSeen(node) ? ['high = false'] : [])]
  /** How large something is, how it looks, and what it is for. */
  const wearsOf = (node: Node, place: Place): { readonly room: Links; readonly shown: Links; readonly said: Links } => {
    const { look, mark } = node, isTapped = isPressed(node), isTouched = isTapped || isChoice(node)
    tellPressed(node, missAt(node))
    // A picture stays inside its own box by itself.
    const seen = (node.is === 'picture' || node.is === 'drawing') && !look.corners.some(Boolean) ? { ...look, cuts: false } : look
    return {
      room: [...sizesOf(node, place), ...(tells && mark !== undefined ? [`.${call('tells', [toldAt(mark), ...unseenIn(node, place)])}`] : [])],
      shown: linksOf(seen, areaOf(node), { ink, picture }, { taps: isTouched, covered: isCovered(node) }, missAt(node)),
      said: [...(isTapped ? [node.means.does === undefined ? `.clickable(${node.means.disabled ? 'enabled = false, ' : ''}role = Role.Button) {}` : `.clickable(role = Role.Button, onClick = ${tapOf(node.means.does)})`] : []), ...saidBy(node), ...(isStack(node) && node.scrolls ? ['.horizontalScroll(rememberScrollState())'] : [])],
    }
  }
  /** Something without what the box around it wears. */
  const bareOf = (node: Exclude<Node, Slot>) => ({ ...node, look: BARE, over: [], under: [], means: {}, apart: NOWHERE, pushes: {} }) as Exclude<Node, Slot>
  /** A list shows what is chosen of it, and all of that opens it. */
  const choosing = (list: Choice, place: Place): Draw => {
    const { look, over: above, under: below, pad, means, keeps, kind, called, value: text, on: isOn, offers = [] } = list, { room, shown, said } = wearsOf(list, place), { before, now, change } = keptBy(keeps, kind, { called: means.label ?? called, text, on: isOn })
    const held = [...below.flatMap(one => freeOf(one, look.edges)), ...drawOf(bareOf(chosenIn(list, now)))(paddingOf(pad), 'Modifier'), ...above.flatMap(one => freeOf(one, look.edges))]
    return (links, on) => [...before, ...made('Choice', [now, `listOf(${offers.map(({ text, made: its }) => says(text, its)).join(', ')})`, change, worn([...links, ...room, ...shown, ...said], on), means.label !== undefined && `name = ${says(means.label, means.made)}`, means.disabled && 'enabled = false'], held)]
  }
  /** Something with all that it wears. */
  function dressed(node: Exclude<Node, Slot>, place: Place): Draw {
    if (isChoice(node)) return choosing(node, place)
    const { look, over: above, under: below, pad, height, width } = node, { room, shown, said } = wearsOf(node, place), own = [...room, ...shown, ...said]
    // Something with nothing in it is as large as what it keeps free, unless it has a size.
    const inside = isEmpty(node) && height.is === 'fixed' && width.is !== 'hug' ? [] : paddingOf(pad)
    if (!above.length && !below.length) {
      // What is around what somebody writes is of the field, which takes a finger there as well.
      const [draw, wears] = isWritten(node) ? [field(node, [...shown, ...inside]), [...room, ...said]] : [drawOf(node), [...own, ...inside]]
      return (links, on) => draw([...links, ...wears], on)
    }
    // What stands on it, or behind what it holds, changes nothing of how large it is.
    const bare = bareOf(node), opened = isOpening(node) && isStack(node) ? { name: once(openedAs(nameFor(node.called ?? ''))), first: node.folds === 'open' } : undefined
    const free = (all: readonly Free[]) => all.flatMap(one => (one.opens && opened ? shownWhile(opened.name, freeOf(one, look.edges)) : freeOf(one, look.edges)))
    const write = () => { const inner = isEmpty(node) ? [] : isWritten(bare) ? field(bare, inside)([], 'Modifier') : drawOf(bare, opened?.name)(inside, 'Modifier'); return { inner, held: [...free(below), ...inner, ...free(above)] } }
    const [before, { inner, held }] = opened ? closable(write, [`var ${opened.name} by rememberSaveable { mutableStateOf(${opened.first}) }`]) : [[], write()] as const
    return (links, on) => [...before, ...made('Box', [worn([...links, ...own, ...(inner.length ? [] : inside)], on, ''), inner.length > 0 && 'propagateMinConstraints = true'], held)]
  }
  /** What a box holds that neither says nor shows anything, and holds that alone. */
  const aloneIn = (node: Node, { in: way, across }: Place): Node | undefined => {
    if (!isStack(node) || node.kids.length !== 1 || hasSlot(node) || node.folds || node.scrolls || node.wraps !== undefined || !['column', 'row', 'box'].includes(way)) return undefined
    const kid = node.kids[0]!, { pushes } = kid, isRow = node.is === 'row', x = isRow ? alongEnd(node.along) : endOf(kid.self ?? node.across), y = isRow ? endOf(kid.self ?? node.across) : alongEnd(node.along)
    if (kid.instead || x !== 'start' || y !== 'start' || Object.values(pushes).some(Boolean)) return undefined
    return { ...kid, self: across, ...(isFill(kid.width) && node.width.is === 'hug' ? { width: HUGS } : {}), ...(isFill(kid.height) && node.height.is === 'hug' ? { height: HUGS } : {}) }
  }
  /** A component has its look from its own view. Only its room there, and what it is given, is said of it. */
  const calledAt = (node: Node, use: Use, { component, slots: inside }: Slotted, place: Place): Draw => {
    const has = new Set(sizesOf(roomy(component), OWN)), sizes = sizesOf(node, place).filter(link => !has.has(link))
    const before: string[] = [], called = callOf(component, {
      use, says, takes, told: tells ? toldAt(use.at) : undefined, keeps: ({ keeps, ...start }, { name, of }) => keptBy(keeps, of, { ...start, ends: endsOf(component, name) }),
      shows: (slot, { nodes }) => {
        const write = () => nodes.flatMap(one => viewOf(one, inside.get(slot)!))
        if (!nodes.some(choices.isClosable)) return write()
        const [its, held] = closable(write)
        before.push(...its)
        return held
      },
    })
    return (links, on) => [...before, ...called(worn([...links, ...sizes], on))]
  }
  function rootOf(node: Node, place: Place): Draw {
    if (node.use?.is !== undefined) return calledAt(node, node.use, componentAt(node.use.is), place)
    return node.is === 'slot' ? () => [`${node.takes}()`] : dressed(node, place)
  }
  /** `outside` is what the grid around it says of it. */
  function viewOf(whole: Node, place: Place, isSoft = false, outside: Links = []): Code {
    const ways = eitherOf(whole, one => viewOf(one, place, isSoft, outside))
    if (ways) return either(`(${isOpen})`, ways)
    // What it is given has a room of its own at each of its places.
    if (whole.is === 'slot') { const { room, ...its } = place; slots.set(whole.takes, its) }
    const isUse = whole.use?.is !== undefined, node = whole.is === 'grid' && !isUse ? plainly(whole, missAt) : whole, isStop = node.through === 'nothing' && (!isPressed(node) || node.means.disabled)
    // A finger on a place in it that does nothing would reach what it lies over.
    const outer = [...outside, ...placedBy(node, place, isSoft), ...paddingOf(node.apart), ...(isStop ? ['.pointerInput(Unit) {}'] : [])]
    const alone = isUse || outer.length || node.over.length || node.under.length || Object.values(wearsOf(node, place)).some(all => all.length) || paddingOf(node.pad).length ? undefined : aloneIn(node, place)
    if (alone) return viewOf(alone, place)
    const kept = remember(keeping(choices.begunIn(whole))), draw = rootOf(node, place), code = [...kept, ...draw(outer, 'Modifier')]
    if (code.length <= LONG || isHere(whole)) return code
    const name = oncePart(viewFor(node.called ?? '') ?? 'Section')
    parts.push({ name, code: [...kept, ...draw([], 'modifier')] })
    return made(name, [worn(outer, 'Modifier', '')])
  }

  return { keeping, rootOf: (node, place) => rootOf(node.is === 'grid' && node.use?.is === undefined ? plainly(node, missAt) : node, place), freeOf, slots, parts }
}

/** `taken` are the names that the file of the screen has already. */
export function writeScreen(screen: Screen, names: Names, missAt: (node: Node, own?: Component) => Miss, taken: readonly string[]): Written {
  const { frame, body, over, under, components } = screen, choices = choicesOf(screen), groups = new Map<string, Known>()
  /** Whoever uses one has to know where in it things stand, so it is written before that, with all the ways that its part looks. */
  const componentAt = (name: string): Slotted => {
    const { part } = components.find(one => one.name === name)!, known = groups.get(part)
    if (known) return known.drawn.find(one => one.component.name === name)!
    const drawn = components.filter(one => one.part === part).toSorted((a, b) => (a.name < b.name ? -1 : 1)).map((own): Slotted => {
      const { rootOf, slots } = writing({ names, choices, wide: frame.width, componentAt, missAt: node => missAt(node, own), own }), code = rootOf(roomy(own), OWN)([], 'modifier')
      return { component: own, code, slots, scopes: new Map([...slots].map(([slot, place]) => [slot, SCOPES[place.in]])) }
    })
    groups.set(part, { part, drawn })
    return componentAt(name)
  }
  const { keeping, rootOf, freeOf, parts } = writing({ names, choices, wide: frame.width, componentAt, missAt, taken: [...taken, ...components.map(one => one.name)] })
  const kept = keeping([...choices.across([body, ...[...under, ...over].flatMap(one => (one.held ? [] : [one.node]))]), ...choices.begunIn(body)])
  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).flatMap(one => freeOf(one, {}, isHeld && all === over && !isThrough(one.node))), behind = free(under, false), above = free(over, false)
  const root = body, { pushes, apart } = root, main = rootOf(root, { in: 'box', across: 'start', hugs: true })
  // On a wider screen a page that is only so wide stands where its margins send it.
  const isNarrow = root.most.width !== undefined || root.width.is === 'fixed', corner = cornerOf(pushedBy(pushes.left, pushes.right, 'start'), 'start')
  const page: Draw = (links, on) => [...kept, ...(behind.length || above.length || isNarrow ? made('Box', [worn(isNarrow ? [...links, '.fillMaxWidth()'] : links, on, ''), isNarrow && corner !== 'Alignment.TopStart' && `contentAlignment = ${corner}`], [...behind, ...main(paddingOf(apart), 'Modifier'), ...above]) : main([...links, ...paddingOf(apart)], on))]
  return { page, parts, held: { under: free(under, true), over: free(over, true) }, groups: [...groups.values()] }
}
