// Whether somebody who hears a page, or goes through it with a keyboard, gets
// what others see of it: names, headings, the order, the language.
import { type Built, hash } from '../built.ts'
import { quoted } from '../difference/say.ts'
import { few } from '../few.ts'
import type { Area } from './boxes.ts'
import type { Check, Notes, Sight } from './checks.ts'
import { type Heard, throughout } from './hear.ts'
import type { Lettered } from './ink.ts'
import { most } from './reading.ts'

/** What is pressed, and what is filled in or chosen, by its role. The words with large letters are Chromium's own, and the first of them is a <summary>. */
export const PRESSED = /^(button|link|tab|menuitem\w*|option|treeitem|DisclosureTriangle\w*)$/
export const FILLED = /^(textbox|searchbox|combobox|listbox|spinbutton|slider|checkbox|radio|switch|Date|DateTime|InputTime|ColorWell)$/
/** A field for a file, which the browser tells as a button. No other button has a value. */
const isFile = ({ role, tag, value }: Heard): boolean => role === 'button' && tag === 'input' && value !== undefined
/** WAI-ARIA 1.2 asks for a name of these too. */
const COUNTED = /^(progressbar|meter)$/, ASKS = /^(alert)?dialog$/
/** Of several of these the keyboard comes to one, and a script brings it to the others. */
const ONE_OF_SEVERAL = /^(tab|menuitem\w*|option|treeitem|radio)$/
/** What is in a picture nobody hears but by its name. ARIA called it `img` before, and a browser can still do so. */
export const isPicture = ({ role }: Heard): boolean => role === 'image' || role === 'img'
export const isNameless = ({ name }: Heard): boolean => !name.trim()
/** Two texts that say the same, however they are spaced. */
export const flat = (text: string): string => text.replace(/\s+/g, '').toLowerCase()
/** The element that holds a line, without what has no mark in it. */
export const markOf = ({ by }: { readonly by: string }): string => by.split(' > ')[0]!
export const marksIn = (all: Iterable<Heard>): Set<string> => new Set([...all].map(({ at }) => at))

const LETTERS = /\p{L}/gu, WORDS = /\p{L}[\p{L}\p{M}]+/gu
export const lettersIn = (text: string): number => text.match(LETTERS)?.length ?? 0
/** So many letters of a text help to find it. */
const FEW_WORDS = 24
const titled = (at: string, words: string): string => `${at} ${quoted(words, FEW_WORDS)}`

/** What a thing without a name is called here, and what its author can do. */
function namelessBy(one: Heard, several: boolean): readonly [noun: string, remedy: string] {
  const { role } = one
  const it = several ? 'each' : 'it', say = 'say in aria-label'
  if (FILLED.test(role) || isFile(one)) return ['field', `write a <label for> around the words beside ${it}`]
  if (COUNTED.test(role)) return [role, `${say} what ${it} counts`]
  if (ASKS.test(role)) return ['dialog', `name ${it} by its title with aria-labelledby`]
  if (role.startsWith('Disclosure')) return ['summary', `${say} what ${it} opens`]
  if (role === 'heading') return [role, `${say} what is drawn there, or take ${several ? 'them' : 'it'} out`]
  return [role, `${say} ${role === 'link' ? `where ${it} leads` : `what ${it} does`}`]
}
const NOTHING = hash('')
/** The part that draws an element, and the words that it has a place for and got none, nor any of its own to show there. */
function ungiven(at: string, built: Built | undefined): { readonly part: string; readonly lacks: readonly string[] } | undefined {
  const place = built?.places[at] ?? built?.places[at.replace(/\/[^/]+$/, '')]
  if (!built || !place) return undefined
  const all = Object.values(built.parts[place.part] ?? {}), holes = all.flatMap(({ holes }) => Object.entries(holes)), slots = all.flatMap(({ slots }) => Object.entries(slots))
  return { part: place.part, lacks: [...new Set([
    ...holes.flatMap(([name, otherwise]) => (otherwise === NOTHING && !place.given[name]?.trim() ? [name] : [])),
    ...slots.flatMap(([name, isWorded]) => (!isWorded && place.fills[name] === null ? [name || 'words'] : [])),
  ])] }
}

// -- The letters of a language. --

const CHINESE = ['Han', 'Bopomofo'], SCRIPTS: Readonly<Record<string, readonly string[]>> = { Kore: ['Hangul', 'Han'], Jpan: ['Hiragana', 'Katakana', 'Han'], Hans: CHINESE, Hant: CHINESE }
/** Nothing for a language that nobody knows. */
function scriptOf(lang: string): RegExp | undefined {
  try {
    const { script } = new Intl.Locale(lang).maximize()
    return script === undefined ? undefined : new RegExp((SCRIPTS[script] ?? [script]).map(one => `\\p{Script=${one}}`).join('|'), 'u')
  } catch { return undefined }
}
/** Words in these stand in texts of every language, and nobody can tell a foreign one from one that was taken over. */
const LATIN = /\p{Script=Latin}/gu
/** Fewer words than this can be names. */
const SENTENCE = 8

