// What a page can have without anybody having chosen it: a model draws such
// things by itself, whatever it is asked for. None is wrong. How many pages have
// each, of those that models drew and of those that people made, stands in
// data/usual.json. A list of what is forbidden would only move the habit on: of
// 32 pages that were asked not to look as if AI had made them 13 have something
// set at a tilt, and of the 32 others none.
import { type Colour, fromHex } from './colour.ts'
import type { Seen } from './eyes/look.ts'
import { families } from './faces.ts'
import { few } from './few.ts'

/** Another one as soon as something here is read otherwise than before. The pages that were counted have to be read again then. */
export const READING = '1'

type Facts = Seen['facts']
type Line = Facts['lines'][number]
type Box = Facts['boxes'][number]
export type Looked = Pick<Seen, 'frame' | 'whole' | 'facts' | 'palette' | 'worn'>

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

const FEWEST = 3, NEAR = 6, EYEBROW_CHARS = 48, LABEL = 15, STRIPED = 24, LARGER = 1.15
/** The first marks of what was found, or none where less of it is there. */
const where = (marks: readonly string[], least = 1): string | false => marks.length >= least && few([...new Set(marks)])
const markOf = ({ at }: { readonly at: string }) => at
/** Three or more of them that stand beside each other at one height. */
const inARow = <T extends { readonly y: number; readonly h: number }>(all: readonly T[], alike: (row: readonly T[]) => boolean = () => true): readonly T[] =>
  [...Map.groupBy(all, one => Math.round((one.y + one.h / 2) / NEAR)).values()].find(row => row.length >= FEWEST && alike(row)) ?? []
const isCard = (b: Box) => b.w >= 100 && b.h >= 48 && (b.fill !== null || b.shadow || b.border.filter(Boolean).length >= FEWEST)
const isLabel = (b: Box) => b.w > b.h * 1.4 && b.h >= 16 && b.h <= 72 && (b.fill !== null || b.border.every(Boolean))
const isNumber = (l: Line) => { const written = l.text.replace(/\s/g, ''); return /\d/.test(written) && (written.match(/[\d.,:%+−$₩€£-]/g) ?? []).length * 2 >= written.length }

/** What a page has nothing of. Whether it has the habits that need it is no question then, so it is not counted among those that have not. */
const LACKS = [
  { why: 'no_title', of: ({ title }) => !title },
  { why: 'no_accent', of: ({ accent }) => !accent },
  { why: 'no_picture', of: ({ figures }) => !figures.length },
  { why: 'no_box', of: ({ boxes }) => !boxes.some(b => b.h >= STRIPED && (b.fill !== null || b.shadow || b.border.some(Boolean))) },
  { why: 'no_light_ground', of: ({ ground }) => ground.l <= LIGHT },
  { why: 'too_few_cards', of: ({ boxes }) => boxes.filter(isCard).length < FEWEST },
  { why: 'too_few_labels', of: ({ boxes }) => boxes.filter(isLabel).length < 2 },
  { why: 'too_few_numbers', of: ({ lines }) => lines.filter(isNumber).length < FEWEST },
  { why: 'too_few_sections', of: ({ lines, body }) => new Set(lines.filter(l => l.size >= body * LARGER).map(l => l.block)).size < FEWEST },
  { why: 'too_few_small_words', of: ({ lines }) => lines.filter(l => l.size <= LABEL && /[a-z]/i.test(l.text)).length < FEWEST },
] as const satisfies readonly { readonly why: string; readonly of: (page: Page) => boolean }[]
export type Lack = (typeof LACKS)[number]['why']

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

export interface Habit {
  readonly key: string
  /** Reads after "it has". */
  readonly what: string
  /** The name in a foundation that decides it. */
  readonly by?: string
}
interface Known extends Habit {
  /** A page that lacks one of these is left out, for the first that it lacks. */
  readonly unless: readonly Lack[]
  /** Whether a page has it, or the marks of what has it where that is not the whole page. */
  readonly in: (page: Page) => boolean | string
}

