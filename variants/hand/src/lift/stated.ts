// What the lists and tables of a design file say of its values. A heading tells
// which group they belong to, by the names that the format has for the groups.
import { GENERIC } from '../expression.ts'
import type { Json, Token } from './dtcg.ts'
import { worded } from './decisions.ts'
import { type Cell, type Entry, propertyOf, VALUE } from './prose.ts'
import { DARK } from './themes.ts'

/** Each with the type that the Design Tokens Format has for its values. The format of these files has no group for shadows, and many of them have a table. */
export const GROUPS = { colors: 'color', typography: 'typography', rounded: 'dimension', spacing: 'dimension', shadows: 'shadow', motion: 'transition' } as const
export type Group = keyof typeof GROUPS

/** What a heading says, in the languages that such files are written in here. The first that fits holds. */
const HEADED: readonly (readonly [Group, RegExp])[] = [
  ['colors', /\bcolou?rs?\b|palette|カラー|色|색/i], ['typography', /typograph|typeface|\bfonts?\b|\btype\b|フォント|書体|文字|글꼴|서체|타이포/i],
  ['rounded', /radius|radii|corner|rounded|\bshapes?\b|角丸|모서리/i], ['spacing', /(?<!(?:letter|line|word)[ -])\bspac(?:es?|ing)\b|余白|間隔|간격|여백/i],
  ['shadows', /shadow|elevation|\bdepth\b|影|シャドウ|그림자/i], ['motion', /\bmotion\b|animation|easing|duration|transition|モーション|모션/i],
]
const groupIn = (heading: string): Group | undefined => HEADED.find(([, words]) => words.test(heading))?.[0]
/** Sections that have several groups, each under a heading of its own. In any other one, such as on components, values are worn and not decided. */
const SEVERAL = /\blayout\b|foundation|\btokens?\b|레이아웃/i
/** A heading such as "Surfaces and type" stands over colours, too. So where its section is on something else, the values tell which of the two it is on. */
export function groupOf(entry: Entry): Group | undefined {
  const own = groupIn(entry.heading), whole = groupIn(entry.section), either = [own, whole].filter(group => group !== undefined)
  if (!whole) return SEVERAL.test(entry.section) ? own : undefined
  return [holds, mentions].flatMap(has => either.filter(group => has(group, entry)))[0] ?? either[0]
}
/** Whether the lists and tables of a section were looked at: its heading names a group, or one within it does. */
export const isLookedAt = (section: string, entries: readonly Entry[]): boolean => groupIn(section) !== undefined || entries.some(entry => entry.section === section && groupOf(entry) !== undefined)

// -- Values. --

