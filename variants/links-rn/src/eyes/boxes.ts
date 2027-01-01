// The boxes of a page that show themselves, and what stands in them besides
// words. Runs inside the page.
import type { Inside, Rect } from './inside.ts'
import { setting, type Tint } from './setting.ts'
import type { Words } from './words.ts'

export interface Box {
  readonly at: string
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly fill: string | null
  /** The plain colour around it, or null over a picture or gradient. */
  readonly on: string | null
  readonly border: readonly [number, number, number, number]
  readonly radius: number
  readonly shadow: boolean
  /** It runs along with the words, as a marker pen does. */
  readonly inline: boolean
  /** How many framed boxes it sits in. */
  readonly depth: number
}

export interface Area { readonly x: number; readonly y: number; readonly w: number; readonly h: number }
interface Place extends Area { readonly at: string }
/** Something that stays on the screen can lie over it, until the page is scrolled. */
interface Thing extends Place { readonly behind: boolean }

/** The box that shows where a field begins and ends, with its lines and its fill, and the colour around it, or null over a picture or gradient. */
export interface Bounds extends Area { readonly tints: readonly Tint[]; readonly on: string | null }

export interface Control extends Thing {
  /** For what is typed or chosen in, as far as anything is drawn around it. */
  readonly bounds: Bounds | null
}

/** A drawing or an icon, as far as its box lets it show before anything is scrolled. It has no width where the page goes on with it past the screen. */
export interface Figure extends Thing {
  /** Its author says that it means nothing. */
  readonly mute: boolean
}

/** A picture, or the place that is empty without one. It can have closed there. */
export interface Picture extends Place {
  readonly broken: boolean
  /** The address of a file that did not come. Null for one that came, or that a broken picture brought along. */
  readonly lost: string | null
  readonly named: boolean
}

/** Children of one kind that follow each other in one direction, and the spaces between them. */
export interface Row { readonly at: string; readonly marks: readonly string[]; readonly down: boolean; readonly gaps: readonly number[] }

export interface Boxes {
  readonly boxes: readonly Box[]
  readonly runs: readonly Row[]
  readonly controls: readonly Control[]
  readonly figures: readonly Figure[]
  readonly pictures: readonly Picture[]
  /** The rectangles that drawings are made of, such as the bars of a chart. */
  readonly rects: readonly Place[]
  /** Boxes with more to the side than they show, and whether something is cut off there, so that a reader goes on to it. */
  readonly sideways: readonly { readonly at: string; readonly by: number; readonly tells: boolean }[]
  readonly moves: readonly number[]
  /** Where the lowest thing ends that shows. */
  readonly low: number
}

