// A drawing in words, for a reader who sees no picture or need not look at one:
// what stands where, how large, in which of the foundation's names, and what it
// says. One line an element, inside the element that holds it.
import { fromHex, type Hex, toHex } from './colour.ts'
import { quoted } from './difference/say.ts'
import type { Seen } from './eyes/look.ts'
import type { Placed } from './eyes/nodes.ts'
import type { Span } from './expression.ts'
import { families } from './faces.ts'
import { weightIn } from './fonts.ts'
import { lengthOf, screenIn } from './frames.ts'
import { once } from './parts/sheet.ts'
import { type Named, type Nearest, nearestColour, partOf } from './stray.ts'
import { type Place, usesIn } from './uses.ts'
import { screenOf, type Values } from './values.ts'

/** What a fluid value comes to at one width. */
export function at({ narrow, wide }: Span, screen: Span, width: number): number {
  const along = Math.min(1, Math.max(0, (width - screen.narrow) / (screen.wide - screen.narrow)))
  return narrow + (wide - narrow) * along
}

/** Several names can have one value. */
interface Names { size(px: number): readonly string[]; readonly colours: readonly Named[]; face(family: string): readonly string[] }

/** The names of the foundation, by the values they have in this frame. */
function namesAt(values: Values, width: number, dark: boolean): Names {
  const screen = screenOf(values)
  const sizes: [string, number][] = [], colours: Named[] = [], faces: [string, string][] = []
  for (const [name, settled] of values) {
    const value = (dark ? settled.dark : undefined) ?? settled.light
    // A space can be as wide as letters are high, and is no name for them.
    if (value.kind === 'number' && value.unit === 'px' && settled.facet === 'scale') sizes.push([name, at(value, screen, width)])
    // A screen rounds them, which is much for one that is nearly black.
    else if (value.kind === 'colour') colours.push({ name, colour: fromHex(toHex(value.colour))! })
    else if (value.kind === 'face') faces.push([name, value.families[0]!.toLowerCase()])
  }
  const HALF_A_PIXEL = 0.5
  return {
    size: px => {
      const near = sizes.filter(([, v]) => Math.abs(v - px) < HALF_A_PIXEL).sort((a, b) => Math.abs(a[1] - px) - Math.abs(b[1] - px))
      return near.filter(([, v]) => v === near[0]![1]).map(([name]) => name)
    },
    colours,
    face: family => faces.filter(([, v]) => v === family.toLowerCase()).map(([name]) => name),
  }
}

const nothing: Names = { size: () => [], colours: [], face: () => [] }

const SAME = 0.01   // In OKLab.
const MOST_NAMES = 3
/** `ink`, or `ink/soot` where nothing tells which of the two is meant. */
const either = (names: readonly string[]) => [...names.slice(0, MOST_NAMES), ...(names.length > MOST_NAMES ? ['…'] : [])].join('/')

const MOST_SAID = 40, SAID_IN_A_RUN = 16

/** What of a drawing its outline is made of. */
export interface Told extends Pick<Seen, 'frame' | 'nodes' | 'worn'> {
  readonly facts: Pick<Seen['facts'], 'page' | 'behind' | 'height'>
  /** The families that the page has the fonts of, in lower case. */
  readonly carried: readonly string[]
}

/** The two elements that everything stands in. A page has the ground of the first one, or else that of the second. */
const PAGE: readonly string[] = ['html', 'body']
/** Goes from an element, by its mark, through all that hold it, whether they have a box or not. */
type Upwards = (mark: string) => Generator<string>
function upwardsIn({ nodes, worn: { looks } }: Told): Upwards {
  const placed = new Map(nodes.map(n => [n.mark, n]))
  return function* (mark) {
    // A part can show an element in two places, and in one of them a browser can turn it around with what holds it.
    const met = new Set<string>()
    for (let at: string | undefined = mark; at !== undefined && !met.has(at); at = (placed.get(at) ?? looks[at]?.bare)?.within) { met.add(at); yield at }
    yield* PAGE.toReversed()
  }
}

interface Branch { readonly node: Placed; readonly inside: Branch[] }

