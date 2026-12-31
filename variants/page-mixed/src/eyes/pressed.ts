// What is pressed or typed into, and how large it is for a finger. Runs inside
// the page.
import type { Area } from './boxes.ts'
import type { Inside, Rect } from './inside.ts'

export interface Pressed extends Area { readonly at: string }

export function readPressed({ style, shown, hidden, onPage, areaOf, placeOf }: Inside): Pressed[] {
  const PRESSED = 'a[href], button, summary, select, textarea, input, [role="button"]'
  /** It stands in a line as words do, and is as high as its letters, whatever it holds. */
  const isSet = (e: Element) => e instanceof HTMLElement && /^(inline|contents)$/.test(style(e).display)
  const boxesOf = (e: Element): Rect[] => [e, ...(isSet(e) ? e.querySelectorAll('*') : [])].filter(one => shown(one) && !hidden(one))
    .map(one => one.getBoundingClientRect()).filter(r => r.width >= 1 && r.height >= 1).map(onPage)
  /** The box whose lines it stands in. */
  const holderOf = (e: Element): Element => { let box = e; while (box !== document.body && box.parentElement && isSet(box)) box = box.parentElement; return box }
  /** Whether other words run along with a link, which is as high as their line then. WCAG 2.2, 2.5.5 leaves these out, and nothing for the room that it has around it. */
  const isInWords = (link: Element): boolean => {
    const box = holderOf(link), texts = document.createTreeWalker(box, NodeFilter.SHOW_TEXT)
    for (let text = texts.nextNode(); text; text = texts.nextNode()) {
      const by = text.parentElement!
      if (/[\p{L}\p{N}]/u.test(text.nodeValue!) && !by.closest(PRESSED) && holderOf(by) === box && shown(by) && !hidden(by)) return true
    }
    return false
  }
  /** A box to tick takes the finger on its label too, which is often all that shows of it. */
  const labelsOf = (e: Element): Element[] => (e instanceof HTMLInputElement && /^(checkbox|radio|file)$/.test(e.type) ? [...e.labels ?? []].filter(label => boxesOf(label).length) : [])

  return [...document.body.querySelectorAll(PRESSED)].flatMap((e): Pressed[] => {
    const labels = labelsOf(e), boxes = [e, ...labels].flatMap(boxesOf)
    if (!boxes.length || (e.matches('a:not([role="button"])') && isSet(e) && isInWords(e))) return []
    const all = boxes.reduce((a, b) => ({ left: Math.min(a.left, b.left), top: Math.min(a.top, b.top), right: Math.max(a.right, b.right), bottom: Math.max(a.bottom, b.bottom) }))
    return [{ at: placeOf(labels[0] ?? e), ...areaOf(all) }]
  })
}
