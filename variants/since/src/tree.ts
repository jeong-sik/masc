// The tree of a source, as a browser reads it. Marks are counted in it, parts
// are put into it, and the page that is drawn is written from it.
import { type DefaultTreeAdapterMap, type DefaultTreeAdapterTypes as Tree, defaultTreeAdapter, html, InsertionMode, Parser, type ParserOptions, serialize, Token } from 'parse5'

const { DOCUMENT_MODE, NS, TAG_ID: TAG } = html
const OPENS = new Set([TAG.HTML, TAG.OPTION, TAG.OPTGROUP, TAG.HR, TAG.INPUT, TAG.KEYGEN, TAG.TEXTAREA, TAG.SELECT, TAG.SCRIPT, TAG.TEMPLATE])
const CLOSES = new Set([TAG.OPTGROUP, TAG.OPTION, TAG.SELECT, TAG.TEMPLATE])
const BETWEEN_CELLS = new Set([InsertionMode.IN_TABLE, InsertionMode.IN_TABLE_BODY, InsertionMode.IN_ROW])

const OPTIONS: ParserOptions<DefaultTreeAdapterMap> = {
  sourceCodeLocationInfo: true,
  // Nothing of a noscript is drawn where scripts can run, and that is where a page goes.
  scriptingEnabled: true,
  // A page is drawn, and leaves, with a doctype. A source without one is read by the same rules.
  treeAdapter: { ...defaultTreeAdapter, getDocumentMode: () => DOCUMENT_MODE.NO_QUIRKS },
}

const CLOSED = new WeakMap<Tree.Element, string>()
/** What closed a part, or a slot in one, that has no end tag: `<td>`, `</p>`, or nothing where the text ended. */
export const closedBy = (element: Tree.Element): string | undefined => CLOSED.get(element)

/**
 * Two things are read otherwise than a browser reads them, both of a part and of
 * a slot in one, which no browser sees: they can stand for the rows of a table,
 * and one that closes itself, as `<day-row/>`, holds nothing.
 */
class Reader extends Parser<DefaultTreeAdapterMap> {
  /** Only a part is read as a fragment. In a page a slot is an element like any other. */
  #goes(tagName: string): boolean { return tagName.includes('-') || (tagName === 'slot' && this.fragmentContext !== null) }
  override _startTagOutsideForeignContent(token: Token.TagToken): void {
    const goes = this.#goes(token.tagName)
    if (goes && BETWEEN_CELLS.has(this.insertionMode)) this._insertElement(token, NS.HTML)
    else this.#anywhere(OPENS.has(token.tagID), () => super._startTagOutsideForeignContent(token))
    const { current } = this.openElements, at = token.location
    if (!goes || !token.selfClosing || !at || current?.sourceCodeLocation?.startOffset !== at.startOffset) return
    this.openElements.pop()
    this.treeAdapter.setNodeSourceCodeLocation(current, { ...at, startTag: at })
  }
  override _endTagOutsideForeignContent(token: Token.TagToken): void {
    this.#anywhere(CLOSES.has(token.tagID), () => super._endTagOutsideForeignContent(token))
  }
  override _setEndLocation(element: Tree.Element, closing: Token.Token): void {
    super._setEndLocation(element, closing)
    const at = element.sourceCodeLocation
    // One that closes itself is closed by the tag that opens it.
    if (!this.#goes(element.tagName) || !at || at.endTag || closing.location?.startOffset === at.startOffset) return
    CLOSED.set(element, 'tagName' in closing ? `<${closing.type === Token.TokenType.END_TAG ? '/' : ''}${closing.tagName}>` : '')
  }
  /**
   * A select holds any element since browsers let its options be drawn. parse5
   * 8.1 has the older rule and leaves the others out without a word, so they
   * are read here as anywhere else in a page.
   */
  #anywhere(ruled: boolean, read: () => void): void {
    const mode = this.insertionMode
    if (ruled || (mode !== InsertionMode.IN_SELECT && mode !== InsertionMode.IN_SELECT_IN_TABLE)) return read()
    this.insertionMode = InsertionMode.IN_BODY
    read()
    if (this.insertionMode === InsertionMode.IN_BODY) this.insertionMode = mode
  }
}

/** The tree of a whole page, or of what goes into the body of one. */
export const pageOf = (source: string): Tree.Document => Reader.parse(source, OPTIONS)

/** The tree of a part. Any element can stand first in it, a row of a table too. */
export function partOf(source: string): Tree.DocumentFragment {
  const reader = Reader.getFragmentParser(null, OPTIONS)
  reader.tokenizer.write(source, true)
  return reader.getFragment()
}

