// What every element wears: the rules of the style sheets that apply to it, and
// what they come to. A change of a drawing is told and explained with this.
// Runs inside the laid-out page.
import type { Placed } from './nodes.ts'
import { type Rule, readRules } from './rules.ts'
import { readSaid } from './said.ts'

type Style = Readonly<Record<string, string>>

/** Elements that look alike share one. */
export interface Dress {
  /** What the styles come to, without what every element begins with. Spaces of letters and lines are in em. */
  readonly style: Style
  /** The same of what the styles draw before and after what is inside it, with how large that is and how far it is put aside. */
  readonly before?: Style
  readonly after?: Style
  /** Places in the list of rules that apply to it, or to something without a mark inside it. */
  readonly rules: readonly number[]
}

/** In px of the page. */
export type Line = readonly [left: number, right: number, baseline: number]

export interface Look {
  /** Its place in the list of dresses. */
  readonly dress: number
  readonly attributes: Readonly<Record<string, string>>
  /** All of its own words, where `Placed` holds only the first of them. */
  readonly words?: string
  /** From where to where of the text of the page stands in it, in its own words or in those of an element in it. */
  readonly holds?: readonly [from: number, to: number]
  /** What is written in it without a mark, such as a line break or the strokes of a drawing, as a hash. */
  readonly inner?: string
  /** How those strokes are painted, as another. */
  readonly paints?: string
  /** The custom properties that are named in the markup inside it, where no element has a mark. */
  readonly uses?: readonly string[]
  /** The ids of all that it shows from elsewhere, in its styles or in the strokes of a drawing, and the colour that these can take from it. */
  readonly shows?: readonly string[]
  readonly colour?: string
  /** Where the first line of its own words stands. */
  readonly line?: Line
  /** How it sets what it holds in rows and columns, such as "grid 3 row none" for three columns, if it does. */
  readonly lays?: string
  /** By what it sits in such a row or column itself, such as "center", and what is in a cell of a table in that. */
  readonly sits?: { readonly x?: string; readonly y?: string }
  /** How it was asked to take its room and to give it to what it holds, without what every element begins with: `width` can be `50%` here. None for one without a box. */
  readonly takes?: Style
  /** What `Placed` says of all others, for one that is not drawn or has no box itself, such as by `display: contents`. */
  readonly bare?: Pick<Placed, 'tag' | 'within' | 'words'>
}

/** Something that is written once and shown elsewhere by its id, such as a symbol, a gradient, a pattern or a mask. */
export interface Shared {
  readonly id: string
  /** The mark of the element that it is written in. */
  readonly home: string
  /** How it is written, as a hash, and how it is painted, as another. */
  readonly is: string
  readonly paints: string
  /** Something in it has the colour of the place where it is shown. */
  readonly borrows: boolean
  /** The ids of all that it shows itself. */
  readonly shows: readonly string[]
}

export interface Worn {
  readonly rules: readonly Rule[]
  readonly dresses: readonly Dress[]
  /** By the mark of the element. The page itself has two, `html` and `body`. */
  readonly looks: Readonly<Record<string, Look>>
  /** All that can be read on the page, as in `said.ts`. */
  readonly text: string
  /** All that something on the page shows by its id. */
  readonly shared: readonly Shared[]
}

