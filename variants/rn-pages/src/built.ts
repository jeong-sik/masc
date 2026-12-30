// How a page is built from parts, and what the texts of these say element by
// element. Whoever compares two drawings finds here who wrote what.
import { createHash } from 'node:crypto'
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { type Element, elementsIn, heldIn, own } from './nodes.ts'
import { attributeOf, isElement, isPlain, isText, nodesOf } from './tree.ts'

/**
 * An element that stands for a part. With its mark begin those of all that the
 * part draws there: `e2/e1` is the first element of the part of e2, and when that
 * one stands for a part itself, `e2/e1/e3` is the third element of that.
 */
export interface Place {
  readonly part: string
  /** The mark of the element that holds what the part draws. */
  readonly within?: string
  /** Its attributes, and its words under an empty name. */
  readonly given: Readonly<Record<string, string>>
  /** By the names of the slots of the part, the marks of the elements that are given for them, without words. Null for one that shows what stands in it itself. */
  readonly fills: Readonly<Record<string, readonly string[] | null>>
  /** The outermost elements that it draws, which all have the mark of this place on the page. Here they go by the parts that write them, such as `e2/e1` and `e2/e3/e1`. */
  readonly draws: readonly string[]
  /** The words that it writes there without an element around them, as a hash. */
  readonly bare?: string
}

/** What is written in an element of a part, without the elements in it. No slot is drawn, so one belongs to what holds it. */
export interface Written {
  /** Its opening tag, as a hash. */
  readonly tag: string
  /** That with its words, as another. Neither says what stands in a hole. */
  readonly said: string
  /** What it shows of that which is given to the part, by its name, and as a hash what it says while that is not given. */
  readonly holes: Readonly<Record<string, string>>
  /** The slots that stand in it, and which of them have words to show while nothing is given. */
  readonly slots: Readonly<Record<string, boolean>>
  /** The slots that it stands in. It is drawn while nothing is given for them. */
  readonly within: readonly string[]
}

export interface Built {
  /** By their marks, an outer one before those in it. */
  readonly places: Readonly<Record<string, Place>>
  /** The elements of each part that is used, by their marks in it. What stands beside them all has none. */
  readonly parts: Readonly<Record<string, Readonly<Record<string, Written>>>>
}

/** What a part shows of that which is given to it, and what else. The other is an attribute that is nothing but that. */
export const HOLE = /\{([\w-]+)(?:=([^}]*))?\}/g, ONE_HOLE = /^\{([\w-]+)\}$/
/** What stands in these is not text, so a brace in it is no hole. */
export const isRaw = (node: Tree.Node | null): boolean => !!node && isElement(node) && (node.tagName === 'style' || node.tagName === 'script')
/** The attributes that a part takes, each with the words it has when there is none, in the order that they are written. */
export function holesIn(tree: Tree.DocumentFragment): ReadonlyMap<string, string | undefined> {
  const found = new Map<string, string | undefined>()
  for (const node of nodesOf(tree)) for (const text of isElement(node) ? node.attrs.map(a => a.value) : isText(node) && !isRaw(node.parentNode) ? [node.value] : []) {
    // A page asks for an attribute in small letters.
    for (const [, name = '', otherwise] of text.matchAll(HOLE)) found.set(name.toLowerCase(), found.get(name.toLowerCase()) ?? otherwise)
  }
  return found
}
/** The name of a slot, '' for one without a name. */
export const slotOf = (node: Tree.Node): string | undefined => (isPlain(node) && node.tagName === 'slot' ? attributeOf(node, 'name') ?? '' : undefined)

/** So many letters of it tell what was written before from what is written now. */
const HASH = 8
export const hash = (text: string): string => createHash('sha256').update(text).digest('base64url').slice(0, HASH)
/** A picture that is written out is known by how it begins and by its hash, as in `worn.ts`. An expression that counts the letters itself, as with {100,}, fails at a photograph of a few megabytes. */
const BEGINS = 25, LONG = 100
export const brief = (value: string): string => value.replace(/data:[^"')\s]+/g, picture => (picture.length > LONG ? `${picture.slice(0, BEGINS)}… ${hash(picture)}` : picture))
/** Spaces, and in `own` a place where another element stands between the words. */
const APART = /[\s|]+/g

export function writtenIn(source: string, tree: Tree.DocumentFragment): Readonly<Record<string, Written>> {
  const every = elementsIn(tree), tags = new Map<number, string>(), names = new Map<number, string>()
  for (const node of nodesOf(tree)) {
    const at = isElement(node) ? node.sourceCodeLocation : undefined, name = slotOf(node)
    if (!at) continue
    tags.set(at.startOffset, source.slice(at.startOffset, at.startTag?.endOffset))
    if (name !== undefined) names.set(at.startOffset, name)
  }
  /** By what is written around something: the element that holds it on the page, and the slots that it stands in. */
  const inside = new Map<string, { readonly holder: string | undefined; readonly within: readonly string[] }>([['', { holder: undefined, within: [] }]])
  const drawn: Element[] = [], slots = new Map<string, Map<string, boolean>>(), text = { source, tree }
  const worded = new Set([...heldIn(text, every)].flatMap(({ node, holder }) => (isText(node) && node.value.trim() ? [holder] : [])))
  for (const e of every) {
    const { holder, within } = inside.get(e.holder ?? '')!, name = names.get(e.from)
    inside.set(e.mark, name === undefined ? { holder: e.mark, within } : { holder, within: within.includes(name) ? within : [name, ...within] })
    if (name === undefined) { drawn.push({ ...e, holder }); continue }
    const its = slots.get(holder ?? '') ?? new Map<string, boolean>()
    slots.set(holder ?? '', its.set(name, worded.has(e.mark) || its.get(name) === true))
  }
  const starts = new Map(every.map(e => [e.mark, e.from])), without = (written: string) => hash(written.replace(HOLE, '{$1}'))
  return Object.fromEntries([...own(text, drawn)].map(([mark, written]) => {
    const holes = Map.groupBy(written.matchAll(HOLE), ([, name = '']) => name.toLowerCase())
    return [mark, {
      tag: without(tags.get(starts.get(mark) ?? -1) ?? ''), said: without(written.replace(APART, ' ')),
      holes: Object.fromEntries([...holes].map(([name, all]) => [name, hash(all.map(([, , otherwise = '']) => otherwise).join('|'))])),
      slots: Object.fromEntries(slots.get(mark) ?? []), within: inside.get(mark)!.within,
    }]
  }))
}
