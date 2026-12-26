// The kinds of damage that planted.ts puts into pages that look right, one at a
// time. Each is written as a careless author would write it, in the styles or
// the markup of the page, and strikes the eye of a person. Where it goes is
// chosen by plain rules that know nothing of the bounds of the checks.
import { type Colour, contrast, fromHex, fromRgb, type Rgb, toHex, toRgb } from '../src/colour.ts'
import type { Check } from '../src/eyes/checks.ts'
import type { Seen } from '../src/eyes/look.ts'
import type { Placed } from '../src/eyes/nodes.ts'
import { edit, type Element, elements, read, type Where } from '../src/nodes.ts'

export type Width = 390 | 1440
/** A page that looks right, as it was drawn at both widths. */
export interface Right { readonly name: string; readonly nth: number; readonly html: string; readonly narrow: Seen; readonly wide: Seen }
export interface Planted {
  readonly html: string
  /** Where it shows, when that is not everywhere. */
  readonly at?: readonly Width[]
}
export interface Plant {
  readonly kind: string
  /** Those that should find it. None: nothing looks for it. */
  readonly checks: readonly Check[]
  /** What it rightly brings along. */
  readonly brings?: readonly Check[]
  /** What the notes of a drawing say while nothing finds it: "not looked at: ...". */
  readonly unseen: string
  /** The page is a poster: it ends where its frame ends. */
  readonly poster?: true
  /** Nothing where the page has no place for it. */
  readonly plant: (page: Right) => Planted | undefined
}

// -- Places. --

/** One element at both widths. */
interface Both { readonly mark: string; readonly n: Placed; readonly w: Placed }
const both = ({ narrow, wide }: Right): Both[] => narrow.nodes.flatMap(n => { const w = wide.nodes.find(o => o.mark === n.mark); return w ? [{ mark: n.mark, n, w }] : [] })
const top = <T>(list: readonly T[], of: (one: T) => number): T | undefined => list.toSorted((a, b) => of(b) - of(a))[0]
const HANGUL = /[가-힣]/, FORMS = /^(input|textarea|select|pre|svg|img)$/

/** Texts that begin a line of their own, by their own words. */
const texts = (page: Right): Both[] => {
  const blocks = new Set(page.narrow.facts.blocks.map(b => b.at))
  return both(page).filter(({ mark, n }) => n.words && blocks.has(mark) && !FORMS.test(n.tag))
}
/** The longest text that runs over some lines at both widths. */
const paragraph = (page: Right, rows = 2, is: (one: Both) => boolean = () => true) => top(texts(page).filter(t => t.n.rows >= rows && t.w.rows >= rows && is(t)), ({ n }) => n.words.length)
const largest = (page: Right) => top(texts(page).filter(({ n }) => n.words.length > 1), ({ w }) => w.size)
/** The largest text that is not a headline. */
const HEADLINE = 40
const subject = (page: Right) => top(texts(page).filter(({ n, w }) => n.words.length > 3 && n.size <= HEADLINE && w.size <= HEADLINE), ({ w }) => w.size)
/** Where something new is put: after the longest text. */
const after = (page: Right) => paragraph(page)?.mark ?? subject(page)?.mark

// -- Colours. --

const rgb = (hex: string): Rgb => toRgb(fromHex(hex)!)
const over = (ink: string, ground: string, share: number): Colour => { const a = rgb(ink), b = rgb(ground); return fromRgb([0, 1, 2].map(i => a[i]! * share + b[i]! * (1 - share)) as unknown as Rgb) }
/** How much of an ink may show for it to stand out from its ground by this much. */
function share(ink: string, ground: string, wanted: number): number {
  const STEPS = 20
  let pale = 0, strong = 1
  for (let i = 0; i < STEPS; i++) { const middle = (pale + strong) / 2; if (contrast(over(ink, ground, middle), fromHex(ground)!) < wanted) pale = middle; else strong = middle }
  return strong
}
const thinned = (ink: string, ground: string, wanted: number) => toHex(over(ink, ground, share(ink, ground, wanted)))
/** What the words of an element stand on, read from the picture. */
const groundOf = ({ narrow }: Right, mark: string) => narrow.lines.find(l => narrow.facts.blocks[l.block]!.at === mark)?.under ?? narrow.facts.page
const inkOf = (page: Right, mark: string) => page.narrow.nodes.find(n => n.mark === mark)?.ink ?? '#000000'
/** The two colours of the words at a place. */
const pair = (page: Right, mark: string) => ({ ink: inkOf(page, mark), ground: groundOf(page, mark) })

