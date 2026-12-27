// What makes a page run past its edge. A box that a long word made wide reaches
// as far as the word, and so does all else in that box. No place tells which of
// them it was, so each is left alone on the page for a moment, and that is measured.
import { putOn } from './held-open.ts'
import type { Inside } from './inside.ts'
import { settleAll } from './rest.ts'

/**
 * Runs inside the page. What runs past the edge with all else gone, while no part
 * of it does so alone: a long word, a wide box, or a row of things that would have
 * room each by itself. The widest comes first. An animation of what was gone has
 * begun again, so the page has to be brought to rest after this.
 */
export function readTooWide({ root, width, back, onPage, kids, placeOf }: Inside): string[] {
  const MOST = 3          // As many are told. A further one is only counted, and so no part of it is looked for.
  const found = new Set<Element>(), past = () => root.scrollWidth - width, takeAway = (e: Element) => putOn(e, 'display: none !important')
  const search = (e: Element): void => {
    // Of a text, words in an element of their own are no part, but a picture in its line is one.
    const isText = [...e.childNodes].some(n => n instanceof Text && n.data.trim())
    const parts = [...kids(e)].filter(part => !(isText && part.textContent?.trim() && getComputedStyle(part).display === 'inline')).map(part => ({ part, bring: takeAway(part) }))
    const alone = <T>({ part, bring }: (typeof parts)[number], run: () => T): T => { bring(); settleAll(); const is = run(); takeAway(part); return is }
    // A box that has lost its height with its parts can count for nothing in what is scrolled, so its own side is asked too.
    const { left, right } = onPage(e.getBoundingClientRect()), isItself = Math.max(past(), back ? -left : right - width) > 1
    const wide = isItself ? [] : parts.map(one => ({ ...one, by: alone(one, past) })).filter(({ by }) => by > 1).sort((a, b) => b.by - a.by)
    for (const one of wide) if (found.size < MOST) alone(one, () => search(one.part)); else found.add(one.part)
    // The rows of a table share its columns, so it is as a whole that it has no room.
    if (!wide.length) found.add((e.matches('tr, thead, tbody, tfoot') && e.closest('table')) || e)
    for (const { bring } of parts) bring()
  }
  search(document.body)
  return [...new Set([...found].map(placeOf))]
}
readTooWide.uses = [putOn, settleAll]