/** What each property is where nothing sets it. What an element comes to is kept only where that is something else. */
export interface Begins { readonly letters: Style; readonly paint: Style; readonly room: Style }
export const BEGINS: Begins = {
  /** These are read only where there are words. */
  letters: {
    'color': '', 'font-family': '', 'font-size': '', 'font-weight': '400', 'font-style': 'normal', 'font-stretch': '100%',
    'font-variation-settings': 'normal', 'font-feature-settings': 'normal', 'font-variant-numeric': 'normal', 'font-variant-caps': 'normal',
    'line-height': 'normal', 'letter-spacing': 'normal', 'word-spacing': '0px', 'text-indent': '0px', 'text-align': 'start', 'text-transform': 'none',
    'text-decoration-line': 'none', 'text-decoration-style': 'solid', 'text-decoration-thickness': 'auto', 'text-underline-offset': 'auto', 'text-shadow': 'none',
    'writing-mode': 'horizontal-tb', 'white-space-collapse': 'collapse', 'text-wrap-mode': 'wrap', 'text-wrap-style': 'auto', 'word-break': 'normal',
    '-webkit-text-stroke-width': '0px',
  },
  paint: {
    'background-color': '', 'background-image': 'none', 'background-size': 'auto', 'background-position': '0% 0%', 'background-repeat': 'repeat', 'background-clip': 'border-box',
    'border-image-source': 'none', 'box-shadow': 'none', 'display': 'block', 'position': 'static', 'float': 'none', 'opacity': '1', 'visibility': 'visible', 'z-index': 'auto',
    'rotate': 'none', 'scale': 'none', 'zoom': '1', 'filter': 'none', 'backdrop-filter': 'none', 'mix-blend-mode': 'normal',
    'clip-path': 'none', 'mask-image': 'none', 'object-fit': 'fill', 'object-position': '50% 50%', 'overflow-x': 'visible', 'overflow-y': 'visible', 'text-overflow': 'clip',
  },
  /** The ground of every page puts a border inside the width that it was asked for. */
  room: {
    'box-sizing': 'border-box', 'width': 'auto', 'height': 'auto', 'min-width': 'auto', 'min-height': 'auto', 'max-width': 'none', 'max-height': 'none', 'aspect-ratio': 'auto',
    'padding-top': '0px', 'padding-right': '0px', 'padding-bottom': '0px', 'padding-left': '0px', 'margin-top': '0px', 'margin-right': '0px', 'margin-bottom': '0px', 'margin-left': '0px',
    'flex-grow': '0', 'flex-shrink': '1', 'flex-basis': 'auto', 'order': '0', 'align-self': 'auto', 'justify-self': 'auto',
    'row-gap': 'normal', 'column-gap': 'normal', 'justify-content': 'normal', 'align-items': 'normal', 'align-content': 'normal',
    'top': 'auto', 'right': 'auto', 'bottom': 'auto', 'left': 'auto', 'translate': 'none', '-webkit-line-clamp': 'none',
  },
}

