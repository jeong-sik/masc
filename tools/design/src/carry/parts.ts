// parts.html: the parts beside each other at rest, to be pressed and typed into.
// It opens by itself and runs nothing, so a browser does all that happens there.
// What nobody can bring about with a hand stands below: a part that cannot be
// used, and one that holds a wrong value.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { type Asset, bodyOf, dataUrl, furnish, markupOf, picture, seal } from '../compose.ts'
import { expand, type Part } from '../expand.ts'
import { called, type Seat } from '../parts/layout.ts'
import { CELL, inCell, rowsOf } from '../parts/rows.ts'
import { byBeginning, endOf, idsIn, markOf, setApart, shapesIn } from '../parts/sheet.ts'
import type { Spot } from '../remember.ts'
import { attributeOf, element, isElement, isText, nodesOf, pageOf } from '../tree.ts'
import { handedOn, stylesOf } from './fonts.ts'
import { BESIDE } from './sheet.ts'

export const PARTS = 'parts.html'

/** From a part at rest a hand reaches all other states. */
const SHOWN: readonly Seat[] = ['rest', 'disabled', 'wrong']

/** No page has elements of these names, so no style of a part speaks of them. */
const ROW = 'design_row', LOOK = `
body { padding: 24px }
design_part, design_state, [data-opens] { all: initial; display: block; color: inherit; font: 12px/16px system-ui, sans-serif }
design_part { margin-top: 48px; font: 600 14px/20px system-ui, sans-serif }
${ROW} { display: flex; flex-wrap: wrap; align-items: flex-start; gap: 24px 16px; margin: 12px 0 24px }
${CELL} { display: block; max-width: 100%; contain: layout style; anchor-scope: all; list-style: none }
[data-opens] { cursor: pointer; text-decoration: underline }
[data-opens]:focus-visible { outline: 2px solid; outline-offset: 2px }
`
/** A browser finds a value wrong after somebody has typed it. Here one is wrong because that is written on it. */
const asSaid = (css: string): string => css.replace(/:(?:user-)?invalid(?![\w-])/g, ':is($&, [aria-invalid="true"])')

const CHOSEN: ReadonlySet<string> = new Set(['checkbox', 'radio', 'switch', 'tab', 'option', 'menuitemcheckbox', 'menuitemradio'])
const TYPED: ReadonlySet<string> = new Set(['textbox', 'combobox', 'spinbutton', 'radiogroup'])
const NEVER_WRONG: ReadonlySet<string> = new Set(['radio', 'range', 'color', 'submit', 'button', 'reset', 'image', 'hidden'])

const elementsIn = (root: Tree.ParentNode): Tree.Element[] => [...nodesOf(root)].filter(isElement)
const set = (e: Tree.Element, name: string, value: string): void => { e.attrs = [...e.attrs.filter(a => a.name !== name), { name, value }] }
/** Writes a state on all that can be in it, as `hold.ts` brings it about for a drawing. */
function bring(cell: Tree.Element, seat: Seat): void {
  for (const e of elementsIn(cell)) {
    const tag = e.tagName, role = attributeOf(e, 'role') ?? '', isField = tag === 'select' || tag === 'textarea' || tag === 'input'
    if (seat === 'disabled') {
      if (isField || tag === 'button') set(e, 'disabled', '')
      else if (role === 'button' || CHOSEN.has(role)) set(e, 'aria-disabled', 'true')
    } else if (seat === 'wrong' && (isField ? !NEVER_WRONG.has(attributeOf(e, 'type') ?? '') : TYPED.has(role)) && attributeOf(e, 'disabled') === undefined) set(e, 'aria-invalid', 'true')
  }
}

