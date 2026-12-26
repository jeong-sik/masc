/** What the display says: who works now, and while a hand is on something, that thing. */

import type { Pull } from '../kit/hand'
import { flowOf } from '../kit/hand'
import { hold, whoStays } from '../kit/places'
import { spanOf, sumOf } from '../kit/words'
import type { Candle } from '../candle'
import type { Thing } from '../look'
import { DAY_SLOTS, directKeeper, isGone, type FlowScene, type SceneFlow, type SceneKeeper } from '../scene'
import { drawCreature, drawSmall } from '../kit/pixels/creature'
import { digitsWide, penAt, wordDots, type Dots, type FontOf } from '../kit/pixels/dots'
import { KOREAN, clamp, type Rect } from './type'

/** CSS pixels of one dot. */
export const DOT = 2
/** Black rim around the glass. */
export const GLASS_EDGE = 5

const PLAIN: FontOf = (size) => `600 ${size}px 'look-machine-dots', ${KOREAN}`
const LARGE: FontOf = (size) => `700 ${size}px ${KOREAN}`
/** A turn of this length has burnt the wax down. */
const BURNS_SEC = 2100
const ROOMY = 22
/** Shoulder to shoulder. */
const TIGHT = 12.5
const SMALL = 9
/** The second row of a choir looks over the heads of the first, lower where the words above are near. */
const behind = (down: number): number => down < 58 ? 8 : 13
/** The day of the whole machine stands right of the candles when the display is this wide. */
const VERY_WIDE = 560

/** Who stands on the display. Those who work hold their place from the left, those who rest from the right. */
export interface Seats { readonly work: readonly (string | null)[]; readonly rest: readonly (string | null)[]; readonly ended: ReadonlyMap<string, number>; /** Something was delivered: a wide display has room to show when. */ readonly day: boolean }

const stageOf = (across: number, day: boolean): number => day && across >= VERY_WIDE ? across - DAY_SLOTS * 5 - 26 : across
/** The words at the top are this wide at most. */
const WORDS = 262
const LARGE_PITCH = 50
const turning = (k: SceneKeeper): boolean => k.activity === 'turning'

export function seatsOf(scene: FlowScene, glass: Rect, unix: number, before: Seats | null): Seats {
  const { here, ended } = whoStays(scene.keepers, before?.work.filter((n) => n !== null) ?? [], before?.ended ?? new Map(), unix, turning)
  const day = scene.flows?.some((f) => (f.delivered ?? 0) > 0) === true
  const names = here.map((k) => k.name), held = hold(before?.work ?? [], names), most = Math.floor(stageOf(glass.w / DOT, day) / ROOMY)
  const work = held.slice(0, held.reduce((last, name, i) => name === null ? last : i + 1, 0))
  const free = roomForLarge(glass.w / DOT, day, work.length) ? Math.min(most, Math.floor(WORDS / ROOMY)) : Math.max(0, Math.floor((stageOf(glass.w / DOT, day) - work.length * (ROOMY + 4)) / ROOMY - 0.5)), idle = scene.keepers.filter((k) => !names.includes(k.name))
  const kept = (before?.rest ?? []).slice(0, free).map((name) => idle.some((k) => k.name === name) ? name : null)
  const rest = hold(kept, [...new Set([...kept.filter((name) => name !== null), ...idle.map((k) => k.name)])].slice(0, free))
  return { work, rest, ended, day }
}

/** Few work and the display is wide: they stand beside the words, twice as large. */
const roomForLarge = (across: number, day: boolean, count: number): boolean => across >= VERY_WIDE && count > 0 && count * LARGE_PITCH <= stageOf(across, day) - WORDS

interface Place extends Rect { readonly keeper: string; readonly x0: number; readonly foot: number; readonly small: boolean; readonly large?: boolean; /** One of two rows: burnt lower, so that the flames stay under the words. */ readonly choir?: boolean }

