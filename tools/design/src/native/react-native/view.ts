// Writes the code of a screen for React Native from its tree, and that of the
// components that it is made of.
import { type Choices, choicesOf } from '../choices.ts'
import { camel, capped, type Code, indented, naming, number, openedAs, typeFor } from '../code.ts'
import { sideOf, TICK } from '../fields.ts'
import { ungridded } from '../plain.ts'
import { BARE, type Component, type Drawing, eitherWay, type Field, type FieldKind, type Free, isBare, isStack, leadOf, type Means, type Node, type Run, type Screen, type Sides, type Slot, type Stack, type Type, type Use, type Words } from '../screen.ts'
import { canBreak, spillOf } from '../rows.ts'
import { chosenIn, isChoice, isOpening, isPressed, leastOf, liftOf } from '../seen.ts'
import type { Miss } from '../styles.ts'
import { isThrough, lettingThrough } from '../touches.ts'
import { eitherOf, isTurning } from '../turning.ts'
import { either, element, giving, held, making, nameFor, NAMES, quoted, Said, SHARED, type Style, type Value, valued } from './code.ts'
import { callOf, changeOf, type Drawn, sayingBy } from './component.ts'
import { COVERS, layering, ofRoom, PLACES, type Shown } from './layers.ts'
import { type Sheet, sheeting, wearing } from './sheet.ts'
import { type Ink, padded, type Place, roomOf, said, wornBy } from './style.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  /** The component of the whole page. */
  readonly whole: string
  readonly ink: Ink
  /** None for words in a font of the system. */
  readonly face: (type: Type) => string | undefined
  /** How high its font has a line by itself. */
  readonly tall: (type: Type) => number
  readonly drawing: (drawing: Pick<Drawing, 'svg' | 'called' | 'means'>) => string
  readonly picture: (file: string) => Shown
  /** Whether every view has a name for a test. */
  readonly tells: boolean
}
/** `states` keep what is in its fields. */
export interface Part { readonly name: string; readonly states: Code; readonly code: Code }
/** The ways that one part of the design looks. They are in a file together. */
export interface Group { readonly part: string; readonly sheet: Sheet; readonly drawn: readonly Drawn[] }
export interface Written { readonly page: Code; readonly held: Code; readonly states: Code; readonly parts: readonly Part[]; readonly sheet: Sheet; readonly groups: readonly Group[] }

/** So many lines of one part are easier to read under a name of their own. */
const LONG = 40
const HANGUL = /[\uac00-\ud7a3]/
/** More than any menu is wide. Yoga gives what hangs on something no more room than that has. */
const ROOMY = 1000
const LINED = { under: 'underline', through: 'line-through' } as const
/** What to call something where its author did not. */
const USUAL: Readonly<Record<Exclude<Node, { is: 'grid' | 'field' | 'slot' }>['is'], string>> = { row: 'row', column: 'column', words: 'box', drawing: 'icon', picture: 'picture' }
/** Where a component stands is for whoever uses it to say. */
const OWN: Place = { in: 'own', across: 'start', hugs: false }
type Given = readonly (string | false | undefined)[]
/** What is in a field to begin with. */
interface Start { readonly called?: string | undefined; readonly text: string; readonly on: boolean; readonly among?: string | undefined }
/** What keeps something that somebody types or chooses, and what changes it. */
interface Kept { readonly now: string; readonly change: string }
/** What lies in something beside what it holds. */
interface Beside { readonly behind: () => Code; /** `opened` keeps whether somebody has opened it. */ readonly above: (opened?: Kept) => Code }

