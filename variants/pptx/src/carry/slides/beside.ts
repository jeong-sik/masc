// What a snapshot does not tell of a page, asked of the page itself. Each of
// these functions runs there and knows nothing but the page.
import type { Region } from '../../eyes/look.ts'
import type { Matrix } from './place.ts'

/** `matrix` is not there for what is turned in space, pushed askew or led along a path. `around` is a point of its box. */
export interface Turned { readonly nth: number; readonly part: string; readonly matrix?: Matrix; readonly around: readonly number[] }

/**
 * Gives each element a number, and lays flat what is turned. A snapshot tells
 * of a turned box only how much room it takes. An attribute says which ones
 * these are, so that they can be turned back while a picture of them is taken.
 */
export function layFlat(): readonly Turned[] {
  const STILL = { transform: 'matrix(1, 0, 0, 1, 0, 0)', rotate: '0deg', scale: '1', translate: '0px' }, WAYS = Object.keys(STILL), NEAR = 1e-4, AXES: Readonly<Record<string, string>> = { x: '1,0,0', y: '0,1,0', z: '0,0,1' }
  const PARTS = ['', '::before', '::after'], REPLACED = /^(img|svg|canvas|video|iframe|object|embed|input|select|textarea|button|meter|progress)$/
  const first = document.createElement('style')
  // Of words that are as important as each other those of the first layer win: https://www.w3.org/TR/css-cascade-5/#cascade-layering.
  first.textContent = `@layer flat { *, ::before, ::after { transition: none !important } ${Object.entries(STILL).map(([way, still]) => `${PARTS.map(part => `[data-flat${part.replace('::', '-')}~="${way}"]${part}`).join()} { ${way}: ${still} !important }`).join(' ')} }`
  document.head.prepend(first)
  const all = [...document.querySelectorAll<HTMLElement | SVGElement>('*')], whole: Element[] = [], found: Turned[] = []
  for (const [nth, e] of all.entries()) e.setAttribute('data-nth', String(nth))

  /** All the ways to turn something as one matrix, in the order of https://www.w3.org/TR/css-transforms-2/#ctm. */
  const turnOf = (s: CSSStyleDeclaration) => {
    const px = (name: string) => parseFloat(s.getPropertyValue(name)) || 0, around = (...sides: string[]) => (s.boxSizing === 'border-box' ? 0 : sides.reduce((sum, side) => sum + px(`padding-${side}`) + px(`border-${side}-width`), 0))
    const size = [px('width') + around('left', 'right'), px('height') + around('top', 'bottom')], m = new DOMMatrix()
    // A length can be a share of the box, or a sum of one and px.
    const [right = 0, down = 0, near = 0] = (s.translate.match(/calc\([^)]*\)|[^ ]+/g) ?? []).map((length, axis) => [...length.matchAll(/([+-]?) ?([\d.]+(?:e[+-]?\d+)?)(px|%)/g)].reduce((sum, [, sign = '', n = '', unit]) => sum + Number(sign + n) * (unit === '%' ? (size[axis] ?? 0) / 100 : 1), 0))
    m.translateSelf(right, down, near)
    if (s.rotate !== 'none') { const axis = s.rotate.split(' '), angle = axis.pop(); m.multiplySelf(new DOMMatrix(axis.length ? `rotate3d(${AXES[axis[0] ?? ''] ?? axis.join()},${angle})` : `rotate(${angle})`)) }
    if (s.scale !== 'none') { const [x = 1, y = x, z = 1] = s.scale.split(' ').map(Number); m.scaleSelf(x, y, z) }
    return m.multiplySelf(new DOMMatrix(s.transform === 'none' ? '' : s.transform))
  }
  for (const [nth, e] of all.entries()) {
    // A drawing inside the page turns what is in it by itself, and what is askew takes along what is in it.
    if ((e instanceof SVGElement && e.ownerSVGElement) || whole.some(w => w.contains(e))) continue
    for (const part of PARTS) {
      const s = getComputedStyle(e, part || null), ways = WAYS.filter(way => s.getPropertyValue(way) !== 'none')
      if ((part && /^(none|normal)$/.test(s.content)) || (!ways.length && s.offsetPath === 'none') || /^(none|contents)$/.test(s.display) || (s.display === 'inline' && (part || !REPLACED.test(e.localName)))) continue
      // The lengths of a style are told as they are without `zoom`.
      const m = turnOf(s), around = s.transformOrigin.split(' ').map(length => parseFloat(length) * e.currentCSSZoom)
      const flat = [m.m13, m.m14, m.m23, m.m24, m.m31, m.m32, m.m34, m.m43, m.m33 - 1, m.m44 - 1].every(n => Math.abs(n) < NEAR), square = Math.abs(m.a * m.c + m.b * m.d) <= NEAR * Math.hypot(m.a, m.b) * Math.hypot(m.c, m.d)
      if (!flat || !square || s.offsetPath !== 'none') { found.push({ nth, part, around }); if (!part) { whole.push(e); break } continue }
      found.push({ nth, part, around, matrix: [m.a, m.b, m.c, m.d, m.e * e.currentCSSZoom, m.f * e.currentCSSZoom] })
      e.setAttribute(`data-flat${part.replace('::', '-')}`, ways.join(' '))
      // Those that are written on the element itself would win even so.
      if (!part) for (const way of ways) if (e.style.getPropertyPriority(way)) e.style.setProperty(way, e.style.getPropertyValue(way))
    }
  }
  return found
}

