// What is done to the cells of a sheet of parts, and read from them. All of
// these run inside the page.
import type { Region } from '../eyes/look.ts'
import { readRules, type Rule } from '../eyes/rules.ts'
import type { Place, Reach } from './layout.ts'

export interface Box extends Region { readonly mark: string }

/** What its rules wait for, as far as `waitedOn` asks. */
export function selectorsIn(MARK: string): Pick<Rule, 'on' | 'selector'>[] { return readRules(MARK, value => value).rules.map(({ on, selector }) => ({ on, selector })) }
selectorsIn.uses = [readRules]

/** Gives each element its cell and a number in there, as in `12.3`. The outermost ones of a part have one mark together, and each of them can be in a state. */
export function count(CELL: string, NTH: string): void {
  for (const [n, cell] of document.querySelectorAll(CELL).entries()) for (const [i, e] of cell.querySelectorAll('*').entries()) e.setAttribute(NTH, `${n}.${i}`)
}
/** The numbers of all that opens something outside of its cell, such as another part. That is on the page and not here, so nothing would open. */
export function opensElsewhere(NTH: string): string[] {
  return [...document.querySelectorAll('[popovertarget], [commandfor]')].flatMap(e => {
    const goal = document.getElementById(e.getAttribute('popovertarget') ?? e.getAttribute('commandfor') ?? '')
    return goal || e.hasAttribute('aria-expanded') ? [] : [e.getAttribute(NTH) ?? '']
  })
}
/** The cells in which an animation runs. In those at rest none does. */
export function movingIn(CELL: string): number[] {
  const cells = [...document.querySelectorAll(CELL)]
  return document.getAnimations().flatMap(a => {
    const cell = a instanceof CSSAnimation && a.playState === 'running' && a.effect instanceof KeyframeEffect ? a.effect.target?.closest(CELL) : undefined
    return cell ? [cells.indexOf(cell)] : []
  })
}
/** Takes the others out, and all numbers. */
export function leave(kept: readonly number[], CELL: string, NTH: string): void {
  for (const e of document.querySelectorAll(`[${NTH}]`)) e.removeAttribute(NTH)
  for (const [n, cell] of document.querySelectorAll(CELL).entries()) if (!kept.includes(n)) cell.remove()
}

/** The cells with a select, and whether its styles have the page draw the list. All others are drawn by the system, and are on no picture. */
export function listsIn(CELL: string): { readonly cell: number; readonly isDrawn: boolean }[] {
  return [...document.querySelectorAll(CELL)].flatMap((cell, n) => {
    const e = cell.querySelector('select:enabled')
    return e ? [{ cell: n, isDrawn: getComputedStyle(e).appearance === 'base-select' }] : []
  })
}
export function isListOpen(cell: number, CELL: string): boolean { return document.querySelectorAll(CELL)[cell]?.querySelector('select:enabled')?.matches(':open') ?? false }

/**
 * Puts what stands by the window below its cell. One that is as wide as the window has room there only up to this width.
 * The rules stand with the foundation: what is written on an element, or among the styles, would be taken for its author's.
 */
function hang(widest: number, CELL: string, HUNG: string): void {
  const all = [...document.querySelectorAll<HTMLElement>(`[${HUNG}]`)], APART = 8
  if (!all.length) return
  const sheet = document.getElementById(HUNG) ?? document.head.appendChild(Object.assign(document.createElement('style'), { id: HUNG }))
  sheet.setAttribute('data-from', 'foundation')
  const put = (tooWide: readonly HTMLElement[]) => {
    // In a layer these win also over what is important to the author.
    sheet.textContent = `@layer { ${all.map(e => {
      const { left, bottom } = e.closest(CELL)!.getBoundingClientRect(), inset = `${bottom + APART}px auto auto ${left}px`
      const sets = { position: 'absolute', inset, margin: '0', translate: 'none', transform: 'none', 'position-area': 'none', ...(tooWide.includes(e) ? { 'max-width': `${widest}px` } : {}) }
      return `[${HUNG}="${e.getAttribute(HUNG)}"] { ${Object.entries(sets).map(([name, value]) => `${name}: ${value} !important`).join('; ')} }`
    }).join('\n')} }`
  }
  put([])
  put(all.filter(e => e.offsetWidth > widest))
}
/** Finds what stands by the window and not by its button: it stays where it is when its cell goes away. Gives the numbers of the cells where that is a popover. A dialog is to stand so. */
export function findHung(CELL: string, HUNG: string): number[] {
  const FAR = 100, cells = [...document.querySelectorAll<HTMLElement>(CELL)], leftOf = (e: Element) => e.getBoundingClientRect().left
  const all = cells.flatMap((cell, n) => [...cell.querySelectorAll(':popover-open, :modal')].map(e => ({ e, n, was: leftOf(e) })))
  for (const cell of cells) cell.style.marginLeft = `${FAR}px`
  const hung = all.filter(({ e, was }) => Math.abs(leftOf(e) - was) < FAR / 2)
  for (const cell of cells) cell.style.marginLeft = ''
  for (const [i, { e }] of hung.entries()) e.setAttribute(HUNG, `${i}`)
  return hung.flatMap(({ e, n }) => (e.matches(':modal') ? [] : [n]))
}

