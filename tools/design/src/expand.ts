// Puts the parts of a draft where its sheet names them. A part is written as an
// element of its name: its attributes fill `{name}` in the markup of the part,
// and what stands in it goes where the part has a slot. The trees that are read
// stay as they are, so a part is read again for every place that names it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { brief, type Built, hash, HOLE, holesIn, isRaw, ONE_HOLE, type Place, slotOf, writtenIn } from './built.ts'
import { elementsIn } from './nodes.ts'
import { attributeOf, closedBy, isBlank, isElement, isPlain, isText, nodesOf, partOf } from './tree.ts'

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
  /** The mark of the place that a part stands in, for the outermost elements of the part. */
  readonly mark?: string | undefined
  /** It came through a slot, so it no longer says which one it goes to. */
  readonly slotted?: boolean
  /** The places that it came out of, without an element around it that they draw. */
  readonly from?: readonly string[]
  /** What is written into data-meant at these, the nearest first. */
  readonly meant?: readonly string[]
}

/** These a part need not take. The first says which slot of a part around it the place goes to, and the second is for whoever reads the drawing. */
const NOT_FOR_IT = new Set(['slot', 'data-meant'])
export const marksIn = (tree: Tree.Document | Tree.DocumentFragment): ReadonlyMap<number, string> => new Map(elementsIn(tree).map(e => [e.from, e.mark]))

