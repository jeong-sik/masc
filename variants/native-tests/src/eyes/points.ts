// What a browser puts before a thing of a list and before the title of a part
// that opens: a dot, a triangle, a number, or what the styles write there.
// Nobody can ask where that lies, so it is reckoned as the browser does it, in
// core/layout/list/{list_marker,unpositioned_list_marker}.cc and
// core/paint/text_fragment_painter.cc.
// Runs inside the laid-out page, so it holds everything it uses.
import type { Area, LayoutBox, Style } from './layout.ts'
import type { Numbers } from './numbers.ts'

/** What the reader of the page has for it. `pen` measures letters. */
interface Reader {
  readonly numbers: Numbers
  readonly literalContent: (e: Element, side: string, content: string) => boolean
  readonly pen: CanvasRenderingContext2D
  readonly wears: (s: CSSStyleDeclaration) => Style
  readonly hex: (css: string) => string
  readonly areaOf: (r: DOMRect) => Area
}

export function pointOf(e: Element, s: CSSStyleDeclaration, { numbers, pen, wears, hex, areaOf, literalContent }: Reader): readonly LayoutBox[] {
  const point = getComputedStyle(e, '::marker'), kind = s.listStyleType, isOwn = point.content !== 'normal', isPicture = !isOwn && s.listStyleImage !== 'none'
  if (!s.display.includes('list-item') || point.content === 'none' || (!isOwn && !isPicture && kind === 'none')) return []
  const n = (value: string) => parseFloat(value) || 0, px = (value: number) => `${Math.round(value * 100) / 100}px`, hangs = s.listStylePosition !== 'inside'
  /** How far the letters of a font reach above their line, and from their highest to their lowest. */
  const reachOf = (of: CSSStyleDeclaration, around: Element) => {
    // Which font `sans-serif` is goes by the language. TypeScript does not know yet that a pen has one.
    Object.assign(pen, { lang: around.closest<HTMLElement>('[lang]')?.lang ?? '', font: [of.fontStyle, of.fontWeight, of.fontSize, of.fontFamily].join(' ') })
    const { fontBoundingBoxAscent: above, fontBoundingBoxDescent: below, width } = pen.measureText(' '), up = Math.round(above)
    return { up, high: up + Math.round(below), space: width }
  }

  // It stands on the line of the first words in there, however deep those lie.
  const edge = e.getBoundingClientRect(), left = edge.left + n(s.borderLeftWidth), top = edge.top + n(s.borderTopWidth), begins = left + n(s.paddingLeft)
  const walk = document.createTreeWalker(e, NodeFilter.SHOW_TEXT), range = document.createRange()
  let first: DOMRect | undefined
  while (!first && walk.nextNode()) { range.selectNodeContents(walk.currentNode); first = [...range.getClientRects()].find(r => r.width > 0) }
  const holder = first && walk.currentNode.parentElement!, above = holder && first ? first.top + reachOf(getComputedStyle(holder), holder).up : undefined
  const { up, high, space } = reachOf(point, e), size = n(point.fontSize), lead = n(s.lineHeight) || high, line = above ?? top + n(s.paddingTop) + (lead - high) / 2 + up

  if (!isOwn && !isPicture && /^(disc|circle|square|disclosure-(open|closed))$/.test(kind)) {
    const ink = hex(point.color), opens = kind.startsWith('disclosure'), third = Math.floor((up * 2) / 3)
    const side = opens ? size * 0.66 : Math.floor((third + 1) / 2), lower = opens ? up - side : Math.floor((3 * (up - third)) / 2)
    // The line of a circle goes along its edge, half of it outside.
    const rim = kind === 'circle' ? 0.5 : 0, wide = side + 2 * rim, far = opens ? side + 8 : third + 7, room = opens ? size * 0.4 : size + 1
    // One that hangs beside its thing keeps off the edge of that, however far in the words begin.
    const x = (hangs ? edge.left - far : first && !/start|left|justify/.test(s.textAlign) ? first.left - room - side : begins) - rim, y = line - up + lower - rim
    const round = Object.fromEntries(['top-left', 'top-right', 'bottom-right', 'bottom-left'].map(corner => [`border-${corner}-radius`, '50%']))
    const rimmed = Object.fromEntries(['top', 'right', 'bottom', 'left'].flatMap(one => [[`border-${one}-width`, '1px'], [`border-${one}-style`, 'solid'], [`border-${one}-color`, ink]]))
    const sizes = { width: px(wide), height: px(wide) }, seen = `fill="${ink.slice(0, 7)}"${ink.length > 7 ? ` fill-opacity="${Math.round((parseInt(ink.slice(7), 16) / 255) * 100) / 100}"` : ''}`
    return [{
      tag: '::marker', at: areaOf(new DOMRect(x, y, wide, wide)), kids: [],
      style: { ...sizes, ...(s.pointerEvents === 'none' ? { 'pointer-events': 'none' } : {}), ...(hangs ? { 'position': 'absolute' } : { 'display': 'inline-block', 'vertical-align': px(up - lower - side - rim) }), ...(opens ? {} : kind === 'circle' ? { ...rimmed, ...round } : { 'background-color': ink, ...(kind === 'disc' ? round : {}) }) },
      asked: { ...sizes, ...(hangs ? { left: px(x - left), top: px(y - top) } : {}) }, attributes: opens ? { class: 'triangle' } : {},
      ...(opens ? { drawing: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="${sizes.width.slice(0, -2)}" height="${sizes.height.slice(0, -2)}"><path d="${kind === 'disclosure-open' ? 'M0 7H100L50 93Z' : 'M0 0L86 50L0 100Z'}" ${seen}/></svg>` } : {}),
    }]
  }

  const { text, left: lost, literal: fixed } = isOwn
    ? { ...numbers.written(e, point.content), literal: literalContent(e, '::marker', point.content) }
    : isPicture ? { text: '', left: s.listStyleImage, literal: false } : numbers.point(e, kind)
  const attributes: Style = lost ? { content: lost } : {}
  const style: Style = { ...wears(point), 'line-height': s.lineHeight }, held = (words: string) => (words ? [{ text: words, rows: 1, tall: high }] : [])
  const literal = fixed ? { literalContent: true as const } : {}
  if (!hangs) return [{ tag: '::marker', ...literal, style: { ...style, 'display': 'inline' }, asked: {}, attributes, kids: held(text) }]
  // Its last space keeps it away from what it stands before, and ends where that begins.
  const shown = text.trimEnd(), track = n(point.letterSpacing)
  return [{
    tag: '::marker', ...literal, style: { ...style, 'position': 'absolute', 'padding-right': px((text.length - shown.length) * (space + track) + n(s.borderLeftWidth)), 'text-wrap-mode': 'nowrap' }, attributes, kids: held(shown),
    asked: { right: '100%', top: px(line - up - (lead - high) / 2 - top) },
  }]
}
