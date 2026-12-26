// What can keep somebody from reading the words of a drawing.
import { distance, fromHex, type Rgb, toRgb } from '../colour.ts'
import { inParts } from '../share.ts'
import { type Check, HUNDREDTHS, limitLow, MILLIONTHS, type Notes, type Sight, THOUSANDTHS } from './checks.ts'
import type { Lettered } from './ink.ts'
import type { Facts, Line } from './page.ts'

const luminance = ([r, g, b]: Rgb) => {
  const one = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
  return 0.2126 * one(r) + 0.7152 * one(g) + 0.0722 * one(b)
}
const known = new Map<string, number>()
const lightOf = (hex: string) => {
  let l = known.get(hex)
  if (l === undefined) { l = luminance(toRgb(fromHex(hex)!)); known.set(hex, l) }
  return l
}
/** By WCAG 2.2, from 1 to 21. */
export const ratio = (one: string, other: string): number => {
  const a = lightOf(one), b = lightOf(other)
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

// WCAG 2.2: 1.4.3, with large text at 24px, or 18.66px when bold.
const LARGE = 24, LARGE_BOLD = 18.66, BOLD = 700
const isLarge = ({ size, weight }: Pick<Line, 'size' | 'weight'>): boolean => size >= LARGE || (size >= LARGE_BOLD && weight >= BOLD)
const TOUCHES_BOX = 2.5
// Letters filled with a picture or a gradient have no ink of their own to read.
const FAINTEST = 0.05
const ALMOST = 0.02     // In OKLab: nobody sees where one ends and the other begins.
const alike = (one: string, other: string) => distance(toRgb(fromHex(one)!), toRgb(fromHex(other)!)) < ALMOST
const HANGUL = /[\u3130-\u318f\uac00-\ud7a3]/

type Boxed = Facts['boxes'][number]
const beside = (a: { y: number; h: number }, b: { y: number; h: number }) => Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y) > Math.min(a.h, b.h) * 0.6

/** The box whose side the text touches, where that side can be seen. */
function touched(l: Line, boxes: readonly Boxed[]): Boxed | undefined {
  const sides = [l.ink.x, l.ink.x + l.ink.w]
  return boxes.find(b => {
    if (b.inline || b.w < l.h || !beside(l, b)) return false
    const [, right, , left] = b.border
    return ([[b.x, left], [b.x + b.w, right]] as const).some(([x, line]) => {
      if (!sides.some(s => Math.abs(s - x) <= TOUCHES_BOX)) return false
      if (line > 0) return true
      if (b.fill === null || (b.on !== null && alike(b.fill, b.on))) return false
      // Cells of one colour, side by side, show no side between them.
      return !boxes.some(o => o !== b && o.fill === b.fill && beside(o, b) && (Math.abs(o.x - x) < 1.5 || Math.abs(o.x + o.w - x) < 1.5) && (o.x < x - 2 !== b.x < x - 2))
    })
  })
}

/** A pale figure behind the words is part of the ground, not something to read. */
const PALE = 1.7
const isGround = (l: Lettered) => l.drawn && ratio(l.shows, l.under) < PALE

const cutTo = (value: number, digits: number) => Math.floor(value * 10 ** digits) / 10 ** digits
const times = (n: number) => (n > 1 ? `, ${n}x` : '')
const most = <T>(list: readonly T[], of: (one: T) => number): T => list.reduce((a, b) => (of(b) > of(a) ? b : a))

