// The boxes of a page as a tree, with how each was asked to lie and what it
// wears. Where the elements came to lie is in nodes.ts; this keeps what made
// them lie there, so that somebody who has no browser can lay them out again.
// Runs inside the laid-out page, so it holds everything it uses.
import { readRules } from './rules.ts'

export type Style = Readonly<Record<string, string>>
/** Page coordinates in CSS pixels. */
export interface Area { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

/** Words that follow each other in one element, as somebody reads them. A break that the author made is a line feed. */
export interface Words {
  readonly text: string
  /** The lines that they were set in. None for a break, and for the space between two elements. */
  readonly rows: number
  /** None for these, and for what the styles write. */
  readonly at?: Area
  /** From the highest to the lowest that their font reaches, which is how far the lines are apart where nothing says it. */
  readonly tall?: number
}

export interface Box {
  /** None for what the browser added, such as `tbody`, and for what the styles draw before and after an element. */
  readonly mark?: string
  /** `::before` and `::after` for these. */
  readonly tag: string
  /** Where it lies without what turns it. None for one that has no box of its own, and for `::before` and `::after`, which nobody can ask for theirs. */
  readonly at?: Area
  /** What its styles come to, where that is not what every element begins with. Every colour is in hex. */
  readonly style: Style
  /** How large it was asked to be and where it was asked to stand, where `style` has only what came of that: `50%`, or `auto`. */
  readonly asked: Style
  readonly attributes: Style
  /** A drawing as a file that stands alone. */
  readonly drawing?: string
  readonly kids: readonly (Box | Words)[]
}

/** What is read of every element, and what each is where nothing sets it. Those without such a value are always read. */
export const PLAIN: Style = {
  'display': 'block', 'position': 'static', 'float': 'none', 'visibility': 'visible', 'opacity': '1', 'z-index': 'auto', 'order': '0', 'direction': 'ltr', 'writing-mode': 'horizontal-tb',
  'width': 'auto', 'height': 'auto', 'top': 'auto', 'right': 'auto', 'bottom': 'auto', 'left': 'auto', 'aspect-ratio': 'auto', 'box-sizing': 'border-box',
  'margin-top': '0px', 'margin-right': '0px', 'margin-bottom': '0px', 'margin-left': '0px', 'padding-top': '0px', 'padding-right': '0px', 'padding-bottom': '0px', 'padding-left': '0px',
  'flex-direction': 'row', 'flex-wrap': 'nowrap', 'flex-grow': '0', 'flex-shrink': '1', 'row-gap': 'normal', 'column-gap': 'normal',
  'justify-content': 'normal', 'align-items': 'normal', 'align-content': 'normal', 'justify-items': 'normal', 'align-self': 'auto', 'justify-self': 'auto', 'vertical-align': 'baseline', 'grid-template-columns': 'none', 'grid-template-rows': 'none',
  'border-top-width': '0px', 'border-right-width': '0px', 'border-bottom-width': '0px', 'border-left-width': '0px',
  'border-top-style': 'none', 'border-right-style': 'none', 'border-bottom-style': 'none', 'border-left-style': 'none',
  'border-top-color': '', 'border-right-color': '', 'border-bottom-color': '', 'border-left-color': '',
  'border-top-left-radius': '0px', 'border-top-right-radius': '0px', 'border-bottom-right-radius': '0px', 'border-bottom-left-radius': '0px',
  'background-color': '#00000000', 'background-image': 'none', 'background-size': 'auto', 'background-position': '0% 0%', 'background-repeat': 'repeat', 'background-clip': 'border-box',
  'box-shadow': 'none', 'overflow-x': 'visible', 'overflow-y': 'visible', 'transform': 'none', 'rotate': 'none', 'scale': 'none', 'translate': 'none', 'transform-origin': '',
  'filter': 'none', 'backdrop-filter': 'none', 'mix-blend-mode': 'normal', 'clip-path': 'none', 'mask-image': 'none', 'object-fit': 'fill', 'object-position': '50% 50%',
  'color': '', '-webkit-text-fill-color': '', 'font-family': '', 'font-size': '', 'font-weight': '', 'line-height': '', 'font-style': 'normal', 'letter-spacing': 'normal', 'word-spacing': '0px', 'text-align': 'start', 'text-transform': 'none',
  'text-decoration-line': 'none', 'text-shadow': 'none', 'text-indent': '0px', 'text-overflow': 'clip', 'text-wrap-mode': 'wrap', 'text-wrap-style': 'auto', 'word-break': 'normal',
  'font-variant-numeric': 'normal', 'font-variant-caps': 'normal', 'font-feature-settings': 'normal', '-webkit-line-clamp': 'none', '-webkit-text-stroke-width': '0px', 'list-style-type': 'disc',
}
/** What each of these was asked to be, where nothing asks. */
export const FREE: Style = {
  'width': 'auto', 'height': 'auto', 'min-width': 'auto', 'min-height': 'auto', 'max-width': 'none', 'max-height': 'none', 'flex-basis': 'auto', 'top': 'auto', 'right': 'auto', 'bottom': 'auto', 'left': 'auto',
  'margin-top': '0px', 'margin-right': '0px', 'margin-bottom': '0px', 'margin-left': '0px', 'grid-template-columns': 'none',
}

/** `MARK` is the attribute that holds the mark of an element, and the names of all that the engine writes begin with `OURS`. */
export function readBoxes(MARK: string, OURS: string, PLAIN: Style, FREE: Style): Box {
  const UNSEEN = /^(style|script|template|head|noscript|datalist)$/, WHOLE = /^(input|textarea|select|progress|meter|img|video|canvas|iframe|audio)$/
  const MOVES = ['transform', 'rotate', 'scale', 'translate', 'transform-origin'], NOWHERE = /^(style|slot|data-eyes|srcset|sizes|on\w+)$/
  const hundredth = (n: number) => Math.round(n * 100) / 100
  const areaOf = (r: DOMRect): Area => ({ x: hundredth(r.left + scrollX), y: hundredth(r.top + scrollY), w: hundredth(r.width), h: hundredth(r.height) })

  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const drawn = (css: string) => { cell.clearRect(0, 0, 1, 1); cell.fillStyle = '#000'; cell.fillStyle = css; cell.fillRect(0, 0, 1, 1); return [...cell.getImageData(0, 0, 1, 1).data] }
  const read = new Map<string, string>()
  const hex = (css: string): string => {
    let known = read.get(css)
    if (known === undefined) {
      const share = drawn(css)[3]!, solid = share === 255
      // Of a colour that lets much through a canvas keeps a few steps only, so it is read from the same text without its share, as in nodes.ts.
      const rgb = share ? drawn(solid ? css : css.replace(/(?:,| \/) [\d.]+\)$/, ')')).slice(0, 3) : [0, 0, 0]
      known = `#${[...rgb, ...(solid ? [] : [share])].map(v => v.toString(16).padStart(2, '0')).join('')}`
      read.set(css, known)
    }
    return known
  }
  const inHex = (value: string) => value.replace(/\b(?:rgba?|hsla?|(?:ok)?lab|(?:ok)?lch|color)\([^()]*\)/g, hex)

