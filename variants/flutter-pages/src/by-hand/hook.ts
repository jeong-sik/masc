// Which rules of the sheet by hand an element has: it says so itself, in an
// attribute. Where a part stands, what the part draws there says it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import type { Element } from '../nodes.ts'
import type { SheetEdit } from '../protocol.ts'
import { attributeOf, isElement, isPlain, nodesOf } from '../tree.ts'
import type { Said } from './said.ts'
import { BY_HAND, withSaid } from './sheet.ts'

export interface Piece { readonly from: number; readonly to: number; readonly text: string }
/** A text while it is being changed: the sheet, or a part by its name. */
export interface Text { readonly source: string; readonly tree: Tree.Document | Tree.DocumentFragment; readonly part: string | undefined; readonly left: readonly Element[] }

/** Hands on to the outermost elements of a part what is written where the part stands. */
const HOLE = `{${BY_HAND}}`
const wordsIn = (node: Tree.Element): string[] => (attributeOf(node, BY_HAND) ?? '').split(/\s+/).filter(Boolean)
const nodeOf = ({ tree }: Text, { from }: Element): Tree.Element | undefined => [...nodesOf(tree)].find((n): n is Tree.Element => isElement(n) && n.sourceCodeLocation?.startOffset === from)

/** Writes a word into the attribute of an element, if it is not there. */
function hooked(text: Text, e: Element, word: string): Piece[] {
  const node = nodeOf(text, e)!, words = wordsIn(node), at = node.sourceCodeLocation?.attrs?.[BY_HAND]
  if (words.includes(word)) return []
  const said = `${BY_HAND}="${[...words, word].sort((a, b) => Number(a === HOLE) - Number(b === HOLE)).join(' ')}"`, after = e.from + '<'.length + e.tag.length
  return [at ? { from: at.startOffset, to: at.endOffset, text: said } : { from: after, to: after, text: ` ${said}` }]
}

/** The outermost elements that a part draws itself. A slot draws what is given to it. */
const rootsOf = ({ left }: Text): readonly Element[] => left.filter(e => e.holder === undefined && e.tag !== 'slot')

const namesIn = ({ tree }: Text): string[] => [...nodesOf(tree)].flatMap(n => (isElement(n) ? wordsIn(n) : []))

/** The name of the rules that an element has in the sheet of its text, or a new one. */
function nameOf(text: Text, e: Element): string {
  const before = text.part === undefined ? '' : `${text.part}-`, own = (word: string) => (word.startsWith(before) && /^\d+$/.test(word.slice(before.length)) ? Number(word.slice(before.length)) : undefined)
  const mine = wordsIn(nodeOf(text, e)!).find(word => own(word) !== undefined)
  return mine ?? `${before}${1 + Math.max(0, ...namesIn(text).map(word => own(word) ?? 0))}`
}

/**
 * Where the sheet by hand of a text begins. In a page it comes first, since of
 * its layers the first one wins among what is important, and there it stands
 * beside nothing that a selector counts. In a part it comes after the comments,
 * which say what the part is.
 */
function topOf({ source, tree, part, left }: Text): number {
  if (part !== undefined) return left.reduce((first, e) => Math.min(first, e.from), source.length)
  const nodes = [...nodesOf(tree)], after = (tag: string) => nodes.find((n): n is Tree.Element => isPlain(n) && n.tagName === tag)?.sourceCodeLocation?.startTag?.endOffset
  const begins = nodes.find((n): n is Tree.DocumentType => n.nodeName === '#documentType')
  return after('head') ?? after('html') ?? begins?.sourceCodeLocation?.endOffset ?? 0
}

/** The rules by hand of a text are in one sheet. */
function ruled(text: Text, change: (css: string) => string): Piece {
  const { source, tree } = text, at = [...nodesOf(tree)].find((n): n is Tree.Element => isPlain(n) && n.tagName === 'style' && attributeOf(n, BY_HAND) !== undefined)?.sourceCodeLocation
  if (at?.startTag) { const from = at.startTag.endOffset, to = at.endTag?.startOffset ?? at.endOffset; return { from, to, text: change(source.slice(from, to)) } }
  // On a line of its own where nothing else stands before it. Beside a word the end of a line would be a space.
  const from = topOf(text), indent = /(?:^|\n)([ \t]*)$/.exec(source.slice(0, from))?.[1]
  return { from, to: from, text: `<style ${BY_HAND}>${change('')}</style>${indent === undefined ? '' : `\n${indent}`}` }
}

export interface Hand { readonly edit: Extract<SheetEdit, { give: unknown }>; readonly said: Said; /** Of the screen that the person had before them. */ readonly width: number }

/**
 * The changes of each text, by its name, that give an element what a person
 * gave it. `e` was found in `name`, and `texts` has every part by its name.
 */
export function given(texts: ReadonlyMap<string, Text>, name: string, e: Element, { edit: { every, only }, said, width }: Hand): ReadonlyMap<string, readonly Piece[]> | { readonly why: string } {
  const pieces = new Map<string, Piece[]>(), add = (name: string, all: readonly Piece[]) => { pieces.set(name, [...pieces.get(name) ?? [], ...all]) }
  const asked = every ? e.tag : name, text = texts.get(asked)!, those = every ? rootsOf(text) : [e]
  if (!those.length) return { why: `the part ${e.tag} draws no element of its own around what is given to it` }
  // One rule speaks for all the outermost elements of a part.
  const word = nameOf(text, those[0]!)
  add(asked, those.flatMap(one => hooked(text, one, word)))
  // What stands for a part has a say over what the part gives itself everywhere.
  add(asked, [ruled(text, css => withSaid(css, `[${BY_HAND}~="${word}"]${texts.has(those[0]!.tag) ? `[${BY_HAND}]` : ''}`, said, only, width, namesIn(text)))])
  // A part can begin with another one, and that hands it on as well.
  const met = new Set<string>()
  for (const { tag } of those) if (texts.has(tag)) met.add(tag)
  for (const part of met) {
    const inner = texts.get(part)!, roots = rootsOf(inner)
    if (!roots.length) return { why: `the part ${part} draws no element of its own around what is given to it` }
    add(part, roots.flatMap(one => hooked(inner, one, HOLE)))
    for (const { tag } of roots) if (texts.has(tag)) met.add(tag)
  }
  return pieces
}