function placesIn(across: number, down: number, { work, rest, day }: Seats): readonly Place[] {
  const stage = stageOf(across, day), pitch = Math.min(ROOMY + 4, stage / Math.max(1, work.length)), small = pitch < TIGHT
  const place = (keeper: string | null, x: number, foot: number, w: number, h: number): Place[] => keeper === null ? [] : [{ keeper, x: x - w / 2, y: foot - h, w, h, x0: Math.round(x), foot, small }]
  if (roomForLarge(across, day, work.length)) {
    return [
      ...work.flatMap((keeper, i) => place(keeper, WORDS + (i + 0.5) * LARGE_PITCH, down - 1, LARGE_PITCH, down).map((p) => ({ ...p, large: true }))),
      ...rest.flatMap((keeper, i) => place(keeper, (i + 0.5) * ROOMY + 2, down - 1, ROOMY, 24)),
    ]
  }
  if (!small) {
    const wide = Math.min(ROOMY, pitch)
    return [
      ...work.flatMap((keeper, i) => place(keeper, (i + 0.5) * pitch + 1, down - 1, pitch, down - 24)),
      ...rest.flatMap((keeper, i) => place(keeper, stage - (i + 0.5) * wide - 2, down - 1, wide, 24)),
    ]
  }
  const line = Math.ceil(work.length / 2), step = Math.max(SMALL, (stage - 8) / (line + 0.5))
  if (step >= TIGHT) {
    const at = (i: number) => (i % line + (i < line ? 1 : 0.5)) * step + 3
    return work.flatMap((keeper, i) => place(keeper, at(i), down - 1 - (i < line ? behind(down) : 0), step, 30).map((p) => ({ ...p, small: false, choir: true })))
  }
  return work.flatMap((keeper, i) => place(keeper, (i % line + 0.5) * step, i < line ? down - 16 : down - 1, step, 15))
}

/** Where each candle stands, in pixels of the stage, for a hand that points at it. */
export function candleSlots(glass: Rect, seats: Seats): readonly (Rect & { readonly keeper: string })[] {
  return placesIn(glass.w / DOT, glass.h / DOT, seats).map(({ keeper, x, y, w, h }) => ({ keeper, x: glass.x + x * DOT, y: glass.y + y * DOT, w: w * DOT, h: h * DOT }))
}

export interface Talk {
  readonly scene: FlowScene
  readonly seats: Seats
  readonly unix: number
  readonly tick: number
  readonly lit: Thing | null
  readonly pull: Pull | null
  readonly candle: (keeper: string) => Candle | null
}

const waxOf = (k: SceneKeeper | undefined, unix: number): number => k?.turnStartedAt == null ? 1 : 1 - clamp(0, (unix - k.turnStartedAt) / BURNS_SEC, 1)
const two = (n: number): string => String(n).padStart(2, '0')

/** The largest of these sizes in which the words fit, cut with an ellipsis when none does. What stands before and after them is never cut. */
function sayFitting(dots: Dots, text: string, x: number, y: number, room: number, sizes: readonly number[], font: FontOf, before = '', after = ''): number {
  const whole = before + text + after, size = sizes.find((s) => wordDots(whole, s, font).w <= room)
  if (size !== undefined) return dots.say(whole, x, y, size, font)
  const last = sizes.at(-1) ?? 14, letters = [...text], cut = (most: number) => `${before}${letters.slice(0, most).join('').trimEnd()}…${after}`
  if (wordDots(cut(0), last, font).w > room) return 0
  let low = 0, high = letters.length
  while (low < high) { const mid = Math.ceil((low + high) / 2); if (wordDots(cut(mid), last, font).w <= room) low = mid; else high = mid - 1 }
  return dots.say(cut(low), x, y, last, font)
}

function bars(dots: Dots, day: readonly (number | null)[], x: number, foot: number, high: number, w: number): void {
  const most = Math.max(1, ...day.map((n) => n ?? 0))
  day.forEach((n, i) => {
    if (n === null) return
    const h = n === 0 ? 0 : Math.max(1, Math.round(n / most * high))
    for (let y = 0; y < high; y += 2) dots.fill(x + i * w, foot - 1 - y, w - 1, 1, 'ghost')
    dots.fill(x + i * w, foot - h, w - 1, h)
  })
}