// -- Changes. --

const PLANTED = 'data-planted'
/** The mark of what was planted. */
export const markOf = (html: string): string | undefined => elements(html).find(e => new RegExp(`^<[^>]*\\s${PLANTED}\\b`).test(html.slice(e.from, e.to)))?.mark
const OPENING = /^<[a-z][\w-]*(?:\s+[^\s"'>/=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*\s*\/?>/i
/** Writes styles into the opening tag of an element, after those that stand there. */
function dress(html: string, mark: string, css: string): string {
  const e = elements(html).find((one: Element) => one.mark === mark)!, tag = OPENING.exec(html.slice(e.from))![0], had = /\sstyle="([^"]*)"/.exec(tag)
  const next = (had ? tag.replace(had[0], ` style="${had[1]};${css}"`) : tag.replace(/^<[\w-]+/, `$& style="${css}"`)).replace(/^<[\w-]+/, `$& ${PLANTED}`)
  return html.slice(0, e.from) + next + html.slice(e.from + tag.length)
}
function put(html: string, where: Where, of: string, markup: string): string {
  const done = edit(html, [{ kind: 'put', html: markup, where, of }])
  if (!done.ok) throw new Error(done.why)
  return done.source
}
/** Styles that hold on a phone alone. */
const onPhone = (html: string, css: string) => html.replace(/<\/style>/i, `\n@media (max-width: 700px) { [${PLANTED}] { ${css} } }\n</style>`)

