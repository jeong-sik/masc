// What a part is, read off its markup: what the attributes of its element fill,
// where its content goes, and which other parts it is built from.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { still } from '../../compose.ts'
import { HOLE, type Part, slotOf } from '../../expand.ts'
import type { Loss } from '../../loss.ts'
import { attributeOf, isElement, isPlain, isText, nodesOf, partOf } from '../../tree.ts'

/** `{name}` or `{name=otherwise}`, which the attribute of that name fills. */
export interface Hole { readonly name: string; readonly otherwise: string | undefined }

export interface Component {
  readonly name: string
  /** As its author wrote it, without its styles and what no component has. */
  readonly tree: Tree.DocumentFragment
  readonly css: string
  /** What the attributes of its element fill, each with the words it has when there is none, in the order they are written. */
  readonly holes: ReadonlyMap<string, string | undefined>
  /** The names of its slots, '' for the one without a name. */
  readonly slots: ReadonlySet<string>
  /** The parts that stand in its markup. */
  readonly needs: ReadonlySet<string>
  /** Whether a page can take it as an element. */
  readonly element: boolean
}
export type Components = ReadonlyMap<string, Component>

/** The part that an element stands for. Inside a drawing it stands for none. */
export const partAt = (components: Components, node: Tree.Node): Component | undefined => (isPlain(node) ? components.get(node.tagName) : undefined)
/** Whether an attribute is one that a part asks for. */
export const asksIn = (components: Components) => (element: Tree.Element, attribute: string): boolean => partAt(components, element)?.holes.has(attribute) ?? false

export const hasHole = (text: string): boolean => text.search(HOLE) >= 0
/** A picture whose name an attribute fills. */
export const ANY_PICTURE = /asset:[\w./-]*\{[\w-]+(=[^}]*)?\}/
/** A text or an attribute, taken apart at its holes. */
export function piecesOf(text: string): readonly (string | Hole)[] {
  const pieces: (string | Hole)[] = []
  let from = 0
  for (const hole of text.matchAll(HOLE)) {
    if (hole.index > from) pieces.push(text.slice(from, hole.index))
    // A page asks for an attribute in small letters.
    pieces.push({ name: hole[1]!.toLowerCase(), otherwise: hole[2] })
    from = hole.index + hole[0].length
  }
  return from < text.length || !pieces.length ? [...pieces, text.slice(from)] : pieces
}

/** Its attributes as they are written. The parser takes xlink:href apart. */
export const attributesOf = (element: Tree.Element) => element.attrs.map(({ prefix, name, value }) => ({ name: prefix ? `${prefix}:${name}` : name, value }))
export const textIn = (element: Tree.Element): string => element.childNodes.map(c => (isText(c) ? c.value : '')).join('')
/** Whether a text is words. In the style of a drawing it is none, and a brace there is no hole. */
export const isWords = (node: Tree.Node): node is Tree.TextNode => isText(node) && !(node.parentNode && isElement(node.parentNode) && node.parentNode.tagName === 'style')

function holesIn(tree: Tree.DocumentFragment): ReadonlyMap<string, string | undefined> {
  const found = new Map<string, string | undefined>()
  for (const node of nodesOf(tree)) for (const text of isWords(node) ? [node.value] : isElement(node) ? node.attrs.map(a => a.value) : []) {
    for (const piece of piecesOf(text)) if (typeof piece !== 'string') found.set(piece.name, found.get(piece.name) ?? piece.otherwise)
  }
  return found
}

/** Takes elements out of a tree. */
function taken(tree: Tree.DocumentFragment, goes: (element: Tree.Element) => boolean): readonly Tree.Element[] {
  const out: Tree.Element[] = []
  for (const node of nodesOf(tree)) if ('childNodes' in node) node.childNodes = node.childNodes.filter(child => {
    if (!isElement(child) || !goes(child)) return true
    out.push(child)
    return false
  })
  return out
}
const stylesOf = (style: Tree.Element) => { const media = attributeOf(style, 'media'), css = textIn(style).trim(); return media ? `@media ${media} {\n${css}\n}` : css }