  // What turns something is done to it after it was laid out, so it is taken off for as long as the page is read, and told by its style.
  const isStroke = (e: Element) => e instanceof SVGElement && e.ownerSVGElement !== null
  const turned = [...document.body.querySelectorAll<HTMLElement | SVGElement>('*')].flatMap(e => {
    const s = getComputedStyle(e)
    if (isStroke(e) || MOVES.slice(0, -1).every(p => s.getPropertyValue(p) === 'none')) return []
    return [{ e, before: e.getAttribute('style'), as: Object.fromEntries(MOVES.map(p => [p, s.getPropertyValue(p)])) }]
  })
  const moves = new Map<Element, Style>(turned.map(({ e, as }) => [e, as]))
  for (const { e } of turned) for (const p of ['transition', ...MOVES.slice(0, -1)]) e.style.setProperty(p, 'none', 'important')

  const wears = (s: CSSStyleDeclaration, moved: Style = {}): Style => Object.fromEntries(Object.entries(PLAIN).flatMap(([property, plain]) => {
    const is = moved[property] ?? inHex(s.getPropertyValue(property))
    return is === plain ? [] : [[property, is]]
  }))
  const asks = (e: Element): Style => {
    const all = e.computedStyleMap()
    return Object.fromEntries(Object.entries(FREE).flatMap(([p, free]) => { const is = all.get(p)?.toString() ?? free; return is === free ? [] : [[p, is]] }))
  }

