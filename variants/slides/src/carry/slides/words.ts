// Words as text boxes: a box for a paragraph, whose lines are broken where the
// browser broke them and stand where it put them.
import type { Region } from '../../eyes/look.ts'
import type { Matrix } from '../matrix.ts'
import type { Odd, Tell } from './odd.ts'
import type { Painted } from './order.ts'
import { isEven } from './place.ts'
import { fontOf, type Laid, px, type Read, wayOf } from './read.ts'
import type { Paint } from './theme.ts'
import { type Dress, type Face, type Faces, isAsian, ownFace, stackOf } from './typefaces.ts'

/** What a style says of its letters. Lengths are px of the page as it lies flat. */
export interface Look {
  readonly dress: Dress
  readonly size: number
  readonly spacing: number
  readonly paint: Paint
  readonly under: { readonly kind: string; readonly paint: Paint } | undefined
  readonly struck: string | undefined
  readonly small: boolean
  readonly link: string | undefined
}
/** Letters that look alike. `size` is the one that they are drawn in, and `raised` a share of that. */
export interface Run { readonly words: string; readonly look: Look; readonly latin: Face; readonly asian: Face; readonly main: Face; readonly size: number; readonly spacing: number; readonly raised: number }
interface Tall { readonly up: number; readonly down: number }
export interface Line extends Tall { readonly runs: readonly Run[]; readonly left: number; readonly right: number; readonly base: number }
/** Lines of one height, `lead`, and the room above the first of them. */
export interface Paragraph { readonly lines: readonly Line[]; readonly lead: number; readonly before: number; readonly indent: number }
export interface Text { readonly of: Laid; readonly box: Region; readonly way: Matrix; readonly align: 'l' | 'ctr' | 'r'; readonly rtl: boolean; readonly paragraphs: readonly Paragraph[] }

/**
 * How far below the top of a line of an exact height its baseline stands. This
 * is the rule of LibreOffice: what its letters need below them is kept, and the
 * rest is above. Nobody has written down that of PowerPoint. The two functions
 * are one rule and its way back, and whoever measures another changes both.
 */
const baselineIn = (lead: number, { down }: Tall): number => lead - down
const leadFor = (baseline: number, { down }: Tall): number => baseline + down

/** Signs and spaces, which look the same when their font is a few hundredths larger. */
const WEAK = /^[\p{P}\p{S}\p{Z}\s]/u
/** Letters that take no room, and tell only where a line may end. */
const withoutUnseen = (words: string): string => words.replace(/[\u00ad\u200b\u2060\ufeff]/g, ''), AT_HYPHEN = /\u00ad$/
const letters = new Intl.Segmenter('ko', { granularity: 'grapheme' })

