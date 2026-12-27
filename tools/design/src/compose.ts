// Puts a page together: the values of its foundation, the fonts and pictures
// it carries, the parts it is built from, and the markup its author wrote. All
// of it is one tree, and what is drawn is what leaves.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { type Expanded, expand, MARK, marksIn, OURS, type Part } from './expand.ts'
import { type Lead, leadsIn, opened } from './leads.ts'
import { type Level, type Levelled, levelled } from './level.ts'
import { keepOnly, numbersOf } from './pages.ts'
import { still } from './still.ts'
import { attributeOf, element, isElement, isPlain, isStyles, nodesOf, pageOf, text, written } from './tree.ts'
import { type Vain, vainIn } from './vain.ts'

export interface Asset { readonly name: string; readonly type: string; readonly data: Buffer }
export interface Cut {
  readonly family: string
  /** One weight, or the lightest and the heaviest of a font that varies. */
  readonly weight: string
  readonly italic: boolean
  readonly stretch: string | undefined
  readonly level: Level | undefined
  readonly data: Buffer
  /** Underlying font payload format. Defaults to 'ttf' (TrueType SFNT). */
  readonly format?: 'ttf' | 'otf' | 'woff2'
}

export interface Sheet {
  readonly html: string
  readonly lang: string
  readonly css: string
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  /** The one to put together, of a sheet that has several. Without it, all that the text holds stands there. */
  readonly page?: { readonly name: string; readonly among: readonly string[] } | undefined
}

/** An element that stands where markup cannot put it, such as a div in a paragraph. */
export interface Misplaced { readonly at: string; readonly tag: string; readonly holder: Holder | undefined }
interface Holder { readonly at: string; readonly tag: string }

export interface Composed {
  /** What was written for it: the text of the sheet without its other pages. */
  readonly source: string
  /** The page to draw. Its elements carry their marks, and its fonts are brought when it is known which words they set. */
  readonly drawn: string
  /** The same page as it leaves, with these rules for its fonts, and sealed. */
  readonly leaving: (fonts: string) => string
  readonly parts: Expanded
  readonly misplaced: readonly Misplaced[]
  readonly vain: readonly Vain[]
  /** What would run elsewhere and was left out. */
  readonly stilled: readonly string[]
  /** The addresses that it would fetch something from by itself. They were left out too. */
  readonly outside: readonly string[]
  /** The names of pictures that it asks for and does not have. */
  readonly missing: readonly string[]
  /** What leads from one page of several to another. */
  readonly leads: readonly Lead[]
}

const dataUrl = (type: string, data: Buffer) => `data:${type};base64,${data.toString('base64')}`

const percent = (n: number) => `${Math.round(n * 1000) / 10}%`
const even = ({ scale, above, below }: Levelled) => ` size-adjust: ${percent(scale)}; ascent-override: ${percent(above)}; descent-override: ${percent(below)}; line-gap-override: 0%;`

/** The rule of a font that a page carries, levelled with the others. */
export function face({ family, weight, italic, stretch, level, data, format }: Cut, packed?: Buffer): string {
  const src = format === 'woff2'
    ? `url(${dataUrl('font/woff2', data)}) format("woff2")`
    : packed
      ? `url(${dataUrl('font/woff2', packed)}) format("woff2")`
      : format === 'otf'
        ? `url(${dataUrl('font/otf', data)}) format("opentype")`
        : `url(${dataUrl('font/ttf', data)}) format("truetype")`
  return `@font-face { font-family: "${family}"; font-weight: ${weight}; font-style: ${italic ? 'italic' : 'normal'};${stretch ? ` font-stretch: ${stretch};` : ''}${level ? even(levelled(level)) : ''} src: ${src}; }`
}

/** Whoever opens the page that leaves sees what was drawn: nothing runs there, and nothing comes from outside. */
const SEALED = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'"

interface Marked extends Holder { readonly key: string; readonly holder: Marked | undefined }
/** The marked elements, and what holds each. The outermost ones of a part have one mark, so they are told apart by their tags, and then by their order. */
function markedIn(page: Tree.Document): ReadonlyMap<string, Marked> {
  const found = new Map<string, Marked>(), times = new Map<string, number>(), left: { readonly node: Tree.Node; readonly holder: Marked | undefined }[] = [{ node: page, holder: undefined }]
  for (let next = left.pop(); next; next = left.pop()) {
    const { node } = next, at = isElement(node) ? attributeOf(node, MARK) : undefined
    let { holder } = next
    if (at !== undefined && isElement(node)) {
      const tag = node.tagName, one = `${at} ${tag}`, before = times.get(one) ?? 0, key = `${one} ${before}`
      times.set(one, before + 1)
      found.set(key, holder = { key, at, tag, holder })
    }
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push({ node: node.childNodes[i]!, holder })
  }
  return found
}

/** What a browser takes out of the element that holds it. What follows the first one there goes with it, and so does what is inside it. */
function misplacedIn(page: Tree.Document): Misplaced[] {
  const read = markedIn(pageOf(written(page))), out = [...markedIn(page).values()].filter(({ key, holder }) => { const now = read.get(key); return !now || now.holder?.key !== holder?.key }), gone = new Set(out.map(o => o.key))
  const plain = ({ at, tag }: Marked): Holder => ({ at, tag })
  return [...Map.groupBy(out.filter(({ holder }) => !holder || !gone.has(holder.key)), o => o.holder?.key).values()].map(([first]) => ({ ...plain(first!), holder: first!.holder && plain(first!.holder) }))
}

