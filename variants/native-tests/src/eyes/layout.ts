// The boxes of a page as a tree, with how each was asked to lie and what it
// wears. Where the elements came to lie is in nodes.ts; this keeps what made
// them lie there, so that somebody who has no browser can lay them out again.
// Runs inside the laid-out page, so it holds everything it uses.
import type { Area } from './boxes.ts'
import { barIn, hintOf, lineOf, offersOf, seenOf, stateOf } from './controls.ts'
import { filteredOf } from './filtered.ts'
import { openNumbers } from './numbers.ts'
import { pointOf } from './points.ts'
import { settleAll } from './rest.ts'
import { readRules } from './rules.ts'

export type { Area } from './boxes.ts'
export type Style = Readonly<Record<string, string>>
type PictureSize = Pick<Area, 'w' | 'h'>

/** Computed CSS reports one URL per file, including inside an image-set. */
export function backgroundUrls(images: string): string[] {
  return [...images.matchAll(/url\("((?:[^"\\]|\\.)*)"\)/g)].map(([, said = '']) => said.replace(/\\(.)/g, '$1'))
}

/** Words that follow each other in one element, as somebody reads them. A break that the author made is a line feed. */
export interface Words {
  readonly text: string
  /** The lines that they were set in. None for a break, and for the space between two elements. */
  readonly rows: number
  /** None for these, and for what the styles write. */
  readonly at?: Area
  /** Where the first of several lines begins, and where the last one ends. */
  readonly from?: number
  readonly to?: number
  /** From the highest to the lowest that their font reaches, which is how far the lines are apart where nothing says it. */
  readonly tall?: number
}

export interface LayoutBox {
  /** None for what the browser added, such as `tbody`, and for what the styles write beside an element. */
  readonly mark?: string
  /** `::before`, `::after` and `::marker` for these. */
  readonly tag: string
  /** A quoted list marker or the same quoted CSS content in all matching declarations. */
  readonly literalContent?: true
  /** Where it lies without what turns it. None for one that has no box of its own, and for words that the styles write, which nobody can ask for their place. */
  readonly at?: Area
  /** What its styles come to, where that is not what every element begins with. Every colour is in hex. */
  readonly style: Style
  /** How large it was asked to be and where it was asked to stand, where `style` has only what came of that: `50%`, or `auto`. */
  readonly asked: Style
  readonly attributes: Style
  /** What somebody can choose in a list that opens where they touch it. */
  readonly offers?: readonly string[]
  /** How far the lines in a control are apart, where nothing says it. */
  readonly tall?: number
  /** A drawing as a file that stands alone. */
  readonly drawing?: string
  /** The address of a picture of it, where a filter changes it. */
  readonly still?: string
  /** Sizes in CSS URL order. A null entry marks an undecodable image. */
  readonly files?: readonly (PictureSize | null)[]
  /** All of something that opens and closes as it is the other way: closed where it is open here, and open where it is closed. */
  readonly otherwise?: LayoutBox
  readonly kids: readonly (LayoutBox | Words)[]
}