/** What is not set by the size and the font of some words. */
const letters = ({ ink: colour, tracking, lined, even, italic }: Type, ink: Ink): Style => ({
  color: ink(colour), ...(tracking ? { letterSpacing: tracking } : {}), ...(lined ? { textDecorationLine: LINED[lined.is], ...(lined.ink ? { textDecorationColor: ink(lined.ink) } : {}) } : {}), ...(even ? { fontVariant: ['tabular-nums'] } : {}), ...(italic ? { fontStyle: 'italic' } : {}),
})
/** What a style has that the one around it does not have. */
const apartFrom = (own: Style, around: Style): Style => Object.fromEntries(Object.entries(own).filter(([key, value]) => around[key] === undefined || valued(around[key]) !== valued(value)))
const hasRoom = (pad: Sides): boolean => PLACES.some(side => pad[side] !== 0)
/** The sides of it that are as long as those of what it stands on. Between two places it is that by itself. */
const wholeOf = ({ from, node }: Free): readonly ('width' | 'height')[] => ([['width', from.left && from.right], ['height', from.top && from.bottom]] as const).flatMap(([side, isBetween]) => (node[side].is === 'fill' && !isBetween ? [side] : []))
const hasShare = (one: Free): boolean => one.node.width.is === 'part' || one.node.height.is === 'part' || wholeOf(one).length > 0 || PLACES.some(side => { const far = one.from[side]; return far !== undefined && 'part' in far })
/** Letters that stand out of their lines by less than that look as they should. */
const FAINT = 0.5
/** More room above and below, which the margins take back. `isTold` is for a style that has both already where nothing else sets a margin. */
function roomier(room: Style, by: number, isTold: boolean): Style {
  const { marginTop, marginBottom, ...rest } = room, back = (margin: Value | undefined): Value => (typeof margin === 'number' ? margin - by : margin ?? -by), isPlain = marginTop === undefined && marginBottom === undefined
  const sized = Object.fromEntries(Object.entries(rest).map(([key, value]) => [key, /^(?:height|minHeight|maxHeight)$/.test(key) && typeof value === 'number' ? value + 2 * by : value]))
  return { ...sized, ...(isPlain ? (isTold ? {} : { marginVertical: -by }) : { ...(isTold && marginTop === undefined ? {} : { marginTop: back(marginTop) }), ...(isTold && marginBottom === undefined ? {} : { marginBottom: back(marginBottom) }) }) }
}

/** A component with where in it things stand that it is given. */
interface Slotted extends Drawn { readonly slots: ReadonlyMap<string, Place> }
interface Known extends Group { readonly drawn: readonly Slotted[] }
interface Around { readonly names: Names; readonly choices: Choices; readonly sheet: Sheet; readonly componentAt: (name: string) => Slotted; readonly missAt: (node: Node) => Miss; /** The component that this is the view of, or else what of a page needs no name of its own. */ readonly own?: Component; readonly page?: readonly Node[]; /** Names that its pieces cannot have. */ readonly taken?: readonly string[] }
interface Writing { readonly viewOf: (node: Node, place: Place) => Code; readonly freeOf: (one: Free, on: Pick<Node, 'look' | 'at'>) => Code; readonly slots: ReadonlyMap<string, Place>; readonly parts: readonly Part[]; readonly states: () => Code }

