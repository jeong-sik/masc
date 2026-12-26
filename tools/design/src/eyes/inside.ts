// What the functions that read a page share. It runs inside the page: `run`
// sends it there as text together with the functions that name it in `uses`.
import type { Hex } from '../colour.ts'

export type Paint = readonly [red: number, green: number, blue: number, alpha: number]
/** In page coordinates, in CSS pixels. */
export interface Rect { readonly left: number; readonly top: number; readonly right: number; readonly bottom: number }

/** What an author did against a rule, knowing it, and why. */
export interface Meant { readonly kinds: readonly string[]; readonly why: string }

export type Inside = ReturnType<typeof inside>

export function inside(mark: string) {
  const root = document.documentElement, width = innerWidth
  const tenth = (n: number) => Math.round(n * 10) / 10

  // -- Colours, as the browser understands them. --
  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const read = new Map<string, Paint>()
  const paint = (css: string): Paint => {
    let known = read.get(css)
    if (!known) {
      cell.clearRect(0, 0, 1, 1); cell.fillStyle = '#000'; cell.fillStyle = css; cell.fillRect(0, 0, 1, 1)
      const [r = 0, g = 0, b = 0, a = 0] = cell.getImageData(0, 0, 1, 1).data
      known = [r, g, b, a / 255]
      read.set(css, known)
    }
    return known
  }
  const over = (top: Paint, under: Paint): Paint => {
    const a = top[3], one = (i: 0 | 1 | 2) => top[i] * a + under[i] * (1 - a)
    return [one(0), one(1), one(2), 1]
  }
  const hex = (c: Paint): Hex => `#${[c[0], c[1], c[2]].map(v => Math.round(v).toString(16).padStart(2, '0')).join('')}`

  const styles = new Map<Element, CSSStyleDeclaration>()
  const style = (e: Element) => { let s = styles.get(e); if (!s) { s = getComputedStyle(e); styles.set(e, s) } return s }
  const shown = (e: Element) => e.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })
  // Text for screen readers alone sits in a box of a pixel, is clipped away or lies above or left of the page.
  const unseen = new Map<Element, boolean>()
  const hidden = (e: Element | null): boolean => {
    if (!e || e === document.body) return false
    let is = unseen.get(e)
    if (is === undefined) {
      const s = style(e), r = e.getBoundingClientRect()
      is = (/hidden|clip/.test(s.overflowX + s.overflowY) && (r.width <= 2 || r.height <= 2)) || (s.position === 'absolute' && /^rect\((0|1)px[, ]+\1px/.test(s.clip)) ||
        /^inset\((50|100)%/.test(s.clipPath) || (r.width > 0 && r.height > 0 && (r.right + scrollX <= 0 || r.bottom + scrollY <= 0)) || hidden(e.parentElement)
      unseen.set(e, is)
    }
    return is
  }
  const faint = new Map<Element, number>()
  const opacity = (e: Element | null): number => {
    if (!e) return 1
    let is = faint.get(e)
    if (is === undefined) { is = Number(style(e).opacity) * opacity(e.parentElement); faint.set(e, is) }
    return is
  }

  // The canvas takes the colour of html, or else of body.
  const canvas = [root, document.body].map(e => paint(style(e).backgroundColor)).find(c => c[3] > 0) ?? ([255, 255, 255, 1] as const)
  const ground = over(canvas, [255, 255, 255, 1])
  /** The plain colour that an element lies on, or null over a picture or gradient. */
  const under = (e: Element | null): Paint | null => {
    const stack: Paint[] = []
    for (let p = e; p; p = p.parentElement) {
      const s = style(p)
      if (s.backgroundImage !== 'none') return null
      const c = paint(s.backgroundColor)
      if (c[3] > 0) { stack.push(c); if (c[3] === 1) break }
      // A placed box can lie over something that is not its parent.
      if ((s.position === 'absolute' || s.position === 'fixed') && c[3] < 1) return null
    }
    return stack.reverse().reduce<Paint>((below, c) => over(c, below), ground)
  }

  // -- What of the page an element can show in. --
  interface View { /** Past it nothing is ever seen. */ readonly shut: Rect; /** Past it something has to be scrolled first. */ readonly open: Rect }
  const stays = [root, document.body].some(e => /hidden|clip/.test(style(e).overflowX))
  const all: View = { shut: { left: 0, top: 0, right: stays ? width : Infinity, bottom: Infinity }, open: { left: 0, top: 0, right: width, bottom: Infinity } }
  const views = new Map<Element, View>()
  const cutTo = (view: Rect, r: DOMRect, wide: boolean, high: boolean): Rect => ({
    left: wide ? Math.max(view.left, r.left + scrollX) : view.left, right: wide ? Math.min(view.right, r.right + scrollX) : view.right,
    top: high ? Math.max(view.top, r.top + scrollY) : view.top, bottom: high ? Math.min(view.bottom, r.bottom + scrollY) : view.bottom,
  })
  /** For what stands inside this element. */
  const viewIn = (e: Element | null): View => {
    if (!e || e === document.body || e === root) return all
    let is = views.get(e)
    if (!is) {
      const s = style(e), around = viewOf(e), r = e.getBoundingClientRect(), cuts = /hidden|clip|auto|scroll/, scrolls = /auto|scroll/
      const wide = cuts.test(s.overflowX), high = cuts.test(s.overflowY), shut = cutTo(around.shut, r, wide, high)
      // What can be scrolled comes into view from as far away as there is something to scroll, in a conversation from above.
      const x = scrolls.test(s.overflowX) ? e.scrollWidth - e.clientWidth : 0, y = scrolls.test(s.overflowY) ? e.scrollHeight - e.clientHeight : 0
      is = { shut: { left: shut.left - x, top: shut.top - y, right: shut.right + x, bottom: shut.bottom + y }, open: cutTo(around.open, r, wide, high) }
      views.set(e, is)
    }
    return is
  }
  /** For the element itself. What is placed freely is not cut by a box that does not hold it. */
  const viewOf = (e: Element): View => {
    const { position } = style(e)
    return viewIn(position === 'fixed' ? null : position === 'absolute' && e instanceof HTMLElement ? e.offsetParent : e.parentElement)
  }

  /** A field of a form can be named "children", and hides those of the form from whoever asks the form. */
  const kids = (e: Element): HTMLCollection => Reflect.get(Element.prototype, 'children', e)

  const meant: Record<string, Meant> = {}
  const nameOf = (e: Element): string => {
    // A marked element is named by its mark, which reading and editing take.
    const marked = e.closest(`[${mark}]`)
    if (marked) return `${marked.getAttribute(mark)!}${marked === e ? '' : ` > ${e.localName}`}`
    const one = (x: Element) => {
      const own = x.getAttribute('id'), id = own ? `#${own}` : '', cls = !id && x.classList[0] ? `.${x.classList[0]}` : ''
      const same = x.parentElement ? [...kids(x.parentElement)].filter(o => o.tagName === x.tagName && (cls ? o.classList[0] === x.classList[0] : true)) : []
      return `${x.tagName.toLowerCase()}${id || cls}${!id && same.length > 1 ? `:${same.indexOf(x) + 1}` : ''}`
    }
    const parts: string[] = []
    const DEEP = 3
    for (let x: Element | null = e; x && x !== document.body && parts.length < DEEP; x = x.parentElement) { parts.unshift(one(x)); if (x.getAttribute('id')) break }
    return parts.join(' > ') || 'body'
  }
  const placeOf = (e: Element): string => {
    const at = nameOf(e), said = e.closest('[data-meant]')?.getAttribute('data-meant')?.match(/^([\w\s,]+):\s*(\S[^]*)$/)
    if (said) meant[at] = { kinds: said[1]!.split(/[\s,]+/).filter(Boolean), why: said[2]!.trim() }
    return at
  }

  return { root, width, stays, tenth, paint, over, hex, style, shown, hidden, opacity, ground, under, viewIn, kids, meant, placeOf }
}
