// The boxes of a page that show themselves, and what stands in them besides
// words. Runs inside the page.
import type { Inside, Paint, Rect } from './inside.ts'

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

interface Place { readonly at: string; readonly x: number; readonly y: number; readonly w: number; readonly h: number }

export interface Control extends Place {
  /** Something is typed or chosen in it, so its bounds have to be seen. */
  readonly field: boolean
  /** The colours that bound it, as far as there are any, and the one around it. */
  readonly line: string | null
  readonly fill: string | null
  readonly on: string | null
}

/** A drawing or an icon. */
export interface Figure extends Place {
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
  /** Boxes that stay where they are while the page is scrolled under them. */
  readonly floating: readonly Rect[]
  readonly moves: readonly number[]
  readonly spilling: readonly string[]
}

export function readBoxes({ root, width, tenth, paint, over, hex, style, shown, hidden, ground, under, kids: inOrder, placeOf }: Inside): Boxes {
  const boxes: Box[] = [], framedAt = new Map<Element, number>(), rows: { at: string; n: number; framed: number; w: number }[] = [], runs: Row[] = []
  const controls: Control[] = [], figures: Figure[] = [], pictures: { at: string; broken: boolean; named: boolean }[] = [], floating: Rect[] = []
  const gaps: number[] = [], moves = new Set<number>(), spilling: string[] = [], sideways: { at: string; by: number }[] = []
  const FAINT = 0.05
  const seconds = (list: string) => list.split(',').map(t => (t.trim().endsWith('ms') ? parseFloat(t) : parseFloat(t) * 1000))
  const SIDES = ['Top', 'Right', 'Bottom', 'Left'] as const
  const sideOf = (s: CSSStyleDeclaration, k: (typeof SIDES)[number]) => (s[`border${k}Style`] === 'none' || paint(s[`border${k}Color`])[3] < FAINT ? 0 : parseFloat(s[`border${k}Width`]))
  /** What bounds an element: its outline and its fill, where it has them. */
  const bounds = (e: Element, sides: number) => {
    const s = style(e), drawn = SIDES.filter(k => sideOf(s, k) > 0), fill = paint(s.backgroundColor), on = under(e.parentElement)
    const seen = (c: Paint) => hex(over(c, on ?? ground))
    return { line: drawn.length >= sides ? seen(paint(s[`border${drawn[0]!}Color`])) : null, fill: fill[3] > FAINT ? seen(fill) : null, on: on && hex(on) }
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
    const place = () => ({ at: placeOf(e), x: tenth(r.left + scrollX), y: tenth(r.top + scrollY), w: tenth(r.width), h: tenth(r.height) })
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
      if ((s.position === 'fixed' || s.position === 'sticky') && fill[3] > FAINT) floating.push({ left: r.left + scrollX, top: r.top + scrollY, right: r.right + scrollX, bottom: r.bottom + scrollY })
    }
    if (/auto|scroll/.test(s.overflowX) && e.scrollWidth > e.clientWidth + 1) sideways.push({ at: placeOf(e), by: e.scrollWidth - e.clientWidth })
    const broken = e instanceof HTMLImageElement && e.complete && e.naturalWidth === 0
    if (tag === 'img') pictures.push({ at: placeOf(e), broken, named: e.hasAttribute('alt') })
    if (tag === 'svg' || (tag === 'img' && !broken)) figures.push({ ...place(), mute: !!e.closest('[aria-hidden="true"]') || e.getAttribute('alt') === '' })
    if (tag === 'button' || (tag === 'a' && e.hasAttribute('href') && !s.display.startsWith('inline')) || /^(input|select|textarea|summary)$/.test(tag) || e.getAttribute('role') === 'button') {
      const field = tag === 'select' || tag === 'textarea' || (e instanceof HTMLInputElement && !NOT_TYPED.test(e.type))
      // The box of a field can be drawn by an element that wraps it.
      let bounded = e
      const AROUND = 1.8
      while (field && bounded.parentElement && !bounds(bounded, 1).line && [null, bounds(bounded, 1).on].includes(bounds(bounded, 1).fill) && bounded.parentElement.getBoundingClientRect().height < r.height * AROUND) bounded = bounded.parentElement
      controls.push({ ...place(), field, ...(e.matches(':disabled, [aria-disabled="true"]') ? { line: null, fill: null, on: null } : bounds(bounded, field ? 1 : 3)) })
    }
    if (r.right > width + 1 && spilling.length < 5 && !(e.parentElement && e.parentElement.getBoundingClientRect().right > width + 1) && r.right + scrollX <= root.scrollWidth + 1) spilling.push(placeOf(e))

    // Siblings of one width side by side, and the space between siblings.
    const kids = [...inOrder(e)].filter(k => shown(k)).map(k => ({ k, r: k.getBoundingClientRect() })).filter(k => k.r.width > 0 && k.r.height > 0)
    interface Step { down: boolean; gap: number }
    const steps = kids.slice(1).map((next, i): Step | undefined => {
      const a = kids[i]!.r, b = next.r, down = b.top - a.bottom, along = b.left - a.right
      if (down >= -0.5 && b.left < a.right && a.left < b.right) return { down: true, gap: tenth(down) }
      return along >= -0.5 && b.top < a.bottom && a.top < b.bottom ? { down: false, gap: tenth(along) } : undefined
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
  return { boxes, rows, runs, gaps, controls, figures, pictures, sideways, floating, moves: [...moves], spilling }
}
