// How the letters of an element are set: turned and stretched, in which font
// and in which colour. Runs inside the page.
import type { Inside, Paint } from './inside.ts'

/** How a line was set, so that it can be set again on a canvas: `place` takes a letter from the start of its baseline to the page. */
export interface Setting {
  /** Of a canvas that stands in the page as long as it is read. */
  readonly sheet: CanvasRenderingContext2D
  readonly words: string; readonly font: string; readonly spacing: string; readonly gap: string
  /** In Arabic the full stop of a line stands at its left. */
  readonly direction: 'ltr' | 'rtl'
  readonly place: readonly [number, number, number, number, number, number]
}

/** Where the letters of a line lie, how much lies between two of its words, how to set them again, and what its digits are like. Only the first is known where a canvas cannot set them. */
export interface Laid {
  readonly ink: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
  readonly space: number
  readonly setting: Setting | undefined
  /** Of large ones that all have one width: `apart` where they give it to the comma or the point of a number too. */
  readonly digits: 'even' | 'apart' | null
}

/** What letters are drawn in, after everything half clear around them, and how much of it shows, from 0 to 1. */
export interface Tint { readonly colour: string; readonly strength: number }

export function setting({ root, tenth, paint, over, hex, style, under }: Inside) {
  const NARROWER = 0.5, TURNED = 0.1, THINNEST = 0.5
  // Beside these Chrome widens a justified line as it does at a space. Its own list knows some rare signs more and some shapes less
  // (IsCjkIdeographOrSymbol, in character_property_data.h).
  const SIGNS = /[\p{Emoji_Presentation}\u203b\u2460-\u24ff\u25a0-\u26ff\u2e80-\u312f\u3190-\u9fff\uf900-\ufaff\ufe30-\ufe6f\uff00-\uffef]/u
  const SLIGHT = 0.5      // In px, for each space: less than that puts no letter in another place.

  // A canvas is told a font by its name, size, weight and slant. The rest it takes from its own element: figures of one width, the
  // axes of a font that varies, the language. So each way of writing has a canvas of its own in the head of the page.
  const sheets = new Map<string, CanvasRenderingContext2D>(), REST = [...style(root)].filter(name => /^font-(?!(family|size|stretch|width|style|weight|variant-caps)$)/.test(name))
  const sheetFor = (e: Element, s: CSSStyleDeclaration, plain = false): CanvasRenderingContext2D => {
    // Of the widths of a font its name knows nine, and a page can ask for any share of the usual one.
    const { fontStretch: width, fontVariationSettings: axes } = s, all = [width === '100%' ? '' : `"wdth" ${parseFloat(width)}`, axes === 'normal' ? '' : axes].filter(Boolean).join() || 'normal'
    const css = `display: none; letter-spacing: normal; word-spacing: normal; ${REST.map(name => `${name}: ${s.getPropertyValue(name)}; `).join('')}font-variation-settings: ${all}${plain ? '; font-variant-numeric: normal; font-feature-settings: normal' : ''}`
    const lang = e.closest('[lang]')?.getAttribute('lang') ?? '', key = `${lang} ${css}`
    let sheet = sheets.get(key)
    if (!sheet) {
      const canvas = document.head.appendChild(Object.assign(document.createElement('canvas'), { lang }))
      canvas.style.cssText = css
      sheet = canvas.getContext('2d', { willReadFrequently: true })!
      sheets.set(key, sheet)
    }
    return sheet
  }

  // -- How letters are turned and stretched on the way to the screen, by everything around them. --
  // A matrix reads the words of `transform`, and not those of `rotate` and `scale`, which can name an axis or a third number.
  const AXES: Record<string, string> = { x: '1, 0, 0', y: '0, 1, 0', z: '0, 0, 1' }
  const turnedBy = (rotate: string) => {
    if (rotate === 'none') return ''
    const all = rotate.split(' '), angle = all.pop()!
    return all.length ? `rotate3d(${AXES[all[0]!] ?? all.join(', ')}, ${angle})` : `rotate(${angle})`
  }
  const stretchedBy = (scale: string) => { const all = scale.split(' '); return scale === 'none' ? '' : `scale${all.length === 3 ? '3d' : ''}(${all.join(', ')})` }
  type Turn = readonly [number, number, number, number]
  const turns = new Map<Element, Turn>()
  const turnOf = (e: Element | null): Turn => {
    if (!e || e === root) return [1, 0, 0, 1]
    let is = turns.get(e)
    if (!is) {
      const inDrawing = e instanceof SVGGraphicsElement && e.ownerSVGElement ? e.getScreenCTM() : null
      if (inDrawing) is = [inDrawing.a, inDrawing.b, inDrawing.c, inDrawing.d]
      else {
        const { rotate, scale, transform } = style(e), above = turnOf(e.parentElement)
        const own = new DOMMatrix([turnedBy(rotate), stretchedBy(scale), transform === 'none' ? '' : transform].join(' ').trim())
        const [a, b, c, d] = above
        is = [a * own.a + c * own.b, b * own.a + d * own.b, a * own.c + c * own.d, b * own.c + d * own.d]
      }
      turns.set(e, is)
    }
    return is
  }
  const zoomOf = (e: Element) => (e instanceof SVGElement ? 1 : (e as Element & { currentCSSZoom?: number }).currentCSSZoom ?? 1)
  /** How large letters are drawn that are written in this size: a drawing that is shown at half its size halves its letters. */
  const sizeOf = (e: Element, { fontSize }: CSSStyleDeclaration) => {
    const [a, b, c, d] = turnOf(e)
    return Math.round(parseFloat(fontSize) * zoomOf(e) * Math.sqrt(Math.abs(a * d - b * c)) * 100) / 100
  }

  /** Some fonts widen a comma and a point along with the digits. In one whose letters all have the same width they are as wide without that. */
  const digitsOf = (e: Element, s: CSSStyleDeclaration, words: string, font: string): Laid['digits'] => {
    const LARGE = 24, WIDE = 0.9, NARROW = 0.75     // In px, and in shares of a digit.
    if (sizeOf(e, s) < LARGE || !/\d/.test(words) || !/tabular-nums|"tnum"(?! 0)/.test(`${s.fontVariantNumeric} ${s.fontFeatureSettings}`)) return null
    const mark = /\d([.,])\d/.exec(words)?.[1]
    if (!mark) return 'even'
    const share = (sheet: CanvasRenderingContext2D) => { sheet.font = font; sheet.letterSpacing = '0px'; return sheet.measureText(mark).width / sheet.measureText('0').width }
    return share(sheetFor(e, s)) > WIDE && share(sheetFor(e, s, true)) < NARROW ? 'apart' : 'even'
  }

  // Where the letters of a line lie, asked of the font that draws them.
  const layOf = (e: Element, s: CSSStyleDeclaration, text: string, q: { left: number; right: number; top: number; bottom: number }): Laid => {
    const [a, b, c, d] = turnOf(e).map(v => v * zoomOf(e)) as [number, number, number, number], lying = Math.abs(a) >= Math.abs(b), w = q.right - q.left, h = q.bottom - q.top
    // Letters that run downwards stand in the middle of their box, with room at both sides.
    const down = s.writingMode !== 'horizontal-tb', room = down && lying ? Math.max(0, w - sizeOf(e, s)) / 2 : 0
    const whole = { ink: { x: tenth(q.left + room + scrollX), y: tenth(q.top + scrollY), w: tenth(w - 2 * room), h: tenth(h) }, space: 0, setting: undefined, digits: null }
    // Of the ways to write in capitals, the font of a canvas knows one.
    if (down || e.closest('textPath, [textLength]') || !/^(normal|small-caps)$/.test(s.fontVariantCaps)) return whole
    const words = s.textTransform === 'uppercase' ? text.toUpperCase() : text
    const font = `${s.fontStyle} ${s.fontVariantCaps} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`, spacing = s.letterSpacing === 'normal' ? '0px' : s.letterSpacing
    const direction = s.direction === 'rtl' ? 'rtl' : 'ltr', digits = digitsOf(e, s, words, font), sheet = sheetFor(e, s)
    sheet.font = font; sheet.letterSpacing = spacing; sheet.direction = direction; sheet.textAlign = 'left'
    // A justified line is as wide as its block because of the spaces between its words. A canvas can widen nothing else.
    const spaces = words.split(/\s/).length - 1, given = s.wordSpacing === 'normal' ? 0 : parseFloat(s.wordSpacing), plain = sheet.measureText(words)
    const wide = s.textAlign === 'justify' && spaces && lying ? Math.max(given, (w / Math.abs(a) - plain.width) / spaces) : given
    if (wide > given + SLIGHT && SIGNS.test(words)) return whole
    const gap = `${wide}px`
    sheet.wordSpacing = gap
    const m = sheet.measureText(words), space = sheet.measureText(' ').width * Math.hypot(a, b), up = m.fontBoundingBoxAscent, tall = up + m.fontBoundingBoxDescent
    sheet.wordSpacing = '0px'
    // The page sets some lines narrower or wider than a canvas does. The longer side of the box tells by how much.
    const fit = lying ? (w - Math.abs(c) * tall) / (Math.abs(a) * m.width) : (h - Math.abs(d) * tall) / (Math.abs(b) * m.width)
    const off = lying ? Math.abs(b) * m.width * fit + Math.abs(d) * tall - h : Math.abs(a) * m.width * fit + Math.abs(c) * tall - w
    if (!(fit > NARROWER && fit < 1 / NARROWER) || Math.abs(off) > tall * Math.hypot(c, d) * TURNED + 1) return whole
    // The middle of the box is the middle of the line, however it is turned.
    const lead = [a * fit, b * fit] as const, below = tall / 2 - up
    const x = (q.left + q.right) / 2 + scrollX - lead[0] * m.width / 2 - c * below, y = (q.top + q.bottom) / 2 + scrollY - lead[1] * m.width / 2 - d * below
    const corners = [-m.actualBoundingBoxLeft, m.actualBoundingBoxRight]
      .flatMap(u => [-m.actualBoundingBoxAscent, m.actualBoundingBoxDescent].map(v => [x + lead[0] * u + c * v, y + lead[1] * u + d * v] as const))
    const xs = corners.map(p => p[0]), ys = corners.map(p => p[1]), left = Math.min(...xs), top = Math.min(...ys)
    return {
      ink: { x: tenth(left), y: tenth(top), w: tenth(Math.max(...xs) - left), h: tenth(Math.max(...ys) - top) }, space: tenth(space),
      setting: { sheet, words, font, spacing, gap, direction, place: [lead[0], lead[1], c, d, x, y] }, digits,
    }
  }

  // Something half clear mixes what it holds with what is behind it, its own ground too. Where that is no plain colour,
  // only the picture knows it, and what is left of the letters stays a share.
  const through = (e: Element, [r, g, b, own]: Paint): Tint => {
    let is: Paint = [r, g, b, 1], strength = own
    for (let p: Element | null = e; p; p = p.parentElement) {
      const { opacity, position } = style(p), share = Number(opacity)
      if (share === 1) continue
      const on = position === 'absolute' || position === 'fixed' ? null : under(p.parentElement)
      if (on) is = over([is[0], is[1], is[2], share], on)
      else strength *= share
    }
    return { colour: hex(is), strength: Math.round(strength * 1000) / 1000 }
  }
  /** What the letters of an element are drawn in. The fill comes first; an outline can be all that shows of them. */
  const inkOf = (e: Element): { readonly fill: Paint; readonly outline: Paint | null } => {
    const s = style(e), none: Paint = [0, 0, 0, 0]
    if (!(e instanceof SVGElement)) return { fill: paint(s.webkitTextFillColor || s.color), outline: parseFloat(s.webkitTextStrokeWidth) >= THINNEST ? paint(s.webkitTextStrokeColor) : null }
    // A gradient has no one colour to read.
    const plain = (css: string, share: string): Paint => { if (css === 'none' || css.startsWith('url(')) return none; const [r, g, b, a] = paint(css); return [r, g, b, a * Number(share)] }
    const outline = plain(s.stroke, s.strokeOpacity)
    return { fill: plain(s.fill, s.fillOpacity), outline: parseFloat(s.strokeWidth) >= THINNEST && outline[3] > 0 ? outline : null }
  }
  const isFilled = (e: Element): boolean => {
    if (e instanceof SVGElement) return style(e).fill.startsWith('url(')
    return style(e).webkitBackgroundClip.includes('text') || (!!e.parentElement && isFilled(e.parentElement))
  }

  return { sizeOf, layOf, inkOf, through, isFilled }
}
