// Puts the parts of a draft where its sheet names them. A part is written as an
// element of its name: its attributes fill `{name}` in the markup of the part,
// and what stands in it goes where the part has a slot. The trees that are read
// stay as they are, so a part is read again for every place that names it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { brief, type Built, hash, HOLE, holesIn, isRaw, ONE_HOLE, type Place, slotOf, writtenIn } from './built.ts'
import { elementsIn } from './nodes.ts'
import { attributeOf, closedBy, drawnOf, isBlank, isComment, isElement, isPlain, isText, nodesOf, partOf } from './tree.ts'

export interface Part { readonly name: string; readonly html: string }

/** What a page says of its elements while it is drawn stands under names that begin so. */
export const OURS = 'data-design-'
/** Holds the mark of an element. */
export const MARK = `${OURS}mark`
/** Holds the address of a picture that was taken out because it lies outside, for the place that is empty without it. */
export const LOST = `${OURS}lost`
/** The outermost elements of a part also say which parts draw them, the outer one first. */
export const OF = `${OURS}of`
/** And they hold what was written into data-meant at the places that they stand for, the nearest first. No other element is there to have it. */
export const MEANT = `${OURS}meant`

/** What was written in a part that has no place for it. */
export interface Unplaced { readonly at: string; readonly part: string; readonly slot: string }
/** The attributes that were written for a part without a hole for them, and those that it takes. */
export interface Untaken { readonly at: string; readonly part: string; readonly names: readonly string[]; readonly takes: readonly string[] }
/** A part or a slot that another tag closes, or the end of the text, by its place in that. Either what follows it went into it, or it could not hold what was given to it. */
export interface Unclosed { readonly at: string; readonly tag: string; readonly by: string }
export interface Expanded {
  readonly used: readonly string[]
  readonly unknown: readonly string[]
  readonly circular: readonly string[]
  readonly unplaced: readonly Unplaced[]
  readonly untaken: readonly Untaken[]
  readonly unclosed: readonly Unclosed[]
  readonly built: Built
  /** Parts that are named inside a drawing, where only the elements of SVG are drawn. */
  readonly inDrawing: readonly string[]
}

/** A few parts that name each other can ask for more than any machine holds. */
export class TooMuch extends Error {}
const MOST_NODES = 200_000, MOST_LETTERS = 20_000_000
/** Adds up what a page comes to, and ends it at this much with the part that brought the most. */
function atMost(most: number, what: string): (more: number, by: string | undefined) => void {
  const brought = new Map<string, number>()
  let all = 0
  return (more, by) => {
    if (by !== undefined) brought.set(by, (brought.get(by) ?? 0) + more)
    if ((all += more) <= most) return
    const [first] = [...brought].toSorted(([, a], [, b]) => b - a)
    throw new TooMuch(`with its parts in it, this page comes to more than ${most} ${what}${first ? `, and the part ${first[0]} brings the most of them` : ''}`)
  }
}

/** What a place gave a part: words for a hole or for a slot, or an element with words in it. `at` is the mark of the place. */
export interface Gift { readonly at: string; readonly is: 'hole' | 'slot' | 'element'; readonly name: string }
/** Writes these words so that whoever reads the page knows what gave them. */
export type Signs = (words: string, gift: Gift) => string
const PLAINLY: Signs = words => words

/** A text that markup was written in: the sheet, or a part for one place that names it. */
interface Scope {
  /** By the place of an element in the text. */
  readonly marks: ReadonlyMap<number, string>
  /** The parts that it is in, the outer one first and its own last. */
  readonly within: readonly string[]
  /** What the place gives the part. Nobody gives the sheet anything. A place inside a drawing has no mark. */
  readonly given: {
    readonly mark: string | undefined; readonly attrs: Tree.Element['attrs']; readonly slots: ReadonlyMap<string, readonly Standing[]>
    /** The part, after those that it is the outermost element of. */
    readonly of: string
  } | undefined
}
interface Standing {
  readonly node: Tree.ChildNode
  readonly scope: Scope
  /** The part that draws it, or shows it in a slot. Nothing for what the sheet holds itself. */
  readonly by?: string | undefined
  /** The mark of the place that a part stands in, for the outermost elements of the part. */
  readonly mark?: string | undefined
  /** It came through a slot, so it no longer says which one it goes to. */
  readonly slotted?: boolean
  /** The places that it came out of, without an element around it that they draw. */
  readonly from?: readonly string[]
  /** What is written into data-meant at these, the nearest first. */
  readonly meant?: readonly string[]
  /** What it was given through, the first one first. */
  readonly through?: readonly Gift[]
}

/** These a part need not take. The first says which slot of a part around it the place goes to, and the second is for whoever reads the drawing. */
const NOT_FOR_IT = new Set(['slot', 'data-meant'])
export const marksIn = (tree: Tree.Document | Tree.DocumentFragment): ReadonlyMap<number, string> => new Map(elementsIn(tree).map(e => [e.from, e.mark]))

