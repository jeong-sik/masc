// Writes the code of a screen for React Native from its tree.
import { type Code, indented, naming, number, typeFor } from '../code.ts'
import type { Miss } from '../looks.ts'
import { ungridded } from '../plain.ts'
import { BARE, type Drawing, type Field, type Free, isBare, isStack, leadOf, type Node, type Picture, type Run, type Screen, type Sides, type Stack, type Type, type Words } from '../screen.ts'
import { element, nameFor, type Style, told, type Value, valued, worded } from './code.ts'
import { type Ink, padded, type Place, roomOf, said, wornBy } from './style.ts'

/** What the code calls the things that stand beside it. */
export interface Names {
  readonly ink: Ink
  /** None for words in a font of the system. */
  readonly face: (type: Type) => string | undefined
  readonly drawing: (drawing: Drawing) => string
  readonly picture: (picture: string) => string
  /** Whether every view has a name for a test. */
  readonly tells: boolean
}
export interface Part { readonly name: string; readonly code: Code }
export interface Written { readonly page: Code; readonly held: Code; readonly parts: readonly Part[]; readonly styles: Code; /** What of React Native it uses. */ readonly uses: readonly string[] }

/** So many lines of one part are easier to read under a name of their own. */
const LONG = 40
const WIDE = 100
const PLACES = ['top', 'right', 'bottom', 'left'] as const
const HANGUL = /[\uac00-\ud7a3]/
const RESIZE = { cover: 'cover', contain: 'contain', fill: 'stretch', none: 'center' } as const
const LINED = { under: 'underline', through: 'line-through' } as const
/** What to call something where its author did not. */
const USUAL: Readonly<Record<Exclude<Node, { is: 'grid' }>['is'], string>> = { row: 'row', column: 'column', words: 'box', drawing: 'icon', picture: 'picture', field: 'field' }
/** What a part cannot be called, because React Native has it. */
const TAKEN = ['Image', 'Pressable', 'ScrollView', 'StyleSheet', 'SvgXml', 'Switch', 'Text', 'TextInput', 'View', 'Words']
type Given = readonly (string | false | undefined)[]

/** What is not set by the size and the font of some words. */
const letters = ({ ink: colour, tracking, lined, even, italic }: Type, ink: Ink): Style => ({
  color: ink(colour), ...(tracking ? { letterSpacing: tracking } : {}), ...(lined ? { textDecorationLine: LINED[lined] } : {}), ...(even ? { fontVariant: ['tabular-nums'] } : {}), ...(italic ? { fontStyle: 'italic' } : {}),
})
/** What a style has that the one around it does not have, for words among others. */
const apartFrom = (own: Style, around: Style): Style => ({
  ...Object.fromEntries(Object.entries(own).filter(([key, value]) => around[key] === undefined || valued(around[key]) !== valued(value))),
  ...(around['textDecorationLine'] !== undefined && own['textDecorationLine'] === undefined ? { textDecorationLine: 'none' } : {}), ...(around['letterSpacing'] !== undefined && own['letterSpacing'] === undefined ? { letterSpacing: 0 } : {}),
})
const hasRoom = (pad: Sides): boolean => PLACES.some(side => pad[side] !== 0)