/** What is read of every element, and what each is where nothing sets it. Those without such a value are always read. */
export const PLAIN: Style = {
  'display': 'block', 'pointer-events': 'auto', 'position': 'static', 'float': 'none', 'visibility': 'visible', 'opacity': '1', 'z-index': 'auto', 'order': '0', 'direction': 'ltr', 'writing-mode': 'horizontal-tb',
  'width': 'auto', 'height': 'auto', 'top': 'auto', 'right': 'auto', 'bottom': 'auto', 'left': 'auto', 'aspect-ratio': 'auto', 'box-sizing': 'border-box',
  'margin-top': '0px', 'margin-right': '0px', 'margin-bottom': '0px', 'margin-left': '0px', 'padding-top': '0px', 'padding-right': '0px', 'padding-bottom': '0px', 'padding-left': '0px',
  'flex-direction': 'row', 'flex-wrap': 'nowrap', 'flex-grow': '0', 'flex-shrink': '1', 'row-gap': 'normal', 'column-gap': 'normal',
  'justify-content': 'normal', 'align-items': 'normal', 'align-content': 'normal', 'justify-items': 'normal', 'align-self': 'auto', 'justify-self': 'auto', 'vertical-align': 'baseline', 'grid-template-columns': 'none', 'grid-template-rows': 'none',
  'border-collapse': 'separate', 'border-top-width': '0px', 'border-right-width': '0px', 'border-bottom-width': '0px', 'border-left-width': '0px',
  'border-top-style': 'none', 'border-right-style': 'none', 'border-bottom-style': 'none', 'border-left-style': 'none',
  'border-top-color': '', 'border-right-color': '', 'border-bottom-color': '', 'border-left-color': '',
  'border-top-left-radius': '0px', 'border-top-right-radius': '0px', 'border-bottom-right-radius': '0px', 'border-bottom-left-radius': '0px',
  'background-color': '#00000000', 'background-image': 'none', 'background-size': 'auto', 'background-position': '0% 0%', 'background-repeat': 'repeat', 'background-clip': 'border-box',
  'box-shadow': 'none', 'outline-style': 'none', 'overflow-x': 'visible', 'overflow-y': 'visible', 'transform': 'none', 'rotate': 'none', 'scale': 'none', 'translate': 'none', 'transform-origin': '',
  'filter': 'none', 'backdrop-filter': 'none', 'mix-blend-mode': 'normal', 'clip-path': 'none', 'mask-image': 'none', 'object-fit': 'fill', 'object-position': '50% 50%',
  'color': '', '-webkit-text-fill-color': '', 'font-family': '', 'font-size': '', 'font-weight': '', 'line-height': '', 'font-style': 'normal', 'font-stretch': '100%', 'letter-spacing': 'normal', 'word-spacing': '0px', 'text-align': 'start', 'text-transform': 'none',
  'text-decoration-line': 'none', 'text-decoration-color': '', 'text-decoration-style': 'solid', 'text-decoration-thickness': 'auto', 'text-underline-offset': 'auto', 'text-shadow': 'none', 'text-indent': '0px', 'text-overflow': 'clip', 'text-wrap-mode': 'wrap', 'text-wrap-style': 'auto', 'word-break': 'normal',
  'font-variant-numeric': 'normal', 'font-variant-caps': 'normal', 'font-feature-settings': 'normal', '-webkit-line-clamp': 'none', '-webkit-text-stroke-width': '0px', 'list-style-type': 'disc',
}
/** What each of these was asked to be, where nothing asks. */
export const FREE: Style = {
  'width': 'auto', 'height': 'auto', 'min-width': 'auto', 'min-height': 'auto', 'max-width': 'none', 'max-height': 'none', 'flex-basis': 'auto', 'top': 'auto', 'right': 'auto', 'bottom': 'auto', 'left': 'auto',
  'margin-top': '0px', 'margin-right': '0px', 'margin-bottom': '0px', 'margin-left': '0px', 'grid-template-columns': 'none', 'grid-template-rows': 'none', 'grid-auto-rows': 'auto',
}

