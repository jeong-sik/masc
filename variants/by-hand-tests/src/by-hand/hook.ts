// Which rules of the sheet by hand an element has: it says so itself, in an
// attribute. Where a part stands, what the part draws there says it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import type { Element } from '../nodes.ts'
import type { SheetEdit } from '../protocol.ts'
import { attributeOf, isElement, isPlain, nodesOf } from '../tree.ts'
import type { Said } from './said.ts'
import { BY_HAND, saidFor, withCopied, withoutGone, withSaid } from './sheet.ts'

export interface Piece { readonly from: number; readonly to: number; readonly text: string }
/** A text while it is being changed: the sheet, or a part by its name. */
export interface Text { readonly source: string; readonly tree: Tree.Document | Tree.DocumentFragment; readonly part: string | undefined; readonly left: readonly Element[] }

/** Hands on to the outermost elements of a part what is written where the part stands. */
const HOLE = `{${BY_HAND}}`
const wordsIn = (node: Tree.Element): string[] => (attributeOf(node, BY_HAND) ?? '').split(/\s+/).filter(Boolean)
const nodeOf = ({ tree }: Text, { from }: Element): Tree.Element | undefined => [...nodesOf(tree)].find((n): n is Tree.Element => isElement(n) && n.sourceCodeLocation?.startOffset === from)

/** What names rules on an element. The hole there hands on the names of a place. */
const namesOn = (node: Tree.Element): string[] => wordsIn(node).filter(word => word !== HOLE)

/** Writes into the attribute of an element which name its rules have, or that it hands on those of a place. What is not said of the two stays. */
function hooked(text: Text, e: Element, { name, hands }: { readonly name: string; readonly hands?: undefined } | { readonly name?: undefined; readonly hands: true }): Piece[] {
  const node = nodeOf(text, e)!, before = wordsIn(node), words = [...(name === undefined ? namesOn(node) : [name]), ...(hands || before.includes(HOLE) ? [HOLE] : [])].join(' ')
  if (words === before.join(' ')) return []
  const at = node.sourceCodeLocation?.attrs?.[BY_HAND], said = `${BY_HAND}="${words}"`, after = e.from + '<'.length + e.tag.length
  return [at ? { from: at.startOffset, to: at.endOffset, text: said } : { from: after, to: after, text: ` ${said}` }]
}

/** The outermost elements that a part draws itself. A slot draws what is given to it. */
const rootsOf = ({ left }: Text): readonly Element[] => left.filter(e => e.holder === undefined && e.tag !== 'slot')

const namesIn = ({ tree }: Text): string[] => [...nodesOf(tree)].flatMap(n => (isElement(n) ? namesOn(n) : []))

/** Elements that one rule speaks for. Under its new name it says as well what was said under those that they `had`. */
interface Group { readonly those: readonly Element[]; readonly name: string; readonly had: readonly string[] }

/**
 * An element keeps its name as long as only its own rules go by it. A copy of
 * it brings the name along, and so does what is carried into another text:
 * there these get a name of their own. A copy of a part brings its sheet along,
 * too. When that part has gone its own way, its sheet still speaks for the
 * first one under the old name, so the first one gets another name as well.
 * `worn` has the names of all texts, each as often as an element has it, and
 * `elsewhere` those that the sheets of the other texts have rules for.
 */
function groupsOf(text: Text, those: readonly Element[], worn: readonly string[], elsewhere: readonly string[]): Group[] {
  const before = text.part === undefined ? '' : `${text.part}-`, numberOf = (name: string) => (name.startsWith(before) && /^\d+$/.test(name.slice(before.length)) ? Number(name.slice(before.length)) : undefined)
  let last = Math.max(0, ...[...worn, ...elsewhere].map(name => numberOf(name) ?? 0))
  return [...Map.groupBy(those, e => namesOn(nodeOf(text, e)!).join(' '))].map(([names, those]) => {
    const had = names.split(' ').filter(Boolean), [name] = had
    if (name !== undefined && had.length === 1 && numberOf(name) !== undefined && !elsewhere.includes(name) && worn.filter(one => one === name).length === those.length) return { those, name, had: [] }
    last += 1
    return { those, name: `${before}${last}`, had }
  })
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
function sheetOf({ source, tree }: Text): Piece | undefined {
  const at = [...nodesOf(tree)].find((n): n is Tree.Element => isPlain(n) && n.tagName === 'style' && attributeOf(n, BY_HAND) !== undefined)?.sourceCodeLocation
  if (!at?.startTag) return undefined
  const from = at.startTag.endOffset, to = at.endTag?.startOffset ?? at.endOffset
  return { from, to, text: source.slice(from, to) }
}

function ruled(text: Text, change: (css: string) => string): Piece {
  const sheet = sheetOf(text)
  if (sheet) return { ...sheet, text: change(sheet.text) }
  // On a line of its own where nothing else stands before it. Beside a word the end of a line would be a space.
  const from = topOf(text), indent = /(?:^|\n)([ \t]*)$/.exec(text.source.slice(0, from))?.[1]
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
  const others = [...texts.values()].filter(one => one !== text), saidIn = (one: Text) => sheetOf(one)?.text ?? '', theirs = others.map(saidIn)
  const worn = [...others, text].flatMap(namesIn), groups = groupsOf(text, those, worn, theirs.flatMap(saidFor))
  for (const { those, name } of groups) add(asked, those.flatMap(one => hooked(text, one, { name })))
  // What was carried here can have its rules in the text that it came from. What this text says itself counts last.
  const sheets = [...theirs, saidIn(text)].join('\n')
  add(asked, [ruled(text, css => groups.reduce((css, { those: [first], name, had }) => {
    // What stands for a part has a say over what the part gives itself everywhere.
    const selector = `[${BY_HAND}~="${name}"]${texts.has(first!.tag) ? `[${BY_HAND}]` : ''}`
    return withSaid(had.length ? withCopied(css, sheets, had, selector) : css, selector, said, only, width)
  }, withoutGone(css, worn)))])
  // A part can begin with another one, and that hands it on as well.
  const met = new Set<string>()
  for (const { tag } of those) if (texts.has(tag)) met.add(tag)
  for (const part of met) {
    const inner = texts.get(part)!, roots = rootsOf(inner)
    if (!roots.length) return { why: `the part ${part} draws no element of its own around what is given to it` }
    add(part, roots.flatMap(one => hooked(inner, one, { hands: true })))
    for (const { tag } of roots) if (texts.has(tag)) met.add(tag)
  }
  return pieces
}
