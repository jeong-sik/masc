/** The plan as things to paint, in the order in which they lie over each other. */

import type { Lighting } from '../kit/lighting'
import { randomOf } from '../kit/seeds'
import type { SceneKeeper } from '../scene'
import type { Item } from './board'
import { clamp, FAR_INK, lerp, SOOT, Strokes, type Point } from './brush'
import { paintBlot, paintCandle, shapeOf, type Mood } from './candle'
import type { Area, Art } from './easel'
import { FONT } from './faces'
import { numberWidth, tallyWidth, writeNumber, writeTally } from './figures'
import { CINNABAR, DUST, INDIGO, inkOf, pigmentOf, VERMILION, writingInk } from './inks'
import { paintMountain, paintShadow } from './mountains'
import { LABEL_GAP, type NameOn } from './names'
import type { Plan } from './plan'
import { heavyNumber, type Boat, type Stand } from './shore'
import { partOf, poolRoom, type Stone } from './streams'
import { isLocked } from './titles'

/** A thing to paint, and whether it is lit when that is lit. */
export interface Thingy { readonly item: Item; readonly lit: (l: Lighting) => boolean; /** How strong it is while nothing is lit. */ readonly plain: number }

const EARTH = inkOf('#a98a5e'), STONE = inkOf('#8f8a80'), REED = inkOf('#4d7336')
/** More strokes than this nobody counts: then the number is written instead. */
const MOST_STROKES = 19
const LEAST_TALLY = 10
/** The upper edge of a boat, in parts of its length and in pixels. */
const RAIL: readonly Point[] = [[-0.05, -14, 0.7], [0.1, -1, 1.1], [0.34, 4, 0.9], [0.68, 4, 0.9], [0.9, -4, 1], [1.05, -19, 0.6]]
/** So wide is the mist under what is counted below a name. */
const COUNTED = 40

export const moodOf = (keeper: SceneKeeper): Mood => {
  switch (keeper.activity) {
    case 'turning': return 'lit'
    case 'idle':
    case 'resting': return 'asleep'
    case 'down': return 'fallen'
    case 'unobserved': return 'bare'
  }
}

const over = (a: Area, b: Area) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h

/** It grows in steps while it waits, so that it is not painted anew each second. */
const blotSize = (seconds: number, u: number) => (5 + 2.4 * Math.floor(Math.log2(1 + Math.max(0, seconds) / 60) * 1.6) / 1.6) * clamp(u / 1.5, 0.7, 1.25)

