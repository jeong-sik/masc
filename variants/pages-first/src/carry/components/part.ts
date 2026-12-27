// What a part is, read off its markup: what the attributes of its element fill,
// where its content goes, and which other parts it is built from. The page is
// one more of them, for React, and so is each of several pages.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { HOLE, holesIn, slotOf } from '../../built.ts'
import { bodyOf, withPictures } from '../../compose.ts'
import { marksIn, type Part } from '../../expand.ts'
import { leadsIn, OPEN, opened } from '../../leads.ts'
import type { Loss } from '../../loss.ts'
import { pageNamed } from '../../page-name.ts'
import { keepOnly, NUMBERS, numbersOf } from '../../pages.ts'
import { type Asked, still, type Stilled } from '../../still.ts'
import { ended } from '../../syntax.ts'
import { attributeOf, drawnOf, element as made, isComment, isElement, isPlain, isStyles, isText, nodesOf, pageOf, partOf, written } from '../../tree.ts'

/** `{name}` or `{name=otherwise}`, which the attribute of that name fills. */
export interface Hole { readonly name: string; readonly otherwise: string | undefined }

export interface Component {
  readonly name: string
  /** It stands right in the body of a site, and takes nothing. */
  readonly isPage: boolean
  /** What its author says of it, in the comments beside its markup. */
  readonly about: readonly string[]
  /** What it puts in its place, as its author wrote it, without these, its styles and what no component has. */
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
/** A text or an attribute of a component, taken apart at its holes. */
export function piecesOf(text: string, { holes }: Pick<Component, 'holes'>): readonly (string | Hole)[] {
  const pieces: (string | Hole)[] = []
  let from = 0
  for (const hole of text.matchAll(HOLE)) {
    // A page asks for an attribute in small letters.
    const name = hole[1]!.toLowerCase()
    if (!holes.has(name)) continue
    if (hole.index > from) pieces.push(text.slice(from, hole.index))
    pieces.push({ name, otherwise: hole[2] })
    from = hole.index + hole[0].length
  }
  return from < text.length || !pieces.length ? [...pieces, text.slice(from)] : pieces
}

/** Its attributes as they are written. The parser takes xlink:href apart. */
export const attributesOf = (element: Tree.Element) => element.attrs.map(({ prefix, name, value }) => ({ name: prefix ? `${prefix}:${name}` : name, value }))
export const textIn = (element: Tree.Element): string => element.childNodes.map(c => (isText(c) ? c.value : '')).join('')
export const isWords = (node: Tree.Node): node is Tree.TextNode => isText(node) && !isStyles(node)

/** Takes elements out of a tree. */
function taken(tree: Tree.ParentNode, goes: (element: Tree.Element) => boolean): readonly Tree.Element[] {
  const out: Tree.Element[] = []
  for (const node of nodesOf(tree)) if ('childNodes' in node) node.childNodes = node.childNodes.filter(child => {
    if (!isElement(child) || !goes(child)) return true
    out.push(child)
    return false
  })
  return out
}
const rulesOf = (style: Tree.Element) => { const media = attributeOf(style, 'media'), css = textIn(style).trim(); return media ? `@media ${media} {\n${css}\n}` : css }
/** Takes the style sheets out of a tree, as one. */
const styled = (tree: Tree.ParentNode, goes: (style: Tree.Element) => boolean = () => true) => taken(tree, e => isPlain(e) && e.tagName === 'style' && goes(e)).map(style => ended(rulesOf(style))).join('\n')
/** Whether an element stands on one page of several, and not outside of them. */
function isOnPage(element: Tree.Element): boolean {
  for (let at: Tree.ParentNode | null = element; at && isElement(at); at = at.parentNode) if (pageNamed(at) !== undefined) return true
  return false
}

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

/** What the page of a design is called among its components, unless it names several. No part has a capital in its name, and none has the name of a page. */
export const PAGE = 'Page'
export const pagesAmong = (components: Components): readonly Component[] => [...components.values()].filter(c => c.isPage)

/** The components of a design by their names, those of the parts first and then the page, where there is one, or all `pages` that the sheet names. */
export function componentsOf(parts: readonly Part[], sheet: string | undefined, pages: readonly string[] = []): { readonly components: Components; readonly lost: readonly Loss[] } {
  const lost: Loss[] = [], trees = new Map(parts.map(({ name, html }) => { const tree = partOf(html); tree.childNodes = drawnOf(tree); return [name, tree] as const }))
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
    const stilled = still(tree, e => (isPart(e) ? 'word' : undefined)), css = styled(tree)
    const about = tree.childNodes.filter(isComment).map(c => c.data.trim()).filter(Boolean)
    tree.childNodes = tree.childNodes.filter(n => !isComment(n))
    return [name, { name, isPage: false, about, tree, css, stilled, holes: holesIn(tree), slots: new Set([...nodesOf(tree)].flatMap(n => slotOf(n) ?? [])), needs: partsIn(tree) }]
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

  const components = new Map([...read].map(([name, { stilled, ...part }]): [string, Component] => {
    const why = whyNot(name), addresses = addressesOf(name)
    if (why) lost.push({ in: 'components/', what: name, outcome: 'dropped', say: `${why} ${sheet === undefined ? '' : 'sheet.html has its markup written out, and '}React has it as a component.` })
    for (const all of [stilled, still(part.tree, asks)]) lost.push(...lossesOf(all, `components/${name}`))
    return [name, { ...part, holes: holesIn(part.tree), addresses, element: why === undefined }]
  }))

  if (sheet === undefined) return { components, lost }
  for (const { name, tree } of read.values()) if (leadsIn(tree, pages).some(lead => lead.by === 'link' && 'page' in lead)) {
    lost.push({ in: `components/${name}`, what: OPEN, outcome: 'dropped', say: 'A part does not know which page it stands on, so its link to the open page does not say so, as it does in the drawings.' })
  }
  const around = new Set<string>(), isNumbered = [sheet, ...parts.map(p => p.html)].some(text => Object.values(NUMBERS).some(name => text.includes(name)))
  // Nothing is given to a page, so a brace in it is a letter and a slot is an element like any other. What is taken out of it is told for sheet.html.
  for (const own of pages.length ? pages : [undefined]) {
    const page = pageOf(sheet), tree = partOf('')
    if (own !== undefined) {
      keepOnly(page, sheet, own, marksIn(page))
      opened(page, own, pages)
    }
    still(page, asksIn(components))
    // The styles of one page alone go with it, and hold for as long as it is there.
    const css = styled(page, style => !isOnPage(style)), body = bodyOf(page), root = body.parentNode, head = root?.childNodes.find(n => n.nodeName === 'head')
    tree.childNodes = [...(own !== undefined && isNumbered ? [made('style', {}, numbersOf(own, pages))] : []), ...body.childNodes]
    for (const what of [...(head && isElement(head) ? head.childNodes.filter(isElement).map(e => `${e.tagName} of head`) : []), ...[body, root].flatMap(e => (e && isElement(e) ? e.attrs.map(a => `${a.name} of ${e.tagName}`) : []))]) around.add(what)
    components.set(own ?? PAGE, { name: own ?? PAGE, isPage: true, about: [], tree, css, holes: new Map(), addresses: new Set(), slots: new Set(), needs: partsIn(tree), element: false })
  }
  for (const what of around) lost.push({ in: pages.length ? 'components/' : `components/${PAGE}`, what, outcome: 'dropped', say: 'A component stands inside the body of a site, so this is for the site to say.' })
  return { components, lost }
}

/** Where the styles of all pages of a sheet are. */
export const PAGES_CSS = 'pages.css'
/** The file of the styles of a component. Beside a part that is called page, the page has another name in React, and its styles go with it. */
export const stylesOf = ({ name, isPage }: Component, called: ReadonlyMap<string, string>): string =>
  (!isPage ? `components/${name}.css` : name === PAGE ? `components/${called.get(PAGE) ?? PAGE}.css` : PAGES_CSS)

/** Components with all that they are built from, in the order in which sheet.html loads them. */
export function withNeeds(names: Iterable<string>, components: Components): readonly Component[] {
  const all = new Set(names)
  // What is added to a set while it is walked is walked as well.
  for (const name of all) for (const needed of components.get(name)?.needs ?? []) all.add(needed)
  return [...components.values()].filter(c => all.has(c.name))
}

/** Whether every top-level branch of a part is a plain element that can carry `data-part="<name>"` without conflict. */
export function canScopeRoots(component: Component, components: Components): boolean {
  if (component.isPage) return false
  const elements = component.tree.childNodes.filter(isElement)
  if (!elements.length) return false
  return elements.every(node => {
    if (slotOf(node) !== undefined || partAt(components, node) !== undefined) return false
    const existing = attributeOf(node, 'data-part')
    return existing === undefined || existing === component.name
  })
}

/** What finds a part on a page, where a sheet with its styles in a scope begins: its element, and outermost ones that say whose they are, as those of React do. None where one of them cannot say it, and then the part has no such sheet. */
export function scopeRootOf(component: Component, components: Components): string | undefined {
  if (!canScopeRoots(component, components)) return undefined
  return component.element ? `${component.name}, [data-part="${component.name}"]` : `[data-part="${component.name}"]`
}

/** Its element as a page writes it, with every attribute that it takes and the words of each that is not given. */
export function elementOf({ name, holes }: Component, address: (picture: string) => string | undefined): string {
  const given = [...holes].map(([hole, otherwise]) => ` ${hole}="${withPictures(otherwise ?? '…', address).replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"`)
  return `<${name}${given.join('')}>`
}
