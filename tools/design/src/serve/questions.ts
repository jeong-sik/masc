// Questions as they arrive, read into types that cannot be wrong. What does
// not fit is told with its place, such as `draft.parts[2].text`.
import { isAbsolute } from 'node:path'
import { NAME, VERSION } from '../carry/carry.ts'
import { FACETS, type Sort } from '../foundation.ts'
import type {
  Ask, Beside, Carry, Case, CustomFont, Differ, Draft, DrawDraft, EditSheet, Extent, FetchFonts, Foundation, Given, Hello, Lift, Line, Look, Picture, Piece, Place, Question,
  Measured, Named, ReadChanges, ReadElement, ReadFoundation, ReadFrames, SheetEdit, Sides, State, Stress, Try, Widths,
} from '../protocol.ts'
import { isSha } from '../store.ts'
import { refuse } from './refused.ts'

type Read<T> = (value: unknown, at: string) => T
interface Maybe<T> { readonly maybe: Read<T> }

const wrong = (at: string, why: string): never => refuse('bad_question', `${at} ${why}`)

const text: Read<string> = (value, at) => (typeof value === 'string' ? value : wrong(at, 'has to be a text'))
const flag: Read<boolean> = (value, at) => (typeof value === 'boolean' ? value : wrong(at, 'has to be true or false'))
const such = (is: (text: string) => boolean, what: string): Read<string> => (value, at) => (is(text(value, at)) ? text(value, at) : wrong(at, `has to be ${what}`))
/** A name that a person or a Keeper wrote. */
const written = (pattern: RegExp, how: string): Read<string> => (value, at) => (pattern.test(text(value, at)) ? text(value, at) : refuse('unreadable', `"${text(value, at)}" ${how}`))
const whole = (least: number): Read<number> => (value, at) => (typeof value === 'number' && Number.isSafeInteger(value) && value >= least ? value : wrong(at, `has to be a whole number from ${least}`))
const between = (least: number, most: number): Read<number> => (value, at) => (typeof value === 'number' && value >= least && value <= most ? value : wrong(at, `has to be a number from ${least} to ${most}`))
const one = <T extends string | number>(...all: readonly T[]): Read<T> => (value, at) => all.find(a => a === value) ?? wrong(at, `has to be ${all.map(a => JSON.stringify(a)).join(' or ')}`)
const list = <T>(each: Read<T>, least = 0, most = Infinity): Read<readonly T[]> => (value, at) =>
  !Array.isArray(value) ? wrong(at, 'has to be a list') : value.length < least ? wrong(at, `is empty`) : value.length > most ? wrong(at, `has more than ${most}`) : value.map((v, i) => each(v, `${at}[${i}]`))
const distinct = <T extends { readonly name: string }>(all: Read<readonly T[]>): Read<readonly T[]> => (value, at) => {
  const read = all(value, at), twice = read.find(({ name }, i) => read.findIndex(r => r.name === name) < i)
  return twice ? wrong(at, `has "${twice.name}" twice`) : read
}
const maybe = <T>(read: Read<T>): Maybe<T> => ({ maybe: read })
const has = (value: unknown, name: string): boolean => typeof value === 'object' && value !== null && name in value

type Fields<T> = { readonly [K in keyof T]-?: object extends Pick<T, K> ? Maybe<Exclude<T[K], undefined>> : Read<T[K]> }
/** Has these fields and no others: a field that nobody reads would be passed over in silence. */
const record = <T extends object>(fields: Fields<T>): Read<T> => (value, at) => {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return wrong(at, 'has to be an object')
  const given = new Map(Object.entries(value)), odd = [...given.keys()].find(name => !Object.hasOwn(fields, name))
  if (odd !== undefined) return wrong(at, `has a field "${odd}" that this program does not know`)
  return Object.fromEntries(Object.entries<Read<unknown> | Maybe<unknown>>(fields).flatMap(([name, field]) => {
    if (typeof field === 'function') return [[name, given.has(name) ? field(given.get(name), `${at}.${name}`) : wrong(at, `has no "${name}"`)]]
    return given.has(name) ? [[name, field.maybe(given.get(name), `${at}.${name}`)]] : []
  })) as T
}

const SORTS: readonly Sort[] = ['top', ...FACETS, 'keep', ...FACETS.map(facet => `keep ${facet}` as const)]
const sort = one(...SORTS)
const sha = such(isSha, 'the SHA-256 of some bytes, in 64 small hex digits')
const path = such(isAbsolute, 'a whole path')
// It stands in the first tag of the page.
const lang = written(/^[a-z]{2,3}(-[a-z\d]{2,8})*$/i, 'is not a language; write it as "ko" or "en-GB"')