/** `LOST` is the attribute that holds the address of a picture that was taken out of the page. */
export function readBoxes(tools: Inside, lines: Words['lines'], LOST: string): Boxes {
  const { tenth, paint, over, hex, style, shown, hidden, isIdle, isKept, ground, under } = tools, { through } = setting(tools)
  const { onPage, areaOf, both, extent, screen, viewOf, isBehind, kids: inOrder, placeOf } = tools
  const boxes: Box[] = [], framedAt = new Map<Element, number>(), runs: Row[] = []
  const controls: Control[] = [], figures: Figure[] = [], pictures: Picture[] = []
  const moves = new Set<number>(), sideways: { at: string; by: number; box: Rect }[] = [], painted: Rect[] = []
  const FAINT = 0.05
  const seconds = (list: string) => list.split(',').map(t => (t.trim().endsWith('ms') ? parseFloat(t) : parseFloat(t) * 1000))
  const SIDES = ['Top', 'Right', 'Bottom', 'Left'] as const
  const sideOf = (s: CSSStyleDeclaration, k: (typeof SIDES)[number]) => (s[`border${k}Style`] === 'none' || paint(s[`border${k}Color`])[3] < FAINT ? 0 : parseFloat(s[`border${k}Width`]))
  /** What is drawn around an element: its border, its outline, a shadow without blur, which is a line too, and its fill. */
  const drawnAround = (e: Element): Bounds => {
    const s = style(e), side = SIDES.find(k => sideOf(s, k) > 0), on = under(e.parentElement)
    const rings = [...s.boxShadow.matchAll(/([\w-]+\([^)]*\))((?: -?[\d.]+px){4})/g)].filter(([, , lengths = '']) => {
      const [x, y, blur, spread] = lengths.trim().split(' ').map(parseFloat)
      return !blur && (x || y || spread)
    }).map(([, colour = '']) => colour)
    const inks = [...(side ? [s[`border${side}Color`]] : []), ...(s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0 ? [s.outlineColor] : []), ...rings, s.backgroundColor]
    return { ...areaOf(onPage(e.getBoundingClientRect())), tints: inks.map(c => through(e, paint(c))).filter(t => t.strength > FAINT), on: on && hex(on) }
  }
  /** Percents are of the width and of the height, so the shorter side tells how round a corner looks. */
  const cornerOf = ({ borderTopLeftRadius: corner }: CSSStyleDeclaration, { width: w, height: h }: DOMRect) =>
    Math.min((parseFloat(corner) || 0) * (/^[\d.]+%/.test(corner) ? Math.min(w, h) / 100 : 1), h / 2)
  const TYPED = 'input:not([type="hidden"]), select, textarea', TALLER = 1.8, LOW = 72
  /** The box of a field can be drawn by an element that wraps it, and no other. */
  const boundsOf = (field: Element): Bounds | null => {
    const highest = Math.max(field.getBoundingClientRect().height * TALLER, LOW), own = drawnAround(field)
    for (let e: Element | null = field; e && e !== document.body && (e === field || (e.getBoundingClientRect().height <= highest && e.querySelectorAll(TYPED).length === 1)); e = e.parentElement) {
      const is = drawnAround(e), on = is.on === null ? null : paint(is.on)
      // Nothing is seen in the colour that is around it.
      if (is.tints.some(({ colour, strength }) => { const [r, g, b] = paint(colour); return !on || hex(over([r, g, b, strength], on)) !== is.on })) return is
    }
    return own.tints.length ? own : null
  }
  /** Whether a thing stands where the page puts it, and nobody moved it from there. A finished entrance leaves a move of nothing. */
  const UNMOVED = /^(none|matrix\(1, 0, 0, 1, 0, 0\)|0px( 0px)*|0deg|1)$/
  const flows = (e: Element) => {
    const { display, position, cssFloat, transform, translate, rotate, scale } = style(e)
    return display !== 'inline' && !/absolute|fixed/.test(position) && cssFloat === 'none' && [transform, translate, rotate, scale].every(v => UNMOVED.test(v))
  }
  /** Whether nothing stands between two that follow each other but the space that all of their kind have: no words, nothing that was
   *  moved and left its place there, and no margin that takes what is left. */
  const isNext = (a: Element, b: Element, down: boolean) => {
    const isThere = (n: Element) => { const { width, height } = n.getBoundingClientRect(); return width > 0 && height > 0 && shown(n) && !/absolute|fixed/.test(style(n).position) }
    for (let n = a.nextSibling; n && n !== b; n = n.nextSibling) if (n instanceof Text ? n.data.trim() : n instanceof Element && isThere(n)) return false
    const takesAll = (e: Element, side: string) => e.computedStyleMap().get(`margin-${side}`)?.toString() === 'auto'
    return !takesAll(a, down ? 'bottom' : 'right') && !takesAll(b, down ? 'top' : 'left')
  }
  const isInk = (c: string) => c !== 'none' && paint(c)[3] > FAINT
  /** Whether a drawing holds more than words. */
  const hasShapes = (svg: Element) => [...svg.querySelectorAll('path, circle, ellipse, rect, line, polyline, polygon, use, image, foreignObject')].some(e => {
    const { fill, stroke } = style(e)
    return !isKept(e) && (e.matches('use, image, foreignObject') || [fill, stroke].some(isInk))
  })
  const rects = [...document.body.querySelectorAll('svg rect')].filter(e => !isKept(e) && shown(e) && !hidden(e) && isInk(style(e).fill))
    .map((e): Place => ({ at: placeOf(e), ...areaOf(onPage(e.getBoundingClientRect())) }))
  const words = lines.map(({ x, y, w, h }): Rect => ({ left: x, top: y, right: x + w, bottom: y + h }))
  let low = Math.max(0, ...lines.filter(l => l.within).map(l => l.view.y + l.view.h))
  /** The address of what is not there. One from outside was taken out of the page, so nobody asked for it. */
  const lostAt = (e: Element): string | null => {
    const out = e.getAttribute(LOST)
    if (out !== null || !(e instanceof HTMLImageElement)) return out
    const asked = e.currentSrc || e.src
    if (!asked || asked.startsWith('data:')) return null
    // Without the part after "#", which nobody is asked for.
    try { const address = new URL(asked, e.baseURI); address.hash = ''; return address.href } catch { return asked }
  }
  const NOT_TYPED = /^(checkbox|radio|range|color|file|image|submit|button|reset|hidden)$/

  for (const e of document.body.querySelectorAll('*')) {
    const s = style(e)
    if (s.transitionDuration !== '0s') for (const t of seconds(s.transitionDuration)) if (t > 0) moves.add(t)
    if (s.animationName !== 'none') for (const t of seconds(s.animationDuration)) if (t > 0) moves.add(t)
    if (e.parentElement?.closest('svg') || !shown(e) || hidden(e.parentElement)) continue
    const r = e.getBoundingClientRect(), tag = e.localName, isOpen = !hidden(e) && r.width >= 1 && r.height >= 1
    const place = () => ({ at: placeOf(e), ...areaOf(onPage(r)) }), thing = () => ({ ...place(), behind: isBehind(e, onPage(r)) })
    const broken = e instanceof HTMLImageElement ? e.complete && (e.naturalWidth === 0 || tools.isClear(e)) : e.hasAttribute(LOST), lost = broken ? lostAt(e) : null
    if (lost !== null || (tag === 'img' && isOpen)) pictures.push({ ...place(), broken, lost, named: e.hasAttribute('alt') })
    if (!isOpen) continue
    const fill = paint(s.backgroundColor)
    const border = [sideOf(s, 'Top'), sideOf(s, 'Right'), sideOf(s, 'Bottom'), sideOf(s, 'Left')] as const
    const shadow = s.boxShadow !== 'none', gradient = s.backgroundImage.includes('gradient(')
    const framed = border.filter(Boolean).length >= 3 || shadow || (fill[3] > FAINT && parseFloat(s.borderTopLeftRadius) > 0)
    const above = e.parentElement ? framedAt.get(e.parentElement) ?? 0 : 0
    framedAt.set(e, above + (framed && r.width > 120 && r.height > 48 ? 1 : 0))
    if (fill[3] > 0.02 || gradient || shadow || border.some(Boolean)) {
      const around = under(e.parentElement)
      boxes.push({
        ...place(), fill: fill[3] > 0.02 ? hex(over(fill, around ?? ground)) : null, on: around && hex(around), border, inline: s.display === 'inline',
        radius: cornerOf(s, r), shadow, depth: above,
      })
    }
    const whole = onPage(r), part = both(whole, viewOf(e).open)
    if (fill[3] > FAINT || s.backgroundImage !== 'none' || border.some(Boolean) || /^(img|svg|video|canvas)$/.test(tag)) {
      painted.push(whole)
      if (extent(part)) low = Math.max(low, part.bottom)
    }
    if (/auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth + 1) sideways.push({ at: placeOf(e), by: e.scrollWidth - e.clientWidth, box: whole })
    if (tag === 'svg' ? hasShapes(e) : tag === 'img' && !broken) {
      // The part of a drawing where the screen happens to end tells little of the drawing.
      const goesOn = part.right > screen.right + 1 || part.left < screen.left - 1, seen = goesOn ? { ...part, right: part.left } : both(part, screen)
      figures.push({ ...thing(), ...areaOf(seen), mute: !!e.closest('[aria-hidden="true"]') || e.getAttribute('alt') === '' })
    }
    if (tag === 'button' || (tag === 'a' && e.hasAttribute('href') && s.display !== 'inline') || /^(input|select|textarea|summary)$/.test(tag) || e.getAttribute('role') === 'button') {
      const isField = tag === 'select' || tag === 'textarea' || (e instanceof HTMLInputElement && !NOT_TYPED.test(e.type))
      controls.push({ ...thing(), bounds: isField && !isIdle(e) ? boundsOf(e) : null })
    }

    // The spaces between siblings.
    const kids = [...inOrder(e)].filter(k => shown(k) && flows(k)).map(k => ({ k, r: k.getBoundingClientRect() })).filter(k => k.r.width > 0 && k.r.height > 0)
    interface Step { down: boolean; gap: number }
    const steps = kids.slice(1).map((next, i): Step | undefined => {
      const { k, r: a } = kids[i]!, b = next.r, down = b.top - a.bottom, along = b.left - a.right
      if (down >= -0.5 && b.left < a.right && a.left < b.right) return isNext(k, next.k, true) ? { down: true, gap: tenth(down) } : undefined
      return along >= -0.5 && b.top < a.bottom && a.top < b.bottom && isNext(k, next.k, false) ? { down: false, gap: tenth(along) } : undefined
    })
    const alike = (a: Element, b: Element) => tag !== 'svg' && a.localName === b.localName && (a.classList[0] === b.classList[0] || /^(ul|ol|dl)$/.test(tag))
    for (let i = 0; i < steps.length;) {
      const first = steps[i]!
      let end = i
      while (end < steps.length && steps[end] && first && steps[end]!.down === first.down && alike(kids[end]!.k, kids[end + 1]!.k)) end++
      const FEWEST = 3
      if (end - i >= FEWEST) runs.push({ at: placeOf(e), marks: kids.slice(i, end + 1).map(k => placeOf(k.k)), down: first!.down, gaps: steps.slice(i, end).map(x => x!.gap) })
      i = Math.max(end, i + 1)
    }
  }
  const PEEK = 8          // Less of a thing looks like the end of it.
  /** Whether a line, or something that is narrower than the box, goes on beyond one of its sides. */
  const tells = ({ left, top, right, bottom }: Rect) => [...words, ...painted.filter(t => t.right - t.left < right - left)]
    .some(t => t.top < bottom && t.bottom > top && [left, right].some(side => t.left < side - PEEK && t.right > side + PEEK))
  return {
    boxes, runs, controls, figures, pictures, rects, moves: [...moves], low,
    sideways: sideways.map(({ at, by, box }) => ({ at, by, tells: tells(box) })),
  }
}