/** The line at the top: its words, and numbers in digits. */
interface Line { readonly size: number; readonly w: number; readonly parts: readonly { readonly text: string; readonly digits?: true; readonly after: number }[] }
const THICK = 4
const lineWide = ({ size, w, parts }: Line): number => parts.reduce((all, { text, digits, after }) => all + after + (digits ? digitsWide(text, w, THICK) : wordDots(text, size, PLAIN).w), 0)

function idleScreen(dots: Dots, { scene, seats, unix, tick, candle }: Talk): void {
  const { across, down } = dots, roomy = across >= 340, high = down >= 58 ? 21 : 18, foot = high
  const works = scene.keepers.filter(turning).length, unseen = scene.keepers.filter((k) => k.activity === 'unobserved').length, owed = sumOf(scene.keepers.map((k) => k.backlog))
  // Who is down was read. When nothing else was, nobody can say how many work.
  const blind = unseen > 0 && scene.keepers.every((k) => k.activity === 'unobserved' || k.activity === 'down')
  const lineIn = (size: number, w: number, gap: number, end: string): Line => ({ size, w, parts: blind ? [{ text: `${scene.keepers.length}명이 일하는지 모릅니다`, after: 0 }] : [
    { text: String(works), digits: true, after: 4 }, { text: `/${scene.keepers.length - unseen}명${end}`, after: gap },
    ...unseen > 0 ? [{ text: `${unseen}명 모름`, after: gap }] : [],
    ...owed === null ? [] : [{ text: '밀린 일', after: 5 }, { text: String(owed.n), digits: true as const, after: 2 }, ...owed.least ? [{ text: '+', after: 0 }] : []],
  ] })
  const at = new Date(unix * 1000), time = `${two(at.getHours())}:${two(at.getMinutes())}`, tw = roomy ? 11 : 9, clock = across - 3 - digitsWide(time, tw, 3)
  const small = lineIn(14, 11, 9, '이 일합니다'), beside = [...roomy ? [lineIn(16, 13, 16, '이 일합니다')] : [], small].find((line) => 3 + lineWide(line) + 9 <= clock)
  // Where the line needs the room of the time, the time goes: the round clock on the desk tells it too.
  const line = beside ?? (3 + lineWide(small) <= across ? small : lineIn(14, 11, 9, ''))
  let x = 3
  for (const { text, digits, after } of line.parts) x = (digits ? dots.digits(text, x, 2, line.w, high, THICK) : x + dots.say(text, x, foot, line.size, PLAIN)) + after
  if (beside !== undefined) {
    dots.digits(time, clock, 2, tw, high, 3)
    const said = `디스크 ${scene.diskPct}%`
    if (scene.diskPct !== null && x + 18 + wordDots(said, line.size, PLAIN).w <= clock - 15) dots.say(said, clock - 15, foot, line.size, PLAIN, 'right')
  }
  const stage = stageOf(across, seats.day)
  dots.fill(0, down - 1, stage, 1)
  const byName = new Map(scene.keepers.map((k) => [k.name, k]))
  for (const { keeper, x0, foot: base, small, large, choir } of placesIn(across, down, seats)) {
    const k = byName.get(keeper), lit = k?.activity === 'turning', pose = { wax: waxOf(k, unix) * (choir === true ? 0.35 : 1), lit, tick: tick + x0 }
    const hop = lit && choir !== true && (tick + x0) % 5 === 0 ? 1 : 0
    if (large === true) drawCreature(penAt(dots, 0, 0, 2), x0 / 2, base / 2, candle(keeper), { ...pose, wax: pose.wax * 0.5 })
    else if (small) { dots.fill(Math.round(x0) - 5, base, 10, 1); drawSmall(penAt(dots, 0, 0, 1), x0, base, candle(keeper), pose) } else drawCreature(penAt(dots, 0, 0, 1), x0, base - hop, candle(keeper), pose)
  }
  if (stage < across) bars(dots, dayOfAll(scene), across - DAY_SLOTS * 5 - 4, down - 2, down - 30, 5)
}

