// The text of a page, as ego lite writes it. One command to each process that
// draws a part of the page gives its elements, their boxes and their text.
// Nothing runs in the page for it. A line is an element, and one that can be
// acted on has a ref and, when only one element answers to it, a locator:
//   button "Close" [ref=12] css:button[aria-label="Close"] [collapsed] "x"
import { type Fields, SdkError } from './errors.ts'

type Send = (method: string, params?: Fields) => Promise<Fields>
/** How to reach the process that draws a frame of another site, and how many milliseconds it has. */
export type Within = <T>(targetId: string, work: (send: Send) => Promise<T>, limit?: number) => Promise<T>
export interface Options { scope?: 'full_page' | 'only_within_viewport' | 'subtree'; root?: number; frameId?: string; includeActionMarks?: boolean; includeStableLocator?: boolean; interactiveOnly?: boolean; maxResultLength?: number }
export interface Ref { refId: number; backendNodeId: number; role: string; name: string; loc?: string; frameId?: string }

const STYLES = ['visibility', 'cursor', 'display', 'overflow-x', 'overflow-y', 'position'] as const
type Style = Record<typeof STYLES[number], string>

// The answer of DOMSnapshot.captureSnapshot: names are places in a table of strings.
interface Rare { index: number[] }
interface RareValue extends Rare { value: number[] }
interface Captured {
  strings: string[]
  documents: {
    documentURL: number; baseURL: number; frameId: number; scrollOffsetX?: number; scrollOffsetY?: number; contentHeight?: number
    nodes: { parentIndex: number[]; nodeType: number[]; nodeName: number[]; nodeValue: number[]; backendNodeId: number[]; attributes: number[][]; shadowRootType?: RareValue
      textValue?: RareValue; inputValue?: RareValue; inputChecked?: Rare; optionSelected?: Rare; contentDocumentIndex?: RareValue; pseudoType?: RareValue; isClickable?: Rare }
    layout: { nodeIndex: number[]; styles: number[][]; bounds: number[][]; text: number[]; scrollRects?: number[][]; clientRects?: number[][] }
  }[]
}

interface Box { x: number; y: number; width: number; height: number }
const over = (one: Box, two: Box): Box => {
  const x = Math.max(one.x, two.x), y = Math.max(one.y, two.y)
  return { x, y, width: Math.min(one.x + one.width, two.x + two.width) - x, height: Math.min(one.y + one.height, two.y + two.height) - y }
}

/** One element, text or document. `box` is where it is drawn, on the page of the top document. */
class Node {
  readonly children: Node[] = []
  parent: Node | undefined
  readonly type: number
  readonly tag: string
  readonly id: number
  readonly value: string
  readonly attributes: Map<string, string>
  readonly page: Page
  box: Box | undefined
  style: Style | undefined
  drawn = ''
  scroll: { up: boolean; down: boolean } | undefined
  typed: string | undefined
  checked = false
  selected = false
  listens = false
  pseudo = false
  closed = false
  frame: Page | undefined
  constructor(page: Page, type: number, tag: string, id: number, value: string, attributes: Map<string, string>) {
    this.page = page; this.type = type; this.tag = tag; this.id = id; this.value = value; this.attributes = attributes
  }
  get(name: string): string | undefined { return this.attributes.get(name) }
  /** The words in it, drawn or not. */
  get words(): string { return this.type === TEXT ? this.value : this.pseudo || WORDLESS.has(this.tag) ? '' : this.children.map(child => child.words).join(' ') }
}
/** One document and its place on the page. */
interface Page { top: Node; frameId: string | undefined; url: string; base: string; labels: Map<string, Node>; ids: Map<string, Node>; height: number; seen: number; from: number }

/** How long a frame of another site may take. One inside it has half of that, so that it alone is left out. */
const FRAME_MS = 4_000

