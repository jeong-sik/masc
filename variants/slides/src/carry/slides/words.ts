// Words as text boxes: a box for a paragraph, whose lines are broken where the
// browser broke them and stand where it put them.
import type { Region } from '../../eyes/look.ts'
import { square } from './areas.ts'
import { around, called, type Look, lookOf } from './looks.ts'
import type { Frozen, Odd, Tell } from './odd.ts'
import type { Painted } from './order.ts'
import { isEven, type Matrix } from './place.ts'
import { fontOf, type Laid, lettersOf, px, type Read, wayOf } from './read.ts'
import { type Face, type Faces, isAsian, ownFace } from './typefaces.ts'
import { seenOf } from './windows.ts'

/** Letters that look alike. What is raised or lowered, by a share of its `size`, is drawn smaller than that. */
export interface Run { readonly words: string; readonly look: Look; readonly latin: Face; readonly asian: Face; readonly main: Face; readonly size: number; readonly spacing: number; readonly raised: number }
/** `tall` is what its fonts ask for, and `below` the share of it that lies under its baseline in the file. */
export interface Line { readonly runs: readonly Run[]; readonly left: number; readonly right: number; readonly base: number; readonly tall: number; readonly below: number }
/** Lines of one height, `lead`, and the room above the first of them. */
export interface Paragraph { readonly lines: readonly Line[]; readonly lead: number; readonly before: number; readonly indent: number }
export interface Text { readonly kind: 'text'; readonly of: Laid; readonly box: Region; readonly way: Matrix; readonly align: 'l' | 'ctr' | 'r'; readonly rtl: boolean; readonly paragraphs: readonly Paragraph[] }

/**
 * Where the baseline stands in a line of an exact height. LibreOffice gives the
 * letters of a .pptx 0.2 em below it, whatever their font says, and puts the
 * rest above. It draws raised and lowered letters in 0.58 of their size. Nobody
 * has written down what PowerPoint does. These are one rule and its way back,
 * and whoever measures another changes them all.
 */
const BELOW = 0.2, SMALLER = 0.58
const belowOf = ({ size, raised }: Run): number => size * Math.max(BELOW, BELOW * SMALLER - raised)
const baselineIn = (lead: number, { below }: Line): number => lead - below
const leadFor = (baseline: number, { below }: Line): number => baseline + below

/** Signs and spaces, which look the same when their font is a few hundredths larger. */
const WEAK = /^[\p{P}\p{S}\p{Z}\s]/u
/** Letters that take no room, and tell only where a line may end. */
const withoutUnseen = (words: string): string => words.replace(/[\u00ad\u200b\u2060\ufeff]/g, ''), AT_HYPHEN = /\u00ad$/
const isTabbed = (words: string): boolean => /^\t+$/.test(words)
/** A letter of a line: what draws it, how far it is from the next, and how far above the baseline. */
interface Letter { readonly letter: string; readonly look: Look; readonly face: Face | undefined; spacing: number; readonly size: number; readonly lift: number }
/** A run while its letters come. */
interface Draft extends Pick<Letter, 'look' | 'spacing' | 'size' | 'lift'> { words: string; latin: Face | undefined; asian: Face | undefined; main: Face | undefined }

/** Puts letters together that can be edited together. */
function runsOf(line: readonly Letter[], faces: Faces): readonly Run[] {
  const drafts: Draft[] = []
  for (const { letter, look, face, spacing, size, lift } of line) {
    const side = isAsian(letter) ? 'asian' : 'latin', isWeak = WEAK.test(letter), last = drafts.at(-1), main = last?.main
    const alike = last?.look === look && last.spacing === spacing && last.size === size && last.lift === lift
    // One text has two fonts, for Latin and for Hangul, but one size, and the sheet draws each font in its own.
    const fits = !face || ((last?.[side] ?? face).typeface === face.typeface && (isWeak || !main || (main.scale === face.scale && main.bold === face.bold && main.italic === face.italic)))
    const run = last && alike && fits ? last : { words: '', look, spacing, size, lift, latin: undefined, asian: undefined, main: undefined }
    if (run !== last) drafts.push(run)
    run.words += letter
    if (!face) continue
    run[side] ??= face
    if (!isWeak) run.main ??= face
  }
  return drafts.map(({ words, look, latin, asian, main, spacing, size: said, lift }) => {
    const usual = (letter: string) => faces(look.dress, letter) ?? ownFace(look.dress, letter), drawn = main ?? latin ?? asian, pair = { latin: latin ?? usual('a'), asian: asian ?? usual('가') }, size = said * (drawn?.scale ?? 1)
    return { words, look, ...pair, main: drawn ?? pair.latin, size, spacing, raised: lift / size }
  })
}