/** `MARK` is the attribute that holds the mark of an element, and the names of all that the engine writes begin with `OURS`. */
export async function readLayout(MARK: string, OURS: string, PLAIN: Style, FREE: Style): Promise<LayoutBox> {
  const UNSEEN = /^(style|script|template|head|noscript|datalist)$/, WHOLE = /^(input|textarea|select|progress|meter|img|video|canvas|iframe|audio)$/
  const MOVES = ['transform', 'rotate', 'scale', 'translate', 'transform-origin'], NOWHERE = /^(style|slot|data-eyes|srcset|sizes|checked|disabled|on\w+)$/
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
  // The browser quotes URL payloads. Converting rgb() inside an inline
  // SVG would put a fragment marker into its data URL and truncate it.
  const inHex = (value: string) => value.replace(
    /"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\b(?:rgba?|hsla?|(?:ok)?lab|(?:ok)?lch|color)\([^()]*\)/g,
    part => part[0] === '"' || part[0] === "'" ? part : hex(part),
  )

  // What is changed here to read it changes at once.
  const still = new CSSStyleSheet()
  still.replaceSync('*, ::before, ::after, ::marker { transition: none !important }')
  document.adoptedStyleSheets.push(still)

  // What turns something is done to it after it was laid out, so it is taken off for as long as that is read, and told by its style.
  const TURNS = MOVES.slice(0, -1), isStroke = (e: Element) => e instanceof SVGElement && e.ownerSVGElement !== null
  let turned: ReadonlyMap<Element, { readonly before: string | null; readonly as: Style }> = new Map()
  const lay = (e: HTMLElement | SVGElement) => { for (const p of TURNS) e.style.setProperty(p, 'none', 'important') }
  const raise = (e: Element, before: string | null) => { if (before === null) e.removeAttribute('style'); else e.setAttribute('style', before) }
  const lyingFlat = <T>(root: Element, work: () => T): T => {
    const around = turned, here = new Map(around), all = [...root.querySelectorAll<HTMLElement | SVGElement>('*')], known = all.filter(e => around.has(e))
    // Something else can turn them where a part around them is the other way.
    for (const e of known) { raise(e, around.get(e)!.before); here.delete(e) }
    const own = all.filter(e => { const s = getComputedStyle(e); return !isStroke(e) && TURNS.some(p => s.getPropertyValue(p) !== 'none') })
    for (const e of own) { const s = getComputedStyle(e); here.set(e, { before: e.getAttribute('style'), as: Object.fromEntries(MOVES.map(p => [p, s.getPropertyValue(p)])) }) }
    for (const e of own) lay(e)
    turned = here
    const came = work()
    for (const e of own) raise(e, here.get(e)!.before)
    for (const e of known) lay(e)
    turned = around
    return came
  }

  const wears = (s: CSSStyleDeclaration, moved: Style = {}): Style => {
    const style = Object.fromEntries(Object.entries(PLAIN).flatMap(([property, plain]) => {
      const is = moved[property] ?? inHex(s.getPropertyValue(property))
      return is === plain ? [] : [[property, is]]
    }))
    // A browser tells the colour and the width of an outline also where there is none.
    return style['outline-style'] === undefined ? style : { ...style, ...Object.fromEntries(['outline-width', 'outline-color', 'outline-offset'].map(p => [p, inHex(s.getPropertyValue(p))])) }
  }
  /** By their addresses. How large they are is known once the whole page was read. */
  const pictures = new Map<string, { files: (PictureSize | null)[]; index: number }[]>()
  const behind = (style: Style): Pick<LayoutBox, 'files'> => {
    const files: (PictureSize | null)[] = []
    for (const address of backgroundUrls(style['background-image'] ?? '')) {
      const places = pictures.get(address) ?? []
      places.push({ files, index: files.length })
      files.push(null)
      pictures.set(address, places)
    }
    return files.length ? { files } : {}
  }
  const asks = (e: Element): Style => {
    const all = e.computedStyleMap()
    return Object.fromEntries(Object.entries(FREE).flatMap(([p, free]) => { const is = all.get(p)?.toString() ?? free; return is === free ? [] : [[p, is]] }))
  }

  // What every stroke begins with.
  const PAINTS: Style = {
    'fill': '#000000', 'fill-opacity': '1', 'fill-rule': 'nonzero', 'stroke': 'none', 'stroke-width': '1px', 'stroke-opacity': '1', 'stroke-linecap': 'butt', 'stroke-linejoin': 'miter',
    'stroke-miterlimit': '4', 'stroke-dasharray': 'none', 'stroke-dashoffset': '0px',
  }
  const SVG = 'http://www.w3.org/2000/svg', NAMED = /url\(["']?#([^"')]+)["']?\)/g, bare = (value: string) => inHex(value).replace(/(?<=\d)px\b/g, '').replace(NAMED, 'url(#$1)')
  const isIn = (all: Element, id: string) => all.querySelector(`#${CSS.escape(id)}`)
  const within = (outer: Element, inner: readonly Node[], attributes: Style): Element => { const g = document.createElementNS(SVG, 'g'); for (const [name, value] of Object.entries(attributes)) g.setAttribute(name, value); g.append(...inner); outer.replaceWith(g); return g }
  const linkOf = (e: Element): string => (e.getAttribute('href') ?? e.getAttribute('xlink:href') ?? '').slice(1)
  /** What a drawing asks for by a name can be kept in another one of the page: a colour, a clip, a mask, an arrow. */
  const brought = (svg: SVGSVGElement): boolean => {
    const asked = new Set([...svg.querySelectorAll('*')].flatMap(e => { const s = getComputedStyle(e); return [...['fill', 'stroke', 'clip-path', 'filter', 'mask-image', 'marker-start', 'marker-mid', 'marker-end'].map(p => s.getPropertyValue(p)), e.getAttribute('mask') ?? ''].flatMap(value => [...value.matchAll(NAMED)].map(m => m[1]!)).concat(/^(pattern|.*Gradient)$/.test(e.localName) ? linkOf(e) : []) }))
    const away = [...asked].flatMap(id => (!id || isIn(svg, id) ? [] : [document.getElementById(id)?.cloneNode(true) ?? []].flat()))
    if (away.length) { const defs = document.createElementNS(SVG, 'defs'); defs.append(...away); svg.prepend(defs) }
    return away.length > 0
  }
  /** Those that are seen where they stand, or that something is cut or filled with. The others only stand ready to be drawn elsewhere. */
  const usesIn = (svg: SVGSVGElement): readonly SVGUseElement[] => [...svg.querySelectorAll('use')].filter(use => !/^(defs|symbol)$/.test(use.parentElement!.closest('defs, symbol, pattern, mask, clipPath, marker')?.localName ?? ''))
  /** What a style sheet says of these by their name, or by their place among others, would reach no group that stands for one. */
  const dressed = (uses: readonly SVGUseElement[]): readonly SVGUseElement[] => {
    const wear = uses.map(use => { const s = getComputedStyle(use); return use.parentElement?.localName === 'clipPath' ? undefined : [...s].map(p => `${p}: ${s.getPropertyValue(p)} !important`).join('; ') })
    for (const [i, style] of wear.entries()) if (style) uses[i]!.setAttribute('style', style)
    return uses
  }
  /** What turns and moves a stroke within the group around it, where that is not what its attribute says: a style sheet can say it as well, and about which point. */
  const turnOf = (e: Element, s: CSSStyleDeclaration): string | undefined => {
    const around = e.parentElement, numbersOf = ({ a, b, c, d, e, f }: DOMMatrix) => [a, b, c, d, e, f].map(n => Math.round(n * 1e5) / 1e5).join(' ')
    if (!(e instanceof SVGGraphicsElement && around instanceof SVGGraphicsElement)) return s.transform === 'none' || e.hasAttribute('transform') ? undefined : s.transform
    const is = numbersOf(DOMMatrix.fromMatrix(around.getScreenCTM() ?? undefined).inverse().multiply(e.getScreenCTM() ?? undefined))
    return e instanceof SVGSVGElement || is.includes('NaN') || is === numbersOf([...e.transform.baseVal].reduce((all, { matrix }) => all.multiply(matrix), new DOMMatrix())) ? undefined : `matrix(${is})`
  }
  /** Hardly any toolkit knows how to draw something again that stands elsewhere, so it is written where it is seen: as the page has it, since what draws it says how it looks. */
  const written = (svg: SVGSVGElement, page: SVGSVGElement): void => {
    const ofPage = [page, ...page.querySelectorAll('*')], from = new Map<Element, Element>([svg, ...svg.querySelectorAll('*')].map((e, i) => [e, ofPage[i]!]))
    const isWithin = (e: Element | null, of: Element): boolean => e !== null && (from.get(e) === of || isWithin(e.parentElement, of))
    const copied = (of: Element): Element => { const copy = of.cloneNode(true) as Element, its = [of, ...of.querySelectorAll('*')]; for (const [i, e] of [copy, ...copy.querySelectorAll('*')].entries()) from.set(e, its[i]!); return copy }
    for (let deep = 0, uses = usesIn(svg); deep < 16 && (uses.length || brought(svg)); deep++, uses = usesIn(svg)) for (const use of dressed(uses)) {
      const id = linkOf(use), of = id ? [...document.querySelectorAll(`#${CSS.escape(id)}`)].find(e => !svg.contains(e)) : undefined, { x, y, width, height } = use, at = [x, y].map(n => n.baseVal.value), own = Object.fromEntries(use.getAttributeNames().filter(name => !/^(x|y|width|height|href|xlink:href)$/.test(name)).map(name => [name, use.getAttribute(name) ?? '']))
      // Nothing is drawn within itself.
      if (!of || isWithin(use, of)) { use.remove(); continue }
      if (use.parentElement?.localName === 'clipPath') {
        // Shapes cut something, and no group of them does.
        const shape = copied(of), turns = [own['transform'], at.some(Boolean) ? `translate(${at.join(' ')})` : undefined, shape.getAttribute('transform')].filter(Boolean)
        for (const [name, value] of Object.entries(own)) if (!shape.hasAttribute(name)) shape.setAttribute(name, value)
        if (turns.length) shape.setAttribute('transform', turns.join(' '))
        use.replaceWith(shape)
        continue
      }
      let what = copied(of), fits: string | undefined
      if (of instanceof SVGSymbolElement || of instanceof SVGSVGElement) {
        const view = use.viewportElement as SVGSVGElement, all = view.viewBox.baseVal?.width ? view.viewBox.baseVal : view.getBoundingClientRect(), its = of.viewBox.baseVal
        const room = [use.hasAttribute('width') ? width.baseVal.value : all.width, use.hasAttribute('height') ? height.baseVal.value : all.height] as const, by = its?.width ? Math.min(room[0] / its.width, room[1] / its.height) : 1
        if (its?.width) fits = `translate(${(room[0] - its.width * by) / 2} ${(room[1] - its.height * by) / 2}) scale(${by}) translate(${-its.x} ${-its.y})`
        // It is a group here, with what it says of itself, by which a style sheet finds what is in it. The turn of one that is seen as well is taken off for now.
        const taken = turned.get(of), style = taken ? taken.before : of.getAttribute('style')
        what = within(what, [...what.childNodes], { ...Object.fromEntries(of.getAttributeNames().filter(name => !/^(x|y|width|height|viewBox|preserveAspectRatio|refX|refY|style|xmlns.*)$/.test(name)).map(name => [name, of.getAttribute(name) ?? ''])), ...(style === null ? {} : { style }) })
        from.set(what, of)
      }
      // What turns that group does so in the room around it, before it is made to fit there.
      const group = within(use, [what], own), turn = fits && (turnOf(what, getComputedStyle(what)) ?? what.getAttribute('transform')), to = [at.some(Boolean) && `translate(${at.join(' ')})`, turn, fits].filter(Boolean).join(' ')
      if (turn) { what.removeAttribute('transform'); for (const p of MOVES.slice(0, -1)) (what as SVGElement).style.setProperty(p, 'none', 'important') }
      if (!to) continue
      const moved = document.createElementNS(SVG, 'g')
      moved.setAttribute('transform', to)
      moved.append(what)
      group.append(moved)
    }
    for (const use of svg.querySelectorAll('use')) use.remove()
  }
  /** Every letter with its own place, so that whoever draws them knows nothing of anchors and spans. */
  const lettersIn = (words: SVGTextElement): readonly { readonly from: Element; readonly text: string; readonly x: readonly number[]; readonly y: readonly number[] }[] => {
    const walk = document.createTreeWalker(words, NodeFilter.SHOW_TEXT), all: Text[] = []
    while (walk.nextNode()) all.push(walk.currentNode as Text)
    for (const [i, t] of all.entries()) { const text = t.data.replace(/\s+/g, ' '); t.data = i === 0 && i === all.length - 1 ? text.trim() : i === 0 ? text.trimStart() : i === all.length - 1 ? text.trimEnd() : text }
    const many = words.getNumberOfChars()
    let next = 0
    return all.flatMap(t => {
      const places = [...t.data].flatMap(letter => { const i = next; next += letter.length; return i < many ? [words.getStartPositionOfChar(i)] : [] })
      return places.length ? [{ from: t.parentElement!, text: t.data, x: places.map(p => hundredth(p.x)), y: places.map(p => hundredth(p.y)) }] : []
    })
  }
  /** What the styles of the page make of a drawing is written on its strokes. */
  const drawingOf = (svg: SVGSVGElement): string => {
    // It is taken apart beside itself, where the same styles reach it.
    const twin = svg.cloneNode(true) as SVGSVGElement
    svg.after(twin)
    written(twin, svg)
    const copy = twin.cloneNode(true) as SVGSVGElement, from = [...twin.querySelectorAll('*')], to = [...copy.querySelectorAll('*')]
    /** Not every reader of drawings knows a colour that one sees through, so how much of it is seen stands beside it. */
    const inkOf = (colour: string, share: string): readonly [ink: string, share: string] => { const is = inHex(colour); return /^#[0-9a-f]{8}$/.test(is) ? [is.slice(0, 7), `${hundredth((Number(share) * parseInt(is.slice(7), 16)) / 255)}`] : [is, share] }
    const paintsOf = (s: CSSStyleDeclaration): Style => {
      const [fill, fills] = inkOf(s.fill, s.fillOpacity), [stroke, strokes] = inkOf(s.stroke, s.strokeOpacity)
      return { ...Object.fromEntries(Object.keys(PAINTS).map(p => [p, inHex(s.getPropertyValue(p))])), 'fill': fill, 'fill-opacity': fills, 'stroke': stroke, 'stroke-opacity': strokes }
    }
    /**
     * The dashes of a line as every toolkit draws them. An author can count a line as so long, and hardly any of them knows of that. None of them counts a bend just as long as another does either.
     * So a line that is seen all along has no dashes here, one that is not seen has no ink, and what is there or is not at the end goes on far behind it.
     */
    const dashesOf = (e: Element, s: CSSStyleDeclaration): Style => {
      const lengths = (said: string) => said.split(', ').map(one => (/^[^()]+px$/.test(one) ? parseFloat(one) : NaN)), dashes = lengths(s.strokeDasharray), [begins = NaN] = lengths(s.strokeDashoffset), whole = dashes.reduce((sum, n) => sum + n, 0) * (dashes.length % 2 ? 2 : 1)
      // It has none, or they go by how large the drawing is.
      if (!(e instanceof SVGGeometryElement && whole > 0 && Number.isFinite(begins))) return {}
      const counted = e.pathLength.baseVal, isCounted = counted > 0, long = isCounted ? counted : e.getTotalLength(), by = isCounted ? e.getTotalLength() / counted : 1, hair = long / 1e4
      const written = (all: readonly number[]) => all.map(n => `${Number((n * by).toFixed(4))}px`).join(', ')
      if (whole > long - hair) {
        // Each of them is seen once at most.
        const seen: (readonly [from: number, to: number])[] = []
        for (let i = 0, at = -(((begins % whole) + whole) % whole); at < long - hair; i++) {
          const to = at + dashes[i % dashes.length]!
          if (i % 2 === 0 && (to > hair || (at >= 0 && at === to))) seen.push([Math.max(0, at), to > long - hair ? 2 * long : to])
          at = to
        }
        const [first] = seen
        if (!first) return { 'stroke': 'none', 'stroke-dasharray': 'none', 'stroke-dashoffset': '0px' }
        if (first[0] <= hair && first[1] > long) return { 'stroke-dasharray': 'none', 'stroke-dashoffset': '0px' }
        if (isCounted) return { 'stroke-dasharray': written(seen.flatMap(([from, to], k) => [to - from, (seen[k + 1]?.[0] ?? to + long + first[0]) - to])), 'stroke-dashoffset': written([-first[0]]) }
      }
      return isCounted ? { 'stroke-dasharray': written(dashes), 'stroke-dashoffset': written([begins]) } : {}
    }
    const paint = (o: Element, s: CSSStyleDeclaration, around: CSSStyleDeclaration | undefined, dashes: Style = {}) => {
      // What a stroke has from the group around it is written on that.
      const usual = around ? paintsOf(around) : PAINTS
      for (const [p, is] of Object.entries({ ...paintsOf(s), ...dashes })) if (is === usual[p]) o.removeAttribute(p); else o.setAttribute(p, bare(is))
    }
    const strip = (o: Element) => { for (const name of o.getAttributeNames()) if (name.startsWith(OURS) || /^(class|style|role|color|font-.*|aria-.*|data-.*)$/.test(name)) o.removeAttribute(name) }
    for (const name of Object.keys(PAINTS)) copy.removeAttribute(name)
    strip(copy)
    for (const [i, e] of from.entries()) {
      const s = getComputedStyle(e), o = to[i]!
      if (!copy.contains(o)) continue
      strip(o)
      if (s.display === 'none') { o.remove(); continue }
      const around = e.parentNode === twin ? undefined : getComputedStyle(e.parentElement!), turn = turnOf(e, s)
      paint(o, s, around, dashesOf(e, s))
      o.removeAttribute('pathLength')
      // A style sheet can ask for these as well, and does not go along.
      for (const [name, is] of Object.entries({ 'filter': s.filter, 'clip-path': s.clipPath, 'mask': s.maskImage, 'marker-start': s.markerStart, 'marker-mid': s.markerMid, 'marker-end': s.markerEnd })) if (is !== 'none') o.setAttribute(name, inHex(is).replace(NAMED, 'url(#$1)'))
      if (s.opacity !== '1') o.setAttribute('opacity', s.opacity)
      if (turn) o.setAttribute('transform', turn)
      if (/^stop$/.test(e.localName)) { const [ink, share] = inkOf(s.stopColor, s.stopOpacity); o.setAttribute('stop-color', ink); o.setAttribute('stop-opacity', share) }
      if (e instanceof SVGTextElement) {
        const own = Object.fromEntries(['transform', 'opacity', 'clip-path', 'filter', 'mask'].flatMap(name => (o.hasAttribute(name) ? [[name, o.getAttribute(name)!]] : [])))
        within(o, lettersIn(e).map(({ from: holder, text, x, y }) => {
          const one = document.createElementNS(SVG, 'text'), style = getComputedStyle(holder)
          one.textContent = text
          for (const [name, value] of Object.entries({ 'x': x.join(' '), 'y': y.join(' '), 'font-family': style.fontFamily, 'font-size': bare(style.fontSize), 'font-weight': style.fontWeight, ...(style.fontStyle === 'normal' ? {} : { 'font-style': style.fontStyle }), ...(style.fontStretch === '100%' ? {} : { 'font-stretch': style.fontStretch }) })) one.setAttribute(name, value)
          paint(one, style, around)
          return one
        }), own)
      }
    }
    // Names that nothing asks for any more, and what only stood ready to be drawn elsewhere.
    const asked = new Set([...copy.querySelectorAll('*')].flatMap(e => e.getAttributeNames().flatMap(name => { const is = e.getAttribute(name) ?? ''; return /href$/.test(name) ? [is.slice(1)] : [...is.matchAll(NAMED)].map(m => m[1]!) })))
    for (const e of copy.querySelectorAll('[id]')) if (!asked.has(e.id)) { if (e.parentElement?.localName === 'defs' && ![...e.querySelectorAll('[id]')].some(k => asked.has(k.id))) e.remove(); else e.removeAttribute('id') }
    for (const e of copy.querySelectorAll('defs, symbol, metadata')) if (e.localName !== 'defs' || !e.childElementCount) e.remove()
    twin.remove()
    // The room between it and its own edge is no part of the drawing.
    const all = svg.getBoundingClientRect(), s = getComputedStyle(svg), taken = (side: string) => parseFloat(s.getPropertyValue(`padding-${side}`)) + parseFloat(s.getPropertyValue(`border-${side}-width`))
    const width = `${hundredth(Math.max(0, all.width - taken('left') - taken('right')))}`, height = `${hundredth(Math.max(0, all.height - taken('top') - taken('bottom')))}`
    if (!copy.hasAttribute('viewBox')) copy.setAttribute('viewBox', `0 0 ${width} ${height}`)
    copy.setAttribute('width', width)
    copy.setAttribute('height', height)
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
    let rows = 0, begin: DOMRect | undefined, last: DOMRect | undefined
    for (const r of range.getClientRects()) if (r.width > 0) { begin ??= r; if (!last || r.top > last.top + last.height / 2) rows++; last = r }
    return begin && last ? [{ text, rows, at: areaOf(range.getBoundingClientRect()), tall: hundredth(last.height), ...(rows > 1 ? { from: areaOf(begin).x, to: hundredth(last.right + scrollX) } : {}) }] : []
  }
  // Nobody can ask how large these were asked to be, so it is read from the rules that reach them.
  /** The sides that a declaration speaks of, in the order of its values. */
  const STANDS: Readonly<Record<string, readonly string[]>> = {
    top: ['top'], right: ['right'], bottom: ['bottom'], left: ['left'], width: ['width'], height: ['height'], 'inline-size': ['width'], 'block-size': ['height'],
    inset: ['top', 'right', 'bottom', 'left'], 'inset-block': ['top', 'bottom'], 'inset-block-start': ['top'], 'inset-block-end': ['bottom'], 'inset-inline': ['left', 'right'], 'inset-inline-start': ['left'], 'inset-inline-end': ['right'],
  }
  // CSSOM has already parsed the rule. A quoted attribute, an escape or
  // a nested selector list can still contain a comma inside one selector.
  const apart = (list: string): string[] => {
    const all: string[] = []
    let start = 0, depth = 0, quote = ''
    for (let i = 0; i < list.length; i++) {
      const ch = list[i]!
      if (ch === '\\') { i++; continue }
      if (quote) { if (ch === quote) quote = ''; continue }
      if (ch === '"' || ch === "'") quote = ch
      else if (ch === '(' || ch === '[') depth++
      else if (ch === ')' || ch === ']') depth--
      else if (ch === ',' && depth === 0) { all.push(list.slice(start, i)); start = i + 1 }
    }
    all.push(list.slice(start))
    return all
  }
  const rules = readRules(MARK, value => value).rules.filter(({ on }) => on), besides = rules.flatMap(({ selector, sets }) => apart(selector).flatMap(one => {
    const [, of = '', side] = /^\s*(.*?)::?(before|after|marker|(?:-webkit-input-)?placeholder|-webkit-progress-(?:bar|value))\s*$/s.exec(one) ?? []
    return side ? [{ of: of && !/[\s>+~]$/.test(of) ? of : `${of}*`, side: `::${side}`, sets }] : []
  }))
  const reaches = (e: Element, selector: string) => { try { return e.matches(selector) } catch { return false } }
  // A browser may have already replaced attr() by a quoted string in
  // computed style. Reuse the words only when the declarations agree.
  const literalContent = (e: Element, side: string, content: string): boolean => {
    if (!/^(?:"(?:[^"\\]|\\.)*"\s*)+$/s.test(content)) return false
    let found = false
    for (const { of, side: its, sets } of besides) {
      const declared = sets['content']
      if (declared === undefined || its !== side || !reaches(e, of)) continue
      if (declared.replace(/\s*!important$/, '') !== content) return false
      found = true
    }
    return found
  }
  const asksBeside = (e: Element, side: string, s: CSSStyleDeclaration): Style => {
    const said = new Map<string, string>()
    for (const { of, side: its, sets } of besides) if (its === side && reaches(e, of)) for (const [name, value] of Object.entries(sets)) {
      const each = value.replace(/\s*!important$/, '').match(/(?:[^\s(]|\((?:[^()]|\([^()]*\))*\))+/g) ?? []
      STANDS[name]?.forEach((p, i) => said.set(p, each[i] ?? each[i - 2] ?? each[0] ?? value))
    }
    return Object.fromEntries([...said].flatMap(([p, is]) => (is === 'auto' ? [] : [[p, s.getPropertyValue(p)]])))
  }
  const numbers = openNumbers(), drawings: LayoutBox[] = []
  const beside = (e: Element, side: '::before' | '::after'): readonly LayoutBox[] => {
    const s = getComputedStyle(e, side)
    if (s.content === 'none' || s.content === 'normal' || s.display === 'none') return []
    numbers.meet(s)
    const { text, left } = numbers.written(e, s.content), style = wears(s)
    return [{
      tag: side, style, asked: asksBeside(e, side, s), attributes: left ? { content: left } : {}, ...behind(style),
      ...(text && literalContent(e, side, s.content) ? { literalContent: true as const } : {}), kids: text ? [{ text, rows: 1 }] : [],
    }]
  }
  const heldIn = (e: Element, s: CSSStyleDeclaration): readonly (LayoutBox | Words)[] => [
    ...pointOf(e, s, { numbers, pen: cell, wears, hex, areaOf, literalContent }),
    ...beside(e, '::before'),
    ...[...e.childNodes].flatMap((n): readonly (LayoutBox | Words)[] => (n instanceof Text ? wordsOf(n, s) : !(n instanceof Element) || n.localName === 'wbr' ? [] : n.localName === 'br' ? [BREAK] : boxOf(n))),
    ...beside(e, '::after'),
  ]
  /** The colours of a control that are of none of its own styles. */
  const inked = (e: Element, { accentColor }: CSSStyleDeclaration): Style => ({
    ...((e instanceof HTMLInputElement || e instanceof HTMLTextAreaElement) && e.placeholder ? { 'placeholder-color': hintOf(e, besides.filter(({ of, side }) => side.endsWith('placeholder') && reaches(e, of)).map(({ sets }) => sets), hex) } : {}),
    ...(e instanceof HTMLInputElement && accentColor !== 'auto' ? { 'accent-color': hex(accentColor) } : {}),
  })
  const barOf = (e: HTMLProgressElement) => barIn(e, areaOf(e.getBoundingClientRect()), rules.filter(({ selector }) => reaches(e, selector)), besides.filter(({ of }) => reaches(e, of)), () => ({ style: wears(getComputedStyle(e)), asked: asks(e) }))
  /** What nobody sees because the part around it is closed. */
  const HIDDEN = 'details:not([open]) > :not(summary), details:not([open]) > :not(summary) *'
  /** Of those that have one name no more than one is open, so it goes without its own for as long. What moves as it opens has come to its end. */
  const otherwiseOf = (part: HTMLDetailsElement): LayoutBox | undefined => {
    const name = part.getAttribute('name'), turn = () => { part.toggleAttribute('open'); settleAll() }
    part.removeAttribute('name')
    turn()
    const [box] = numbers.aside(() => lyingFlat(part, () => boxOf(part, true)))
    turn()
    if (name !== null) part.setAttribute('name', name)
    return box
  }
  const boxOf = (e: Element, isOther = false): readonly LayoutBox[] => {
    const s = getComputedStyle(e)
    if (UNSEEN.test(e.localName) || s.display === 'none') return []
    const otherwise = e instanceof HTMLDetailsElement && !isOther && !e.matches(HIDDEN) && e.querySelector(':scope > summary') ? otherwiseOf(e) : undefined
    numbers.meet(s)
    const mark = e.getAttribute(MARK), svg = e instanceof SVGSVGElement, attributes = { ...Object.fromEntries(e.getAttributeNames().filter(name => !name.startsWith(OURS) && !NOWHERE.test(name)).map(name => [name, e.getAttribute(name) ?? ''])), ...stateOf(e, MARK), ...inked(e, s) }
    // An element in a text has a piece in each of its lines.
    const isWhole = svg || !/^(inline|contents|ruby)$/.test(s.display) || e.getClientRects().length === 1, style = seenOf(e, wears(s, turned.get(e)?.as)), offers = offersOf(e), tall = lineOf(e)
    const box: LayoutBox = {
      ...(mark === null ? {} : { mark }), tag: e.localName, ...(isWhole ? { at: areaOf(e.getBoundingClientRect()) } : {}), style, asked: asks(e), attributes, ...(offers ? { offers } : {}), ...(tall === undefined ? {} : { tall: hundredth(tall) }),
      ...(svg ? { drawing: drawingOf(e) } : {}), ...behind(style), ...(otherwise ? { otherwise } : {}), kids: e instanceof HTMLProgressElement ? barOf(e) : svg || WHOLE.test(e.localName) ? [] : numbers.inside(() => heldIn(e, s)),
    }
    if (svg) drawings.push(box)
    return [box]
  }
  const root = document.documentElement, page = lyingFlat(document.body, () => boxOf(document.body))
  document.adoptedStyleSheets.pop()
  await Promise.all([...pictures].map(async ([address, places]) => {
    const file = new Image()
    file.src = address
    const size = await file.decode().then(() => ({ w: file.naturalWidth, h: file.naturalHeight }), () => null)
    for (const { files, index } of places) files[index] = size
  }))
  await Promise.all(drawings.map(async box => Object.assign(box, await filteredOf(box))))
  return { tag: 'html', at: { x: 0, y: 0, w: innerWidth, h: root.scrollHeight }, style: wears(getComputedStyle(root)), asked: {}, attributes: { lang: root.lang }, kids: page }
}
readLayout.uses = [backgroundUrls, readRules, settleAll, openNumbers, pointOf, stateOf, offersOf, lineOf, seenOf, hintOf, barIn, filteredOf]