  const PAINTS = [
    'fill', 'fill-opacity', 'fill-rule', 'stroke', 'stroke-width', 'stroke-opacity', 'stroke-linecap', 'stroke-linejoin', 'stroke-miterlimit', 'stroke-dasharray', 'stroke-dashoffset',
    'font-family', 'font-size', 'font-weight', 'text-anchor', 'letter-spacing',
  ]
  /** What the styles of the page make of a drawing is written on its strokes. */
  const drawingOf = (svg: SVGSVGElement): string => {
    const copy = svg.cloneNode(true) as SVGSVGElement, from = [svg, ...svg.querySelectorAll('*')], to = [copy, ...copy.querySelectorAll('*')]
    for (const [i, e] of from.entries()) {
      const s = getComputedStyle(e), o = to[i]!
      for (const name of o.getAttributeNames()) if (name.startsWith(OURS) || /^(class|style|role|aria-.*|data-.*)$/.test(name)) o.removeAttribute(name)
      if (e === svg) continue
      if (s.display === 'none') { o.remove(); continue }
      const around = getComputedStyle(e.parentElement!)
      for (const p of PAINTS) {
        const is = s.getPropertyValue(p)
        // What a stroke has from the group around it is written on that.
        if (!is || (e.parentElement !== svg && around.getPropertyValue(p) === is)) o.removeAttribute(p)
        else o.setAttribute(p, inHex(is).replace(/(?<=\d)px\b/g, ''))
      }
      if (s.opacity !== '1') o.setAttribute('opacity', s.opacity)
      if (s.transform !== 'none' && !e.hasAttribute('transform')) o.setAttribute('transform', s.transform)
      if (/^stop$/.test(e.localName)) { o.setAttribute('stop-color', hex(s.stopColor)); o.setAttribute('stop-opacity', s.stopOpacity) }
    }
    const { width, height } = svg.getBoundingClientRect()
    if (!copy.hasAttribute('viewBox')) copy.setAttribute('viewBox', `0 0 ${hundredth(width)} ${hundredth(height)}`)
    copy.setAttribute('width', `${hundredth(width)}`)
    copy.setAttribute('height', `${hundredth(height)}`)
    return new XMLSerializer().serializeToString(copy)
  }