export function pictureOf(plan: Plan, unix: number): readonly Thingy[] {
  const { room, candle } = plan, { k, foot } = room, lateBy = new Map(plan.left.flatMap((l) => l.taken ? [] : [[l.keeper, l.count]])), all: Thingy[] = [], always = () => true
  const put = (item: Item, lit: Thingy['lit'] = always, plain = 1) => { all.push({ item, lit, plain }) }
  const picture = (key: string, look: unknown, area: Area, paint: () => Art, lit?: Thingy['lit'], more: { readonly veil?: readonly number[]; readonly takes?: number; readonly fine?: number } = {}) => put({ kind: 'picture', key, look: JSON.stringify([look, area]), area, paint, ...more }, lit)
  /** A number with the room its wet edge, its drops and a comma need. */
  const around = (x: number, y: number, w: number, high: number): Area => { const m = 8 + high * 0.15; return { x: x - m, y: y - m, w: w + m * 2 + high * 0.12, h: high * 1.16 + m * 2 } }

  // Words that stand over water lie on a wisp of mist.
  const mist = (key: string, { x, y, w, h }: Area, lit: Thingy['lit']) => put({ kind: 'mist', key, look: [x, y, w, h].map(Math.round).join(), area: { x: x - 10, y: y - 10, w: w + 20, h: h + 20 }, veil: patch(x, y, x + w, y + h, 10, 0.82) }, lit)
  for (const p of plan.peaks) {
    const pigment = p.flow.delivered === null || p.flow.delivered === 0 ? null : pigmentOf(p.flow.tint), { x, w, h, rock } = p, rocks = { x, foot, w, h, rock, seed: p.flow.id }
    picture(`m ${p.flow.id}`, [p.flow.on, p.flow.tint, pigment === null], { x: x - w / 2 - 14, y: foot - h - 34, w: w + 28, h: h + 46 }, () => p.flow.on ? paintMountain({ ...rocks, pigment }) : paintShadow(rocks), (l) => l.flow(p.flow.id), { takes: 1400, veil: hidden(p.sky, x - w / 2, x + w / 2, foot, h) })
  }
  // Where many streams run beside each other, each is thinner ink.
  const crowd = clamp(30 / Math.max(1, plan.streams.filter((s) => s.main).length), 0.72, 1)
  for (const s of plan.streams) {
    const lit = (l: Lighting) => l.line(s.flow, s.keepers), off = plan.off.has(s.flow)
    const run = (key: string, points: readonly Point[], dryness: number, plain: number) => {
      if (points.length < 2) return
      const xs = points.map((p) => p[0]), ys = points.map((p) => p[1]), wide = s.width / 2 + 24, x = Math.min(...xs) - wide, y = Math.min(...ys) - wide
      put({ kind: 'water', key, look: JSON.stringify([points, s.width, s.dry, off, dryness]), area: { x, y, w: Math.max(...xs) + wide - x, h: Math.max(...ys) + wide - y }, points, width: s.width, pigment: off ? DUST : pigmentOf(s.tint), dry: dryness, drops: s.dry ? 13 : 0 }, lit, plain)
    }
    const strong = s.dry ? 0.34 : s.main ? crowd : 0.3
    if (s.tear === null) { run(`w ${s.key}`, s.points, s.end === '' ? 0.9 : 0.4, strong); continue }
    // What ran up to the tear is still wet. Behind it the bed is dry.
    run(`w ${s.key}`, partOf(s, 0, s.tear.at), 0.3, strong)
    run(`w ${s.key} on`, partOf(s, s.tear.at, s.line.length), 1, 0.4)
  }
  // A bank of cloud lies before the mountain of somebody else: it can be seen and not reached.
  for (const { flow, x, w, h } of plan.peaks) if (isLocked(flow)) mist(`c ${flow.id}`, { x: x - w * 0.52, y: foot - h * 0.5, w: w * 1.04, h: h * 0.16 }, (l) => l.flow(flow.id))
  if (!plan.empty) picture('shore', [plan.shore.shape.rows, plan.shore.at.some((one) => one !== null)], { x: 0, y: foot, w: room.w, h: room.h - foot }, () => paintShore(plan), undefined, { fine: 1 })
  // Reeds grow in the front row where nothing else is.
  const front = plan.shore.shape.rows.at(-1)
  if (front !== undefined && plan.shore.at.some((one) => one !== null)) for (const x of front.gaps.slice(1, -1).filter((_, i) => i % 2 === 0)) {
    const high = 44 * k, area = { x: x - 20, y: front.foot - high - 8, w: high + 50, h: high + 24 }
    if (plan.marks.some((m) => over(m.area, area)) || plan.left.some(({ stream }) => { const at = stream.points.at(-1); return at !== undefined && over({ x: at[0] - 16, y: at[1] - 16, w: 32, h: 32 }, area) })) continue
    picture(`reed ${Math.round(x)}`, 0, area, () => paintReeds(x, front.foot, high), (l) => l.whole)
  }
  for (const stone of plan.stones) picture(`s ${stone.flow.id}`, [stone.flow.on, stone.flow.tint, stone.x], { x: stone.x - 4, y: room.h - 28, w: 32, h: 28 }, () => paintStone(stone), (l) => l.flow(stone.flow.id))

  for (const s of plan.streams) if (s.tear !== null) {
    const long = Math.max(17, s.width * 0.75 + 11) * Math.max(0.85, k), { x, y, turn } = s.tear
    put({ kind: 'tear', key: `tear ${s.key}`, look: [x, y, turn, long].map((n) => n.toFixed(1)).join(), area: { x: x - long - 12, y: y - long - 12, w: long * 2 + 24, h: long * 2 + 24 }, turn, long }, (l) => l.line(s.flow, s.keepers))
  }

  const { boats } = plan.shore.shape
  const standing = [...plan.stands.values()].sort((a, b) => a.lot.foot - b.lot.foot)
  for (const s of standing.filter((one) => one.lot.row === 'boat')) keeper(s)
  for (const b of boats) { const high = b.pitch / 24; picture(`boat ${Math.round(b.x)}`, 0, { x: b.x - 34 * high, y: b.y - 30 * high, w: b.w + 68 * high, h: 74 * high }, () => paintBoat(b, high), (l) => l.whole, { veil: hull(b, high) }) }
  for (const s of standing.filter((one) => one.lot.row !== 'boat')) keeper(s)

  function keeper({ keeper: one, lot }: Stand): void {
    const looks = candle(one.name), { a, h } = shapeOf(looks, one.activity), { u, x } = lot, mood = moodOf(one), lit = (l: Lighting) => l.keeper(one.name)
    // The horns of one that lies there point to the side.
    const half = (a + (mood === 'fallen' ? 24 : 15)) * u + 3, named = plan.names.get(one.name), low = lot.row === 'boat' ? 4 : 10
    picture(`k ${one.name}`, [mood, looks], { x: x - half, y: lot.foot - (h + 17) * u, w: half * 2, h: (h + 17) * u + low * u + 2 }, () => { const add = new Strokes(); paintCandle(add, looks, one.name, x, lot.foot, u, mood); return { add } }, lit, { takes: 700, veil: behind(x, lot.foot, a * u, h * u, named, lot.row === 'bank' ? 1 : lot.heavy ? 0 : one.backlog ?? 0) })
    const n = one.backlog ?? 0, under = lot.foot + LABEL_GAP + (named?.h ?? 0) + 3
    if (n === 0 || lot.row === 'boat') return
    const late = Math.min(n, lateBy.get(one.name) ?? 0)
    if (lot.heavy) {
      const text = String(n), wide = heavyNumber(u) * 1.42, high = Math.min(heavyNumber(u), wide / Math.max(1, numberWidth(text, 1))), nx = x + (a + 8) * u, ny = lot.foot - high * 1.02
      picture(`n ${one.name}`, n, around(nx, ny, numberWidth(text, high), high), () => { const crossed = new Strokes(), add = new Strokes(); writeNumber(crossed, text, nx, ny, high); fling(add, nx + numberWidth(text, high), ny + high * 0.1, high, text); return { add, crossed } }, lit, { takes: 1100 })
      const tx = Math.max(nx + 4, x + (named?.w ?? 0) / 2 + 9), full = 17 * Math.max(k, 0.8), size = Math.min(full, full * (lot.x + lot.reach - tx) / tallyWidth(n, full))
      if (size >= LEAST_TALLY) tally(`t ${one.name}`, n, tx, lot.foot + 10, size, late, lit)
    } else if (n <= MOST_STROKES) {
      const size = lot.row === 'near' ? 13.5 : 12, y = under
      tally(`t ${one.name}`, n, x - tallyWidth(n, size) / 2, y, size, late, lit)
    } else {
      const text = String(n), high = lot.row === 'near' ? 26 : 19, y = under, w = numberWidth(text, high)
      picture(`t ${one.name}`, n, { x: x - w / 2 - 8, y: y - 6, w: w + 16, h: high + 14 }, () => { const crossed = new Strokes(); writeNumber(crossed, text, x - w / 2, y, high, 0.1); return { crossed } }, lit)
    }
  }
  function tally(key: string, n: number, x: number, y: number, size: number, late: number, lit: Thingy['lit']): void {
    picture(key, [n, late], { x: x - 6, y: y - 5, w: tallyWidth(n, size) + 12, h: size + 11 }, () => { const add = new Strokes(); writeTally(add, n, x, y, size, late, {}, { col: CINNABAR, dens: 1.6 }); return { add } }, lit)
  }

  // Cinnabar where nobody came for it. What a running turn took is a pool of the flow's own colour, from which the candle drinks.
  for (const { keeper: name, oldestAt, taken, stream } of plan.left) {
    const end = stream.points.at(-1), stand = plan.stands.get(name)
    if (end === undefined || stand === undefined) continue
    const [x, y] = end, { lot } = stand, room_ = poolRoom(lot, shapeOf(candle(name), stand.keeper.activity).a), size = taken ? room_ * 0.62 : Math.min(room_, blotSize(oldestAt === null ? 60 : unix - oldestAt, lot.u)), reach = size * 2.8 + 8
    picture(`b ${name}`, [Math.round(size * 2), taken, stream.tint], { x: x - reach, y: y - reach, w: reach * 2, h: reach * 2 }, () => { const add = new Strokes(); paintBlot(add, x, y, size, name, taken ? pigmentOf(stream.tint) : CINNABAR); return { add } }, (l) => l.line(stream.flow, stream.keepers), { veil: disc(x, y, size) })
  }

  for (const { peak, area, lines, size, high, inked, number, seal } of plan.titles) {
    const { id, tint, delivered, on, owner } = peak.flow, lit = (l: Lighting) => l.flow(id)
    const names = { x: area.x - 6, y: area.y - 6, w: area.w + 14, h: lines.length * size * 1.08 + 14 }
    if (inked) picture(`f ${id}`, lines, names, () => ({ words: lines.map((text, i) => ({ text, font: FONT.brush(size), size, x: area.x, base: area.y + size * (0.84 + i * 1.08), col: SOOT, dry: size > 36 ? 0.52 : 0.34 })) }), lit)
    if (seal !== null) put({ kind: 'seal', key: `o ${id}`, look: JSON.stringify([seal, owner]), area: seal, stone: owner === 'other' ? '남' : '공', ink: INDIGO }, lit)
    if (number === null) continue
    const w = numberWidth(number.text, high), thin = high < 21
    picture(`d ${id}`, [delivered, tint, on], around(number.x, number.y, w, high), () => {
      const crossed = new Strokes(), add = new Strokes(), col = on ? writingInk(tint) : DUST
      writeNumber(crossed, number.text, number.x, number.y, high, thin ? 0.075 : high < 34 ? 0.085 : 0.078, { col, dens: 3.7, ...(thin ? { dry: [0, 0.18], halo: 0.25, rim: 0.1 } : high > 70 ? { dry: [0.08, 0.6], bristle: 0.62, halo: 0.8 } : {}) })
      if (high > 46) fling(add, number.x + w - high * 0.1, number.y + high * 0.1, high, id, col)
      return { add, crossed }
    }, lit)
  }

  const { head } = plan
  picture('head', [head.works, head.all], { x: head.area.x - 14, y: head.area.y - 14, w: head.area.w + 30, h: head.size * 1.1 + 34 }, () => {
    const crossed = new Strokes(), x = head.area.x + 4, y = head.area.y + 2, w = numberWidth(head.works, head.size)
    writeNumber(crossed, head.works, x, y, head.size)
    writeNumber(crossed, head.all, x + w + 2, y + head.size * 0.3, head.size * 0.64, 0.078, { dens: 2.6 })
    return { crossed }
  }, (l) => l.whole)

  if (plan.empty) { const w = room.w * 0.27; picture('nobody', 0, { x: room.w / 2 - w * 0.62, y: room.h * 0.66 - 70, w: w * 1.24, h: 190 }, () => paintBoat({ x: room.w / 2 - w / 2, y: room.h * 0.66, w }, w / 260)) }
  if (plan.moon) { const r = 46 * k + 8, x = room.w * 0.84, y = 96 * k + 20; picture('moon', 0, { x: x - r * 3, y: y - r * 3, w: r * 6, h: r * 6 }, () => paintMoon(x, y, r), (l) => l.whole, { fine: 1 }) }
  for (const { ask, area, seal, open } of plan.scrolls) {
    const lit = (l: Lighting) => l.whole || l.ask(ask)
    put({ kind: 'scroll', key: `s ${ask.id}`, look: JSON.stringify(area), area, roll: open ? 8.5 : 6 }, lit)
    const x = open ? area.x + 26 : area.x + area.w / 2, u = open ? 0.62 : 0.44, y = open ? area.y + area.h - 18 : area.y + area.h - 14, looks = candle(ask.keeper)
    picture(`q ${ask.id}`, looks, { x: x - 22, y: y - 46, w: 44, h: 50 }, () => { const add = new Strokes(); paintCandle(add, looks, ask.keeper, x, y, u, 'lit'); return { add } }, lit)
    if (seal !== null) put({ kind: 'seal', key: `p ${ask.id}`, look: JSON.stringify(seal), area: seal, stone: 'answer', ink: VERMILION }, lit)
  }
  return all
}

