// What the lists and tables of a design file say of its values. A heading tells
// which group they belong to, by the names that the format has for the groups.
import type { Json, Token } from './dtcg.ts'
import { worded } from './decisions.ts'
import { type Cell, type Entry, VALUE } from './prose.ts'
import { DARK } from './themes.ts'
import { GENERIC } from './value.ts'

/** Each with the type that the Design Tokens Format has for its values. The format of these files has no group for shadows, and many of them have a table. */
export const GROUPS = { colors: 'color', typography: 'typography', rounded: 'dimension', spacing: 'dimension', shadows: 'shadow', motion: 'transition' } as const
export type Group = keyof typeof GROUPS

/** What a heading says, in the languages that such files are written in here. The first that fits holds. */
const HEADED: readonly (readonly [Group, RegExp])[] = [
  ['colors', /\bcolou?rs?\b|palette|カラー|配色|색/i], ['typography', /typograph|typeface|\bfonts?\b|\btype\b|フォント|書体|文字|글꼴|서체|타이포/i],
  ['rounded', /radius|radii|corner|rounded|\bshapes?\b|角丸|모서리/i], ['spacing', /(?<!(?:letter|line|word)[ -])\bspac(?:es?|ing)\b|余白|間隔|간격|여백/i],
  ['shadows', /shadow|elevation|\bdepth\b|影|シャドウ|그림자/i], ['motion', /\bmotion\b|animation|easing|duration|transition|モーション|모션/i],
]
const groupIn = (heading: string): Group | undefined => HEADED.find(([, words]) => words.test(heading))?.[0]
/** Sections that have several groups, each under a heading of its own. In any other one, such as on components, values are worn and not decided. */
const SEVERAL = /\blayout\b|foundation|\btokens?\b|레이아웃/i
export function groupOf({ heading, section }: Entry): Group | undefined {
  const whole = groupIn(section)
  return whole || SEVERAL.test(section) ? groupIn(heading) ?? whole : undefined
}

// -- Values. --