interface Stretch { readonly words: string; readonly box: Region; readonly base: number; readonly of: Laid }
interface Worn extends Stretch { readonly look: Look }
/** What nobody sees, in px. */
const UNSEEN = 0.5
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
    for (const { words, box, base } of of.pieces) {
      const last = line?.at(-1)
      if (!line || (last && isNext(last, box, rtl))) lines.push(line = [])
      line.push({ words, box, base: base ?? box.y + (above.get(fontOf(of)) ?? 0), of })
    }
  }
  // A line begins with its first word. Tabs before that only say where.
  return lines.flatMap(line => { const from = line.findIndex(({ words }) => withoutUnseen(words).trim()); return from < 0 ? [] : [line.slice(from)] })
}

function lineOf(line: readonly Worn[], faces: Faces, rtl: boolean): Line {
  const largest = line.reduce((one, other) => (px(other.of, 'font-size') > px(one.of, 'font-size') ? other : one)), { base } = largest, most = px(largest.of, 'font-size'), RAISED = 0.1, A_SPACE = 0.25, all: Letter[] = []
  for (const [i, { words, box, base: own, look }] of line.entries()) {
    const last = line[i - 1], gap = last && !rtl ? box.x - last.box.x - last.box.width : 0, isLast = i === line.length - 1, isTab = isTabbed(words)
    // The program draws raised letters smaller, so those that are as large as the rest, or hardly raised, stay on the line. The others say no larger size than the rest, since a line can need more room for that.
    const lift = look.size < most && Math.abs(base - own) > RAISED * look.size ? base - own : 0, size = lift ? Math.min(look.size / SMALLER, most) : look.size
    const shown = isTab ? ' ' : withoutUnseen(isLast ? words.trimEnd().replace(AT_HYPHEN, '-') : words), before = all.length
    for (const letter of lettersOf(shown)) all.push({ letter, look, face: faces(look.dress, letter), spacing: isTab ? box.width - A_SPACE * look.size : look.spacing, size, lift })
    // What lies between two texts, such as the padding of a word, is the room behind a letter, and best behind a space.
    const beside = all[before - 1], first = all[before], wide = beside && first && !/\s$/.test(beside.letter) && /^\s/.test(first.letter) ? first : beside
    if (wide && Math.abs(gap) > UNSEEN) wide.spacing += gap
  }
  const runs = runsOf(all, faces), keep = (side: 'up' | 'down') => Math.max(...runs.map(({ words, latin, asian, size }) => size * Math.max(...[...new Set([...words].map(letter => (isAsian(letter) ? asian : latin)))].map(face => face[side]))))
  return { runs, base, tall: keep('up') + keep('down'), below: Math.max(...runs.map(belowOf)), left: Math.min(...line.map(({ box }) => box.x)), right: Math.max(...line.map(({ box }) => box.x + box.width)) }
}

