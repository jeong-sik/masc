// Writes the code of a screen in SwiftUI from its tree, and that of the
// components that it is made of.
import { type Choices, choicesOf } from '../choices.ts'
import { block, call, type Code, either, fine, indented, naming, number, openedAs } from '../code.ts'
import { sideOf, TICK } from '../fields.ts'
import { type Across, BARE, type Component, type Drawing, type Edges, eitherWay, type End, type Field, type FieldKind, FILLS, type Free, type Grid, type Inset, leadOf, type Made, type Node, nodesOf, type Part, type Row, type Run, type Screen, type Share, type Sides, type Size, type Slot, type Stack, type Track, type Type, type Use, type Words } from '../screen.ts'
import { type Choice, chosenIn, isChoice, isCovered, isEmpty, isFill, isHeldWritten, isHighSeen, isLettered, isLinked, isOpening, isWritten, kidsOf, leastOf, liftOf } from '../seen.ts'
import { canBreak, spillOf } from '../rows.ts'
import type { Miss } from '../styles.ts'
import { tellWorn } from '../touches.ts'
import { eitherOf, isTurning } from '../turning.ts'
import { changed, nameFor, quoted } from './code.ts'
import { callOf, doubleOf, type Drawn, FILLS_BY, TOLD, type Views, wordsBy } from './component.ts'
import { type Ink, wornBy } from './looks.ts'
import { baseOf, hasWords, isShared, type Measures, measuring, type Way } from './measure.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly ink: Ink
  readonly face: (type: Type) => string
  readonly drawing: (drawing: Drawing) => string
  /** The view that shows the picture of that file. */
  readonly picture: (file: string) => string
  /** Whether every view tells where it came to lie, for a test. */
  readonly tells: boolean
}
/** What a view of a page shows, with those that have a name of their own in it, and what it keeps. */
interface Kept { readonly views: readonly Views[]; readonly states: readonly string[] }
/** `held` is what stays on the screen while the page moves, on the page and behind it. It is in another view than the page. */
export interface Written extends Kept { readonly body: Code; readonly held: Kept & { readonly over: Code; readonly under: Code }; readonly components: readonly Drawn[] }

/** What a screen calls how far the box of the field that somebody writes in goes on below its line. */
export const EDGE = 'fieldEdge'
/** So many lines of one view are easier to read, and to check for the compiler, under a name of their own. */
const LONG = 26
/** The longest line that is written where it can as well be several. */
const WIDE = 120
const ACROSS_ROW: Readonly<Record<Across, string>> = { start: '.top', center: '.center', end: '.bottom', stretch: '.top', baseline: '.firstTextBaseline' }
const ACROSS_COLUMN: Readonly<Record<Across, string>> = { start: '.leading', center: '.center', end: '.trailing', stretch: '.leading', baseline: '.leading' }
const LEVELS = 6
const X = { start: 'leading', center: '', end: 'trailing' } as const, Y = { start: 'top', center: '', end: 'bottom' } as const

const corner = (x: End, y: End): string => { const [a, b] = [Y[y], X[x]]; return `.${a && b ? a + b[0]!.toUpperCase() + b.slice(1) : a || b || 'center'}` }
const endOf = (across: Across): End => (across === 'center' || across === 'end' ? across : 'start')
const alongEnd = (along: Stack['along']): End => (along === 'center' || along === 'end' ? along : 'start')
/** Where what it holds stands in it where there is more room than that takes. */
const holdsAt = (node: Node): string =>
  (node.is === 'row' ? corner(alongEnd(node.along), endOf(node.across)) : node.is === 'column' ? corner(endOf(node.across), alongEnd(node.along)) : node.is === 'words' ? corner(node.align, node.down ?? 'start') : node.is === 'grid' || (node.is === 'field' && node.kind === 'long text') ? '.topLeading' : '.center')
/** What stands at both ends of a row takes all the room that there is. */
const isSpread = ({ along }: Stack): boolean => along === 'between' || along === 'evenly'

function paddingOf(sides: Sides): string[] {
  const { top, right, bottom, left } = sides, one = (side: string, n: number) => (n ? [`.padding(.${side}, ${number(n)})`] : [])
  if (top === bottom && left === right) return top === left ? (top ? [`.padding(${number(top)})`] : []) : [...one('horizontal', left), ...one('vertical', top)]
  return [...(left === right ? one('horizontal', left) : [...one('leading', left), ...one('trailing', right)]), ...(top === bottom ? one('vertical', top) : [...one('top', top), ...one('bottom', bottom)])]
}
const trackOf = (track: Track): string => (track.is === 'fixed' ? `.fixed(${number(track.px)})` : track.is === 'part' ? `.part(${fine(track.of)})` : track.is === 'hug' ? '.content' : track.share ? `.share(${number(track.share)})` : '.auto')
/** A row is as high as what stands in it, but for one that says more. */
const rowOf = (row: Row): string => (row.is === 'fixed' ? `.fixed(${number(row.px)})` : row.is === 'fill' ? call('.share', [number(row.share), row.least !== undefined && `least: ${number(row.least)}`]) : row.least === undefined ? '.content' : `.least(${number(row.least)})`)
const far = (inset: Inset | undefined): string | undefined => inset && ('px' in inset ? `.points(${number(inset.px)})` : call('.part', [fine(inset.part), inset.and !== undefined && `and: ${number(inset.and)}`]))
/** What is in a field to begin with, and what keeps it. */
interface Start { readonly called?: string | undefined; readonly text: string; readonly on: boolean; readonly among?: string | undefined }
const stateOf = (name: string, kind: FieldKind, value: string, on: boolean): string => `@State private var ${name}${kind === 'check' || kind === 'one of' ? ` = ${on}` : kind === 'range' ? `: Double = ${number(Number(value) || 0)}` : ` = ${quoted(value)}`}`