const line = record<Line>({ key: text, sort, needs: list(text), text, wrong: maybe(text) })
const foundation = record<Foundation>({ name: text, about: maybe(text), lines: list(line) })
const piece = record<Piece>({ name: written(/^[a-z][a-z\d]*(-[a-z\d]+)+$/, 'is not the name of a part; write small letters with a hyphen in between, such as bread-day'), text: sha })
const picture = record<Picture>({
  name: written(/^[\w-][\w./-]*$/, 'is not the name of a picture; write letters from a to z, digits, dots and hyphens, such as loaf.webp'),
  type: such(t => /^image\/[\w.+-]+$/.test(t), 'the type of a picture, such as image/webp'), bytes: sha,
})
const RESERVED_FAMILIES = new Set([
  'serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'system-ui', 'ui-serif', 'ui-sans-serif',
  'ui-monospace', 'ui-rounded', 'emoji', 'math', 'fangsong', 'inherit', 'initial', 'unset', 'revert',
  'revert-layer', 'default',
])
const isSafeFontFamily = (value: string): boolean =>
  value.length >= 1 && value.length <= 80 && /^[A-Za-z0-9](?:[A-Za-z0-9 _-]*[A-Za-z0-9])?$/.test(value)
  && !RESERVED_FAMILIES.has(value.toLowerCase())
const isFontWeight = (value: string): boolean => {
  const parts = value.split(' ')
  if (parts.length !== 1 && parts.length !== 2) return false
  const nums = parts.map(p => (/^[1-9]\d{0,3}$/.test(p) ? Number(p) : NaN))
  if (nums.some(n => !Number.isSafeInteger(n) || n < 1 || n > 1000)) return false
  return nums.length === 1 || nums[0]! <= nums[1]!
}
const MOST_FONTS = 16
const customFont = record<CustomFont>({
  family: such(isSafeFontFamily, 'a safe CSS font family name such as Pretendard'),
  type: one('font/woff2', 'font/ttf', 'font/otf'),
  bytes: sha,
  weight: maybe(such(isFontWeight, 'a font weight from 1 to 1000 or an ascending range such as 100 900')),
  italic: maybe(flag),
})
const distinctFonts = (all: Read<readonly CustomFont[]>): Read<readonly CustomFont[]> => (value, at) => {
  const read = all(value, at)
  const key = (f: CustomFont) => `${f.family.toLowerCase()}|${f.weight ?? ''}|${Boolean(f.italic)}`
  const twice = read.find((f, i) => read.findIndex(r => key(r) === key(f)) < i)
  return twice ? wrong(at, `has font face "${twice.family}" twice`) : read
}
const draft = record<Draft>({
  lang, foundation: maybe(foundation), order: list(text), sheet: sha,
  parts: distinct(list(piece)), pictures: distinct(list(picture)),
  fonts: maybe(distinctFonts(list(customFont, 0, MOST_FONTS))),
})

/** Nothing on a page is larger, and Chromium takes no larger number. */
const MOST_PX = 100_000
const where = one('before', 'after', 'first', 'last')
const swap = record<Extract<SheetEdit, { old: string }>>({ in: maybe(text), old: text, new: text })
const put = record<Extract<SheetEdit, { put: string }>>({ put: text, where, of: text })
const move = record<Extract<SheetEdit, { move: string }>>({ move: text, where, of: text })
const remove = record<Extract<SheetEdit, { remove: string }>>({ remove: text })

const px = between(0, MOST_PX), extent: Read<Extent> = (value, at) => (typeof value === 'number' ? px : one('hug', 'fill'))(value, at)
const sides: Read<Sides> = (value, at) => {
  const [top, right, bottom, left, ...more] = list(px)(value, at)
  return top !== undefined && right !== undefined && bottom !== undefined && left !== undefined && !more.length ? [top, right, bottom, left] : wrong(at, 'has to be four numbers: top, right, bottom and left')
}
const some = <T extends object>(read: Read<T>): Read<T> => (value, at) => { const found = read(value, at); return Object.keys(found).length ? found : wrong(at, 'is empty') }
const given = some(record<Given>({
  moved: maybe(record<NonNullable<Given['moved']>>({ x: between(-MOST_PX, MOST_PX), y: between(-MOST_PX, MOST_PX) })),
  width: maybe(extent), height: maybe(extent), pads: maybe(sides), gap: maybe(px), radius: maybe(px), opacity: maybe(between(0, 1)),
  ground: maybe(text), ink: maybe(text), size: maybe((value, at) => (typeof value === 'string' ? value : between(1, MOST_PX)(value, at))),
  weight: maybe(between(1, 1000)), lead: maybe(between(0, 10)), tracking: maybe(between(-1, 10)), align: maybe(one('start', 'center', 'end')),
}))
const always: Read<true> = (value, at) => value === true || wrong(at, 'has to be true, or not there')
const give = record<Extract<SheetEdit, { give: Given }>>({ give: given, of: text, every: maybe(always), only: maybe(some(record<Widths>({ from: maybe(px), below: maybe(px) }))) })
const edit: Read<SheetEdit> = (value, at) => (has(value, 'put') ? put : has(value, 'move') ? move : has(value, 'remove') ? remove : has(value, 'give') ? give : swap)(value, at)
const edits = list(edit)
export const readEdits = (value: unknown): readonly SheetEdit[] => edits(value, 'edits')
const pair: Read<readonly [string, string]> = (value, at) => {
  const [before, after, ...more] = list(text)(value, at)
  return before !== undefined && after !== undefined && !more.length ? [before, after] : wrong(at, 'has to be two marks, before and after')
}

