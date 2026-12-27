// sheet.html: the page as its author wrote it, which opens by itself. It is put
// together as a drawing is, but what the engine adds lies in files beside it. An
// element gives way there to what its part draws, as in a drawing, so that the
// styles of the page (`ul > li`, `:first-child`) mean the same.
import { begin, bodyOf, picture } from '../compose.ts'
import { expand, type Part } from '../expand.ts'
import { still, type Stilled } from '../still.ts'
import { attributeOf, element, isComment, isElement, pageOf, partOf, written } from '../tree.ts'
import { GIVES_WAY } from './components/element.ts'
import { asksIn, type Components } from './components/part.ts'

export const SHEET = 'sheet.html'

/** Not every browser takes the files beside a page on a disk for its own, so their scheme names them too. */
export const BESIDE = "file: 'self'"
/** The rule of page.html, with these files let in. What was refused to the drawing is not loaded here either. */
const RULE = `default-src 'none'; script-src ${BESIDE}; style-src ${BESIDE} 'unsafe-inline'; img-src ${BESIDE} data:; font-src ${BESIDE} data:; media-src data:; base-uri 'none'; form-action 'none'`

export interface Stands {
  readonly sheet: string
  readonly lang: string
  readonly parts: readonly Part[]
  readonly components: Components
  /** The style sheets that it stands on, in the order of a drawing: the foundation, then the parts. */
  readonly styles: readonly string[]
  readonly scripts: readonly string[]
  readonly address: (picture: string) => string | undefined
}

/** A part to be written out, without what its author says of it, which stands in its own file. Its outermost elements say which slot of an element around them they go to, as its place does. */
function handing({ name, html }: Part): Part {
  const tree = partOf(html)
  tree.childNodes = tree.childNodes.filter(n => !isComment(n))
  for (const node of tree.childNodes) if (isElement(node) && attributeOf(node, 'slot') === undefined) node.attrs.push({ name: 'slot', value: '{slot}' })
  return { name, html: written(tree) }
}

/** Gives the page, and what is left out of it. */
export function sheetFile({ sheet, lang, parts, components, styles, scripts, address }: Stands): { readonly page: string; readonly stilled: Stilled } {
  const page = pageOf(sheet)
  // Nothing has a mark here, so nothing is marked.
  expand(bodyOf(page), () => new Map(), parts.filter(p => !components.get(p.name)?.element).map(handing))
  const stilled = still(page, asksIn(components))
  picture(page, address)
  begin(page, lang, [
    element('meta', { 'http-equiv': 'Content-Security-Policy', content: RULE }),
    ...styles.map(href => element('link', { rel: 'stylesheet', href })), ...scripts.map(src => element('script', { src, defer: '', [GIVES_WAY]: '' })),
  ])
  return { page: `<!doctype html>\n${written(page)}\n`, stilled }
}