/** A rock hides what stands behind it, up to where the mist takes it. */
function hidden(sky: (x: number) => number, x0: number, x1: number, foot: number, h: number): number[] {
  const corners: number[] = [], n = 48, mist = foot - Math.min(h * 0.55, 90)
  for (let i = 0; i < n; i++) {
    const a = lerp(x0, x1, i / n), b = lerp(x0, x1, (i + 1) / n), ya = Math.min(sky(a) + 3, foot), yb = Math.min(sky(b) + 3, foot), ma = Math.max(ya, mist), mb = Math.max(yb, mist), thick = (y: number) => clamp((foot - y) / (foot - mist))
    corners.push(a, ya, thick(ya), b, yb, thick(yb), a, ma, thick(ma), b, yb, thick(yb), b, mb, thick(mb), a, ma, thick(ma), a, ma, thick(ma), b, mb, thick(mb), a, foot, 0, b, mb, thick(mb), b, foot, 0, a, foot, 0)
  }
  return corners
}

/** A veil over a rectangle, with soft ends. */
function patch(x0: number, y0: number, x1: number, y1: number, soft: number, thick: number): number[] {
  const xs = [x0 - soft, x0, x1, x1 + soft], ys = [y0 - soft, y0, y1, y1 + soft], corners: number[] = [], at = (i: number, j: number) => [xs[i] ?? 0, ys[j] ?? 0, i % 3 === 0 || j % 3 === 0 ? 0 : thick]
  for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) corners.push(...at(i, j), ...at(i + 1, j), ...at(i, j + 1), ...at(i + 1, j), ...at(i + 1, j + 1), ...at(i, j + 1))
  return corners
}

