/** What is said beside the water: how much waits before a Keeper, and what did not arrive. It stands wherever there is room for the words. */

import { amount, spanOf, type Measure } from '../kit/words'
import { shapeOf } from './candle'
import type { Area } from './easel'
import { FONT } from './faces'
import { LABEL_GAP } from './names'
import type { Plan } from './plan'
import type { Stand } from './shore'
import type { Stream } from './streams'

export interface Mark {
  readonly key: string
  readonly stream: Stream
  readonly area: Area
  readonly size: number
  /** It ends at its place instead of beginning there. */
  readonly end: boolean
  readonly says: (unix: number) => readonly string[]
  /** Nobody came for it yet. What somebody works on is written in the colour of its water. */
  readonly red: boolean
}

const LINE = 1.05
export const span = (seconds: number): string => { const { n, unit } = spanOf(seconds); return `${n}${unit}` }
export const flameTop = ({ lot, keeper }: Stand, candle: Plan['candle']): number => { const looks = candle(keeper.name); return lot.foot - (shapeOf(looks, keeper.activity).h + 4 + 18 * (looks?.flameSize ?? 1)) * lot.u }
const RISE = 0.72
/** The smoke of a candle is as long as its turn has lasted, up to where it would reach those behind it. */
export const smokeOf = (stand: Stand, unix: number, candle: Plan['candle']): number => {
  const { lot, keeper } = stand, minutes = keeper.turnStartedAt === null ? 0 : Math.max(0, unix - keeper.turnStartedAt) / 60
  return Math.max(10, Math.min(lot.row === 'near' ? 76 : 50, (flameTop(stand, candle) - lot.sky - 18) / RISE, 12 + minutes * 2.05))
}
/** Where the time of a turn stands: at the end of its smoke. */
export const timeAt = (stand: Stand, unix: number, candle: Plan['candle']): number => flameTop(stand, candle) - smokeOf(stand, unix, candle) * RISE


const CELL = 10
/** So far from its middle a blot is beside the words. */
const BLOT = 13
/** Where water runs, in squares: how much of it lies under an area. */
export function waterUnder(streams: readonly Stream[]): (area: Area) => number {
  const wet = new Set<string>()
  for (const { line, width } of streams) for (const [i, [x, y]] of line.points.entries()) if (i % 2 === 0) {
    const half = Math.ceil(width / 2 / CELL) * CELL
    for (let dx = -half; dx <= half; dx += CELL) wet.add(`${Math.floor((x + dx) / CELL)},${Math.floor(y / CELL)}`)
  }
  return ({ x, y, w, h }) => {
    let sum = 0
    for (let i = Math.floor(x / CELL); i <= Math.floor((x + w) / CELL); i++) for (let j = Math.floor(y / CELL); j <= Math.floor((y + h) / CELL); j++) if (wet.has(`${i},${j}`)) sum++
    return sum
  }
}

/** What stands on the shore and may not be covered: a candle, its name and what is counted under it, and with a time its flame and smoke. */
export function bodiesOf({ stands, candle, names }: Pick<Plan, 'stands' | 'candle' | 'names'>, unix: number | null): readonly Area[] {
  return [...stands.values()].flatMap((s): Area[] => {
    if (s.lot.row === 'boat') return []
    const { a, h } = shapeOf(candle(s.keeper.name), s.keeper.activity), { x, foot, u } = s.lot, top = flameTop(s, candle), lit = s.keeper.activity === 'turning'
    const name = names.get(s.keeper.name), under = foot + LABEL_GAP
    return [...(name === undefined ? [] : [{ x: x - name.w / 2 - 2, y: under - 2, w: name.w + 4, h: name.h + 2 }, ...(s.keeper.backlog === 0 ? [] : [{ x: x - 24, y: under + name.h, w: 48, h: 22 }])]), { x: x - (a + 2) * u, y: foot - (h + 4) * u, w: (a + 2) * 2 * u, h: (h + 4) * u }, ...(lit ? [{ x: x - 9 * u, y: top, w: 18 * u, h: 30 * u }, ...(unix === null ? [] : [{ x: x - 20, y: timeAt(s, unix, candle) - 22, w: 40, h: 24 }])] : [])]
  })
}