// -- Letters with spaces between them. --

/** Five in a row are no short words. What else is written so are the days of a week, notes, letters in their order, and marks such as O and X. */
const APART = /(?<![^\s"'“‘(])(?:\p{L} ){4,}\p{L}(?![^\s"'”’).,!?])/gu, DAYS_OR_NOTES = /^(?:[월화수목금토일 ]+|[smtwf ]+|[a-g ]+)$/i, DIFFERENT = 4
const isSpelled = (letters: string): boolean => {
  const all = letters.split(' ')
  return !DAYS_OR_NOTES.test(letters) && new Set(all).size >= DIFFERENT && all.some((letter, i) => i > 0 && letter.localeCompare(all[i - 1]!, 'ko') <= 0)
}

const around = (all: readonly Area[]): Area | undefined => {
  if (!all.length) return undefined
  const x = Math.min(...all.map(a => a.x)), y = Math.min(...all.map(a => a.y))
  return { x, y, w: Math.max(...all.map(a => a.x + a.w)) - x, h: Math.max(...all.map(a => a.y + a.h)) - y }
}
/** Whether two that differ in height stand in one column: the narrower one for the most part. */
const MOSTLY = 0.6, isInLine = (a: Area, b: Area): boolean => Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x) > Math.min(a.w, b.w) * MOSTLY

export function measureHeard({ heard, stops, nodes, lines, facts, frame, built }: Sight, note: Notes): void {
  /** One line for all that have the same fault, at the first of them. */
  const together = <T extends { readonly at: string }>(check: Check, all: readonly T[], faultOf: (one: T) => string, say: (places: string, first: T, several: boolean) => string) => {
    for (const here of Map.groupBy(all, one => JSON.stringify([faultOf(one), note.meantAt(check, one.at)])).values()) {
      const [first] = here as [T, ...T[]], places = [...new Set(here.map(({ at }) => at))]
      note(check, [places.length, 1], say(few(places), first, places.length > 1), first.at, faultOf(first))
    }
    note(check, [0, 1], '', undefined)
  }
  const all = [...throughout(heard, isPicture)], pressed = all.filter(h => PRESSED.test(h.role) && !isFile(h)), filled = all.filter(h => FILLED.test(h.role) || isFile(h)), headings = all.filter(h => h.role === 'heading' && h.level !== undefined)
  // Without a label the browser calls a field for a file by its own words, such as "Choose File".
  const nameless = [...pressed, ...filled, ...headings, ...all.filter(h => COUNTED.test(h.role) || ASKS.test(h.role))].filter(h => isNameless(h) || (isFile(h) && h.by === 'value'))

  // The browser takes every drawing for a picture, and only its author knows whether it is there for the eye alone. One that is said to be a picture is none of those.
  const pictures = all.filter(h => isPicture(h) && h.tag !== undefined && (h.tag !== 'svg' || h.asks !== undefined))
  // What is all there is on a button without a name is told as that, and a file that did not come as a hole in the page.
  const known = new Set(throughout(nameless)), lost = new Set(facts.pictures.filter(p => p.broken).map(p => p.at))
  for (const p of pictures) if (isNameless(p) && !known.has(p) && !lost.has(p.at)) note('picture.named', [1, 1], `the picture at ${p.at} has no words for whoever does not see it: say in ${p.tag === 'img' ? 'alt' : 'aria-label'} what it shows`, p.at)
  if (pictures.some(p => !isNameless(p))) note('picture.named', [0, 1], '', undefined)
  // A frame of a fixed size goes out as a picture. Nobody goes through it.
  if (frame.fixed) return

  // -- Names. --
  together('named', nameless, one => JSON.stringify([namelessBy(one, false)[0], ungiven(one.at, built)]), (places, one, several) => {
    const [noun, remedy] = namelessBy(one, several), from = ungiven(one.at, built)
    const by = !from ? remedy : from.lacks.length ? `the part ${from.part} got no ${few(from.lacks)} there` : `${remedy}, in the part ${from.part}`
    return `${places} ${several ? 'are each' : 'is'} a ${noun} without a name: ${by}`
  })
  together('named', filled.filter(h => h.by === 'placeholder' && !isNameless(h)), () => 'placeholder', (places, _, several) =>
    `${places} ${several ? 'have' : 'has'} no name but the placeholder, which goes away when somebody types: write a <label for> beside ${several ? 'each' : 'it'}`)
  const read = marksIn(all)
  together('named', stops.filter(({ at }) => !read.has(at)), () => 'silent', (places, _, several) =>
    `the keyboard stops at ${places}, and nothing is read out there: write inert on what only shows ${several ? 'them' : 'it'}, or take aria-hidden or role="img" off what holds ${several ? 'them' : 'it'}`)

  /** The nearest one that holds an element and is called something else than what stands on it, by its mark. */
  const called = new Map(pressed.filter(h => h.by !== 'contents' && !isNameless(h)).map(h => [h.at, h])), callerOf = new Map<string, Heard | undefined>()
  for (const { mark, within } of nodes) callerOf.set(mark, called.get(mark) ?? callerOf.get(within ?? ''))
  for (const [one, here] of Map.groupBy(lines.filter(l => l.shown), l => callerOf.get(markOf(l)))) {
    const lacks = one && here.flatMap(l => l.text.match(WORDS) ?? []).filter(word => !flat(one.name).includes(flat(word)))
    if (one && lacks?.length) note('named.seen', [lacks.length, 1], `${one.at} is called ${quoted(one.name, FEW_WORDS)} and shows ${quoted(lacks.join(' '), FEW_WORDS)}: whoever says what they see does not reach it, so begin its aria-label with that`, one.at)
  }
  if (pressed.length) note('named.seen', [0, 1], '', undefined)

  // -- The keyboard. --
  together('keyboard', [...pressed, ...filled].filter(h => !h.reached && !h.is.includes('disabled') && !ONE_OF_SEVERAL.test(h.role)), ({ role }) => role, (places, { role }, several) =>
    `${places} ${several ? 'are each' : 'is'} a ${role} by role alone, and the keyboard does not come there: write ${role === 'button' ? '<button>' : role === 'link' ? '<a href>' : 'tabindex="0" too'}`)
  together('keyboard', stops.filter(({ turn }) => turn > 0), () => 'turn', (places, _, several) =>
    `the keyboard comes to ${places} before all else, by a tabindex above 0: write 0, and put ${several ? 'them where their turn is' : 'it where its turn is'}`)

  // -- Headings. --
  const worded = headings.filter(h => !isNameless(h)), texts = all.filter(h => h.role === 'StaticText'), saidAt = marksIn(texts), said = lines.filter(l => l.shown && saidAt.has(markOf(l)))
  const words = said.filter(l => lettersIn(l.text) > 1), first = words.filter(l => l.ink.y < frame.height)
  if (words.length && !headings.some(h => h.level === 1) && (headings.length || facts.height > frame.height)) {
    const large = most(first.length ? first : words, l => l.size), sizeIn = (h: Heard) => { const own = marksIn(throughout([h])); return Math.max(0, ...said.filter(l => own.has(markOf(l))).map(l => l.size)) }
    // Where several headings are as large, each of them names a part of the page, and its title is drawn.
    const drawn = worded.filter(h => sizeIn(h) === large.size).length > 1 ? all.slice(0, all.indexOf(worded[0]!)).find(h => isPicture(h) && !isNameless(h)) : undefined
    const hint = drawn ? `${titled(drawn.at, drawn.name)} is drawn` : `${titled(large.at, nodes.find(n => n.mark === large.at)?.reads || large.text)} is the largest`
    note('heading.first', [1, 1], `the page has no h1: make its title one, without changing how it looks (${hint})`, drawn?.at ?? large.at, 'first')
  } else note('heading.first', [0, 1], '', undefined)

  const deep: { readonly at: string; readonly level: number; readonly under: number }[] = []
  let skip: { readonly level: number; readonly under: number } | undefined, before: number | undefined
  for (const { at, level = 0 } of worded) {
    if (skip && level < skip.level) skip = undefined
    if (!skip && before !== undefined && level > before + 1) skip = { level, under: before }
    // Those that follow it at its level stand under the same title.
    if (skip?.level === level) deep.push({ at, ...skip })
    // Those of a sample that is shown on the page say nothing of what comes after it.
    if (note.meantAt('heading.levels', at) === undefined) before = level
  }
  for (const here of Map.groupBy(deep, h => JSON.stringify([h.under, h.level, note.meantAt('heading.levels', h.at)])).values()) {
    const [{ at, level, under }] = here as [(typeof deep)[number]], several = here.length > 1, lacks = `h${under + 1}`
    note('heading.levels', [level - under, 1], `${few(here.map(h => h.at))} ${several ? 'are' : 'is an'} h${level} under an h${under}, with no ${lacks} between: make the title above ${several ? 'them' : 'it'} an ${lacks}, or make ${several ? 'them' : 'it an'} ${lacks}, without changing how ${several ? 'they look' : 'it looks'}`, at, `${under} ${level}`)
  }
  if (deep.length < worded.length) note('heading.levels', [1, 1], '', undefined)

  const turns = new Map<string, number>(), inHeadings = marksIn(throughout(headings)), linesAt = Map.groupBy(said, markOf), plain = said.filter(l => !inHeadings.has(markOf(l))).toSorted((a, b) => a.ink.y - b.ink.y), SLACK = 2
  all.forEach(({ at }, i) => { if (!turns.has(at)) turns.set(at, i) })
  const late = worded.flatMap(h => {
    const box = around([...marksIn(throughout([h]))].flatMap(at => linesAt.get(at) ?? []).map(l => l.ink)), turn = turns.get(h.at)!
    const isUnder = ({ ink }: Lettered) => !!box && ink.y >= box.y + box.h - SLACK && isInLine(ink, box), next = plain.find(isUnder)
    // Where what is read just before it stands elsewhere, it is no text of this heading that came first, but something that it is drawn over, such as a chart.
    const last = texts.findLast(({ at }) => linesAt.has(at) && turns.get(at)! < turn)
    return next && turns.get(markOf(next))! < turn && linesAt.get(last?.at ?? '')?.every(isUnder) ? [{ at: h.at, name: h.name, next }] : []
  })
  together('heading.late', late, () => 'late', (places, { name, next }, several) => (several
    ? `the headings ${places} are read after what stands right under them, such as ${titled(next.by, next.text)}: write each of them first`
    : `the heading ${titled(places, name)} is read after ${titled(next.by, next.text)}, which stands right under it: write it first`))

  // -- The main part. --
  // Who sees a page passes over its menu at a glance. Nobody has to go past one that stands at the end, and a header that is drawn alone leads to nothing.
  const menu = all.find(h => h.role === 'navigation'), beside = new Set(throughout(all.filter(h => /^(banner|navigation|contentinfo)$/.test(h.role))))
  if (menu && all.slice(all.indexOf(menu)).some(h => h.role === 'StaticText' && !beside.has(h))) {
    if (all.some(h => h.role === 'main')) note('main', [0, 1], '', undefined)
    else note('main', [1, 1], `the page has no <main> after the navigation at ${menu.at}: put what is not navigation or footer into one, without changing how it looks`, menu.at, 'main')
  }

  // -- Tables, letters and languages. --
  const TABLE = /^(table|LayoutTable)$/
  together('table', all.filter(h => TABLE.test(h.role)).filter(table => {
    const inside = [...throughout(table.inside, one => TABLE.test(one.role))], cells = inside.filter(({ role }) => /^(row|LayoutTableRow)$/.test(role)).map(row => row.inside.length)
    return cells.length > 1 && Math.max(...cells) > 1 && !inside.some(({ role }) => /^(columnheader|rowheader)$/.test(role))
  }), () => 'heads', (places, _, several) => `nobody hears what the cells of the ${several ? 'tables' : 'table'} ${places} stand for: write the heads of the columns or of the rows as <th>`)

  together('spelled', texts.flatMap(({ at, name }) => (name.match(APART) ?? []).filter(isSpelled).map(letters => ({ at, letters }))), () => 'spelled', (places, { letters }, several) =>
    `${several ? `${places}, such as "${letters}", are` : `${places} "${letters}" is`} read letter by letter: write ${several ? 'them' : 'it'} without the spaces, and set letter-spacing`)

  const strange: Heard[] = [], unspoken: Heard[] = []
  for (const [lang, here] of Map.groupBy(texts, h => h.lang)) {
    const script = scriptOf(lang)
    if (!script) continue
    const other = here.filter(({ name }) => !script.test(name) && lettersIn(name.replace(LATIN, ' ')) > 1)
    strange.push(...other)
    if (!other.length && !here.some(({ name }) => script.test(name)) && here.reduce((sum, { name }) => sum + (name.match(WORDS)?.length ?? 0), 0) >= SENTENCE) unspoken.push(here[0]!)
  }
  together('language', strange, ({ lang }) => `strange ${lang}`, (places, { name, lang }, several) =>
    `${several ? `${places}, such as ${quoted(name, FEW_WORDS)}, are` : `${titled(places, name)} is`} not in the letters of "${lang}", in which ${several ? 'they are' : 'it is'} read out: say with lang which language it is`)
  together('language', unspoken, ({ lang }) => `none ${lang}`, (places, { name, lang }) => `no words from ${titled(places, name)} on are in the letters of "${lang}", in which they are read out: say with lang which language they are in`)
}