/** Water runs behind a candle, and behind a wisp of mist under what is counted below its name. */
function behind(x: number, foot: number, a: number, h: number, named: NameOn | undefined, count: number): number[] {
  const top = foot + LABEL_GAP + (named?.h ?? 0) + 4
  return [...patch(x - a, foot - h, x + a, foot, 1, 1), ...(named === undefined || count === 0 ? [] : patch(x - COUNTED / 3, top, x + COUNTED / 3, top + (count > MOST_STROKES ? 18 : 9), 14, 0.8))]
}

/** Water does not show through a pool that lies on it. */
function disc(x: number, y: number, size: number): number[] {
  return Array.from({ length: 14 }, (_, i) => [i / 7 * Math.PI, (i + 1) / 7 * Math.PI] as const).flatMap(([a, b]) => [x, y, 1.6, x + Math.cos(a) * size * 1.35, y + Math.sin(a) * size * 1.35, 0, x + Math.cos(b) * size * 1.35, y + Math.sin(b) * size * 1.35, 0])
}

/** The side of a boat hides who sits behind it up to the chest. */
function hull({ x, y, w }: Boat, high: number): number[] {
  const side = RAIL.map(([px, py]) => [x + px * w, y + py * high] as const)
  return side.slice(1).flatMap((b, i) => { const a = side[i] ?? b, deep = 13 * high; return [a[0], a[1], 1, b[0], b[1], 1, a[0], a[1] + deep, 1, b[0], b[1], 1, b[0], b[1] + deep, 1, a[0], a[1] + deep, 1] })
}