/**
 * How far what is in each cell reaches at each of these widths. What something around it cuts off does not count, and
 * what lies above all else does. What is only for screen readers can lie far to the left of the page or above it.
 */
export function reachesAt(widths: readonly number[], CELL: string, HUNG: string): Reach[][] {
  const CLIPS = /auto|scroll|hidden|clip/, all = [...document.querySelectorAll<HTMLElement>(CELL)].map(cell => {
    const reaching = [...cell.querySelectorAll(':is(:popover-open, :modal), :is(:popover-open, :modal) *, option')], left = [...cell.children]
    for (let e = left.pop(); e; e = left.pop()) { reaching.push(e); if (e.localName !== 'svg' && !CLIPS.test(getComputedStyle(e).overflow)) left.push(...e.children) }
    return { cell, reaching, within: [...cell.querySelectorAll('*')] }
  })
  return widths.map(width => {
    for (const { cell } of all) cell.style.width = `${width}px`
    hang(Math.max(...widths), CELL, HUNG)
    return all.map(({ cell, reaching, within }) => {
      const own = cell.getBoundingClientRect(), drawn = reaching.filter(e => e.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
      const boxes = drawn.map(e => e.getBoundingClientRect()).filter(r => r.width && r.height && r.right > 0 && r.bottom > 0)
      return {
        left: Math.min(0, ...boxes.map(r => r.left - own.left)), top: Math.min(0, ...boxes.map(r => r.top - own.top)),
        right: Math.max(0, ...boxes.map(r => r.right - own.left)), bottom: Math.max(own.height, ...boxes.map(r => r.bottom - own.top)),
        // A pixel comes of rounding.
        full: within.filter(e => e.scrollWidth > e.clientWidth + 1 || e.scrollHeight > e.clientHeight + 1).length,
      }
    })
  })
}
reachesAt.uses = [hang]

export function place(places: readonly Place[], widest: number, CELL: string, HUNG: string): void {
  for (const [i, cell] of document.querySelectorAll<HTMLElement>(CELL).entries()) { const { x, y, width } = places[i]!; cell.style.cssText = `left: ${x}px; top: ${y}px; width: ${width}px` }
  hang(widest, CELL, HUNG)
}
place.uses = [hang]

/**
 * Has each cell painted by itself, or all of them as one again. A browser paints a page in tiles, and what lies over the
 * edge of two comes out otherwise by a step, so a cell that only gave way would have another picture.
 */
export function paintApart(isApart: boolean, CELL: string, APART: string): void {
  if (!isApart) { document.getElementById(APART)?.remove(); return }
  const alone = '{ will-change: transform !important }'
  document.head.append(Object.assign(document.createElement('style'), { id: APART, textContent: `${CELL}, :popover-open, :modal ${alone} ::picker(select) ${alone}` }))
}

/** Writes on the sheet what stands where. All has been measured by then, so none of this is taken for a part. `boxes` are what is shown by a mark; of two with one mark the last is. */
export function label(names: readonly { readonly x: number; readonly y: number; readonly text: string; readonly isPart: boolean }[], boxes: readonly Box[], MARK: string): void {
  const colour = getComputedStyle(document.body).color
  const put = (style: string, text: string) => {
    const e = document.createElement('design_name')
    e.style.cssText = `all: initial; display: block; position: absolute; color: ${colour}; white-space: nowrap; ${style}`
    e.textContent = text
    document.body.prepend(e)
    return e
  }
  for (const { x, y, text, isPart } of names) put(`left: ${x}px; top: ${y}px; font: ${isPart ? '600 14px/20px' : '12px/16px'} system-ui, sans-serif; opacity: ${isPart ? 1 : 0.65}`, text)
  for (const { mark, x, y, width, height } of boxes) put(`left: ${x}px; top: ${y}px; width: ${width}px; height: ${height}px`, '').setAttribute(MARK, mark)
}