/** The first two attributes hold the mark of an element and the parts that draw it. The names of all that the engine writes begin with the third, and are not told. */
export function readWorn(MARK: string, OF: string, OURS: string, { letters: LETTERS, paint: PAINT, room: ROOM }: Begins): Worn {
  const LONG = 100, MOST_WORDS = 200   // As in nodes.ts.
  const IN_EM = new Set(['line-height', 'letter-spacing', 'word-spacing', 'text-indent']), HUES = new Set(['color', 'background-color']), TINTED = /^(.*-shadow|(backdrop-)?filter)$/
  const PAINTS = [
    'fill', 'fill-opacity', 'stroke', 'stroke-width', 'stroke-opacity', 'stroke-dasharray', 'stroke-dashoffset', 'stroke-linecap', 'stop-color',
    'opacity', 'transform', 'rotate', 'display',
  ]

  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const drawn = (css: string) => { cell.clearRect(0, 0, 1, 1); cell.fillStyle = '#000'; cell.fillStyle = css; cell.fillRect(0, 0, 1, 1); return [...cell.getImageData(0, 0, 1, 1).data] }
  const read = new Map<string, string>()
  const hex = (css: string): string => {
    let known = read.get(css)
    if (known === undefined) {
      const share = drawn(css)[3]!, solid = share === 255
      // Of a colour that lets much through a canvas keeps a few steps only, so it is read from the same text without its share, as in nodes.ts.
      const rgb = drawn(solid ? css : css.replace(/(?:,| \/) [\d.]+\)$/, ')')).slice(0, 3)
      known = share === 0 ? '' : `#${[...rgb, ...(solid ? [] : [share])].map(v => v.toString(16).padStart(2, '0')).join('')}`
      read.set(css, known)
    }
    return known
  }
  const hash = (text: string): string => {
    let h = 0x811c9dc5, k = 0
    for (let i = 0; i < text.length; i++) { h = Math.imul(h ^ text.charCodeAt(i), 0x01000193); k = Math.imul(k ^ h, 0x5bd1e995) + i | 0 }
    return (h >>> 0).toString(36) + (k >>> 0).toString(36)
  }
  /** A long value is known by its hash. As somebody wrote it, it stays whole but for the bytes of a picture: it names what it is made of. */
  const short = (value: string) => (value.length > LONG ? `${value.slice(0, LONG / 4)}… ${hash(value)}` : value)
  const whole = (value: string) => value.replace(/data:[^"')\s]+/g, picture => (picture.length > LONG ? `${picture.slice(0, LONG / 4)}… ${hash(picture)}` : picture))

  const comes = (s: CSSStyleDeclaration, worded: boolean): Record<string, string> => {
    const style: Record<string, string> = {}, size = parseFloat(s.fontSize)
    for (const [property, begins] of Object.entries(worded ? { ...LETTERS, ...PAINT } : PAINT)) {
      let is = s.getPropertyValue(property)
      if (HUES.has(property)) is = hex(is)
      // Colours in a longer value are kept as those that stand alone, so that they are told by their names, too.
      else if (TINTED.test(property)) is = is.replace(/\b(?:rgba?|(?:ok)?lab|(?:ok)?lch|color)\([^()]*\)/g, colour => hex(colour) || 'transparent')
      else if (IN_EM.has(property) && is.endsWith('px') && is !== begins) is = `${Math.round((parseFloat(is) / size) * 1000) / 1000}em`
      if (is !== begins) style[property] = short(is)
    }
    /** What is the same on all sides is told once. */
    const around = (name: string, sides: readonly string[], one: (side: string) => string, plain: string) => {
      const all = sides.map(one)
      if (all.every(v => v === all[0])) { if (all[0] !== plain) style[name] = all[0]! }
      else sides.forEach((side, i) => { if (all[i] !== plain) style[`${name}-${side}`] = all[i]! })
    }
    around('border', ['top', 'right', 'bottom', 'left'], side => {
      const line = s.getPropertyValue(`border-${side}-style`), width = s.getPropertyValue(`border-${side}-width`)
      return line === 'none' || width === '0px' ? 'none' : `${width} ${line} ${hex(s.getPropertyValue(`border-${side}-color`)) || 'transparent'}`
    }, 'none')
    around('radius', ['top-left', 'top-right', 'bottom-right', 'bottom-left'], corner => s.getPropertyValue(`border-${corner}-radius`), '0px')
    if (s.outlineStyle !== 'none') style['outline'] = `${s.outlineWidth} ${s.outlineStyle} ${hex(s.outlineColor)}${s.outlineOffset === '0px' ? '' : ` ${s.outlineOffset} away`}`
    if (s.columnRuleStyle !== 'none') style['column-rule'] = `${s.columnRuleWidth} ${s.columnRuleStyle} ${hex(s.columnRuleColor)}`
    if (worded && s.textDecorationLine !== 'none') style['text-decoration-color'] = hex(s.textDecorationColor)
    if (worded && s.webkitTextFillColor !== s.color) style['-webkit-text-fill-color'] = hex(s.webkitTextFillColor)
    if (s.display === 'list-item' && s.listStyleType !== 'none') style['list-style-type'] = s.listStyleType
    // Where it lies says where it was moved to. Only how it is turned and stretched is part of its look.
    const turned = /^matrix\(([^,]+, [^,]+, [^,]+, [^,]+),/.exec(s.transform)?.[1]
    if (turned && turned !== '1, 0, 0, 1') style['transform'] = turned
    return style
  }

  const { rules, applied } = readRules(MARK, whole), { text, spans } = readSaid(MARK), range = document.createRange()
  const tenth = (n: number) => Math.round(n * 10) / 10
  /** The first line of its own words, measured as `words.ts` does. */
  const lineOf = (e: Element, s: CSSStyleDeclaration): Line | undefined => {
    const words = [...e.childNodes].find((n): n is Text => n instanceof Text && !!n.data.trim())
    if (!words || s.writingMode !== 'horizontal-tb') return undefined
    range.selectNodeContents(words)
    const line = [...range.getClientRects()].find(r => r.width > 0)
    if (!line) return undefined
    cell.font = `${s.fontStyle} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`
    const m = cell.measureText('x'), tall = m.fontBoundingBoxAscent + m.fontBoundingBoxDescent, TURNED = 0.1
    if (Math.abs(line.height - tall) > tall * TURNED) return undefined
    return [tenth(line.left + scrollX), tenth(line.right + scrollX), tenth(line.top + scrollY + m.fontBoundingBoxAscent)]
  }
  const dresses: Dress[] = [], placeOf = new Map<string, number>()
  const dressed = (dress: Dress): number => {
    const key = JSON.stringify(dress), at = placeOf.get(key) ?? dresses.length
    if (at === dresses.length) { dresses.push(dress); placeOf.set(key, at) }
    return at
  }
  /** How far the styles put something aside that has no box to be measured. */
  const aside = (s: CSSStyleDeclaration) => {
    const to = new DOMMatrix(s.transform === 'none' ? '' : s.transform), free = s.position !== 'static', px = (value: string) => parseFloat(value) || 0
    return { x: `${tenth(px(s.marginLeft) + (free ? px(s.left) : 0) + to.e)}px`, y: `${tenth(px(s.marginTop) + (free ? px(s.top) : 0) + to.f)}px` }
  }
  const beside = (e: Element, side: '::before' | '::after') => {
    const s = getComputedStyle(e, side)
    if (s.content === 'none' || s.content === 'normal' || s.display === 'none') return {}
    return { [side.slice(2)]: { content: whole(s.content), width: s.width, height: s.height, ...aside(s), ...comes(s, /[^"'\s]/.test(s.content)) } }
  }
  const UNSEEN = /^(style|script|template)$/
  /** What stands in each element without a mark of its own. */
  const unmarked = new Map<Element, Element[]>()
  for (const c of document.body.querySelectorAll(`:not([${MARK}])`)) {
    if (UNSEEN.test(c.localName)) continue
    const e = c.closest(`[${MARK}]`), all = e && unmarked.get(e)
    if (all) all.push(c)
    else if (e) unmarked.set(e, [c])
  }
  /** Its words are not those of what holds it. */
  const apart = (n: Node) => !(n instanceof Element) || n.hasAttribute(MARK) || UNSEEN.test(n.localName) || n === document.head || n === document.body
  /** The words that are written in an element itself, or in one that the browser added to it, such as tbody. They are put together as in nodes.ts. */
  const wordsIn = (e: Element): string => {
    const left: Node[] = [e]
    let text = ''
    for (let next = left.pop(); next; next = left.pop()) {
      if (next instanceof Text) { const said = next.data.replace(/\s+/g, ' '); if (said.trim()) text += (text && !text.endsWith(' ') && !said.startsWith(' ') ? ' ' : '') + said }
      else if (next === e || !apart(next)) for (let i = next.childNodes.length; i--;) left.push(next.childNodes[i]!)
    }
    return text.trim()
  }
  /** The ids that an element names to show what stands there: with a link, as `use` and gradients do, or in its styles. */
  const showing = (e: Element, s = getComputedStyle(e)): string[] => {
    const link = e instanceof SVGElement && e.localName !== 'a' ? e.getAttribute('href') ?? e.getAttribute('xlink:href') ?? '' : ''
    const styled = ['fill', 'stroke', 'clip-path', 'mask-image', 'filter', 'backdrop-filter', 'marker-start', 'marker-mid', 'marker-end'].map(p => s.getPropertyValue(p)).join(' ')
    return [...(link.startsWith('#') ? [link.slice(1)] : []), ...[...styled.matchAll(/url\("#([^"]+)"\)/g)].map(m => m[1]!)]
  }
  /** How something without a mark is painted. */
  const paint = (e: Element) => {
    const s = getComputedStyle(e), lettered = e.localName === 'text' || e.localName === 'tspan'
    return [...PAINTS, ...(lettered ? ['font-size', 'font-family', 'font-weight'] : [])].map(p => s.getPropertyValue(p)).join(' ')
  }
  interface Rows { readonly lays: string; readonly x?: string; readonly y?: string }
  const rows = new Map<Element, Rows | undefined>()
  /** How an element sets what it holds in rows and columns, and by what this sits there unless it says so itself. */
  const rowsOf = (e: Element): Rows | undefined => {
    if (rows.has(e)) return rows.get(e)
    const s = getComputedStyle(e), isColumn = s.flexDirection.startsWith('column')
    const is = /flex$/.test(s.display) ? { lays: `flex ${s.flexDirection} ${s.flexWrap}`, ...(isColumn ? { x: s.alignItems } : { y: s.alignItems }) }
      : /grid$/.test(s.display) ? { lays: `grid ${s.gridTemplateColumns.match(/[\d.]+px/g)?.length ?? 0} ${s.gridAutoFlow} ${short(s.gridTemplateAreas)}`, x: s.justifyItems, y: s.alignItems } : undefined
    rows.set(e, is)
    return is
  }
  const sitsIn = (e: Element, s: CSSStyleDeclaration): Look['sits'] => {
    if (s.display === 'table-cell') return { y: s.verticalAlign }
    let above = e.parentElement
    while (above && getComputedStyle(above).display === 'contents') above = above.parentElement
    const by = above && !/absolute|fixed/.test(s.position) ? rowsOf(above) : undefined, own = (self: string, all: string) => (self === 'auto' ? all : self)
    return by && { ...(by.x ? { x: own(by.y ? s.justifySelf : s.alignSelf, by.x) } : {}), ...(by.y ? { y: own(s.alignSelf, by.y) } : {}) }
  }
  /** A share of something else stays one here. Only what it keeps free inside is told as it came out, since that is measured from its edge. */
  const takesOf = (e: Element, s: CSSStyleDeclaration): Record<string, string> => {
    const asked = e.computedStyleMap(), takes: Record<string, string> = {}
    for (const [property, begins] of Object.entries(ROOM)) {
      const is = property.startsWith('padding') ? s.getPropertyValue(property) : asked.get(property)?.toString() ?? begins
      if (is !== begins) takes[property] = is
    }
    return takes
  }
  /** A field of a form can be named "attributes", and hides those of the form from whoever asks the form. The name of a slot shows nowhere, and is left only where no part takes the element. */
  const attributesOf = (e: Element) => e.getAttributeNames().filter(name => !name.startsWith(OURS) && name !== 'data-eyes' && name !== 'slot').map(name => [name, e.getAttribute(name) ?? ''] as const)
  /** And how it is written. */
  const source = (e: Element) => [e.localName, ...attributesOf(e).map(a => a.join('=')), e.childElementCount ? '' : e.textContent].join(' ')
  const kept = (all: readonly (readonly [string, string])[]): Record<string, string> => Object.fromEntries(all.map(([name, value]) => [name, whole(value)]))
  const looks: Record<string, Look> = {}
  for (const e of [document.documentElement, document.body, ...document.body.querySelectorAll(`[${MARK}]`)]) {
    const mark = e.getAttribute(MARK) ?? e.localName, s = getComputedStyle(e), svg = e.localName === 'svg'
    const inner = unmarked.get(e) ?? [], own = svg ? '' : wordsIn(e), first = looks[mark]
    // A part whose markup begins with several elements is one thing; the first one speaks for it, and has the words of all.
    if (first) { if (first.bare) looks[mark] = { ...first, bare: { ...first.bare, words: `${first.bare.words} ${own.slice(0, MOST_WORDS)}`.trim() } }; continue }
    const uses = [...new Set(inner.flatMap(c => attributesOf(c).flatMap(([, value]) => value.match(/--[\w\u0080-\uffff-]+(?=\s*[,)])/g) ?? [])))]
    const line = own ? lineOf(e, s) : undefined, holds = spans.get(mark), shows = [...new Set([...showing(e, s), ...(svg ? inner.flatMap(c => showing(c)) : [])])]
    const style = comes(s, !!own)
    // Every element has it from what holds it, and only these are drawn with it.
    if (/^(input|progress)$/.test(e.localName) && s.accentColor !== 'auto') style['accent-color'] = hex(s.accentColor)
    const lays = rowsOf(e)?.lays, sits = sitsIn(e, s)
    const box = e.getBoundingClientRect(), bare = !(box.width || box.height) || !e.checkVisibility({ visibilityProperty: true, opacityProperty: true })
    looks[mark] = {
      dress: dressed({ style, ...beside(e, '::before'), ...beside(e, '::after'), rules: [...(applied.get(mark) ?? [])] }),
      attributes: kept(attributesOf(e)),
      ...(own.length > MOST_WORDS ? { words: own } : {}),
      ...(holds ? { holds } : {}),
      ...(uses.length ? { uses } : {}),
      ...(shows.length ? { shows, colour: hex(s.color) } : {}),
      ...(line ? { line } : {}),
      ...(lays ? { lays } : {}),
      ...(sits ? { sits } : {}),
      ...(bare ? {} : { takes: takesOf(e, s) }),
      ...(bare ? { bare: { tag: e.localName, within: e.parentElement?.closest(`[${MARK}]`)?.getAttribute(MARK) ?? undefined, words: own.slice(0, MOST_WORDS) } } : {}),
      ...(inner.length ? { inner: hash(inner.map(source).join('\n')) } : {}),
      ...(svg ? { paints: hash(inner.map(paint).join('\n')) } : {}),
    }
  }
  const shared: Shared[] = [], named = new Set(Object.values(looks).flatMap(l => l.shows ?? []))
  const CURRENT = /currentcolor/i, ruled = (mark: string) => [...applied.get(mark) ?? []].some(i => Object.values(rules[i]!.sets).some(value => CURRENT.test(value)))
  // What is found is walked, too, since it can show something itself.
  for (const id of named) {
    const e = document.getElementById(id)
    if (!e) continue
    const all = [e, ...e.querySelectorAll('*')], written = all.map(source).join('\n'), home = e.closest(`[${MARK}]`)?.getAttribute(MARK) ?? '', shows = [...new Set(all.flatMap(c => showing(c)))]
    for (const more of shows) named.add(more)
    shared.push({ id, home, is: hash(written), paints: hash(all.map(paint).join('\n')), borrows: CURRENT.test(written) || ruled(home), shows })
  }
  return { rules, dresses, looks, text, shared }
}
readWorn.uses = [readRules, readSaid]
