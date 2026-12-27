// Shapes that come by themselves when a model draws. None is wrong by itself.
// They are told as facts, each beside how many pages have it that models drew
// and that people made, so that an author sees which ones nobody chose. A list
// of what is forbidden would only move the habit on: of 32 pages that were asked
// to be distinctive 13 have something set at a tilt, and of 32 others none.
import table from '../data/usual.json' with { type: 'json' }
import { type Colour, fromHex } from './colour.ts'
import type { Frame, Seen } from './eyes/look.ts'
import { families } from './faces.ts'
import { few } from './few.ts'
import { nameOf } from './frames.ts'

type Facts = Seen['facts']
type Line = Facts['lines'][number]
type Box = Facts['boxes'][number]
export type Looked = Pick<Seen, 'frame' | 'whole' | 'facts' | 'palette' | 'worn'>

export interface Habit {
  readonly key: string
  /** Reads after "it has". */
  readonly say: string
  /** The name that decides it. A reason that is given there says that it was chosen. */
  readonly by?: string
  /** The marks of what has it, where that is not the whole page. */
  readonly at?: string
}

interface Page {
  readonly width: number
  /** The end of what is seen before anything is scrolled. */
  readonly fold: number
  readonly whole: Seen['whole']
  readonly ground: Colour
  readonly accent: Colour | undefined
  readonly lines: readonly Line[]
  readonly boxes: readonly Box[]
  readonly figures: Facts['figures']
  /** The size that most of its letters have. */
  readonly body: number
  /** The lines of the largest words before the fold, the faces that their styles ask for, and what bounds them. */
  readonly title: { readonly lines: readonly Line[]; readonly faces: string; readonly left: number; readonly top: number; readonly right: number; readonly bottom: number } | undefined
  /** What the styles of each element come to, and of what they draw beside it, without what every element begins with. */
  readonly styles: readonly { readonly at: string; readonly style: Readonly<Record<string, string>> }[]
}

const COLOURED = 0.08, ACCENT_AREA = 0.2, DARK = 0.35, LIGHT = 0.6
const between = (n: number, least: number, most: number) => n >= least && n <= most
const colourOf = (hex: string): Colour => fromHex(hex) ?? { l: 0, c: 0, h: 0, a: 0 }

function mostOf<K>(pairs: Iterable<readonly [K, number]>): K | undefined {
  const sums = new Map<K, number>()
  for (const [key, weight] of pairs) sums.set(key, (sums.get(key) ?? 0) + weight)
  return [...sums].reduce<readonly [K, number] | undefined>((most, one) => (!most || one[1] > most[1] ? one : most), undefined)?.[0]
}

function pageOf({ frame, whole, facts, palette, worn }: Looked): Page {
  const lines = facts.lines.filter(l => !l.drawn && l.w > 0), boxes = facts.boxes.filter(b => !b.inline), fold = Math.min(frame.height, whole.height), all = whole.width * whole.height
  const first = lines.filter(l => l.y < fold), largest = first.reduce<Line | undefined>((most, l) => (!most || l.size > most.size ? l : most), undefined)
  const words = largest ? first.filter(l => l.block === largest.block) : [], at = largest && facts.blocks[largest.block]?.at
  const coloured = [...lines.map(l => [l.colour, l.w * l.h] as const), ...boxes.flatMap(b => (b.fill && b.w * b.h <= all * ACCENT_AREA ? [[b.fill, b.w * b.h] as const] : []))]
  const accent = mostOf(coloured.filter(([hex]) => colourOf(hex).c >= COLOURED))
  return {
    width: whole.width, fold, whole, lines, boxes, figures: facts.figures, body: mostOf(lines.map(l => [l.size, l.chars] as const)) ?? 0,
    ground: palette[0]?.colour ?? colourOf(facts.page), accent: accent === undefined ? undefined : colourOf(accent),
    title: words.length ? { lines: words, faces: worn.dresses[worn.looks[at ?? '']?.dress ?? -1]?.style['font-family'] ?? words[0]!.family, left: Math.min(...words.map(l => l.x)), top: Math.min(...words.map(l => l.ink.y)), right: Math.max(...words.map(l => l.x + l.w)), bottom: Math.max(...words.map(l => l.y + l.h)) } : undefined,
    styles: Object.entries(worn.looks).flatMap(([at, { dress }]) => { const { style, before = {}, after = {} } = worn.dresses[dress]!; return [style, before, after].map(style => ({ at, style })) }),
  }
}

// Families that no table names, since a machine brings them. A list of faces ends with what stands in for all of them.
const OWN_SERIF = /^(serif|ui-serif|times|times new roman|georgia|cambria|iowan old style|palatino( linotype)?|baskerville|hoefler text|didot|bodoni 72|charter|applemyungjo|batang|바탕|궁서|gungsuh)$/i
const inSerif = (faces: string, { family }: Line) => (families.get(family.toLowerCase())?.category ?? (OWN_SERIF.test(family) || /,\s*(ui-)?serif$/.test(faces) ? 'serif' : undefined)) === 'serif'