  const range = document.createRange(), SPACE: Words = { text: ' ', rows: 0 }, BREAK: Words = { text: '\n', rows: 0 }
  const wordsOf = (t: Text, s: CSSStyleDeclaration): readonly Words[] => {
    const kept = s.getPropertyValue('white-space-collapse'), text = kept === 'collapse' ? t.data.replace(/[\t\n\f\r ]+/g, ' ') : kept === 'preserve-breaks' ? t.data.replace(/[\t\f\r ]+/g, ' ') : t.data
    if (!text.trim() && kept === 'collapse') return text ? [SPACE] : []
    // A space at either end is seen as room beside them.
    const first = t.data.search(/\S/), end = t.data.trimEnd().length
    range.setStart(t, Math.max(0, first))
    range.setEnd(t, first < 0 ? t.length : end)
    let rows = 0, last: DOMRect | undefined
    for (const r of range.getClientRects()) if (r.width > 0) { if (!last || r.top > last.top + last.height / 2) rows++; last = r }
    return last ? [{ text, rows, at: areaOf(range.getBoundingClientRect()), tall: hundredth(last.height) }] : []
  }
  // Nobody can ask how large these were asked to be, so it is read from the rules that reach them.
  const STANDS = ['top', 'right', 'bottom', 'left', 'width', 'height'], apart = (list: string) => list.match(/(?:[^,(]|\((?:[^()]|\([^()]*\))*\))+/g) ?? []
  const besides = readRules(MARK, value => value).rules.filter(({ on }) => on).flatMap(({ selector, sets }) => apart(selector).flatMap(one => {
    const [, of = '', side] = /^\s*(.*?)::?(before|after)\s*$/s.exec(one) ?? []
    return side ? [{ of: of && !/[\s>+~]$/.test(of) ? of : `${of}*`, side: `::${side}`, sets }] : []
  }))
  const reaches = (e: Element, selector: string) => { try { return e.matches(selector) } catch { return false } }
  const asksBeside = (e: Element, side: string, s: CSSStyleDeclaration): Style => {
    const said = new Map<string, string>()
    for (const { of, side: its, sets } of besides) if (its === side && reaches(e, of)) for (const p of STANDS) {
      const is = sets[p] ?? (/^(top|right|bottom|left)$/.test(p) ? sets['inset'] : undefined)
      if (is !== undefined) said.set(p, is)
    }
    return Object.fromEntries([...said].flatMap(([p, is]) => (is === 'auto' ? [] : [[p, s.getPropertyValue(p)]])))
  }
  const beside = (e: Element, side: '::before' | '::after'): readonly Box[] => {
    const s = getComputedStyle(e, side)
    if (s.content === 'none' || s.content === 'normal' || s.display === 'none') return []
    const said = [...s.content.matchAll(/"((?:[^"\\]|\\.)*)"/g)].map(m => m[1]!.replace(/\\(.)/g, '$1')).join('')
    return [{ tag: side, style: wears(s), asked: asksBeside(e, side, s), attributes: {}, kids: said ? [{ text: said, rows: 1 }] : [] }]
  }
  const heldIn = (e: Element, s: CSSStyleDeclaration): readonly (Box | Words)[] => [
    ...beside(e, '::before'),
    ...[...e.childNodes].flatMap((n): readonly (Box | Words)[] => (n instanceof Text ? wordsOf(n, s) : !(n instanceof Element) || n.localName === 'wbr' ? [] : n.localName === 'br' ? [BREAK] : boxOf(n))),
    ...beside(e, '::after'),
  ]
  const boxOf = (e: Element): readonly Box[] => {
    const s = getComputedStyle(e)
    if (UNSEEN.test(e.localName) || s.display === 'none') return []
    const mark = e.getAttribute(MARK), svg = e instanceof SVGSVGElement, attributes = Object.fromEntries(e.getAttributeNames().filter(name => !name.startsWith(OURS) && !NOWHERE.test(name)).map(name => [name, e.getAttribute(name) ?? '']))
    if (e instanceof HTMLInputElement || e instanceof HTMLTextAreaElement) attributes['value'] = e.value
    if (e instanceof HTMLInputElement && e.checked) attributes['checked'] = ''
    if (e instanceof HTMLSelectElement) attributes['value'] = e.selectedOptions[0]?.textContent?.trim() ?? ''
    // An element in a text has a piece in each of its lines.
    const isWhole = svg || !/^(inline|contents|ruby)$/.test(s.display) || e.getClientRects().length === 1
    return [{
      ...(mark === null ? {} : { mark }), tag: e.localName, ...(isWhole ? { at: areaOf(e.getBoundingClientRect()) } : {}), style: wears(s, moves.get(e)), asked: asks(e), attributes,
      ...(svg ? { drawing: drawingOf(e) } : {}), kids: svg || WHOLE.test(e.localName) ? [] : heldIn(e, s),
    }]
  }
  const root = document.documentElement, page = boxOf(document.body)
  for (const { e, before } of turned) if (before === null) e.removeAttribute('style'); else e.setAttribute('style', before)
  return { tag: 'html', at: { x: 0, y: 0, w: innerWidth, h: root.scrollHeight }, style: wears(getComputedStyle(root)), asked: {}, attributes: { lang: root.lang }, kids: page }
}
readBoxes.uses = [readRules]
