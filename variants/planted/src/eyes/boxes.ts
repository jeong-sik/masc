// The boxes of a page that show themselves, and what stands in them besides
// words. Runs inside the page.
import type { Inside } from './inside.ts'
import { setting, type Tint } from './setting.ts'

export interface Box {
  readonly at: string
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  readonly fill: string | null
  /** The plain colour around it, or null over a picture or gradient. */
  readonly on: string | null
  readonly gradient: boolean
  readonly border: readonly [number, number, number, number]
  /** The colour of the first of its sides that is drawn. */
  readonly edge: string | null
  readonly radius: number
  readonly shadow: boolean
  readonly blur: boolean
  readonly chars: number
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

/** A drawing or an icon. */
export interface Figure extends Thing {
  /** Its author says that it means nothing. */
  readonly mute: boolean
}

/** Children of one kind that follow each other in one direction, and the spaces between them. */
export interface Row { readonly at: string; readonly marks: readonly string[]; readonly down: boolean; readonly gaps: readonly number[] }

export interface Boxes {
  readonly boxes: readonly Box[]
  readonly rows: readonly { readonly at: string; readonly n: number; readonly framed: number; readonly w: number }[]
  readonly runs: readonly Row[]
  readonly gaps: readonly number[]
  readonly controls: readonly Control[]
  readonly figures: readonly Figure[]
  readonly pictures: readonly { readonly at: string; readonly broken: boolean; readonly named: boolean }[]
  /** Boxes with more to the side than they show. */
  readonly sideways: readonly { readonly at: string; readonly by: number }[]
  readonly moves: readonly number[]
  readonly spilling: readonly string[]
}

export function readBoxes(tools: Inside): Boxes {
  const { root, width, tenth, paint, over, hex, style, shown, hidden, ground, under, onPage, isBehind, placeOf } = tools, { through } = setting(tools)
  const boxes: Box[] = [], framedAt = new Map<Element, number>(), rows: { at: string; n: number; framed: number; w: number }[] = [], runs: Row[] = []
  const controls: Control[] = [], figures: Figure[] = [], pictures: { at: string; broken: boolean; named: boolean }[] = []
  const gaps: number[] = [], moves = new Set<number>(), spilling: string[] = [], sideways: { at: string; by: number }[] = []
  const FAINT = 0.05
  const seconds = (list: string) => list.split(',').map(t => (t.trim().endsWith('ms') ? parseFloat(t) : parseFloat(t) * 1000))
  const SIDES = ['Top', 'Right', 'Bottom', 'Left'] as const
  const sideOf = (s: CSSStyleDeclaration, k: (typeof SIDES)[number]) => (s[`border${k}Style`] === 'none' || paint(s[`border${k}Color`])[3] < FAINT ? 0 : parseFloat(s[`border${k}Width`]))
  const placed = (r: DOMRect): Area => ({ x: tenth(r.left + scrollX), y: tenth(r.top + scrollY), w: tenth(r.width), h: tenth(r.height) })
  /** What is drawn around an element: its border, its outline, a shadow without blur, which is a line too, and its fill. */
  const drawnAround = (e: Element): Bounds => {
    const s = style(e), side = SIDES.find(k => sideOf(s, k) > 0), on = under(e.parentElement)
    const rings = [...s.boxShadow.matchAll(/([\w-]+\([^)]*\))((?: -?[\d.]+px){4})/g)].filter(([, , lengths = '']) => {
      const [x, y, blur, spread] = lengths.trim().split(' ').map(parseFloat)
      return !blur && (x || y || spread)
    }).map(([, colour = '']) => colour)
    const inks = [...(side ? [s[`border${side}Color`]] : []), ...(s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0 ? [s.outlineColor] : []), ...rings, s.backgroundColor]
    return { ...placed(e.getBoundingClientRect()), tints: inks.map(c => through(e, paint(c))).filter(t => t.strength > FAINT), on: on && hex(on) }
  }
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
  /** Whether nothing stands between two that follow each other but the space that all of their kind have: no words, and no margin that takes what is left. */
  const isNext = (a: Element, b: Element, down: boolean) => {
    for (let n = a.nextSibling; n && n !== b; n = n.nextSibling) if (n instanceof Text && n.data.trim()) return false
    const takesAll = (e: Element, side: string) => e.computedStyleMap().get(`margin-${side}`)?.toString() === 'auto'
    return !takesAll(a, down ? 'bottom' : 'right') && !takesAll(b, down ? 'top' : 'left')
  }
  const NOT_TYPED = /^(checkbox|radio|range|color|file|image|submit|button|reset|hidden)$/