/** What all flows delivered in each half hour. Null where none of them was counted. */
export function dayOfAll(scene: FlowScene): readonly (number | null)[] {
  return Array.from({ length: DAY_SLOTS }, (_, i) => {
    const known = (scene.flows ?? []).flatMap((f) => f.day?.[i] ?? [])
    return known.length === 0 ? null : known.reduce((all, n) => all + n, 0)
  })
}

const arrow = (dots: Dots, x: number, y: number): void => { dots.fill(x, y, 12, 2); for (let i = 0; i < 5; i++) dots.fill(x + 11 + i, y - 4 + i, 1, 10 - i * 2) }

/** Personal addresses stand as candles. Groups keep their name even with one member. */
export function reachedBy({ receivers }: SceneFlow): { readonly keepers: readonly string[]; readonly others: readonly { readonly title: string; readonly gone: boolean }[] } {
  const ends = [...new Map(receivers.map(({ end }) => [end.key, end])).values()]
  return { keepers: [...new Set(ends.flatMap((end) => directKeeper(end) ?? []))],
    others: ends.filter((end) => directKeeper(end) === undefined).map((end) => ({ title: end.title, gone: isGone(end) })) }
}

/** The least room for the first of the places that have no candle. */
const NAMED = 74

function flowScreen(dots: Dots, flow: SceneFlow, { tick, candle }: Talk): void {
  const { across, down } = dots, wide = across >= 340 ? 3 : 2, right = across - DAY_SLOTS * wide - 4
  const total = flow.delivered === null ? '' : String(flow.delivered), space = total.length * 14
  const w = sayFitting(dots, flow.name, 4, 23, right - 14 - space, [24, 21, 18, 16], LARGE)
  if (total !== '') dots.digits(total, w + 14, 4, 11, 19, 3)
  if (flow.day !== null) bars(dots, flow.day, right, down - 2, down - 6, wide)
  const { keepers, others: [other, ...further] } = reachedBy(flow), from = flow.lines[0]?.from
  if (flow.lost !== null || !flow.on) { sayFitting(dots, flow.lost === null ? '꺼져 있습니다' : `못 받음 · ${flow.lost.why}`, 4, down - 9, right - 14, [15, 13], PLAIN); return }
  let x = 4
  const sender = from === undefined ? undefined : directKeeper(from)
  if (sender !== undefined) { drawCreature(penAt(dots, 0, 0, 1), 14, down - 1, candle(sender), { wax: 0.5, lit: true, tick }); x = 28 } else if (from !== undefined) x += sayFitting(dots, from.title, 4, down - 9, across >= 340 ? 112 : 76, [15, 13], PLAIN) + 5
  if (flow.receivers.length === 0) { dots.say('받는 곳이 없습니다', x + 6, down - 9, 15, PLAIN); return }
  arrow(dots, x, down - 15)
  x += 20
  const room = right - 8 - x - (other === undefined ? 0 : NAMED), most = Math.max(1, Math.floor(room / 20)), shown = keepers.slice(0, keepers.length > most ? most - 1 : most)
  shown.forEach((name, i) => { drawCreature(penAt(dots, 0, 0, 1), x + 9 + i * 21, down - 1, candle(name), { wax: 0.45, lit: true, tick: tick + i }) })
  dots.fill(x - 2, down - 1, shown.length * 21, 1)
  x += shown.length * 21
  if (keepers.length > shown.length) x += dots.say(`+${keepers.length - shown.length}`, x, down - 6, 14, PLAIN) + 5
  if (other === undefined) return
  const left = right - 12 - x, after = further.length === 0 ? '' : ` 외 ${further.length}곳`
  const before = !other.gone ? '' : wordDots(`목록에 없는 ${other.title}${after}`, 13, PLAIN).w <= left ? '목록에 없는 ' : '없는 '
  sayFitting(dots, other.title, x + 2, down - 9, left, [15, 13], PLAIN, before, after)
}

