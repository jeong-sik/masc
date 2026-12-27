// Other words for a page, made by rule from its own, so that they need no letter
// that it has no font for. What stands where is read by eyes/content.ts.

/** A text of a page, as it stands between two tags. */
export interface Said {
  readonly text: string
  /** Texts of one block stand in one line, or one goes on where another ends. */
  readonly block: number
  /** What it is about, where several things of a kind stand beside each other, such as rows or cards. */
  readonly thing: number | null
  /** Of its letters, in px. */
  readonly size: number
  /** It stands on a button. */
  readonly pressed: boolean
  /** It is one of those to be changed. */
  readonly here: boolean
}

export interface Rewritten {
  /** One for each text, or null where it stays as it is. */
  readonly texts: readonly (string | null)[]
  /** So many texts have other words, so many of them name a thing in a list, and so many are other amounts. */
  readonly words: number
  readonly names: number
  readonly amounts: number
  /** One of the new ones, a name if there is any. */
  readonly such: string | undefined
}

/** The least that a text grows by when it is translated from English, by its number of letters: IBM, as told in https://www.w3.org/International/articles/article-text-size */
const GROWS: readonly (readonly [upTo: number, times: number])[] = [[10, 2], [20, 1.8], [30, 1.6], [50, 1.4], [70, 1.51], [Infinity, 1.3]]
/** A passport has room for so many letters of a name: ICAO Doc 9303, part 4. */
const NAME = 39
/** Of the names one in so many has no space, as an address or a file has none. */
const SOLID = 3
const FEWEST = 2

const WIDE = /[\p{Script=Hangul}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\u3000-\u303f\uff01-\uff60]/u
/** How much room a text takes, in Latin letters. */
export const lengthOf = (text: string): number => [...text].reduce((sum, letter) => sum + (WIDE.test(letter) ? 2 : 1), 0)

/** Its own words once more, until it is so long. */
function again(text: string, least: number, space = ' '): string {
  const words = text.split(' ')
  let said = words.join(space)
  for (let i = 0; lengthOf(said) < least; i++) said += space + words[i % words.length]!
  return said
}
const translated = (text: string): number => { const length = lengthOf(text); return length * GROWS.find(([upTo]) => length <= upTo)![1] }

