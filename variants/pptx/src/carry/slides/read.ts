// A page as the browser laid it out, in numbers: every box, every line of words
// as it broke, and what each of them looks like. One snapshot of the browser
// tells nearly all of it, so a slide is written without asking again.
import type { Drawing, Region } from '../../eyes/look.ts'
import { families } from '../../faces.ts'
import { type Beside, heightsAbove, inSrgb, layFlat, lettersIn, readBeside, type Turned } from './beside.ts'
import { coloursIn } from './gradients.ts'
import { type Matrix, SAME, times } from './place.ts'
import type { Paint } from './theme.ts'
import { stackOf } from './typefaces.ts'
import { listed } from './values.ts'

/** What is asked of every box. A name that the browser does not know would refuse the whole question. */
export const PROPERTIES = [
  'display', 'position', 'float', 'order', 'z-index', 'visibility', 'opacity', 'content', 'overflow-x', 'overflow-y', 'contain', 'will-change', 'filter', 'backdrop-filter',
  'background-color', 'background-image', 'background-size', 'background-position-x', 'background-position-y', 'background-repeat', 'background-origin', 'background-clip', 'background-attachment', 'background-blend-mode',
  'padding-top', 'padding-right', 'padding-bottom', 'padding-left', 'border-top-width', 'border-right-width', 'border-bottom-width', 'border-left-width', 'border-top-style', 'border-right-style', 'border-bottom-style', 'border-left-style',
  'border-top-color', 'border-right-color', 'border-bottom-color', 'border-left-color', 'border-top-left-radius', 'border-top-right-radius', 'border-bottom-right-radius', 'border-bottom-left-radius',
  'border-image-source', 'border-collapse', 'box-decoration-break', 'box-shadow', 'outline-style', 'outline-width', 'outline-color', 'outline-offset',
  'color', 'font-family', 'font-size', 'font-weight', 'font-style', 'font-stretch', 'font-variant-caps', 'font-variant-numeric', 'font-feature-settings', 'font-variation-settings',
  'letter-spacing', 'word-spacing', 'text-transform', 'text-align', 'direction', 'writing-mode', 'text-overflow', '-webkit-line-clamp', '-webkit-text-fill-color', 'text-emphasis-style',
  '-webkit-text-stroke-width', '-webkit-text-stroke-color', 'text-shadow', 'text-decoration-line', 'text-decoration-style', 'text-decoration-color', 'text-decoration-thickness', 'text-underline-offset',
  'text-anchor', 'fill', 'fill-opacity', 'stroke', 'stroke-width', 'stroke-opacity',
] as const
export type Property = (typeof PROPERTIES)[number]

/** Words that stand beside each other in one line, as they are seen. Those of a drawing have their baseline from the browser, and that of others follows from their font. */
export interface Piece { readonly words: string; readonly box: Region; readonly base: number | undefined }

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
  /** Turned in space or pushed askew, or words of a drawing whose letters are. No shape of a slide can be, so it was not laid flat. */
  readonly askew: boolean
  /** Whether a style gives its corners, or all of its outline, another form than a round one. */
  readonly carved: boolean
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
/** How much of something is not clear, with all that it stands in, from 0 to 1. Words have the style of what they stand in. */
export function clearOf(one: Laid): number { let clear = 1; for (let up: Laid | undefined = one; up; up = up.parent) if (!up.name.startsWith('#')) clear *= Number(up.style('opacity') || 1); return clear }

export interface Read extends Tree {
  /** How far a line of letters stands above its baseline, in px, by what `fontOf` calls them. */
  readonly above: ReadonlyMap<string, number>
  /** What a page without a ground stands on. */
  readonly canvas: Paint
  /** A colour of a style here, as sRGB has it. */
  readonly paintOf: (colour: string) => Paint
  /** Whether a family has this letter here. Only the browser knows that of a font that came with the draft, or that the machine has. */
  readonly draws: (family: string, letter: string) => boolean
}

const segmenter = new Intl.Segmenter('ko', { granularity: 'grapheme' })
/** What a reader takes for one letter each, such as an emoji of several signs. */
export const lettersOf = (words: string): readonly string[] => [...segmenter.segment(words)].map(({ segment }) => segment)

export const px = (one: Laid, property: Property): number => (Number.parseFloat(one.style(property)) || 0) * one.zoom
/** The letters of a style, in the words that a canvas knows them by. */
export const fontOf = (one: Laid): string => `${one.style('font-style')} ${one.style('font-weight')} ${px(one, 'font-size')}px ${one.style('font-family')}`

