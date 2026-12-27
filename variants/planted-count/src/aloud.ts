// A page as it is read out, for a reader who wants to know what somebody gets
// of it who does not see it: its things in the order of reading, each with its
// mark, its role and its name, inside what holds it. The outline tells what is
// seen and where that stands. This tells what is heard.
import { quoted } from './difference/say.ts'
import { type Heard, throughout } from './eyes/hear.ts'
import { FILLED, flat, isNameless, isPicture, lettersIn, markOf, marksIn, PRESSED } from './eyes/heard.ts'
import type { Lettered } from './eyes/ink.ts'
import type { Seen } from './eyes/look.ts'
import { most } from './eyes/reading.ts'

/** What of a drawing is told of what is heard. */
export type Voiced = Pick<Seen, 'heard' | 'lines'>

/** A reader says where one of these begins, also when it has no name. */
const PLACE = /^(banner|navigation|main|contentinfo|complementary|search|dialog|alertdialog)$/
/** Of these it says what they are together. Without a name, one that holds a single thing gives way to it. */
const GROUP = /^(listitem|form|region|article|list|table|LayoutTable|group|radiogroup|figure|blockquote|alert|status|log|menu|menubar|tablist|tabpanel|toolbar|listbox|tree|grid|feed)$/
/** What is in one of these is told in one line, unless something in it has a role of its own. */
const IN_ONE_LINE = /^(listitem|cell|LayoutTableCell|columnheader|rowheader|term|definition|caption|Legend|Figcaption|paragraph|LabelText)$/
const TITLE = /^(caption|Legend|Figcaption)$/, TABLE = /^(table|LayoutTable|grid|treegrid)$/, ROW = /^(row|LayoutTableRow)$/, ITEM = /^(listitem|option|treeitem)$/
const SHUT = /^(progressbar|meter|Video|Audio|Iframe)$/, SILENT = /^(ListMarker|separator|none)$/
/** The words of Chromium that ARIA does not have, in common ones. */
const CALLED: Readonly<Record<string, string>> = { img: 'image', DisclosureTriangle: 'summary', DisclosureTriangleGrouped: 'summary', LayoutTable: 'table', ColorWell: 'colour field', Date: 'date field', DateTime: 'date field', InputTime: 'time field', Video: 'video', Audio: 'audio', Iframe: 'frame', listitem: 'item' }

/** A line, and those inside it. `kind` is the same for what is of one kind. */
interface Told { readonly at: string; readonly kind: string; readonly says: string; readonly inside: readonly Told[] }
const TEXT = 'text'

const MOST_SAID = 60
const say = (text: string): string => quoted(text.replace(/\s+/g, ' ').trim(), MOST_SAID)
/** Its name, unless what holds it has said that. */
const named = (name: string, said: string): string => (name.trim() && flat(name) !== flat(said) ? ` ${say(name)}` : '')
const hasRole = (h: Heard): boolean => h.role === 'heading' || isPicture(h) || PRESSED.test(h.role) || FILLED.test(h.role) || SHUT.test(h.role)
const isPlain = (h: Heard): boolean => [...throughout(h.inside)].every(one => !hasRole(one) && !PLACE.test(one.role) && !GROUP.test(one.role))

