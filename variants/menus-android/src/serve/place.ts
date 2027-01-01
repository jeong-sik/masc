// What lies at a place of a drawing: the smallest thing there that somebody wrote, or another one that they picked.
import { alignsBy, setsApart, type Stands, standsOf, takenOf } from '../by-hand/stands.ts'
import { fromHex } from '../colour.ts'
import type { Placed } from '../eyes/nodes.ts'
import type { Answers, MeasuredElement, Measurements } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { nearestColour } from '../stray.ts'
import { type Place, usesIn } from '../uses.ts'
import { refuse } from './refused.ts'

const MOST_SAID = 40
/** Its words up to a whole letter. An emoji takes two places of a text, and half of one is nothing. */
const label = ({ reads, shows }: Placed) => {
  const letters = [...(reads || shows || '')]
  return letters.slice(0, MOST_SAID).join('') + (letters.length > MOST_SAID ? '…' : '')
}

function smallest({ nodes }: Remembered, x: number, y: number) {
  const there = nodes.filter(n => x >= n.x && x <= n.x + n.w && y >= n.y && y <= n.y + n.h)
  // Of two that are as large as each other, the inner one comes later.
  return there.reduce<Placed | undefined>((least, n) => (least && least.w * least.h < n.w * n.h ? least : n), undefined)
}

const said = (node: Placed) => {
  const words = label(node)
  return words ? `${node.tag} "${words}"` : node.tag
}

export function placeAt(facts: Remembered, x: number, y: number): Answers['place'] {
  const on = smallest(facts, x, y)
  return on ? { mark: on.mark, say: said(on) } : { say: 'the empty ground' }
}

export function named({ frame, nodes }: Remembered, mark: string): Answers['named'] {
  const node = nodes.find(one => one.mark === mark)
  return node ? { say: said(node), x: node.x, y: node.y, width: node.w, height: node.h }
    : refuse('no_place', `there is no ${mark} in the drawing at ${frame}`)
}

/** What a drawing tells of its elements, without what came of its pixels. */
export type Told = Pick<Remembered, 'nodes' | 'worn' | 'built' | 'names'>

const inPx = (value: string | undefined): number | undefined => (/^-?[\d.]+px$/.test(value ?? '') ? parseFloat(value!) : undefined)
/** Letters and lines are spaced by the size of the letters. */
const inEm = (value: string | undefined): number | undefined => (/^-?[\d.]+em$/.test(value ?? '') ? parseFloat(value!) : undefined)

/** The names of the foundation for what an element shows. None where several have the same value and its styles use none of them. */
interface Naming { readonly colour: (hex: string | undefined, place: Place, node: Placed) => string | undefined; readonly size: (node: Placed) => string | undefined }

/** Two colours that nobody can tell apart, in OKLab. A screen rounds what a foundation says. */
const SAME = 0.01, HALF_A_PIXEL = 0.5
function namingOf({ worn }: Told, { colours, sizes }: Omit<Measurements, 'elements'>, above: (node: Placed) => Iterable<string>): Naming {
  const uses = usesIn(worn), named = colours.map(({ name, is }) => ({ name, colour: fromHex(is)! })), known = new Map<string, readonly string[]>()
  const only = (names: readonly string[], place: Place, node: Placed) => { const [one, ...others] = uses(names, place, place === 'ground' ? [node.mark] : above(node)); return others.length ? undefined : one }
  const near = (hex: string): readonly string[] => {
    const colour = fromHex(hex), nearest = colour && nearestColour(colour, named, SAME), names = nearest?.same && nearest.share === undefined ? nearest.names : []
    known.set(hex, names)
    return names
  }
  return {
    colour: (hex, place, node) => (hex?.startsWith('#') ? only(known.get(hex) ?? near(hex), place, node) : undefined),
    size: node => only(sizes.filter(({ px }) => Math.abs(px - node.size) < HALF_A_PIXEL).map(({ name }) => name), 'size', node),
  }
}

const ALIGNED: Readonly<Record<string, NonNullable<NonNullable<MeasuredElement['font']>['align']>>> = {
  start: 'start', left: 'start', center: 'center', right: 'end', end: 'end', justify: 'justify', 'flex-start': 'start', 'flex-end': 'end',
}
/** To which side its words go. None where that is neither of these. */
const alignOf = (at: Stands) => { const by = alignsBy(at); return ALIGNED[(by ? at.takes[by] : at.style['text-align']) ?? 'start'] }