function writing({ names: { ink, face, tall, drawing, picture, tells }, choices, sheet, componentAt, missAt, own, page = [], taken = [] }: Around): Writing {
  const { styled, use } = sheet, { shown, parted, layersOf } = layering(sheet, { ink, drawing, picture }, missAt), takes = own?.takes ?? [], says = sayingBy(takes), slots = new Map<string, Place>(), parts: Part[] = [], once = naming(), free = naming()
  for (const name of [...NAMES, ...taken]) once(name)
  for (const name of [...SHARED, 'top', 'bottom', ...takes.map(one => says.named(one.name))]) free(name)
  let states: Code = []
  /** What the code calls whether the part is open whose title it writes, and the name of that which is only there for titles. */
  let isOpen = '', told = ''

  const wears = (called: string, style: Style, ...sets: readonly (string | undefined)[]) => wearing(styled(called, style, ...sets))
  /** The same for what stands on the outside, which in a component wears as well what whoever uses it says. */
  const wearsAt = (place: Place, called: string, style: Style, ...sets: readonly (string | undefined)[]) => wearing([...styled(called, style, ...sets), ...(place.in === 'own' ? ['style'] : [])])
  const calledOf = (node: Node, usual: string): string => nameFor(node.called ?? '') ?? usual
  /** A name for a test. */
  const testOf = (mark: string | undefined): string | false => tells && mark !== undefined && (!own ? `testID="${mark}"` : mark ? `testID={\`\${testID}/${mark}\`}` : 'testID={testID}')
  /** What it is for whoever does not see it. */
  const toldBy = (node: Node): Given => {
    const { is, means: { button, label, made, whole: isWhole, done, by, silent, disabled }, mark } = node, role = button ? 'button' : isPressed(node) ? 'link' : done !== undefined ? 'progressbar' : label !== undefined && (is === 'drawing' || is === 'picture') ? 'img' : undefined
    // Without that nobody hears the name of a picture. On a view that holds others it hides them.
    return [(role === 'img' || isWhole || done !== undefined) && 'accessible', role && `role="${role}"`, disabled && 'disabled', label !== undefined && says.given('aria-label', label, made), ...(done === undefined ? [] : ['aria-valuemin={0}', `aria-valuemax={${by?.of ?? 100}}`, `aria-valuenow={${by ? says.named(by.takes) : Math.round(done * 100)}}`]), silent && 'aria-hidden', testOf(mark)]
  }
  const pressedBy = ({ does }: Pick<Means, 'does'>): string | false => does !== undefined && `onPress={${says.named(does)}}`

  // -- Words --
  const setBy = (type: Type, lead?: number): { readonly set?: string; readonly style: Style } => {
    const font = face(type), size = number(type.size), line: Style = lead === undefined ? {} : { lineHeight: lead }
    return font === undefined ? { style: { fontSize: type.size, fontWeight: String(type.weight), ...line } } : { set: lead === undefined ? `run(${font}, ${size})` : `set(${font}, ${size}, ${number(lead)})`, style: {} }
  }
  /** A text has one font there, so what a component is given is in the last of those that it is in, which has the most letters. */
  const inOne = (node: Words) => (run: Run): Run => {
    const last = run.also?.at(-1)
    if (last) missAt(node)('words in several fonts', `React Native sets what it is given in one of them, ${last.families[0]}.`, 'approximated')
    return last ? { ...run, type: last } : run
  }
  /** `isLevel` is for words that stand on one line with others. */
  const textOf = (node: Words, place: Place, room: Style, called: string, given: Given, isLevel: boolean): Code => {
    const { align, straight, balanced, mostRows, byWord } = node, runs = node.runs.map(inOne(node)), main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)), isLined = runs.every(run => JSON.stringify(run.type.lined) === JSON.stringify(main.type.lined))
    if (runs.some(run => run.ground !== undefined)) missAt(node)('a colour behind a few words', 'It is as high as the whole line.', 'approximated')
    /** A screen reader hears of no link inside where that is the whole text, so the text is the link. */
    const isLink = runs.length === 1 && main.to !== undefined, isHeading = node.means.heading !== undefined
    if (isLink && isHeading) missAt(node)('a heading that is a link', 'React Native has one role for a text, and this one is a link there.', 'approximated')
    // A line with some of the words is not taken back for the others.
    const around = letters(isLined ? main.type : { ...main.type, lined: undefined }, ink)
    const inside = (run: Run): Code => {
      const { type, to, ground, raised, text, made } = run, isSet = faceOf(type) === faceOf(main.type) && type.size === main.type.size, by = isSet ? { style: {} } : setBy(type), theirs = letters(type, ink)
      const style: Style = { ...by.style, ...apartFrom(theirs, around), ...(around['letterSpacing'] !== undefined && theirs['letterSpacing'] === undefined ? { letterSpacing: 0 } : {}), ...(ground === undefined ? {} : { backgroundColor: ink(ground) }) }
      if (raised) missAt(node)('words above or below the line of the others', 'They stand on the same line.', 'approximated')
      const its = wears(run === main ? 'words' : type.weight > main.type.weight ? 'strong' : to === undefined ? 'part' : 'link', style, by.set), isOne = to !== undefined && !isLink
      return its === undefined && !isOne ? [says.shown(text, made)] : element(use('Text'), [its, isOne && 'role="link"', isOne && pressedBy(run)], [says.shown(text, made)])
    }
    // A line that stays alone can be as high as its letters. React Native leaves the room above words out when it looks for the line that they stand on.
    const lead = leadOf(runs), high = Math.max(...runs.map(run => tall(run.type))), over = high - lead, isLow = over > FAINT, isAlone = straight || (isLevel && node.rows === 1), by = isAlone ? over / 2 : Math.ceil(over)
    const { set, style } = setBy(main.type, isLow && isAlone ? high : lead), sets = [set, isLow && !isAlone && `lowered(${number(over)})`].filter(one => typeof one === 'string')
    const all: Style = { ...style, ...around, ...(align === 'start' ? {} : { textAlign: align === 'center' ? 'center' : 'right' }), ...(isLow ? roomier(room, by, !isAlone) : room) }
    // More of them than one end where their author ends them.
    const rows = mostRows ?? (straight && !runs.some(run => run.text.includes('\n')) ? 1 : undefined), isKorean = byWord && !straight && runs.some(run => run.made !== undefined || HANGUL.test(run.text))
    return element(use(isKorean ? 'Words' : 'Text'), [
      wearsAt(place, called, all, ...sets), isLink ? 'role="link"' : isHeading && 'role="heading"', isLink && pressedBy(main), ...given, rows !== undefined && `numberOfLines={${rows}}`, rows !== undefined && mostRows === undefined && 'ellipsizeMode="clip"', balanced && 'textBreakStrategy="balanced"',
    ], runs.flatMap(inside))
  }
  const faceOf = (type: Type): string => face(type) ?? `${type.weight}`

  // -- What people fill in --
  const keptAs = (name: string, first: string): Kept => {
    const now = free(name), change = free(`set${capped(now)}`)
    states = [...states, `const [${now}, ${change}] = useState(${first})`]
    return { now, change }
  }
  /** What keeps which one of a group is on. */
  const chosen = new Map<string, Kept>()
  const keeping = ({ called, text, on, among }: Start, of: FieldKind): Kept => {
    if (among === undefined) return keptAs(nameFor(called ?? '') ?? (of === 'choice' ? 'chosen' : 'field'), of === 'check' || of === 'one of' ? String(on) : quoted(text))
    const { now, change } = chosen.get(among) ?? keptAs(nameFor(among) ?? 'choice', quoted(choices.first(among)))
    chosen.set(among, { now, change })
    return { now: `${now} === ${quoted(text)}`, change: `() => ${change}(${quoted(text)})` }
  }
  const fieldOf = (field: Field, place: Place, room: Style, beside: Beside | undefined): Code => {
    const { kind, value, hint, hintInk, type, on, among, ends, accent, means, at, look, keeps, made } = field, called = calledOf(field, kind === 'choice' || kind === 'range' ? kind : 'field'), test = testOf(field.mark), miss = missAt(field)
    const saying = [means.label !== undefined ? says.given('aria-label', means.label, means.made) : hint !== '' && says.given('aria-label', hint, made), test], isOff = means.disabled
    const around = (inside: Code): Code => (beside ? [...beside.behind(), ...inside, ...beside.above()] : inside), kept = () => (keeps === undefined ? keeping({ called: means.label ?? field.called, text: value, on, among }, kind) : { now: keeps, change: changeOf(keeps, takes) })
    if (kind === 'check' || kind === 'one of') {
      const { now, change } = kept(), side = sideOf(field)
      return element(use('Tick'), [kind === 'one of' && 'round', side !== TICK && `size={${number(side)}}`, accent && giving('tint', ink(accent)), wearsAt(place, calledOf(field, 'tick'), room), ...saying, isOff && 'disabled', `isOn={${now}}`, `onChange={${change}}`])
    }
    // The system puts the words of a field in the middle of its height, and has another height for a line of them. One for many lines has its least height, and grows.
    const isLine = at !== undefined && kind !== 'long text', { height, least, pad } = field
    const box: Style = { ...room, ...(field.width.is !== 'hug' || !at ? {} : isChoice(field) ? { minWidth: leastOf(field).width ?? at.w } : { width: at.w }), ...wornBy(look, ink), ...(isLine && height.is === 'hug' ? { height: at.h } : isLine && height.is === 'fill' ? { minHeight: Math.max(least.height ?? 0, Math.min(at.h, type.lead + pad.top + pad.bottom)) } : {}) }
    if (kind === 'range') {
      miss('a slider', 'React Native has none of its own. Only its place is here.')
      return element(use('View'), [wearsAt(place, called, { ...box, ...padded(field) }), 'role="slider"', ...saying, isOff && 'aria-disabled', ...(ends ? [`aria-valuemin={${number(ends[0])}}`, `aria-valuemax={${number(ends[1])}}`] : []), `aria-valuenow={${keeps ?? number(Number(value) || 0)}}`], around([]))
    }
    if (isChoice(field)) {
      const { now, change } = kept(), offers = (field.offers ?? []).map(one => says.valued(one.text, one.made))
      const head = [wearsAt(place, called, { ...box, ...padded(field), justifyContent: 'center' }), ...saying, isOff && 'disabled', `chosen={${now}}`, `offers={[${offers.join(', ')}]}`, `onChange={${change}}`]
      return element(use('Choice'), head, around(textOf(chosenIn(field, now), { in: 'column', across: 'stretch', hugs: true }, {}, 'chosen', [], false)))
    }
    const { set, style } = setBy(type), words: Style = { ...style, ...letters(type, ink) }
    if (kind === 'other') miss('a field with a picker', 'It is a field to write in. React Native has no picker of its own.', 'approximated')
    // Android keeps room free in a field and around its letters by itself, and a browser does not make one narrower than it would have it.
    const inside: Style = { padding: 0, includeFontPadding: new Said('false'), ...padded(field), ...(kind === 'long text' ? { textAlignVertical: 'top' } : {}) }, frame: Style = 'flex' in room || 'flexGrow' in room ? { ...box, minWidth: 0 } : box, { now, change } = kept()
    const input = (its: string | undefined, given: Given): Code => element(use('TextInput'), [its, ...given, isOff && 'aria-disabled', isOff && 'editable={false}', `value={${now}}`, `onChangeText={${change}}`, ...(hint ? [says.given('placeholder', hint, made), giving('placeholderTextColor', ink(hintInk))] : []), kind === 'long text' && 'multiline', kind === 'password' && 'secureTextEntry'])
    if (!beside) return input(wearsAt(place, called, { ...words, ...frame, ...inside }, set), saying)
    const head = [wearsAt(place, called, frame), test]
    return element(use('View'), head, around(input(wears(`${called}Words`, { ...words, flex: 1, ...inside }, set), saying.slice(0, 1))))
  }

  // -- Rows and columns --
  const stackBy = ({ is, gap, along, across, wraps, kids }: Stack): Style => ({
    ...(is === 'row' ? { flexDirection: 'row' } : {}), ...(wraps === undefined ? {} : { flexWrap: 'wrap' }), ...(kids.length < 2 && !kids.some(kid => kid.is === 'slot') ? {} : wraps === undefined || wraps === gap ? (gap ? { gap } : {}) : { ...(gap ? { columnGap: gap } : {}), ...(wraps ? { rowGap: wraps } : {}) }),
    ...(along === 'start' ? {} : { justifyContent: said(along) }), ...(across === 'stretch' ? {} : { alignItems: said(across) }),
  })
  // What is in a view without a `zIndex` is ordered among the views around it, so the last of some that open has one as well.
  const kidIn = (stack: Stack, kid: Node, i: number): Code => {
    const { is, across, height, kids } = stack, lift = liftOf(kids, i)
    return viewOf(kid, { in: is, across, hugs: is === 'column' && height.is === 'hug' }, lift === undefined ? {} : { zIndex: lift })
  }
  const kidsIn = (stack: Stack): readonly Code[] => stack.kids.map((kid, i) => kidIn(stack, kid, i))
  /** The name of the title of something that opens, where it has one. What hears the press says that: React Native leaves out a view that has nothing else, and its name with it. Where it has another one once that is open, `by` is asked which. */
  const calledBy = ({ kids: [title] }: Stack, name: string, by: (ways: string) => string): string | false => {
    const ways = title && eitherOf(title, ({ means: { whole: isWhole, label = '', made } }) => (isWhole ? says.valued(label, made) : 'undefined'))
    return ways && ways[0] !== ways[1] ? `${name}={${by(ways.join(' : '))}}` : title?.means.whole === true && says.given(name, title.means.label ?? '', title.means.made)
  }
  /** What is only there while that is so. */
  const shownWhile = (now: string, all: readonly Code[]): Code => {
    const [only = [], second] = all, code = second === undefined && only[0]?.startsWith('<') ? only : element('', [], all.flat())
    return !all.length ? [] : code.length === 1 ? [`{${now} && ${code[0]}}`] : [`{${now} && (`, ...indented(code), ')}']
  }
  /** The title of what opens, where `by` says whether that is open, and what it opens. `ways` is what it is either way, where the whole title is another thing then and not only called something else. */
  const unfolded = (stack: Stack, by: string): { readonly title: Code; readonly ways: readonly [Code, Code] | undefined; readonly rest: readonly Code[] } => {
    const [title, ...rest] = stack.kids, before = isOpen, write = (one: Node): Code => kidIn(stack, one.means.whole ? { ...one, means: {} } : one, 0)
    isOpen = by
    const both = title && eitherOf(title, write), ways = both && both[0].join('\n') !== both[1].join('\n') ? both : undefined, head = ways || !title ? [] : both?.[0] ?? write(title)
    isOpen = before
    return { title: head, ways, rest: rest.map((kid, i) => kidIn(stack, kid, i + 1)) }
  }
  /** What goes to `Folds` beside its style, and what stands in it. Its title is the first of that, or is told whether it is open where it changes with that. */
  const foldingOf = (stack: Stack): { readonly given: readonly (string | Code)[]; readonly holds: Code } => {
    const [first] = stack.kids, by = first && isTurning(first) ? (told ||= free('isOpen')) : undefined, { title, ways, rest } = unfolded(stack, by ?? '')
    return by === undefined || (first?.instead && !ways) ? { given: [], holds: [title, ...rest].flat() } : { given: [making('title', by, ways ? either(by, ways) : title)], holds: rest.flat() }
  }
  const foldsBy = (stack: Stack): Given => [stack.folds === 'open' && 'open', calledBy(stack, 'called', ways => { told ||= free('isOpen'); return `${told} => (${told} ? ${ways})` })]
  /** A view of its own that opens and closes, in one that does something else. */
  const foldsIn = (stack: Stack): Code => { const style = wears('folds', stackBy(stack)), { given, holds: inside } = foldingOf(stack); return element(use('Folds'), [style, ...foldsBy(stack), ...given], inside) }
  /** Its title opens and closes what comes after it. */
  const openingOf = (node: Stack, { now, change }: Kept): Code => {
    const { title: same, ways, rest } = unfolded(node, now), title = ways ? held(either(now, ways)) : same
    return [...element(use('Pressable'), ['role="button"', calledBy(node, 'aria-label', ways => `${now} ? ${ways}`), `aria-expanded={${now}}`, `onPress={() => ${change}(!${now})}`], title), ...shownWhile(now, rest)]
  }

  /** Its edges are told from inside the border of what holds it. */
  const freeOf = (one: Free, around: Pick<Node, 'look' | 'at'>): Code => {
    const ways = eitherOf(one.node, node => freeOf({ ...one, node }, around))
    if (ways) return held(either(isOpen, ways))
    const { look: { edges }, at: on } = around
    // It is given no more than what it stands on, and its words can be longer than that. Android gives words whole pixels, so in just the room that they had in a browser the last of them would be gone.
    const { from } = one, spill = spillOf(one, on), isWhole = spill !== undefined && !canBreak(one.node) && one.node.height.is !== 'part'
    const node: Node = spill === undefined ? one.node : isWhole ? { ...one.node, pushes: {} } : { ...one.node, least: { ...one.node.least, width: Math.ceil(spill) + 1 } }
    const at = Object.fromEntries(PLACES.flatMap((side): readonly (readonly [string, Value])[] => { const far = from[side]; return far === undefined ? [] : 'px' in far ? [[side, far.px - (edges[side]?.width ?? 0)]] : [[side, `${Math.round(far.part * 10000) / 100}%`], ...(far.and ? [[`margin${capped(side)}`, far.and] as const] : [])] }))
    const view = (style: Style) => viewOf(node, { in: 'free', across: 'start', hugs: false }, style), sits: Style = { position: 'absolute', ...at, ...Object.fromEntries(wholeOf(one).map(side => [side, '100%'])) }
    return isWhole ? element(use('View'), [wears('overhang', { ...sits, width: ROOMY, flexDirection: 'row', ...(from.left ? {} : { justifyContent: said('end') }), pointerEvents: 'box-none' })], view({})) : view(sits)
  }

  /** So much of a page as is easier to read under a name of its own has one. The fields that are in it are kept there, so all of a group have to be. Some of a title would not know there whether its part is open. */
  const apartly = (node: Node, made: () => Code): Code => {
    const before = states
    states = []
    const code = made()
    if (own || code.length <= LONG || page.includes(node) || choices.isTorn(node) || choices.isClosable(node) || isTurning(node)) { states = [...before, ...states]; return code }
    const name = once(typeFor(node.called ?? node.is))
    parts.push({ name, states, code })
    states = before
    return [`<${name} />`]
  }
  function viewOf(node: Node, place: Place, at: Style = {}): Code {
    const ways = eitherOf(node, one => viewOf(one, place, at))
    if (ways) return held(either(isOpen, ways))
    if (node.is === 'slot') { slots.set(node.takes, place); return [`{${says.named(node.takes)}}`] }
    if (node.use?.is !== undefined) return calledAt(node, node.use, componentAt(node.use.is), place, at)
    // The rows that a grid becomes are views as well.
    return drawnOf(node.is === 'grid' ? lettingThrough(ungridded(node, (what, say) => missAt(node)(what, say, 'approximated'))) as Stack : node, place, at, node)
  }
  /** A component has its look from its own view. Only its room there, and what it is given, is said of it. */
  const calledAt = (node: Node, its: Use, { component, slots: inside }: Slotted, place: Place, at: Style): Code => apartly(node, () => callOf(component, {
    use: its, says, takes, style: wears(calledOf(node, camel(component.name) ?? 'part'), { ...at, ...apartFrom(roomOf(node, place), roomOf(component.body, OWN)) }), test: testOf(its.at),
    keeps: ({ keeps, ...start }, of) => (keeps === undefined ? keeping(start, of) : { now: keeps, change: changeOf(keeps, takes) }),
    shows: (slot, { nodes }) => nodes.flatMap(one => viewOf(one, inside.get(slot)!)),
  }))
  /** `whole` is what the tree has there. */
  function drawnOf(drawn: Exclude<Node, Slot | { is: 'grid' }>, place: Place, at: Style, whole: Node): Code {
    const { node, upper, dashes } = parted(drawn), { look, pad, over: above, under: below, means } = node, room: Style = { ...at, ...roomOf(node, place), ...(isThrough(node) ? { pointerEvents: node.through === 'all' ? 'none' : 'box-none' } : {}) }, isTapped = isPressed(node)
    // A page takes a share for one of how large the box is. React Native takes it for one of the room that the box was offered, and that inside its `padding`. What covers the box is offered just what that is.
    const laid = (some: readonly Free[]): Code => { const code = some.flatMap(one => freeOf(one, node)); return some.some(hasShare) ? element(use('View'), [wears('cover', { ...COVERS, pointerEvents: 'box-none' })], code) : code }
    const freely = (some: readonly Free[], opened?: Kept): Code => { const opening = opened ? some.filter(one => one.opens) : []; return [...laid(some.filter(one => !opening.includes(one))), ...(opened && opening.length ? shownWhile(opened.now, [laid(opening)]) : [])] }
    const beside: Beside | undefined = upper.length || dashes.length || above.length || below.length ? { behind: () => [...layersOf(node, upper), ...dashes, ...freely(below)], above: opened => freely(above, opened) } : undefined
    const isLevel = place.in === 'row' && (node.self ?? place.across) === 'baseline'
    if (node.is === 'field') return fieldOf(node, place, room, beside)
    // Only a view lets a tap through.
    const isPlain = !beside && !hasRoom(pad) && !isTapped && !isThrough(node)
    if (node.is === 'words' && isBare(look) && isPlain && place.in !== 'free') return textOf(node, place, room, calledOf(node, means.heading ? 'heading' : 'text'), toldBy(node), isLevel)
    if (node.is === 'picture' && node.picture !== undefined && isPlain) return shown(node.picture, node.fit, [wearsAt(place, calledOf(node, 'picture'), { ...ofRoom(room), ...wornBy(look, ink) }), ...toldBy(node)])
    // The first thing in what opens and closes is its title, so nothing else can stand there with it. Where something opens over what is around it, the page knows of that.
    const isMenu = isOpening(node), folds = isStack(node) && !isMenu && node.folds ? node : undefined, isFolding = folds !== undefined && !beside && !isTapped
    return apartly(whole, () => {
      // Its own style comes before those of what it holds, as in the code.
      const head = isStack(node) && node.scrolls ? scrolled(node, place, room) : [wearsAt(place, calledOf(node, USUAL[node.is]), { ...(isStack(node) && (!folds || isFolding) ? stackBy(node) : {}), ...(node.is === 'words' && node.down && (node.height.is !== 'hug' || node.least.height !== undefined) ? { justifyContent: said(node.down) } : {}), ...room, ...padded(node), ...wornBy(look, ink) }), ...(isFolding ? foldsBy(folds) : []), ...toldBy(node), pressedBy(node.means)]
      const opened = isMenu && isStack(node) ? keptAs(openedAs(nameFor(node.called ?? '')), String(node.folds === 'open')) : undefined, behind = beside?.behind() ?? []
      const folding = isFolding ? foldingOf(folds) : undefined, inside = opened && isStack(node) ? openingOf(node, opened) : folding ? folding.holds : folds ? foldsIn(folds) : holds(node, isLevel)
      return element(use(isTapped ? 'Pressable' : isStack(node) && node.scrolls ? 'ScrollView' : isFolding ? 'Folds' : 'View'), [...head, ...(folding?.given ?? [])], [...behind, ...inside, ...(beside?.above(opened) ?? [])])
    })
  }
  /** What it wears stays while what it holds moves. */
  const scrolled = (node: Stack, place: Place, room: Style): Given => {
    const name = calledOf(node, 'strip'), inside = wearing(styled(`${name}Content`, { flexGrow: 1, ...stackBy(node), flexDirection: node.is, ...padded(node) }), 'contentContainerStyle')
    return ['horizontal', 'showsHorizontalScrollIndicator={false}', wearsAt(place, name, { ...room, flexGrow: 0, ...wornBy(node.look, ink) }), inside, ...toldBy(node)]
  }
  /** What stands in a view of its own. */
  function holds(node: Exclude<Node, { is: 'grid' | 'field' | 'slot' }>, isLevel: boolean): Code {
    switch (node.is) {
      case 'row': case 'column': return kidsIn(node).flat()
      case 'words': return textOf(node, { in: 'column', across: 'stretch', hugs: true }, {}, `${calledOf(node, 'box')}Words`, [], isLevel)
      case 'drawing': return element('SvgXml', [`xml={${drawing(node)}}`, 'width="100%"', 'height="100%"'])
      case 'picture': return node.picture === undefined ? [] : shown(node.picture, node.fit, [wears('fills', { width: '100%', height: '100%' })])
    }
  }
  return { viewOf, freeOf, slots, parts, states: () => states }
}