export const ASSET = /asset:([\w-][\w./-]*)/g
/** The names of the assets that a text asks for. */
export const assetsIn = (source: string): string[] => [...new Set([...source.matchAll(ASSET)].map(m => m[1]!))]

/** A text with the address of every picture that it asks for. One that has none stays as it is written. */
export const withPictures = (source: string, address: (name: string) => string | undefined): string => source.replace(ASSET, (whole, name: string) => address(name) ?? whole)

/** Puts an address where a picture is asked for. Gives the names of those that have none. */
export function picture(root: Tree.ParentNode, address: (name: string) => string | undefined): string[] {
  const missing = new Set<string>()
  const filled = (source: string) => withPictures(source, name => { const at = address(name); if (at === undefined) missing.add(name); return at })
  for (const node of nodesOf(root)) {
    if (isElement(node)) node.attrs = node.attrs.map(a => (a.name.startsWith(OURS) ? a : { ...a, value: filled(a.value) }))
    if (isStyles(node)) node.value = filled(node.value)
  }
  return [...missing]
}

const childOf = (parent: Tree.ParentNode, name: string) => parent.childNodes.find((c): c is Tree.Element => c.nodeName === name)
const onLines = (all: readonly Tree.Element[]) => all.flatMap(one => [text('\n'), one])
const headOf = (page: Tree.Document) => childOf(childOf(page, 'html')!, 'head')!
/** What holds all that is drawn of a page. */
export function bodyOf(page: Tree.Document): Tree.Element { const root = childOf(page, 'html')!; return childOf(root, 'body') ?? childOf(root, 'frameset')! }

/** Begins a page with what every page needs, and then with these. What its author wrote in its head comes after them. */
export function begin(page: Tree.Document, lang: string, first: readonly Tree.Element[]): void {
  const root = childOf(page, 'html')!, head = headOf(page), sized = head.childNodes.some(n => isElement(n) && n.tagName === 'meta' && attributeOf(n, 'name') === 'viewport')
  head.childNodes.unshift(...onLines([element('meta', { charset: 'utf-8' }), ...(sized ? [] : [element('meta', { name: 'viewport', content: 'width=device-width, initial-scale=1' })]), ...first]))
  root.attrs = [...(attributeOf(root, 'lang') === undefined ? [{ name: 'lang', value: lang }] : []), ...root.attrs]
  page.childNodes = page.childNodes.filter(n => n.nodeName !== '#documentType')
}

/** What a page of several is called is written in it. Nobody sees that among its words, and a browser goes by the first title that it finds, so in the head it takes the place of one for all pages. */
function entitle(page: Tree.Document): void {
  const head = headOf(page), own = [...nodesOf(bodyOf(page))].find((node): node is Tree.Element => isPlain(node) && node.tagName === 'title')
  if (!own?.parentNode) return
  own.parentNode.childNodes = own.parentNode.childNodes.filter(node => node !== own)
  head.childNodes = [...head.childNodes.filter(node => node.nodeName !== 'title'), ...onLines([own])]
  own.parentNode = head
}

/** A whole page to draw, and to give away. In its head the foundation comes first, then the parts, then what the author wrote, which wins. */
export function compose({ html, lang, css, parts, assets, page: only }: Sheet): Composed {
  const page = pageOf(html), head = headOf(page), marks = marksIn(page), source = only ? keepOnly(page, html, only.name, marks) : html
  const { told, styles } = expand(bodyOf(page), marks, parts), numbers = only ? `${numbersOf(only.name, only.among)}\n` : ''
  head.childNodes.unshift(...onLines(styles.map(({ part, style }) => ({ ...style, attrs: [...style.attrs, { name: 'data-part-style', value: part }] }))))
  const { runs: stilled, fetched: outside } = still(page), fonts = element('style', { 'data-from': 'fonts' })
  const leads = only ? leadsIn(page, only.among) : []
  if (only) { opened(page, only.name, only.among); entitle(page) }
  begin(page, lang, [element('style', { 'data-from': 'foundation' }, `\n${css}${numbers}`), fonts])
  // masc lays its own foundation under a page that it shows, unless the page says that it has one.
  childOf(page, 'html')!.attrs.push({ name: 'data-masc-foundation', value: 'off' })

  const misplaced = misplacedIn(page), vain = vainIn(page, told.used), missing = picture(page, name => { const a = assets.get(name); return a && dataUrl(a.type, a.data) }), markup = () => `<!doctype html>\n${written(page)}\n`, drawn = markup()
  for (const node of nodesOf(page)) if (isElement(node)) node.attrs = node.attrs.filter(a => !a.name.startsWith(OURS))
  // While it is drawn, what it still asks for is refused one by one, so that its author can hear of it.
  head.childNodes.unshift(...onLines([element('meta', { 'http-equiv': 'Content-Security-Policy', content: SEALED })]))
  return { source, drawn, leaving: rules => { fonts.childNodes = element('style', {}, rules).childNodes; return markup() }, parts: told, misplaced, vain, stilled, outside, missing, leads }
}