/** Lines that stand as far from each other as their letters allow make one paragraph. Any other has one of its own, with the rest as room above it. */
function paragraphsOf(lines: readonly Line[], left: number | undefined): readonly Paragraph[] {
  const NEAR = 0.05, ASIDE = 0.5, made: Paragraph[] = [], same = (a: number, b: number, most: number) => Math.abs(a - b) <= most
  let at = 0, below = 0
  for (let first = lines[0]; first; first = lines[at]) {
    const before = lines[at - 1], free = before ? first.base - before.base - below : Infinity
    let lead = Math.min(first.tall, leadFor(free, first)), count = 1
    for (let next = lines[at + 1], last = first; next; last = next, next = lines[at + count]) {
      const step = next.base - last.base
      if (!same(next.below, first.below, NEAR) || step > Math.min(first.tall, next.tall) + NEAR || (left !== undefined && !same(next.left, first.left, ASIDE)) || (count === 1 ? step > lead + NEAR : !same(step, lead, NEAR))) break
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
  const says = of.name === 'text' ? of.style('text-anchor') : of.style('text-align').replace('-webkit-', '')
  return /^(center|middle)$/.test(says) || of.style('display') === 'ruby-text' ? 'ctr' : says === 'right' || says === (rtl ? 'start' : 'end') || (rtl && says === 'justify') ? 'r' : 'l'
}

/** The lines of one column, as a box. It is a little wider than its words, because a program that finds them wider than their box moves them. */
function textOf(of: Laid, lines: readonly Line[], rtl: boolean): Text {
  const WIDER = 0.02, AT_LEAST = 2, NEAR = 1, left = Math.min(...lines.map(l => l.left)), right = Math.max(...lines.map(l => l.right)), room = (right - left) * WIDER + AT_LEAST, wanted = alignOf(of, rtl)
  // A line that is pushed aside, such as by something that floats, stands elsewhere than its style says.
  const middle = (left + right) / 2, holds = lines.every(l => (wanted === 'l' || Math.abs(wanted === 'r' ? l.right - right : (l.left + l.right) / 2 - middle) <= NEAR)), align = holds ? wanted : 'l'
  const paragraphs = paragraphsOf(lines, align === 'l' ? left : undefined), [first] = lines, height = paragraphs.reduce((sum, p) => sum + p.before + p.lead * p.lines.length, 0)
  const top = first && paragraphs[0] ? first.base - baselineIn(paragraphs[0].lead, first) : 0
  return { kind: 'text', of, way: wayOf(of), align, rtl, paragraphs, box: { x: align === 'l' ? left : align === 'r' ? left - room : left - room / 2, y: top, width: right - left + room, height } }
}

/** Why words cannot be words there, if they cannot. */
function frozenBy(of: Laid, lines: readonly (readonly Stretch[])[]): Odd | undefined {
  if (of.style('writing-mode') !== 'horizontal-tb') return 'downwards'
  if (of.askew || !isEven(wayOf(of))) return 'stretched'
  const edge = of.box.x + of.box.width - px(of, 'padding-right') - px(of, 'border-right-width'), begin = of.box.x + px(of, 'padding-left') + px(of, 'border-left-width')
  // A snapshot has all of the words, and not the points where they are cut off.
  if (of.style('text-overflow') !== 'clip' && of.style('overflow-x') !== 'visible' && lines.flat().some(({ box }) => box.x + box.width > edge + UNSEEN || box.x < begin - UNSEEN)) return 'cut'
  const most = [of, ...around(of)].map(one => Number.parseInt(one.style('-webkit-line-clamp'))).find(n => n > 0)
  return most !== undefined && lines.length > most ? 'cut' : undefined
}

/**
 * How much of some words a box around them hides. Most letters stand between
 * their base and the height of a capital, and what lies behind the last one is
 * clear. Nobody can read a strip as thin as the box of one px that keeps words
 * for a screen reader.
 */
function hiddenIn({ words, of, box, base }: Stretch, sheet: Region): 'none' | 'some' | 'all' {
  const CAPITAL = 0.7, A_SPACE = 0.25, STRIP = 0.15, size = px(of, 'font-size'), tall = CAPITAL * size, spacing = Math.max(0, px(of, 'letter-spacing')), end = spacing + (words.length - words.trimEnd().length) * (A_SPACE * size + spacing)
  const letters = square({ x: box.x, y: base - tall, width: Math.max(0, box.width - end), height: tall }), seen = seenOf(of, letters, sheet)
  return seen === letters ? 'none' : !seen || Math.min(seen.box.width, seen.box.height) < STRIP * size ? 'all' : 'some'
}
const isClear = ({ look: { size, fill, line, under } }: Worn) => !size || (!fill && !line && !under?.paint)

/** Words that are painted together, as one box for each column of them, over a picture of their shadow. */
export function textsOf({ of, runs }: Extract<Painted, { what: 'words' }>, page: Read, sheet: Region, faces: Faces, tell: Tell): readonly (Text | Frozen)[] {
  const rtl = of.style('direction') === 'rtl', all = linesOf(runs, page.above, rtl), stretches = all.filter(line => line.some(one => hiddenIn(one, sheet) !== 'all')), here = [...new Set(stretches.flat().map(one => one.of))]
  const picture = (part: 'words' | 'cast', why: Odd, some = here): Frozen => { tell(why, called(of)); return { kind: 'picture', of, part, runs: some } }
  if (!stretches.length) return []
  const frozen = frozenBy(of, all) ?? (stretches.some(line => line.some(one => hiddenIn(one, sheet) !== 'none')) ? 'cut' : undefined)
  if (frozen) return [picture('words', frozen)]
  // What looks alike has one look, wherever it stands. Of a picture there is no more to say than that it is one.
  const notes: [Odd, string][] = [], known = new Map<string, Look>(), looks = new Map(here.map(one => { const own = lookOf(one, here, page, sheet, (odd, what) => { notes.push([odd, what]) }), key = JSON.stringify(own), look = own && (known.get(key) ?? own); if (look) known.set(key, look); return [one, look] as const }))
  if ([...looks.values()].includes(undefined)) return [picture('words', 'patterned')]
  for (const [odd, what] of notes) tell(odd, what)
  const worn = stretches.map(line => line.flatMap((one): Worn[] => { const look = looks.get(one.of); return look ? [{ ...one, look }] : [] })).filter(line => !line.every(isClear)), lines = worn.map(line => lineOf(line, faces, rtl)), shaded = here.filter(one => one.style('text-shadow') !== 'none')
  if ((of.style('text-align') === 'justify' && lines.length > 1) || of.style('display') === 'ruby-text' || worn.flat().some(({ words }) => isTabbed(words))) tell('gaps', called(of))
  if (worn.some(line => line.some(({ base }) => Math.abs(base - (line[0]?.base ?? base)) > UNSEEN))) tell('raised', called(of))
  for (const { words, latin, asian, look } of lines.flatMap(line => line.runs)) for (const letter of lettersOf(words)) {
    if (!faces(look.dress, letter) && letter.trim()) tell('unlisted', letter)
    for (const odd of (isAsian(letter) ? asian : latin).odd) tell(odd, called(of))
  }
  const columns: Line[][] = []
  for (const [i, line] of lines.entries()) { const last = lines[i - 1]; if (last && line.base > last.base) columns.at(-1)?.push(line); else columns.push([line]) }
  return [...(shaded.length ? [picture('cast', 'cast', shaded)] : []), ...columns.map(column => textOf(of, column, rtl))]
}
