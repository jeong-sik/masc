// The page on which the parts of a draft stand beside each other: each kind of
// them at rest, and once more for every state. Which of these it cannot be in is
// known only in the browser, where those are taken out again.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { type Asset, bodyOf, type Composed, furnish, markupOf, misplacedIn, picture, type Sheet } from '../compose.ts'
import { expand, MARK, marksIn, type Part } from '../expand.ts'
import { DESK } from '../frames.ts'
import { attributeOf, element, isElement, isText, nodesOf, pageOf } from '../tree.ts'
import { vainIn } from '../vain.ts'
import { type Cell, COLUMN, type Seat, SEATS, STATES } from './layout.ts'
import { CELL, inCell, type Row, type Rows, rowsOf } from './rows.ts'

export interface Kit extends Rows, Pick<Composed, 'drawn' | 'parts' | 'misplaced' | 'vain' | 'stilled' | 'missing'> {
  /** In the order in which they stand on it. */
  readonly cells: readonly Cell[]
  /** The parts as their author wrote them. */
  readonly texts: readonly Part[]
  /** Its pictures, by the addresses at which it asks for them. Written out in every cell, one photograph would be more than a browser takes. */
  readonly brings: ReadonlyMap<string, Asset>
}

/** The mark of a cell, with which all marks in it begin: `act-button`, `act-button:2`, `act-button:2:hover`. */
export const markOf = ({ part, kind }: Pick<Row, 'part' | 'kind'>, seat: Seat = 'rest'): string => [part, ...(kind > 1 ? [kind] : []), ...(seat === 'rest' ? [] : [seat])].join(':')
/** Before that stands the mark of what the page writes inside the use, as in `e9@seat-card:hover`, and behind it that of an element of the part. */
const MARKED = new RegExp(`^(?:(e\\d+)@)?([a-z][a-z\\d]*(?:-[a-z\\d]+)+)(?::(\\d+))?(?::(${STATES.join('|')}))?((?:/e\\d+)*)$`)
/** What a mark on the sheet points at. None for one of a page, whose elements have no hyphen in their marks as every part has in its name. */
export function readMark(mark: string): { readonly given: string | undefined; readonly part: string; readonly kind: number; readonly inner: string } | undefined {
  const [, given, part, kind = '1', , inner = ''] = MARKED.exec(mark) ?? []
  return part === undefined ? undefined : { given, part, kind: Number(kind), inner }
}
const IN_A_STATE = new RegExp(`:(${STATES.join('|')})(?=[/\\s]|$)`), EACH = new RegExp(IN_A_STATE, 'g')
/** What happens at a place, by its mark. */
export const stateAt = (mark: string): string | undefined => IN_A_STATE.exec(mark)?.[1]
/** The same place at rest. */
export const atRest = (mark: string): string => mark.replace(EACH, '')
/** Of what stands on the sheet at rest and in some states each thing once. */
export function once<T extends { readonly mark: string }>(all: readonly T[]): T[] {
  const marks = new Set(all.map(one => one.mark))
  return all.filter(({ mark }) => { const rest = atRest(mark); return rest === mark || !marks.has(rest) })
}

