// What a page holds, for whoever wants to see it with something else in it: its
// texts, and the things that can be more or fewer. The functions run inside the
// laid-out page. `mark` and `of` are the attributes that hold the mark of an
// element and the names of the parts that draw it, and `at` is the mark of the
// only element to change, or null.
import type { Said } from '../rewrite.ts'
import { inside, type Inside } from './inside.ts'

/** Several things of a kind beside each other. */
export interface Group {
  /** The mark of what holds them. */
  readonly at: string
  /** What each of them is: "li", "div.card" or the name of a part. */
  readonly what: string
  readonly was: number
}
export interface Grown extends Group { readonly is: number }
export interface Emptied extends Group {
  /** The marks of all that stands around it and around no other of these lists. */
  readonly near: readonly string[]
}

/**
 * All that comes from somewhere, so that another time there is more of it or
 * nothing: the points of a list, rows, and boxes of one name that hold the same.
 * What its author has counted is none of it, such as the links of a menu, the
 * fields of a form and the buttons of a bar.
 */
function filled({ kids, style, shown, isDrawn }: Inside, of: string): Element[][] {
  // A header or footer is that of the page where nothing of this kind holds it: https://www.w3.org/TR/html-aam-1.0/#el-header
  const COUNTED = `nav, menu, fieldset, thead, tfoot, svg, select, ${['navigation', 'menu', 'menubar', 'tablist', 'radiogroup', 'toolbar'].map(role => `[role="${role}"]`).join(', ')}, :is(header, footer):not(:is(main, article, aside, section) *)`
  const LISTED = 'li, tr, [role="listitem"], [role="row"]', ROW = 'tr, [role="row"]', CELL = 'td, [role="cell"], [role="gridcell"]', BOX = 'div, section, article, figure, blockquote, a, dl'
  /** It stands where those before it leave room, and not at a place of its own. */
  const flows = (e: Element) => { const s = style(e); return !/absolute|fixed/.test(s.position) && ![s.gridRowStart, s.gridColumnStart].some(line => /^-?\d/.test(line)) }
  const isThing = (e: Element) => {
    if (!shown(e) || !flows(e) || !(e.textContent?.trim() || e.querySelector('img, svg'))) return false
    if (e.matches(LISTED)) return !e.querySelector('input[type="radio"]') && (!e.matches(ROW) || !!e.querySelector(CELL))
    return e.matches(BOX) && e.childElementCount > 0 && !e.querySelector('input, select, textarea')
  }
  const held = (e: Element) => new Set([...e.querySelectorAll('*')].map(k => `${k.localName}.${k.classList[0] ?? ''}`))
  /** At least half of what they hold is of the same kinds. The two halves of a page can have one name too. */
  const isLike = (a: Element, b: Element) => { const x = held(a), y = held(b), both = [...x].filter(k => y.has(k)).length; return both * 2 >= x.size + y.size - both }
  const groups: Element[][] = []
  for (const holder of [document.body, ...document.body.querySelectorAll('*')]) {
    if (holder.closest(COUNTED) || isDrawn(holder)) continue
    const kinds = Map.groupBy([...kids(holder)].filter(isThing), e => (e.matches(LISTED) ? e.localName : e.getAttribute(of) ?? `${e.localName}.${e.classList[0] ?? ''}`))
    for (const all of kinds.values()) {
      // The first of several is sometimes made to stand out.
      const first = all[0]!, second = all[1], listed = first.matches(LISTED), alike = listed || !second ? all : all.filter(e => isLike(e, second))
      if (alike.length >= (listed ? 1 : first.hasAttribute(of) || first.classList.length ? 2 : 3)) groups.push(alike)
    }
  }
  return groups
}

/**
 * Tells days and months that go on from one to the next: the columns of a week,
 * the rows of its hours, the squares of a month. Its author has counted these
 * too: a week never has more days, and none is ever gone. What stands in a day
 * still comes from somewhere, and so do things on some days alone. `calendar`
 * has the names in their order.
 */