const ELEMENT = 1, TEXT = 3, FRAGMENT = 11
const WORDLESS = new Set(['script', 'style', 'noscript', 'template', 'head'])
const UNSEEN = new Set([...WORDLESS, 'option', 'optgroup', 'datalist'])
/** Boxes that every page or table has. They say nothing. */
const PLAIN = new Set(['html', 'body', 'thead', 'tbody', 'tfoot'])
const clean = (text: string) => text.replace(/[\s\u200b-\u200d\u2060\ufeff]+/gu, ' ').trim()

/** The documents of one process, joined at their frames, with the frames of other processes read from those. */
async function read(send: Send, within: Within, frameId: string | undefined, origin: { x: number; y: number }, limit = FRAME_MS): Promise<Page> {
  const { strings, documents } = await send('DOMSnapshot.captureSnapshot', { computedStyles: [...STYLES], includeDOMRects: true }) as unknown as Captured
  const said = (at: number | undefined) => at === undefined || at < 0 ? '' : strings[at] ?? ''
  const pages: Page[] = [], abroad: Node[] = [], joined: [Node, number][] = []
  for (const [at, { nodes, layout, ...document }] of documents.entries()) {
    const all: Node[] = [], labels = new Map<string, Node>(), ids = new Map<string, Node>()
    const page: Page = { top: undefined as never, frameId: at === 0 ? frameId : said(document.frameId), url: said(document.documentURL), base: said(document.baseURL) || said(document.documentURL), labels, ids,
      height: document.contentHeight ?? 0, seen: 0, from: document.scrollOffsetY ?? 0 }
    for (const [index, type] of nodes.nodeType.entries()) {
      const pairs = nodes.attributes[index] ?? [], attributes = new Map<string, string>()
      for (let pair = 0; pair < pairs.length; pair += 2) attributes.set(said(pairs[pair]).toLowerCase(), said(pairs[pair + 1]))
      const node = new Node(page, type, type === ELEMENT ? said(nodes.nodeName[index]).toLowerCase() : '', nodes.backendNodeId[index] ?? 0, said(nodes.nodeValue[index]), attributes)
      all.push(node)
      const parent = all[nodes.parentIndex[index] ?? -1]
      if (parent) { node.parent = parent; parent.children.push(node) }
      const id = attributes.get('id')
      if (id && !ids.has(id)) ids.set(id, node)
      const labelled = node.tag === 'label' ? attributes.get('for') : undefined
      if (labelled && !labels.has(labelled)) labels.set(labelled, node)
    }
    const [top] = all
    if (top === undefined) throw new SdkError('the page has no document', 'EGO_SNAPSHOT_FAILED')
    page.top = top
    const each = (rare: Rare | undefined, mark: (node: Node, value: number) => void) => { for (const [place, index] of (rare?.index ?? []).entries()) { const node = all[index]; if (node) mark(node, (rare as RareValue).value?.[place] ?? 0) } }
    each(nodes.inputValue, (node, value) => { node.typed = said(value) })
    each(nodes.textValue, (node, value) => { node.typed = said(value) })
    each(nodes.inputChecked, node => { node.checked = true })
    each(nodes.optionSelected, node => { node.selected = true })
    each(nodes.isClickable, node => { node.listens = true })
    each(nodes.pseudoType, node => { node.pseudo = true })
    each(nodes.shadowRootType, (node, value) => { node.closed = said(value) === 'closed' })
    each(nodes.contentDocumentIndex, (node, value) => { joined.push([node, value]) })
    for (const [place, index] of layout.nodeIndex.entries()) {
      const node = all[index], [x = 0, y = 0, width = 0, height = 0] = layout.bounds[place] ?? []
      if (node === undefined) continue
      node.drawn += said(layout.text[place])
      if (node.box) continue
      node.box = { x, y, width, height }
      const styles = layout.styles[place] ?? []
      node.style = Object.fromEntries(STYLES.map((name, at) => [name, said(styles[at])])) as Style
      const [, scrolled = 0, , whole = 0] = layout.scrollRects?.[place] ?? [], [, , , inside = 0] = layout.clientRects?.[place] ?? []
      if (/auto|scroll/.test(node.style['overflow-y']) && whole > inside + 1) node.scroll = { up: scrolled > 1, down: scrolled + inside < whole - 1 }
    }
    abroad.push(...all.filter(node => (node.tag === 'iframe' || node.tag === 'frame') && node.box))
    pages.push(page)
  }
  for (const [node, index] of joined) node.frame = pages[index]
  const [first] = pages
  if (first === undefined) throw new SdkError('the page has no document', 'EGO_SNAPSHOT_FAILED')
  // From the outside in, so that a frame knows where the frame around it lies.
  const move = (node: Node, by: { x: number; y: number }) => {
    if (node.box) node.box = { ...node.box, x: node.box.x + by.x, y: node.box.y + by.y }
    for (const child of node.children) move(child, by)
    if (node.frame && node.box) { node.frame.seen = node.box.height; move(node.frame.top, { x: node.box.x, y: node.box.y - node.frame.from }) }
  }
  move(first.top, origin)
  await Promise.all(abroad.filter(node => node.frame === undefined).map(async node => {
    const { box } = node
    if (box === undefined) return
    try {
      const { node: described } = await send('DOM.describeNode', { backendNodeId: node.id }) as { node?: { frameId?: string } }
      const target = described?.frameId
      if (target === undefined) return
      node.frame = await within(target, async inner => {
        const { layoutViewport: view } = await inner('Page.getLayoutMetrics') as unknown as { layoutViewport: { pageX: number; pageY: number } }
        return read(inner, within, target, { x: box.x - view.pageX, y: box.y - view.pageY }, limit / 2)
      }, limit)
      node.frame.seen = box.height
    } catch { /* A frame that has gone or does not answer is left out. The page around it is still worth reading. */ }
  }))
  return first
}

