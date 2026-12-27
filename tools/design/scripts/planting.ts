// Where damage goes in a page that looks right, and how it is written into it:
// in the styles or the markup of the page, as a careless author would do it.
// The places are chosen by plain rules that know nothing of the bounds of the
// checks. The kinds of damage are in plants.ts.
import { type Colour, contrast, fromHex, fromRgb, type Rgb, toHex, toRgb } from '../src/colour.ts'
import type { Check } from '../src/eyes/checks.ts'
import type { Seen } from '../src/eyes/look.ts'
import type { Placed } from '../src/eyes/nodes.ts'
import { edit, type Element, elements } from '../src/nodes.ts'
import type { SheetEdit } from '../src/protocol.ts'

export type Width = 390 | 1440
/** A page that looks right, as it was drawn at both widths. */
export interface Right { readonly name: string; readonly nth: number; readonly html: string; readonly narrow: Seen; readonly wide: Seen }
export interface Planted {
  readonly html: string
  /** Where it shows, when that is not everywhere. */
  readonly at?: readonly Width[]
  /** The text that it was put after. A page whose texts are placed freely puts it elsewhere, and is left out. */
  readonly after?: string
  /** No element holds it: the page itself is damaged. */
  readonly whole?: true
  /** It is heard, or met with the keyboard. The picture can stay as it was. */
  readonly heard?: true
}
/** What can find damage: a check, or the note about an empty place. */
export type Finder = Check | 'room'
export interface Plant {
  readonly kind: string
  /** Those that should find it. None: nothing looks for it. */
  readonly checks: readonly Finder[]
  /** What it rightly brings along. */
  readonly brings?: readonly Finder[]
  /** What the notes of a drawing say while nothing finds it: "not looked at: ...". */
  readonly unseen: string
  /** The page is a poster: it ends where its frame ends. */
  readonly poster?: true
  /** Nothing where the page has no place for it. */
  readonly plant: (page: Right) => Planted | undefined
}

// -- Places. --

/** One element at both widths. */
export interface Both { readonly mark: string; readonly n: Placed; readonly w: Placed }
export const both = ({ narrow, wide }: Right): Both[] => narrow.nodes.flatMap(n => { const w = wide.nodes.find(o => o.mark === n.mark); return w ? [{ mark: n.mark, n, w }] : [] })
export const top = <T>(list: readonly T[], of: (one: T) => number): T | undefined => list.toSorted((a, b) => of(b) - of(a))[0]
export const HANGUL = /[가-힣]/
const FORMS = /^(input|textarea|select|pre|svg|img)$/

/** Texts that begin a line of their own, by their own words. */
export const texts = (page: Right): Both[] => {
  const blocks = new Set(page.narrow.facts.blocks.map(b => b.at))
  return both(page).filter(({ mark, n }) => n.words && blocks.has(mark) && !FORMS.test(n.tag))
}
/** The longest text that runs over some lines at both widths. */
export const paragraph = (page: Right, rows = 2, is: (one: Both) => boolean = () => true) => top(texts(page).filter(t => t.n.rows >= rows && t.w.rows >= rows && is(t)), ({ n }) => n.words.length)
export const isLong = ({ n }: Both) => n.words.length > 30
export const largest = (page: Right) => top(texts(page).filter(({ n }) => n.words.length > 1), ({ w }) => w.size)
/** The largest text that is not a headline. */
const HEADLINE = 40
export const subject = (page: Right, is: (one: Both, page: Right) => boolean = () => true) =>
  top(texts(page).filter(one => one.n.words.length > 3 && one.n.size <= HEADLINE && one.w.size <= HEADLINE && is(one, page)), ({ w }) => w.size)
/** No drawing lies at this place or closely below it. */
export const away = ({ n, w }: Both, { narrow, wide }: Right) => {
  const BELOW = 60, meets = (seen: Seen, at: Placed) => seen.facts.figures.some(f => f.x < at.x + at.w && at.x < f.x + f.w && f.y < at.y + at.h + BELOW && at.y < f.y + f.h)
  return !meets(narrow, n) && !meets(wide, w)
}
/** Where something new is put: after the longest text. */
const after = (page: Right) => paragraph(page)?.mark ?? subject(page)?.mark

// -- Colours. --

const rgb = (hex: string): Rgb => toRgb(fromHex(hex)!)
const over = (ink: string, ground: string, share: number): Colour => {
  const a = rgb(ink), b = rgb(ground)
  return fromRgb([0, 1, 2].map(i => a[i]! * share + b[i]! * (1 - share)) as unknown as Rgb)
}
/** How much of an ink may show for it to stand out from its ground by this much. */
export function share(ink: string, ground: string, wanted: number): number {
  const STEPS = 20
  let pale = 0, strong = 1
  for (let i = 0; i < STEPS; i++) {
    const middle = (pale + strong) / 2
    if (contrast(over(ink, ground, middle), fromHex(ground)!) < wanted) pale = middle; else strong = middle
  }
  return strong
}
export const thinned = (ink: string, ground: string, wanted: number) => toHex(over(ink, ground, share(ink, ground, wanted)))
export interface Colours { readonly ink: string; readonly ground: string }
/** The two colours of the words at a place, as the picture shows them. */
export const pair = ({ narrow }: Right, mark: string): Colours => { const { shows: ink, under: ground } = narrow.lines.find(l => l.at === mark)!; return { ink, ground } }

// -- Changes. --

