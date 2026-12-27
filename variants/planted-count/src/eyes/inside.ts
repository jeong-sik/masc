// What the functions that read a page share. It runs inside the page: `run`
// sends it there as text together with the functions that name it in `uses`.
import type { Hex } from '../colour.ts'
import { goesLeft } from './side.ts'

export type Paint = readonly [red: number, green: number, blue: number, alpha: number]
/** In page coordinates, in CSS pixels. */
export interface Rect { readonly left: number; readonly top: number; readonly right: number; readonly bottom: number }

export type Inside = ReturnType<typeof inside>

/** `mark` is the attribute that holds the mark of an element, and `held` the one that holds what was written into data-meant at the places of parts. */
export function inside(mark: string, held?: string) {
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
  /** Whether nothing is seen of a picture that came. Of some files a browser tells the size and that it decoded them, and draws
   *  nothing, such as an AVIF laid in tiles whose height is odd, which the tools of macOS write. */
  const isClear = (picture: HTMLImageElement): boolean => {
    const SIDE = 64, small = Object.assign(document.createElement('canvas'), { width: SIDE, height: SIDE }).getContext('2d', { willReadFrequently: true })!
    // This takes the mean of the points that fall together. The other two can pass over the thin lines of a large picture.
    small.imageSmoothingQuality = 'medium'
    small.drawImage(picture, 0, 0, SIDE, SIDE)
    return small.getImageData(0, 0, SIDE, SIDE).data.every(v => !v)
  }
  const hex = (c: Paint): Hex => `#${[c[0], c[1], c[2]].map(v => Math.round(v).toString(16).padStart(2, '0')).join('')}`

  const styles = new Map<Element, CSSStyleDeclaration>()
  const style = (e: Element) => { let s = styles.get(e); if (!s) { s = getComputedStyle(e); styles.set(e, s) } return s }
  const shown = (e: Element) => e.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })
  /** The page begins at its right side, and goes on to the left. */
  const back = goesLeft()
  // Text for screen readers alone sits in a box of a pixel, is clipped away or lies before the page, where nobody can scroll.
  const unseen = new Map<Element, boolean>()
  const hidden = (e: Element | null): boolean => {
    if (!e || e === document.body) return false
    let is = unseen.get(e)
    if (is === undefined) {
      const s = style(e), r = e.getBoundingClientRect()
      is = (/hidden|clip/.test(s.overflowX + s.overflowY) && (r.width <= 2 || r.height <= 2)) || (s.position === 'absolute' && /^rect\((0|1)px[, ]+\1px/.test(s.clip)) ||
        /^inset\((50|100)%/.test(s.clipPath) || (r.width > 0 && r.height > 0 && ((back ? r.left + scrollX >= width : r.right + scrollX <= 0) || r.bottom + scrollY <= 0)) || hidden(e.parentElement)
      unseen.set(e, is)
    }
    return is
  }

  // The canvas takes the colour of html, or else of body. Below that a browser has one of its own, which is dark where a page says that it can be.
  const probe = root.appendChild(document.createElement('i'))
  probe.style.setProperty('color', 'Canvas', 'important')
  const blank = paint(getComputedStyle(probe).color)
  probe.remove()
  const ground = over([root, document.body].map(e => paint(style(e).backgroundColor)).find(c => c[3] > 0) ?? blank, blank)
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

  /** Part of a picture of something, such as a drawn card or screen. */
  const isDrawn = (e: Element) => !!e.closest('[role="img"]:not(svg), [aria-hidden="true"]')
  /** Part of a control that cannot be used. */
  const isIdle = (e: Element) => !!e.closest(':disabled, [aria-disabled="true"]')
  /** Shapes and letters that a drawing only cuts, fills or repeats something with. */
  const isKept = (e: Element) => !!e.closest('clipPath, mask, defs, symbol, pattern')

  // -- What of the page an element can show in. --
  const onPage = (r: DOMRect): Rect => ({ left: r.left + scrollX, top: r.top + scrollY, right: r.right + scrollX, bottom: r.bottom + scrollY })
  const areaOf = ({ left, top, right, bottom }: Rect) => ({ x: tenth(left), y: tenth(top), w: tenth(Math.max(0, right - left)), h: tenth(Math.max(0, bottom - top)) })
  /** What two boxes share, and how much that is. */
  const both = (a: Rect, b: Rect): Rect => ({ left: Math.max(a.left, b.left), top: Math.max(a.top, b.top), right: Math.min(a.right, b.right), bottom: Math.min(a.bottom, b.bottom) })
  const extent = (r: Rect) => Math.max(0, r.right - r.left) * Math.max(0, r.bottom - r.top)

  // -- What stays on the screen while the page moves below it. --
  const DRAWN = 0.05      // How opaque a fill has to be.
  const ROOM = 2          // Above a bar, in heights of the line that comes out there.
  const MOST = 0.9        // Of the screen.
  const isHeld = (e: Element | null): boolean => !!e && (/fixed|sticky/.test(style(e).position) || isHeld(e.parentElement))
  const bars = [...document.body.querySelectorAll('*')].flatMap(e => {
    const s = style(e), isDrawn = paint(s.backgroundColor)[3] > DRAWN || s.backgroundImage !== 'none'
    return isDrawn && isHeld(e) && shown(e) && !hidden(e) ? [{ bar: e, box: onPage(e.getBoundingClientRect()) }] : []
  })
  const isLayer = ({ left, top, right, bottom }: Rect) => right - left >= MOST * width && bottom - top >= MOST * innerHeight
  const stops = [root, document.body].some(e => /hidden|clip/.test(style(e).overflowY)), rest = stops ? 0 : root.scrollHeight - innerHeight
  /** Where a page ends that cannot be scrolled down. One that only a dialog holds goes on. */
  const end = stops && !bars.some(({ box }) => isLayer(box)) ? innerHeight : null
  /** Whether one of them lies over this part of an element, and only for now: the page is scrolled from under a bar that
   *  has room above it, and a layer over the whole screen is closed. */
  const isBehind = (e: Element, part: Rect): boolean => bars.some(({ bar, box }) => {
    const here = both(part, box), goes = part.bottom - box.top
    if (!extent(here) || bar.contains(e)) return false
    const passes = !isHeld(e) && box.top > ROOM * (part.bottom - part.top) && goes <= rest, closes = isLayer(box)
    const stack = passes || closes ? document.elementsFromPoint((here.left + here.right) / 2 - scrollX, (here.top + here.bottom) / 2 - scrollY) : []
    // An element can hold words of its own and also what lies over them, such as another bar, so only its own place in the stack tells.
    // One that lets clicks through is not in there. It lies as deep as the box around it.
    const over = stack.findIndex(o => bar.contains(o)), own = stack.findIndex(o => o.contains(e))
    return over >= 0 && (own < 0 || over < own)
  })

  interface View {
    /** Past it nothing is ever seen. */ readonly shut: Rect; /** Past it something on the page has to be scrolled first. */ readonly open: Rect
    /** Something moves it within the box that cuts it off, or can. */ readonly shifts: boolean
    /** It never stops moving through that box. */ readonly rolls: boolean
  }
  const SHIFTS = /transform|translate|left|top|right|bottom|inset|margin/i
  const isShifted = (s: CSSStyleDeclaration) => !/^(none|matrix\(.*, 0, 0\))$/.test(s.transform) || !/^(none|0px( 0px)*)$/.test(s.translate) ||
    (/[1-9]/.test(s.transitionDuration) && (/\ball\b/.test(s.transitionProperty) || SHIFTS.test(s.transitionProperty)))
  const endless = new Set<Element>()
  for (const { effect } of document.getAnimations()) {
    if (!(effect instanceof KeyframeEffect) || !effect.target || effect.pseudoElement || effect.getTiming().iterations !== Infinity) continue
    if (effect.getKeyframes().some(k => Object.keys(k).some(p => SHIFTS.test(p)))) endless.add(effect.target)
  }
  const stays = [root, document.body].some(e => /hidden|clip/.test(style(e).overflowX))
  const EVERYWHERE: Rect = { left: -Infinity, top: -Infinity, right: Infinity, bottom: Infinity }
  const page: Rect = { left: back && !stays ? -Infinity : 0, top: 0, right: back || stays ? width : Infinity, bottom: end ?? Infinity }
  const screen: Rect = { left: 0, top: 0, right: width, bottom: Infinity }
  const views = new Map<Element, View>()
  const cutTo = (view: Rect, r: Rect, wide: boolean, high: boolean): Rect =>
    both(view, { left: wide ? r.left : -Infinity, right: wide ? r.right : Infinity, top: high ? r.top : -Infinity, bottom: high ? r.bottom : Infinity })
  /** For what stands inside this element. */
  const viewIn = (e: Element | null): View => {
    if (!e || e === document.body || e === root) return { shut: page, open: page, shifts: false, rolls: false }
    let is = views.get(e)
    if (!is) {
      const s = style(e), around = viewOf(e), r = onPage(e.getBoundingClientRect()), cuts = /hidden|clip|auto|scroll/, scrolls = /auto|scroll/
      const wide = cuts.test(s.overflowX), high = cuts.test(s.overflowY), dots = wide && s.textOverflow !== 'clip', clamped = high && s.webkitLineClamp !== 'none'
      // An ellipsis tells that there is more. It stands in the place of the last letters, two at most.
      const more = (dots && e.scrollWidth > e.clientWidth) || (clamped && e.scrollHeight > e.clientHeight), LETTERS = 2
      const end = more ? r.right - parseFloat(s.borderRightWidth) - parseFloat(s.paddingRight) - LETTERS * parseFloat(s.fontSize) : Infinity
      // What stands outside of the box that cuts it off, and is moved or can be, comes into view when somebody asks for it: a drawer,
      // a caption, the next picture. So does all of a band that is as long as its window and never stops.
      const { shut: hole } = around, shifts = around.shifts || isShifted(s), out = extent(r) > 0 && extent(both(hole, r)) < 1
      const rolls = around.rolls || (endless.has(e) && (r.right - r.left > hole.right - hole.left - 1 || r.bottom - r.top > hole.bottom - hole.top - 1))
      const cut = cutTo(rolls || (shifts && out) ? EVERYWHERE : hole, r, wide, high), open = cutTo(around.open, r, wide, high)
      const shut = { ...cut, right: dots ? Infinity : cut.right, bottom: clamped ? Infinity : cut.bottom }
      // What can be scrolled comes into view from as far away as there is something to scroll, in a conversation from above.
      const x = scrolls.test(s.overflowX) ? e.scrollWidth - e.clientWidth : 0, y = scrolls.test(s.overflowY) ? e.scrollHeight - e.clientHeight : 0
      is = {
        shut: { left: shut.left - x, top: shut.top - y, right: shut.right + x, bottom: shut.bottom + y },
        open: { ...open, right: Math.min(open.right, end) }, shifts: shifts && !wide && !high, rolls,
      }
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

  /** What authors wrote into data-meant, by the place that it holds for, the nearest first. */
  const meant: Record<string, string[]> = {}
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
  const MEANT = held ? `[data-meant], [${held}]` : '[data-meant]'
  /** What is written there for an element itself, and then for the parts that it stands for. */
  const saidOn = (e: Element): readonly string[] => [e.getAttribute('data-meant') ?? [], held ? JSON.parse(e.getAttribute(held) ?? '[]') as string[] : []].flat()
  const placeOf = (e: Element): string => {
    const at = nameOf(e), said: string[] = []
    for (let p = e.closest(MEANT); p; p = p.parentElement?.closest(MEANT) ?? null) said.push(...saidOn(p))
    if (said.length) meant[at] = [...new Set([...said, ...(meant[at] ?? [])])]
    return at
  }

  /** Every place where something is written into it, with that. What stands in it is named too, since the browser tells of things that no function here does. */
  const marked = () => {
    for (const e of document.body.querySelectorAll(`:is(${MEANT}) [${mark}]`)) placeOf(e)
    return [...document.body.querySelectorAll(MEANT)].flatMap(e => saidOn(e).map(say => ({ at: placeOf(e), say })))
  }

  return {
    root, width, back, stays, end, screen, tenth, paint, over, isClear, hex, style, shown, hidden, isDrawn, isIdle, isKept, ground, under,
    onPage, areaOf, both, extent, viewIn, viewOf, isBehind, kids, meant, marked, placeOf,
  }
}
inside.uses = [goesLeft]
