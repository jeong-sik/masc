// What a declaration of CSS decides that a foundation could decide in its
// place: which of its values is a colour, a size or a space, and for which
// side, corner or purpose it is.
import { type Declaration, deep, parted, type Term } from '../syntax.ts'

/** `ratio` is a plain number that others are made with. Only a custom property holds one. */
export type Sort = 'colour' | 'face' | 'size' | 'ratio' | 'weight' | 'lead' | 'track' | 'space' | 'measure' | 'radius' | 'line' | 'shadow' | 'angle' | 'time' | 'curve'
/** One value of a declaration, and the properties that it alone sets. */
export interface Slot { readonly sort: Sort; readonly terms: readonly [Term, ...Term[]]; readonly sets: readonly string[] }
/** `covers` names all that the declaration decides, also where no value of it is a slot. */
export interface Decides { readonly covers: readonly string[]; readonly slots: readonly Slot[] }

const SIDES = ['top', 'right', 'bottom', 'left'], CORNERS = ['top-left', 'top-right', 'bottom-right', 'bottom-left']
/** The sides that a text has which runs from left to right. */
const FLOW: Readonly<Record<string, readonly string[]>> = { inline: ['left', 'right'], block: ['top', 'bottom'], 'inline-start': ['left'], 'inline-end': ['right'], 'block-start': ['top'], 'block-end': ['bottom'] }
const sidesOf = (side: string | undefined): readonly string[] => (side === undefined ? SIDES : FLOW[side] ?? [side])
/** The sides that the nth of so many values is for: one for all, two for the pairs, and so on. */
const nth = (all: readonly string[], n: number, of: number): string[] => all.filter((_, side) => (all.length === 2 ? Math.min(side, of - 1) : [0, 0, side % 2, side === 3 ? 1 : side, side][of]) === n)

/** The properties of words. An element takes them from the one around it. */
export const OF_WORDS = ['color', 'font-size', 'font-weight', 'font-family', 'line-height', 'letter-spacing', 'fill', 'stroke']
const FONT = ['font-size', 'font-weight', 'font-family', 'line-height']
/** What every laid-out page is asked about, beside what its own sheet decides. */
export const WATCHED = [
  ...OF_WORDS, 'background-color', 'background-image', 'max-width', 'row-gap', 'column-gap', 'box-shadow', 'transition-duration', 'transition-timing-function',
  ...SIDES.flatMap(s => [`padding-${s}`, `margin-${s}`, `border-${s}-width`, `border-${s}-color`]), ...CORNERS.map(c => `border-${c}-radius`),
]

/** The custom property that a term takes its value from. */
export function refersTo(term: Term | undefined): string | undefined {
  const [first] = term?.kind === 'call' && term.name === 'var' ? term.inside : []
  return first?.kind === 'word' ? first.text : undefined
}
/** Every custom property that a value is made of. */
export const namesIn = (terms: readonly Term[]): string[] => [...deep(terms)].flatMap(t => refersTo(t) ?? [])

const COLOURS = new Set(['rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', 'color', 'color-mix', 'light-dark'])
/** The colour of the words that it stands with, whichever that is. */
const isCurrent = (term: Term) => term.kind === 'word' && term.text.toLowerCase() === 'currentcolor'
/** What could be a colour that is the same wherever it stands. A word may be none; the browser knows. */
export const isPaint = (term: Term): boolean => term.kind === 'hash' || (term.kind === 'word' && !isCurrent(term)) ||
  (term.kind === 'call' && COLOURS.has(term.name) && ![...deep(term.inside)].some(t => refersTo(t) !== undefined || isCurrent(t)))
/** What could be the colours of a value, also inside its gradients. Inside a mixture a colour only says where another one is moved to. */
export function* paints(terms: readonly Term[]): Generator<Term> {
  for (const term of terms) {
    if (isPaint(term) || refersTo(term)) yield term
    else if (term.kind === 'block' || (term.kind === 'call' && !COLOURS.has(term.name))) yield* paints(term.inside)
  }
}

const isLength = (t: Term) => (t.kind === 'number' && (t.unit !== '' || t.value === 0)) || (t.kind === 'call' && !COLOURS.has(t.name) && !refersTo(t))
/** A name among several values can be any of them. What it comes to tells which. */
const isName = (t: Term) => refersTo(t) !== undefined
const isTime = (t: Term) => t.kind === 'number' && (t.unit === 's' || t.unit === 'ms')
// One that runs evenly is no curve.
const isCurve = (t: Term) => (t.kind === 'word' && /^ease(?:-in|-out|-in-out)?$/i.test(t.text)) || (t.kind === 'call' && t.name === 'cubic-bezier')
const BORDER = /^border(?:-(top|right|bottom|left|inline|block|inline-start|inline-end|block-start|block-end))?(?:-(width|color))?$/
const COLOURED = /color$|^(?:text-shadow|text-decoration|filter|backdrop-filter|border-image|border-image-source|-webkit-text-stroke)$/
/** Which of the properties that these stand for holds the colour. */
const COLOUR_OF: Readonly<Record<string, string>> = { 'text-decoration': 'text-decoration-color', 'border-image': 'border-image-source', '-webkit-text-stroke': '-webkit-text-stroke-color' }