function tellDays(calendar: readonly (readonly string[])[]): (all: readonly Element[]) => boolean {
  const SHORTEST = 28, FEWEST = 3    // Days of a month, and of a week that is not shown whole.
  const textsIn = (e: Element): Text[] => {
    const texts: Text[] = [], walker = document.createTreeWalker(e, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) if (node instanceof Text) texts.push(node)
    return texts
  }
  // In a month each number is one more than the one before. Rows are numbered too, but seldom so far.
  const months: Text[][] = []
  let month: Text[] = []
  for (const text of textsIn(document.body)) {
    const day = Number(text.data)
    if (day === 1 && month.length >= SHORTEST) month = []
    if (day === month.length + 1 && month.push(text) === SHORTEST) months.push(month)
  }
  const numbers = months.flat()
  return all => {
    if (all.filter(e => numbers.some(n => e.contains(n))).length * 2 > all.length) return true
    const words = all.map(e => textsIn(e).flatMap(text => text.data.toLowerCase().match(/[\p{L}\p{N}'’]+/gu) ?? []))
    return all.length >= FEWEST && calendar.some(turn => {
      const days = words.map(said => said.find(word => turn.includes(word)))
      return turn.some((_, from) => days.every((day, i) => day === turn[(from + i) % turn.length]))
    })
  }
}

function nameIn(e: Element, of: string): string { return e.getAttribute(of)?.split(' ')[0] ?? `${e.localName}${e.classList[0] && !e.matches('li, tr') ? `.${e.classList[0]}` : ''}` }
/** Its own, or that of what holds it where it has none, such as the body of a table that nobody wrote. */
export function markIn(e: Element, mark: string): string { return e.closest(`[${mark}]`)?.getAttribute(mark) ?? 'the page' }
function isIn(e: Element | null, mark: string, at: string | null): boolean { return at === null || !!e?.closest(`[${mark}="${at}"]`) }

/** Reads the texts of a page. With new ones it puts these in their places, but where there is null. */
export function texts(mark: string, of: string, at: string | null, now: readonly (string | null)[] | null): Said[] {
  const OTHER = 'script, style, noscript, template, title, desc, svg, math, pre, code, kbd, samp, select, textarea', PRESSED = 'button, summary, label, [role="button"], [role="tab"]'
  const tools = inside(mark), { style, shown, hidden, isDrawn } = tools, things = new Map(filled(tools, of).flat().map((e, i): [Element, number] => [e, i]))
  const found: Text[] = [], said: Said[] = [], blocks = new Map<Element, number>(), walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const e = node.parentElement
    if (!(node instanceof Text) || !e || !/[\p{L}\p{N}]/u.test(node.data) || e.closest(OTHER) || isDrawn(e) || !shown(e) || hidden(e)) continue
    // Lines that were broken by hand stay as they are.
    if (/^(pre|break)/.test(style(e).whiteSpace) && node.data.trim().includes('\n')) continue
    let host: Element = e, thing: Element | null = e
    while (host.parentElement && host !== document.body && /^(inline|contents)$/.test(style(host).display)) host = host.parentElement
    while (thing && !things.has(thing)) thing = thing.parentElement
    const block = blocks.get(host) ?? blocks.size
    blocks.set(host, block)
    found.push(node)
    said.push({ text: node.data.replace(/\s+/g, ' ').trim(), block, thing: (thing && things.get(thing)) ?? null, size: parseFloat(style(e).fontSize), pressed: !!e.closest(PRESSED), here: isIn(e, mark, at) })
  }
  now?.forEach((text, i) => { const node = found[i]; if (node && text !== null) node.data = node.data.replace(/\S[\s\S]*\S|\S/, () => text) })
  return said
}
texts.uses = [inside, filled, isIn]

/** Puts more things after the last of each kind. In a list of lists only the first one grows, so that things of a kind come out unlike. */
export async function grow(mark: string, of: string, at: string | null, calendar: readonly (readonly string[])[]): Promise<Grown[]> {
  const TIMES = 4, MOST_NEW = 1000   // Elements in all: a page takes the longer to be read the more it holds.
  const groups = filled(inside(mark), of).filter(all => isIn(all[0]!.parentElement, mark, at)), areDays = tellDays(calendar)
  const chosen = groups.filter(all => !areDays(all) && groups.every(g => g === all || !g.some(e => e.contains(all[0]!)) || g[0]!.contains(all[0]!)))
  const grown: Grown[] = [], pictures: HTMLImageElement[] = []
  // The innermost come first, and what is put after the outer ones is made of those whose own lists stayed.
  for (const all of chosen.toReversed()) {
    const first = all[0]!, second = all[1], from = second && chosen.some(g => g !== all && first.contains(g[0]!)) ? all.slice(1) : all
    const weight = 1 + from.reduce((sum, e) => sum + e.querySelectorAll('*').length, 0) / from.length, more = Math.min(all.length * (TIMES - 1), Math.max(1, Math.floor(MOST_NEW / chosen.length / weight)))
    const between = second?.previousSibling, space = between instanceof Text ? between.data : ''
    let last = all.at(-1)!
    for (let i = 0; i < more; i++) {
      const copy = from[i % from.length]!.cloneNode(true) as Element
      for (const e of [copy, ...copy.querySelectorAll('*')]) {
        e.removeAttribute('id')
        // One far down the page would wait until somebody scrolls there.
        if (e instanceof HTMLImageElement) { e.loading = 'eager'; pictures.push(e) }
      }
      last.after(space, copy)
      last = copy
    }
    grown.push({ at: markIn(first.parentElement!, mark), what: nameIn(first, of), was: all.length, is: all.length + more })
  }
  await Promise.all(pictures.map(p => p.decode().catch(() => undefined)))
  return grown.reverse()
}
grow.uses = [inside, filled, tellDays, isIn, markIn, nameIn]

/** Takes all things out of every list, and the photographs from their places. `address` matches those of a photograph. */
export async function empty(mark: string, of: string, at: string | null, calendar: readonly (readonly string[])[], address: string): Promise<{ readonly lists: readonly Emptied[]; readonly pictures: number }> {
  const tools = inside(mark), areDays = tellDays(calendar), groups = filled(tools, of).filter(all => isIn(all[0]!.parentElement, mark, at) && !areDays(all))
  const outer = groups.filter(all => !groups.some(g => g !== all && g.some(e => e.contains(all[0]!))))
  const lists = outer.map(all => ({ holder: all[0]!.parentElement!, what: nameIn(all[0]!, of), was: all.length }))
  for (const e of outer.flat()) e.remove()
  // `:empty` holds only where not even a space is left.
  for (const { holder } of lists) if (!holder.childElementCount && !holder.textContent?.trim()) holder.replaceChildren()
  const near = (holder: Element): string[] => {
    const isAlone = (e: Element) => !lists.some(l => l.holder !== holder && e.contains(l.holder))
    let around = holder
    while (around !== document.body && around.parentElement && isAlone(around.parentElement)) around = around.parentElement
    return [around, ...around.querySelectorAll(`[${mark}]`)].flatMap(e => e.getAttribute(mark) ?? [])
  }

  const photograph = new RegExp(address), gone: HTMLImageElement[] = []
  let grounds = 0
  for (const e of [document.body, ...document.body.querySelectorAll('*')]) {
    if (!(e instanceof HTMLElement) || !isIn(e, mark, at) || !tools.shown(e)) continue
    if (e instanceof HTMLImageElement) {
      if (!photograph.test(e.currentSrc)) continue
      for (const other of e.closest('picture')?.querySelectorAll('source') ?? []) other.remove()
      e.removeAttribute('srcset')
      e.loading = 'eager'
      e.src = 'data:,'
      gone.push(e)
    } else {
      // What lies over it, such as a gradient, stays.
      const image = getComputedStyle(e).backgroundImage, without = image.replace(/url\("([^"]*)"\)/g, (whole, from: string) => (photograph.test(from) ? 'none' : whole))
      if (without !== image) { e.style.setProperty('background-image', without, 'important'); grounds++ }
    }
  }
  await Promise.all(gone.map(p => p.decode().catch(() => undefined)))
  return { lists: lists.map(({ holder, what, was }) => ({ at: markIn(holder, mark), what, was, near: near(holder) })), pictures: grounds + gone.length }
}
empty.uses = [inside, filled, tellDays, isIn, markIn, nameIn]

/** Text alone at twice its size, with what is measured in it, as Firefox and Safari enlarge it. The words of a drawing stay. */
export function enlarge(mark: string, at: string | null): void {
  const TWICE = 2          // WCAG 2.2, 1.4.4.
  const all = [...document.querySelectorAll('*')].flatMap(e => {
    if (!(e instanceof HTMLElement) || !isIn(e, mark, at)) return []
    const { fontSize, lineHeight } = getComputedStyle(e)
    return [{ e, size: parseFloat(fontSize), lead: parseFloat(lineHeight) }]
  })
  for (const { e, size, lead } of all) {
    e.style.setProperty('font-size', `${size * TWICE}px`, 'important')
    if (lead) e.style.setProperty('line-height', `${lead * TWICE}px`, 'important')
  }
}
enlarge.uses = [isIn]

/** Where an element lies, with a little of what is around it. As long as there is hardly anything to see of it, what holds it is taken. */
export function placeAround(mark: string, at: string): { readonly at: string; readonly x: number; readonly y: number; readonly right: number; readonly bottom: number } {
  const LEAST = 24, MARGIN = 24
  let e = document.querySelector(`[${mark}="${at}"]`) ?? document.body
  while (e !== document.body && e.getBoundingClientRect().height < LEAST) e = e.parentElement ?? document.body
  const { left, top, right, bottom } = e.getBoundingClientRect()
  return { at: markIn(e, mark), x: left + scrollX - MARGIN, y: top + scrollY - MARGIN, right: right + scrollX + MARGIN, bottom: bottom + scrollY + MARGIN }
}
placeAround.uses = [markIn]