export function measureWords({ facts, lines, meetings }: Sight, note: Notes): void {
  const { blocks } = facts, at = (l: Line) => blocks[l.block]!.at
  /** Each element by its worst line, and all those where the number is 0 in one. */
  const each = <T extends Lettered>(check: Check, all: readonly T[], of: (l: T) => number, fine: number, say: (worst: T) => string) => {
    let well = false
    for (const [place, here] of Map.groupBy(all, at)) { const worst = most(here, of), value = inParts(of(worst), fine); if (value[0] > 0) note(check, value, say(worst), place); else well = true }
    if (well) note(check, [0, 1], '', undefined)
  }
  each('clipped', lines, l => l.lost, HUNDREDTHS, l => `${l.lost}px of "${l.text}" cannot be seen: its box ends there, at ${at(l)}`)
  const seen = lines.filter(l => l.shown && !l.drawn && l.strength > FAINTEST)
  const covered = seen.filter((l): l is Lettered & { readonly covered: number } => l.covered !== null)
  each('covered', covered, l => l.covered, HUNDREDTHS, l => `something lies over "${l.text}" at ${at(l)} and hides ${Math.round(l.covered * 100)}% of it`)
  if (covered.length < seen.length) {
    const skipped = seen.filter(l => l.covered === null)
    const noPoints = skipped.filter(l => l.points.length === 0).length
    const other = skipped.length - noPoints
    const reasons = [
      ...(noPoints ? [`${noPoints} could not be re-set on canvas`] : []),
      ...(other ? [`${other} had too few distinct ink points to separate from ground`] : []),
    ]
    note.missed('covered', skipped.length, reasons.join('; '))
  }
  each('outside', seen, l => (l.out?.by ?? 0) / l.size, HUNDREDTHS, l => `"${l.text}" at ${at(l)} sticks out of ${l.out!.box} by ${l.out!.by}px`)

  // Letters of two elements that lie on each other, and lines of one element that are set too tight.
  const on = new Map<string, { say: string; part: number }>(), tight = new Map<number, { say: string; needs: number; part: number; places: number }>()
  for (const { upper, lower, deep, part } of meetings) {
    const a = lines[upper]!, b = lines[lower]!
    if (isGround(a) || isGround(b)) continue
    if (a.block !== b.block) {
      const before = on.get(at(b))
      if (!before || part > before.part) on.set(at(b), { say: `"${b.text}" lies on "${a.text}" at ${at(b)}`, part })
      continue
    }
    const { lead } = blocks[b.block]!, before = tight.get(b.block), places = (before?.places ?? 0) + 1
    // The line height that would clear them, in em.
    const needs = Math.ceil(((b.y - a.y + deep) / b.size) * 100) / 100
    const say = `"${a.text}" and "${b.text}"; ${lead === null ? 'they need' : `line height ${lead} is too small, they need`} ${needs}`
    tight.set(b.block, { ...(before && before.needs >= needs ? before : { say, needs }), places, part: Math.max(before?.part ?? 0, part) })
  }
  const measurable = lines.filter(l => !isGround(l)), measuredOverlap = measurable.filter(l => l.points.length > 0)
  for (const [place, { say, part }] of on) note('overlap', inParts(part, THOUSANDTHS), say, place)
  if (measuredOverlap.length) note('overlap', [0, 1], '', undefined)
  if (measuredOverlap.length < measurable.length) note.missed('overlap', measurable.length - measuredOverlap.length, 'could not be re-set on canvas to check overlap')

  const byBlock = Map.groupBy(measurable, l => l.block)
  let measuredTightBlocks = 0, unmeasuredTightLines = 0
  for (const [index, block] of blocks.entries()) {
    if (block.rows.length <= 1) continue
    const here = byBlock.get(index) ?? [], set = here.filter(l => l.points.length > 0).length
    if (set >= 2) measuredTightBlocks++
    unmeasuredTightLines += here.length - set
  }
  for (const [block, { say, places, part }] of tight) { const place = blocks[block]!.at; note('tight', inParts(part, THOUSANDTHS), `the lines of ${place} run into each other${times(places)}: ${say}`, place) }
  if (measuredTightBlocks > 0) note('tight', [0, 1], '', undefined)
  if (unmeasuredTightLines > 0) note.missed('tight', unmeasuredTightLines, 'could not be re-set on canvas to check line spacing')

  // Words in the same colours are told once, by the ones that take the most room.
  const read = seen.filter(l => (l.covered ?? 0) < 1), room = (l: Line) => l.size * l.size * l.chars
  for (const same of Map.groupBy(read, l => JSON.stringify([l.shows, l.under, isLarge(l), note.meantAt('contrast', at(l))])).values()) {
    const l = most(same, room), have = ratio(l.shows, l.under), large = isLarge(l), check = large ? 'contrast.large' : 'contrast'
    note(check, inParts(have, MILLIONTHS), `contrast ${cutTo(have, 2)}, needs ${limitLow(check)}: ${l.shows} on ${l.under}, "${l.text}" at ${at(l)}${same.length > 1 ? ` and ${same.length - 1} more lines` : ''}`, at(l), `${l.shows} on ${l.under}`)
  }
  const faintShown = lines.filter(l => l.shown && !l.drawn && l.strength <= FAINTEST)
  if (faintShown.length) note.missed('contrast', faintShown.length, 'transparent or gradient ink (such as background-clip: text or SVG gradient) has no single colour')
  const hiddenShown = lines.filter(l => l.shown && l.drawn)
  if (hiddenShown.length) note.missed('contrast', hiddenShown.length, 'visible text inside aria-hidden or role="img" was skipped')

  const own = lines.filter(l => !l.drawn), words = own.filter(l => l.chars > 1)
  for (const [why, here] of Map.groupBy(own, l => note.meantAt('cut', at(l)))) {
    const cut = here.filter(l => l.cut), first = cut[0]
    if (first) note('cut', [cut.length, 1], `${cut.length > 1 ? `${cut.length} lines end` : 'a line ends'} inside a word: "${first.text}|" at ${at(first)}; set word-break: keep-all`, why === undefined ? undefined : at(first))
    else note('cut', [0, 1], '', undefined)
  }
  for (const same of Map.groupBy(words, l => JSON.stringify([l.size, HANGUL.test(l.text), note.meantAt('tiny', at(l))])).values()) {
    const l = same[0]!, hangul = HANGUL.test(l.text)
    note(hangul ? 'tiny.hangul' : 'tiny', inParts(l.size, HUNDREDTHS), `${l.size}px is too small to read: "${l.text}" at ${at(l)}, ${same.reduce((n, s) => n + s.chars, 0)} characters in all`, at(l), `${l.size}px`)
  }

  // A headline may be set to the side of the screen, or past it, on purpose.
  const aside = words.filter(l => l.shown && l.size < LARGE && l.chars > 3).map(l => ({ l, gap: Math.min(l.ink.x, facts.width - l.ink.x - l.ink.w) })).filter(({ gap }) => gap >= 0)
  if (aside.length) { const { l, gap } = most(aside, one => -one.gap); note('edge', inParts(gap, HUNDREDTHS), `"${l.text}" is ${gap < 1 ? 'at' : `${Math.round(gap)}px from`} the edge of the screen at ${at(l)}`, at(l)) }
  const touching = Map.groupBy(words.filter(l => l.within === 1).flatMap(l => { const box = touched(l, facts.boxes); return box ? [{ l, box }] : [] }), t => t.box)
  for (const [box, [first, ...more]] of touching) note('touch', [more.length + 1, words.length], `"${first!.l.text}" touches the side of ${box.at}${more.length ? `, and ${more.length} more there` : ''}`, at(first!.l))
  if (words.length) note('touch', [0, 1], '', undefined)

  for (const here of Map.groupBy(blocks.filter(b => b.loose !== null), b => note.meantAt('loose', b.at)).values()) {
    const worst = most(here, b => b.loose!)
    note('loose', inParts(worst.loose!, HUNDREDTHS), `justified lines leave holes of ${worst.loose}em between words at ${worst.at}${here.length > 1 ? `, the widest of ${here.length} such texts` : ''}`, worst.at)
  }
  for (const b of blocks) {
    const last = b.rows.at(-1), l = lines.findLast(one => blocks[one.block] === b)
    if (b.rows.length > 1 && last && l && b.size >= LARGE && !b.vertical) note(b.hangul ? 'lone.hangul' : 'lone', [last.chars, 1], `the last line of a heading is only "${l.text.split(' ').at(-1)}" at ${b.at}`, b.at)
  }
}
