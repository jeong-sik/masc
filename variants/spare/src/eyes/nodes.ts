// Where each marked element came to lie, and how it is set. Runs inside the
// laid-out page, so it holds everything it uses or names it in `uses`.
import type { Hex } from '../colour.ts'

/** What fills something in the place of one colour. */
export type Pattern = 'gradient' | 'picture'
/** Of the images of a ground. A gradient over a picture is told as the picture. */
export function patternOf(image: string): Pattern | undefined { return image === 'none' ? undefined : image.includes('url(') ? 'picture' : 'gradient' }

export interface Placed {
  readonly mark: string
  readonly tag: string
  /** The mark of the nearest marked element around it. */
  readonly within: string | undefined
  /** Page coordinates in CSS pixels. */
  readonly x: number; readonly y: number; readonly w: number; readonly h: number
  /** It is turned or slanted, itself or with what is around it, so its place is larger than it is. */
  readonly turned?: true
  /** Its own words, without those of marked elements inside it. */
  readonly words: string
  /** These as somebody reads them, with those of the elements that stand in their lines, such as a bold one. Empty without words of its own. */
  readonly reads: string
  /** The lines that all of these were set in. */
  readonly rows: number
  /** Of its letters as they come out, zoomed and scaled by all that is around them. */
  readonly size: number
  readonly weight: number
  readonly family: string
  /** What its letters are filled with. None where nothing fills them. */
  readonly ink: Hex | Pattern | undefined
  /** The colour of a line around each of its letters. */
  readonly outlined: Hex | undefined
  /** The colour that it lays behind its words, and what lies over that colour. */
  readonly fill: Hex | undefined
  readonly behind: Pattern | undefined
  /** What its author says of it, such as what a picture shows. */
  readonly shows: string | undefined
}

/** What its own style and those around it make of an element: how much larger its area is, and whether it is turned or slanted. */
interface Moved { readonly area: number; readonly turned: boolean }