const CURRENCIES = new Set(Intl.supportedValuesOf('currency'))
const PAID_BEFORE = /(?:\p{Sc}|\b([A-Z]{3}))\s?$/u, PAID_AFTER = /^\s?(?:\p{Sc}|[천만억]?\s?원|円|元|won\b|yen\b|euros?\b|dollars?\b|([A-Z]{3})\b)/u
const isPaid = (around: RegExpExecArray | null): boolean => !!around && (around[1] === undefined || CURRENCIES.has(around[1]))
/** One number with a few letters around it. */
const ONE_NUMBER = /^(\D{0,8})(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(\D{0,8})$/u
interface Amount { readonly before: string; readonly digits: string; readonly parted: boolean; readonly rest: string; readonly after: string }
/** Money, a number whose thousands are parted, or one of three digits or more that stands alone. An hour, a floor, a share or a year never has more digits. */
function amountIn(text: string): Amount | undefined {
  const [, before = '', whole = '', rest = '', after = ''] = ONE_NUMBER.exec(text) ?? [], digits = whole.replaceAll(',', '')
  if (!Number(digits)) return undefined
  const parted = whole.includes(','), alone = !before.trim() && !after.trim() && /^[1-9]\d{2,}$/.test(digits) && !/^(19|20)\d\d$/.test(digits)
  return parted || alone || isPaid(PAID_BEFORE.exec(before)) || isPaid(PAID_AFTER.exec(after)) ? { before, digits, parted: parted || digits.length < 4, rest, after } : undefined
}
/** An hour, a date, a code or a measure is as long as it is. */
function isMeasured(text: string): boolean {
  const digits = text.match(/\d/g)?.length ?? 0, letters = text.match(/\p{L}/gu)?.length ?? 0
  return digits > 0 && (!text.includes(' ') || digits * 2 >= letters)
}

/** No longer than this a text is a sign, such as the first letter of a day or of a person, and stays one. */
const SIGN = 2
const bare = (text: string): string => text.toLowerCase().replace(/\.$/, '')
/** The days of the week and the months, each in their order, in the language of a page and in English, in which many a design has them. */
export function calendar(lang: string): string[][] {
  const say = (language: string, what: Intl.DateTimeFormatOptions, date: number) => bare(new Intl.DateTimeFormat(language, { ...what, timeZone: 'UTC' }).format(date))
  return [lang.split('-')[0] ?? lang, 'en'].flatMap(language => (['long', 'short', 'narrow'] as const).flatMap(width => [
    Array.from({ length: 7 }, (_, i) => say(language, { weekday: width }, Date.UTC(2026, 0, i + 1))),
    Array.from({ length: 12 }, (_, i) => say(language, { month: width }, Date.UTC(2026, i))),
  // In some languages the short name of a month is its number alone, and rows are numbered too.
  ])).filter(turn => turn.every(name => /\p{L}/u.test(name)))
}

/** Of several texts the one that is most, and the first of those that are as much. */
function most(all: Iterable<number>, of: (i: number) => number): number | undefined {
  let best: number | undefined
  for (const i of all) if (best === undefined || of(i) > of(best)) best = i
  return best
}

function rewritten(said: readonly Said[], lang: string, amount: (is: Amount) => string, word: (one: Said, isName: boolean) => string | null): Rewritten {
  const amounts = said.map(({ text }) => amountIn(text)), all = said.keys().filter(i => !amounts[i] && !isMeasured(said[i]!.text)).toArray()
  const days = new Set(calendar(lang).flat()), isSign = (i: number) => lengthOf(said[i]!.text) <= SIGN
  // Of the texts in one line the longest speaks. A thing is named by the largest of its letters, and a day has the name that it has.
  const lines = [...Map.groupBy(all, i => said[i]!.block).values()].flatMap(here => most(here, i => lengthOf(said[i]!.text)) ?? []).toSorted((a, b) => a - b)
  const things = Map.groupBy(lines.filter(i => said[i]!.thing !== null && !said[i]!.pressed).toSorted((a, b) => Number(isSign(a)) - Number(isSign(b))), i => said[i]!.thing)
  const names = new Set([...things.values()].flatMap(here => most(here, i => said[i]!.size) ?? []).filter(i => !days.has(bare(said[i]!.text))))
  const speak = new Set(lines.filter(i => !isSign(i))), texts = said.map((one, i) => { const is = amounts[i]; return !one.here ? null : is ? amount(is) : speak.has(i) ? word(one, names.has(i)) : null })
  const changed = lines.filter(i => texts[i] !== null), named = changed.filter(i => names.has(i))
  return { texts, words: changed.length, names: named.length, amounts: said.filter((one, i) => one.here && amounts[i]).length, such: texts[named[0] ?? changed[0] ?? -1] ?? undefined }
}

/** As long as a translation can be. What names a thing in a list is as long as the name of somebody else, and some of these have no space. */
export function longer(said: readonly Said[], lang: string): Rewritten {
  let names = 0
  return rewritten(said, lang, ({ before, digits, parted, rest, after }) => {
    const more = `${digits}000`
    return `${before}${parted ? more.replace(/\B(?=(\d{3})+$)/g, ',') : more}${rest}${after}`
  }, ({ text }, isName) => (isName ? again(text, Math.max(translated(text), NAME), ++names % SOLID === 2 ? '' : ' ') : again(text, translated(text))))
}

const letters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
/** Two letters, and nothing to pay. What is longer than a name and stands once was written for its place, and stays. */
export const shorter = (said: readonly Said[], lang: string): Rewritten => rewritten(said, lang, ({ before, after }) => `${before}0${after}`,
  ({ text, thing }) => (thing === null && lengthOf(text) > NAME ? null : [...letters.segment(text)].slice(0, FEWEST).map(l => l.segment).join('').trim()))