  for (const e of document.body.querySelectorAll('*')) {
    const s = style(e)
    if (s.transitionDuration !== '0s') for (const t of seconds(s.transitionDuration)) if (t > 0) moves.add(t)
    if (s.animationName !== 'none') for (const t of seconds(s.animationDuration)) if (t > 0) moves.add(t)
    if (e.parentElement?.closest('svg')) continue
    if (!shown(e) || hidden(e)) continue
    const r = e.getBoundingClientRect()
    if (r.width < 1 || r.height < 1) continue
    const fill = paint(s.backgroundColor), tag = e.localName
    const place = () => ({ at: placeOf(e), ...placed(r) }), thing = () => ({ ...place(), behind: isBehind(e, onPage(r)) })
    const border = [sideOf(s, 'Top'), sideOf(s, 'Right'), sideOf(s, 'Bottom'), sideOf(s, 'Left')] as const, side = SIDES[border.findIndex(Boolean)]
    const shadow = s.boxShadow !== 'none', gradient = s.backgroundImage.includes('gradient(')
    const framed = border.filter(Boolean).length >= 3 || shadow || (fill[3] > FAINT && parseFloat(s.borderTopLeftRadius) > 0)
    const above = e.parentElement ? framedAt.get(e.parentElement) ?? 0 : 0
    framedAt.set(e, above + (framed && r.width > 120 && r.height > 48 ? 1 : 0))
    if (fill[3] > 0.02 || gradient || shadow || side) {
      const around = under(e.parentElement)
      boxes.push({
        ...place(), fill: fill[3] > 0.02 ? hex(over(fill, around ?? ground)) : null, on: around && hex(around), gradient, border, inline: s.display === 'inline',
        edge: side ? hex(over(paint(s[`border${side}Color`]), around ?? ground)) : null, radius: Math.min(parseFloat(s.borderTopLeftRadius) || 0, r.height / 2),
        shadow, blur: (s.backdropFilter || 'none') !== 'none', chars: (e.textContent ?? '').trim().length, depth: above,
      })
    }
    if (/auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth + 1) sideways.push({ at: placeOf(e), by: e.scrollWidth - e.clientWidth })
    const broken = e instanceof HTMLImageElement && e.complete && e.naturalWidth === 0
    if (tag === 'img') pictures.push({ at: placeOf(e), broken, named: e.hasAttribute('alt') })
    if (tag === 'svg' || (tag === 'img' && !broken)) figures.push({ ...thing(), mute: !!e.closest('[aria-hidden="true"]') || e.getAttribute('alt') === '' })
    if (tag === 'button' || (tag === 'a' && e.hasAttribute('href') && !s.display.startsWith('inline')) || /^(input|select|textarea|summary)$/.test(tag) || e.getAttribute('role') === 'button') {
      const isField = tag === 'select' || tag === 'textarea' || (e instanceof HTMLInputElement && !NOT_TYPED.test(e.type))
      controls.push({ ...thing(), bounds: isField && !e.matches(':disabled, [aria-disabled="true"]') ? boundsOf(e) : null })
    }
    if (r.right > width + 1 && spilling.length < 5 && !(e.parentElement && e.parentElement.getBoundingClientRect().right > width + 1) && r.right + scrollX <= root.scrollWidth + 1) spilling.push(placeOf(e))

    // Siblings of one width side by side, and the space between siblings.
    const kids = [...e.children].filter(k => shown(k) && flows(k)).map(k => ({ k, r: k.getBoundingClientRect() })).filter(k => k.r.width > 0 && k.r.height > 0)
    interface Step { down: boolean; gap: number }
    const steps = kids.slice(1).map((next, i): Step | undefined => {
      const { k, r: a } = kids[i]!, b = next.r, down = b.top - a.bottom, along = b.left - a.right
      if (down >= -0.5 && b.left < a.right && a.left < b.right) return isNext(k, next.k, true) ? { down: true, gap: tenth(down) } : undefined
      return along >= -0.5 && b.top < a.bottom && a.top < b.bottom && isNext(k, next.k, false) ? { down: false, gap: tenth(along) } : undefined
    })
    for (const step of steps) if (step && step.gap >= 1) gaps.push(step.gap)
    const alike = (a: Element, b: Element) => tag !== 'svg' && a.localName === b.localName && (a.classList[0] === b.classList[0] || /^(ul|ol|dl)$/.test(tag))
    for (let i = 0; i < steps.length;) {
      const first = steps[i]!
      let end = i
      while (end < steps.length && steps[end] && first && steps[end]!.down === first.down && alike(kids[end]!.k, kids[end + 1]!.k)) end++
      const FEWEST = 3
      if (end - i >= FEWEST) runs.push({ at: placeOf(e), marks: kids.slice(i, end + 1).map(k => placeOf(k.k)), down: first!.down, gaps: steps.slice(i, end).map(x => x!.gap) })
      i = Math.max(end, i + 1)
    }
    const first = kids[0]
    const FEWEST = 3, MOST = 6, NARROWEST = 80
    if (first && kids.length >= FEWEST && kids.length <= MOST && first.r.width > NARROWEST && kids.every(k => Math.abs(k.r.top - first.r.top) < 3 && Math.abs(k.r.width - first.r.width) < 3)) {
      const framedKids = kids.filter(({ k }) => {
        const t = style(k), sides = SIDES.filter(d => t[`border${d}Style`] !== 'none' && parseFloat(t[`border${d}Width`]) > 0).length
        return paint(t.backgroundColor)[3] > FAINT || sides >= 3 || t.boxShadow !== 'none'
      }).length
      rows.push({ at: placeOf(e), n: kids.length, framed: framedKids, w: tenth(first.r.width) })
    }
  }
  return { boxes, rows, runs, gaps, controls, figures, pictures, sideways, moves: [...moves], spilling }
}