/**
 * The words of a `text` in a drawing. Its letters lie flat, `zoom` times as large
 * as its style says, and `way` leads from there to the page. Each of them stands
 * on its baseline from `x` to `end`. A snapshot has only the room that they take.
 */
export interface Drawn { readonly nth: number; readonly zoom: number; readonly way: Matrix; readonly letters: readonly (readonly [x: number, base: number, end: number])[]; readonly askew: boolean }
function drawnHere(): readonly Drawn[] {
  // Letters can be turned one by one, follow a path, or be stretched to a length.
  const STRETCHED = '[textLength][lengthAdjust="spacingAndGlyphs"]'
  return [...document.querySelectorAll<SVGTextElement>('svg text')].flatMap(e => {
    const way = e.getScreenCTM(), zoom = way ? Math.hypot(way.a, way.b) : 0, places = Array.from({ length: e.getNumberOfChars() }, (_, i) => ({ from: e.getStartPositionOfChar(i), to: e.getEndPositionOfChar(i), turned: e.getRotationOfChar(i) }))
    return way && zoom ? [{
      nth: Number(e.getAttribute('data-nth')), zoom, way: [way.a / zoom, way.b / zoom, way.c / zoom, way.d / zoom, way.e + scrollX, way.f + scrollY] as const,
      letters: places.map(({ from, to }) => [from.x * zoom, from.y * zoom, to.x * zoom] as const), askew: places.some(({ turned }) => turned !== 0) || e.matches(STRETCHED) || e.querySelector(STRETCHED) !== null,
    }] : []
  })
}

/** Whether the body of the page lends its ground to all of it where the root has none: https://www.w3.org/TR/css-contain-2/#contain-property. */
function lends(): boolean {
  return [document.documentElement, document.body].map(e => getComputedStyle(e)).every(s => s.contain === 'none' && s.containerType === 'normal' && s.contentVisibility === 'visible')
}

/** What has another outline than a box with round corners, by its number and the part beside it. A browser that knows no such style has no word for it, and a snapshot would refuse to tell of it. */
function carvedHere(): readonly string[] {
  const USUAL = /^(none|round|superellipse\(1\))?$/, NAMES = ['border-shape', ...['top-left', 'top-right', 'bottom-right', 'bottom-left'].map(corner => `corner-${corner}-shape`)]
  return [...document.querySelectorAll('[data-nth]')].flatMap(e => ['', '::before', '::after'].filter(part => { const style = getComputedStyle(e, part || null); return NAMES.some(name => !USUAL.test(style.getPropertyValue(name))) }).map(part => `${e.getAttribute('data-nth')}${part}`))
}