/** Drops that flew off the brush where it turned fast. */
function fling(into: Strokes, x: number, y: number, size: number, seed: string, col = SOOT): void {
  const r = randomOf(seed)
  for (let i = 0; i < 7; i++) {
    const a = -0.1 + (r() - 0.5) * 1.1, d = size * (0.05 + r() * 0.2)
    into.drop(x + Math.cos(a) * d, y + Math.sin(a) * d, 0.55 + r() * r() * 2.1, { dens: 1.2 + r() * 2.6, col, wet: 0.9, dry: [0.7, 0.1], rim: 0.4, halo: 0.8, turn: a, sx: 1 + r() * 0.8, t: [0.9, 0.95] })
  }
}

/** The bank they stand on: a pale wash of earth. */
function paintShore({ shore: { shape, at } }: Plan): Art {
  const add = new Strokes()
  if (!at.some((one) => one !== null)) return { add }
  for (const lot of shape.lots.filter((_, i) => i % 2 === 0)) add.drop(lot.x, lot.foot + 8, 26 * lot.u, { soft: true, reach: 1.02, sx: 6, dens: 0.17, col: EARTH, grain: 0.8 })
  return { add }
}

function paintReeds(x: number, foot: number, high: number): Art {
  const add = new Strokes(), r = randomOf(`reeds ${Math.round(x)}`)
  for (let i = 0, n = 6 + r() * 6; i < n; i++) {
    const lean = 0.5 + (r() - 0.5) * 0.9, l = high * (0.45 + r() * 0.65), x0 = x + (r() - 0.5) * n * 2, y = foot + r() * 7 - 2
    add.add([[x0 - lean * 2, y, 0.6], [x0 + lean * l * 0.22, y - l * 0.5, 1.1], [x0 + lean * l * 0.62, y - l * 0.86, 0.8], [x0 + lean * l * 1.1, y - l * 0.96, 0.4]], { w: 0.7 + r() * 0.8, shape: 'tip', taper: 0.45, col: REED, dens: 0.8 + r() * r() * 2, dry: [0, 0.5], halo: 0.35 })
  }
  return { add }
}

