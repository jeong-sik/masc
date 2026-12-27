// What can keep somebody from reading the words of a drawing.
import { evaluateApca } from '../a11y.ts'
import { fromHex, luminance, toRgb } from '../colour.ts'
import { inParts } from '../share.ts'
import type { Area } from './boxes.ts'
import type { Broken } from './breaks.ts'
import { boundOf, type Check, HIDDEN, HUNDREDTHS, MILLIONTHS, type Notes, type Sight, THOUSANDTHS } from './checks.ts'
import type { Lettered, Read } from './ink.ts'
import type { Facts, Line, Writing } from './page.ts'
import type { Struck } from './struck.ts'
import { alike, boxOf, holdersOf, thingOver, thingUnder } from './whose.ts'

const known = new Map<string, number>()
const lightOf = (hex: string): number => {
  let l = known.get(hex)
  if (l === undefined) {
    const parsed = fromHex(hex)
    if (!parsed) return Number.NaN
    l = luminance(toRgb(parsed))
    known.set(hex, l)
  }
  return l
}
/** By WCAG 2.2, from 1 to 21. Returns NaN when either colour is unmeasurable. */
export const ratio = (one: string, other: string): number => {
  const a = lightOf(one), b = lightOf(other)
  if (!Number.isFinite(a) || !Number.isFinite(b)) return Number.NaN
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

// WCAG 2.2: 1.4.3, with large text at 24px, or 18.66px when bold.
const LARGE = 24, LARGE_BOLD = 18.66, BOLD = 700
const isLarge = ({ size, weight }: Writing): boolean => size >= LARGE || (size >= LARGE_BOLD && weight >= BOLD)
const TOUCHES_BOX = 2.5
const STANDS_ON = 1.5   // In px. Of 60 pages by people the closest that look right leave 1.6.
const TENTH = 0.1       // Lengths come in tenths of a pixel.
const FAINTEST = 0.05
/** Whether its letters have an ink of their own to read. */
export const isInked = ({ tints }: Writing): boolean => tints.some(t => t.strength > FAINTEST)
const HANGUL = /[\u3130-\u318f\uac00-\ud7a3]/
/** Nothing but emoji, which bring colours of their own. */
const EMOJI = /^(?:\p{Emoji_Presentation}|\p{Emoji}\ufe0f|\p{Emoji_Modifier}|[\u200d\u20e3\ufe0f\s])+$/u

type Boxed = Facts['boxes'][number]
export type Span = readonly [from: number, to: number]
const across = ({ x, w }: Area): Span => [x, x + w], down = ({ y, h }: Area): Span => [y, y + h]
/** Whether two things that differ in one direction are at the same height in the other. */
const beside = (a: Span, b: Span) => Math.min(a[1], b[1]) - Math.max(a[0], b[0]) > Math.min(a[1] - a[0], b[1] - b[0]) * 0.6
/** The sides of a box, in the order in which it has their lines. */
export const TOP = 0, RIGHT = 1, BOTTOM = 2, LEFT = 3
export type Side = typeof TOP | typeof RIGHT | typeof BOTTOM | typeof LEFT

/** The box whose left or right side the text touches, where that side can be seen. */
const touched = (l: Line, { facts: { boxes }, showsSide }: Sight): Boxed | undefined => boxes.find(b => {
  const [left, right] = across(b)
  const touches = (x: number, side: Side) => across(l.ink).some(end => Math.abs(end - x) <= TOUCHES_BOX) && showsSide(b, side, down(l.ink))
  return !b.inline && b.w >= l.h && beside(down(l), down(b)) && (touches(left, LEFT) || touches(right, RIGHT))
})

/** The box around a text with its upper or lower side on the letters, and how. One as wide as its words underlines them. */
function stoodOn(l: Lettered, { facts: { boxes }, nodes, showsSide }: Sight): { readonly box: Boxed; readonly how: string } | undefined {
  const [left, right] = across(l.ink), [top, foot] = down(l.ink), over = boundOf('outside') * l.size
  for (const box of boxes) {
    const { border } = box, [start, end] = across(box), [upper, lower] = down(box)
    if (box.inline || left - start - border[LEFT] <= TOUCHES_BOX || end - border[RIGHT] - right <= TOUCHES_BOX) continue
    for (const [side, name, gap] of [[TOP, 'upper', top - upper - border[TOP]], [BOTTOM, 'lower', lower - border[BOTTOM] - foot]] as const) {
      // Words that go on past the box are told as that.
      if (gap > STANDS_ON || gap + border[side] < -over || !showsSide(box, side, [left, right]) || !holdersOf(l.by, nodes).has(box.at)) continue
      return { box, how: `stands ${cutTo(Math.abs(gap), 1)}px ${gap < 0 ? 'over' : 'from'} the ${name} side` }
    }
  }
  return undefined
}

/** A pale figure behind the words is part of the ground, not something to read. */
const PALE = 1.7
const isGround = (l: Lettered) => l.drawn && ratio(l.shows, l.under) < PALE
export const isCovered = (l: Lettered) => (l.covered ?? 0) > HIDDEN

/** The words that a line runs through, where they could be read without it. */
export const struckWords = ({ lines, struck }: Sight): (Struck & { readonly l: Lettered })[] =>
  struck.map(s => ({ ...s, l: lines[s.line]! })).filter(({ l }) => l.shown && l.within === 1 && !l.behind && !l.rolls && isInked(l) && !isCovered(l))

/** A number that is told beside the least that is needed. Rounded, one that falls just short would be told as enough. */
export const cutTo = (value: number, digits: number): number => Math.floor(value * 10 ** digits) / 10 ** digits
const times = (n: number) => (n > 1 ? `, ${n}x` : '')
/** The style that keeps a word whole. Lines that end inside a word although all of it would fit have the want of it in common. */
export const KEPT_WHOLE = 'keep-all'
/** The first of these places, and how many there are beside them. */
export function few(places: readonly string[]): string {
  const MOST = 3, more = places.length - MOST
  return `${places.slice(0, MOST).join(', ')}${more > 0 ? ` and ${more} more` : ''}`
}
/** A page that goes on past the screen has no side where the screen ends. What stands there does so by chance, and what makes the page so wide is told. */
export const goesOn = ({ spill }: Pick<Facts, 'spill'>): boolean => spill > boundOf('spill')
export const most = <T>(list: readonly T[], of: (one: T) => number): T => list.reduce((a, b) => (of(b) > of(a) ? b : a))

/** The page ends before this line, and cannot be scrolled down to it. */
export const isBelow = (l: Line, { end }: Pick<Facts, 'end'>): boolean => end !== null && l.lost > 0 && l.lost <= l.ink.y + l.ink.h - end + TENTH

export function measureWords(sight: Sight, note: Notes): void {
  const { facts, lines, typed, meetings } = sight, { blocks } = facts, at = (l: Writing) => l.at, fields = typed.filter(t => !t.drawn)
  /** Each element by its worst line, and all those where the number is 0 in one. A line that was not measured is in neither. */
  const each = (check: Check, all: readonly Lettered[], of: (l: Lettered) => number | null, fine: number, say: (worst: Lettered, by: number, here: readonly Lettered[]) => string) => {
    let well = false
    const known = all.flatMap(l => { const by = of(l); return by === null ? [] : [{ l, by }] })
    for (const here of Map.groupBy(known, ({ l }) => JSON.stringify([at(l), note.meantAt(check, l.by)])).values()) {
      const { l, by } = most(here, one => one.by), value = inParts(by, fine)
      if (value[0] > 0) note(check, value, say(l, by, here.map(one => one.l)), l.by, at(l)); else well = true
    }
    if (well) note(check, [0, 1], '', undefined)
  }
  // A line can be made of several pieces, such as the words before and after a bold one.
  const count = (pieces: readonly Lettered[]) => new Set(pieces.map(l => `${l.block} ${l.row}`)).size
  each('clipped', lines.filter(l => !l.drawn && !isBelow(l, facts)), l => l.lost, HUNDREDTHS, (l, by, here) => {
    const cut = count(here.filter(one => one.lost > boundOf('clipped')))
    return `${cut > 1 ? `${cut} of the ${count(lines.filter(one => at(one) === at(l)))} lines of ${at(l)} are cut off by up to ${by}px` : `${by}px of "${l.text}" at ${at(l)} cannot be seen`}: its box or the page ends there`
  })
  const seen = lines.filter(l => l.shown && !l.drawn && !l.behind && isInked(l))
  each('covered', seen, l => l.covered, MILLIONTHS, (l, by) => `${thingOver(l, sight)} lies over ${at(l)} "${l.text}" and hides ${Math.ceil(by * 100)}% of it`)
  each('covered.word', seen.filter(l => !isCovered(l)), l => l.hidden, MILLIONTHS, l => `${thingOver(l, sight)} lies over a word in ${at(l)} "${l.text}"`)
  each('outside', seen, l => (l.out?.by ?? 0) / l.size, MILLIONTHS, l => `"${l.text}" at ${at(l)} sticks out of ${boxOf(l.out!.box, at(l))} by ${l.out!.by}px`)

  // Letters of two elements that lie on each other, and lines of one element that are set too tight.
  const on = new Map<string, { say: string; part: number; asked: Line; at: string }>(), tight = new Map<number, { say: string; needs: number; part: number; places: number }>()
  for (const { upper, lower, deep, part } of meetings) {
    const a = lines[upper]!, b = lines[lower]!
    // Letters of one row that touch are set close, and no line height clears them.
    if ([a, b].some(l => l.behind || isGround(l) || isCovered(l)) || (a.block === b.block && a.row === b.row)) continue
    if (a.block !== b.block) {
      // Either of them can be meant to lie so.
      const asked = [b, a].find(l => note.meantAt('overlap', l.by) !== undefined) ?? b, key = JSON.stringify([at(b), note.meantAt('overlap', asked.by)]), before = on.get(key)
      if (!before || part > before.part) on.set(key, { say: `${at(b)} "${b.text}" lies on ${at(a)} "${a.text}"`, part, asked, at: at(b) })
      continue
    }
    const { lead } = blocks[b.block]!, before = tight.get(b.block), places = (before?.places ?? 0) + 1
    // The line height that would clear them, in em.
    const needs = Math.ceil(((b.y - a.y + deep) / b.size) * 100) / 100
    const say = `"${a.text}" and "${b.text}"; ${lead === null ? 'they need' : `line height ${lead} is too small, they need`} ${needs}`
    tight.set(b.block, { ...(before && before.needs >= needs ? before : { say, needs }), places, part: Math.max(before?.part ?? 0, part) })
  }
  for (const { say, part, asked, at } of on.values()) note('overlap', inParts(part, MILLIONTHS), say, asked.by, at)
  const again = lines.filter(l => l.area > 0)
  if (again.length) note('overlap', [0, 1], '', undefined)
  for (const [block, { say, places, part }] of tight) {
    const place = blocks[block]!.at
    note('tight', inParts(part, MILLIONTHS), `the lines of ${place} run into each other${times(places)}: ${say}`, place)
  }
  if (again.some(l => blocks[l.block]!.rows.length > 1)) note('tight', [0, 1], '', undefined)

  // Words in the same colours are told once, by the ones that take the most room. WCAG leaves out what cannot be used.
  // Letters at the edge of what lies over a word would be read against that thing, and those that a line runs through against the line.
  const clear = seen.filter(l => !isCovered(l) && (l.hidden ?? 0) <= boundOf('covered.word')), through = new Set(struckWords(sight).filter(s => s.by > boundOf('struck')).map(s => s.l))
  const read = [...clear.filter(l => !through.has(l)), ...fields.filter(t => t.shown && !t.behind && isInked(t))].filter(l => !l.idle && !EMOJI.test(l.text))
  const room = (l: Writing) => l.size * l.size * l.chars, reads = (l: Read) => ratio(l.shows, l.under)
  // Over a gradient or a picture each line has a ground of its own, so the worst one speaks for its element.
  const texts = [...Map.groupBy(read, l => l.by).values()].map(all => ({ all, l: most(all, one => -reads(one)) }))
  for (const same of Map.groupBy(texts, ({ l }) => JSON.stringify([l.shows, l.under, isLarge(l), note.meantAt('contrast', l.by)])).values()) {
    const l = most(same.map(s => s.l), room), have = reads(l), check = isLarge(l) ? 'contrast.large' : 'contrast'
    const apcaCheck = evaluateApca({ textHex: l.shows, backgroundHex: l.under, sizePx: l.size, weight: l.weight, at: at(l) })
    // Unmeasurable contrast must never be reported as a passing WCAG reading.
    // Emit [0, 1] (fits Rocq whole >= 1, impossible for real [1, 21] ratios) so
    // both TS verdictOf and OCaml/Rocq Design_records_laws.held report Broken.
    if (!Number.isFinite(have)) {
      note(check, [0, 1], `contrast unmeasurable: ${l.shows} on ${l.under}, "${l.text}" at ${at(l)}`, l.by, l.plain ? `${l.shows} on ${l.under}` : l.by, apcaCheck)
      continue
    }
    const others = same.flatMap(s => s.all).filter(one => reads(one) < boundOf(check)).length - 1, more = others > 0 ? ` and ${others} more lines` : ''
    const ink = l.veiled ? `${l.shows} (written in ${l.colour}; a veil or a filter changes it)` : l.shows
    // Told as letters under something, these would be put on top, where they are.
    const sunk = l.plain || !alike(l.shows, l.under) ? undefined : l.sunk
    const why = sunk ? `${Math.ceil(sunk.part * 100)}% of "${l.text}" at ${at(l)} lies on ${thingUnder(sunk, sight)} in the same colour` : `${ink} on ${l.under}, "${l.text}" at ${at(l)}`
    // Such a ground is another one at another width.
    note(check, inParts(have, MILLIONTHS), `contrast ${cutTo(have, 2)}, needs ${boundOf(check)}: ${why}${more}`, l.by, l.plain ? `${l.shows} on ${l.under}` : l.by, apcaCheck)
  }

  // A word that is wider than its line is told where it stands, and so is one that broke behind a closing mark. The others that would fit have one cause, and are told together.
  const cut = lines.flatMap(l => (l.cut ? [{ l, ...l.cut }] : [])), over = ({ wide, has }: Broken) => (has === null ? 0 : wide - has)
  if (cut.length < lines.length) note('cut', [0, 1], '', undefined)
  for (const here of Map.groupBy(cut, ({ l, word, has, joint }) => JSON.stringify([has === null ? joint && [at(l), word] : at(l), note.meantAt('cut', l.by)])).values()) {
    const worst = most(here, over), { l, word, wide, has, joint } = worst, those = here.length > 1 ? `${here.length} lines end inside a word, one of them` : 'a line ends'
    if (has === null && joint) note('cut', [here.length, 1], `${those} inside "${word}" at ${at(l)}; write ${joint[0]}&#8288;${joint[1]} to keep it whole`, l.by, `${at(l)} ${word}`)
    else if (has === null) note('cut', [here.length, 1], `${those} inside "${word}" at ${at(l)}; set word-break: ${KEPT_WHOLE}`, l.by, KEPT_WHOLE)
    else note('cut', [over(worst), 1], `"${word}" at ${at(l)} is broken over lines: it is ${wide}px wide and has ${has}px there`, l.by, at(l))
  }

  const words = lines.filter(l => !l.drawn && l.chars > 1)
  for (const same of Map.groupBy([...words, ...fields.filter(t => t.chars > 1)], l => JSON.stringify([l.size, HANGUL.test(l.text), note.meantAt('tiny', l.by)])).values()) {
    const l = same[0]!, check = HANGUL.test(l.text) ? 'tiny.hangul' : 'tiny', all = same.reduce((n, s) => n + s.chars, 0)
    note(check, inParts(l.size, HUNDREDTHS), `${l.size}px is too small to read: "${l.text}" at ${at(l)}, ${all} characters in all`, l.by, `${l.size}px`)
  }

  // A headline may be set to the side of the screen, or past it, on purpose.
  const gapOf = ({ ink: { x: left, w } }: Lettered) => { const right = facts.width - left - w; return !goesOn(facts) ? Math.min(left, right) : facts.back ? right : left }
  const aside = words.filter(l => l.shown && !l.rolls && l.size < LARGE && l.chars > 3).map(l => ({ l, gap: gapOf(l) })).filter(({ gap }) => gap >= 0)
  for (const here of Map.groupBy(aside, ({ l }) => note.meantAt('edge', l.by)).values()) {
    const { l, gap } = most(here, one => -one.gap)
    note('edge', inParts(gap, HUNDREDTHS), `"${l.text}" is ${gap < 1 ? 'at' : `${cutTo(gap, 1)}px from`} the edge of the screen at ${at(l)}`, l.by, at(l))
  }
  /** Each box that is too close to words, by the first of these. */
  const close = (check: Check, all: readonly Lettered[], of: (l: Lettered) => { readonly box: Boxed; readonly how: string } | undefined) => {
    const found = all.filter(l => l.chars > 1 && l.within === 1 && !l.rolls).flatMap(l => { const is = of(l); return is ? [{ l, ...is }] : [] })
    for (const here of Map.groupBy(found, ({ l, box }) => JSON.stringify([box.at, note.meantAt(check, l.by)])).values()) {
      const { l, box, how } = here[0]!, others = here.length > 1 ? `, and ${here.length - 1} more there` : ''
      note(check, [here.length, words.length], `${at(l)} "${l.text}" ${how} of ${boxOf(box.at, at(l))}${others}`, l.by, at(l))
    }
    if (words.length) note(check, [0, 1], '', undefined)
  }
  close('touch', clear, l => { const box = touched(l, sight); return box && { box, how: 'touches the side' } })
  close('touch.line', clear, l => stoodOn(l, sight))

  for (const here of Map.groupBy(blocks.filter(b => b.loose !== null), b => note.meantAt('loose', b.at)).values()) {
    const worst = most(here, b => b.loose!), others = here.length > 1 ? `, the widest of ${here.length} such texts` : ''
    note('loose', inParts(worst.loose!, HUNDREDTHS), `justified lines leave holes of ${worst.loose}em between words at ${worst.at}${others}`, worst.at)
  }
  for (const b of blocks.filter(b => b.wrapped && b.size >= LARGE && !b.vertical)) {
    const wide = b.rows.map(r => r.right - r.x), last = wide.pop() ?? 0, own = lines.filter(one => blocks[one.block] === b), l = own.at(-1)
    // The end of a word that is broken there is told as that.
    if (own.some(one => one.cut && one.row === wide.length - 1)) continue
    note('lone', inParts(last / Math.max(...wide), THOUSANDTHS), `the last line of a heading is only "${l?.text}" at ${b.at}`, b.at)
  }
}