// The names with a hyphen that a page has already, https://html.spec.whatwg.org/multipage/custom-elements.html#valid-custom-element-name.
const ITS_OWN = new Set(['annotation-xml', 'color-profile', 'font-face', 'font-face-src', 'font-face-uri', 'font-face-format', 'font-face-name', 'missing-glyph'])
// The pieces of a table, and those that hold others.
const PIECES = new Set(['caption', 'colgroup', 'col', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th']), HOLDERS = new Set(['table', 'colgroup', 'thead', 'tbody', 'tfoot', 'tr'])
const isIn = (names: ReadonlySet<string>, node: Tree.Node | null) => !!node && isPlain(node) && names.has(node.tagName)

export const NOTHING_RUNS = 'Nothing runs in a design, so this is left out. What it did is still to be written, where somebody wants it.'

export function componentsOf(parts: readonly Part[]): { readonly components: Components; readonly lost: readonly Loss[] } {
  const lost: Loss[] = [], trees = new Map(parts.map(({ name, html }) => [name, partOf(html)]))
  const isPart = (node: Tree.Node): node is Tree.Element => isPlain(node) && trees.has(node.tagName)
  const partsIn = (tree: Tree.DocumentFragment) => new Set([...nodesOf(tree)].flatMap(n => (isPart(n) ? [n.tagName] : [])))
  const uses = new Map([...trees].map(([name, tree]) => [name, partsIn(tree)]))
  /** Whether a part comes to stand inside another, however deep. */
  const holds = (outer: string, inner: string, seen = new Set<string>()): boolean =>
    [...uses.get(outer) ?? []].some(next => next === inner || (!seen.has(next) && holds(next, inner, seen.add(next))))

  const read = new Map([...trees].map(([name, tree]) => {
    const [endless] = taken(tree, e => isPart(e) && (e.tagName === name || holds(e.tagName, name)))
    if (endless) lost.push({ in: `components/${name}`, what: endless.tagName, outcome: 'dropped', say: 'It is built from this part itself and would never end, so it is left out there.' })
    // Which attributes a part asks for is known when nothing is left in it that runs.
    const stilled = still(tree, isPart), css = taken(tree, e => isPlain(e) && e.tagName === 'style').map(stylesOf).join('\n')
    return [name, { name, tree, css, stilled, holes: holesIn(tree), slots: new Set([...nodesOf(tree)].flatMap(n => slotOf(n) ?? [])), needs: partsIn(tree) }]
  }))

  const answers = new Map<string, string | undefined>()
  /** Why no page can take a part as an element, if none can. */
  const whyNot = (name: string): string | undefined => {
    if (answers.has(name)) return answers.get(name)
    const { tree, needs } = read.get(name)!, inner = [...needs].find(n => whyNot(n) !== undefined)
    // The parser of a design lets a part stand between cells, and that of a browser puts it before the table.
    const between = (n: Tree.Node) => 'parentNode' in n && isIn(HOLDERS, n.parentNode) && isPlain(n) && !PIECES.has(n.tagName)
    const why = !name.includes('-') || ITS_OWN.has(name) ? 'A page takes only a name with a hyphen for a new element, and some of those are its own already.'
      : tree.childNodes.some(n => isIn(PIECES, n)) || [...nodesOf(tree)].some(between) ? 'A browser lets no new element stand between the cells of a table.'
      : inner && `It is built from ${inner}, which cannot be an element.`
    answers.set(name, why)
    return why
  }

  const components = new Map([...read].map(([name, { stilled, ...part }]) => {
    const why = whyNot(name), all = [...stilled, ...still(part.tree, (e, attribute) => read.get(e.tagName)?.holes.has(attribute) ?? false)]
    if (why) lost.push({ in: 'components/', what: name, outcome: 'dropped', say: `${why} sheet.html has its markup written out, and React has it as a component.` })
    for (const what of all) lost.push({ in: `components/${name}`, what, outcome: 'dropped', say: NOTHING_RUNS })
    return [name, { ...part, element: why === undefined }]
  }))
  return { components, lost }
}

/** Its element as a page writes it, with every attribute that it takes and the words of each that is not given. */
export function elementOf({ name, holes }: Component): string {
  const given = [...holes].map(([hole, otherwise]) => ` ${hole}="${(otherwise ?? '…').replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"`)
  return `<${name}${given.join('')}>`
}