/** All that were looked for. Which of them are told is counted. */
export const HABITS: readonly Known[] = [
  { key: 'cream', what: 'a cream ground', by: 'paper', unless: [], in: ({ ground: { l, c, h } }) => l >= 0.92 && between(c, 0.006, 0.03) && between(h, 75, 105) },
  { key: 'white', what: 'a white ground', by: 'paper', unless: [], in: ({ ground: { l, c } }) => l >= 0.965 && c < 0.004 },
  { key: 'dark', what: 'a dark ground', by: 'paper', unless: [], in: ({ ground }) => ground.l <= DARK },
  { key: 'terracotta', what: 'terracotta as the accent', by: 'accent', unless: ['no_accent'], in: ({ accent }) => accent !== undefined && between(accent.h, 36, 62) && between(accent.l, 0.42, 0.68) },
  { key: 'blue', what: 'blue as the accent', by: 'accent', unless: ['no_accent'], in: ({ accent }) => accent !== undefined && between(accent.h, 235, 275) },
  { key: 'violet', what: 'violet as the accent', by: 'accent', unless: ['no_accent'], in: ({ accent }) => accent !== undefined && between(accent.h, 275.1, 320) },
  { key: 'green', what: 'a deep green as the accent', by: 'accent', unless: ['no_accent'], in: ({ accent }) => accent !== undefined && between(accent.h, 135, 195) && accent.l < 0.6 },
  { key: 'serif', what: 'the largest words in a serif', by: 'title.face', unless: ['no_title'], in: ({ title }) => title !== undefined && inSerif(title.faces, title.lines[0]!) && title.lines[0]!.at },
  { key: 'eyebrow', what: 'a small line right above the title', unless: ['no_title'], in: eyebrow },
  { key: 'word', what: 'some words of the title in the accent colour', unless: ['no_title', 'no_accent'], in: ({ title }) => title !== undefined && new Set(title.lines.map(l => l.colour)).size > 1 && where(title.lines.filter(l => colourOf(l.colour).c >= COLOURED).map(l => l.by)) },
  { key: 'split', what: 'the title at the left and a picture at its right', unless: ['no_title', 'no_picture'], in: pictureAtRight },
  { key: 'cards', what: 'three or more equal boxes in a row', unless: ['too_few_cards'], in: ({ boxes }) => where(inARow(boxes.filter(isCard), row => Math.max(...row.map(b => b.w)) - Math.min(...row.map(b => b.w)) < NEAR && Math.max(...row.map(b => b.h)) - Math.min(...row.map(b => b.h)) < NEAR).map(markOf)) },
  { key: 'round', what: 'three or more boxes with rounded corners', unless: ['too_few_cards'], in: ({ boxes }) => where(boxes.filter(b => isCard(b) && between(b.radius, 6, 32)).map(markOf), FEWEST) },
  { key: 'stats', what: 'three or more large numbers in a row', unless: ['too_few_numbers'], in: ({ lines, body }) => where(inARow(lines.filter(l => l.size >= body * 1.4 && isNumber(l))).map(markOf)) },
  { key: 'counted', what: 'sections numbered 01, 02, 03', unless: ['too_few_sections'], in: ({ lines }) => where(['01', '02', '03'].flatMap(n => lines.find(l => new RegExp(`^(?:no\\.?\\s*)?${n}(?:$|[.)/]?\\s)`, 'i').test(l.text.trim()))?.at ?? []), FEWEST) },
  { key: 'band', what: 'a dark band across a light page', unless: ['no_light_ground'], in: ({ boxes, width, whole }) => where(boxes.filter(b => b.fill !== null && colourOf(b.fill).l < DARK && b.w >= width * 0.6 && between(b.h, 60, whole.height * 0.7)).map(markOf)) },
  { key: 'pills', what: 'two or more pills', unless: ['too_few_labels'], in: ({ boxes }) => where(boxes.filter(b => isLabel(b) && b.radius >= b.h / 2 - 1).map(markOf), 2) },
  { key: 'stripe', what: 'a stripe at the left of a box', unless: ['no_box'], in: ({ boxes }) => where(boxes.filter(({ border: [top, right, bottom, left], h }) => between(left, 2, 10) && !top && !right && !bottom && h >= STRIPED).map(markOf)) },
  { key: 'capitals', what: 'labels in small capitals set wide', unless: ['too_few_small_words'], in: ({ lines }) => where(lines.filter(l => l.upper && l.track > 0.02 && l.size <= LABEL).map(markOf), FEWEST) },
  { key: 'dashed', what: 'dashed lines', unless: [], in: ({ styles }) => where(styles.filter(({ style }) => Object.entries(style).some(([property, value]) => property.startsWith('border') && /\bdashed\b/.test(value))).map(markOf)) },
  { key: 'tilted', what: 'something set at a slight tilt', unless: [], in: ({ styles }) => where(styles.filter(({ style }) => between(turnOf(style), 0.5, 15)).map(markOf)) },
  { key: 'emoji', what: 'emoji in place of drawings', unless: [], in: ({ lines }) => where(lines.filter(l => /\p{Emoji_Presentation}/u.test(l.text)).map(markOf)) },
]

export interface Found {
  /** With the marks of what has it, where that is not the whole page. */
  readonly has: readonly (Habit & { readonly at?: string })[]
  readonly lacks: readonly Lack[]
}

export function habitsOf(seen: Looked): Found {
  const page = pageOf(seen), lacks = LACKS.filter(({ of }) => of(page)).map(({ why }) => why)
  return {
    lacks,
    has: HABITS.flatMap(({ in: has, unless, ...habit }) => {
      const found = !unless.some(lack => lacks.includes(lack)) && has(page)
      return typeof found === 'string' ? [{ ...habit, at: found }] : found ? [habit] : []
    }),
  }
}