/** What stands in something without a box of its own, as with `display: contents`, lies in what is around that. */
function grown(nodes: readonly Placed[], upwards: Upwards): Branch[] {
  const all = new Map(nodes.map(node => [node.mark, { node, inside: [] as Branch[] }])), roots: Branch[] = []
  for (const branch of all.values()) {
    const around = upwards(branch.node.mark).drop(1).find(mark => all.has(mark))
    ;(around === undefined ? roots : all.get(around)!.inside).push(branch)
  }
  return roots
}

/** How the things inside lie: side by side, or in rows and columns. */
function arranged(inside: readonly Branch[]): string | undefined {
  const boxes = inside.map(b => b.node).filter(n => n.w > 0 && n.h > 0)
  if (boxes.length < 2) return undefined
  interface Row { readonly boxes: Placed[]; end: number }
  const rows: Row[] = []
  let open: Row[] = []
  for (const n of boxes.toSorted((a, b) => a.y - b.y || a.x - b.x)) {
    // They come from top to bottom, so one that ends above this box takes no more.
    open = open.filter(({ end }) => end > n.y)
    let row = open.find(r => r.boxes.some(o => Math.min(o.y + o.h, n.y + n.h) - Math.max(o.y, n.y) > Math.min(o.h, n.h) / 2 && (o.x + o.w <= n.x + 1 || n.x + n.w <= o.x + 1)))
    if (!row) { row = { boxes: [], end: -Infinity }; rows.push(row); open.push(row) }
    row.boxes.push(n)
    row.end = Math.max(row.end, n.y + n.h)
  }
  const most = rows.reduce((n, { boxes }) => Math.max(n, boxes.length), 0)
  if (most < 2) return undefined
  return rows.length === 1 ? `${most} side by side` : rows.slice(0, -1).every(r => r.boxes.length === most) ? `${most} columns` : undefined
}

/** Two elements that differ in nothing but their words and their place. */
const shapeOf = ({ node, inside }: Branch): string => [node.tag, node.size, node.weight, node.ink, node.outlined, node.fill, node.behind, Math.round(node.w / 4), ...inside.map(shapeOf)].join('|')