/** What a page without a ground stands on. It is dark where a page asks for that. */
function canvasHere(): string {
  const swatch = document.head.appendChild(document.createElement('i'))
  swatch.style.color = 'Canvas'
  const { color } = getComputedStyle(swatch)
  swatch.remove()
  return color
}

/** The boxes that were broken into parts, what `zoom` enlarges, the words of drawings, and whether the page has its ground from its body. */
export interface Beside {
  readonly broken: readonly (readonly [nth: number, parts: readonly Region[]])[]; readonly zoomed: readonly (readonly [nth: number, times: number])[]; readonly drawn: readonly Drawn[]
  readonly carved: readonly string[]; readonly canvas: string; readonly lent: boolean
}
export function readBeside(): Beside {
  const all = [...document.querySelectorAll('[data-nth]')].filter(e => !(e instanceof SVGElement && e.ownerSVGElement)).map(e => ({ e, nth: Number(e.getAttribute('data-nth')) }))
  return {
    broken: all.flatMap(({ e, nth }) => { const rects = [...e.getClientRects()]; return rects.length > 1 ? [[nth, rects.map(r => ({ x: r.x + scrollX, y: r.y + scrollY, width: r.width, height: r.height }))] as const] : [] }),
    zoomed: all.flatMap(({ e, nth }) => (e.currentCSSZoom === 1 ? [] : [[nth, e.currentCSSZoom] as const])),
    drawn: drawnHere(), carved: carvedHere(), canvas: canvasHere(), lent: lends(),
  }
}
readBeside.uses = [lends, drawnHere, carvedHere, canvasHere]

/** With what the engine and the browser make of a font: https://html.spec.whatwg.org/multipage/canvas.html#dom-textmetrics-fontboundingboxascent. */
export function heightsAbove(fonts: readonly string[]): readonly number[] {
  const pen = document.createElement('canvas').getContext('2d')
  return fonts.map(font => { if (!pen) return 0; pen.font = font; return pen.measureText('H').fontBoundingBoxAscent })
}

type Letters = readonly (readonly [family: string, letters: readonly string[]])[]
/** Of these letters those that a family has. Without it, each kind of font behind it draws them in its own way. */
export function lettersIn(asked: Letters): Letters {
  const pen = document.createElement('canvas').getContext('2d')
  const inkIn = (font: string, letter: string) => { if (!pen) return ''; pen.font = `100px ${font}`; const ink = pen.measureText(letter); return [ink.width, ink.actualBoundingBoxLeft, ink.actualBoundingBoxRight, ink.actualBoundingBoxAscent, ink.actualBoundingBoxDescent].join() }
  return asked.map(([family, letters]) => [family, letters.filter(letter => ['serif', 'monospace'].some(kind => inkIn(`${JSON.stringify(family)}, ${kind}`, letter) !== inkIn(kind, letter)))] as const)
}

/** Red, green, blue and how much is covered, from 0 to 1. A canvas would round them, and more so what is half clear. */
export function inSrgb(colours: readonly string[]): readonly (readonly number[])[] {
  const swatch = document.head.appendChild(document.createElement('i'))
  const found = colours.map(colour => {
    // One that is refused would leave the one before it.
    swatch.style.color = ''
    swatch.style.color = `color(from ${colour} srgb r g b / alpha)`
    if (!swatch.style.color) throw new Error(`${colour} is no colour`)
    const [r = 0, g = 0, b = 0, a = 1] = (/\(srgb ([^)]+)/.exec(getComputedStyle(swatch).color)?.[1] ?? '').split(/[ /]+/).map(n => parseFloat(n) || 0)
    return [r, g, b, a]
  })
  swatch.remove()
  return found
}