const FEWEST = 3, NEAR = 6
/** The first marks of what was found, or none where less of it is there. */
const where = (marks: readonly string[], least = 1): string | false => marks.length >= least && few([...new Set(marks)])
const markOf = ({ at }: { readonly at: string }) => at
/** Three or more of them that stand beside each other at one height. */
const inARow = <T extends { readonly y: number; readonly h: number }>(all: readonly T[], alike: (row: readonly T[]) => boolean = () => true): readonly T[] =>
  [...Map.groupBy(all, one => Math.round((one.y + one.h / 2) / NEAR)).values()].find(row => row.length >= FEWEST && alike(row)) ?? []
const isCard = (b: Box) => b.w >= 100 && b.h >= 48 && (b.fill !== null || b.shadow || b.border.filter(Boolean).length >= FEWEST)
const isRound = (b: Box) => b.radius >= b.h / 2 - 1 && b.w > b.h * 1.4 && b.h >= 16 && b.h <= 72 && (b.fill !== null || b.border.every(Boolean))
const isNumber = (l: Line) => { const written = l.text.replace(/\s/g, ''); return /\d/.test(written) && (written.match(/[\d.,:%+−$₩€£-]/g) ?? []).length * 2 >= written.length }

const EYEBROW_CHARS = 48, LABEL = 15
/** The words of one line that stands right over the title, and are small. */
function eyebrow({ title, lines, body }: Page): string | false {
  if (!title) return false
  const middle = (title.left + title.right) / 2, small = lines.filter(l => l.block !== title.lines[0]!.block && l.size <= Math.max(body, LABEL) && l.y + l.h <= title.top + 4 && title.top - l.y - l.h < l.size * 3 + 12)
  const over = small.filter(l => Math.abs(l.x - title.left) < NEAR || Math.abs(l.x + l.w / 2 - middle) < NEAR)
  return over.length > 0 && small.every(l => Math.abs(l.y - over[0]!.y) < NEAR) && small.reduce((n, l) => n + l.chars, 0) <= EYEBROW_CHARS && `${where(over.map(markOf))} above ${title.lines[0]!.at}`
}

/** How far a style turns what it is on, in degrees. */
function turnOf({ transform = '1, 0', rotate = '0deg' }: Readonly<Record<string, string>>): number {
  const [a = 1, b = 0] = transform.split(', ').map(Number)
  return Math.abs((Math.atan2(b, a) * 180) / Math.PI + parseFloat(rotate))
}

/** A picture of some size that stands beside the title, to its right. */
function pictureAtRight({ title, figures, width, fold }: Page): string | false {
  const LEAST = 0.06
  return title !== undefined && title.left < width * 0.4 && where(figures.filter(f => f.x >= title.right - NEAR && f.y < Math.min(fold, title.bottom) && f.y + f.h > title.top && f.w * f.h >= width * fold * LEAST).map(markOf))
}

