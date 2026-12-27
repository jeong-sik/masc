// Which uses of its parts a draft is shown with. The page says in which kinds a
// part comes, such as loud or quiet, with an icon or without, and each kind has
// a row. Nobody has to list them anywhere else.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { hash } from '../built.ts'
import { expand, marksIn, OURS, type Part } from '../expand.ts'
import { element, isBlank, isElement, isPlain, isText, nodesOf, partOf } from '../tree.ts'

/** A use that stands for all of its kind. */
export interface Row {
  readonly part: string
  /** Its kind among those of the part, from 1. */
  readonly kind: number
  /** What tells that kind from the others, as a hash. The numbers go by the order of the page. */
  readonly like: string
  readonly node: Tree.Element
  /** Its mark on the page. None for a part that the page does not use, which stands here with nothing given to it. */
  readonly at: string | undefined
}
export interface Rows {
  readonly rows: readonly Row[]
  /** Uses of the kinds for which there is no row, by their marks. */
  readonly over: readonly { readonly part: string; readonly at: readonly string[] }[]
}

/** So many kinds of a part have a row. */
export const MOST = 8

/** What a use stands in on the sheet. No page has such an element, so no style speaks of it. */
export const CELL = 'design_cell'
export const inCell = (use: Tree.ChildNode): Tree.Element => ({ ...element(CELL, {}), childNodes: [use] })

/** These say how something is now, and not what kind of thing it is. */
const NOW: ReadonlySet<string> = new Set(['checked', 'selected', 'open', 'disabled', ...['checked', 'selected', 'pressed', 'expanded', 'disabled', 'invalid'].map(name => `aria-${name}`)])
const statesIn = (use: Tree.Node): number => [...nodesOf(use)].flatMap(n => (isElement(n) ? n.attrs : [])).filter(({ name, value }) => NOW.has(name) && value !== 'false').length

/** The same for uses that differ in their words, their numbers, their state, or in how often something is repeated. Of the attributes in `asked` the value tells too. */
function kindOf(use: Tree.Node, asked: ReadonlySet<string>): string {
  const kinds = new Map<Tree.Node, string>()
  for (const node of [...nodesOf(use)].toReversed()) {
    if (isText(node) && !isBlank(node.value)) kinds.set(node, 'words')
    if (!isElement(node)) continue
    const inside = node.childNodes.flatMap(child => kinds.get(child) ?? [])
    const attributes = node.attrs.filter(({ name }) => !name.startsWith(OURS) && !NOW.has(name))
      .map(({ name, value }) => (asked.has(name) ? `${name}=${value.trim().replace(/\s+/g, ' ')}` : name === 'style' ? value.replace(/[\d.]+/g, '#') : name))
    kinds.set(node, hash(JSON.stringify([node.tagName, attributes.sort(), inside.filter((one, i) => one !== inside[i - 1])])))
  }
  return kinds.get(use) ?? ''
}

export function rowsOf(page: Tree.Document, parts: readonly Part[]): Rows {
  const names = new Set(parts.map(p => p.name)), marks = marksIn(page), uses: { readonly node: Tree.Element; readonly at: string }[] = []
  for (const node of nodesOf(page)) {
    if (!isPlain(node) || !names.has(node.tagName)) continue
    const at = marks.get(node.sourceCodeLocation?.startOffset ?? -1)
    if (at !== undefined) uses.push({ node, at })
  }
  const holder = element('body', {})
  holder.childNodes = uses.map(({ node }) => inCell(node))
  const { styles } = expand(holder, () => new Map(), parts)
  // Such as `[data-tone="warm"]`.
  const asked = new Set(['class', 'type', 'role', ...styles.flatMap(({ style }) => style.childNodes.flatMap(n => (isText(n) ? [...n.value.matchAll(/\[\s*([\w-]+)/g)].map(m => m[1]!) : [])))])
  const drawn = uses.map((use, i) => { const cell = holder.childNodes[i]!; return { ...use, kind: kindOf(cell, asked), states: statesIn(cell) } })
  const over: { readonly part: string; readonly at: readonly string[] }[] = []
  const rows = parts.toSorted((a, b) => (a.name < b.name ? -1 : 1)).flatMap(({ name: part }): Row[] => {
    const kinds = [...Map.groupBy(drawn.filter(({ node }) => node.tagName === part), use => use.kind).values()]
    if (!kinds.length) return partOf(`<${part}></${part}>`).childNodes.flatMap(node => (isElement(node) ? [{ part, kind: 1, like: '', node, at: undefined }] : []))
    if (kinds.length > MOST) over.push({ part, at: kinds.slice(MOST).map(([first]) => first!.at) })
    // At rest it is to be seen as nothing has happened to it yet.
    return kinds.slice(0, MOST).map((same, i) => { const { node, at, kind: like } = same.toSorted((a, b) => a.states - b.states)[0]!; return { part, kind: i + 1, like, node, at } })
  })
  return { rows, over }
}