/** Where a component shows what it is given, for whoever writes that. */
interface Slotted extends Drawn { readonly slots: ReadonlyMap<string, { readonly way: Way; readonly across: Across }> }
interface Given { readonly names: Names; readonly measures: Measures; readonly choices: Choices; readonly componentAt: (name: string) => Slotted; readonly missAt: (node: Node) => Miss; /** What it writes as a whole, and the component that this is the view of. */ readonly root: Node; readonly own?: Component }
interface Writing extends Pick<Slotted, 'slots'> { readonly views: Views[]; readonly states: string[]; readonly viewOf: (node: Node, way: Way, across: Across) => Code; readonly freeOf: (one: Free, where: 'overlay' | 'background', on: Pick<Node, 'look' | 'at'>, isCovered?: boolean) => Code }

function writing({ names: { ink, face, drawing, picture, tells }, measures: { sticksOut, isLoose }, choices, componentAt, missAt, root, own }: Given): Writing {
  const views: Views[] = [], states: string[] = [], slots = new Map<string, { readonly way: Way; readonly across: Across }>(), takes = own?.takes ?? [], say = wordsBy(takes), free = naming()
  /** What the code calls whether the part is open whose title it writes, and the name of that which is only there for titles. */
  let isOpen = '', told = ''
  // No view of its own has the name of something that the component is given, or that a screen has already.
  for (const name of own ? ['body', TOLD, ...Object.values(FILLS_BY), ...takes.map(one => one.name)] : [EDGE]) free(name)

  // -- Words --
  /** Words as they are. In a string alone SwiftUI reads marks, so that 4*6*8 loses its stars. */
  const textOf = (words: string, made?: Made): string => `Text(verbatim: ${say(words, made)})`
  /** A link has the colour of the system, but where its words say their own. One that leads nowhere would be none. In a component it goes by what it does. */
  const saidBy = ({ text, made, ground, to, does, type }: Run): string => (to !== undefined ? call('Text', [say(text, made), `to: ${quoted(does ?? (to || '#'))}`, `ink: ${ink(type.ink)}`, ground && `on: ${ink(ground)}`]) : ground ? `Text(${say(text, made)}, on: ${ink(ground)})` : textOf(text, made))
  const faceOf = ({ type, also = [] }: Run): string => [face(type), ...also.map(other => `or(${face(other)})`)].join('.')
  const styled = (run: Run): string[] => { const { type } = run; return [`${faceOf(run)}, ${number(type.size)}`, ...(type.tracking ? [`tracking: ${number(type.tracking)}`] : []), `ink: ${ink(type.ink)}`, ...(type.lined ? [`lined: .${type.lined.is}(${type.lined.ink ? ink(type.lined.ink) : ''})`] : []), ...(type.even ? ['even: true'] : []), ...(type.italic ? ['italic: true'] : [])] }
  const runOf = (run: Run): string => `${saidBy(run)}.run(${[...styled(run), ...(run.raised ? [`raised: ${number(run.raised)}`] : [])].join(', ')})`
  /** What a press on a link among some words does. */
  const hearing = (runs: readonly Run[]): string => { const all = [...new Set(runs.flatMap(({ does }) => does ?? []))]; return all.length ? `.onLink([${all.map(does => `${quoted(does)}: ${does}`).join(', ')}])` : '.onLink { to in }' }
  const wordsOf = (node: Words): Code => {
    const { runs, align, straight, balanced, mostRows, rows } = node, first = runs[0]!, line = `line: ${number(leadOf(runs))}${balanced ? ', balanced: true' : ''}`
    const set = runs.length === 1 && !first.raised ? changed([saidBy(first)], [`.set(${[...styled(first), line].join(', ')})`]) : [...['Text(of:', ...indented(runs.map((run, i) => runOf(run) + (i < runs.length - 1 ? ',' : ''))), ')'], `.set(${faceOf(first)}, ${number(first.type.size)}, ${line})`]
    return changed(set, [...(align !== 'start' && !(straight && rows === 1) ? [`.multilineTextAlignment(.${align === 'center' ? 'center' : 'trailing'})`] : []), ...(mostRows ? [`.lineLimit(${mostRows})`] : straight ? ['.fixedSize(horizontal: true, vertical: false)'] : []), ...(isLinked(node) ? [hearing(runs)] : [])])
  }

  // -- Rows, columns and grids --
  const shareOf = ({ takes: name, of }: Share): string => `${doubleOf(name, takes)}, of: ${number(of)}`
  const partOf = ({ of, and, by }: Part, more = 0): string => { const all = (and ?? 0) + more; return by ? `Share(${shareOf(by)})` : Math.abs(all) < 0.05 ? fine(of) : `Share(${fine(of)}, and: ${number(all)})` }
  /** What something opens in it lies over what comes after it. */
  const lifting = (kids: readonly Node[], i: number): Code => { const lift = liftOf(kids, i); return lift ? [`.zIndex(${lift})`] : [] }
  const lineOf = (row: Stack): Code => {
    const { kids, gap, along, across, wraps } = row
    if (isShared(row)) return block(call('Flex', [gap !== 0 && `gap: ${number(gap)}`, wraps !== undefined && `wraps: ${number(wraps)}`, along !== 'start' && `along: .${along}`, across !== 'stretch' && `across: .${across}`]), kids.flatMap((kid, i) => changed(viewOf(kid, 'flex', across), lifting(kids, i))))
    const spreads = isSpread(row), space = `Spacer(minLength: ${number(spreads ? gap : 0)})`, grows = kids.some(k => isFill(k.width) && hasWords(k))
    const all = kids.flatMap((kid, i) => [...(spreads && i ? [space] : []), ...changed(viewOf(kid, 'row', across), [...(grows && !isFill(kid.width) && hasWords(kid) ? ['.layoutPriority(1)'] : []), ...lifting(kids, i)])])
    const code = block(call('HStack', [across !== 'center' && `alignment: ${ACROSS_ROW[across]}`, `spacing: ${number(spreads ? 0 : gap)}`]), along === 'evenly' ? ['Spacer(minLength: 0)', ...all, 'Spacer(minLength: 0)'] : all)
    // Those that reach from its top to its bottom are as high as the highest, and not as high as there is room.
    return kids.some(k => (isFill(k.height) && isHighSeen(k)) || k.self) && row.height.is === 'hug' ? changed(code, ['.fixedSize(horizontal: false, vertical: true)']) : code
  }
  /** Something in a column, with what is left of its height above or below it. `least` is what it has above it at least, where that spreads what it holds. */
  const below = (kid: Node, across: Across, least?: number, lifts: Code = []): Code => [...(least !== undefined || kid.pushes.top ? [`Spacer(minLength: ${number(least ?? 0)})`] : []), ...changed(viewOf(kid, 'column', across), lifts), ...(kid.pushes.bottom ? ['Spacer(minLength: 0)'] : [])]
  const columnOf = (column: Stack): Code => {
    const { kids, gap, across, height, pad } = column, spreads = column.along === 'between' && height.is !== 'hug', room = height.is === 'fixed' ? height.px - pad.top - pad.bottom : undefined
    // A VStack offers each the same. A part of a height that is known is known as well.
    const known = (kid: Node): Node => eitherWay(kid, one => (one.height.is === 'part' && room !== undefined ? { ...one, height: { is: 'fixed', px: room * one.height.of + (one.height.and ?? 0) } } : one))
    const all = kids.map(known).flatMap((kid, i) => below(kid, across, spreads && i ? gap : undefined, lifting(kids, i)))
    return block(call('VStack', [endOf(across) !== 'center' && `alignment: ${ACROSS_COLUMN[across]}`, `spacing: ${number(spreads ? 0 : gap)}`]), all)
  }
  /** A title that changes once its part opens is told of that, `by` a name that nothing else has. */
  const titled = (title: Node, across: Across, opened?: string): { readonly head: Code; readonly by: string } => {
    const before = isOpen, by = opened === undefined && isTurning(title) ? (told ||= free('isOpen')) : ''
    isOpen = opened ?? by
    const head = viewOf(title, 'column', across)
    isOpen = before
    return { head, by }
  }
  /** `opened` is what the screen keeps of it, where something opens over what is around it. */
  const foldsOf = ({ kids: [title, ...rest], folds, gap, across }: Stack, opened?: string): Code => {
    const { head, by } = title ? titled(title, across, opened) : { head: [], by: '' }, held = rest.flatMap((kid, i) => changed(viewOf(kid, 'column', across), lifting(rest, i)))
    if (opened === undefined) return [`${call('Folds', [folds === 'open' && 'isOpen: true', gap !== 0 && `spacing: ${number(gap)}`]).replace('()', '')} {${by && ` ${by} in`}`, ...indented(head), '} rest: {', ...indented(held), '}']
    const button = changed(block(`Button { ${opened}.toggle() } label:`, changed(head, ['.contentShape(Rectangle())'])), ['.buttonStyle(.plain)'])
    return held.length ? block(call('VStack', ['alignment: .leading', `spacing: ${number(gap)}`]), [...button, ...block(`if ${opened}`, held)]) : button
  }
  const gridOf = ({ columns, rows, height, least, pad, gapX, gapY, cells }: Grid): Code => block(call('Tracks', [`columns: [${columns.map(trackOf).join(', ')}]`, rows && `rows: [${rows.map(rowOf).join(', ')}]`, height.is !== 'hug' && 'fills: true', least.height !== undefined && least.height > pad.top + pad.bottom && `least: ${number(least.height - pad.top - pad.bottom)}`, gapX !== 0 && `gapX: ${number(gapX)}`, gapY !== 0 && `gapY: ${number(gapY)}`]), cells.flatMap(({ column, row, across, down, x, y, node }, i) => {
    // What reaches to the ends of its cell stands nowhere else in it.
    const reaching = eitherWay(node, one => ({ ...one, width: x === 'stretch' && one.width.is === 'hug' ? FILLS : one.width, height: y === 'stretch' && one.height.is === 'hug' ? FILLS : one.height })), { width, height } = reaching
    return changed(viewOf(reaching, 'grid', y), [`.${call('cell', [`${column}`, `${row}`, across > 1 && `across: ${across}`, down > 1 && `down: ${down}`, !isFill(width) && `x: .${x}`, !isFill(height) && `y: .${y}`])}`, ...lifting(cells.map(cell => cell.node), i)])
  }))

  // -- Fields --
  /** What keeps which one of a group is on. */
  const chosen = new Map<string, string>()
  const keptAs = (wanted: string, of: FieldKind, first: string, on = false): string => { const name = free(wanted); states.push(stateOf(name, of, first, on)); return name }
  const keeping = ({ called, text, on, among }: Start, of: FieldKind): string => {
    if (among === undefined) return keptAs(nameFor(called ?? '') ?? 'field', of, text, on)
    const name = chosen.get(among) ?? keptAs(nameFor(among) ?? 'choice', 'text', choices.first(among))
    chosen.set(among, name)
    return `${name}.equals(${quoted(text)})`
  }
  /** A component leaves it to whoever uses it to keep what is in its fields. */
  const keptIn = ({ kind, value, on, among, means, called, keeps }: Field): string => keeps ?? keeping({ called: means.label ?? called, text: value, on, among }, kind)
  /** What somebody touches to choose another one of a list. */
  const opening = ({ offers = [], means }: Choice, name: string, shown: Code): Code => {
    const all = offers.map(({ text, made }) => say(text, made)), line = `Choice($${name}, among: [${all.join(', ')}]) {`
    const code = [...(line.length <= WIDE ? [line] : [`Choice($${name}, among: [`, ...indented(all.map(one => `${one},`)), ']) {']), ...indented(shown), '}']
    return changed(code, means.label ? [`.accessibilityValue(${textOf('', [{ takes: name }])})`] : [])
  }
  const fieldOf = (field: Field): Code => {
    const { kind, hint, hintInk, type, ends, accent, means, made } = field, name = keptIn(field)
    // Nobody sees what it is called, and a screen reader says it.
    const says = means.label ? textOf(means.label, means.made) : hint ? textOf(hint, made) : undefined, label = says ? `{ ${says} }` : '{}', change = (what: string, say: string) => missAt(field)(what, say, 'approximated')
    if (kind === 'check' || kind === 'one of') { const side = sideOf(field); return changed([`Toggle(isOn: $${name}) ${label}`], [`.toggleStyle(${call('Tick', [kind === 'one of' && 'isRound: true', side !== TICK && `side: ${number(side)}`, accent && `tint: ${ink(accent)}`])})`]) }
    if (kind === 'range') { change('a slider', 'It is the one of the system.'); return changed([`${call('Slider', [`value: $${name}`, ends && `in: ${ends.map(number).join('...')}`])}${says ? ` ${label}` : ''}`], accent ? [`.tint(${ink(accent)})`] : []) }
    if (kind === 'other') change('a field with a picker', 'It is a field to write in. A picker of the toolkit can take its place.')
    const isLong = kind === 'long text', set = `.set(${face(type)}, ${number(type.size)}, line: ${number(type.lead)}, ink: ${ink(type.ink)}, typed: .${isLong ? 'many' : 'one'})`, words = [...styled({ text: hint, type: { ...type, ink: hintInk } }), `line: ${number(type.lead)}`], told = textOf(hint, made)
    const hinted = hint ? [`.hint(${told}.set(${words.join(', ')}), shows: ${name}.isEmpty${isLong ? ', many: true' : ''})`, ...(says === told ? [] : [`.accessibilityHint(${told})`])] : []
    // The system shows in an empty field what it is called, and lets nobody hear it.
    return changed([call(kind === 'password' ? 'SecureField' : 'TextField', ['""', `text: $${name}`, isLong && 'axis: .vertical'])], [...(says ? [`.accessibilityLabel(${says})`] : []), set, ...hinted, '.textFieldStyle(.plain)'])
  }

  const contentOf = (node: Exclude<Node, Slot>, opened?: string): Code => {
    if (isEmpty(node)) return ['Color.clear']
    // One thing alone stands where the frame around it puts it. What a component is given can be several.
    const [only, second] = node.is === 'row' || node.is === 'column' ? node.kids : []
    if (opened === undefined && only && !second && only.is !== 'slot' && (node.is === 'row' || node.is === 'column') && !node.scrolls && node.wraps === undefined && only.width.is !== 'part' && !only.pushes.top && !only.pushes.bottom) return viewOf(only, node.is, node.across)
    switch (node.is) {
      case 'words': return wordsOf(node)
      // What it keeps free goes to the side with what it holds.
      case 'row': return node.scrolls ? block('ScrollView(.horizontal, showsIndicators: false)', changed(lineOf(node), paddingOf(node.pad))) : lineOf(node)
      case 'column': return node.folds ? foldsOf(node, opened) : columnOf(node)
      case 'grid': return gridOf(node)
      case 'drawing': return [`Image(${quoted(drawing(node))}, bundle: .design).resizable()`]
      case 'picture': return node.picture === undefined ? ['Color.clear'] : node.fit === 'cover' ? block('Color.clear.overlay', [`${picture(node.picture)}.resizable().scaledToFill()`]) : [`${picture(node.picture)}${node.fit === 'none' ? '' : `.resizable()${node.fit === 'contain' ? '.scaledToFit()' : ''}`}`]
      case 'field': return fieldOf(node)
    }
  }

  // -- What stands freely --
  /** `isCovered` says that the keyboard comes over it. Without a word the system would move it up to there. `opened` keeps whether somebody has opened it. */
  const freeOf = (one: Free, where: 'overlay' | 'background', { look: { edges }, at: on }: Pick<Node, 'look' | 'at'>, isCovered = false, opened?: string): Code => {
    const { from: { top, right, bottom, left }, opens } = one, px = (at: Inset | undefined) => (at && 'px' in at ? at.px : 0), isShare = ({ width, height }: Node): boolean => width.is === 'part' || height.is === 'part' || [top, right, bottom, left].some(at => at && 'part' in at)
    // A part of a side is one of the room inside its edges.
    const edge = (side: keyof Edges) => edges[side]?.width ?? 0, inside = (side: keyof Edges, at: Inset | undefined) => far(at && 'px' in at ? { px: at.px - edge(side) } : at), stays = isCovered && bottom ? ['// The keyboard comes over it.', '.ignoresSafeArea(.keyboard, edges: .bottom)'] : []
    // It is offered all of what it stands on, down to the end of the screen.
    const at = corner(left ? 'start' : 'end', top ? 'start' : 'end')
    const standing = (node: Node): Code => {
      const { width, height, apart } = node, spill = spillOf({ ...one, node }, on), isWhole = spill !== undefined && !canBreak(node)
      /** It is offered no more than what it stands on, and its words can be longer than that. */
      const sizedTo = (isHigh: boolean): Code => [...(spill !== undefined && !isWhole ? [`.frame(minWidth: ${number(spill)}, alignment: .topLeading)`] : []), ...(isWhole && isHigh ? ['.fixedSize()'] : isWhole || isHigh ? [`.fixedSize(horizontal: ${isWhole}, vertical: ${isHigh})`] : [])]
      if (isShare(node)) {
        const whole: Node = { ...node, ...(width.is === 'part' ? { width: FILLS } : {}), ...(height.is === 'part' ? { height: FILLS } : {}) }
        return changed(block(call('Pinned', [
          top && `top: ${inside('top', top)}`, right && `right: ${inside('right', right)}`, bottom && `bottom: ${inside('bottom', bottom)}`, left && `left: ${inside('left', left)}`,
          width.is === 'part' && `width: ${partOf(width, apart.left + apart.right)}`, height.is === 'part' && `height: ${partOf(height, apart.top + apart.bottom)}`,
        ]), changed(viewOf(whole, 'free', 'start'), sizedTo(false))), [...paddingOf({ top: edge('top'), right: edge('right'), bottom: edge('bottom'), left: edge('left') }), ...stays])
      }
      // Less room than none is none, so what ends further out than it is long is moved there.
      const beyond = (end: Inset | undefined, long: number) => (px(end) < -long ? px(end) : 0), x = left ? 0 : beyond(right, node.at?.w ?? 0), y = top ? 0 : beyond(bottom, node.at?.h ?? 0)
      // What is only as high as itself stays above the keyboard. What reaches down to the edge goes on behind it.
      // What opens is as high as it is, and not as what it opens on.
      return changed(viewOf(node, 'free', 'start'), [...sizedTo((opens && node.height.is === 'hug') || reaches(node)), ...paddingOf({ top: px(top), right: px(right) - x, bottom: px(bottom) - y, left: px(left) }), ...(x || y ? [call('.offset', [x !== 0 && `x: ${number(-x)}`, y !== 0 && `y: ${number(-y)}`])] : []), ...(stays.length ? [`.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: ${at})`, ...stays] : [])])
    }
    const ways = eitherOf(one.node, standing), code = ways ? either(isOpen, ways) : standing(one.node)
    return block(isShare(one.node) ? `.${where}` : `.${where}(alignment: ${at})`, opens && opened !== undefined ? block(`if ${opened}`, code) : code)
  }

  /** Whether something in it would reach as far down as there is room, although it is only as high as what it holds. A `Flex` and `Tracks` ask each how high it is by itself.
   *  Alone in a row it takes the height that the row is offered, and in a column what is left of that. */
  const reaches = (node: Node): boolean => {
    if ((node.is !== 'row' && node.is !== 'column') || node.height.is !== 'hug' || (node.is === 'row' && isShared(node))) return false
    const { is, kids } = node
    return kids.some(kid => reaches(kid) || (is === 'column' ? isFill(kid.height) || kid.pushes.top || kid.pushes.bottom : kids.length === 1 && (isFill(kid.height) || kid.self !== undefined)))
  }
  /** It is only as high as what it holds in a row or a cell that is higher, where nobody sees that. */
  const isLow = (node: Node, way: Way): boolean => isFill(node.height) && (way === 'row' || way === 'flex' || way === 'grid') && !isHighSeen(node)
  /** The room that a view takes, once its own padding is around what it holds. */
  const framesOf = (node: Node, way: Way, across: Across, isRoot: boolean): Code => {
    const { width, height, least, most, pad, ratio } = node, fixed: string[] = [], open: string[] = [], isBlank = isEmpty(node), loose = isLoose(node, way, across), asked = isRoot ? own?.fills ?? [] : []
    const side = (name: 'width' | 'height', size: Size) => {
      const Name = name === 'width' ? 'Width' : 'Height', lower = least[name], upper = most[name], [a, b] = name === 'width' ? [pad.left, pad.right] : [pad.top, pad.bottom]
      // In a stack that has no height to give away, what grows downwards takes what it holds.
      if (size.is === 'fixed' && size.gives) open.push('minWidth: 0', `maxWidth: ${number(size.px)}`)
      else if (size.is === 'fixed') fixed.push(`${name}: ${number(Math.min(Math.max(size.px, lower ?? 0), upper ?? Infinity))}`)
      else if (size.is === 'hug' && isBlank && lower === undefined && ratio === undefined && !asked.includes(name)) fixed.push(`${name}: ${number(a + b)}`)
      else {
        if (lower !== undefined) open.push(`min${Name}: ${number(lower)}`)
        else if (name === 'width' && size.is === 'fill' && sticksOut(node, way)) open.push('minWidth: 0')
        // The row around it gives it its part, and it takes all of that.
        const reaches = size.is === 'fill' || (size.is === 'part' && way === 'flex' && name === 'width'), all = upper === undefined ? '.infinity' : number(upper)
        // A view with nothing in it takes all the room by itself, and of some nobody sees whether they do.
        const isUnsaid = upper === undefined && (isBlank || (name === 'width' ? loose : isLow(node, way)))
        if (asked.includes(name)) open.push(`max${Name}: ${FILLS_BY[name]} ? ${all} : ${isBlank ? number(a + b) : 'nil'}`)
        else if (reaches && !isUnsaid) open.push(`max${Name}: ${all}`)
      }
    }
    side('width', width)
    side('height', height)
    const at = holdsAt(node), aligned = at === '.center' || isBlank ? [] : [`alignment: ${at}`]
    return [...(fixed.length ? [`.frame(${[...fixed, ...aligned].join(', ')})`] : []), ...(open.length ? [`.frame(${[...open, ...aligned].join(', ')})`] : [])]
  }
  /** What it keeps free around it is taken from the room before it takes its part of that. */
  const partsOf = ({ width, height, apart }: Node, way: Way): Code => {
    const part = [width.is === 'part' && way !== 'flex' && `width: ${partOf(width, width.of * (apart.left + apart.right))}`, height.is === 'part' && `height: ${partOf(height, height.of * (apart.top + apart.bottom))}`].filter(Boolean)
    return part.length ? [`.part(${part.join(', ')})`] : []
  }

  /** A name for what holds others is that of each of them, unless it says what it is for. */
  const spokenAs = ({ is, means }: Node): Code => {
    if ((is !== 'row' && is !== 'column' && is !== 'grid') || means.button || means.link !== undefined) return []
    return means.whole ? ['.accessibilityElement()'] : means.label ? ['.accessibilityElement(children: .contain)'] : means.heading ? ['.accessibilityElement(children: .combine)'] : []
  }
  /** What a test calls the element with that mark. The view of a component says it after the place that it stands at. */
  const toldAt = (mark: string): string => (!own ? quoted(mark) : mark ? `"\\(${TOLD})/${mark}"` : TOLD)
  function drawnOf(given: Exclude<Node, Slot>, way: Way, across: Across): Code {
    // A list shows what is chosen of it, and all of that opens it.
    const isRoot = given === root, list = isChoice(given) ? given : undefined, name = list ? keptIn(list) : '', shown = list ? chosenIn(list, name) : given
    // A field takes all the room by itself, and in a browser it has a width of its own.
    const node: Exclude<Node, Slot> = list ? { ...shown, least: leastOf(list) } : isLettered(given) && given.at && given.width.is === 'hug' && !(isRoot && own?.fills.includes('width')) ? { ...shown, width: { is: 'fixed', px: given.at.w } } : shown
    const { width, least, most, pad, over, under, look, means, ratio, mark } = node
    const opened = isOpening(node) && 'folds' in node ? keptAs(openedAs(nameFor(node.called ?? '')), 'check', '', node.folds === 'open') : undefined
    let code = node.is === 'row' && node.scrolls ? contentOf(node) : changed(contentOf(node, opened), paddingOf(pad))
    // A block is as wide as there is room. One that hugs is as wide as the widest that it holds, and those fill that.
    const kids = kidsOf(node), isHugging = width.is === 'hug' && (most.width !== undefined || ('folds' in node && node.folds !== undefined) || (node.is === 'row' && isSpread(node) && kids.length > 1) || kids.some(k => k.width.is === 'part' || (k.width.is === 'fill' && !(node.is === 'column' && isLoose(k, 'column', node.across))))) && !(node.is === 'row' && node.scrolls)
    if (isHugging) code = block(call('Fit', [least.width !== undefined && `least: ${number(least.width)}`, most.width !== undefined && `most: ${number(most.width)}`, isRoot && own?.fills.includes('width') && `fills: ${FILLS_BY.width}`]).replace('()', ''), code)
    // What it holds does not make it as large as that by itself.
    if (ratio !== undefined) code = changed(code, [...(node.is === 'drawing' || node.is === 'picture' || isEmpty(node) ? [] : [`.frame(maxWidth: .infinity, maxHeight: .infinity${holdsAt(node) === '.center' ? '' : `, alignment: ${holdsAt(node)}`})`]), `.aspectRatio(${fine(ratio)}, contentMode: .fit)`])
    const worn = wornBy(node, isCovered(node), ink, picture, missAt(node))
    tellWorn(node, look.ground.length > 0, missAt(node))
    code = changed(code, [...framesOf(node, way, across, isRoot), ...partsOf(node, way), ...under.toReversed().flatMap(one => freeOf(one, 'background', node)), ...worn.behind, ...worn.above, ...over.flatMap(one => freeOf(one, 'overlay', node, false, opened)), ...worn.whole, ...(isWritten(node) && (paddingOf(pad).length || node.height.is !== 'hug') ? [call('.focusesOnTap', [pad.bottom !== 0 && `edge: ${number(pad.bottom)}`])] : [])])
    if (list) code = opening(list, name, code)
    if (means.button || means.link !== undefined) code = changed(block(means.does === undefined ? 'Button {} label:' : `Button(action: ${means.does})`, look.ground.length ? code : changed(code, ['.contentShape(Rectangle())'])), [`.buttonStyle(${means.disabled ? 'AsDrawn()' : '.plain'})`])
    if (means.disabled) code = changed(code, ['.disabled(true)'])
    if (means.silent) code = changed(code, ['.accessibilityHidden(true)'])
    else code = changed(code, [
      ...spokenAs(node), ...(means.label && node.is !== 'field' ? [`.accessibilityLabel(${textOf(means.label, means.made)})`] : []), ...(means.done === undefined ? [] : [`.accessibilityValue(${means.by ? `Text(verbatim: String(share: ${shareOf(means.by)}))` : textOf(`${Math.round(means.done * 100)}%`)})`]),
      ...(means.heading ? ['.accessibilityAddTraits(.isHeader)', `.accessibilityHeading(.h${Math.min(LEVELS, means.heading)})`] : []),
    ])
    if (node.through === 'all') code = changed(code, ['.allowsHitTesting(false)'])
    return tells && mark !== undefined ? changed(code, [`.${call('tells', [toldAt(mark), (isLoose(node, way, across) || (node.is === 'words' && width.is === 'hug' && node.rows > 1)) && 'wide: false', isLow(node, way) && 'high: false'])}`]) : code
  }

  // -- Components at their places --
  /** A component has its look from its own view. Only its room there, and what it is given, is said of it. */
  const calledAt = (node: Node, use: Use, { component, slots: inside }: Slotted, way: Way): Code => {
    const fills = component.fills.filter(side => node[side].is !== 'hug'), fixed = fills.flatMap(side => { const size = node[side]; return size.is === 'fixed' ? [`${side}: ${number(size.px)}`] : [] })
    const code = callOf(component, {
      use, takes, fills, told: tells ? toldAt(use.at) : undefined,
      keeps: keeping,
      shows: (slot, { nodes }) => { const { way: its, across } = inside.get(slot)!; return nodes.flatMap(one => (its === 'column' ? below(one, across) : viewOf(one, its, across))) },
    })
    return changed(code, [...(fixed.length ? [`.frame(${fixed.join(', ')})`] : []), ...partsOf(node, way)])
  }
  function viewOf(node: Node, way: Way, across: Across): Code {
    const ways = eitherOf(node, one => viewOf(one, way, across))
    if (ways) return either(isOpen, ways)
    if (node.is === 'slot') { slots.set(node.takes, { way, across }); return [node.takes] }
    const { apart, pushes, self, use } = node
    let code = use?.is === undefined ? drawnOf(node, way, across) : calledAt(node, use, componentAt(use.is), way)
    // A view of its own would not know whether the part is open.
    if (code.length > LONG && node !== root && !isTurning(node)) {
      const name = free(nameFor(node.called ?? '') ?? node.is)
      views.push({ name, code })
      code = [name]
    }
    return changed(code, [...paddingOf(apart), ...placedOf(node, way, self ?? across, self !== undefined, pushes)])
  }
  /** What tells the row or the column around a view how to set it. */
  const placedOf = (node: Node, way: Way, across: Across, isOwn: boolean, pushes: Node['pushes']): Code => {
    const { width, apart } = node, x = pushes.left && pushes.right ? 'center' : pushes.left ? 'end' : pushes.right ? 'start' : undefined, all: string[] = [], sideways = apart.left + apart.right
    if (x && way !== 'free') all.push(`.frame(maxWidth: .infinity${x === 'center' ? '' : `, alignment: ${corner(x, 'center')}`})`)
    if (way === 'column' && !x && isOwn && width.is !== 'fill') all.push(`.frame(maxWidth: .infinity, alignment: ${corner(endOf(across), 'center')})`)
    if (way === 'row' && isOwn && node.height.is !== 'fill') all.push(`.frame(maxHeight: .infinity, alignment: ${corner('center', endOf(across))})`)
    if (way === 'flex') {
      const sits = isOwn ? `.${across}` : undefined, from = baseOf(node)
      if (x) all.push(call('.grows', ['from: nil', sits && `across: ${sits}`]))
      else if (isFill(width)) all.push(call('.grows', [width.share !== 1 && number(width.share), ...(typeof from === 'object' ? [`part: ${fine(from.of)}`, from.and !== undefined && `and: ${number(from.and)}`] : [from === 'content' ? 'from: nil' : from + sideways !== 0 && `from: ${number(from + sideways)}`]), sits && `across: ${sits}`]))
      else if (width.is === 'fixed' && width.gives) all.push(call('.grows', ['0', `from: ${number(width.px)}`, sits && `across: ${sits}`]))
      else if (width.is === 'part') { const more = (width.and ?? 0) + sideways; all.push(call('.takes', [width.by ? `${partOf(width)}.of` : fine(width.of), more !== 0 && `and: ${number(more)}`, sits && `across: ${sits}`])) }
      else if (sits) all.push(`.sits(${sits})`)
    }
    return all
  }
  return { views, states, slots, viewOf, freeOf }
}