const LENGTH = /^[-+]?(?:\d+\.?\d*|\.\d+)(?:px|rem|em|%)?$|^(?:clamp|calc|min|max)\(.*\)$/i, TIME = /^[\d.]+m?s$/i
const CURVE = /^(?:cubic-bezier|steps|linear)\(.*\)$|^(?:linear|ease(?:-in)?(?:-out)?)$/i
/** Colours and lengths that stand in a row, at least three. */
const CAST = /^(?:(?:inset|#[\da-f]{3,8}|[a-z][a-z-]*\([^()]*(?:\([^()]*\)[^()]*)*\)|[-+]?[\d.]+(?:px|rem|em)?)(?:\s*,\s*|\s+|$)){3,}$/i
const LOOKS: Readonly<Record<Exclude<Group, 'typography' | 'motion'>, RegExp>> = { colors: /^(?:#[\da-f]{3,8}|[a-z][a-z-]*\(.*\))$/i, rounded: LENGTH, spacing: LENGTH, shadows: CAST }

const MEASURED = /\d(?:px|rem|em|%)|^#|^[a-z][a-z-]*\(/i, REM = /^[~≈]?[\d.]+rem$/i, PX = /^[~≈]?[\d.]+px$/i
/** A value without what says it once more, as in 48px (3rem) and 1.5 (24px). Of rem and px the px holds, since some sites have 10px to a rem. The two ends of a range are two values to CSS where a space parts them. */
export function sole(text: string): string {
  const bare = text.replace(/(?<=\S)[.。]$/, ''), [, main = bare, round, wide] = /^(.*\S)(?:\s+\(([^()]*)\)|\s*（([^（）]*)）)$/.exec(bare) ?? [], [, one = '', other = ''] = /^(\S+)\s*\/\s*(\S+)$/.exec(bare) ?? [main, main, round ?? wide]
  const px = [one, other].find(part => PX.test(part)), isTwice = px !== undefined && [one, other].some(part => REM.test(part))
  return isTwice ? px.replace(/^[~≈]/, '') : main.replace(/(?<=\d[a-z%]*)\s*[–—〜～]\s*(?=\d)/gi, ' – ')
}

/** What the columns of a table on type hold. Line height and letter spacing come before size, and that before the font. */
const COLUMNS: readonly (readonly [string, RegExp])[] = [
  ['lineHeight', /\bline|leading|行間|行高|행간|줄/i], ['letterSpacing', /letter|track|字間|자간/i], ['fontWeight', /weight|ウェイト|太さ|굵기/i], ['fontSize', /size|サイズ|크기/i], ['fontFamily', /font|famil|face|書体|フォント|글꼴|서체/i],
]
const FAMILY = 'fontFamily', ON_FONTS = /font|famil|typeface|書体|フォント|글꼴|서체/i
const propertyOf = ({ head }: Cell) => COLUMNS.find(([, words]) => words.test(head))?.[0]
const familiesIn = (text: string) => text.split(',').map(one => one.replace(/["'`]/g, '').trim().toLowerCase()).filter(Boolean)
/** All that a file surely has for names of fonts: what it writes as code, declares, or begins an item with where it is about fonts. */
const knownIn = (source: string, entries: readonly Entry[]) => new Set([
  ...GENERIC, ...[...source.matchAll(/`([^`\n]+)`|font-family:\s*([^;}\n`]+)/g)].flatMap(([, code = '', declared = '']) => familiesIn(`${code},${declared}`)),
  ...entries.flatMap(({ heading, first }) => (ON_FONTS.test(heading) ? familiesIn(first.text) : [])),
])
const NO_FONT = 'nothing else in this file says that these are names of fonts', NOT_ONE = 'what is said of them is not one value by itself'

const isOther = (words: string) => /[^\p{Script=Latin}\P{L}]/u.test(words)
/** What its author calls it, where a foundation has all letters of that. Another script in brackets, or a custom property there, says it once more. */
function latinIn(text: string): string | undefined {
  const name = text.replace(/\s*[(（]([^()（）]*)[)）]/g, (whole, inside: string) => (isOther(inside) || inside.startsWith('--') ? '' : whole))
  return isOther(name) || !/[a-z\d]/i.test(name) ? undefined : name
}

export interface Stated {
  readonly tokens: readonly Token[]
  /** Those that have another value in a column for the dark. */
  readonly night: readonly Token[]
  /** The paths of those that have no name, or one that a foundation has no letters for. */
  readonly nameless: ReadonlySet<string>
  /** What stands where a value should, and is none. */
  readonly left: readonly (readonly [what: string, why: string])[]
}
/** What an entry says of a token. One without a name begins with the value. */
interface Said { readonly name: string | undefined; readonly type: string; readonly value: Json; readonly ends?: readonly string[] }

/** The tokens that lists and tables make, in the groups that are asked for. */
export function stated(entries: readonly Entry[], source: string, wanted: ReadonlySet<Group>): Stated {
  const known = knownIn(source, entries), all = new Map<string, Token>(), night: Token[] = [], left: (readonly [string, string])[] = [], nameless = new Set<string>()
  let rows = 0
  /** Of two with one name the second gets a number, unless it says the same. */
  const add = (group: Group, { name, type, value, ends = [] }: Said, { first, words }: Entry): Token => {
    const own = name === undefined ? undefined : latinIn(name), isRow = type === GROUPS.typography
    // The values of a row stay together also where it has no name, and a name that is lost here goes to the words.
    const stem = [group, own ?? (isRow ? `type-${++rows}` : first.text), ...ends], said = name !== undefined && isOther(name) && !words?.startsWith(name) ? name : undefined
    for (let n = 1, path = stem; ; path = [...stem, String(++n)]) {
      const key = path.join('.'), same = all.get(key)
      if (same && JSON.stringify(same.value) !== JSON.stringify(value)) continue
      const token = { path, type, around: undefined, value, note: [same?.note, [said, words].filter(Boolean).join(': ')].filter(Boolean).join(' ') || undefined, deprecated: false, beside: {} }
      all.set(key, token)
      if (own === undefined && !isRow) nameless.add(key)
      return token
    }
  }
  /** A row of a table on type, or an item that gives a font its name. */
  const typeIn = ({ heading, first, beside }: Entry): Said | undefined => {
    const isNameless = propertyOf(first) !== undefined && VALUE.test(first.text), cells = isNameless ? [first, ...beside] : beside, [face] = beside
    if (cells.some(propertyOf)) {
      const each = Map.groupBy(cells, cell => propertyOf(cell) !== FAMILY || familiesIn(cell.text).every(one => known.has(one)))
      left.push(...(each.get(false) ?? []).map(({ text }) => [text, NO_FONT] as const))
      const held = each.get(true) ?? []
      return held.length ? { name: isNameless ? undefined : first.text, type: GROUPS.typography, value: Object.fromEntries(held.map(cell => [propertyOf(cell) ?? cell.head, sole(cell.text)])) } : undefined
    }
    const isFont = face?.isCode && ON_FONTS.test(heading) && /^["'\p{L}-][^:;{}()]*$/u.test(face.text) && !familiesIn(face.text).every(one => GENERIC.has(one))
    return isFont ? { name: first.text, type: FAMILY, value: face.text, ends: ['face'] } : undefined
  }
  const motionIn = ({ first, beside }: Entry): Said | undefined => {
    const [time, curve] = [TIME, CURVE].map(kind => [...beside, first].find(cell => kind.test(sole(cell.text))))
    return time ?? curve ? { name: time === first || curve === first ? undefined : first.text, type: GROUPS.motion, value: { ...(time ? { duration: sole(time.text) } : {}), ...(curve ? { timingFunction: sole(curve.text) } : {}) } } : undefined
  }
  for (const entry of entries) {
    const group = groupOf(entry), { first, beside } = entry
    if (!group || !wanted.has(group)) continue
    if (group === 'typography' || group === 'motion') { const said = group === 'motion' ? motionIn(entry) : typeIn(entry); if (said) add(group, said, entry); continue }
    const looks = (cell: Cell) => LOOKS[group].test(sole(cell.text)), dark = beside.find(cell => DARK.test(cell.head) && looks(cell)), cells = [...beside.filter(cell => cell !== dark), first], fit = cells.filter(looks)
    const value = fit.find(cell => PX.test(sole(cell.text)) && fit.some(({ text }) => REM.test(sole(text)))) ?? fit[0]
    if (!value) {
      // Tables on depth count their levels, and a bare number is no value of one.
      const some = cells.find(cell => VALUE.test(cell.text) && (cell !== first || MEASURED.test(cell.text)))
      if (some) left.push([some === first ? first.text : `${first.text} (${some.text})`, NOT_ONE])
      continue
    }
    const token = add(group, { name: value === first ? undefined : first.text, type: GROUPS[group], value: sole(value.text) }, entry)
    if (dark) night.push({ ...token, value: sole(dark.text) })
  }
  return { tokens: [...all.values()], night, nameless, left }
}

// -- What lists and tables say of tokens that stand elsewhere. --

const valueOf = ({ value }: Token) => (typeof value === 'string' ? value.toLowerCase() : undefined)
const REFERENCES = /\{([\w-]+(?:\.[\w-]+)+)\}/g

/** Colours and lengths that have a name in the words, and are no value of a token there. */
export const besides = (entries: readonly Entry[], tokens: ReadonlyMap<string, Token>, wanted: ReadonlySet<Group>): string[] => entries.flatMap(entry => {
  const group = groupOf(entry), { first, beside } = entry
  if (!group || wanted.has(group) || group === 'typography' || group === 'motion' || VALUE.test(first.text) || [first, ...beside].some(({ text }) => text.search(REFERENCES) >= 0)) return []
  const [value] = beside.filter(({ text }) => LOOKS[group].test(sole(text))), text = value && sole(value.text)
  return text === undefined || [...tokens.values()].some(token => token.path[0] === group && valueOf(token) === text.toLowerCase()) ? [] : [`${first.text} (${text})`]
})

/** The words for each, by its path. They belong to it by a reference, by its name, or by a value that no other one has. */
export function saidOf(entries: readonly Entry[], tokens: ReadonlyMap<string, Token>): ReadonlyMap<string, string> {
  const said = new Map<string, string>(), byGroup = Map.groupBy(tokens.values(), ({ path: [group = ''] }) => group), lastOf = ({ path }: Token) => worded(path.slice(1).join('-'))
  // A row or an item of its own says more of a token than a sentence that names it.
  const isSentence = ({ first, words }: Entry) => words?.includes(first.text) ?? false
  for (const entry of [...entries.filter(one => !isSentence(one)), ...entries.filter(isSentence)]) {
    const group = groupOf(entry), { first, beside, words } = entry, texts = [first, ...beside].map(cell => cell.text), own = byGroup.get(group ?? '') ?? []
    const named = new Set(texts.flatMap(text => [...text.matchAll(REFERENCES)].flatMap(([, path = '']) => tokens.get(path) ?? []))), values = texts.map(text => sole(text).toLowerCase()).filter(text => VALUE.test(text))
    const alike = own.filter(token => values.includes(valueOf(token) ?? '')), names = [first.text, first.text.replace(/\s*[(（].*$/, '')].map(worded), called = own.filter(token => names.includes(lastOf(token)) && (!values.length || valueOf(token) === undefined || alike.includes(token)))
    const [token, more] = named.size ? named : called.length ? called : alike, key = token?.path.join('.')
    if (!token || more || key === undefined || token.path[0] !== group || said.has(key)) continue
    const title = first.text.startsWith('{') || VALUE.test(first.text) || words?.startsWith(first.text) || worded(first.text) === lastOf(token) ? undefined : first.text, whole = [title, words].filter(Boolean).join(': ')
    if (whole) said.set(key, whole)
  }
  return said
}