const OUTER: Readonly<Record<string, Drawn['wears']>> = { Text: 'TextStyle', Words: 'TextStyle', TextInput: 'TextStyle', Image: 'ImageStyle' }
/** `shared` are the names of styles that the file of the page has beside those of its views. */
export function writeScreen(screen: Screen, names: Names, missAt: (node: Node, own?: Component) => Miss, shared: readonly string[]): Written {
  const { body, over, under, components } = screen, choices = choicesOf(screen), groups = new Map<string, Known>()
  /** Whoever uses one has to know where in it things stand, so it is written before that, with all the ways that its part looks. */
  const componentAt = (name: string): Slotted => {
    const { part } = components.find(one => one.name === name)!, known = groups.get(part)
    if (known) return known.drawn.find(one => one.component.name === name)!
    const sheet = sheeting(), drawn = components.filter(one => one.part === part).toSorted((a, b) => (a.name < b.name ? -1 : 1)).map((own): Slotted => {
      const { viewOf, slots, states } = writing({ names, choices, sheet, componentAt, missAt: node => missAt(node, own), own }), code = viewOf(own.body, OWN)
      return { component: own, states: states(), code, wears: OUTER[/^<(\w+)/.exec(code[0]!)?.[1] ?? ''] ?? 'ViewStyle', slots }
    })
    groups.set(part, { part, sheet, drawn })
    return componentAt(name)
  }
  // All of the page, and the one thing that it can be in, need no name of their own.
  const sheet = sheeting(shared), { viewOf, freeOf, parts, states } = writing({ names, choices, sheet, componentAt, missAt, page: [body, ...(isStack(body) && body.kids.length === 1 ? body.kids : [])], taken: [names.whole, ...components.map(one => one.name)] })
  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).flatMap(one => freeOf(one, { look: BARE }))
  const main = viewOf(body, { in: 'column', across: 'stretch', hugs: true }), loose = [free(under, false), free(over, false)] as const
  const page = loose.some(code => code.length) ? element(sheet.use('View'), [], [...loose[0], ...main, ...loose[1]]) : main, held = [...free(under, true), ...free(over, true)]
  return { page, held, states: states(), parts: parts.toReversed(), sheet, groups: [...groups.values()] }
}
