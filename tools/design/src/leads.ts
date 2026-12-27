// Where the links and the forms of a page lead. A page is called by its file,
// such as menu.html, so that an address is the same in the text, in the
// picture and in the files that leave.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { listed, piece } from './difference/say.ts'
import { MARK } from './expand.ts'
import { few } from './few.ts'
import { pageIn } from './page-name.ts'
import { thereAre } from './pages.ts'
import { attributeOf, isElement, nodesOf } from './tree.ts'

type To = { readonly page: string } | {
  /** It was meant to lead to a page and leads to none. What its author can do about that. */
  readonly instead: string
}
/** A link or a form that leads to a page, or was meant to. */
export type Lead = { readonly at: string; readonly by: 'link' | 'form'; readonly address: string } & To

const LINK = 'href'
/** A link has it that leads to where somebody is. */
export const OPEN = 'aria-current'
/** The attributes that name where to go. */
const LEADS = [LINK, 'action', 'formaction']
/** `https:`, `tel:` and whatever else is no file beside this one. */
const ELSEWHERE = /^(?:[a-z][a-z\d+.-]*:|\/\/)/i
/** A file that is no page, such as menu.pdf. */
const OTHER_FILE = /\.(?!html?$)[^./]+$/i
/** Of an address that is told. */
const MOST_SAID = 60

/** Nothing for an address that was never meant for a page. A form has no other use here. */
function whereTo(address: string, isLink: boolean, pages: readonly string[], hasPlace: (id: string) => boolean): To | undefined {
  const [, path = '', place = ''] = /^([^?#]*)[^#]*#?(.*)$/s.exec(address) ?? [], write = (page: string): To => ({ instead: `write ${page}.html` })
  if (ELSEWHERE.test(path)) return isLink ? undefined : { instead: `a form can lead to ${listed(pages)}` }
  if (!path) return pages.includes(place) && !hasPlace(place) ? write(place) : undefined
  // Whoever thinks of a site calls its first page so.
  if (/^[./]+$/.test(path)) return write(pages[0]!)
  const file = path.replace(/^(?:\.\/)+/, ''), [, name = ''] = /([^/]*?)(?:\.html?)?\/*$/i.exec(file) ?? [], page = pages.find(one => one === name.toLowerCase())
  if (page !== undefined) return file === `${page}.html` ? { page } : write(page)
  return isLink && OTHER_FILE.test(file) ? undefined : { instead: thereAre(pages) }
}

function markOf(element: Tree.Element): string {
  // Only what stands in a drawing has none of its own.
  for (let at: Tree.ParentNode | null = element; at && isElement(at); at = at.parentNode) { const mark = attributeOf(at, MARK); if (mark !== undefined) return mark }
  return 'the page itself'
}

interface Way extends Pick<Lead, 'by' | 'address'> { readonly element: Tree.Element; readonly to: To }
function waysIn(root: Tree.ParentNode, pages: readonly string[]): Way[] {
  const elements = [...nodesOf(root)].filter(isElement), ids = new Set(elements.flatMap(e => attributeOf(e, 'id') ?? []))
  return elements.flatMap(element => LEADS.flatMap((attribute): Way[] => {
    const isLink = attribute === LINK, address = attributeOf(element, attribute)?.trim()
    // The other elements with such an address, as one in the head, only name something.
    if (address === undefined || (isLink && element.tagName !== 'a' && element.tagName !== 'area')) return []
    const to = whereTo(address, isLink, pages, id => ids.has(id))
    return to ? [{ element, by: isLink ? 'link' : 'form', address, to }] : []
  }))
}

/** Reads them off a page with its parts in it. */
export const leadsIn = (root: Tree.ParentNode, pages: readonly string[]): Lead[] =>
  waysIn(root, pages).map(({ element, by, address, to }) => ({ at: markOf(element), by, address: address.length > MOST_SAID ? `${piece(address, 0, MOST_SAID)}…` : address, ...to }))

/** Says of each link to the page `own` that it is the one that is open, as a site does. */
export function opened(root: Tree.ParentNode, own: string, pages: readonly string[]): void {
  for (const { element, by, address, to } of waysIn(root, pages)) if (by === 'link' && 'page' in to && to.page === own && !address.includes('#') && attributeOf(element, OPEN) === undefined) element.attrs.push({ name: OPEN, value: 'page' })
}

/** The other pages that each page leads to, in the order of the text. What stands outside of all pages leads there from every one. */
export type Flow = ReadonlyMap<string, readonly string[]>
export const flowOf = (pages: readonly string[], leads: readonly Lead[]): Flow =>
  new Map(pages.map(name => [name, [...new Set(leads.flatMap(lead => ('page' in lead && lead.page !== name && (pageIn(lead.at) ?? name) === name ? [lead.page] : [])))]]))

/** The pages that nobody comes to from the first one. None where no page leads to another, as in a talk. */
export function unreached(flow: Flow): string[] {
  const [first] = flow.keys(), met = new Set(first === undefined ? [] : [first])
  if (![...flow.values()].some(to => to.length)) return []
  // A set goes on over what is put into it on the way.
  for (const page of met) for (const next of flow.get(page) ?? []) met.add(next)
  return [...flow.keys()].filter(page => !met.has(page))
}

/** More than these are counted. */
const MOST_PAGES = 12
/** Where the pages lead, in one line. What every other page leads to, as by a menu at the top, is said once. Nothing for a talk. */
export function sayFlow(flow: Flow): string | undefined {
  const pages = [...flow.keys()], everywhere = pages.filter(page => pages.length > 2 && [...flow].every(([from, to]) => from === page || to.includes(page)))
  const own = [...flow].flatMap(([from, all]) => { const to = all.filter(page => !everywhere.includes(page)); return to.length ? [`${from} → ${few(to)}`] : [] })
  const said = [...(everywhere.length ? [`every page → ${few(everywhere)}`] : []), ...own.slice(0, MOST_PAGES), ...(own.length > MOST_PAGES ? [`and ${own.length - MOST_PAGES} more pages`] : [])]
  return said.length ? said.join(' · ') : undefined
}