function paintStone({ flow, x, y }: Stone): Art {
  const add = new Strokes(), r = randomOf(flow.id), w = 6 + r() * 2, points: Point[] = [[x + 2, y + 5, 0.6], [x + 2.6, y - 1, 0.9], [x + w, y - 5 - r() * 2, 1.1], [x + w * 1.9, y - 1, 0.9], [x + w * 2, y + 5, 0.7], [x + 2, y + 5.4, 0.5]]
  if (flow.on) {
    add.add([[x + 4, y + 1], [x + w * 1.8, y + 1]], { w: 5, kind: 'wash', col: pigmentOf(flow.tint), dens: 0.9, wet: 0.9, rim: 0.4 })
    add.add([[x + 4, y + 4], [x + w * 1.8, y + 4]], { w: 3, kind: 'wash', col: STONE, dens: 0.7, wet: 0.9 })
  }
  add.add(points, { w: 0.9, dens: flow.on ? 3.4 : 1.7, dry: [0, 0.5], wet: 0.5, halo: 0.2 })
  return { add }
}

function paintBoat({ x, y, w }: Pick<Boat, 'x' | 'y' | 'w'>, high: number): Art {
  const add = new Strokes(), at = (points: readonly Point[]): Point[] => points.map(([px, py, press]) => [x + px * w, y + py * high, press ?? 1])
  add.add(at([[-0.02, -8, 0.5], [0.11, 5, 0.9], [0.34, 11, 1.05], [0.68, 11, 1], [0.9, 3, 0.8], [1.03, -12, 0.45]]), { w: 7.5 * high, kind: 'wash', col: FAR_INK, dens: 1.5, wet: 1, side: 1, sharp: 0.7, rim: 0.5, halo: 0.5 })
  add.add(at(RAIL), { w: 1.7 * high, dens: 3, dry: [0, 0.5], bristle: 0.8, wet: 0.5, halo: 0.4 })
  add.add(at([[0.04, 9, 0.6], [0.34, 19, 1.1], [0.68, 19, 1], [0.94, 7, 0.5]]), { w: 1.8 * high, dens: 2.1, dry: [0.05, 0.66], bristle: 0.8, wet: 0.4, halo: 0.4 })
  for (const [a, b, c, d] of [[-0.12, 28, 0.46, 0.5], [0.32, 34, 0.64, 0.55], [0.73, 27, 0.3, 0.45], [0.1, 40, 0.36, 0.3]] as const) add.add(at([[a, b, 0.5], [a + c * 0.4, b + 2, 1], [a + c, b - 1, 0.4]]), { w: 1.5 * high, dens: d * 1.7, dry: [0.25, 0.85], bristle: 0.9, wet: 0.4, halo: 0.3 })
  return { add }
}

/** Nobody asks anything. The moon is the paper itself, with the night washed around it. */
function paintMoon(x: number, y: number, r: number): Art {
  const add = new Strokes()
  for (let i = 0; i < 16; i++) { const a = i / 16 * 6.28; add.drop(x + Math.cos(a) * r * 1.45, y + Math.sin(a) * r * 1.45, r * 1.25, { soft: true, reach: 1.05, dens: 0.15, col: FAR_INK, grain: 0.7 }) }
  add.drop(x, y, r, { dens: 3, col: [-1, -1, -1], wet: 0, rim: 0, grain: 0, dry: [0.05, 0] })
  return { add }
}