/** Undefined for a property that no foundation speaks of. */
export function decides({ property: p, terms }: Declaration): Decides | undefined {
  const one = (sort: Sort, sets: readonly string[]) => (term: Term): Slot => ({ sort, terms: [term], sets })
  const single = (sort: Sort, set = p): Decides => ({ covers: [set], slots: terms.length === 1 ? terms.map(one(sort, [set])) : [] })
  const sided = (sort: Sort, sets: readonly string[]): Decides => ({ covers: sets, slots: terms.some(t => t.kind === 'mark') ? [] : terms.map((term, i) => one(sort, nth(sets, i, terms.length))(term)) })
  const colours = (sets: readonly string[]) => [...paints(terms)].map(one('colour', sets))
  switch (p) {
    case 'all': return { covers: WATCHED, slots: [] }
    case 'font-size': return single('size')
    case 'font-weight': return single('weight')
    case 'line-height': return single('lead')
    case 'letter-spacing': return single('track')
    case 'max-width': case 'max-inline-size': return single('measure', 'max-width')
    case 'font-family': return { covers: [p], slots: whole('face', terms, [p]) }
    case 'font': return { covers: FONT, slots: fontSlots(terms) }
    case 'gap': case 'grid-gap': return sided('space', ['row-gap', 'column-gap'])
    case 'row-gap': case 'column-gap': case 'grid-row-gap': case 'grid-column-gap': return single('space', p.replace('grid-', ''))
    case 'border-radius': return sided('radius', CORNERS.map(c => `border-${c}-radius`))
    // A shadow that a foundation cannot hold has colours that it can.
    case 'box-shadow': return { covers: [p], slots: [...parted(terms, ',').flatMap(layer => whole('shadow', layer, [p])), ...colours([p])] }
    case 'transition-duration': case 'animation-duration': return { covers: [p], slots: terms.filter(isTime).map(one('time', [p])) }
    case 'transition-timing-function': case 'animation-timing-function': return { covers: [p], slots: terms.filter(isCurve).map(one('curve', [p])) }
    case 'transition': case 'animation': {
      // The first time of each part is how long it takes, the second how long it waits.
      const lasting = parted(terms, ',').flatMap(part => [...part.filter(isTime).slice(0, 1), ...part.filter(isName)]), sets = [`${p}-duration`, `${p}-timing-function`]
      return { covers: sets, slots: [...lasting.map(one('time', sets.slice(0, 1))), ...terms.filter(t => isCurve(t) || isName(t)).map(one('curve', sets.slice(1)))] }
    }
    case 'background': return { covers: ['background-color', 'background-image'], slots: [...paints(terms)].map(term => one('colour', [terms.includes(term) ? 'background-color' : 'background-image'])(term)) }
    case 'color': case 'background-color': case 'background-image': case 'fill': case 'stroke': return { covers: [p], slots: colours([p]) }
  }
  const [, box, side] = /^(padding|margin)(?:-(.+))?$/.exec(p) ?? []
  if (box) return sided('space', sidesOf(side).map(s => `${box}-${s}`))
  if (/^border-(?:top|bottom)-(?:left|right)-radius$/.test(p)) return single('radius')
  /** A line with its width and its colour. */
  const lined = (widths: readonly string[], edges: readonly string[]): Decides => ({ covers: [...widths, ...edges], slots: [...[...terms.filter(isLength).slice(0, 1), ...terms.filter(isName)].map(one('line', widths)), ...colours(edges)] })
  const border = BORDER.exec(p)
  if (border) {
    const widths = sidesOf(border[1]).map(s => `border-${s}-width`), edges = sidesOf(border[1]).map(s => `border-${s}-color`)
    return border[2] === 'width' ? sided('line', widths) : border[2] === 'color' ? sided('colour', edges) : lined(widths, edges)
  }
  if (p === 'outline' || p === 'column-rule') return lined([`${p}-width`], [`${p}-color`])
  if (p === 'outline-width' || p === 'column-rule-width') return single('line')
  if (!COLOURED.test(p)) return undefined
  const set = COLOUR_OF[p] ?? p
  return { covers: [set], slots: colours([set]) }
}

function whole(sort: Sort, terms: readonly Term[], sets: readonly string[]): Slot[] {
  const [first, ...more] = terms
  return first ? [{ sort, terms: [first, ...more], sets }] : []
}

/** [style, variant, weight] size [/ line height] family, family. */
function fontSlots(terms: readonly Term[]): Slot[] {
  const slash = terms.findIndex(t => t.kind === 'mark' && t.text === '/'), led = slash > 0
  const at = led ? slash - 1 : terms.findIndex(isLength)
  // Without a length and a slash each name can be any of them.
  if (at < 0) return terms.filter(isName).flatMap(t => [...whole('size', [t], ['font-size']), ...whole('weight', [t], ['font-weight']), ...whole('face', [t], ['font-family'])])
  const heavy = terms.slice(0, at).filter(t => (t.kind === 'number' && t.unit === '') || (t.kind === 'word' && t.text.toLowerCase() === 'bold') || isName(t))
  return [
    ...whole('weight', heavy.slice(0, 1), ['font-weight']), ...whole('size', terms.slice(at, at + 1), ['font-size']),
    ...whole('lead', led ? terms.slice(slash + 1, slash + 2) : [], ['line-height']), ...whole('face', terms.slice(led ? slash + 2 : at + 1), ['font-family']),
  ]
}