const calledAs = ({ name, attribute }: Laid): string => { const id = attribute('id'); return `${name}${id ? `#${id}` : ''}${(attribute('class') ?? '').split(/\s+/).filter(Boolean).slice(0, 2).map(one => `.${one}`).join('')}` }
/** What the sheet calls this. Words are called by the element that they stand in. */
export function called(one: Laid): string {
  if (one.name.startsWith('#')) return one.parent ? called(one.parent) : 'the page'
  if (one.name.startsWith('::')) return `${one.parent ? called(one.parent) : ''}${one.name}`
  return one.name === 'body' || one.name === 'html' ? 'the page' : calledAs(one)
}

/** All that something stands in, from the inside out. */
export function* around(one: Laid): Generator<Laid> { for (let up = one.parent; up; up = up.parent) yield up }

/** Where a link leads outside of the sheet. */
function linkOf(one: Laid): string | undefined {
  for (const { name, attribute } of around(one)) if (name === 'a') { const to = attribute('href')?.trim() ?? ''; return /^(https?:\/\/|mailto:|tel:)/i.test(to) ? to : undefined }
  return undefined
}

function lookOf(one: Laid, { paintOf }: Read, tell: Tell): Look {
  const says = (odd: Odd, usual: string, ...properties: readonly Parameters<Laid['style']>[0][]) => { if (properties.some(property => !usual.split('|').includes(one.style(property)))) tell(odd, called(one)) }
  let clear = 1, under: Look['under'], struck: string | undefined, passed = true
  for (const up of around(one)) {
    clear *= Number(up.style('opacity') || 1)
    if (!passed) continue
    // A line below words goes on through all that stands in the flow of the element that has it: https://www.w3.org/TR/css-text-decor-4/#line-decoration.
    const lines = up.style('text-decoration-line'), kind = up.style('text-decoration-style')
    if (lines.includes('underline')) under ??= { kind, paint: paintOf(up.style('text-decoration-color')) }
    if (lines.includes('line-through')) struck ??= kind
    if (lines.includes('overline')) tell('overlined', called(up))
    if (lines && lines !== 'none' && (up.style('text-decoration-thickness') !== 'auto' || up.style('text-underline-offset') !== 'auto')) tell('underlined', called(up))
    passed = !/^inline-/.test(up.style('display')) && !/^(absolute|fixed)$/.test(up.style('position')) && up.style('float') === 'none'
  }
  says('gaps', '0px', 'word-spacing')
  says('features', 'normal', 'font-variant-numeric', 'font-feature-settings')
  says('features', 'normal|small-caps|all-small-caps', 'font-variant-caps')
  says('drawn', '100%', 'font-stretch')
  says('drawn', 'normal', 'font-variation-settings')
  says('emphasis', 'none', 'text-emphasis-style')
  const paint = paintOf(one.style('-webkit-text-fill-color')), link = linkOf(one)
  return {
    dress: { stack: stackOf(one.style('font-family')), weight: Number(one.style('font-weight')), italic: one.style('font-style') !== 'normal' }, size: px(one, 'font-size'), spacing: px(one, 'letter-spacing'),
    paint: { ...paint, alpha: paint.alpha * clear }, under, struck, small: /small-caps/.test(one.style('font-variant-caps')), link,
  }
}

/** A letter of a line: what draws it, and how far it is from the next. */
interface Letter { readonly letter: string; readonly look: Look; readonly face: Face | undefined; spacing: number; readonly raised: number }
/** A run while its letters come. */
interface Draft extends Pick<Letter, 'look' | 'spacing' | 'raised'> { words: string; latin: Face | undefined; asian: Face | undefined; main: Face | undefined }

/** Puts letters together that can be edited together. */
function runsOf(line: readonly Letter[], faces: Faces): readonly Run[] {
  const drafts: Draft[] = []
  for (const { letter, look, face, spacing, raised } of line) {
    const side = isAsian(letter) ? 'asian' : 'latin', isWeak = WEAK.test(letter), last = drafts.at(-1), main = last?.main
    const alike = last?.look === look && last.spacing === spacing && last.raised === raised
    // One text has two fonts, for Latin and for Hangul, but one size, and the sheet draws each font in its own.
    const fits = !face || ((last?.[side] ?? face).typeface === face.typeface && (isWeak || !main || (main.scale === face.scale && main.bold === face.bold && main.italic === face.italic)))
    const run = last && alike && fits ? last : { words: '', look, spacing, raised, latin: undefined, asian: undefined, main: undefined }
    if (run !== last) drafts.push(run)
    run.words += letter
    if (!face) continue
    run[side] ??= face
    if (!isWeak) run.main ??= face
  }
  return drafts.map(({ words, look, latin, asian, main, spacing, raised }) => {
    const usual = (letter: string) => faces(look.dress, letter) ?? ownFace(look.dress, letter), drawn = main ?? latin ?? asian, pair = { latin: latin ?? usual('a'), asian: asian ?? usual('가') }
    return { words, look, ...pair, main: drawn ?? pair.latin, size: look.size * (drawn?.scale ?? 1), spacing, raised }
  })
}

interface Stretch { readonly words: string; readonly box: Region; readonly base: number; readonly of: Laid }
/** Whether something stands in the line below, or in the next column, and not beside what came before it. */
function isNext({ box: last }: Stretch, box: Region, rtl: boolean): boolean {
  const HALF = 2, shared = Math.min(last.y + last.height, box.y + box.height) - Math.max(last.y, box.y)
  return shared < Math.min(last.height, box.height) / HALF || (!rtl && box.x < last.x + last.width - Math.min(last.width, last.height) / HALF)
}
function linesOf(runs: readonly Laid[], above: Read['above'], rtl: boolean): readonly (readonly Stretch[])[] {
  const lines: Stretch[][] = []
  let line: Stretch[] | undefined
  for (const of of runs) {
    if (of.name === 'br') { line = undefined; continue }
    for (const { words, box } of of.pieces) {
      const last = line?.at(-1)
      if (!line || (last && isNext(last, box, rtl))) lines.push(line = [])
      line.push({ words, box, base: box.y + (above.get(fontOf(of)) ?? 0), of })
    }
  }
  return lines.filter(line => line.some(({ words }) => withoutUnseen(words).trim()))
}

function lineOf(line: readonly Stretch[], lookAt: (of: Laid) => Look, faces: Faces, rtl: boolean): Line {
  const largest = line.reduce((one, other) => (px(other.of, 'font-size') > px(one.of, 'font-size') ? other : one)), { base } = largest, NEAR = 0.5, all: Letter[] = []
  for (const [i, { words, box, base: own, of }] of line.entries()) {
    const look = lookAt(of), last = line[i - 1], gap = last && !rtl ? box.x - last.box.x - last.box.width : 0, raised = Math.abs(base - own) > NEAR ? (base - own) / look.size : 0, isLast = i === line.length - 1
    const shown = withoutUnseen(isLast ? words.trimEnd().replace(AT_HYPHEN, '-') : words), before = all.length
    for (const { segment: letter } of letters.segment(shown)) all.push({ letter, look, face: faces(look.dress, letter), spacing: look.spacing, raised })
    // What lies between two texts, such as the padding of a word, is the room behind a letter, and best behind a space.
    const beside = all[before - 1], first = all[before], wide = beside && first && !/\s$/.test(beside.letter) && /^\s/.test(first.letter) ? first : beside
    if (wide && Math.abs(gap) > NEAR) wide.spacing += gap
  }
  const runs = runsOf(all, faces), tall = (side: 'up' | 'down') => Math.max(...runs.map(({ words, latin, asian, size }) => size * Math.max(...[...new Set([...words].map(letter => (isAsian(letter) ? asian : latin)))].map(face => face[side]))))
  return { runs, base, up: tall('up'), down: tall('down'), left: Math.min(...line.map(({ box }) => box.x)), right: Math.max(...line.map(({ box }) => box.x + box.width)) }
}

/** Lines that stand as far from each other as their letters allow make one paragraph. Any other has one of its own, with the rest as room above it. */
function paragraphsOf(lines: readonly Line[], left: number | undefined): readonly Paragraph[] {
  const NEAR = 0.05, ASIDE = 0.5, made: Paragraph[] = [], same = (a: number, b: number, most: number) => Math.abs(a - b) <= most
  let at = 0, below = 0
  for (let first = lines[0]; first; first = lines[at]) {
    const before = lines[at - 1], own = first.up + first.down, free = before ? first.base - before.base - below : Infinity
    let lead = Math.min(own, leadFor(free, first)), count = 1
    for (let next = lines[at + 1], last = first; next; last = next, next = lines[at + count]) {
      const step = next.base - last.base
      if (!same(next.up + next.down, own, NEAR) || !same(next.down, first.down, NEAR) || step > own + NEAR || (left !== undefined && !same(next.left, first.left, ASIDE)) || (count === 1 ? step > lead + NEAR : !same(step, lead, NEAR))) break
      lead = count === 1 ? step : lead
      count++
    }
    made.push({ lines: lines.slice(at, at + count), lead, before: before ? Math.max(0, free - baselineIn(lead, first)) : 0, indent: left === undefined ? 0 : Math.max(0, first.left - left) })
    below = lead - baselineIn(lead, first)
    at += count
  }
  return made
}

const alignOf = (of: Laid, rtl: boolean): Text['align'] => {
  const says = of.style('text-align').replace('-webkit-', '')
  return says === 'center' ? 'ctr' : says === 'right' || says === (rtl ? 'start' : 'end') || (rtl && says === 'justify') ? 'r' : 'l'
}

/** The lines of one column, as a box. It is a little wider than its words, because a program that finds them wider than their box moves them. */
function textOf(of: Laid, lines: readonly Line[], rtl: boolean): Text {
  const WIDER = 0.02, AT_LEAST = 2, NEAR = 1, left = Math.min(...lines.map(l => l.left)), right = Math.max(...lines.map(l => l.right)), room = (right - left) * WIDER + AT_LEAST, wanted = alignOf(of, rtl)
  // A line that is pushed aside, such as by something that floats, stands elsewhere than its style says.
  const middle = (left + right) / 2, holds = lines.every(l => (wanted === 'l' || Math.abs(wanted === 'r' ? l.right - right : (l.left + l.right) / 2 - middle) <= NEAR)), align = holds ? wanted : 'l'
  const paragraphs = paragraphsOf(lines, align === 'l' ? left : undefined), [first] = lines, height = paragraphs.reduce((sum, p) => sum + p.before + p.lead * p.lines.length, 0)
  const top = first && paragraphs[0] ? first.base - baselineIn(paragraphs[0].lead, first) : 0
  return { of, way: wayOf(of), align, rtl, paragraphs, box: { x: align === 'l' ? left : align === 'r' ? left - room : left - room / 2, y: top, width: right - left + room, height } }
}

/** Why words cannot be words there, if they cannot. */
function frozenBy(of: Laid, lines: readonly (readonly Stretch[])[]): Odd | undefined {
  if (of.style('writing-mode') !== 'horizontal-tb') return 'downwards'
  if (!isEven(wayOf(of))) return 'stretched'
  const edge = of.box.x + of.box.width - px(of, 'padding-right') - px(of, 'border-right-width'), begin = of.box.x + px(of, 'padding-left') + px(of, 'border-left-width'), NEAR = 0.5
  // A snapshot has all of the words, and not the points where they are cut off.
  if (of.style('text-overflow') !== 'clip' && of.style('overflow-x') !== 'visible' && lines.flat().some(({ box }) => box.x + box.width > edge + NEAR || box.x < begin - NEAR)) return 'cut'
  const most = [of, ...around(of)].map(one => Number.parseInt(one.style('-webkit-line-clamp'))).find(n => n > 0)
  return most !== undefined && lines.length > most ? 'cut' : undefined
}

/** Words that are painted together, as one box for each column of them. */
export function textsOf({ of, runs }: Extract<Painted, { what: 'words' }>, page: Read, faces: Faces, tell: Tell): readonly Text[] | 'frozen' {
  const rtl = of.style('direction') === 'rtl', stretches = linesOf(runs, page.above, rtl), frozen = frozenBy(of, stretches)
  if (frozen) { tell(frozen, called(of)); return 'frozen' }
  // What looks alike has one look, wherever it stands.
  const known = new Map<string, Look>(), looks = new Map<Laid, Look>()
  const lookAt = (one: Laid): Look => {
    const before = looks.get(one)
    if (before) return before
    const own = lookOf(one, page, tell), key = JSON.stringify(own), look = known.get(key) ?? own
    known.set(key, look); looks.set(one, look)
    return look
  }
  const lines = stretches.map(line => lineOf(line, lookAt, faces, rtl)), all = lines.flatMap(line => line.runs)
  if (of.style('text-align') === 'justify' && lines.length > 1) tell('gaps', called(of))
  if (all.some(run => run.raised)) tell('raised', called(of))
  for (const { words, latin, asian, look } of all) for (const { segment: letter } of letters.segment(words)) {
    if (!faces(look.dress, letter) && letter.trim()) tell('unlisted', letter)
    for (const odd of (isAsian(letter) ? asian : latin).odd) tell(odd, called(of))
  }
  const columns: Line[][] = []
  for (const [i, line] of lines.entries()) { const last = lines[i - 1]; if (last && line.base > last.base) columns.at(-1)?.push(line); else columns.push([line]) }
  return columns.map(column => textOf(of, column, rtl))
}