/** Builds what the body holds anew, with every part in its places. Gives the styles of the parts that are used, which belong into the head. */
export function expand(body: Tree.Element, marks: ReadonlyMap<number, string>, texts: readonly Part[]): { readonly told: Expanded; readonly styles: readonly { readonly part: string; readonly style: Tree.Element }[] } {
  const parts = new Map(texts.map(({ name, html }) => { const tree = partOf(html); return [name, { html, tree, marks: marksIn(tree), holes: holesIn(tree), slots: new Set([...nodesOf(tree)].flatMap(n => slotOf(n) ?? [])) }] as const }))
  const used = new Set<string>(), unknown = new Set<string>(), circular = new Set<string>(), inDrawing = new Set<string>(), unplaced: Unplaced[] = [], untaken: Untaken[] = []
  const places = new Map<string, Omit<Place, 'draws' | 'bare'>>(), draws = new Map<string, string[]>(), bare = new Map<string, string[]>()
  let nodes = 0, letters = 0

  const counted = (text: string): string => { if ((letters += text.length) > MOST_LETTERS) throw new TooMuch(`the parts of this page write out more than ${MOST_LETTERS} letters`); return text }
  const fill = (text: string, { given }: Scope) => {
    if (!given || !text.includes('{')) return text
    return counted(text.replace(HOLE, (_, name: string, otherwise = '') => given.attrs.find(a => a.name === name.toLowerCase())?.value ?? otherwise))
  }
  /** An attribute that is one hole is not there where its place has none of that name. An empty one is there: so a page says that a box is ticked. */
  const isUnfilled = (text: string, { given }: Scope) => {
    const name = ONE_HOLE.exec(text)?.[1]?.toLowerCase()
    return given !== undefined && name !== undefined && !given.attrs.some(a => a.name === name)
  }
  const note = (notes: Map<string, string[]>, at: string, one: string) => { const all = notes.get(at); if (all) all.push(one); else notes.set(at, [one]) }
  const unclosedIn = (nodes: readonly Tree.Node[], marks: ReadonlyMap<number, string>, text = '') => nodes.flatMap((node): Unclosed[] => {
    if (!isPlain(node) || !(parts.has(node.tagName) || node.tagName === 'slot')) return []
    const by = closedBy(node), own = marks.get(node.sourceCodeLocation?.startOffset ?? -1)
    return by === undefined ? [] : [{ at: own === undefined ? node.tagName : `${text}${own}`, tag: node.tagName, by }]
  })
  const markOf = (node: Tree.Element, { marks, given }: Scope) => { const own = marks.get(node.sourceCodeLocation?.startOffset ?? -1); return given ? given.mark && own && `${given.mark}/${own}` : own }
  const says = ({ node, scope }: Standing) => isElement(node) || (isText(node) && !isBlank(fill(node.value, scope)))
  /** What a slot of a part becomes: what was given for it, or else what stands in it. */
  const comes = (slot: Tree.Element, scope: Scope, mark?: string): readonly Standing[] => scope.given!.slots.get(slotOf(slot)!) ?? slot.childNodes.map(node => ({ node, scope, mark }))
  /** What is given to a part, by the slot that it goes to. A slot of the text around it hands on what it was given itself. */
  const goes = (node: Tree.ChildNode, scope: Scope, from?: string): { readonly to: string; readonly standing: Standing }[] => {
    const to = from ?? (isElement(node) ? attributeOf(node, 'slot') : undefined) ?? ''
    return scope.given && slotOf(node) !== undefined ? comes(node as Tree.Element, scope).flatMap(one => goes(one.node, one.scope, to)) : [{ to, standing: { node, scope, slotted: true } }]
  }

  // By a list, since a page can nest deeper than a function can call itself.
  const left: { readonly one: Standing; readonly into: Tree.ParentNode }[] = []
  const go = (all: readonly Standing[], into: Tree.ParentNode) => { for (let i = all.length; i--;) left.push({ one: all[i]!, into }) }
  const sheet: Scope = { marks, within: [], given: undefined }, written = body.childNodes
  body.childNodes = []
  go(written.map(node => ({ node, scope: sheet })), body)
  for (let next = left.pop(); next; next = left.pop()) {
    const { into, one: { node, scope, mark: outer, slotted, from = [], meant = [] } } = next, { given } = scope
    if (++nodes > MOST_NODES) throw new TooMuch(`this page holds more than ${MOST_NODES} elements and texts, with its parts in it`)
    if (!isElement(node)) {
      const value = isText(node) ? isRaw(into) ? node.value : fill(node.value, scope) : undefined
      into.childNodes.push({ ...node, ...(value === undefined ? {} : { value }), parentNode: into })
      if (value?.trim()) for (const at of from) note(bare, at, counted(value.replace(/\s+/g, ' ').trim()))
      continue
    }
    if (given && slotOf(node) !== undefined) { go(comes(node, scope, outer).map(one => ({ ...one, from, meant })), into); continue }
    // The styles of a part stand once in the head of the page.
    if (given && isPlain(node) && node.tagName === 'style') continue
    const at = markOf(node, scope), mark = outer ?? at
    const attrs = node.attrs.flatMap(a => (a.name.startsWith(OURS) || (slotted && a.name === 'slot') || isUnfilled(a.value, scope) ? [] : [{ ...a, value: fill(a.value, scope) }]))
    const name = node.tagName, part = isPlain(node) ? parts.get(name) : undefined
    if (!part) {
      if (isPlain(node) && name.includes('-')) unknown.add(name)
      else if (parts.has(name)) inDrawing.add(name)
      if (outer && at) note(draws, outer, at)
      const ours = mark ? [{ name: MARK, value: mark }, ...(outer && given ? [{ name: OF, value: given.of }] : []), ...(meant.length ? [{ name: MEANT, value: JSON.stringify(meant) }] : [])] : []
      const made: Tree.Element = { ...node, attrs: [...attrs, ...ours], childNodes: [], parentNode: into }
      into.childNodes.push(made)
      go(node.childNodes.map(child => ({ node: child, scope })), made)
    } else if (scope.within.includes(name)) circular.add(name)
    else {
      // Space alone, such as the end of a line between two tags, is nothing that somebody gives.
      const slots = new Map([...Map.groupBy(node.childNodes.flatMap(child => goes(child, scope)), g => g.to)].map(([to, all]) => [to, all.map(g => g.standing)] as const).filter(([, all]) => all.some(says)))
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
      go(part.tree.childNodes.map(child => ({
        node: child, scope: { marks: part.marks, within: [...scope.within, name], given: { mark: at, attrs, slots, of: outer && given ? `${given.of} ${name}` : name } },
        mark, from: at ? [...from, at] : from, meant: why ? [why.value, ...meant] : meant,
      })), into)
    }
  }
  return {
    told: {
      used: [...used], unknown: [...unknown], circular: [...circular], unplaced, untaken, inDrawing: [...inDrawing],
      unclosed: [...unclosedIn(written.flatMap(node => [...nodesOf(node)]), marks), ...[...parts].flatMap(([name, part]) => (used.has(name) ? unclosedIn([...nodesOf(part.tree)], part.marks, `${name}/`) : []))],
      built: {
        places: Object.fromEntries([...places].map(([at, place]) => [at, { ...place, draws: draws.get(at) ?? [], ...(bare.has(at) ? { bare: hash(bare.get(at)!.join(' ')) } : {}) }])),
        parts: Object.fromEntries([...parts].flatMap(([name, part]) => (used.has(name) ? [[name, writtenIn(part.html, part.tree)]] : []))),
      },
    },
    styles: [...parts].flatMap(([part, { tree }]) => (used.has(part) ? [...nodesOf(tree)].flatMap(n => (isPlain(n) && n.tagName === 'style' ? [{ part, style: n }] : [])) : [])),
  }
}