export const isElement = (node: Tree.Node): node is Tree.Element => 'tagName' in node
/** An element of HTML, and not of a drawing or a formula in it. */
export const isPlain = (node: Tree.Node): node is Tree.Element => isElement(node) && node.namespaceURI === NS.HTML
export const isText = (node: Tree.Node): node is Tree.TextNode => node.nodeName === '#text'
export const isComment = (node: Tree.Node): node is Tree.CommentNode => node.nodeName === '#comment'
/** White space as a page has it. A space that does not break is none. */
export const isBlank = (text: string): boolean => !/[^ \t\n\r\f]/.test(text)
/** The text of a style sheet. It is no words, and a brace in it is no hole. */
export const isStyles = (node: Tree.Node): node is Tree.TextNode => isText(node) && !!node.parentNode && isElement(node.parentNode) && node.parentNode.tagName === 'style'
export const attributeOf = (element: Tree.Element, name: string): string | undefined => element.attrs.find(a => a.name === name)?.value

// The second is tried only where white space begins. Tried at each space of a long stretch, it would read the rest of it every time.
const AT_START = /^[ \t\n\r\f]+/, AT_END = /(?<![ \t\n\r\f])[ \t\n\r\f]+$/
/** Elements that draw nothing, whatever a style says of the page. */
const UNDRAWN: ReadonlySet<string> = new Set(['style', 'script', 'template', 'link', 'meta', 'title'])
/** Takes the white space off one end if a line ends in it. These and comments draw nothing, so all that stands before the first thing that is drawn is one space. */
function trimmed(nodes: Tree.ChildNode[], space: RegExp): Tree.ChildNode[] {
  const drawn = nodes.findIndex(n => (isText(n) ? !isBlank(n.value) : isElement(n) && !UNDRAWN.has(n.tagName))), outer = drawn < 0 ? nodes : nodes.slice(0, drawn + 1)
  if (!outer.some(n => isText(n) && space.exec(n.value)?.[0].includes('\n'))) return nodes
  return [...outer.map(n => (isText(n) ? { ...n, value: n.value.replace(space, '') } : n)).filter(n => !isText(n) || n.value), ...nodes.slice(outer.length)]
}
/**
 * What a part puts in its place. The lines that its file is laid out in are not
 * drawn, as in JSX: a word can stand right beside a part, as 은 does after a name
 * in Korean. A space without a line end in it is one that somebody wrote.
 */
export const drawnOf = (part: Tree.DocumentFragment): Tree.ChildNode[] => trimmed(trimmed(part.childNodes, AT_START).toReversed(), AT_END).toReversed()

/** Every node, each before the ones inside it. Some pages nest deeper than a function can call itself. */
export function* nodesOf(root: Tree.Node): Generator<Tree.Node> {
  const left: Tree.Node[] = [root]
  for (let node = left.pop(); node; node = left.pop()) {
    yield node
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push(node.childNodes[i]!)
    if ('content' in node) left.push(node.content)
  }
}

export function element(tagName: string, attributes: Readonly<Record<string, string>>, text?: string): Tree.Element {
  const made = defaultTreeAdapter.createElement(tagName, NS.HTML, Object.entries(attributes).map(([name, value]) => ({ name, value })))
  if (text !== undefined) defaultTreeAdapter.insertText(made, text)
  return made
}
export const text = (value: string): Tree.TextNode => defaultTreeAdapter.createTextNode(value)

const CUT_SHORT = new Set(['pre', 'textarea', 'listing'])

/** The markup of what a node holds. A browser makes the same tree of it again, unless something stands in it where markup cannot put it. */
export function written(root: Tree.ParentNode): string {
  // A new line that comes first in these is not read. One that is in the tree had another before it.
  const after = [...nodesOf(root)].flatMap(node => { const [first] = isPlain(node) && CUT_SHORT.has(node.tagName) ? node.childNodes : []; return first && isText(first) && first.value.startsWith('\n') ? [first] : [] })
  for (const first of after) first.value = `\n${first.value}`
  const markup = serialize(root)
  for (const first of after) first.value = first.value.slice(1)
  return markup
}

const inXml = (text: string) => text.replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)
/** The same by the rules of XML, for a drawing in a file of its own. Its comments are left out. */
export function xmlOf(root: Tree.ParentNode): string {
  let out = ''
  const left: (Tree.ChildNode | string)[] = root.childNodes.toReversed()
  for (let next = left.pop(); next !== undefined; next = left.pop()) {
    if (typeof next === 'string') out += next
    else if (isText(next)) out += inXml(next.value)
    else if (isElement(next)) {
      out += `<${next.tagName}${next.attrs.map(({ prefix, name, value }) => ` ${prefix ? `${prefix}:` : ''}${name}="${inXml(value)}"`).join('')}>`
      left.push(`</${next.tagName}>`)
      for (const child of next.childNodes.toReversed()) left.push(child)
    }
  }
  return out
}