/** Each with whether a page has it, or where. */
const HABITS: readonly (Omit<Habit, 'at'> & { readonly in: (page: Page) => boolean | string })[] = [
  { key: 'cream', say: 'a cream ground', by: 'paper', in: ({ ground: { l, c, h } }) => l >= 0.92 && between(c, 0.006, 0.03) && between(h, 75, 105) },
  { key: 'white', say: 'a white ground', by: 'paper', in: ({ ground: { l, c } }) => l >= 0.965 && c < 0.004 },
  { key: 'dark', say: 'a dark ground', by: 'paper', in: ({ ground }) => ground.l <= DARK },
  { key: 'terracotta', say: 'terracotta as the accent', by: 'accent', in: ({ accent }) => accent !== undefined && between(accent.h, 36, 62) && between(accent.l, 0.42, 0.68) },
  { key: 'blue', say: 'blue as the accent', by: 'accent', in: ({ accent }) => accent !== undefined && between(accent.h, 235, 275) },
  { key: 'violet', say: 'violet as the accent', by: 'accent', in: ({ accent }) => accent !== undefined && between(accent.h, 275.1, 320) },
  { key: 'green', say: 'a deep green as the accent', by: 'accent', in: ({ accent }) => accent !== undefined && between(accent.h, 135, 195) && accent.l < 0.6 },
  { key: 'serif', say: 'the largest words in a serif', by: 'title.face', in: ({ title }) => title !== undefined && inSerif(title.faces, title.lines[0]!) && title.lines[0]!.at },
  { key: 'eyebrow', say: 'a small line right above the title', in: eyebrow },
  { key: 'word', say: 'some words of the title in the accent colour', in: ({ title }) => title !== undefined && new Set(title.lines.map(l => l.colour)).size > 1 && where(title.lines.filter(l => colourOf(l.colour).c >= COLOURED).map(l => l.by)) },
  { key: 'split', say: 'the title at the left and a picture at its right', in: pictureAtRight },
  { key: 'cards', say: 'three or more equal boxes in a row', in: ({ boxes }) => where(inARow(boxes.filter(isCard), row => Math.max(...row.map(b => b.w)) - Math.min(...row.map(b => b.w)) < NEAR && Math.max(...row.map(b => b.h)) - Math.min(...row.map(b => b.h)) < NEAR).map(markOf)) },
  { key: 'round', say: 'three or more boxes with rounded corners', in: ({ boxes }) => where(boxes.filter(b => isCard(b) && between(b.radius, 6, 32)).map(markOf), FEWEST) },
  { key: 'stats', say: 'three or more large numbers in a row', in: ({ lines, body }) => where(inARow(lines.filter(l => l.size >= body * 1.4 && isNumber(l))).map(markOf)) },
  { key: 'counted', say: 'sections numbered 01, 02, 03', in: ({ lines }) => where(['01', '02', '03'].flatMap(n => lines.find(l => new RegExp(`^(?:no\\.?\\s*)?${n}(?:$|[.)/]?\\s)`, 'i').test(l.text.trim()))?.at ?? []), FEWEST) },
  { key: 'band', say: 'a dark band across a light page', in: ({ ground, boxes, width, whole }) => ground.l > LIGHT && where(boxes.filter(b => b.fill !== null && colourOf(b.fill).l < DARK && b.w >= width * 0.6 && between(b.h, 60, whole.height * 0.7)).map(markOf)) },
  { key: 'pills', say: 'two or more pills', in: ({ boxes }) => where(boxes.filter(isRound).map(markOf), 2) },
  { key: 'stripe', say: 'a stripe at the left of a box', in: ({ boxes }) => where(boxes.filter(({ border: [top, right, bottom, left], h }) => between(left, 2, 10) && !top && !right && !bottom && h >= 24).map(markOf)) },
  { key: 'capitals', say: 'labels in small capitals set wide', in: ({ lines }) => where(lines.filter(l => l.upper && l.track > 0.02 && l.size <= LABEL).map(markOf), FEWEST) },
  { key: 'dashed', say: 'dashed lines', in: ({ styles }) => where(styles.filter(({ style }) => Object.entries(style).some(([property, value]) => property.startsWith('border') && /\bdashed\b/.test(value))).map(markOf)) },
  { key: 'tilted', say: 'something set at a slight tilt', in: ({ styles }) => where(styles.filter(({ style }) => between(turnOf(style), 0.5, 15)).map(markOf)) },
  { key: 'emoji', say: 'emoji in place of drawings', in: ({ lines }) => where(lines.filter(l => /\p{Emoji_Presentation}/u.test(l.text)).map(markOf)) },
]

export function habitsOf(seen: Looked): Habit[] {
  const page = pageOf(seen)
  return HABITS.flatMap(({ in: has, ...habit }) => { const found = has(page); return typeof found === 'string' ? [{ ...habit, at: found }] : found ? [habit] : [] })
}

export interface Usual {
  /** What each page has that models drew, at the width of a phone and of a desk. */
  readonly models: { readonly narrow: readonly (readonly string[])[]; readonly wide: readonly (readonly string[])[] }
  /** How many pages that people made have each, at the same widths. What was not read in them is not here. */
  readonly people: { readonly of: number; readonly narrow: Readonly<Record<string, number>>; readonly wide: Readonly<Record<string, number>> }
}
const usual: Usual = table

export interface Shared {
  /** Each with how many pages have it: those that models drew, and those that people made. */
  readonly habits: readonly (Habit & { readonly models: number; readonly people: number })[]
  /** How many that models drew have every one of these. */
  readonly together: number
  readonly of: { readonly models: number; readonly people: number }
  /** The size at which it has them. */
  readonly frame: string
}

const NARROW = 700, OFTEN = 5, MORE = 2
/** Those that a page of five has when a model draws it, and at least twice as many as when people make it: cards in a row are as usual in both. What the author gave a reason for was chosen, and is left out. */
export function usualOf(habits: readonly Habit[], frame: Frame, chosen: (name: string) => boolean, { models, people }: Usual = usual): Shared | undefined {
  const at = frame.width < NARROW ? 'narrow' : 'wide', rows = models[at], having = (...keys: string[]) => rows.filter(row => keys.every(key => row.includes(key))).length
  const found = habits.flatMap(habit => {
    const times = having(habit.key), own = people[at][habit.key]
    if (own === undefined || (habit.by !== undefined && chosen(habit.by))) return []
    return times > 0 && times * OFTEN >= rows.length && times * people.of >= MORE * own * rows.length ? [{ ...habit, models: times, people: own }] : []
  }).sort((a, b) => b.models - a.models)
  return found.length ? { habits: found, together: having(...found.map(h => h.key)), of: { models: rows.length, people: people.of }, frame: nameOf(frame) } : undefined
}

export const sayUsual = ({ habits, together, of, frame }: Shared): string =>
  `what it shares with many pages, at ${frame}: ${habits.map(({ say, at, models, people }, i) => `${say} (${at === undefined ? '' : `${at}; `}${i ? `${models} and ${people}` : `${models} of ${of.models} that models drew, ${people} of ${of.people} that people made`})`).join(', ')}${habits.length > 1 ? `; ${together} of the ${of.models} have all of this` : ''}`