/** A part can be as high as the screen, and the window of a sheet is as high as all of them together. */
const OF_THE_SCREEN = /(?<![\w#.-])(-?[\d.]+)[sld]?v(w|h|i|b|min|max)\b/g
const atDesk = (css: string) => css.replace(OF_THE_SCREEN, (_, share: string, side: string) => `${(Number(share) * (['w', 'i', 'max'].includes(side) ? DESK.width : DESK.height)) / 100}px`)
/** An id has another end in each cell, and the rules that ask for it go on to find it. */
export const byBeginning = (css: string) => css.replace(/(?<!["'])#([A-Za-z_][\w-]*)(?=[^{};]*\{)/g, ':is(#$1, [id|="$1"])')

/**
 * The cells lie freely, so that none gives way to another, and with room on every side until each has its place. What is
 * fixed to the window stays in its cell, and what is placed at a button finds the one beside it. The first place that a
 * style names for what opens is the one that is shown, and not the one with the most room. A veil would lie over all.
 */
const CELLS = `
${CELL} { display: block; position: absolute; top: ${DESK.height}px; left: ${DESK.width / 2}px; width: ${COLUMN}px; contain: layout style; anchor-scope: all; list-style: none }
[popover] { position-try-order: normal !important }
select::picker(select) { position-try-order: normal !important }
::backdrop { display: none !important }
`

/** What has to stand around these, or a browser takes them out. */
const AROUND: Readonly<Record<string, readonly string[]>> = {
  tbody: ['table'], thead: ['table'], tfoot: ['table'], caption: ['table'], tr: ['table', 'tbody'], td: ['table', 'tbody', 'tr'], th: ['table', 'tbody', 'tr'],
  option: ['select'], optgroup: ['select'],
}
/** They hold ids, one or several. */
const BY_ID: ReadonlySet<string> = new Set([
  'id', 'for', 'list', 'form', 'headers', 'popovertarget', 'commandfor',
  ...['controls', 'labelledby', 'describedby', 'owns', 'activedescendant', 'details', 'errormessage'].map(name => `aria-${name}`),
])

/** What the ids in a cell end with. */
export const endOf = (cell: string): string => `-${cell.replaceAll(':', '-')}`
export const idsIn = (cell: Tree.Element): ReadonlySet<string> => new Set([...nodesOf(cell)].flatMap(e => (isElement(e) ? attributeOf(e, 'id') ?? [] : [])))
/** One use stands in many cells. Its ids and its groups are its own in each, or a press in one would open or choose something in another. `others` has the ids that a cell can name and has not itself, by what they were. */
export function setApart(cell: Tree.Element, name: string, others: ReadonlyMap<string, string> = new Map()): void {
  const all = [...nodesOf(cell)].filter(isElement), ids = idsIn(cell), end = endOf(name)
  const own = (id: string) => (ids.has(id) ? id + end : others.get(id) ?? id)
  for (const e of all) {
    const isInGroup = e.tagName === 'details' || attributeOf(e, 'type') === 'radio'
    e.attrs = e.attrs.filter(a => a.name !== 'autofocus').map(a => {
      if (BY_ID.has(a.name)) return { ...a, value: a.value.split(/\s+/).map(own).join(' ') }
      if (a.name === 'name' && isInGroup) return { ...a, value: a.value + end }
      const value = a.value.replace(/(^|url\(["']?)#([^\s"')]+)/g, (_, before: string, id: string) => `${before}#${own(id)}`)
      return { ...a, value: a.name === 'style' ? atDesk(value) : value }
    })
  }
  const first = cell.childNodes.find(isElement), around = (first && AROUND[first.tagName]) ?? []
  for (const tag of around.toReversed()) cell.childNodes = [{ ...element(tag, tag === 'table' ? { style: 'width: 100%' } : {}), childNodes: cell.childNodes }]
}

const PICTURES = 'design-pictures/'
/** The shapes that a page keeps for all its drawings, such as those of its icons. By their marks a difference finds where they were written. */
export const shapesIn = (page: Tree.Document, marks: ReadonlyMap<number, string>): Tree.Element[] => [...nodesOf(page)].filter(isElement).flatMap(node => {
  const kept = node.tagName === 'svg' ? node.childNodes.filter(n => n.nodeName === 'symbol' || n.nodeName === 'defs') : [], mark = marks.get(node.sourceCodeLocation?.startOffset ?? -1)
  return kept.length ? [{ ...node, attrs: [...(mark ? [{ name: MARK, value: mark }] : []), { name: 'style', value: 'position: absolute; width: 0; height: 0' }], childNodes: kept }] : []
})

/** `html` is the page of the draft, and only what it writes in its parts comes from there: its own styles do not go out with a part. */
export function sheetOf({ html, lang, css, parts: texts, assets }: Sheet): Kit {
  const written = pageOf(html), { rows, over } = rowsOf(written, texts), marks = marksIn(written), page = pageOf(''), body = bodyOf(page)
  const cells = rows.flatMap((_, row) => SEATS.map((seat): Cell => ({ row, seat }))), names = cells.map(({ row, seat }) => markOf(rows[row]!, seat))
  const marksOf = new Map<Tree.ChildNode, ReadonlyMap<number, string>>()
  for (const [i, { row }] of cells.entries()) {
    const { node, at } = rows[row]!, name = names[i]!, { startOffset: from = 0, endOffset: to = 0 } = node.sourceCodeLocation ?? {}, cell = inCell(node)
    const given = at === undefined ? [] : [...marks].filter(([where]) => where > from && where < to)
    marksOf.set(cell, new Map<number, string>([[from, name], ...given.map(([where, mark]): [number, string] => [where, `${mark}@${name}`])]))
    body.childNodes.push(cell)
  }
  const { told: parts, styles } = expand(body, cell => marksOf.get(cell) ?? new Map(), texts)
  for (const [i, cell] of body.childNodes.entries()) if (isElement(cell)) setApart(cell, names[i]!)
  body.childNodes.unshift(...shapesIn(written, marks))
  for (const { style } of styles) for (const node of style.childNodes) if (isText(node)) node.value = byBeginning(atDesk(node.value))
  const { stilled } = furnish(page, { lang, css: atDesk(css) + CELLS }, styles), misplaced = misplacedIn(page), vain = vainIn(page, parts.used)
  const missing = picture(page, name => (assets.has(name) ? PICTURES + name : undefined)), brings = new Map([...assets].map(([name, asset]) => [PICTURES + name, asset]))
  return { rows, over, cells, texts, brings, parts, misplaced, vain, stilled, missing, drawn: markupOf(page) }
}
