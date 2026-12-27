// A page as the browser laid it out, in numbers: every box, every line of words
// as it broke, and what each of them looks like. One snapshot of the browser
// tells nearly all of it, so a slide is written without asking again.
import type { Drawing, Region } from '../../eyes/look.ts'
import { lends } from '../behind.ts'
import { type Matrix, matrixOf, SAME, times } from '../matrix.ts'
import type { Paint } from './theme.ts'

/** What is asked of every box. A name that the browser does not know would refuse the whole question. */
export const PROPERTIES = [
  'display', 'position', 'float', 'order', 'z-index', 'visibility', 'opacity', 'outline-style', 'background-color', 'background-image', 'content',
  'overflow-x', 'padding-left', 'padding-right', 'border-left-width', 'border-right-width',
  'font-family', 'font-size', 'font-weight', 'font-style', 'font-stretch', 'font-variant-caps', 'font-variant-numeric', 'font-feature-settings', 'font-variation-settings',
  'letter-spacing', 'word-spacing', 'text-transform', 'text-align', 'direction', 'writing-mode', 'text-overflow', '-webkit-line-clamp', '-webkit-text-fill-color', 'text-emphasis-style',
  'text-decoration-line', 'text-decoration-style', 'text-decoration-color', 'text-decoration-thickness', 'text-underline-offset',
] as const
export type Property = (typeof PROPERTIES)[number]

/** Words that stand beside each other in one line, as they are seen. */
export interface Piece { readonly words: string; readonly box: Region }

/** Something that was laid out: an element, what stands before or after one, or a run of its words. */
export interface Laid {
  /** In the words of CSS: `h1`, `::before`. Words are `#text`, and a picture that a style puts beside an element is `#picture`. */
  readonly name: string
  /** The number of its element on the page. What stands before or after an element, and its words, have the same. */
  readonly nth: number
  /** Where it lies while nothing on the page is turned, in px. */
  readonly box: Region
  /** The same for each part of a box that was broken by its lines or columns. */
  readonly parts: readonly Region[]
  /** What was broken into lines, for words. What the browser wrote by itself is not among them, such as the points where words are cut off. */
  readonly pieces: readonly Piece[]
  /** Whether all that lies in it is painted together: a stacking context. */
  readonly context: boolean
  /** How it is turned, moved and made larger from where it lies, with all that is in it. */
  readonly turn: Matrix | undefined
  /** Turned in space or pushed askew. No shape of a slide can be, so it was not laid flat. */
  readonly askew: boolean
  /** How much larger it is than the lengths of its style say. */
  readonly zoom: number
  readonly parent: Laid | undefined
  /** In the order that they stand in. */
  readonly inside: readonly Laid[]
  /** Words have the style of what they stand in. */
  style(property: Property): string
  attribute(name: string): string | undefined
}

/** All that lies on a page. */
export interface Tree {
  readonly root: Laid
  /** Whose ground lies behind all of the page, if there is one: that of the root, or of a body that lends it its own. */
  readonly behind: Laid | undefined
}
export interface Read extends Tree {
  /** How far a line of letters stands above its baseline, in px, by what `fontOf` calls them. */
  readonly above: ReadonlyMap<string, number>
  /** A colour of a style here, as sRGB has it. */
  readonly paintOf: (colour: string) => Paint
}

export const px = (one: Laid, property: Property): number => (Number.parseFloat(one.style(property)) || 0) * one.zoom
/** The letters of a style, in the words that a canvas knows them by. */
export const fontOf = (one: Laid): string => `${one.style('font-style')} ${one.style('font-weight')} ${px(one, 'font-size')}px ${one.style('font-family')}`

/** From where something lies flat to where it is seen: its own turn, and then those of all that it stands in. */
export function wayOf(one: Laid): Matrix {
  let way = one.turn ?? SAME
  for (let up = one.parent; up; up = up.parent) if (up.turn) way = times(way, up.turn)
  return way
}

/** `matrix` is not there for what is turned in space, pushed askew or led along a path. `around` is a point of its box. */
export interface Turned { readonly nth: number; readonly part: string; readonly matrix?: readonly number[]; readonly around: readonly number[] }

/**
 * Gives each element a number, and lays flat what is turned. A snapshot tells
 * of a turned box only how much room it takes. An attribute says which ones
 * these are, so that they can be turned back while a picture of them is taken.
 */
