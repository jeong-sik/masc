// Puts a page together: the values of its foundation, the fonts and pictures
// it carries, the parts it is built from, and the markup its author wrote. All
// of it is one tree, and what is drawn is what leaves.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { type Expanded, expand, GIVEN, MARK, marksIn, OURS, type Part } from './expand.ts'
import { type Level, type Levelled, levelled } from './level.ts'
import { attributeOf, element, isElement, isText, nodesOf, pageOf, text, written } from './tree.ts'

export interface Asset { readonly name: string; readonly type: string; readonly data: Buffer }
export interface Cut {
  readonly family: string
  /** One weight, or the lightest and the heaviest of a font that varies. */
  readonly weight: string
  readonly italic: boolean
  readonly stretch: string | undefined
  readonly level: Level | undefined
  readonly data: Buffer
}

export interface Sheet {
  readonly html: string
  readonly lang: string
  readonly css: string
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
}

/** An element that stands where markup cannot put it, such as a div in a paragraph. */
export interface Misplaced { readonly at: string; readonly tag: string; readonly holder: Holder | undefined }
interface Holder { readonly at: string; readonly tag: string }

export interface Composed {
  /** The page to draw. Its elements carry their marks, and its fonts are brought when it is known which words they set. */
  readonly drawn: string
  /** The same page as it leaves, with these rules for its fonts, and sealed. */
  readonly leaving: (fonts: string) => string
  readonly parts: Expanded
  readonly misplaced: readonly Misplaced[]
  /** What would run elsewhere and was left out. */
  readonly stilled: readonly string[]
  /** The names of pictures that it asks for and does not have. */
  readonly missing: readonly string[]
}

const dataUrl = (type: string, data: Buffer) => `data:${type};base64,${data.toString('base64')}`

const percent = (n: number) => `${Math.round(n * 1000) / 10}%`
const even = ({ scale, above, below }: Levelled) => ` size-adjust: ${percent(scale)}; ascent-override: ${percent(above)}; descent-override: ${percent(below)}; line-gap-override: 0%;`

/** The rule of a font that a page carries, levelled with the others. */
export function face({ family, weight, italic, stretch, level, data }: Cut, packed?: Buffer): string {
  const src = packed ? `url(${dataUrl('font/woff2', packed)}) format("woff2")` : `url(${dataUrl('font/ttf', data)}) format("truetype")`
  return `@font-face { font-family: "${family}"; font-weight: ${weight}; font-style: ${italic ? 'italic' : 'normal'};${stretch ? ` font-stretch: ${stretch};` : ''}${level ? even(levelled(level)) : ''} src: ${src}; }`
}

const isStyles = (node: Tree.Node): node is Tree.TextNode => isText(node) && !!node.parentNode && isElement(node.parentNode) && node.parentNode.tagName === 'style'