const LENGTH = /^[-+]?(?:\d+\.?\d*|\.\d+)(?:px|rem|em|%)?$|^(?:clamp|calc|min|max)\(.*\)$/i, TIME = /^[\d.]+m?s$/i
const CURVE = /^(?:cubic-bezier|steps|linear)\(.*\)$|^(?:linear|ease(?:-in)?(?:-out)?)$/i
/** Colours and lengths that stand in a row, at least three. */
const CAST = /^(?:(?:inset|#[\da-f]{3,8}|[a-z][a-z-]*\([^()]*(?:\([^()]*\)[^()]*)*\)|[-+]?[\d.]+(?:px|rem|em)?)(?:\s*,\s*|\s+|$)){3,}$/i
const LOOKS: Readonly<Record<Exclude<Group, 'typography' | 'motion'>, RegExp>> = { colors: /^(?:#[\da-f]{3,8}|[a-z][a-z-]*\(.*\))$/i, rounded: LENGTH, spacing: LENGTH, shadows: CAST }

const MEASURED = /\d(?:px|rem|em|%)|^#|^[a-z][a-z-]*\(/i, REM = /^[~≈]?[\d.]+rem$/i, PX = /^[~≈]?[\d.]+px$/i
/** A value without what says it once more, as in 48px (3rem) and 1.5 (24px), and without its custom property. Of rem and px the px holds, since some sites have 10px to a rem. The two ends of a range are two values to CSS where a space parts them. */
export function sole(text: string): string {
  const bare = text.replace(/(?<=\S)[.。]$/, '').replace(/^--[\w-]+\s*:\s*/, ''), [, main = bare, round, wide] = /^(.*\S)(?:\s+\(([^()]*)\)|\s*（([^（）]*)）)$/.exec(bare) ?? [], [, one = '', other = ''] = /^(\S+)\s*\/\s*(\S+)$/.exec(bare) ?? [main, main, round ?? wide]
  const px = [one, other].find(part => PX.test(part)), isTwice = px !== undefined && [one, other].some(part => REM.test(part))
  return isTwice ? px.replace(/^[~≈]/, '') : main.replace(/(?<=\d[a-z%]*)\s*[–—〜～]\s*(?=\d)/gi, ' – ')
}

const FAMILY = 'fontFamily', ON_FONTS = /font|famil|typeface|書体|フォント|글꼴|서체/i
/** Whether an entry has a value of the kind that a group is made of. */
function holds(group: Group, { first, beside }: Entry): boolean {
  const cells = [first, ...beside], has = (looks: RegExp) => cells.some(({ text }) => looks.test(sole(text)))
  switch (group) {
    case 'typography': return cells.some(propertyOf)
    case 'motion': return has(TIME) || has(CURVE)
    default: return has(LOOKS[group])
  }
}
/** What a value of a group looks like among words. */
const AMONG: Readonly<Record<Group, RegExp>> = {
  colors: /#[\da-f]{3,8}\b|\b(?:rgb|hsl)a?\(/i, rounded: /\d(?:px|rem|em)\b/, spacing: /\d(?:px|rem|em)\b/, shadows: /\d(?:px|rem|em)\b|#[\da-f]{3,8}\b|\brgba?\(/i,
  typography: /^[a-z-]+\s*:\s*[-+]?[.\d]/i, motion: /[.\d]m?s\b/,
}
/** Whether an entry says such a value in any way. */
const mentions = (group: Group, { first, beside, words }: Entry): boolean => [first, ...beside].some(({ text }) => AMONG[group].test(text)) || AMONG[group].test(words ?? '')
const familiesIn = (text: string) => text.split(',').map(one => one.replace(/["'`]/g, '').trim().toLowerCase()).filter(Boolean)
/** A custom property or a file is no name of a font. */
const isFile = (text: string) => /^--|\/|\.(?:woff2?|[to]tf|eot)\b/i.test(text)
/** All that a file surely has for names of fonts: what it writes as code, declares, or begins an item with where it is about fonts. */
const knownIn = (source: string, entries: readonly Entry[]) => new Set([
  ...GENERIC, ...[...source.matchAll(/`([^`\n]+)`|font-family:\s*([^;}\n`]+)/g)].flatMap(([, code = '', declared = '']) => familiesIn(`${code},${declared}`)),
  ...entries.flatMap(({ heading, first }) => (ON_FONTS.test(heading) ? familiesIn(first.text) : [])),
])
const NO_FONT = 'nothing else in this file says that these are names of fonts', NO_UNIT = 'a size needs a unit'
const TALLEST = 10, TOO_TALL = 'a line height without a unit counts in letters, and these are too large for that'
const SECOND = 'another column is for the same, and the first with a value holds'
/** Why an entry with a value in it gives no token. */
const notOne = (kind: string) => `what is said of them is not one ${kind} by itself`
const WHY: Readonly<Record<Group, string>> = {
  colors: notOne('colour'), rounded: notOne('length'), spacing: notOne('length'), shadows: notOne('shadow'),
  typography: 'on type only tables with columns such as Size and Weight are read', motion: 'they are neither a duration nor a curve by themselves',
}
/** What has a value there that is not taken, by the name that its author gave it. */
function untaken(group: Group, { first, beside, words, isSentence }: Entry): readonly [what: string, why: string] | undefined {
  if (isSentence) return undefined
  // Tables on depth count their levels. A bare number there is no value, and no name without its head.
  const name = /^\d+$/.test(first.text) ? `${first.head} ${first.text}`.trim() : first.text, cell = [...beside, first].find(cell => VALUE.test(cell.text) && (cell !== first || MEASURED.test(cell.text))) ?? beside.find(({ text }) => AMONG[group].test(text))
  if (cell) return [cell === first ? name : `${name} (${cell.text})`, WHY[group]]
  return words && AMONG[group].test(words) ? [name, WHY[group]] : undefined
}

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
  const leave = (group: Group, entry: Entry) => { const what = untaken(group, entry); if (what) left.push(what) }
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
  /** Why the cell of a column is no value for it, where it is none. */
  const unfit = (cell: Cell): string | undefined => {
    const text = sole(cell.text)
    switch (propertyOf(cell)) {
      case 'fontFamily': return !isFile(text) && familiesIn(text).every(one => known.has(one)) ? undefined : NO_FONT
      case 'fontSize': return /[a-z%)]$/i.test(text) ? undefined : NO_UNIT
      case 'lineHeight': return Number(text) > TALLEST ? TOO_TALL : undefined
      case 'fontWeight': case 'letterSpacing': case undefined: return undefined
    }
  }
  /** A row of a table on type, or an item that gives a font its name. */
  const typeIn = (entry: Entry): Said | undefined => {
    const { heading, first, beside } = entry, is = propertyOf(first), [face] = beside
    // A size such as 64 beside another one of 64px is a name.
    const isNameless = is !== undefined && VALUE.test(first.text) && !(unfit(first) && beside.some(cell => propertyOf(cell) === is && !unfit(cell))), cells = isNameless ? [first, ...beside] : beside
    if (cells.some(propertyOf)) {
      const value: Record<string, string> = {}
      for (const [property, all] of Map.groupBy(cells, propertyOf)) {
        const held = all.find(cell => !unfit(cell))
        for (const cell of all) {
          if (property === undefined) value[cell.head] = cell.text
          else if (cell === held) value[property] = sole(cell.text)
          else left.push([property === FAMILY || cell === first ? cell.text : `${first.text} (${cell.text})`, unfit(cell) ?? SECOND])
        }
      }
      return Object.keys(value).length ? { name: isNameless ? undefined : first.text, type: GROUPS.typography, value } : undefined
    }
    const isFont = face?.isCode && ON_FONTS.test(heading) && !isFile(face.text) && /^["'\p{L}-][^:;{}()]*$/u.test(face.text) && !familiesIn(face.text).every(one => GENERIC.has(one))
    if (!isFont) leave('typography', entry)
    return isFont ? { name: first.text, type: FAMILY, value: face.text, ends: ['face'] } : undefined
  }
  const motionIn = (entry: Entry): Said | undefined => {
    const { first, beside } = entry, [time, curve] = [TIME, CURVE].map(kind => [...beside, first].find(cell => kind.test(sole(cell.text))))
    if (!time && !curve) leave('motion', entry)
    return time ?? curve ? { name: time === first || curve === first ? undefined : first.text, type: GROUPS.motion, value: { ...(time ? { duration: sole(time.text) } : {}), ...(curve ? { timingFunction: sole(curve.text) } : {}) } } : undefined
  }
  for (const entry of entries) {
    const group = groupOf(entry), { first, beside } = entry
    if (!group || !wanted.has(group)) continue
    if (group === 'typography' || group === 'motion') {
      const said = group === 'motion' ? motionIn(entry) : typeIn(entry)
      if (said) add(group, said, entry)
      continue
    }
    const looks = (cell: Cell) => LOOKS[group].test(sole(cell.text)), dark = beside.find(cell => DARK.test(cell.head) && looks(cell)), cells = [...beside.filter(cell => cell !== dark), first], fit = cells.filter(looks)
    const value = fit.find(cell => PX.test(sole(cell.text)) && fit.some(({ text }) => REM.test(sole(text)))) ?? fit[0]
    if (!value) { leave(group, entry); continue }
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
  const found: { readonly key: string; readonly whole: string; readonly far: number }[] = [], byGroup = Map.groupBy(tokens.values(), ({ path: [group = ''] }) => group), lastOf = ({ path }: Token) => worded(path.slice(1).join('-'))
  for (const entry of entries) {
    const group = groupOf(entry), { first, beside, words, isSentence } = entry, texts = [first, ...beside].map(cell => cell.text), own = byGroup.get(group ?? '') ?? []
    const named = new Set(texts.flatMap(text => [...text.matchAll(REFERENCES)].flatMap(([, path = '']) => tokens.get(path) ?? []))), values = texts.map(text => sole(text).toLowerCase()).filter(text => VALUE.test(text))
    const alike = own.filter(token => values.includes(valueOf(token) ?? '')), names = [first.text, first.text.replace(/\s*[(（].*$/, '')].map(worded), called = own.filter(token => names.includes(lastOf(token)) && (!values.length || valueOf(token) === undefined || alike.includes(token)))
    const isByName = named.size > 0 || called.length > 0, [token, more] = named.size ? named : isByName ? called : alike
    if (!token || more || token.path[0] !== group) continue
    const title = first.text.startsWith('{') || VALUE.test(first.text) || words?.startsWith(first.text) || worded(first.text) === lastOf(token) ? undefined : first.text, whole = [title, words].filter(Boolean).join(': ')
    // A row or an item of its own says more of a token than a sentence that names it, and one that has its name more than one with the same value.
    if (whole) found.push({ key: token.path.join('.'), whole, far: (isSentence ? 2 : 0) + (isByName ? 0 : 1) })
  }
  // The nearest one holds, and of several the first. A map keeps the last that it is given.
  return new Map(found.toSorted((a, b) => a.far - b.far).toReversed().map(({ key, whole }) => [key, whole]))
}