/** `page` is the language that most of it is read in. */
function telling({ heard, lines }: Voiced, page: string): Told[] {
  /** The element that a text begins its lines in, by the mark of its own. A text that nobody sees stands for itself. */
  const blocks = new Map(lines.map(l => [markOf(l), markOf({ by: l.at })])), blockOf = ({ at }: Heard) => blocks.get(at) ?? at
  const all = [...throughout(heard, isPicture)], fields = all.filter(h => FILLED.test(h.role)).map(({ name }) => flat(name))
  /** The words of a label are read again as the name of its field. */
  const again = new Set(all.filter(h => h.role === 'LabelText').flatMap(h => [...throughout(h.inside)]).filter(h => h.role === 'StaticText' && fields.some(name => name.includes(flat(h.name)))))
  const line = (h: Heard, says: string, inside: readonly Told[] = [], kind = h.role): Told => ({ at: h.at, kind, says: `${says}${h.lang === page ? '' : ` in "${h.lang}"`}`, inside })
  const textIn = (some: readonly Heard[]): string => {
    let text = '', block: string | undefined
    for (const h of throughout(some)) {
      if (h.role === 'LineBreak') text += ' '
      if (h.role !== 'StaticText' || again.has(h)) continue
      text += `${block === undefined || block === blockOf(h) ? '' : ' '}${h.name}`; block = blockOf(h)
    }
    return text
  }

  /** `said` is what the thing around them is called. */
  function toldIn(some: readonly Heard[], said: string): Told[] {
    const found: Told[] = []
    /** The texts of one block, one after the other. */
    let open: Heard[] = []
    const close = () => { const text = textIn(open), first = open[0]; if (first && text.trim() && flat(text) !== flat(said)) found.push(line({ ...first, at: blockOf(first) }, say(text), [], TEXT)); open = [] }
    const go = (list: readonly Heard[]) => {
      for (const h of list) {
        if (h.role === 'StaticText' || h.role === 'LineBreak') {
          const [first] = open
          if (first && h.role === 'StaticText' && (blockOf(first) !== blockOf(h) || first.lang !== h.lang)) close()
          if (open.length || h.role === 'StaticText') open.push(h)
          continue
        }
        const own = toldOf(h, said)
        if (own) { close(); found.push(...own) }
        else go(h.inside)
      }
    }
    go(some)
    close()
    return found
  }

  /** Nothing for what is not told itself. What is in it is told in its place. */
  function toldOf(h: Heard, said: string): readonly Told[] | undefined {
    const { role, name } = h, called = CALLED[role] ?? role, is = h.is.map(state => ` ${state}`).join('')
    // What has a role of its own in something that is called by what it holds. Its words are in the name.
    const parts = (one: Heard): Told[] => one.inside.flatMap(each => (hasRole(each) ? [...toldOf(each, name) ?? []] : parts(each)))
    if (SILENT.test(role) || (isPicture(h) && isNameless(h) && h.asks === undefined && h.tag !== 'img')) return []
    if (hasRole(h)) {
      const isHeading = role === 'heading', what = isHeading ? `${role} ${h.level ?? ''}` : called, lacks = isNameless(h) ? (isPicture(h) || isHeading ? ' without words' : ' without a name') : named(name, isHeading ? '' : said)
      return [line(h, `${what}${lacks}${is}${h.value?.trim() && flat(h.value) !== flat(name) ? ` with ${say(h.value)}` : ''}`, h.by === 'contents' ? parts(h) : [], what)]
    }
    if (IN_ONE_LINE.test(role) && isPlain(h)) { const text = textIn(h.inside); return text.trim() && !(TITLE.test(role) && flat(text) === flat(said)) ? [line(h, say(text), [], TEXT)] : [] }
    if (ROW.test(role)) {
      const cells = h.inside.map(cell => toldIn([cell], '')), what = h.inside.every(cell => cell.role === 'columnheader') ? 'heads' : 'row'
      const inOne = (cell: readonly Told[]) => cell.map(({ at, kind, says }) => (kind === TEXT ? says : `${at} ${says}`)).join(' ')
      return [cells.flat().some(({ inside }) => inside.length) ? line(h, what, cells.flat(), what) : line(h, `${what} ${cells.map(inOne).join(' | ')}`, [], what)]
    }
    if (!PLACE.test(role) && !GROUP.test(role)) return undefined
    const inside = toldIn(h.inside, name)
    if (GROUP.test(role) && isNameless(h) && inside.length < 2) return inside
    const rows = TABLE.test(role) ? [...throughout(h.inside, one => ROW.test(one.role))].filter(one => ROW.test(one.role)) : [], items = h.inside.filter(one => ITEM.test(one.role)).length
    const many = rows.length ? ` of ${rows.length} rows and ${Math.max(...rows.map(row => row.inside.length))} columns` : items > 1 ? ` of ${items}` : ''
    return [line(h, `${called}${many}${named(name, said)}${is}`, inside)]
  }
  return toldIn(heard, '')
}

/** Of a longer run of things of one kind the first are told, and the last. */
const DOZEN = 12, FIRST = 3
function* written(some: readonly Told[], depth = 0): Generator<string> {
  const shapeOf = ({ kind, inside }: Told): string => `${kind}(${inside.map(shapeOf).join(' ')})`, shapes = some.map(shapeOf), pad = '  '.repeat(depth)
  for (let i = 0, end = 0; i < some.length; i = end) {
    while (end < some.length && shapes[end] === shapes[i]) end++
    const told = end - i > DOZEN ? FIRST : end - i, last = some[end - 1]!
    for (const one of some.slice(i, i + told)) { yield `${pad}${one.at} ${one.says}`; yield* written(one.inside, depth + 1) }
    if (i + told < end) yield `${pad}and ${end - i - told} more like these, the last ${last.at} ${last.says}`
  }
}

/** So many times the size of the common words make words look like a heading, where the page has none. */
const LARGER = 1.4, MOST_NAMED = 8, SHORT = 16
/** What somebody who sees the page gets, and somebody who hears it does not. */
function* beside({ heard, lines }: Voiced): Generator<string> {
  /** Each element once, by its first line. */
  const list = (what: string, found: readonly Lettered[]) => {
    const some = [...Map.groupBy(found, markOf)]
    return some.length ? [`${what}: ${some.slice(0, MOST_NAMED).map(([at, [first]]) => `${at} ${quoted(first!.text, SHORT)}`).join(', ')}${some.length > MOST_NAMED ? ` and ${some.length - MOST_NAMED} more` : ''}`] : []
  }
  const all = [...throughout(heard, isPicture)], read = marksIn(all), shown = lines.filter(l => l.shown), said = shown.filter(l => read.has(markOf(l)))
  yield* list('seen and never read out', shown.filter(l => !read.has(markOf(l)) && /[\p{L}\p{N}]/u.test(l.text)))
  const headings = marksIn(throughout(all.filter(h => h.role === 'heading'))), pressed = marksIn(throughout(all.filter(h => PRESSED.test(h.role))))
  if (!said.length) return
  const [usual] = most([...Map.groupBy(said, l => l.size)], ([, some]) => some.reduce((sum, l) => sum + l.text.length, 0)), sizes = said.filter(l => headings.has(markOf(l))).map(l => l.size)
  const least = Math.max(usual * LARGER, sizes.length ? Math.min(...sizes) : 0)
  yield* list('as large as a heading and read as plain text', said.filter(l => l.size >= least && !headings.has(markOf(l)) && !pressed.has(markOf(l)) && lettersIn(l.text) > 1).toSorted((a, b) => b.size - a.size))
}

export function aloud(seen: Voiced): string {
  const all = [...throughout(seen.heard)]
  if (!all.length) return 'nothing is read out'
  const [lang] = most([...Map.groupBy(all, h => h.lang)], ([, some]) => some.length)
  return [`read out in "${lang}", in this order`, ...written(telling(seen, lang)), ...beside(seen)].join('\n')
}