/** From where something lies flat to where it is seen: its own turn, and then those of all that it stands in. */
export function wayOf(one: Laid): Matrix {
  let way = one.turn ?? SAME
  for (let up = one.parent; up; up = up.parent) if (up.turn) way = times(way, up.turn)
  return way
}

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
 * The words of a piece. A snapshot says at which letter of the source it begins,
 * or of what a first letter with a style of its own left of that, and how many
 * letters of the page it has. An `ß` is two of these where it is a capital.
 */
function wordsAt(shown: string, source: string, transform: string, from: number, length: number): string {
  const at = transform.includes('uppercase') ? source.slice(0, from).toUpperCase().length : from
  // The end of a line in the source is a space on the page.
  return shown.slice(at, at + length).replace(/[\n\r\f]/g, ' ')
}

/** Everything that was laid out, as it lies in each other. */
export function treeOf({ strings, documents: [page] }: Snapshot, turned: readonly Turned[], { broken, zoomed, carved, drawn, lent }: Beside): Tree {
  if (!page) throw new Error('the browser told nothing of the page')
  const { nodes, layout, textBoxes } = page, word = (at: number | undefined) => (at === undefined ? '' : strings[at] ?? '')
  const beside = new Map(nodes.pseudoType.index.map((node, i) => [node, `::${word(nodes.pseudoType.value[i])}`])), contexts = new Set(layout.stackingContexts.index), column = new Map(PROPERTIES.map((name, i) => [name, i]))
  const parts = new Map(broken), zooms = new Map(zoomed), forms = new Set(carved), turns = new Map(turned.map(one => [`${one.nth}${one.part}`, one])), pieces = Map.groupBy(textBoxes.layoutIndex.keys(), i => textBoxes.layoutIndex[i])
  const attributesOf = (node: number) => { const all = nodes.attributes[node] ?? []; return new Map(all.flatMap((name, i) => (i % 2 ? [] : [[word(name), word(all[i + 1])] as const]))) }
  // Each piece of a drawing takes the next of its letters.
  const drawings = new Map(drawn.map(one => [one.nth, { ...one, rest: one.letters.values() }] as const)), known = new Map<number, { readonly laid: Laid; readonly inside: Laid[]; readonly drawing: ReturnType<typeof drawings.get> }>()
  for (const [at, node] of layout.nodeIndex.entries()) {
    let above = nodes.parentIndex[node] ?? -1
    while (above >= 0 && !known.has(above)) above = nodes.parentIndex[above] ?? -1
    // What a style writes beside an element is told after the box that it stands in, and as the same node. So are boxes that only the browser knows of.
    const own = known.get(node), up = own ?? known.get(above), told = word(nodes.nodeName[node]).toLowerCase(), shown = word(layout.text[at]), box = regionOf(layout.bounds[at] ?? [])
    const styles = layout.styles[at] ?? [], style = (property: Property) => word(styles[column.get(property) ?? -1])
    // A copy that a drawing has of one of its parts goes with its picture.
    if (up?.laid.name === 'use' || (own && !shown && !/(url|image-set|gradient)\(/.test(style('content')))) continue
    const name = own ? (shown ? '#text' : '#picture') : beside.get(node) ?? told, attributes = attributesOf(node)
    const nth = Number(attributes.get('data-nth') ?? up?.laid.nth ?? -1), turn = turns.get(`${nth}${beside.get(node) ?? ''}`), isText = name === '#text' || shown !== '', inside: Laid[] = [], source = told === '#text' ? word(nodes.nodeValue[node]) : shown
    const [x = 0, y = 0] = turn?.around ?? [], drawing = up?.drawing ?? drawings.get(nth), isDrawing = drawing !== undefined && !up?.drawing, zoom = drawing?.zoom ?? zooms.get(nth) ?? 1
    const pieceOf = (i: number): Piece => {
      const from = textBoxes.start[i] ?? 0, length = textBoxes.length[i] ?? 0, words = wordsAt(shown, source, style('text-transform'), from, length), letters = Array.from({ length }, () => drawing?.rest.next().value), [first] = letters, last = letters.at(-1)
      if (!first || !last) return { words, box: regionOf(textBoxes.bounds[i] ?? []), base: undefined }
      const [begin, base] = first, [, , end] = last, height = Number.parseFloat(style('font-size')) * zoom
      return { words, box: { x: Math.min(begin, end), y: base - height, width: Math.abs(end - begin), height }, base }
    }
    const laid: Laid = {
      name, nth, box, inside, parent: up?.laid, context: contexts.has(at), zoom, style, attribute: key => attributes.get(key),
      parts: (!isText && !beside.has(node) && parts.get(nth)) || [box],
      // They are told from left to right, also where they are read the other way.
      pieces: (pieces.get(at) ?? []).sort((a, b) => (textBoxes.start[a] ?? 0) - (textBoxes.start[b] ?? 0)).map(pieceOf),
      turn: isDrawing ? drawing.way : isText || own || !turn?.matrix ? undefined : times(times([1, 0, 0, 1, -box.x - x, -box.y - y], turn.matrix), [1, 0, 0, 1, box.x + x, box.y + y]),
      askew: isDrawing ? drawing.askew : !isText && !own && turn !== undefined && !turn.matrix, carved: !isText && !own && forms.has(`${nth}${beside.get(node) ?? ''}`),
    }
    up?.inside.push(laid)
    if (!own) known.set(node, { laid, inside, drawing })
  }
  const all = [...known.values()], root = all.find(({ laid }) => laid.name === 'html')?.laid, body = root?.inside.find(({ name }) => name === 'body')
  if (!root) throw new Error('the browser laid nothing out')
  for (const { inside } of all) inside.sort((a, b) => placeOf(a) - placeOf(b))
  const has = (one: Laid) => one.style('background-image') !== 'none' || one.style('background-color') !== 'rgba(0, 0, 0, 0)'
  return { root, behind: [root, ...(lent && body ? [body] : [])].find(has) }
}

/** Whatever sRGB has no place for is cut off, as it is on the picture of the page. */
const inDigits = ([r = 0, g = 0, b = 0, alpha = 1]: readonly number[]): Paint => ({ colour: [r, g, b].map(n => Math.round(Math.min(1, Math.max(0, n)) * 255).toString(16).padStart(2, '0')).join('').toUpperCase(), alpha: Math.min(1, Math.max(0, alpha)) })
/** Every kind of colour that a computed style is written with: https://www.w3.org/TR/css-color-4/#serializing-color-values. */
const COLOUR = /(?:rgba?|oklch|oklab|lch|lab|color)\([^()]*\)/g

const allIn = (one: Laid): readonly Laid[] => { const all = [one]; for (const each of all) all.push(...each.inside); return all }

/** Reads the page as it is drawn. It lies flat after this, and its elements have their numbers. */
export async function read(sheet: Drawing): Promise<Read> {
  const turned = await sheet.run(layFlat)
  await sheet.settle()
  await sheet.call('DOMSnapshot.enable')
  const snapshot = await sheet.call('DOMSnapshot.captureSnapshot', { computedStyles: PROPERTIES }) as unknown as Snapshot, beside = await sheet.run(readBeside), tree = treeOf(snapshot, turned, beside), all = allIn(tree.root), written = all.filter(one => one.pieces.length)
  // A style can have a whole photograph in it, so each is looked through once.
  const said = new Set(all.flatMap(one => PROPERTIES.map(property => one.style(property)))), fonts = [...new Set(written.map(fontOf))]
  const onTheWay = all.filter(one => !one.name.startsWith('#')).flatMap(one => listed(one.style('background-image')).flatMap(image => coloursIn(image, one.style('color')))), colours = [...new Set([beside.canvas, ...[...said].flatMap(words => words.match(COLOUR) ?? []), ...onTheWay])]
  const asked = new Map<string, Set<string>>()
  for (const one of written) for (const family of stackOf(one.style('font-family')).filter(name => !families.has(name.toLowerCase()))) { const letters = asked.get(family) ?? new Set<string>(); asked.set(family, letters); for (const { words } of one.pieces) for (const letter of lettersOf(words)) letters.add(letter) }
  const heights = await sheet.run(heightsAbove, fonts), paints = await sheet.run(inSrgb, colours), here = new Map((await sheet.run(lettersIn, [...asked].map(([family, letters]) => [family, [...letters]] as const))).map(([family, letters]) => [family, new Set(letters)]))
  const known = new Map(colours.map((colour, i) => [colour, inDigits(paints[i] ?? [])]))
  const paintOf = (colour: string): Paint => { const found = known.get(colour); if (!found) throw new Error(`nobody has said what the colour ${colour} looks like`); return found }
  return {
    ...tree, paintOf, canvas: paintOf(beside.canvas), above: new Map(fonts.map((font, i) => [font, heights[i] ?? 0])),
    draws: (family, letter) => here.get(family)?.has(letter) ?? false,
  }
}