export const PLANTED = 'data-planted'
const HAS = new RegExp(`^<[^>]*\\s${PLANTED}\\b`)
/** The mark of what was planted, or `page` where no element holds it. */
export const markOf = ({ html, whole }: Planted): string | undefined => (whole ? 'page' : elements(html).find(e => HAS.test(html.slice(e.from, e.to)))?.mark)
export const OPENING = /^<[a-z][\w-]*(?:\s+[^\s"'>/=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*\s*\/?>/i
/** Writes styles into the opening tag of an element. They have the last word over those of the page. */
export function dress(html: string, mark: string, plain: string): string {
  const css = plain.split(';').map(one => `${one} !important`).join(';')
  const e = elements(html).find((one: Element) => one.mark === mark)!, tag = OPENING.exec(html.slice(e.from))![0], had = /\sstyle="([^"]*)"/.exec(tag)
  const bare = had ? tag.replace(had[0], '') : tag, next = bare.replace(/^<[\w-]+/, `$& ${PLANTED} style="${had ? `${had[1]};` : ''}${css}"`)
  return html.slice(0, e.from) + next + html.slice(e.from + tag.length)
}
/** Writes attributes into the opening tag of an element. Of two with one name a browser takes the first, which is this. */
export function tagged(html: string, mark: string, attributes: string): string {
  const { from } = elements(html).find((one: Element) => one.mark === mark)!, at = from + /^<[\w-]+/.exec(html.slice(from))![0].length
  return `${html.slice(0, at)} ${PLANTED} ${attributes}${html.slice(at)}`
}
export function put(html: string, where: Extract<SheetEdit, { readonly put: string }>['where'], of: string, markup: string): string {
  const done = edit(html, [], [{ put: markup, where, of }])
  if (!done.ok) throw new Error(done.why)
  return done.value.sheet
}
const ruled = (html: string, rule: string) => html.replace(/<\/style>/i, `\n${rule}\n</style>`)
/** Styles of what was planted that hold on a phone alone. */
export const onPhone = (html: string, css: string) => ruled(html, `@media (max-width: 700px) { [${PLANTED}] { ${css} } }`)
/** Styles of the hint in a field that was planted. */
export const onHint = (html: string, css: string) => ruled(html, `[${PLANTED}]::placeholder { ${css} }`)

/** Nothing comes after what was planted. */
export const asLast = (html: string) => ruled(html, `:is([${PLANTED}], :has([${PLANTED}])) ~ * { display: none !important }`)

type Planting = Plant['plant']
export const styled = (css: (page: Right, one: Both) => string, find: (page: Right) => Both | undefined = paragraph): Planting => page => {
  const one = find(page)
  return one && { html: dress(page.html, one.mark, css(page, one)) }
}
/** The heading that holds a text, or the text itself. All that is in a heading is read as its name, and nobody writes a card or a field into one. */
function outside(html: string, text: string): string {
  const all = new Map(elements(html).map(e => [e.mark, e]))
  for (let e = all.get(text); e; e = all.get(e.holder ?? '')) if (/^h[1-6]$/.test(e.tag)) return e.mark
  return text
}
/** Something new after the longest text, in the two colours of its words. */
export const added = (markup: (colours: Colours, page: Right) => string): Planting => page => {
  const text = after(page)
  return text === undefined ? undefined : { html: put(page.html, 'after', outside(page.html, text), markup(pair(page, text), page)), after: text }
}
/** Some of the page's own words, for which its fonts have the letters. */
export const words = (page: Right, letters: number) => (paragraph(page) ?? subject(page))!.n.words.replace(/[<>&"]/g, '').slice(0, letters).trim()
export const ONE_LINE = 'white-space:nowrap;font-size:16px'
/** A field that is seen, whatever the page does with its own. */
export const FIELD = 'position:static;opacity:1;box-sizing:border-box;width:220px;height:44px;padding:0 12px;background:transparent;color:inherit;font:16px sans-serif'
/** A row of things in the markup of one, made for each of `of`. */
export const row = <T>(of: readonly T[], one: (each: T) => string) => of.map(one).join('')
export const oneOf = <T>(page: Right, list: readonly [T, ...T[]]): T => list[page.nth % list.length] ?? list[0]

/** The headings of a page in their order, each with its level. */
export const headings = (page: Right) => both(page).flatMap(({ mark, n }) => { const level = /^h([1-6])$/.exec(n.tag)?.[1]; return level ? [{ mark, level: Number(level) }] : [] })

/** A picture that needs nothing from outside. */
export const SHAPE = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 160"><path fill="#b5532a" d="M0 0h240v160H0z"/><path fill="#f2d9a0" d="M40 130L110 40l40 50 20-20 40 60z"/></svg>')}`
/** Children of one kind in one direction, with the same space between them at both widths. */
export function list(page: Right): { readonly third: Both; readonly down: boolean } | undefined {
  const FEWEST = 4
  const things = both(page).filter(({ n }) => /^(li|p|div|a)$/.test(n.tag) && n.within)
  for (const [, all] of Map.groupBy(things, ({ n }) => `${n.within} ${n.tag}`)) {
    if (all.length < FEWEST) continue
    const gaps = (of: (one: Both) => Placed, down: boolean) => all.slice(1).map((one, i) => {
      const a = of(all[i]!), b = of(one)
      return down ? b.y - a.y - a.h : b.x - a.x - a.w
    })
    const even = (g: number[]) => g.every(x => x > -0.6 && Math.abs(x - g[0]!) < 1)
    for (const down of [true, false]) if (even(gaps(o => o.n, down)) && even(gaps(o => o.w, down))) return { third: all[2]!, down }
  }
  return undefined
}