/** Builds what the body holds anew, with every part in its places. Gives the styles of the parts that are used, which belong into the head. */
export function expand(body: Tree.Element, marks: ReadonlyMap<number, string>, texts: readonly Part[], signs: Signs = PLAINLY): { readonly told: Expanded; readonly styles: readonly { readonly part: string; readonly style: Tree.Element }[] } {
  const parts = new Map(texts.map(({ name, html }) => { const tree = partOf(html); return [name, { html, tree, drawn: drawnOf(tree), marks: marksIn(tree), holes: holesIn(tree), slots: new Set([...nodesOf(tree)].flatMap(n => slotOf(n) ?? [])) }] as const }))
  const used = new Set<string>(), unknown = new Set<string>(), circular = new Set<string>(), inDrawing = new Set<string>(), unplaced: Unplaced[] = [], untaken: Untaken[] = []
  const places = new Map<string, Omit<Place, 'draws' | 'bare'>>(), draws = new Map<string, string[]>(), bare = new Map<string, string[]>()
  const nodes = atMost(MOST_NODES, 'elements and texts'), letters = atMost(MOST_LETTERS, 'letters')
  /** The part that is at work. What the sheet holds itself is written once, so its letters are not counted. */
  let by: string | undefined
  const write = (text: string): string => { if (by !== undefined) letters(text.length, by); return text }
  // What goes into a hole is counted before the text is put together, which could be longer than any text can be.
  const fill = (text: string, { given }: Scope): string =>
    given ? write(text).replace(HOLE, (_, name: string, otherwise = '') => {
      const words = write(given.attrs.find(a => a.name === name.toLowerCase())?.value ?? otherwise)
      return given.mark === undefined ? words : signs(words, { at: given.mark, is: 'hole', name: name.toLowerCase() })
    }) : write(text)
  /** Words that came through slots, signed by each of these. */
  const signed = (words: string, through: readonly Gift[]): string => through.reduce(signs, words)
  /** An attribute that is one hole is not there where its place has none of that name. An empty one is there: so a page says that a box is ticked. */
  const isUnfilled = (text: string, { given }: Scope) => {
    const name = ONE_HOLE.exec(text)?.[1]?.toLowerCase()
    return given !== undefined && name !== undefined && !given.attrs.some(a => a.name === name)
  }
  const note = <T>(notes: Map<string, T[]>, at: string, one: T) => { const all = notes.get(at); if (all) all.push(one); else notes.set(at, [one]) }
  const unclosedIn = (all: Iterable<Tree.Node>, markBy: ReadonlyMap<number, string>, text = '') => [...all].flatMap((node): Unclosed[] => {
    if (!isPlain(node) || !(parts.has(node.tagName) || node.tagName === 'slot')) return []
    const closing = closedBy(node), own = markBy.get(node.sourceCodeLocation?.startOffset ?? -1)
    return closing === undefined ? [] : [{ at: own === undefined ? node.tagName : `${text}${own}`, tag: node.tagName, by: closing }]
  })
  const markOf = (node: Tree.Element, { marks, given }: Scope) => { const own = marks.get(node.sourceCodeLocation?.startOffset ?? -1); return given ? given.mark && own && `${given.mark}/${own}` : own }
  const says = ({ node, scope }: Standing) => isElement(node) || (isText(node) && !isBlank(fill(node.value, scope)))
  /** What a slot of a part becomes: what was given for it, or else what stands in it. Nothing for all that is no slot. */
  const comes = (node: Tree.ChildNode, scope: Scope, mark?: string, through: readonly Gift[] = []): readonly Standing[] | undefined => {
    const { given } = scope, slot = given && slotOf(node)
    if (slot === undefined || !isElement(node)) return undefined
    const by = given!.mark === undefined ? [] : [{ at: given!.mark, is: 'slot', name: slot } as const]
    return given!.slots.get(slot)?.map(one => ({ ...one, through: [...one.through ?? [], ...by] })) ?? node.childNodes.map(child => ({ node: child, scope, mark, through }))
  }
  // Both of these go by a list, since a page can nest deeper than a function can call itself.
  /** What is given to a part, by the slot that it goes to. A slot of the text around it hands on what it was given itself. */
  const givenTo = (place: Tree.Element, scope: Scope): ReadonlyMap<string, readonly Standing[]> => {
    const slots = new Map<string, Standing[]>(), left: (Pick<Standing, 'node' | 'scope' | 'through'> & { readonly to: string })[] = []
    for (const node of place.childNodes.toReversed()) left.push({ node, scope, to: (isElement(node) ? attributeOf(node, 'slot') : undefined) ?? '' })
    for (let next = left.pop(); next; next = left.pop()) {
      const { node, scope, to, through = [] } = next, handed = comes(node, scope, undefined, through)
      nodes(1, by)
      if (handed) for (const one of handed.toReversed()) left.push({ node: one.node, scope: one.scope, to, through: one.through ?? [] })
      else note(slots, to, { node, scope, slotted: true, through })
    }
    // Space alone, such as the end of a line between two tags, is nothing that somebody gives.
    return new Map([...slots].filter(([, all]) => all.some(says)))
  }

  const left: { readonly one: Standing; readonly into: Tree.ParentNode }[] = []
  const go = (all: readonly Standing[], into: Tree.ParentNode) => { for (let i = all.length; i--;) left.push({ one: all[i]!, into }) }
  const sheet: Scope = { marks, within: [], given: undefined }, written = body.childNodes
  body.childNodes = []
  go(written.map(node => ({ node, scope: sheet })), body)
  for (let next = left.pop(); next; next = left.pop()) {
    const { into, one: { node, scope, mark: outer, slotted, from = [], meant = [], through = [] } } = next, { given } = scope
    by = next.one.by
    nodes(1, by)
    const shown = comes(node, scope, outer, through)
    if (shown) { go(shown.map(one => ({ ...one, by, from, meant })), into); continue }
    if (!isElement(node)) {
      const value = isText(node) ? isRaw(into) ? write(node.value) : signed(fill(node.value, scope), through) : undefined, words = from.length ? value?.replace(/\s+/g, ' ').trim() : undefined
      if (isComment(node)) write(node.data)
      into.childNodes.push({ ...node, ...(value === undefined ? {} : { value }), parentNode: into })
      if (words) for (const at of from) note(bare, at, write(words))
      continue
    }
    // The styles of a part stand once in the head of the page.
    if (given && isPlain(node) && node.tagName === 'style') continue
    const at = markOf(node, scope), mark = outer ?? at
    const attrs = node.attrs.flatMap(a => (a.name.startsWith(OURS) || (slotted && a.name === 'slot') || isUnfilled(a.value, scope) ? [] : [{ ...a, value: fill(a.value, scope) }]))
    const name = node.tagName, part = isPlain(node) ? parts.get(name) : undefined
    if (!part) {
      if (isPlain(node) && name.includes('-')) unknown.add(name)
      else if (parts.has(name)) inDrawing.add(name)
      if (outer && at) note(draws, outer, at)
      const ours = mark ? [{ name: MARK, value: mark }, ...(outer && given ? [{ name: OF, value: given.of }] : []), ...(meant.length ? [{ name: MEANT, value: write(JSON.stringify(meant)) }] : [])] : []
      const made: Tree.Element = { ...node, attrs: [...attrs, ...ours], childNodes: [], parentNode: into }
      into.childNodes.push(made)
      // Words in an element that was given are set as that sets them, and not as the part does.
      const inside = through.map(one => ({ ...one, is: 'element' as const }))
      go(node.childNodes.map(child => ({ node: child, scope, by, through: inside })), made)
    } else if (scope.within.includes(name)) circular.add(name)
    else {
      const slots = givenTo(node, scope)
      for (const slot of slots.keys()) if (!part.slots.has(slot)) unplaced.push({ at: at ?? name, part: name, slot })
      const names = attrs.map(a => a.name).filter(one => !NOT_FOR_IT.has(one) && !part.holes.has(one))
      if (names.length) untaken.push({ at: at ?? name, part: name, names, takes: [...part.holes.keys()] })
      used.add(name)
      if (at) {
        const words = [...slots.values()].flat().map(g => (isText(g.node) ? fill(g.node.value, g.scope) : '')).join(' ').replace(/\s+/g, ' ').trim(), within = isElement(into) ? attributeOf(into, MARK) : undefined
        const fills = [...part.slots].map(slot => [slot, slots.get(slot)?.flatMap(g => (isElement(g.node) && markOf(g.node, g.scope)) || []) ?? null] as const)
        places.set(at, {
          part: name, ...(within ? { within } : {}), given: Object.fromEntries([...attrs.map(a => [a.name, brief(a.value)] as const), ...(words ? [['', words] as const] : [])]),
          fills: Object.fromEntries(fills),
        })
      }
      const why = attrs.find(a => a.name === 'data-meant')
      go(part.drawn.map(child => ({
        node: child, scope: { marks: part.marks, within: [...scope.within, name], given: { mark: at, attrs, slots, of: outer && given ? `${given.of} ${name}` : name } },
        by: name, mark, from: at ? [...from, at] : from, meant: why ? [why.value, ...meant] : meant, through: through.map(one => ({ ...one, is: 'element' as const })),
      })), into)
    }
  }
  return {
    told: {
      used: [...used], unknown: [...unknown], circular: [...circular], unplaced, untaken, inDrawing: [...inDrawing],
      unclosed: [...unclosedIn(written.flatMap(node => [...nodesOf(node)]), marks), ...[...parts].flatMap(([name, part]) => (used.has(name) ? unclosedIn(nodesOf(part.tree), part.marks, `${name}/`) : []))],
      built: {
        places: Object.fromEntries([...places].map(([at, place]) => [at, { ...place, draws: draws.get(at) ?? [], ...(bare.has(at) ? { bare: hash(bare.get(at)!.join(' ')) } : {}) }])),
        parts: Object.fromEntries([...parts].flatMap(([name, part]) => (used.has(name) ? [[name, writtenIn(part.html, part.tree)]] : []))),
      },
    },
    styles: [...parts].flatMap(([part, { tree }]) => (used.has(part) ? [...nodesOf(tree)].flatMap(n => (isPlain(n) && n.tagName === 'style' ? [{ part, style: n }] : [])) : [])),
  }
}
