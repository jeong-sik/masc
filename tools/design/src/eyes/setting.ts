// How the letters of an element are set: turned and stretched, in which font
// and in which colour. Runs inside the page.
import type { Inside } from './inside.ts'

/** How a line was set, so that it can be set again on a canvas: `place` takes a letter from the start of its baseline to the page. */
export interface Setting { readonly words: string; readonly font: string; readonly spacing: string; readonly gap: string; readonly place: readonly [number, number, number, number, number, number] }

/** Where the letters of a line lie, and how to set them again. Nothing for the second where a canvas cannot. */
export interface Laid { readonly ink: { readonly x: number; readonly y: number; readonly w: number; readonly h: number }; readonly setting: Setting | undefined }

export function setting({ root, tenth, paint, style }: Inside) {
  const NARROWER = 0.5, TURNED = 0.1
  const cell = document.createElement('canvas').getContext('2d')!

  // -- How letters are turned and stretched on the way to the screen, by everything around them. --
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
        const own = new DOMMatrix([rotate === 'none' ? '' : `rotate(${rotate})`, scale === 'none' ? '' : `scale(${scale.replace(' ', ',')})`, transform === 'none' ? '' : transform].join(' ').trim())
        const [a, b, c, d] = above
        is = [a * own.a + c * own.b, b * own.a + d * own.b, a * own.c + c * own.d, b * own.c + d * own.d]
      }
      turns.set(e, is)
    }
    return is
  }
  const zoomOf = (e: Element) => (e instanceof SVGElement ? 1 : (e as Element & { currentCSSZoom?: number }).currentCSSZoom ?? 1)

  // Where the letters of a line lie, asked of the font that draws them.
  const layOf = (e: Element, s: CSSStyleDeclaration, text: string, q: { left: number; right: number; top: number; bottom: number }): Laid => {
    const whole = { ink: { x: tenth(q.left + scrollX), y: tenth(q.top + scrollY), w: tenth(q.right - q.left), h: tenth(q.bottom - q.top) }, setting: undefined }
    if (s.writingMode !== 'horizontal-tb' || e.closest('textPath')) return whole
    const words = s.textTransform === 'uppercase' ? text.toUpperCase() : text
    const font = `${s.fontStyle} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`, spacing = s.letterSpacing === 'normal' ? '0px' : s.letterSpacing
    cell.font = font; cell.letterSpacing = spacing
    const [a, b, c, d] = turnOf(e).map(v => v * zoomOf(e)) as [number, number, number, number], lying = Math.abs(a) >= Math.abs(b), w = q.right - q.left, h = q.bottom - q.top
    // A justified line is as wide as its block because of the spaces between its words.
    const spaces = words.split(/\s/).length - 1, given = s.wordSpacing === 'normal' ? 0 : parseFloat(s.wordSpacing), plain = cell.measureText(words)
    const gap = `${s.textAlign === 'justify' && spaces && lying ? Math.max(given, (w / Math.abs(a) - plain.width) / spaces) : given}px`
    cell.wordSpacing = gap
    const m = cell.measureText(words), up = m.fontBoundingBoxAscent, tall = up + m.fontBoundingBoxDescent
    cell.wordSpacing = '0px'
    // The page sets some lines narrower or wider than a canvas does. The longer side of the box tells by how much.
    const fit = lying ? (w - Math.abs(c) * tall) / (Math.abs(a) * m.width) : (h - Math.abs(d) * tall) / (Math.abs(b) * m.width)
    const off = lying ? Math.abs(b) * m.width * fit + Math.abs(d) * tall - h : Math.abs(a) * m.width * fit + Math.abs(c) * tall - w
    if (!(fit > NARROWER && fit < 1 / NARROWER) || Math.abs(off) > tall * Math.hypot(c, d) * TURNED + 1) return whole
    // The middle of the box is the middle of the line, however it is turned.
    const lead = [a * fit, b * fit] as const, below = tall / 2 - up
    const x = (q.left + q.right) / 2 + scrollX - lead[0] * m.width / 2 - c * below, y = (q.top + q.bottom) / 2 + scrollY - lead[1] * m.width / 2 - d * below
    const corners = [-m.actualBoundingBoxLeft, m.actualBoundingBoxRight].flatMap(u => [-m.actualBoundingBoxAscent, m.actualBoundingBoxDescent].map(v => [x + lead[0] * u + c * v, y + lead[1] * u + d * v] as const))
    const xs = corners.map(p => p[0]), ys = corners.map(p => p[1]), left = Math.min(...xs), top = Math.min(...ys)
    return {
      ink: { x: tenth(left), y: tenth(top), w: tenth(Math.max(...xs) - left), h: tenth(Math.max(...ys) - top) },
      setting: { words, font, spacing, gap, place: [lead[0], lead[1], c, d, x, y] },
    }
  }
  const inkOf = (e: Element, s: CSSStyleDeclaration) => {
    if (!(e instanceof SVGElement)) return paint(s.webkitTextFillColor || s.color)
    const [colour, share] = s.fill === 'none' ? [s.stroke, s.strokeOpacity] : [s.fill, s.fillOpacity]
    // A gradient has no one colour to read.
    const [r, g, b, a] = colour.startsWith('url(') || colour === 'none' ? [0, 0, 0, 0] as const : paint(colour)
    return [r, g, b, a * Number(share)] as const
  }
  const isFilled = (e: Element): boolean => {
    if (e instanceof SVGElement) return style(e).fill.startsWith('url(')
    return style(e).webkitBackgroundClip.includes('text') || (!!e.parentElement && isFilled(e.parentElement))
  }

  return { turnOf, zoomOf, layOf, inkOf, isFilled }
}
