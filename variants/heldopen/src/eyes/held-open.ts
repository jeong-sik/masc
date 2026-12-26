// A long word, such as an address, holds the column of a row or a grid open, and
// the page runs past its edge. Whether one style would end that is not guessed:
// it is put on, the page is measured, and it is taken off again.
import type { Inside } from './inside.ts'

/** Runs inside the page. The items of rows and grids that need nothing but `min-width: 0` for the page to fit its screen. */
export function readHeldOpen({ root, width, placeOf }: Inside): string[] {
  const isPast = () => root.scrollWidth - width > 1
  const boxAround = (e: Element): Element => { const up = e.parentElement!; return getComputedStyle(up).display === 'contents' ? boxAround(up) : up }
  const eased = new Map<Element, string | null>()
  while (isPast()) {
    // Only an item that is wider than what holds it. Once it no longer is, one further in can be.
    const next = [...document.body.querySelectorAll('*')].filter(e =>
      !eased.has(e) && getComputedStyle(e).minWidth === 'auto' && e.getBoundingClientRect().width > boxAround(e).clientWidth + 1)
    if (!next.length) break
    for (const e of next) { const was = e.getAttribute('style'); eased.set(e, was); e.setAttribute('style', `min-width: 0 !important; ${was ?? ''}`) }
  }
  const fits = !isPast()
  for (const [e, was] of eased) { if (was === null) e.removeAttribute('style'); else e.setAttribute('style', was) }
  return fits ? [...eased.keys()].map(placeOf) : []
}