const INPUTS: Record<string, string> = { checkbox: 'checkbox', radio: 'radio', button: 'button', submit: 'button', reset: 'button', image: 'button', file: 'button', range: 'slider', number: 'spinbutton', search: 'searchbox' }
const TAGS: Record<string, string> = {
  button: 'button', summary: 'button', textarea: 'textbox', iframe: 'iframe', frame: 'iframe', p: 'paragraph', img: 'image', svg: 'image', canvas: 'canvas', video: 'video', audio: 'audio', tr: 'row', td: 'cell', th: 'cell', hr: 'separator',
  ...Object.fromEntries(['h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'nav', 'main', 'footer', 'aside', 'article', 'section', 'form', 'fieldset', 'legend', 'dialog', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'table', 'caption', 'label', 'figure', 'figcaption', 'blockquote', 'pre', 'details'].map(tag => [tag, tag])),
}
const ACTIVE = new Set(['link', 'button', 'checkbox', 'radio', 'textbox', 'searchbox', 'combobox', 'listbox', 'slider', 'spinbutton', 'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'treeitem', 'iframe', 'clickable'])
const FIELDS = new Set(['textbox', 'searchbox', 'combobox', 'listbox', 'slider', 'spinbutton'])
/** The roles whose name is the text in them. */
const NAMED_BY_TEXT = new Set(['link', 'button', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'switch', 'treeitem', 'checkbox', 'radio'])

/** The roles of WAI-ARIA. A browser passes over any other word in the attribute. */
const ROLES = new Set(('alert alertdialog application article banner blockquote button caption cell checkbox code columnheader combobox complementary contentinfo definition deletion dialog directory document emphasis feed figure form generic grid gridcell group '
  + 'heading img image insertion link list listbox listitem log main mark marquee math menu menubar menuitem menuitemcheckbox menuitemradio meter navigation none note option paragraph presentation progressbar radio radiogroup region row rowgroup rowheader '
  + 'scrollbar search searchbox separator slider spinbutton status strong subscript suggestion superscript switch tab table tablist tabpanel term textbox time timer toolbar tooltip tree treegrid treeitem').split(' '))

function roleOf(node: Node): string | undefined {
  const given = (node.get('role') ?? '').toLowerCase().split(/\s+/).find(word => ROLES.has(word))
  if (given && node.tag !== 'iframe') return given === 'none' || given === 'presentation' || given === 'generic' ? undefined : given === 'heading' ? `h${node.get('aria-level') ?? 2}` : given === 'img' ? 'image' : given
  if (node.tag === 'a') return node.attributes.has('href') ? 'link' : undefined
  if (node.tag === 'input') return node.attributes.has('list') ? 'combobox' : INPUTS[node.get('type')?.toLowerCase() ?? ''] ?? 'textbox'
  if (node.tag === 'select') return node.attributes.has('multiple') || Number(node.get('size') ?? 1) > 1 ? 'listbox' : 'combobox'
  const editable = node.get('contenteditable')
  if (editable !== undefined && editable !== 'false') return 'textbox'
  return TAGS[node.tag]
}
const labelOf = (node: Node): Node | undefined => {
  const id = node.get('id'), named = id ? node.page.labels.get(id) : undefined
  for (let up = named ? undefined : node.parent; up; up = up.parent) if (up.tag === 'label') return up
  return named
}
/** The name that a site gave an element, other than by its text. */
function nameOf(node: Node, role: string | undefined): string {
  const others = (node.get('aria-labelledby') ?? '').split(/\s+/).flatMap(id => node.page.ids.get(id)?.words ?? [])
  const given = clean(others.join(' ')) || clean(node.get('aria-label') ?? '')
  if (given) return given
  if (role === 'image') return clean(node.get('alt') ?? '') || clean(node.get('title') ?? '')
  if (role === 'iframe') return clean(node.get('title') ?? '') || clean(node.get('name') ?? '')
  if (node.tag === 'input' && ['submit', 'reset', 'button'].includes(node.get('type')?.toLowerCase() ?? '')) return clean(node.typed ?? node.get('value') ?? '')
  if (['input', 'select', 'textarea'].includes(node.tag)) return clean(labelOf(node)?.words ?? '') || clean(node.get('placeholder') ?? '') || clean(node.get('title') ?? '')
  return role !== undefined && NAMED_BY_TEXT.has(role) && clean(node.words) === '' ? clean(node.get('title') ?? '') : ''
}

/** An element with what it holds, once plain boxes are taken away. */
interface Item { node: Node | undefined; role: string; name: string; text: string; marks: string[]; url: string | undefined; box: Box | undefined; clip: Box | undefined; block: boolean; children: Item[] }
const words = (node: Node, text: string, clip: Box | undefined): Item => ({ node: undefined, role: '', name: '', text, marks: [], url: undefined, box: node.box, clip, block: false, children: [] })

/** Text that runs on is one line. */
function runs(items: Item[]): Item[] {
  const out: Item[] = []
  for (const item of items) {
    const last = out.at(-1)
    if (last && last.role === '' && item.role === '' && !last.block && !item.block) {
      last.text += item.text
      if (last.box && item.box) {
        const x = Math.min(last.box.x, item.box.x), y = Math.min(last.box.y, item.box.y)
        last.box = { x, y, width: Math.max(last.box.x + last.box.width, item.box.x + item.box.width) - x, height: Math.max(last.box.y + last.box.height, item.box.y + item.box.height) - y }
      }
    } else out.push(item.role === '' ? { ...item } : item)
  }
  return out.filter(item => item.role !== '' || (item.text = clean(item.text)) !== '')
}

function marksOf(node: Node, role: string): string[] {
  const { attributes } = node, on = (name: string) => { const value = attributes.get(name); return value !== undefined && value !== 'false' }
  const marks: string[] = [], type = node.tag === 'input' ? node.get('type')?.toLowerCase() : undefined
  if (type !== undefined && role !== type && type !== 'text' && role !== 'button') marks.push(`type=${type}`)
  if (type === 'file') marks.push('type=file')
  if (type === 'password' && node.typed) marks.push('filled')
  if (['input', 'textarea'].includes(node.tag) && ['textbox', 'searchbox', 'combobox', 'spinbutton'].includes(role) && !node.typed) marks.push('empty')
  if (role === 'checkbox' || role === 'radio' || role === 'switch' || role.startsWith('menuitem') && attributes.has('aria-checked')) marks.push(node.tag === 'input' ? node.checked ? 'checked' : 'unchecked' : on('aria-checked') ? 'checked' : 'unchecked')
  if (attributes.has('disabled') || on('aria-disabled')) marks.push('disabled')
  const open = node.tag === 'summary' ? node.parent?.attributes.has('open') : attributes.has('aria-expanded') ? on('aria-expanded') : undefined
  if (open !== undefined) marks.push(open ? 'expanded' : 'collapsed')
  for (const [name, mark] of [['aria-selected', 'selected'], ['aria-pressed', 'pressed'], ['aria-current', 'current'], ['aria-invalid', 'invalid']] as const) if (on(name)) marks.push(mark)
  if (attributes.has('required') || on('aria-required')) marks.push('required')
  if (attributes.has('readonly') || on('aria-readonly')) marks.push('readonly')
  if (node.tag === 'th' || role === 'columnheader' || role === 'rowheader') marks.push('header')
  if (node.scroll) marks.push(`scroll=${node.scroll.up && node.scroll.down ? 'up,down' : node.scroll.up ? 'up' : 'down'}`)
  return marks
}

const LONG = 500
const short = (text: string) => text.length > LONG ? `${text.slice(0, LONG)}…` : text
/** Whether a control is big enough to be pressed itself. One that is not is worked by its label. */
const usable = (node: Node) => node.box !== undefined && node.box.width >= 8 && node.box.height >= 8 && node.style?.visibility !== 'hidden'
const controls = (node: Node): Node[] => ['input', 'select', 'textarea'].includes(node.tag) ? [node] : node.children.flatMap(controls)

function itemsOf(node: Node, clip: Box | undefined): Item[] {
  if (node.type === TEXT) return node.box && node.style?.visibility !== 'hidden' && node.drawn.trim() !== '' ? [words(node, node.drawn, clip)] : []
  if (node.type !== ELEMENT) return runs(node.children.flatMap(child => itemsOf(child, clip)))
  if (node.pseudo || UNSEEN.has(node.tag)) return []
  const { style, box } = node
  if (box && style?.position === 'fixed') clip = undefined
  const inner = box && style && (style['overflow-x'] !== 'visible' || style['overflow-y'] !== 'visible') && !PLAIN.has(node.tag) ? clip ? over(clip, box) : box : clip
  let role = roleOf(node)
  if (role === 'label') {
    const id = node.get('for'), control = id ? node.page.ids.get(id) : controls(node)[0]
    // The control carries the words of its label. A label of one that is too small to press is what a person presses.
    if (control && usable(control)) return id && !controls(node).includes(control) ? [] : runs(node.children.flatMap(child => itemsOf(child, inner))).filter(item => item.role !== '')
    if (control) role = 'clickable'
  }
  const pointed = style?.cursor === 'pointer' && node.parent?.style?.cursor !== 'pointer'
  const children = role === 'image' || role === 'canvas' || FIELDS.has(role ?? '') && role !== 'listbox' && role !== 'combobox' && node.tag !== 'div' ? []
    : node.frame ? [frameItem(node.frame, inner && box ? over(inner, box) : box)] : runs(node.children.flatMap(child => itemsOf(child, inner)))
  if (box === undefined) return children
  const holds = (items: Item[]): boolean => items.some(item => ACTIVE.has(item.role) || holds(item.children))
  if (role === undefined && PLAIN.has(node.tag)) return children
  if (role === undefined && (pointed || node.listens) && !holds(children) && (children.length > 0 || pointed)) role = 'clickable'
  if (role === undefined && node.scroll) role = 'container'
  const inline = style?.display.startsWith('inline') ?? false
  if (role === undefined) {
    if (inline) return children
    const [only] = children
    if (children.length > 1) return [{ node, role: 'container', name: '', text: '', marks: [], url: undefined, box, clip, block: true, children }]
    return only ? [{ ...only, block: true }] : []
  }
  if (style?.visibility === 'hidden') return children
  const href = node.tag === 'a' ? node.get('href') : undefined, url = node.frame ? node.frame.url : href && !/^javascript:/i.test(href) && URL.canParse(href, node.page.base) ? new URL(href, node.page.base).href : undefined
  // An icon says nothing of its own in a thing that is pressed as a whole.
  const inside = ACTIVE.has(role) ? children.filter(child => child.role !== 'image' || child.name !== '') : children
  const item: Item = { node, role, name: short(nameOf(node, role)), text: '', marks: marksOf(node, role), url, box, clip, block: !inline, children: inside }
  if (node.tag === 'select') {
    const options = (inside: Node): Node[] => inside.tag === 'option' ? [inside] : inside.children.flatMap(options)
    item.text = short(options(node).filter(option => option.selected).map(option => clean(option.words) || option.get('value') || '').join(', '))
    item.children = []
  } else if (['input', 'textarea'].includes(node.tag)) {
    if (FIELDS.has(role) && node.get('type')?.toLowerCase() !== 'password') item.text = short((node.typed ?? '').trim())
  } else if (inside.length === 1 && inside[0]?.role === '') { item.text = inside[0].text; item.children = [] }
  return [item]
}
function frameItem(page: Page, clip: Box | undefined): Item {
  const up = page.from > 1, down = page.from + page.seen < page.height - 1
  const inside = runs(itemsOf(page.top, clip))
  return { node: undefined, role: 'root', name: '', text: '', marks: up || down ? [`scroll=${up && down ? 'up,down' : up ? 'up' : 'down'}`] : [], url: page.url, box: undefined, clip, block: true, children: inside }
}

/** Counts what a locator would find, in the page and in its frames. */
class Locators {
  readonly #found = new Map<string, number>()
  constructor(page: Page) { this.#count(page.top) }
  static *candidates(node: Node): Generator<string> {
    const role = roleOf(node)
    // Exact, or left out: a text that several elements share is put together in another way by each browser.
    const plain = node.children.length === 1 && node.children[0]?.type === TEXT && !node.attributes.has('aria-labelledby')
    const label = labelOf(node), name = role === undefined ? '' : node.attributes.has('aria-label') ? clean(node.get('aria-label') ?? '') : node.tag === 'input' ? label && label.children.every(child => child.type === TEXT || child === node) ? nameOf(node, role) : ''
      : plain ? clean(node.children[0]?.value ?? '') : ''
    if (role !== undefined && NAMED_BY_TEXT.has(role) && node.tag !== 'summary' && name !== '' && name.length <= LOCATED) yield `role:${role}[name=${JSON.stringify(name)}]`
    for (const attribute of ['data-testid', 'aria-label', 'placeholder', 'name', 'title', 'alt']) {
      const value = node.get(attribute)
      if (value && value.length <= LOCATED && !/[\n\r\f\\]/.test(value)) yield `css:${node.tag}[${attribute}=${JSON.stringify(value)}]`
    }
    const id = node.get('id')
    // A number in it is often another one the next time.
    if (id && /^[a-zA-Z][a-zA-Z_-]*$/.test(id)) yield `css:#${id}`
  }
  #count(node: Node): void {
    if (node.type === FRAGMENT && node.closed) return
    if (node.type === ELEMENT) for (const locator of Locators.candidates(node)) this.#found.set(locator, (this.#found.get(locator) ?? 0) + 1)
    for (const child of node.children) this.#count(child)
    if (node.frame) this.#count(node.frame.top)
  }
  of(node: Node): string | undefined { for (const locator of Locators.candidates(node)) if (this.#found.get(locator) === 1) return locator; return undefined }
}
const LOCATED = 80

/** How many links to its own site a document has when they are written without it. */
const OWN_LINKS = 8
/** The site of a document, when its links leave it out. */
function siteOf({ url = '', children }: Item): string | undefined {
  const site = URL.canParse(url) ? new URL(url).origin : 'null'
  const own = (items: Item[]): number => items.reduce((count, item) => item.role === 'root' ? count : count + (item.role !== 'iframe' && item.url?.startsWith(`${site}/`) ? 1 : 0) + own(item.children), 0)
  return site !== 'null' && own(children) >= OWN_LINKS ? site : undefined
}

const find = (node: Node, wanted: (node: Node) => boolean): Node | undefined => {
  if (wanted(node)) return node
  for (const child of node.children) { const found = find(child, wanted); if (found) return found }
  return node.frame && find(node.frame.top, wanted)
}

export async function snapshot(targetId: string, within: Within, options: Options): Promise<{ content: string; refs: Ref[] }> {
  const { page, view } = await within(targetId, async send => {
    const { layoutViewport: view } = await send('Page.getLayoutMetrics') as unknown as { layoutViewport: { pageX: number; pageY: number; clientWidth: number; clientHeight: number } }
    return { page: await read(send, within, undefined, { x: 0, y: 0 }), view: { x: view.pageX, y: view.pageY, width: view.clientWidth, height: view.clientHeight } }
  })
  const { scope = 'full_page', includeActionMarks: marked = true, interactiveOnly: only = false } = options
  const locators = options.includeStableLocator ? new Locators(page) : undefined
  let top: Item[]
  if (scope === 'subtree') {
    // Two processes can give the same number. One without a frame is of the page itself.
    const root = find(page.top, node => node.id === options.root && node.page.frameId === options.frameId)
    if (root === undefined) throw new SdkError(`there is no element ${options.root ?? ''} in the page`, 'EGO_SNAPSHOT_FAILED')
    top = itemsOf(root, undefined)
  } else top = [{ ...frameItem(page, undefined), marks: [] }]
  const inSight = ({ box, clip }: Item) => { if (box === undefined) return false; const seen = over(clip ? over(box, clip) : box, view); return seen.width > 0 && seen.height > 0 }
  const visible = (item: Item): Item | undefined => {
    if (scope !== 'only_within_viewport') return item
    const children = item.children.flatMap(child => visible(child) ?? [])
    return item.role === 'root' || children.length > 0 || inSight(item) && (item.text !== '' || item.name !== '' || ACTIVE.has(item.role)) ? { ...item, children } : undefined
  }
  const refs: Ref[] = [], out: string[] = []
  const write = (item: Item, depth: number, around: string | undefined) => {
    const { node, role, name, text, marks } = item, indent = '  '.repeat(depth), root = role === 'root', site = root ? siteOf(item) : around
    const url = root ? undefined : role !== 'iframe' && site !== undefined && item.url?.startsWith(`${site}/`) ? item.url.slice(site.length) : item.url
    const active = node !== undefined && ACTIVE.has(role) && marked
    if (only && !active && !(root && depth === 0)) { for (const child of item.children) write(child, depth, site); return }
    let parts: string[]
    if (role === '') parts = [JSON.stringify(text)]
    else {
      let loc: string | undefined
      if (active) {
        loc = locators?.of(node)
        refs.push({ refId: refs.length + 1, backendNodeId: node.id, role, name: name || text, ...(loc === undefined ? {} : { loc }), ...(node.page.frameId === undefined ? {} : { frameId: node.page.frameId }) })
      }
      const said = loc?.startsWith('role:') ? loc.slice(loc.indexOf('[name=') + '[name='.length, -1) : undefined
      parts = [
        ...(said === undefined ? [role, ...(name && name !== text ? [JSON.stringify(name)] : [])] : []),
        ...(active ? [`[ref=${refs.length}]`] : []), ...(loc === undefined ? [] : [loc]), ...(url === undefined ? [] : [`[url=${url}]`]), ...(root && site !== undefined ? [`[origin=${site}]`] : []),
        ...(marks.length === 0 ? [] : [`[${marks.join(', ')}]`]), ...(text === '' || JSON.stringify(text) === said ? [] : [JSON.stringify(text)]),
      ]
    }
    out.push(indent + parts.join(' '))
    for (const child of item.children) write(child, depth + 1, site)
  }
  for (const item of top.flatMap(item => visible(item) ?? [])) write(item, 0, undefined)
  const content = `${out.join('\n')}\n`
  return { content: options.maxResultLength ? content.slice(0, options.maxResultLength) : content, refs }
}