export function layFlat(): readonly Turned[] {
  const STILL = { transform: 'matrix(1, 0, 0, 1, 0, 0)', rotate: '0deg', scale: '1', translate: '0px' }, WAYS = Object.keys(STILL), NEAR = 1e-4, AXES: Readonly<Record<string, string>> = { x: '1,0,0', y: '0,1,0', z: '0,0,1' }
  const PARTS = ['', '::before', '::after'], REPLACED = /^(img|svg|canvas|video|iframe|object|embed|input|select|textarea|button|meter|progress)$/
  const first = document.createElement('style')
  // Of words that are as important as each other those of the first layer win: https://www.w3.org/TR/css-cascade-5/#cascade-layering.
  first.textContent = `@layer flat { *, ::before, ::after { transition: none !important } ${Object.entries(STILL).map(([way, still]) => `${PARTS.map(part => `[data-flat${part.replace('::', '-')}~="${way}"]${part}`).join()} { ${way}: ${still} !important }`).join(' ')} }`
  document.head.prepend(first)
  const all = [...document.querySelectorAll<HTMLElement | SVGElement>('*')], whole: Element[] = [], found: Turned[] = []
  for (const [nth, e] of all.entries()) e.setAttribute('data-nth', String(nth))

  /** All the ways to turn something as one matrix, in the order of https://www.w3.org/TR/css-transforms-2/#ctm. */
  const turnOf = (s: CSSStyleDeclaration) => {
    const px = (name: string) => parseFloat(s.getPropertyValue(name)) || 0, around = (...sides: string[]) => (s.boxSizing === 'border-box' ? 0 : sides.reduce((sum, side) => sum + px(`padding-${side}`) + px(`border-${side}-width`), 0))
    const size = [px('width') + around('left', 'right'), px('height') + around('top', 'bottom')], m = new DOMMatrix()
    // A length can be a share of the box, or a sum of one and px.
    const [right = 0, down = 0, near = 0] = (s.translate.match(/calc\([^)]*\)|[^ ]+/g) ?? []).map((length, axis) => [...length.matchAll(/([+-]?) ?([\d.]+(?:e[+-]?\d+)?)(px|%)/g)].reduce((sum, [, sign = '', n = '', unit]) => sum + Number(sign + n) * (unit === '%' ? (size[axis] ?? 0) / 100 : 1), 0))
    m.translateSelf(right, down, near)
    if (s.rotate !== 'none') { const axis = s.rotate.split(' '), angle = axis.pop(); m.multiplySelf(new DOMMatrix(axis.length ? `rotate3d(${AXES[axis[0] ?? ''] ?? axis.join()},${angle})` : `rotate(${angle})`)) }
    if (s.scale !== 'none') { const [x = 1, y = x, z = 1] = s.scale.split(' ').map(Number); m.scaleSelf(x, y, z) }
    return m.multiplySelf(new DOMMatrix(s.transform === 'none' ? '' : s.transform))
  }
  for (const [nth, e] of all.entries()) {
    // A drawing inside the page turns what is in it by itself, and what is askew takes along what is in it.
    if ((e instanceof SVGElement && e.ownerSVGElement) || whole.some(w => w.contains(e))) continue
    for (const part of PARTS) {
      const s = getComputedStyle(e, part || null), ways = WAYS.filter(way => s.getPropertyValue(way) !== 'none')
      if ((part && /^(none|normal)$/.test(s.content)) || (!ways.length && s.offsetPath === 'none') || /^(none|contents)$/.test(s.display) || (s.display === 'inline' && (part || !REPLACED.test(e.localName)))) continue
      // The lengths of a style are told as they are without `zoom`.
      const m = turnOf(s), around = s.transformOrigin.split(' ').map(length => parseFloat(length) * e.currentCSSZoom)
      const flat = [m.m13, m.m14, m.m23, m.m24, m.m31, m.m32, m.m34, m.m43, m.m33 - 1, m.m44 - 1].every(n => Math.abs(n) < NEAR), square = Math.abs(m.a * m.c + m.b * m.d) <= NEAR * Math.hypot(m.a, m.b) * Math.hypot(m.c, m.d)
      if (!flat || !square || s.offsetPath !== 'none') { found.push({ nth, part, around }); if (!part) { whole.push(e); break } continue }
      found.push({ nth, part, around, matrix: [m.a, m.b, m.c, m.d, m.e * e.currentCSSZoom, m.f * e.currentCSSZoom] })
      e.setAttribute(`data-flat${part.replace('::', '-')}`, ways.join(' '))
      // Those that are written on the element itself would win even so.
      if (!part) for (const way of ways) if (e.style.getPropertyPriority(way)) e.style.setProperty(way, e.style.getPropertyValue(way))
    }
  }
  return found
}