// They run, or hold what a script would draw.
const RUNNING = new Set(['script', 'noscript', 'template'])
// They only call at other places ahead of time.
const AHEAD = /\b(?:preconnect|dns-prefetch|prefetch|preload|modulepreload|prerender)\b/i
/** Whoever opens the page that leaves sees what was drawn: nothing runs there, and nothing comes from outside. */
const SEALED = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'"
export const ADDRESSES: ReadonlySet<string> = new Set(['href', 'src', 'action', 'formaction', 'data'])
/** An address that runs. A browser passes over the unseen letters before it. */
export const RUNS = /^[\0- ]*javascript:/i
const FONT_SERVICE = /^\s*(?:https?:)?\/\/fonts\.(?:googleapis|gstatic)\.com\b/i
// An address of the service has semicolons in it, so the rule ends after its quotes.
const FONT_IMPORT = /@import\s+(?:url\(\s*)?(?:"(?:https?:)?\/\/fonts\.googleapis\.com[^"]*"|'(?:https?:)?\/\/fonts\.googleapis\.com[^']*'|(?:https?:)?\/\/fonts\.googleapis\.com[^)\s]*)\s*\)?[^;]*;\s*/gi

/**
 * Takes out what runs, also in the frames that are written out in it, and tells it. Says nothing of what draws nothing: the page has its letters in it and is written in UTF-8.
 * Where parts stand as elements, an attribute that one of them `asks` for is a word for it, whatever its name is.
 */
export function still(root: Tree.ParentNode, asks: (element: Tree.Element, attribute: string) => boolean = () => false): string[] {
  const out: string[] = []
  const stays = (node: Tree.ChildNode): boolean => {
    if (!isElement(node)) return true
    const { tagName: name } = node, rule = name === 'meta' ? attributeOf(node, 'http-equiv')?.toLowerCase() : undefined
    const runs = RUNNING.has(name) ? name : rule === 'refresh' || rule === 'content-security-policy' ? `meta ${rule}` : undefined
    if (runs) out.push(runs)
    return !runs && rule !== 'content-type' && !(name === 'meta' && attributeOf(node, 'charset') !== undefined) &&
      !(name === 'link' && (FONT_SERVICE.test(attributeOf(node, 'href') ?? '') || AHEAD.test(attributeOf(node, 'rel') ?? '')))
  }
  for (const node of nodesOf(root)) {
    if ('childNodes' in node) node.childNodes = node.childNodes.filter(stays)
    if (isStyles(node)) node.value = node.value.replace(FONT_IMPORT, '')
    if (!isElement(node)) continue
    const at = attributeOf(node, MARK) ?? node.tagName
    node.attrs = node.attrs.filter(({ name, value }) => {
      const runs = !asks(node, name) && (/^on[a-z]+$/.test(name) || (ADDRESSES.has(name) && RUNS.test(value.replace(/[\t\n\r]/g, ''))))
      if (runs) out.push(`${name} of ${at}`)
      return !runs
    }).map(one => {
      if (one.name !== 'srcdoc' || asks(node, one.name)) return one
      const frame = pageOf(one.value), inside = still(frame)
      out.push(...inside.map(what => `${what} in ${at}`))
      return inside.length ? { ...one, value: written(frame) } : one
    })
  }
  return [...Map.groupBy(out, what => what)].map(([what, { length }]) => (length > 1 ? `${length}x ${what}` : what))
}

/** What holds each marked element, by its mark. */
function holdersIn(page: Tree.Document) {
  const found = new Map<string, { readonly tag: string; readonly holder: Holder | undefined }>(), left: { readonly node: Tree.Node; readonly holder: Holder | undefined }[] = [{ node: page, holder: undefined }]
  for (let next = left.pop(); next; next = left.pop()) {
    const { node } = next, at = isElement(node) ? attributeOf(node, MARK) : undefined
    let { holder } = next
    if (at !== undefined && isElement(node) && !found.has(at)) { found.set(at, { tag: node.tagName, holder }); holder = { at, tag: node.tagName } }
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push({ node: node.childNodes[i]!, holder })
  }
  return found
}

/** What a browser takes out of the element that holds it. What follows the first one there goes with it, and so does what is inside it. */
function misplacedIn(page: Tree.Document): Misplaced[] {
  const read = holdersIn(pageOf(written(page))), all = [...holdersIn(page)].map(([at, one]) => ({ at, ...one }))
  const out = all.filter(({ at, tag, holder }) => { const now = read.get(at); return now?.tag !== tag || now.holder?.at !== holder?.at }), gone = new Set(out.map(o => o.at))
  return [...Map.groupBy(out.filter(({ holder }) => !holder || !gone.has(holder.at)), o => o.holder?.at).values()].map(([first]) => first!)
}

export const ASSET = /asset:([\w-][\w./-]*)/g
/** The names of the assets that a text asks for. */
export const assetsIn = (source: string): string[] => [...new Set([...source.matchAll(ASSET)].map(m => m[1]!))]

/** Puts an address where a picture is asked for. Gives the names of those that have none. */
export function picture(root: Tree.ParentNode, address: (name: string) => string | undefined): string[] {
  const missing = new Set<string>()
  const filled = (source: string) => source.replace(ASSET, (whole, name: string) => { const at = address(name); if (at === undefined) missing.add(name); return at ?? whole })
  for (const node of nodesOf(root)) {
    if (isElement(node)) node.attrs = node.attrs.map(a => (a.name === GIVEN ? a : { ...a, value: filled(a.value) }))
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
  // masc lays its own foundation under a page that it shows, unless the page says that it has one.
  root.attrs = [...(attributeOf(root, 'lang') === undefined ? [{ name: 'lang', value: lang }] : []), ...root.attrs, { name: 'data-masc-foundation', value: 'off' }]
  page.childNodes = page.childNodes.filter(n => n.nodeName !== '#documentType')
}

/** A whole page to draw, and to give away. In its head the foundation comes first, then the parts, then what the author wrote, which wins. */
export function compose({ html, lang, css, parts, assets }: Sheet): Composed {
  const page = pageOf(html), head = headOf(page), { told, styles } = expand(bodyOf(page), marksIn(page), parts)
  head.childNodes.unshift(...onLines(styles.map(({ part, style }) => ({ ...style, attrs: [...style.attrs, { name: 'data-part-style', value: part }] }))))
  const stilled = still(page), fonts = element('style', { 'data-from': 'fonts' })
  begin(page, lang, [element('style', { 'data-from': 'foundation' }, `\n${css}`), fonts])

  const misplaced = misplacedIn(page), missing = picture(page, name => { const a = assets.get(name); return a && dataUrl(a.type, a.data) }), markup = () => `<!doctype html>\n${written(page)}\n`, drawn = markup()
  for (const node of nodesOf(page)) if (isElement(node)) node.attrs = node.attrs.filter(a => !a.name.startsWith(OURS))
  // While it is drawn, what it asks for is refused one by one, so that its author can hear of it.
  head.childNodes.unshift(...onLines([element('meta', { 'http-equiv': 'Content-Security-Policy', content: SEALED })]))
  return { drawn, leaving: rules => { fonts.childNodes = element('style', {}, rules).childNodes; return markup() }, parts: told, misplaced, stilled, missing }
}