export function marksOf({ left: lefts, stands, room, streams }: Pick<Plan, 'left' | 'stands' | 'room' | 'streams'>, taken: readonly Area[], under: (area: Area) => number, unix: number, measure: Measure): readonly Mark[] {
  const full: Area[] = [...taken, ...lefts.flatMap(({ stream }): Area[] => { const blot = stream.points.at(-1); return blot === undefined ? [] : [{ x: blot[0] - BLOT * 0.8, y: blot[1] - BLOT * 0.8, w: BLOT * 1.6, h: BLOT * 1.6 }] })]
  const free = (one: Area) => one.x > 2 && one.x + one.w < room.w - 2 && one.y > 2 && full.every((f) => one.x > f.x + f.w || f.x > one.x + one.w || one.y > f.y + f.h || f.y > one.y + one.h)
  /** The place beside a point that costs least: dry before wet, near before far, all words before some, large before small. */
  const put = (key: string, stream: Stream, bx: number, by: number, reach: number, right: boolean, large: number, ways: readonly Mark['says'][], red: boolean): Mark | null => {
    let best: Mark | null = null, least = Infinity
    for (const [short, says] of ways.entries()) for (const [less, part] of [1, 0.8, 0.65].entries()) {
      const size = Math.max(12, large * part), lines = says(unix), w = Math.max(...lines.map((l) => measure(l, FONT.pen(size)))) + 2, h = lines.length * size * LINE
      const beside = [reach, reach * 1.6].flatMap((away) => right ? [bx + away, bx - away - w] : [bx - away - w, bx + away])
      const all = [...[0.5, 0, 1, -0.6, 1.6, -1.2, 2.2].flatMap((up) => beside.map((x): Area => ({ x, y: by - h * up, w, h }))), ...beside.slice(0, 2).map((x): Area => ({ x: x < bx ? bx - w + 2 : bx - 2, y: by - reach - h, w, h }))]
      for (const [at, area] of all.entries()) {
        const cost = short * 34 + less * 6 + at * 0.5
        if (cost >= least || !free(area)) continue
        const sum = cost + under(area) * 3
        if (sum < least) { least = sum; best = { key, stream, area, size, says, end: area.x + w / 2 < bx, red } }
      }
    }
    if (best !== null) full.push(best.area)
    return best
  }
  // What was lost has the first choice: it is the rarest and the least expected.
  const lost = streams.flatMap((stream): readonly Mark[] => {
    const { tear } = stream
    if (tear === null) return []
    const says = (now: number) => ['못 받음', `${span(now - tear.lost.at)} 전`], reach = stream.width / 2 + 17
    const made = put(`lost ${stream.key}`, stream, tear.x, tear.y, reach, true, 17, [says, () => ['못 받음']], true)
    return made === null ? [] : [made]
  })
  return [...lost, ...lefts.flatMap((left): readonly Mark[] => {
    const stand = stands.get(left.keeper), blot = left.stream.points.at(-1)
    // Those aboard lie too close to each other for words.
    if (stand === undefined || blot === undefined || stand.lot.row === 'boat') return []
    const { lot } = stand, count = `${amount(left.count)}건`, { oldestAt } = left, large = lot.heavy ? 21 : lot.row === 'near' ? 17 : 14, short = () => [count]
    // How long it lies there says that nobody came for it, so it is not said of work that a running turn took.
    const long = left.taken ? () => [count, '작업 중'] : oldestAt === null ? short : (now: number) => [count, `${span(now - oldestAt)}째`]
    // Where there is no room for words the blot has to do, and what is written under the name.
    const made = put(`left ${left.keeper}`, left.stream, blot[0], blot[1], BLOT * Math.max(1, lot.u * 0.8), blot[0] > lot.x, large, lot.row === 'bank' ? [short] : [long, short], !left.taken)
    return made === null ? [] : [made]
  })]
}