export function writeScreen(screen: Screen, names: Names, missAt: (node: Node, own?: Component) => Miss): Written {
  const { frame, body, over, under, components } = screen, choices = choicesOf(screen), measures = measuring(frame.width), drawn = new Map<string, Slotted>()
  /** Written once somebody uses it, since that tells how what it is given stands in it. */
  const componentAt = (name: string): Slotted => {
    const known = drawn.get(name)
    if (known) return known
    const own = components.find(one => one.name === name)!, { viewOf, views, states, slots } = writing({ names, measures, choices, componentAt, missAt: node => missAt(node, own), root: own.body, own }), made = { component: own, body: viewOf(own.body, 'free', 'start'), views, states, slots }
    drawn.set(name, made)
    return made
  }
  const { viewOf, freeOf, views, states } = writing({ names, measures, choices, componentAt, missAt, root: body })
  // As in a browser, the keyboard comes over what stays on the screen while the page moves, unless somebody writes in that.
  const isCovered = nodesOf(screen).some(isWritten) && !isHeldWritten(screen)
  // The last of a list lies on the others, and the first background of a view is the one next to it.
  const placed = (all: readonly Free[], isHeld: boolean, where: 'overlay' | 'background') => (where === 'overlay' ? all : all.toReversed()).filter(one => one.held === isHeld).flatMap(one => freeOf(one, where, { look: BARE }, isHeld && isCovered))
  // A ScrollView is only as wide as what it holds, so the page says that it is as wide as the screen.
  const written = changed(viewOf(body, 'column', 'center'), [...placed(under, false, 'background'), ...placed(over, false, 'overlay')]), page: Kept = { views: views.splice(0), states: states.splice(0) }
  return { body: written, ...page, held: { over: placed(over, true, 'overlay'), under: placed(under, true, 'background'), views, states }, components: [...drawn.values()].toSorted((a, b) => (a.component.name < b.component.name ? -1 : 1)) }
}