const state = one('hover', 'focus', 'pressed', 'open', 'checked', 'disabled', 'wrong')
export const readState = (value: unknown): State => state(value, 'state')
const stress = one('long', 'short', 'empty', 'many', 'large')
export const readStress = (value: unknown): Stress => stress(value, 'stress')
/** Of more than these a picture shows too little. */
const MOST_MOMENTS = 12
const moments = list(whole(0), 1, MOST_MOMENTS)
export const readMoments = (value: unknown): readonly number[] => moments(value, 'moments')
const inState = record<Extract<Case, { readonly state: State }>>({ state, at: maybe(text) })
const withOther = record<Extract<Case, { readonly stress: Stress }>>({ stress, at: maybe(text) })
const oneCase: Read<Case> = (value, at) => {
  const other = has(value, 'stress')
  return has(value, 'state') === other ? wrong(at, 'has to have a "state" or a "stress", and not both') : (other ? withOther : inState)(value, at)
}
/** The page at rest stands beside them, and of more pages than these a picture shows too little. */
const MOST_CASES = 6
const cases = list(oneCase, 1, MOST_CASES)
export const readCases = (value: unknown): readonly Case[] => cases(value, 'cases')

const questions: { readonly [A in Ask]: Read<Extract<Question, { readonly ask: A }>> } = {
  hello: record<Hello>({ ask: one('hello'), protocol: whole(0), kept: path, drawn: path, fonts: path, browser: maybe(path) }),
  read: record<ReadFoundation>({ ask: one('read'), text }),
  changes: record<ReadChanges>({ ask: one('changes'), text, known: list(record<ReadChanges['known'][number]>({ key: text, sort })) }),
  frames: record<ReadFrames>({ ask: one('frames'), frames: list(text, 1) }),
  element: record<ReadElement>({ ask: one('element'), sheet: sha, parts: distinct(list(piece)), mark: text }),
  edit: record<EditSheet>({
    ask: one('edit'), sheet: sha, parts: distinct(list(piece)), edits, decided: maybe(record<NonNullable<EditSheet['decided']>>({ foundation, order: list(text) })), facts: maybe(sha),
  }),
  try: record<Try>({ ask: one('try'), draft, frame: text, facts: sha, edits }),
  fonts: record<FetchFonts>({ ask: one('fonts'), draft }),
  draw: record<DrawDraft>({ ask: one('draw'), draft, frames: list(text, 1), brief: text }),
  differ: record<Differ>({ ask: one('differ'), before: list(sha, 1), after: list(sha, 1), marks: maybe(list(pair)) }),
  place: record<Place>({ ask: one('place'), facts: sha, x: whole(0), y: whole(0) }),
  named: record<Named>({ ask: one('named'), facts: sha, mark: text }),
  measured: record<Measured>({ ask: one('measured'), facts: sha }),
  look: record<Look>({
    ask: one('look'), draft, frame: text, at: maybe(text), scale: one(1, 2),
    state: maybe(state), stress: maybe(stress), moments: maybe(moments), cases: maybe(cases),
  }),
  beside: record<Beside>({ ask: one('beside'), cells: list(record<Beside['cells'][number]>({ label: text, picture: sha, width: whole(1), height: whole(1) }), 1) }),
  carry: record<Carry>({
    ask: one('carry'), draft, page: sha, pictures: list(record<Carry['pictures'][number]>({ frame: text, picture: sha })), story: list(text),
    // They name files.
    name: such(t => NAME.test(t), 'a name such as slow-bread'), version: such(t => VERSION.test(t), 'a version such as 1.0.0'),
  }),
  lift: record<Lift>({ ask: one('lift'), from: one('page', 'css', 'tokens', 'tailwind', 'design.md', 'picture'), bytes: sha, name: such(t => NAME.test(t), 'a name such as slow-bread'), lang }),
}
const isAsk = (word: unknown): word is Ask => typeof word === 'string' && Object.hasOwn(questions, word)

/** What a line is answered under when it has no id that can be read. */
const NOBODY = 0

/** One line of the input. A line without a number of its own is answered under 0. */
export function readLine(line: string): { readonly id: number; readonly question: () => Question } {
  let value: unknown
  try { value = JSON.parse(line) }
  catch (problem) { return { id: NOBODY, question: () => refuse('bad_question', `a line of the input is not JSON: ${problem instanceof Error ? problem.message : String(problem)}`) } }
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return { id: NOBODY, question: () => refuse('bad_question', 'a question has to be an object') }
  const { id, ...fields } = value as Record<string, unknown>
  if (typeof id !== 'number' || !Number.isSafeInteger(id)) return { id: NOBODY, question: () => refuse('bad_question', 'a question has to have an "id" that is a whole number') }
  const { ask } = fields
  return { id, question: () => (isAsk(ask) ? questions[ask](fields, ask) : refuse('bad_question', `"ask" has to be one of ${Object.keys(questions).join(', ')}`)) }
}
