// Writes the code of a screen for React Native from its tree.
import { type Code, indented, naming, number, typeFor } from '../code.ts'
import { ungridded } from '../plain.ts'
import { BARE, type Drawing, type Edge, type Field, type Fit, type Free, isBare, isStack, leadOf, type Node, type Paint, type Run, type Screen, type Sides, type Stack, type Type, type Words } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { comesAgain, drawnAgain } from './again.ts'
import { element, nameFor, type Style, told, type Value, valued, worded } from './code.ts'
import { type Ink, isEven, padded, type Place, roomOf, said, wornBy } from './style.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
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
/** What shows a picture: a file that the app loads, or the text of a drawing. */
export type Shown = { readonly is: 'file'; readonly source: string } | { readonly is: 'drawing'; readonly xml: string }
export interface Part { readonly name: string; readonly code: Code }
export interface Written { readonly page: Code; readonly held: Code; readonly parts: readonly Part[]; readonly styles: Code; /** What of React Native it uses. */ readonly uses: readonly string[] }

/** So many lines of one part are easier to read under a name of their own. */
const LONG = 40
const WIDE = 100
const PLACES = ['top', 'right', 'bottom', 'left'] as const
const HANGUL = /[\uac00-\ud7a3]/
/** How an SVG lies in its room where it is not as wide for its height as that. */
const KEEPS = { cover: 'xMidYMid slice', contain: 'xMidYMid meet', fill: 'none', none: 'xMidYMid meet' } as const
const RESIZE = { cover: 'cover', contain: 'contain', fill: 'stretch', none: 'center' } as const
const LINED = { under: 'underline', through: 'line-through' } as const
/** What to call something where its author did not. */
const USUAL: Readonly<Record<Exclude<Node, { is: 'grid' | 'field' }>['is'], string>> = { row: 'row', column: 'column', words: 'box', drawing: 'icon', picture: 'picture' }
/** What a part cannot be called, because React Native has it. */
const TAKEN = ['Folds', 'Image', 'Pressable', 'ScrollView', 'StatusBar', 'StyleSheet', 'SvgXml', 'Switch', 'Text', 'TextInput', 'View', 'Words']
type Given = readonly (string | false | undefined)[]
/** What lies in something beside what it holds. */
interface Beside { readonly behind: () => Code; readonly above: () => Code }

/** What is not set by the size and the font of some words. */
const letters = ({ ink: colour, tracking, lined, even, italic }: Type, ink: Ink): Style => ({
  color: ink(colour), ...(tracking ? { letterSpacing: tracking } : {}), ...(lined ? { textDecorationLine: LINED[lined.is], ...(lined.ink ? { textDecorationColor: ink(lined.ink) } : {}) } : {}), ...(even ? { fontVariant: ['tabular-nums'] } : {}), ...(italic ? { fontStyle: 'italic' } : {}),
})
/** What a style has that the one around it does not have, for words among others. */
const apartFrom = (own: Style, around: Style): Style => ({
  ...Object.fromEntries(Object.entries(own).filter(([key, value]) => around[key] === undefined || valued(around[key]) !== valued(value))),
  ...(around['letterSpacing'] !== undefined && own['letterSpacing'] === undefined ? { letterSpacing: 0 } : {}),
})
/** React Native gives a picture the size of its file where its style does not say another. */
const ofRoom = (room: Style): Style => ({ ...(room['width'] === undefined ? { width: 'auto' } : {}), ...(room['height'] === undefined ? { height: 'auto' } : {}), ...room })
const hasRoom = (pad: Sides): boolean => PLACES.some(side => pad[side] !== 0)
const COVERS: Style = { position: 'absolute', top: 0, right: 0, bottom: 0, left: 0 }
const hasShare = ({ from, node: { width, height } }: Free): boolean => width.is === 'part' || height.is === 'part' || PLACES.some(side => { const far = from[side]; return far !== undefined && 'part' in far })
/** Letters that stand out of their lines by less than that look as they should. */
const FAINT = 0.5
/** More room above and below, which the margins take back. `isTold` is for a style that has both already where nothing else sets a margin. */
function roomier(room: Style, by: number, isTold: boolean): Style {
  const { marginTop, marginBottom, ...rest } = room, back = (margin: Value | undefined): Value => (typeof margin === 'number' ? margin - by : margin ?? -by), isPlain = marginTop === undefined && marginBottom === undefined
  const sized = Object.fromEntries(Object.entries(rest).map(([key, value]) => [key, /^(?:height|minHeight|maxHeight)$/.test(key) && typeof value === 'number' ? value + 2 * by : value]))
  return { ...sized, ...(isPlain ? (isTold ? {} : { marginVertical: -by }) : { ...(isTold && marginTop === undefined ? {} : { marginTop: back(marginTop) }), ...(isTold && marginBottom === undefined ? {} : { marginBottom: back(marginBottom) }) }) }
}