export function outline(told: Told, values?: Values): string {
  const seen = { ...told, nodes: once(told.nodes) }, { width, fixed } = seen.frame, names = values ? namesAt(values, screenIn(seen.frame), seen.frame.dark) : nothing
  // What most words have in common is told once, at the top.
  const most = (of: (n: Placed) => string) => {
    const counted = Map.groupBy(seen.nodes.filter(n => n.words), of)
    return [...counted].map(([key, all]) => [key, all.reduce((sum, n) => sum + n.words.length, 0)] as const).sort((a, b) => b[1] - a[1])[0]?.[0]
  }
  // What the styles of an element do not say of its letters, those of what holds it do.
  const upwards = upwardsIn(seen), uses = usesIn(seen.worn), naming = (all: readonly string[], place: Place, marks: Iterable<string>) => either(uses(all, place, marks))
  // Few colours are told of many elements.
  const known = new Map<Hex, Nearest | undefined>()
  /** A colour by its name, or as it is: `ink`, `12% of ink`, `#ffffff`, `50% of #000000`. */
  const named = (hex: Hex, place: Place, marks: Iterable<string>): string => {
    const colour = fromHex(hex)!, nearest = known.has(hex) ? known.get(hex) : nearestColour(colour, names.colours, SAME)
    known.set(hex, nearest)
    return nearest?.same ? partOf(naming(nearest.names, place, marks), nearest.share) : partOf(hex.slice(0, '#rrggbb'.length), colour.a < 1 ? colour.a : undefined)
  }
  const ink = ({ mark, ink: fill, outlined }: Placed) => [
    ...(fill === undefined ? [] : [fill === 'gradient' || fill === 'picture' ? `filled with a ${fill}` : named(fill, 'letters', upwards(mark))]),
    ...(outlined === undefined ? [] : [`outlined in ${named(outlined, 'edge', upwards(mark))}`]),
  ].join(' ') || 'transparent'
  const size = (n: Placed) => naming(names.size(n.size), 'size', upwards(n.mark)) || `${n.size}px`, face = (n: Placed) => naming(names.face(n.family), 'face', upwards(n.mark)) || n.family
  /** A family has some weights only, and a browser takes the nearest. */
  const weight = ({ family, words, weight: asked }: Placed) => {
    const name = family.toLowerCase(), font = seen.carried.includes(name) ? families.get(name) : undefined, drawn = (font && weightIn(font, words, asked)) ?? asked
    return drawn === asked ? String(asked) : `${asked} (drawn as ${drawn})`
  }
  const lettered = [size, face, weight, ink], usual = lettered.map(most)
  const ground = (fill: Hex | undefined, behind: Placed['behind'], marks: Iterable<string>) => `on ${[...(behind ? [`a ${behind}`] : []), ...(fill ? [named(fill, 'ground', marks)] : [])].join(' over ')}`
  const share = (px: number) => Math.round((px / width) * 100)
  /** Where it lies from left to right. A poster has one width, and a hundredth of that would hide what stands a few px askew. */
  const across = ({ x, w }: Placed) => (fixed ? `x${Math.round(x)}-${Math.round(x + w)}` : `x${share(x)}-${share(x + w)}%`)
  const lines: string[] = []
  /** `around` is the colour that it lies on, where that is one colour. */
  const tell = ({ node: n, inside }: Branch, depth: number, around: Hex | undefined) => {
    const look = n.words ? lettered.map(of => of(n)).filter((is, i) => is !== usual[i]) : [], under = n.behind || (n.fill && fromHex(n.fill)!.a < 1) ? undefined : n.fill ?? around
    // A fill in the colour that is around it cannot be seen.
    if ((n.fill || n.behind) && (!under || under !== around)) look.push(ground(n.fill, n.behind, [n.mark]))
    const how = arranged(inside)
    lines.push([
      `${'  '.repeat(depth)}${n.mark} ${n.tag}`,
      `${across(n)} y${Math.round(n.y)}-${Math.round(n.y + n.h)}`,
      ...(look.length ? [look.join(' ')] : []),
      ...(n.reads ? [`${quoted(n.reads, MOST_SAID)}${n.rows > 1 ? ` in ${n.rows} lines` : ''}`] : []),
      ...(n.shows ? [`labelled ${quoted(n.shows, MOST_SAID)}`] : []),
      ...(how ? [how] : []),
    ].join('  '))
    // Of a run of things that look alike, the first tells how the others are.
    for (let i = 0; i < inside.length;) {
      const first = inside[i]!, shape = shapeOf(first)
      let end = i + 1
      while (end < inside.length && shapeOf(inside[end]!) === shape) end++
      tell(first, depth + 1, under)
      const alike = inside.slice(i + 1, end), FEW = 1
      if (alike.length > FEW) lines.push(`${'  '.repeat(depth + 1)}and ${alike.length} alike: ${called(alike)}`)
      else for (const b of alike) tell(b, depth + 1, under)
      i = end
    }
  }
  const { page, behind, height } = seen.facts
  for (const branch of grown(seen.nodes, upwards)) tell(branch, 0, behind ? undefined : page)
  return [
    `${width}px wide, ${lengthOf(seen.frame, height)}px high; ${fixed ? 'x and y in px' : 'x in % of the width, y in px'}`,
    `${ground(page, behind, PAGE)}; words are ${usual.filter(Boolean).join(' ')} unless told`,
    ...lines,
  ].join('\n')
}

// A dozen are told one by one. The first of more than that show how the marks go on, and what they say is in the page.
const DOZEN = 12, FIRST = 3
function called(alike: readonly Branch[]): string {
  const one = (b: Branch) => { const words = firstWords(b); return `${b.node.mark}${words ? ` ${quoted(words, SAID_IN_A_RUN)}` : ''}` }
  return alike.length > DOZEN ? `${alike.slice(0, FIRST).map(one).join(', ')} … ${one(alike.at(-1)!)}` : alike.map(one).join(', ')
}

function firstWords({ node, inside }: Branch): string {
  if (node.reads) return node.reads
  for (const b of inside) { const w = firstWords(b); if (w) return w }
  return ''
}