/** `MARK` is the attribute that holds the mark of an element. */
export function readNodes(MARK: string): Placed[] {
  const MOST_WORDS = 200
  const tenth = (n: number) => Math.round(n * 10) / 10
  const cell = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true })!
  const read = (css: string) => { cell.clearRect(0, 0, 1, 1); cell.fillStyle = '#000'; cell.fillStyle = css; cell.fillRect(0, 0, 1, 1); return [...cell.getImageData(0, 0, 1, 1).data] }
  /** What is nearly clear or nearly solid is taken as that. */
  const hex = (css: string): Hex | undefined => {
    const NEARLY = 5, drawn = read(css), share = drawn[3]!, solid = share > 255 - NEARLY
    if (share < NEARLY) return undefined
    // Of a colour that lets much through a canvas keeps a few steps only, so it is read from the same text without its share.
    const rgb = solid ? drawn : read(css.replace(/(?:,| \/) [\d.]+\)$/, ')'))
    return `#${[...rgb.slice(0, 3), ...(solid ? [] : [share])].map(v => v.toString(16).padStart(2, '0')).join('')}`
  }
  // Letters that are clear themselves show a ground around them that is cut to its letters.
  const isCut = ({ backgroundClip }: CSSStyleDeclaration) => backgroundClip.includes('text')
  const inkOf = (letters: Element): Hex | Pattern | undefined => {
    const own = getComputedStyle(letters), plain = hex(own.webkitTextFillColor || own.color)
    if (plain) return plain
    for (let e: Element | null = letters; e; e = e.parentElement) {
      const s = getComputedStyle(e)
      if (isCut(s)) return patternOf(s.backgroundImage) ?? hex(s.backgroundColor)
    }
    return undefined
  }
  const moves = new Map<Element, Moved>()
  const movedBy = (e: Element | null): Moved => {
    if (!e) return { area: 1, turned: false }
    let moved = moves.get(e)
    if (!moved) {
      const { scale, rotate, transform } = getComputedStyle(e), [x = 1, y = x] = scale === 'none' ? [] : scale.split(' ').map(Number), { a, b, c, d } = new DOMMatrix(transform)
      const around = movedBy(e.parentElement)
      moved = { area: Math.abs(x * y * (a * d - b * c)) * around.area, turned: around.turned || !/^(none|0deg)$/.test(rotate) || b !== 0 || c !== 0 }
      moves.set(e, moved)
    }
    return moved
  }
  const sizeOf = (e: Element) => Math.round(parseFloat(getComputedStyle(e).fontSize) * (e.currentCSSZoom ?? 1) * Math.sqrt(movedBy(e).area) * 100) / 100
  const displays = new Map<Element, string>()
  const displayOf = (e: Element) => { const is = displays.get(e) ?? getComputedStyle(e).display; displays.set(e, is); return is }
  const isPlain = (e: Element) => /^(inline|contents|ruby)$/.test(displayOf(e))
  /** An inline-block stands in the line around it too. */
  const standsIn = (e: Element, line: Element): boolean => e === line || ((isPlain(e) || displayOf(e).startsWith('inline-')) &&
    (displayOf(e) === 'contents' || e.checkVisibility({ visibilityProperty: true, opacityProperty: true })) && !!e.parentElement && standsIn(e.parentElement, line))
  /** The box whose line it stands in. */
  const boxOf = (e: Element): Element => (isPlain(e) && e.parentElement ? boxOf(e.parentElement) : e)
  const range = document.createRange()
  const textOf = (e: Element, back: boolean): Pick<Placed, 'words' | 'reads' | 'rows'> => {
    let words = '', reads = '', rows = 0, isApart = false, box: Element | undefined, last: DOMRect | undefined
    const inside = document.createTreeWalker(e, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
    for (let t = inside.nextNode(); t; t = inside.nextNode()) {
      // A break, a picture or another box parts the words around it, and a place where a line may end does not.
      if (t instanceof Element) { isApart ||= t.localName !== 'wbr' && (!isPlain(t) || t.localName === 'svg' || !t.textContent?.trim()); continue }
      // Words count for the nearest mark above them.
      const holder = t.parentElement!, own = holder.closest(`[${MARK}]`) === e, said = (t.nodeValue ?? '').replace(/\s+/g, ' ')
      if (!(own || standsIn(holder, e)) || holder.closest('style,script,template,svg')) continue
      if (!said.trim()) { isApart = true; continue }
      if (own) words += (words && !words.endsWith(' ') && !said.startsWith(' ') ? ' ' : '') + said
      reads += (isApart || boxOf(holder) !== box ? ' ' : '') + said
      isApart = false; box = boxOf(holder)
      range.selectNodeContents(t)
      for (const q of range.getClientRects()) {
        if (!q.width) continue
        // A line goes on beside the letter before, also where the next one is smaller, larger or raised.
        const isLevel = last && Math.min(last.bottom, q.bottom) - Math.max(last.top, q.top) > Math.min(last.height, q.height) / 2, SLACK = q.height / 3
        if (!isLevel || (back ? q.right > last!.left + SLACK : q.left < last!.right - SLACK)) rows++
        last = q
      }
    }
    return { words: words.trim().slice(0, MOST_WORDS), reads: words && reads.replace(/\s+/g, ' ').trim().slice(0, MOST_WORDS), rows }
  }
  const placed = new Map<string, Placed>()
  for (const e of document.body.querySelectorAll(`[${MARK}]`)) {
    const mark = e.getAttribute(MARK)!, s = getComputedStyle(e), r = e.getBoundingClientRect()
    if (!e.checkVisibility({ visibilityProperty: true, opacityProperty: true })) continue
    const text = e.tagName === 'svg' ? { words: '', reads: '', rows: 0 } : textOf(e, s.direction === 'rtl')
    if (!r.width && !r.height && !text.words) continue
    const around = e.parentElement?.closest(`[${MARK}]`)?.getAttribute(MARK) ?? undefined
    const label = e.getAttribute('aria-label') ?? e.getAttribute('alt') ?? e.querySelector(':scope > title')?.textContent ?? undefined
    const one: Placed = {
      mark, tag: e.localName, within: around === mark ? undefined : around,
      x: tenth(r.left + scrollX), y: tenth(r.top + scrollY), w: tenth(r.width), h: tenth(r.height), ...(movedBy(e).turned ? { turned: true } : {}),
      ...text, size: sizeOf(e), weight: Number(s.fontWeight),
      family: s.fontFamily.split(',')[0]!.replace(/["']/g, '').trim(), ink: inkOf(e), outlined: parseFloat(s.webkitTextStrokeWidth) > 0 ? hex(s.webkitTextStrokeColor) : undefined,
      fill: isCut(s) ? undefined : hex(s.backgroundColor), behind: isCut(s) ? undefined : patternOf(s.backgroundImage), shows: label?.trim() || undefined,
    }
    // A part whose markup begins with several elements is one thing on the page.
    const first = placed.get(mark)
    if (!first) { placed.set(mark, one); continue }
    const x = Math.min(first.x, one.x), y = Math.min(first.y, one.y)
    placed.set(mark, { ...first, x, y, w: tenth(Math.max(first.x + first.w, one.x + one.w) - x), h: tenth(Math.max(first.y + first.h, one.y + one.h) - y), words: `${first.words} ${one.words}`.trim(), reads: `${first.reads} ${one.reads}`.trim(), rows: first.rows + one.rows })
  }
  return [...placed.values()]
}
readNodes.uses = [patternOf]