function roomOf(at: Stands): NonNullable<MeasuredElement['room']> {
  const { style, takes, free, among, sets } = at, width = takenOf(at, 'width'), height = takenOf(at, 'height'), radius = inPx(style['radius']), opacity = style['opacity']
  const pad = (side: string) => inPx(takes[`padding-${side}`]) ?? 0, pads = [pad('top'), pad('right'), pad('bottom'), pad('left')] as const
  return {
    ...(width && { width }), ...(height && { height }), ...(free && { free }), ...(among && { among }), ...(pads.some(Boolean) && { pads }),
    ...(radius !== undefined && { radius }), ...(opacity !== undefined && { opacity: Number(opacity) }), ...(sets && { sets: { as: sets, gap: setsApart(at) } }),
  }
}

function measured(facts: Told, node: Placed, around: number | undefined, naming: Naming): MeasuredElement {
  const { worn, built } = facts, { mark, tag, x, y, w, h, family, size, weight, ink } = node
  const part = built.places[mark]?.part, look = worn.looks[mark], style = look && worn.dresses[look.dress]?.style, slant = style?.['font-style']
  const fill = node.behind ?? node.fill, ground = node.behind ? undefined : naming.colour(node.fill, 'ground', node), at = standsOf(worn, node)
  const named = { size: naming.size(node), ink: naming.colour(ink, 'letters', node) }, lead = inEm(style?.['line-height']), tracking = inEm(style?.['letter-spacing']), align = at && alignOf(at)
  return {
    mark, tag, label: label(node), x, y, width: w, height: h,
    ...(part && { part }), ...(around !== undefined && { around }), ...(fill && { fill }), ...(ground && { ground }),
    ...(node.words && { font: {
      family, size, weight, ...(slant && { style: slant }), ...(ink && { ink }),
      ...((named.size || named.ink) && { named: { ...(named.size && { size: named.size }), ...(named.ink && { ink: named.ink }) } }),
      ...(lead !== undefined && { lead }), ...(tracking !== undefined && { tracking }), ...(align && align !== 'start' && { align }),
    } }),
    ...(at && { room: roomOf(at) }),
  }
}

/** The colours, and the sizes that letters have. A space can be as wide as letters are high, and is no size for them. */
const namesOf = ({ names }: Told): Omit<Measurements, 'elements'> => ({
  colours: Object.entries(names).flatMap(([name, { kind, is }]) => (kind === 'colour' ? [{ name, is }] : [])),
  sizes: Object.entries(names).flatMap(([name, { kind, is, facet }]) => { const px = kind === 'number' && facet === 'scale' ? inPx(is) : undefined; return px === undefined ? [] : [{ name, px }] }),
})

export function measuredIn(facts: Told): Answers['measured'] {
  const { nodes, worn } = facts, names = namesOf(facts), byMark = new Map(nodes.map(node => [node.mark, node]))
  const places = new Map(nodes.map(({ mark }, place) => [mark, place]))
  // Geometric overlap alone says nothing about containment. Follow the marked
  // parents, passing through boxes such as display:contents that have no size.
  const around = ({ within }: Placed): number | undefined => {
    const met = new Set<string>()
    for (let mark = within; mark !== undefined; mark = worn.looks[mark]?.bare?.within) {
      const place = places.get(mark)
      if (place !== undefined) return place
      if (met.has(mark)) return refuse('unreadable', 'an element without a size contains itself')
      met.add(mark)
    }
    return undefined
  }
  /** What its own styles do not say of its letters, those of what holds it do. */
  function* above({ mark }: Placed): Generator<string> {
    const met = new Set<string>()
    for (let at: string | undefined = mark; at !== undefined && !met.has(at); at = (byMark.get(at) ?? worn.looks[at]?.bare)?.within) { met.add(at); yield at }
    yield* ['body', 'html']
  }
  const naming = namingOf(facts, names, above)
  return {
    elements: nodes.map((node, place) => {
      const outer = around(node)
      if (outer !== undefined && outer >= place) return refuse('unreadable', 'a measured element comes before what it lies in')
      return measured(facts, node, outer, naming)
    }),
    ...names,
  }
}

/** Elements by the marks that they had before a change. One that had none is left out, and what lies in it lies in what that lies in. */
export function calledBefore(elements: readonly MeasuredElement[], before: ReadonlyMap<string, string>): readonly MeasuredElement[] {
  const kept: MeasuredElement[] = [], places: (number | undefined)[] = []
  for (const { around, ...element } of elements) {
    const outer = around === undefined ? undefined : places[around], mark = before.get(element.mark)
    if (mark === undefined) { places.push(outer); continue }
    places.push(kept.length)
    kept.push({ ...element, mark, ...(outer !== undefined && { around: outer }) })
  }
  return kept
}