export function writeScreen({ body, over, under }: Screen, { ink, face, drawing, picture, tells }: Names, missAt: (node: Node) => Miss): Written {
  const sheet = new Map<string, { readonly name: string; readonly code: Code }>(), parts: Part[] = [], uses = new Set<string>(), once = naming(), oncePart = naming()
  /** The whole of it needs no name of its own either. */
  const page = isStack(body) && body.kids.length === 1 ? body.kids[0] : body
  for (const name of TAKEN) oncePart(name)
  // The one around all of them.
  once('screen')
  const use = (name: string): string => { uses.add(name); return name }

  /** `style={styles.title}`. Views that wear the same share it. */
  const styled = (called: string, style: Style, set?: string): string | undefined => {
    const all = [...(set === undefined ? [] : [`...${set}`]), ...Object.entries(style).map(([key, value]) => `${key}: ${valued(value)}`)], key = all.join(', '), known = sheet.get(key)
    if (!all.length) return undefined
    if (known) return `style={styles.${known.name}}`
    const name = once(called), line = `${name}: { ${key} },`
    sheet.set(key, { name, code: line.length <= WIDE ? [line] : [`${name}: {`, ...indented(all.map(one => `${one},`)), '},'] })
    return `style={styles.${name}}`
  }
  const calledOf = (node: Node, usual: string): string => nameFor(node.called ?? '') ?? usual
  /** What it is for whoever does not see it, and its name for a test. */
  const toldBy = ({ is, means, mark }: Node): Given => {
    const isPressed = means.button === true || means.link !== undefined, role = means.button ? 'button' : isPressed ? 'link' : means.label !== undefined && (is === 'drawing' || is === 'picture') ? 'img' : undefined
    // Without that nobody hears the name of a picture. On a view that holds others it would hide them.
    return [role === 'img' && 'accessible', role && `role="${role}"`, means.label !== undefined && `aria-label=${told(means.label)}`, means.silent && 'aria-hidden', tells && mark !== undefined && `testID="${mark}"`]
  }

  // -- Words --
  const setBy = (type: Type, lead?: number): { readonly set?: string; readonly style: Style } => {
    const font = face(type), size = number(type.size), line: Style = lead === undefined ? {} : { lineHeight: lead }
    return font === undefined ? { style: { fontSize: type.size, fontWeight: String(type.weight), ...line } } : { set: lead === undefined ? `run(${font}, ${size})` : `set(${font}, ${size}, ${number(lead)})`, style: {} }
  }
  const textOf = (node: Words, room: Style, called: string, given: Given): Code => {
    const { runs, align, straight, mostRows, byWord } = node, main = runs.reduce((a, b) => (b.text.length > a.text.length ? b : a)), around = letters(main.type, ink)
    const inside = (run: Run): Code => {
      const { type, to, ground, raised, text } = run, isSet = faceOf(type) === faceOf(main.type) && type.size === main.type.size, by = isSet ? { style: {} } : setBy(type), style: Style = { ...by.style, ...apartFrom(letters(type, ink), around), ...(ground === undefined ? {} : { backgroundColor: ink(ground) }) }
      if (raised) missAt(node)('words above or below the line of the others', 'They stand on the same line.', 'approximated')
      const own = styled(run === main ? 'words' : type.weight > main.type.weight ? 'strong' : to === undefined ? 'part' : 'link', style, by.set)
      return own === undefined && to === undefined ? [worded(text)] : element('Text', [own, to !== undefined && 'role="link"'], [worded(text)])
    }
    const { set, style } = setBy(main.type, leadOf(runs)), all: Style = { ...style, ...around, ...(align === 'start' ? {} : { textAlign: align === 'center' ? 'center' : 'right' }), ...room }
    const rows = mostRows ?? (straight ? 1 : undefined), isKorean = byWord && !straight && runs.some(run => HANGUL.test(run.text))
    return element(use(isKorean ? 'Words' : 'Text'), [
      styled(called, all, set), node.means.heading !== undefined && 'role="heading"', ...given, rows !== undefined && `numberOfLines={${rows}}`, rows !== undefined && mostRows === undefined && 'ellipsizeMode="clip"',
    ], runs.length === 1 ? [worded(runs[0]!.text)] : runs.flatMap(inside))
  }
  const faceOf = (type: Type): string => face(type) ?? `${type.weight}`

  // -- What people fill in --
  const fieldOf = (field: Field, room: Style): Code => {
    const { kind, value, hint, type, on, means, at } = field, name = means.label ?? (hint || undefined), saying = [name !== undefined && `aria-label=${told(name)}`, tells && field.mark !== undefined && `testID="${field.mark}"`], box = { ...room, ...padded(field), ...wornBy(field.look, ink) }
    if (kind === 'check' || kind === 'one of') {
      missAt(field)('a box to tick', 'It is the switch of the system.', 'approximated')
      return element(use('Switch'), [styled(calledOf(field, 'switch'), room), ...saying, `value={${on}}`])
    }
    const { set, style } = setBy(type), words: Style = { ...style, ...letters(type, ink) }
    if (kind === 'choice') return element(use('Pressable'), [styled(calledOf(field, 'choice'), { ...box, justifyContent: 'center' }), 'role="combobox"', ...saying], element(use('Text'), [styled('chosen', words, set)], [worded(value || hint || ' ')]))
    if (kind === 'range') {
      missAt(field)('a slider', 'React Native has none of its own. Only its place is here.')
      return element(use('View'), [styled(calledOf(field, 'slider'), box), 'role="slider"', ...saying])
    }
    // The system puts the words of a field in the middle of its height.
    return element(use('TextInput'), [styled(calledOf(field, 'field'), { ...words, ...box, ...(at && field.height.is === 'hug' ? { height: at.h } : {}), ...(kind === 'long text' ? { textAlignVertical: 'top' } : {}) }, set), ...saying, value !== '' && `defaultValue=${told(value)}`, hint !== '' && `placeholder=${told(hint)}`, kind === 'long text' && 'multiline'])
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

  /** A picture behind what it holds is a view of its own, and so is what lies on that picture. */
  const layered = <N extends Node>(node: N): { readonly node: N; readonly layers: Code } => {
    const { ground } = node.look, lowest = ground.findLastIndex(paint => paint.is === 'picture'), [a, b, c, d] = node.look.corners
    for (const paint of ground) if (paint.is === 'linear' && paint.every !== undefined) missAt(node)('a gradient that comes again', 'React Native draws one only once, so it is not here.')
    if (lowest < 0) return { node, layers: [] }
    const covers: Style = { position: 'absolute', top: 0, right: 0, bottom: 0, left: 0 }, round = a || b || c || d ? wornBy({ ...BARE, corners: node.look.corners }, ink) : {}
    return {
      node: { ...node, look: { ...node.look, ground: ground.slice(lowest + 1) } },
      layers: ground.slice(0, lowest + 1).toReversed().flatMap(paint => (paint.is === 'picture'
        ? element(use('Image'), [`source={${picture(paint.picture)}}`, styled('ground', { ...covers, width: '100%', height: '100%', ...round }), paint.fit !== 'cover' && `resizeMode="${paint.tiled ? 'repeat' : RESIZE[paint.fit]}"`, 'aria-hidden'])
        : element(use('View'), [styled('shade', { ...covers, ...round, ...wornBy({ ...BARE, ground: [paint] }, ink) })]))),
    }
  }

  function viewOf(whole: Node, place: Place, at: Style = {}): Code {
    if (whole.is === 'grid') return viewOf(ungridded(whole, (what, say) => missAt(whole)(what, say, 'approximated')), place, at)
    const { node, layers } = layered(whole), { look, pad, over: above, under: below, means } = node, room: Style = { ...at, ...roomOf(node, place) }, isPressed = means.button === true || means.link !== undefined
    const isPlain = isBare(look) && !layers.length && !hasRoom(pad) && !above.length && !below.length && !isPressed
    if (node.is === 'words' && isPlain && place.in !== 'free') return textOf(node, room, calledOf(node, means.heading ? 'heading' : 'text'), toldBy(node))
    if (node.is === 'field' && !layers.length && !above.length && !below.length) return fieldOf(node, room)
    if (node.is === 'picture' && node.picture !== undefined && !layers.length && !hasRoom(pad) && !above.length && !below.length && !isPressed) return imageOf(node, { ...room, ...wornBy(look, ink) }, picture(node.picture))
    // Its own style comes before those of what it holds, as in the code.
    const head = isStack(node) && node.scrolls ? scrolled(node, room) : [styled(calledOf(node, USUAL[node.is]), { ...(isStack(node) ? stackBy(node) : {}), ...room, ...padded(node), ...wornBy(look, ink) }), ...toldBy(node)]
    const code = element(use(isPressed ? 'Pressable' : isStack(node) && node.scrolls ? 'ScrollView' : 'View'), head, [...layers, ...below.flatMap(one => freeOf(one, node)), ...holds(node), ...above.flatMap(one => freeOf(one, node))])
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
  const imageOf = (node: Picture, style: Style, source: string): Code => element(use('Image'), [`source={${source}}`, styled(calledOf(node, 'picture'), style), node.fit !== 'cover' && `resizeMode="${RESIZE[node.fit]}"`, ...toldBy(node)])
  /** What stands in a view of its own. */
  function holds(node: Exclude<Node, { is: 'grid' }>): Code {
    switch (node.is) {
      case 'row': case 'column': return kidsOf(node)
      case 'words': return textOf(node, {}, `${calledOf(node, 'box')}Words`, [])
      case 'drawing': return element('SvgXml', [`xml={${drawing(node)}}`, 'width="100%"', 'height="100%"'])
      case 'picture': return node.picture === undefined ? [] : element(use('Image'), [`source={${picture(node.picture)}}`, styled('fills', { width: '100%', height: '100%' }), node.fit !== 'cover' && `resizeMode="${RESIZE[node.fit]}"`])
      case 'field': return fieldOf(node, {})
    }
  }

  const free = (all: readonly Free[], isHeld: boolean) => all.filter(one => one.held === isHeld).flatMap(one => freeOf(one, { look: BARE }))
  const main = viewOf(body, { in: 'column', across: 'stretch', hugs: true }), loose = [free(under, false), free(over, false)] as const
  const whole = loose.some(code => code.length) ? element(use('View'), [], [...loose[0], ...main, ...loose[1]]) : main, held = [...free(under, true), ...free(over, true)]
  return { page: whole, held, parts: parts.toReversed(), styles: [...sheet.values()].flatMap(({ code }) => code), uses: [...uses].toSorted() }
}
