// A drawing in words, for a reader who sees no picture or need not look at one:
// what stands where, how large, in which of the foundation's names, and what it
// says. One line an element, inside the element that holds it.
import { fromHex, type Hex, toHex } from './colour.ts'
import { quoted } from './difference/say.ts'
import type { Seen } from './eyes/look.ts'
import type { Placed } from './eyes/nodes.ts'
import type { Span } from './expression.ts'
import { type Named, nearestColour, partOf } from './stray.ts'
import { screenOf, type Values } from './values.ts'

/** What a fluid value comes to at one width. */
export function at({ narrow, wide }: Span, screen: Span, width: number): number {
  const along = Math.min(1, Math.max(0, (width - screen.narrow) / (screen.wide - screen.narrow)))
  return narrow + (wide - narrow) * along
}

interface Names { size(px: number): string | undefined; readonly colours: readonly Named[]; face(family: string): string | undefined }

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
    size: px => sizes.filter(([, v]) => Math.abs(v - px) < HALF_A_PIXEL).sort((a, b) => Math.abs(a[1] - px) - Math.abs(b[1] - px))[0]?.[0],
    colours,
    face: family => faces.find(([, v]) => v === family.toLowerCase())?.[0],
  }
}

const nothing: Names = { size: () => undefined, colours: [], face: () => undefined }

const SAME = 0.01   // In OKLab.
/** A colour by its name, or as it is: `ink`, `12% of ink`, `#ffffff`, `50% of #000000`. */
function colourIn(colours: readonly Named[], hex: Hex): string {
  const colour = fromHex(hex)!, nearest = nearestColour(colour, colours, SAME)
  return nearest?.same ? partOf(nearest.names[0], nearest.share) : partOf(hex.slice(0, '#rrggbb'.length), colour.a < 1 ? colour.a : undefined)
}

const MOST_SAID = 40, SAID_IN_A_RUN = 16

interface Branch { readonly node: Placed; readonly inside: Branch[] }

function grown(nodes: readonly Placed[]): Branch[] {
  const all = new Map(nodes.map(node => [node.mark, { node, inside: [] as Branch[] }])), roots: Branch[] = []
  for (const branch of all.values()) {
    const above = branch.node.within === undefined ? undefined : all.get(branch.node.within)
    ;(above ? above.inside : roots).push(branch)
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

/** What of a drawing its outline is made of. */
export interface Told extends Pick<Seen, 'frame' | 'nodes'> { readonly whole: Pick<Seen['whole'], 'height'>; readonly facts: Pick<Seen['facts'], 'page' | 'behind'> }

export function outline(seen: Told, values?: Values): string {
  const { width } = seen.frame, names = values ? namesAt(values, width, seen.frame.dark) : nothing
  // What most words have in common is told once, at the top.
  const most = (of: (n: Placed) => string) => {
    const counted = Map.groupBy(seen.nodes.filter(n => n.words), of)
    return [...counted].map(([key, all]) => [key, all.reduce((sum, n) => sum + n.words.length, 0)] as const).sort((a, b) => b[1] - a[1])[0]?.[0]
  }
  // Few colours are told of many elements.
  const known = new Map<Hex, string>()
  const named = (hex: Hex): string => { const told = known.get(hex) ?? colourIn(names.colours, hex); known.set(hex, told); return told }
  const ink = ({ ink: fill, outlined }: Placed) => [
    ...(fill === undefined ? [] : [fill === 'gradient' || fill === 'picture' ? `filled with a ${fill}` : named(fill)]),
    ...(outlined === undefined ? [] : [`outlined in ${named(outlined)}`]),
  ].join(' ') || 'transparent'
  const size = (n: Placed) => names.size(n.size) ?? `${n.size}px`, face = (n: Placed) => names.face(n.family) ?? n.family
  const usual = { size: most(size), ink: most(ink), face: most(face) }
  const ground = (fill: Hex | undefined, behind: Placed['behind']) => `on ${[...(behind ? [`a ${behind}`] : []), ...(fill ? [named(fill)] : [])].join(' over ')}`
  const share = (px: number) => Math.round((px / width) * 100)
  const lines: string[] = []
  /** `around` is the colour that it lies on, where that is one colour. */
  const tell = ({ node: n, inside }: Branch, depth: number, around: Hex | undefined) => {
    const look: string[] = [], under = n.behind || (n.fill && fromHex(n.fill)!.a < 1) ? undefined : n.fill ?? around
    if (n.words) {
      if (size(n) !== usual.size) look.push(size(n))
      if (face(n) !== usual.face) look.push(face(n))
      if (n.weight !== 400) look.push(String(n.weight))
      if (ink(n) !== usual.ink) look.push(ink(n))
    }
    // A fill in the colour that is around it cannot be seen.
    if ((n.fill || n.behind) && (!under || under !== around)) look.push(ground(n.fill, n.behind))
    const how = arranged(inside)
    lines.push([
      `${'  '.repeat(depth)}${n.mark} ${n.tag}`,
      `x${share(n.x)}-${share(n.x + n.w)} y${Math.round(n.y)}-${Math.round(n.y + n.h)}`,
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
  const { page, behind } = seen.facts
  for (const branch of grown(seen.nodes)) tell(branch, 0, behind ? undefined : page)
  return [
    `${width}px wide, ${seen.whole.height}px high; x in % of the width, y in px`,
    `${ground(page, behind)}; words are ${[usual.size, usual.face, usual.ink].filter(Boolean).join(' ')} unless told`,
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