/** Buttons for what nothing in this file opens, since something else on the page does that, or a script of the site. A button within a thing only shuts it. */
function openersIn(cell: Tree.Element, end: string, all: readonly Tree.Element[], lang: string): Tree.Element[] {
  const names = (b: Tree.Element, id: string) => attributeOf(b, 'popovertarget') === id || attributeOf(b, 'commandfor') === id
  return elementsIn(cell).flatMap((e, i) => {
    const isPopover = attributeOf(e, 'popover') !== undefined, id = attributeOf(e, 'id') ?? `opens-${i}${end}`
    if (!isPopover && (e.tagName !== 'dialog' || attributeOf(e, 'open') !== undefined)) return []
    const within = new Set(elementsIn(e))
    if (all.some(b => names(b, id) && !within.has(b))) return []
    set(e, 'id', id)
    return element('button', { type: 'button', 'data-opens': '', ...(isPopover ? { popovertarget: id } : { commandfor: id, command: 'show-modal' }) }, called('open', lang))
  })
}

/** As wide as it was drawn. What is fixed to the window stands in its cell too, and gives that no height. */
const sized = (use: Tree.Element, { width, height }: Spot): Tree.Element => ({ ...inCell(use), attrs: [{ name: 'style', value: `width: ${width}px; min-height: ${height}px` }] })

export interface Shows {
  /** The page as its author wrote it, which says in what kinds the parts come. Empty where there is none. */
  readonly sheet: string
  readonly lang: string
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  /** As the engine drew it, with the foundation and the letters of its fonts inside. */
  readonly page: string
  /** The rules of the whole fonts, which lie beside this file. */
  readonly whole: readonly string[]
  /** The cells of the sheet that was drawn, by their marks. */
  readonly spots: Readonly<Record<string, Spot>>
}

export function partsFile(title: string, { sheet, lang, parts, assets, page: drawn, whole, spots }: Shows): string {
  const written = pageOf(sheet), page = pageOf(`<html data-masc-foundation="off"><title>${title}</title>`), body = bodyOf(page), cells: { readonly name: string; readonly seat: Seat }[] = []
  for (const [part, rows] of Map.groupBy(rowsOf(written, parts).rows, row => row.part)) {
    body.childNodes.push(element('design_part', { role: 'heading', 'aria-level': '2' }, part))
    for (const seat of SHOWN) {
      const here = rows.flatMap(row => { const name = markOf(row, seat), spot = spots[name]; return spot ? [{ name, spot, node: row.node }] : [] })
      if (!here.length) continue
      if (seat !== 'rest') body.childNodes.push(element('design_state', {}, called(seat, lang)))
      cells.push(...here.map(({ name }) => ({ name, seat })))
      body.childNodes.push({ ...element(ROW, {}), childNodes: here.map(({ node, spot }) => sized(node, spot)) })
    }
  }
  const { styles } = expand(body, () => new Map(), parts), all = elementsIn(body).filter(e => e.tagName === CELL).map((cell, i) => ({ cell, ...cells[i]! }))
  // On the page one part can open another, or name it. Here it finds the one at rest.
  const others = new Map(all.flatMap(({ cell, name, seat }) => (seat === 'rest' ? [...idsIn(cell)].map(id => [id, id + endOf(name)] as const) : [])))
  for (const { cell, name, seat } of all) { setApart(cell, name, others); bring(cell, seat) }
  const there = elementsIn(body), openers = new Map<Tree.ChildNode, readonly Tree.Element[]>()
  for (const { cell, name, seat } of all) if (seat === 'rest') openers.set(cell, openersIn(cell, endOf(name), there, lang))
  for (const e of there) if (e.tagName === ROW) e.childNodes = e.childNodes.flatMap(node => [...openers.get(node) ?? [], node])
  body.childNodes.unshift(...shapesIn(written, new Map()))
  for (const { style } of styles) for (const node of style.childNodes) if (isText(node)) node.value = asSaid(byBeginning(node.value))
  const { fonts } = furnish(page, { lang, css: stylesOf(drawn, 'foundation') + LOOK }, styles)
  // Of two rules for one font a browser asks the last one first. The others are for letters that somebody types, and it goes without them where the file stands alone.
  fonts.childNodes = element('style', {}, [...whole, stylesOf(drawn, 'fonts')].join('\n')).childNodes
  picture(page, name => { const a = assets.get(name); return a && dataUrl(a.type, a.data) })
  seal(page, `data: ${BESIDE}`)
  return handedOn(markupOf(page))
}