/** What a snapshot does not tell: the boxes that were broken into parts, what `zoom` enlarges, and whether the page has its ground from its body. */
export interface Beside { readonly broken: readonly (readonly [nth: number, parts: readonly Region[]])[]; readonly zoomed: readonly (readonly [nth: number, times: number])[]; readonly lent: boolean }
export function readBeside(): Beside {
  const all = [...document.querySelectorAll('[data-nth]')].filter(e => !(e instanceof SVGElement && e.ownerSVGElement)).map(e => ({ e, nth: Number(e.getAttribute('data-nth')) }))
  return {
    broken: all.flatMap(({ e, nth }) => { const rects = [...e.getClientRects()]; return rects.length > 1 ? [[nth, rects.map(r => ({ x: r.x + scrollX, y: r.y + scrollY, width: r.width, height: r.height }))] as const] : [] }),
    zoomed: all.flatMap(({ e, nth }) => (e.currentCSSZoom === 1 ? [] : [[nth, e.currentCSSZoom] as const])),
    lent: lends(),
  }
}
readBeside.uses = [lends]

/** What `DOMSnapshot.captureSnapshot` brings, as far as it is read here. Whatever is a word stands there as its place among all words. */
export interface Snapshot {
  readonly strings: readonly string[]
  readonly documents: readonly {
    readonly nodes: {
      readonly parentIndex: readonly number[]; readonly nodeName: readonly number[]; readonly nodeValue: readonly number[]; readonly attributes: readonly (readonly number[])[]
      readonly pseudoType: { readonly index: readonly number[]; readonly value: readonly number[] }
    }
    readonly layout: { readonly nodeIndex: readonly number[]; readonly styles: readonly (readonly number[])[]; readonly bounds: readonly (readonly number[])[]; readonly text: readonly number[]; readonly stackingContexts: { readonly index: readonly number[] } }
    readonly textBoxes: { readonly layoutIndex: readonly number[]; readonly bounds: readonly (readonly number[])[]; readonly start: readonly number[]; readonly length: readonly number[] }
  }[]
}

const regionOf = ([x = 0, y = 0, width = 0, height = 0]: readonly number[]): Region => ({ x, y, width, height })
/** A snapshot tells of what stands beside an element before it tells of what is in it. */
const PLACES: Readonly<Record<string, number>> = { '::marker': 0, '::first-letter': 1, '::before': 2, '::after': 4 }, IN_IT = 3
const placeOf = ({ name }: Laid) => PLACES[name] ?? IN_IT

/**
 * The words of a piece. They are told by their place in the source, and what
 * is seen can be longer or shorter than that: `ß` becomes two capitals, and a
 * first letter that has a style of its own is a run of its own.
 */
function wordsAt(shown: string, source: string | undefined, transform: string, from: number, length: number): string {
  const own = source === undefined || source.length === shown.length, words = (own ? shown : source).slice(from, from + length)
  // The end of a line in the source is a space on the page.
  return (own || transform !== 'uppercase' ? words : words.toUpperCase()).replace(/[\t\n\r\f]/g, ' ')
}