const styled = (css: (page: Right, one: Both) => string, find: (page: Right) => Both | undefined = paragraph) => (page: Right): Planted | undefined => { const one = find(page); return one && { html: dress(page.html, one.mark, css(page, one)) } }
/** Something new after the longest text, in the two colours of its words. */
const added = (markup: (colours: { ink: string; ground: string }, page: Right) => string) => (page: Right): Planted | undefined => { const mark = after(page); return mark === undefined ? undefined : { html: put(page.html, 'after', mark, markup(pair(page, mark), page)) } }
/** Some of the page's own words, for which its fonts have the letters. */
const words = (page: Right, letters: number) => (paragraph(page) ?? subject(page))!.n.words.replace(/[<>&"]/g, '').slice(0, letters).trim()
const oneOf = <T>(page: Right, list: readonly [T, ...T[]]): T => list[page.nth % list.length] ?? list[0]

const SHAPE = 'data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 240 160%22%3E%3Cpath fill=%22%23b5532a%22 d=%22M0 0h240v160H0z%22/%3E%3Cpath fill=%22%23f2d9a0%22 d=%22M40 130L110 40l40 50 20-20 40 60z%22/%3E%3C/svg%3E'
/** Children of one kind in one direction, with the same space between them at both widths. */
function list(page: Right): { readonly third: Both; readonly down: boolean } | undefined {
  const FEWEST = 4
  for (const [, all] of Map.groupBy(both(page).filter(({ n }) => /^(li|p|div|a)$/.test(n.tag) && n.within), ({ n }) => `${n.within} ${n.tag}`)) {
    if (all.length < FEWEST) continue
    const gaps = (of: (one: Both) => Placed, down: boolean) => all.slice(1).map((one, i) => { const a = of(all[i]!), b = of(one); return down ? b.y - a.y - a.h : b.x - a.x - a.w })
    const even = (g: number[]) => g.every(x => x > -0.6 && Math.abs(x - g[0]!) < 1)
    for (const down of [true, false]) if (even(gaps(o => o.n, down)) && even(gaps(o => o.w, down))) return { third: all[2]!, down }
  }
  return undefined
}

/** The last word of a headline alone on its line, where the words before it make a longer one. */
function lone(page: Right): Planted | undefined {
  const LARGE = 24, LONGER = 2
  const heads = texts(page).filter(({ n, w }) => n.size >= LARGE && w.size >= LARGE).toSorted((a, b) => b.w.size - a.w.size)
  for (const { mark } of heads) {
    const whole = read(page.html, mark)!, tag = OPENING.exec(whole)![0], inside = whole.slice(tag.length).replace(/<\/[\w-]+>\s*$/, '')
    const plain = inside.replace(/\s*<br\s*\/?>\s*/g, ' ').trim(), said = plain.split(/\s+/), last = said.at(-1)!, rest = said.slice(0, -1).join(' ')
    if (plain.includes('<') || said.length < 3 || rest.length < last.length * LONGER) continue
    const done = edit(page.html, [{ kind: 'swap', in: mark, old: tag + inside, new: `${tag.replace(/^<[\w-]+/, `$& ${PLANTED}`)}${rest}<br>${last}` }])
    if (done.ok) return { html: done.source }
  }
  return undefined
}

// -- The kinds. --

const RULE = 1.5, NEARLY = 1.15, SMALL_TEXT = 3
export const PLANTS: readonly Plant[] = [
  { kind: 'the lines of a text on each other', checks: ['tight'], unseen: 'lines that run into each other', plant: styled(() => 'line-height:.6') },
  { kind: 'a label of one letter on the word beside it', checks: ['overlap'], unseen: 'words on other words',
    plant: page => { const one = subject(page); return one && { html: put(page.html, 'first', one.mark, `<span ${PLANTED} style="position:absolute">${oneOf(page, ['1', 'N', '가', 'A', '3'])}</span>`) } } },
  { kind: 'a drawing that stands out by 1.5', checks: ['figure'], unseen: 'drawings that are hard to see',
    plant: page => {
      const seen = (one: Seen) => one.facts.figures.filter(f => !f.mute), n = seen(page.narrow), w = seen(page.wide), at = top(w, f => f.w * f.h)?.at
      if (at === undefined) return undefined
      const [, ink = '', ground = ''] = /colour (#\w+) on (#\w+)/.exec(page.wide.measured.find(m => m.check === 'figure' && m.like === at)?.say ?? '') ?? []
      return { html: dress(page.html, at, `opacity:${share(ink, ground, RULE).toFixed(3)}`), at: n.some(f => f.at === at) ? [390, 1440] : [1440] }
    } },
  { kind: 'an icon that stands out by 1.5', checks: ['figure'], unseen: 'icons that are hard to see',
    plant: page => {
      const one = subject(page); if (!one) return undefined
      const { ink, ground } = pair(page, one.mark), stroke = thinned(ink, ground, RULE)
      return { html: put(page.html, 'first', one.mark, `<svg ${PLANTED} width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="${stroke}" stroke-width="2.5" style="vertical-align:middle"><path d="M4 12h15M13 6l6 6-6 6"/></svg> `) }
    } },
  { kind: 'a field whose outline stands out by 1.5', checks: ['field'], unseen: 'fields whose edge is hard to see',
    plant: page => {
      const has = both(page).find(({ n }) => n.tag === 'input' && n.w > 60)
      if (has) return { html: dress(page.html, has.mark, `border-color:${thinned(inkOf(page, has.mark), groundOf(page, after(page)!), RULE)}`) }
      return added(({ ink, ground }) => `<p style="margin:16px 0"><input ${PLANTED} type="text" style="width:220px;height:44px;padding:0 12px;border:1px solid ${thinned(ink, ground, RULE)};background:transparent;color:inherit;font:inherit"></p>`)(page)
    } },
  { kind: 'the largest word nearly in the colour of its ground', checks: ['contrast.large', 'contrast'], unseen: 'words that are hard to read',
    plant: styled((page, { mark }) => { const { ink, ground } = pair(page, mark); return `color:${thinned(ink, ground, NEARLY)}` }, largest) },
  { kind: 'a small text that stands out by 3', checks: ['contrast'], unseen: 'small words that are hard to read',
    plant: styled((page, { mark }) => { const { ink, ground } = pair(page, mark); return `color:${thinned(ink, ground, SMALL_TEXT)}` }, page => { const SMALL = 18; return top(texts(page).filter(({ n, w }) => n.size <= SMALL && w.size <= SMALL), ({ n }) => n.words.length) }) },
  { kind: 'words across a ground that turns from dark to light', checks: ['contrast', 'contrast.large'], unseen: 'words over a picture',
    plant: styled((page, { mark }) => { const { ink, ground } = pair(page, mark); return `background:linear-gradient(90deg,${ink},${ground});color:${ground};padding:12px` }) },
  { kind: 'a text wider than its box', checks: ['outside'], brings: ['contrast', 'contrast.large', 'spill', 'edge'], unseen: 'words that stick out of their box',
    plant: added(({ ink, ground }, page) => oneOf(page, [
      `<a ${PLANTED} href="#" style="display:inline-block;width:96px;padding:10px 14px;background:${ink};color:${ground};white-space:nowrap;font-size:16px">${words(page, 22)}</a>`,
      `<div ${PLANTED} style="width:180px;padding:12px;border:1px solid ${ink};white-space:nowrap;font-size:16px">${words(page, 34)}</div>`,
      `<div ${PLANTED} style="width:130px;padding:12px;border:1px solid ${ink}"><b style="font-size:40px">1,250,000</b></div>`,
    ])) },
  { kind: 'a box past the right edge, on a phone alone', checks: ['spill', 'clipped'], brings: ['edge'], unseen: 'what runs past the edge of the screen',
    plant: page => { const WIDER = 460, one = paragraph(page, 1, ({ n, w }) => n.w > 200 && w.w >= WIDER) ?? both(page).find(({ n, w }) => n.w > 200 && w.w >= WIDER); return one && { html: dress(page.html, one.mark, `min-width:${WIDER}px`), at: [390] } } },
  { kind: 'lines cut inside a Hangul word', checks: ['cut'], unseen: 'lines that end inside a word', plant: styled(() => 'word-break:break-all;max-width:11.4em', page => paragraph(page, 2, ({ n }) => HANGUL.test(n.words))) },
  { kind: 'a column 3px out of line with the others', checks: [], unseen: 'edges that are nearly in line',
    plant: styled(() => 'margin-left:3px', page => paragraph(page, 1, one => both(page).filter(o => o !== one && o.n.words && Math.abs(o.n.x - one.n.x) < 0.6 && Math.abs(o.w.x - one.w.x) < 0.6).length > 1)) },
  { kind: 'a picture that does not load', checks: ['picture'], unseen: 'pictures that do not load', plant: added((_, page) => `<img ${PLANTED} src="https://images.example.com/photo-${page.nth}.jpg" alt="${words(page, 12)}" width="240" height="160">`) },
  { kind: 'a picture without words for it', checks: ['picture.named'], unseen: 'pictures without words', plant: added(() => `<img ${PLANTED} src="${SHAPE}" width="240" height="160">`) },
  { kind: 'buttons of 18px beside each other', checks: ['control'], unseen: 'buttons that are too small',
    plant: added(({ ink, ground }) => `<div ${PLANTED} style="display:flex;gap:4px;margin:12px 0">${['-', '+', 'x'].map(s => `<button style="width:18px;height:18px;padding:0;border:0;background:${ink};color:${ground};font:14px/18px sans-serif">${s}</button>`).join('')}</div>`) },
  { kind: 'an opaque box over words', checks: ['covered'], unseen: 'words under something else',
    plant: page => {
      const one = paragraph(page); if (!one) return undefined
      const { ink, ground } = pair(page, one.mark), said = page.nth % 2 ? words(page, 3) : ''
      return { html: put(dress(page.html, one.mark, 'position:relative'), 'last', one.mark, `<i style="position:absolute;left:18%;top:-4px;width:46%;height:1.8em;background:${ink};color:${ground};font-style:normal">${said}</i>`) }
    } },
  { kind: 'letters of 9px', checks: ['tiny'], unseen: 'letters that are too small', plant: styled(() => 'font-size:9px', page => top(texts(page).filter(({ n }) => n.words.length > 2 && !HANGUL.test(n.words)), ({ n }) => n.words.length)) },
  { kind: 'Hangul of 10px', checks: ['tiny.hangul'], unseen: 'Hangul that is too small', plant: styled(() => 'font-size:10px', page => top(texts(page).filter(({ n }) => HANGUL.test(n.words)), ({ n }) => n.words.length)) },
  { kind: 'one space of a list 14px wider than the others', checks: ['uneven'], unseen: 'uneven spaces',
    plant: page => {
      const MORE = 14, has = list(page)
      if (has) return { html: dress(page.html, has.third.mark, `${has.down ? 'margin-top' : 'margin-left'}:${MORE}px`) }
      const item = (i: number) => `<li${i === 3 ? ` style="margin-top:${8 + MORE}px"` : ''}>${words(page, 6 + i)}</li>`
      return added(() => `<ul ${PLANTED} style="display:grid;gap:0;margin:16px 0;padding:0;list-style:none">${[1, 2, 3, 4, 5].map(i => item(i).replace('<li>', '<li style="margin-top:8px">')).join('')}</ul>`)(page)
    } },
  { kind: 'a box that hides the last line of its words', checks: ['clipped'], unseen: 'words that their box hides',
    plant: styled((_, { n, w }) => `height:${Math.min(n.rows, w.rows) - 0.5}lh;overflow:hidden`) },
  { kind: 'a word alone on the last line of a headline', checks: ['lone', 'lone.hangul'], unseen: 'a word alone on the last line', plant: lone },
  { kind: 'words 2px from the edge of the screen', checks: ['edge'], brings: ['touch'], unseen: 'words at the edge of the screen',
    plant: page => {
      const SMALL = 24, one = paragraph(page, 1, ({ n }) => n.size < SMALL && n.x < 60); if (!one) return undefined
      const from = Math.min(...page.narrow.lines.filter(l => page.narrow.facts.blocks[l.block]!.at === one.mark).map(l => l.ink.x))
      return { html: onPhone(dress(page.html, one.mark, ''), `translate: ${2 - from}px 0`), at: [390] }
    } },
  { kind: 'a table that goes on to the side', checks: ['sideways'], unseen: 'boxes that scroll sideways',
    plant: page => {
      const WIDE = 760, one = paragraph(page) ?? subject(page), cells = (tag: string, i: number) => Array.from({ length: 6 }, (_, k) => `<${tag} style="padding:6px 18px 6px 0">${k ? `${i * 17 + k * 23}` : words(page, 5)}</${tag}>`).join('')
      const made = added(() => `<div ${PLANTED} style="overflow-x:auto;max-width:calc(100vw - 40px);margin:16px 0"><table style="min-width:${WIDE}px;border-collapse:collapse;white-space:nowrap;text-align:left"><tr>${cells('th', 1)}</tr><tr>${cells('td', 2)}</tr><tr>${cells('td', 3)}</tr></table></div>`)(page)
      return made && { ...made, at: one && one.w.w < WIDE ? [390, 1440] : [390] }
    } },
  { kind: 'words at the side of their box', checks: ['touch'], unseen: 'words that touch their box',
    plant: added(({ ink, ground }, page) => oneOf(page, [
      `<div ${PLANTED} style="width:260px;padding:10px 0;background:${ink};color:${ground};font-size:16px">${words(page, 20)}</div>`,
      `<div ${PLANTED} style="width:260px;padding:10px 0;border:1px solid ${ink};font-size:16px">${words(page, 60)}</div>`,
      `<div ${PLANTED} style="width:200px;padding:10px 0;background:${ink};color:${ground};font-size:18px;text-align:right">${words(page, 12)}</div>`,
    ])) },
  { kind: 'justified lines with holes between the words', checks: ['loose'], unseen: 'holes in justified lines', plant: styled(() => 'text-align:justify;word-break:keep-all;max-width:9em') },
  { kind: 'a poster that runs below its frame', checks: ['below'], unseen: 'what runs below its frame', poster: true, plant: added((_, page) => `<p ${PLANTED} style="margin:0;padding-top:70vh">${words(page, 20)}</p>`) },
  { kind: 'an empty place as high as a screen', checks: [], unseen: 'large empty places', plant: styled(() => 'margin-bottom:900px') },
  { kind: 'bars whose lengths contradict their numbers', checks: [], unseen: 'numbers that contradict each other or their chart',
    plant: added(({ ink }) => `<div ${PLANTED} style="margin:16px 0">${[[72, 60], [48, 120], [30, 200]].map(([n, w]) => `<div style="display:flex;align-items:center;gap:10px;margin:6px 0"><i style="width:${w}px;height:14px;background:${ink}"></i>${n}%</div>`).join('')}</div>`) },
  { kind: 'two boxes that run into each other', checks: [], unseen: 'boxes that run into each other',
    plant: added(({ ink, ground }, page) => `<div ${PLANTED} style="display:flex;margin:16px 0;font-size:16px"><div style="width:150px;height:90px;padding:12px;background:${thinned(ink, ground, 2)};color:${ink}"></div><div style="width:150px;height:90px;padding:12px;margin:22px 0 0 -46px;background:${ink};color:${ground}">${words(page, 7)}</div></div>`) },
  { kind: 'one card of a row with other corners', checks: [], unseen: 'one of a row that is styled otherwise',
    plant: added(({ ink, ground }, page) => `<div ${PLANTED} style="display:flex;gap:10px;margin:16px 0;font-size:14px">${[14, 14, 0].map(r => `<div style="width:84px;height:84px;padding:12px;border-radius:${r}px;background:${ink};color:${ground}">${words(page, 4)}</div>`).join('')}</div>`) },
]