export function writeScreen({ body, over, under }: Screen, { ink, face, tall, drawing, picture, tells }: Names, missAt: (node: Node) => Miss): Written {
  const sheet = new Map<string, { readonly name: string; readonly code: Code }>(), parts: Part[] = [], uses = new Set<string>(), once = naming(), oncePart = naming()
  /** The whole of it needs no name of its own either. */
  const page = isStack(body) && body.kids.length === 1 ? body.kids[0] : body
  for (const name of TAKEN) oncePart(name)
  // Those around all of them.
  for (const name of ['screen', 'canvas', 'below', 'held']) once(name)
  const use = (name: string): string => { uses.add(name); return name }

  /** `style={styles.title}`. Views that wear the same share it. */
  const styled = (called: string, style: Style, ...sets: readonly (string | undefined)[]): string | undefined => {
    const all = [...sets.flatMap(set => (set === undefined ? [] : [`...${set}`])), ...Object.entries(style).map(([key, value]) => `${key}: ${valued(value)}`)], key = all.join(', '), known = sheet.get(key)
    if (!all.length) return undefined
    if (known) return `style={styles.${known.name}}`
    const name = once(called), line = `${name}: { ${key} },`
    sheet.set(key, { name, code: line.length <= WIDE ? [line] : [`${name}: {`, ...indented(all.map(one => `${one},`)), '},'] })
    return `style={styles.${name}}`
  }
  const calledOf = (node: Node, usual: string): string => nameFor(node.called ?? '') ?? usual
  /** What it is for whoever does not see it, and its name for a test. */
  const toldBy = ({ is, means, mark }: Node): Given => {
    const isPressed = means.button === true || means.link !== undefined, role = means.button ? 'button' : isPressed ? 'link' : means.done !== undefined ? 'progressbar' : means.label !== undefined && (is === 'drawing' || is === 'picture') ? 'img' : undefined
    // Without that nobody hears the name of a picture. On a view that holds others it hides them.
    return [(role === 'img' || means.whole || means.done !== undefined) && 'accessible', role && `role="${role}"`, means.label !== undefined && `aria-label=${told(means.label)}`, ...(means.done === undefined ? [] : ['aria-valuemin={0}', 'aria-valuemax={100}', `aria-valuenow={${Math.round(means.done * 100)}}`]), means.silent && 'aria-hidden', tells && mark !== undefined && `testID="${mark}"`]
  }

  // -- Words --
  const setBy = (type: Type, lead?: number): { readonly set?: string; readonly style: Style } => {
    const font = face(type), size = number(type.size), line: Style = lead === undefined ? {} : { lineHeight: lead }
    return font === undefined ? { style: { fontSize: type.size, fontWeight: String(type.weight), ...line } } : { set: lead === undefined ? `run(${font}, ${size})` : `set(${font}, ${size}, ${number(lead)})`, style: {} }
  }
  /** `isLevel` is for words that stand on one line with others. */
  const textOf = (node: Words, room: Style, called: string, given: Given, isLevel: boolean): Code => {
    const { runs, align, straight, balanced, mostRows, byWord } = node, main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)), isLined = runs.every(run => JSON.stringify(run.type.lined) === JSON.stringify(main.type.lined))
    // A line with some of the words is not taken back for the others.
    const around = letters(isLined ? main.type : { ...main.type, lined: undefined }, ink)
    const inside = (run: Run): Code => {
      const { type, to, ground, raised, text } = run, isSet = faceOf(type) === faceOf(main.type) && type.size === main.type.size, by = isSet ? { style: {} } : setBy(type), style: Style = { ...by.style, ...apartFrom(letters(type, ink), around), ...(ground === undefined ? {} : { backgroundColor: ink(ground) }) }
      if (raised) missAt(node)('words above or below the line of the others', 'They stand on the same line.', 'approximated')
      const own = styled(run === main ? 'words' : type.weight > main.type.weight ? 'strong' : to === undefined ? 'part' : 'link', style, by.set)
      return own === undefined && to === undefined ? [worded(text)] : element('Text', [own, to !== undefined && 'role="link"'], [worded(text)])
    }
    // A line that stays alone can be as high as its letters. React Native leaves the room above words out when it looks for the line that they stand on.
    const lead = leadOf(runs), high = Math.max(...runs.map(run => tall(run.type))), over = high - lead, isLow = over > FAINT, isAlone = straight || (isLevel && node.rows === 1), by = isAlone ? over / 2 : Math.ceil(over)
    const { set, style } = setBy(main.type, isLow && isAlone ? high : lead), sets = [set, isLow && !isAlone && `lowered(${number(over)})`].filter(one => typeof one === 'string')
    const all: Style = { ...style, ...around, ...(align === 'start' ? {} : { textAlign: align === 'center' ? 'center' : 'right' }), ...(isLow ? roomier(room, by, !isAlone) : room) }
    // More of them than one end where their author ends them.
    const rows = mostRows ?? (straight && !runs.some(run => run.text.includes('\n')) ? 1 : undefined), isKorean = byWord && !straight && runs.some(run => HANGUL.test(run.text))
    return element(use(isKorean ? 'Words' : 'Text'), [
      styled(called, all, ...sets), node.means.heading !== undefined && 'role="heading"', ...given, rows !== undefined && `numberOfLines={${rows}}`, rows !== undefined && mostRows === undefined && 'ellipsizeMode="clip"', balanced && 'textBreakStrategy="balanced"',
    ], runs.length === 1 ? [worded(runs[0]!.text)] : runs.flatMap(inside))
  }
  const faceOf = (type: Type): string => face(type) ?? `${type.weight}`

  // -- What people fill in --
  const fieldOf = (field: Field, room: Style, beside: Beside | undefined): Code => {
    const { kind, value, hint, hintInk, type, on, means, at, look } = field, name = means.label ?? (hint || undefined), called = calledOf(field, kind === 'choice' || kind === 'range' ? kind : 'field'), test = tells && field.mark !== undefined && `testID="${field.mark}"`, saying = [name !== undefined && `aria-label=${told(name)}`, test]
    const around = (inside: Code): Code => (beside ? [...beside.behind(), ...inside, ...beside.above()] : inside)
    if (kind === 'check' || kind === 'one of') {
      missAt(field)('a box to tick', 'It is the switch of the system.', 'approximated')
      return element(use('Switch'), [styled(calledOf(field, 'switch'), room), ...saying, `value={${on}}`])
    }
    // The system puts the words of a field in the middle of its height, and has another height for a line of them.
    const { set, style } = setBy(type), words: Style = { ...style, ...letters(type, ink) }, box: Style = { ...room, ...wornBy(look, ink), ...(at && field.height.is === 'hug' ? { height: at.h } : {}) }
    if (kind === 'choice') {
      const head = [styled(called, { ...box, ...padded(field), justifyContent: 'center' }), 'role="combobox"', ...saying]
      return element(use('Pressable'), head, around(element(use('Text'), [styled('chosen', words, set)], [worded(value || hint || ' ')])))
    }
    if (kind === 'range') {
      missAt(field)('a slider', 'React Native has none of its own. Only its place is here.')
      return element(use('View'), [styled(called, { ...box, ...padded(field) }), 'role="slider"', ...saying], around([]))
    }
    // Android keeps room free in a field by itself, and a browser does not make one narrower than it would have it.
    const inside: Style = { padding: 0, ...padded(field), ...(kind === 'long text' ? { textAlignVertical: 'top' } : {}) }, frame: Style = 'flex' in room || 'flexGrow' in room ? { ...box, minWidth: 0 } : box
    const input = (style: Style, name: string, given: Given): Code => element(use('TextInput'), [styled(name, { ...words, ...style, ...inside }, set), ...given, value !== '' && `defaultValue=${told(value)}`, ...(hint ? [`placeholder=${told(hint)}`, `placeholderTextColor={${valued(ink(hintInk))}}`] : []), kind === 'long text' && 'multiline'])
    if (!beside) return input(frame, called, saying)
    const head = [styled(called, frame), test]
    return element(use('View'), head, around(input({ flex: 1 }, `${called}Words`, saying.slice(0, 1))))
  }

  // -- Rows and columns --
  const stackBy = ({ is, gap, along, across, wraps, kids }: Stack): Style => ({
    ...(is === 'row' ? { flexDirection: 'row' } : {}), ...(wraps === undefined ? {} : { flexWrap: 'wrap' }), ...(kids.length < 2 ? {} : wraps === undefined || wraps === gap ? (gap ? { gap } : {}) : { ...(gap ? { columnGap: gap } : {}), ...(wraps ? { rowGap: wraps } : {}) }),
    ...(along === 'start' ? {} : { justifyContent: said(along) }), ...(across === 'stretch' ? {} : { alignItems: said(across) }),
  })
  const kidsOf = ({ is, across, height, kids }: Stack): Code => kids.flatMap(kid => viewOf(kid, { in: is, across, hugs: is === 'column' && height.is === 'hug' }))

  /** Its edges are told from inside the border of what holds it. */
  const freeOf = ({ from, node }: Free, { look: { edges } }: Pick<Node, 'look'>): Code => {
    const at = Object.fromEntries(PLACES.flatMap((side): readonly (readonly [string, Value])[] => { const far = from[side]; return far === undefined ? [] : [[side, 'px' in far ? far.px - (edges[side]?.width ?? 0) : `${Math.round(far.part * 10000) / 100}%`]] }))
    return viewOf(node, { in: 'free', across: 'start', hugs: false }, { position: 'absolute', ...at })
  }

  /** A picture in a room that its style gives. */
  const shown = (file: string, fit: Fit | 'repeat', given: Given, once?: () => void): Code => {
    const one = picture(file)
    if (one.is === 'file') return element(use('Image'), [`source={${one.source}}`, ...given, fit !== 'cover' && `resizeMode="${fit === 'repeat' ? fit : RESIZE[fit]}"`])
    if (fit === 'repeat') once?.()
    return element(use('View'), given, element('SvgXml', [`xml={${one.xml}}`, 'width="100%"', 'height="100%"', `preserveAspectRatio="${KEEPS[fit === 'repeat' ? 'none' : fit]}"`]))
  }
  /** What of its look is a view of its own: a picture, what comes again, what lies on one of them, and dashes that are not on every side. */
  const parted = <N extends Node>(node: N): { readonly node: N; readonly upper: readonly Paint[]; readonly dashes: Code } => {
    const { ground, edges } = node.look, lowest = ground.findLastIndex(paint => paint.is === 'picture' || paint.is === 'tiles' || comesAgain(paint)), dashed = isEven(edges) ? [] : PLACES.filter(side => edges[side]?.dashed)
    if (lowest < 0 && !dashed.length) return { node, upper: [], dashes: [] }
    // What it keeps free inside has room for them already.
    const others = Object.fromEntries(Object.entries(edges).filter(([side]) => !dashed.some(one => one === side)))
    return { node: { ...node, look: { ...node.look, ground: ground.slice(lowest + 1), edges: others } }, upper: ground.slice(0, lowest + 1), dashes: dashed.flatMap(side => dashesOf(side, edges[side]!)) }
  }
  /** iOS draws dashes only on a view that has them on every side, so one side is cut out of such a view. */
  const dashesOf = (side: keyof Sides, { width, colour }: Edge): Code => {
    const [long, ends] = side === 'top' || side === 'bottom' ? ['height', ['left', 'right']] as const : ['width', ['top', 'bottom']] as const, at = (px: number): Style => ({ position: 'absolute', [side]: 0, ...Object.fromEntries(ends.map(end => [end, px])) })
    return element(use('View'), [styled('dashes', { ...at(0), [long]: width, overflow: 'hidden' })], element('View', [styled('dash', { ...at(-width), [long]: 4 * width, borderWidth: width, borderStyle: 'dashed', borderColor: ink(colour) })]))
  }
  const layersOf = (node: Node, upper: readonly Paint[]): Code => {
    const { look: { corners, edges }, at } = node, round = corners.some(Boolean) ? wornBy({ ...BARE, corners }, ink) : {}
    // They lie inside its border.
    const edge = (side: keyof typeof edges) => edges[side]?.width ?? 0, inside = at && { w: at.w - edge('left') - edge('right'), h: at.h - edge('top') - edge('bottom') }
    const pictured = (file: string, fit: Fit | 'repeat', once?: () => void) => shown(file, fit, [styled('ground', { ...COVERS, ...ofRoom({}), ...round }), 'aria-hidden'], once)
    return upper.toReversed().flatMap(paint => {
      if (paint.is === 'picture') return pictured(paint.picture, paint.fit)
      if (comesAgain(paint)) {
        const { svg, left, top } = drawnAgain(paint.is === 'tiles' ? { ...paint, x: paint.x - edge('left'), y: paint.y - edge('top') } : paint, inside), isShifted = left !== 0 || top !== 0
        const shown = element('SvgXml', [`xml={${drawing({ svg, called: paint.is === 'tiles' ? 'tiles' : 'stripes', means: {} })}}`, 'width="100%"', 'height="100%"'])
        return element(use('View'), [styled('shade', { ...COVERS, ...round, ...(corners.some(Boolean) || isShifted ? { overflow: 'hidden' } : {}) })], isShifted ? element('View', [styled('shifted', { ...COVERS, top, left })], shown) : shown)
      }
      if (paint.is === 'tiles') {
        if (paint.size && paint.of.is === 'picture') missAt(node)('a picture in tiles of a size', 'They are as large as its file.', 'approximated')
        return paint.of.is === 'picture' ? pictured(paint.of.picture, 'repeat', () => missAt(node)('a drawing laid in tiles', 'It is there once.', 'approximated')) : []
      }
      return element(use('View'), [styled('shade', { ...COVERS, ...round, ...wornBy({ ...BARE, ground: [paint] }, ink) })])
    })
  }

  function viewOf(whole: Node, place: Place, at: Style = {}): Code {
    if (whole.is === 'grid') return viewOf(ungridded(whole, (what, say) => missAt(whole)(what, say, 'approximated')), place, at)
    const { node, upper, dashes } = parted(whole), { look, pad, over: above, under: below, means } = node, room: Style = { ...at, ...roomOf(node, place) }, isPressed = means.button === true || means.link !== undefined
    // React Native takes a share for one of the room inside `padding`, and a page for one of all of it.
    const free = (some: readonly Free[]): Code => { const code = some.flatMap(one => freeOf(one, node)); return some.some(hasShare) && Object.keys(padded(node)).length ? element(use('View'), [styled('cover', { ...COVERS, pointerEvents: 'box-none' })], code) : code }
    const beside: Beside | undefined = upper.length || dashes.length || above.length || below.length ? { behind: () => [...layersOf(node, upper), ...dashes, ...free(below)], above: () => free(above) } : undefined
    const isLevel = place.in === 'row' && (node.self ?? place.across) === 'baseline'
    if (node.is === 'field') return fieldOf(node, room, beside)
    if (node.is === 'words' && isBare(look) && !beside && !hasRoom(pad) && !isPressed && place.in !== 'free') return textOf(node, room, calledOf(node, means.heading ? 'heading' : 'text'), toldBy(node), isLevel)
    if (node.is === 'picture' && node.picture !== undefined && !beside && !hasRoom(pad) && !isPressed) return shown(node.picture, node.fit, [styled(calledOf(node, 'picture'), { ...ofRoom(room), ...wornBy(look, ink) }), ...toldBy(node)])
    // The first thing in what opens and closes is its title, so nothing else can stand there with it.
    const folds = isStack(node) ? node.folds : undefined, isOpen = folds === 'open' && 'open', isFolding = folds !== undefined && !beside && !isPressed, isInside = folds !== undefined && !isFolding
    // Its own style comes before those of what it holds, as in the code.
    const head = isStack(node) && node.scrolls ? scrolled(node, room) : [styled(calledOf(node, USUAL[node.is]), { ...(isStack(node) && !isInside ? stackBy(node) : {}), ...(node.is === 'words' && node.down && (node.height.is !== 'hug' || node.least.height !== undefined) ? { justifyContent: said(node.down) } : {}), ...room, ...padded(node), ...wornBy(look, ink) }), isFolding && isOpen, ...toldBy(node)]
    const behind = beside?.behind() ?? [], inside = isInside && isStack(node) ? element(use('Folds'), [styled('folds', stackBy(node)), isOpen], holds(node, isLevel)) : holds(node, isLevel)
    const code = element(use(isPressed ? 'Pressable' : isStack(node) && node.scrolls ? 'ScrollView' : isFolding ? 'Folds' : 'View'), head, [...behind, ...inside, ...(beside?.above() ?? [])])
    if (code.length <= LONG || whole === body || whole === page) return code
    const name = oncePart(typeFor(node.called ?? node.is))
    parts.push({ name, code })
    return [`<${name} />`]
  }
  /** What it wears stays while what it holds moves. */
  const scrolled = (node: Stack, room: Style): Given => {
    const name = calledOf(node, 'strip'), inside = styled(`${name}Content`, { flexGrow: 1, ...stackBy(node), flexDirection: node.is, ...padded(node) })?.replace('style=', 'contentContainerStyle=')
    return ['horizontal', 'showsHorizontalScrollIndicator={false}', styled(name, { ...room, flexGrow: 0, ...wornBy(node.look, ink) }), inside, ...toldBy(node)]
  }
  /** What stands in a view of its own. */
  function holds(node: Exclude<Node, { is: 'grid' | 'field' }>, isLevel: boolean): Code {
    switch (node.is) {
      case 'row': case 'column': return kidsOf(node)
      case 'words': return textOf(node, {}, `${calledOf(node, 'box')}Words`, [], isLevel)
      case 'drawing': return element('SvgXml', [`xml={${drawing(node)}}`, 'width="100%"', 'height="100%"'])
      case 'picture': return node.picture === undefined ? [] : shown(node.picture, node.fit, [styled('fills', { width: '100%', height: '100%' })])
    }
  }

  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).flatMap(one => freeOf(one, { look: BARE }))
  const main = viewOf(body, { in: 'column', across: 'stretch', hugs: true }), loose = [free(under, false), free(over, false)] as const
  const whole = loose.some(code => code.length) ? element(use('View'), [], [...loose[0], ...main, ...loose[1]]) : main, held = [...free(under, true), ...free(over, true)]
  return { page: whole, held, parts: parts.toReversed(), styles: [...sheet.values()].flatMap(({ code }) => code), uses: [...uses].toSorted() }
}