/** Everything that was laid out, as it lies in each other. */
export function treeOf({ strings, documents: [page] }: Snapshot, turned: readonly Turned[], { broken, zoomed, lent }: Beside): Tree {
  if (!page) throw new Error('the browser told nothing of the page')
  const { nodes, layout, textBoxes } = page, word = (at: number | undefined) => (at === undefined ? '' : strings[at] ?? '')
  const beside = new Map(nodes.pseudoType.index.map((node, i) => [node, `::${word(nodes.pseudoType.value[i])}`])), contexts = new Set(layout.stackingContexts.index), column = new Map(PROPERTIES.map((name, i) => [name, i]))
  const parts = new Map(broken), zooms = new Map(zoomed), turns = new Map(turned.map(one => [`${one.nth}${one.part}`, one])), pieces = Map.groupBy(textBoxes.layoutIndex.keys(), i => textBoxes.layoutIndex[i])
  const attributesOf = (node: number) => { const all = nodes.attributes[node] ?? []; return new Map(all.flatMap((name, i) => (i % 2 ? [] : [[word(name), word(all[i + 1])] as const]))) }
  const known = new Map<number, { readonly laid: Laid; readonly inside: Laid[] }>()
  for (const [at, node] of layout.nodeIndex.entries()) {
    let above = nodes.parentIndex[node] ?? -1
    while (above >= 0 && !known.has(above)) above = nodes.parentIndex[above] ?? -1
    // What a style writes beside an element is told after the box that it stands in, and as the same node. So are boxes that only the browser knows of.
    const own = known.get(node), up = own ?? known.get(above), told = word(nodes.nodeName[node]).toLowerCase(), shown = word(layout.text[at]), box = regionOf(layout.bounds[at] ?? [])
    const styles = layout.styles[at] ?? [], style = (property: Property) => word(styles[column.get(property) ?? -1])
    if (own && !shown && !/(url|image-set|gradient)\(/.test(style('content'))) continue
    const name = own ? (shown ? '#text' : '#picture') : beside.get(node) ?? told, attributes = attributesOf(node)
    const nth = Number(attributes.get('data-nth') ?? up?.laid.nth ?? -1), turn = turns.get(`${nth}${beside.get(node) ?? ''}`), isText = name === '#text' || shown !== '', inside: Laid[] = [], source = told === '#text' ? word(nodes.nodeValue[node]) : undefined
    const [x = 0, y = 0] = turn?.around ?? []
    const laid: Laid = {
      name, nth, box, inside, parent: up?.laid, context: contexts.has(at), zoom: zooms.get(nth) ?? 1, style, attribute: key => attributes.get(key),
      parts: (!isText && !beside.has(node) && parts.get(nth)) || [box],
      pieces: (pieces.get(at) ?? []).map(i => ({ words: wordsAt(shown, source, style('text-transform'), textBoxes.start[i] ?? 0, textBoxes.length[i] ?? 0), box: regionOf(textBoxes.bounds[i] ?? []) })),
      turn: isText || own || !turn?.matrix ? undefined : times(times([1, 0, 0, 1, -box.x - x, -box.y - y], matrixOf(turn.matrix)), [1, 0, 0, 1, box.x + x, box.y + y]),
      askew: !isText && !own && turn !== undefined && !turn.matrix,
    }
    up?.inside.push(laid)
    if (!own) known.set(node, { laid, inside })
  }
  const all = [...known.values()], root = all.find(({ laid }) => laid.name === 'html')?.laid, body = root?.inside.find(({ name }) => name === 'body')
  if (!root) throw new Error('the browser laid nothing out')
  for (const { inside } of all) inside.sort((a, b) => placeOf(a) - placeOf(b))
  const has = (one: Laid) => one.style('background-image') !== 'none' || one.style('background-color') !== 'rgba(0, 0, 0, 0)'
  return { root, behind: [root, ...(lent && body ? [body] : [])].find(has) }
}

/** With what the engine and the browser make of a font: https://html.spec.whatwg.org/multipage/canvas.html#dom-textmetrics-fontboundingboxascent. */
function heightsAbove(fonts: readonly string[]): readonly number[] {
  const pen = document.createElement('canvas').getContext('2d')
  return fonts.map(font => { if (!pen) return 0; pen.font = font; return pen.measureText('H').fontBoundingBoxAscent })
}

/** Red, green, blue and how much is covered, from 0 to 1. A canvas would round them, and more so what is half clear. */
function inSrgb(colours: readonly string[]): readonly (readonly number[])[] {
  const swatch = document.head.appendChild(document.createElement('i'))
  const found = colours.map(colour => { swatch.style.color = `color(from ${colour} srgb r g b / alpha)`; const [r = 0, g = 0, b = 0, a = 1] = (/\(srgb ([^)]+)/.exec(getComputedStyle(swatch).color)?.[1] ?? '').split(/[ /]+/).map(n => parseFloat(n) || 0); return [r, g, b, a] })
  swatch.remove()
  return found
}
/** Whatever sRGB has no place for is cut off, as it is on the picture of the page. */
const inDigits = ([r = 0, g = 0, b = 0, alpha = 1]: readonly number[]): Paint => ({ colour: [r, g, b].map(n => Math.round(Math.min(1, Math.max(0, n)) * 255).toString(16).padStart(2, '0')).join('').toUpperCase(), alpha: Math.min(1, Math.max(0, alpha)) })
/** Every kind of colour that a computed style is written with: https://www.w3.org/TR/css-color-4/#serializing-color-values. */
const COLOUR = /(?:rgba?|oklch|oklab|lch|lab|color)\([^()]*\)/g

const listed = (one: Laid): readonly Laid[] => { const all = [one]; for (const each of all) all.push(...each.inside); return all }

/** Reads the page as it is drawn. It lies flat after this, and its elements have their numbers. */
export async function read(sheet: Drawing): Promise<Read> {
  const turned = await sheet.run(layFlat)
  await sheet.settle()
  await sheet.call('DOMSnapshot.enable')
  const snapshot = await sheet.call('DOMSnapshot.captureSnapshot', { computedStyles: PROPERTIES }) as unknown as Snapshot, tree = treeOf(snapshot, turned, await sheet.run(readBeside)), all = listed(tree.root)
  const fonts = [...new Set(all.filter(one => one.pieces.length).map(fontOf))], colours = [...new Set(all.flatMap(one => PROPERTIES.flatMap(property => one.style(property).match(COLOUR) ?? [])))]
  const heights = await sheet.run(heightsAbove, fonts), paints = await sheet.run(inSrgb, colours)
  const known = new Map(colours.map((colour, i) => [colour, inDigits(paints[i] ?? [])]))
  return {
    ...tree, above: new Map(fonts.map((font, i) => [font, heights[i] ?? 0])),
    paintOf(colour) { const found = known.get(colour); if (!found) throw new Error(`nobody has said what the colour ${colour} looks like`); return found },
  }
}
