// All that can be read on a page, once, and where each element stands in it. A
// difference tells by this whether words are gone or only stand in another
// element. Runs inside the laid-out page, so it holds everything it uses.

export interface Said {
  /** The words of each box stand in a line of their own. Whether there is a space between two boxes, nobody sees. */
  readonly text: string
  /** From where to where of it an element reaches, by its mark. One without words in it is left out. */
  readonly spans: ReadonlyMap<string, readonly [from: number, to: number]>
}

/** `MARK` is the attribute that holds the mark of an element. */
export function readSaid(MARK: string): Said {
  const APART = '\n'
  const displays = new Map<Element, string>()
  const displayOf = (e: Element): string => { const is = displays.get(e) ?? getComputedStyle(e).display; displays.set(e, is); return is }
  /** The box whose lines it stands in. */
  const boxOf = (e: Element): Element => { let box = e; while (/^(inline|contents|ruby)$/.test(displayOf(box)) && box.parentElement) box = box.parentElement; return box }
  /** Whether somebody sees the words of an element. One without a box shows them as what holds it does. */
  const seen = new Map<Element | null, boolean>([[null, true]]), marked = (e: Element | null) => e?.closest(`[${MARK}]`) ?? null
  const spans = new Map<string, readonly [number, number]>()
  let text = '', gap = '', last: Element | undefined
  /** What is still to be read, the next one last, and after what an element holds where it began. */
  const left: (Node | { readonly mark: string; readonly from: number })[] = [document.body]
  for (let next = left.pop(); next; next = left.pop()) {
    if (!(next instanceof Node)) {
      // One mark for several elements is one thing, as in nodes.ts.
      const { mark, from } = next, known = spans.get(mark)
      if (text.length > from) spans.set(mark, known ? [Math.min(known[0], from), text.length] : [from, text.length])
      continue
    }
    if (next instanceof Element) {
      if (/^(style|script|template)$/.test(next.localName)) continue
      // A break and a picture part the words around them, and a place where a line may end does not.
      const isPicture = next.localName === 'svg'
      if (isPicture || (next.localName !== 'wbr' && !next.hasChildNodes())) gap = APART
      if (isPicture) continue
      const mark = next.getAttribute(MARK)
      if (mark !== null) {
        seen.set(next, displayOf(next) === 'contents' ? !!seen.get(marked(next.parentElement)) : next.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
        left.push({ mark, from: text.length })
      }
      for (let i = next.childNodes.length; i--;) left.push(next.childNodes[i]!)
      continue
    }
    if (!(next instanceof Text) || !seen.get(marked(next.parentElement))) continue
    const said = next.data.replace(/\s+/g, ' '), words = said.trim(), box = boxOf(next.parentElement!)
    if (said.startsWith(' ')) gap ||= ' '
    if (!words) continue
    text += (text && (box === last ? gap : APART)) + words
    gap = said.endsWith(' ') ? ' ' : ''
    last = box
  }
  return { text, spans }
}