const doingOf = (k: SceneKeeper, unix: number, asks: boolean): string => {
  if (asks) return '답을 기다립니다'
  switch (k.activity) {
    case 'turning': { const { n, unit } = spanOf(unix - (k.turnStartedAt ?? unix)), long = k.turnStartedAt === null ? '일합니다' : `${n}${unit}째`; return [long, k.doing, k.tool].filter((s) => s !== null).join(' ') }
    case 'down': return '멈춰 있습니다'
    case 'unobserved': return '상태를 모릅니다'
    case 'idle': case 'resting': return '쉽니다'
  }
}

function keeperScreen(dots: Dots, k: SceneKeeper, { scene, unix, tick, candle }: Talk): void {
  const { across, down } = dots
  drawCreature(penAt(dots, 0, 0, 2), 14, Math.floor(down / 2) - 0.5, candle(k.name), { wax: 0.35 * waxOf(k, unix), lit: k.activity === 'turning', tick })
  let right = across - 4
  if (k.backlog !== null && k.backlog > 0) { const text = String(k.backlog); right -= text.length * 13 - 2; dots.digits(text, right, 3, 11, 18, 3); right -= dots.say('대기', right - 5, 18, 15, PLAIN, 'right') + 14 }
  if (k.contextPct !== null) right -= dots.say(`컨텍스트 ${k.contextPct}%`, right, 18, 14, PLAIN, 'right') + 12
  sayFitting(dots, k.name, 62, 20, right - 62, [21, 19, 17, 15], LARGE)
  sayFitting(dots, doingOf(k, unix, scene.asks?.some((a) => a.keeper === k.name) === true), 62, Math.round(down * 0.63), across - 68, [15], PLAIN)
  const words = (k.tail ?? k.task ?? '').replace(/[`*#_]+/g, '').replace(/\s+/g, ' ').trim()
  if (words !== '') sayFitting(dots, words, 62, down - 5, across - 68, [14], PLAIN)
  else if (k.turns !== null) bars(dots, k.turns, across - DAY_SLOTS * 4 - 4, down - 3, down - 28, 4)
}

function pullScreen(dots: Dots, pull: Pull, { scene, tick, candle }: Talk): void {
  const { across, down } = dots, id = flowOf(pull.grip), flow = scene.flows?.find((f) => f.id === id), half = Math.round(across * 0.4)
  sayFitting(dots, flow?.name ?? '', 5, Math.round(down * 0.62), half - 12, [26, 22, 18, 16], LARGE)
  arrow(dots, half, Math.round(down / 2))
  if (pull.over === null) { for (let i = 0; i < 3; i++) dots.fill(half + 30 + i * 13, Math.round(down / 2) - 3, 6, 6, tick % 3 === i ? 'ink' : 'mid'); return }
  drawCreature(penAt(dots, 0, 0, 2), Math.round((half + 50) / 2), Math.floor(down / 2) - 0.5, candle(pull.over), { wax: 0.3, lit: pull.refusal === null, tick })
  const x = half + 82
  sayFitting(dots, pull.over, x, pull.refusal === null ? Math.round(down * 0.6) : 25, across - x - 4, [24, 21, 18, 15], LARGE)
  if (pull.refusal !== null) sayFitting(dots, pull.refusal, x, down - 12, across - x - 4, [15, 13], PLAIN)
}

export function drawDisplay(dots: Dots, talk: Talk): void {
  dots.clear()
  const { scene, lit, pull } = talk
  if (pull !== null) { pullScreen(dots, pull, talk); return }
  const keeper = lit === null || lit.kind === 'flow' ? null : lit.kind === 'keeper' ? lit.id : scene.asks?.find((a) => a.id === lit.id)?.keeper ?? null
  const k = keeper === null ? undefined : scene.keepers.find((other) => other.name === keeper), flow = lit?.kind === 'flow' ? scene.flows?.find((f) => f.id === lit.id) : undefined
  if (k !== undefined) keeperScreen(dots, k, talk)
  else if (flow !== undefined) flowScreen(dots, flow, talk)
  else idleScreen(dots, talk)
}
