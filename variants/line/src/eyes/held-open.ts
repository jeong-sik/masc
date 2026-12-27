// A long word, such as an address, holds the column of a row or a grid open, and
// the page runs past its edge. Whether one style would end that is not guessed:
// it is put on, the page is measured, and it is taken off again.
import type { Inside } from './inside.ts'

/** Gives an element a style beside its own, and hands back what takes it off again. */
export function putOn(e: Element, css: string): () => void {
  const was = e.getAttribute('style')
  e.setAttribute('style', `${css}; ${was ?? ''}`)
  return () => { if (was === null) e.removeAttribute('style'); else e.setAttribute('style', was) }
}

/** Runs inside the page. The items of rows and grids that need nothing but `min-width: 0` for the page to fit its screen. */
export function readHeldOpen({ root, width, placeOf }: Inside): string[] {
  const isPast = () => root.scrollWidth - width > 1
  const boxAround = (e: Element): Element => { const up = e.parentElement!; return getComputedStyle(up).display === 'contents' ? boxAround(up) : up }
  const eased = new Map<Element, () => void>()
  while (isPast()) {
    // Only an item that is wider than what holds it. Once it no longer is, one further in can be.
    const next = [...document.body.querySelectorAll('*')].filter(e =>
      !eased.has(e) && getComputedStyle(e).minWidth === 'auto' && e.getBoundingClientRect().width > boxAround(e).clientWidth + 1)
    if (!next.length) break
    for (const e of next) eased.set(e, putOn(e, 'min-width: 0 !important'))
  }
  const fits = !isPast()
  for (const takeOff of eased.values()) takeOff()
  return fits ? [...eased.keys()].map(placeOf) : []
}
readHeldOpen.uses = [putOn]
