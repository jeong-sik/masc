// What a part is, read off its markup: what the attributes of its element fill,
// where its content goes, and which other parts it is built from.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { HOLE, slotOf } from '../../built.ts'
import type { Part } from '../../expand.ts'
import { ended } from '../../lift/syntax.ts'
import type { Loss } from '../../loss.ts'
import { type Asked, still, type Stilled } from '../../still.ts'
import { attributeOf, isElement, isPlain, isStyles, isText, nodesOf, partOf, written } from '../../tree.ts'

/** `{name}` or `{name=otherwise}`, which the attribute of that name fills. */
export interface Hole { readonly name: string; readonly otherwise: string | undefined }

export interface Component {
  readonly name: string
  /** As its author wrote it, without its styles and what no component has. */
  readonly tree: Tree.DocumentFragment
  readonly css: string
  /** What the attributes of its element fill, each with the words it has when there is none, in the order they are written. */
  readonly holes: ReadonlyMap<string, string | undefined>
  /** Those of them that are an address which is fetched, here or in a part that they are handed on to. */
  readonly addresses: ReadonlySet<string>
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
/** What the part of an element makes of an attribute. */
export const asksIn = (components: Components) => (element: Tree.Element, attribute: string): Asked => {
  const part = partAt(components, element)
  return part?.addresses.has(attribute) ? 'address' : part?.holes.has(attribute) ? 'word' : undefined
}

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
export const isWords = (node: Tree.Node): node is Tree.TextNode => isText(node) && !isStyles(node)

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
// The pieces of a table and of a list, and those that hold others.
const PIECES = new Set(['caption', 'colgroup', 'col', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th']), HOLDERS = new Set(['table', 'colgroup', 'thead', 'tbody', 'tfoot', 'tr'])
const OPTIONS = new Set(['option', 'optgroup']), LISTS = new Set(['select', 'optgroup'])
const isIn = (names: ReadonlySet<string>, node: Tree.Node | null) => !!node && isPlain(node) && names.has(node.tagName)

const NOTHING_RUNS = 'Nothing runs in a design, so this is left out. What it did is still to be written, where somebody wants it.'
const NOTHING_COMES = 'A drawing fetches nothing from elsewhere, so nobody saw this when the design was chosen, and it is left out.'
export function lossesOf({ runs, fetched }: Stilled, file: string): readonly Loss[] {
  const left = (say: string) => (what: string): Loss => ({ in: file, what, outcome: 'dropped', say })
  return [...runs.map(left(NOTHING_RUNS)), ...fetched.map(left(NOTHING_COMES))]
}
/** Stands for whatever a site gives a part, to see what of it would be fetched. */
const FROM_A_SITE = 'https://site.invalid/'

export function componentsOf(parts: readonly Part[]): { readonly components: Components; readonly lost: readonly Loss[] } {
  const lost: Loss[] = [], trees = new Map(parts.map(({ name, html }) => [name, partOf(html)]))
  const isPart = (element: Tree.Element): boolean => isPlain(element) && trees.has(element.tagName)
  const partsIn = (tree: Tree.DocumentFragment) => new Set([...nodesOf(tree)].flatMap(n => (isElement(n) && isPart(n) ? [n.tagName] : [])))
  const uses = new Map([...trees].map(([name, tree]) => [name, partsIn(tree)]))
  /** Whether a part comes to stand inside another, however deep. */
  const holds = (outer: string, inner: string, seen = new Set<string>()): boolean =>
    [...uses.get(outer) ?? []].some(next => next === inner || (!seen.has(next) && holds(next, inner, seen.add(next))))

  const read = new Map([...trees].map(([name, tree]) => {
    const [endless] = taken(tree, e => isPart(e) && (e.tagName === name || holds(e.tagName, name)))
    if (endless) lost.push({ in: `components/${name}`, what: endless.tagName, outcome: 'dropped', say: 'It is built from this part itself and would never end, so it is left out there.' })
    // A drawing takes out what runs in a frame after its words are in it, and in a site nobody does.
    for (const node of nodesOf(tree)) if (isElement(node) && !isPart(node) && hasHole(attributeOf(node, 'srcdoc') ?? '')) {
      node.attrs = node.attrs.filter(a => a.name !== 'srcdoc')
      lost.push({ in: `components/${name}`, what: 'srcdoc', outcome: 'dropped', say: 'The words that fill it would be read as a page, and could run in the site, so it is left out.' })
    }
    // Which attributes a part asks for is known when nothing is left in it that runs.
    const stilled = still(tree, e => (isPart(e) ? 'word' : undefined)), css = taken(tree, e => isPlain(e) && e.tagName === 'style').map(style => ended(stylesOf(style))).join('\n')
    return [name, { name, tree, css, stilled, holes: holesIn(tree), slots: new Set([...nodesOf(tree)].flatMap(n => slotOf(n) ?? [])), needs: partsIn(tree) }]
  }))

  const fetching = new Map<string, ReadonlySet<string>>()
  const addressesOf = (name: string): ReadonlySet<string> => {
    const known = fetching.get(name)
    if (known) return known
    const tree = partOf(written(read.get(name)!.tree))
    for (const node of nodesOf(tree)) if (isElement(node)) node.attrs = node.attrs.map(a => ({ ...a, value: a.value.replace(HOLE, (_, hole: string) => `${FROM_A_SITE}${hole.toLowerCase()}/`) }))
    const found = new Set(still(tree, asks).fetched.flatMap(address => (address.startsWith(FROM_A_SITE) ? address.slice(FROM_A_SITE.length).split('/', 1) : [])))
    fetching.set(name, found)
    return found
  }
  const asks = (element: Tree.Element, attribute: string): Asked => {
    const holes = isPart(element) ? read.get(element.tagName)!.holes : undefined
    return holes?.has(attribute) ? (addressesOf(element.tagName).has(attribute) ? 'address' : 'word') : undefined
  }

  const answers = new Map<string, string | undefined>()
  /** Why no page can take a part as an element, if none can. */
  const whyNot = (name: string): string | undefined => {
    if (answers.has(name)) return answers.get(name)
    const { tree, needs } = read.get(name)!, inner = [...needs].find(n => whyNot(n) !== undefined)
    // The parser of a design lets a part stand between cells, and that of a browser puts it before the table.
    const between = (n: Tree.Node) => 'parentNode' in n && isIn(HOLDERS, n.parentNode) && isPlain(n) && !PIECES.has(n.tagName)
    // It lets one stand between options too, as browsers do since these can be drawn. The older ones leave it out.
    const listed = (n: Tree.Node) => 'parentNode' in n && isIn(LISTS, n.parentNode) && isElement(n) && (isPart(n) || slotOf(n) !== undefined)
    const why = !name.includes('-') || ITS_OWN.has(name) ? 'A page takes only a name with a hyphen for a new element, and some of those are its own already.'
      : tree.childNodes.some(n => isIn(PIECES, n)) || [...nodesOf(tree)].some(between) ? 'A browser lets no new element stand between the cells of a table.'
      : tree.childNodes.some(n => isIn(OPTIONS, n)) || [...nodesOf(tree)].some(listed) ? 'Not every browser lets anything but options stand in a list.'
      : inner && `It is built from ${inner}, which cannot be an element.`
    answers.set(name, why)
    return why
  }

  const components = new Map([...read].map(([name, { stilled, ...part }]) => {
    const why = whyNot(name), addresses = addressesOf(name)
    if (why) lost.push({ in: 'components/', what: name, outcome: 'dropped', say: `${why} sheet.html has its markup written out, and React has it as a component.` })
    for (const all of [stilled, still(part.tree, asks)]) lost.push(...lossesOf(all, `components/${name}`))
    return [name, { ...part, holes: holesIn(part.tree), addresses, element: why === undefined }]
  }))
  return { components, lost }
}

/** Its element as a page writes it, with every attribute that it takes and the words of each that is not given. */
export function elementOf({ name, holes }: Component): string {
  const given = [...holes].map(([hole, otherwise]) => ` ${hole}="${(otherwise ?? '…').replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"`)
  return `<${name}${given.join('')}>`
}
