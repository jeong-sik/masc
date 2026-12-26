/** A Keeper's candle as a creature of a few dots, with all that its portrait has. */

import type { KeeperEquipment } from '../../../../lib/keeper-portrait'
import type { Candle, Eyes, Horns, Mouth } from '../candle'
import type { Colour, Pen } from './dots'

/** `#` ink, `+` half ink, `.` nothing, `c` the colour of the thing, and a few of their own. */
type Art = readonly string[]
const LETTERS: Readonly<Record<string, Colour>> = { '#': 'ink', '+': 'mid', w: 'white', r: 'blood', y: 'brass', g: 'leaf', b: 'blue', s: 'silver', n: 'oak', p: 'blossom' }

function stamp(pen: Pen, art: Art, x: number, y: number, own: Colour = 'ink', flip = false): void {
  art.forEach((row, j) => [...row].forEach((letter, i) => {
    const colour = letter === 'c' ? own : LETTERS[letter]
    if (colour !== undefined) pen(x + (flip ? row.length - 1 - i : i), y + j, colour)
  }))
}

/** The poses of a flame, tip first. They lean by moving the tip. */
const FLAMES: readonly Art[] = [
  ['...#...', '...#...', '..##...', '..#c#..', '.#ccc#.', '.#cwc#.', '.#wwc#.', '.##w##.', '..###..'],
  ['.......', '...#...', '...##..', '..#c#..', '.#cc#..', '.#cwc#.', '.#cwwc#', '.##w##.', '..###..'],
]
const SMALL_FLAMES: readonly Art[] = [['..#..', '.#c#.', '.#c#.', '#cwc#', '#cwc#', '.###.'], ['.....', '..#..', '.#cc#', '#cwc#', '#cwc#', '.###.']]

const HORNS: Readonly<Record<Horns, { readonly art: Art; readonly x: number; readonly y: number; readonly both: boolean }>> = {
  nub: { art: ['.##.', '#cc#', '#cc#'], x: -1, y: -2, both: true },
  long: { art: ['#....', '##...', '#c#..', '#cc#.', '.#cc#', '..###'], x: -2, y: -5, both: true },
  one: { art: ['.#...', '#c#..', '#c#..', '#cc#.', '.#cc#', '..###'], x: -2, y: -5, both: false },
  ram: { art: ['..###.', '.#ccc#', '#cc###', '#c#...', '#cc#..', '.##...'], x: -5, y: -2, both: true },
}

type Wear = { readonly art: Art; readonly own?: Colour }
const HEAD: Readonly<Record<KeeperEquipment['head'], Wear | null>> = {
  bare_head: null, bow: { art: ['##...##', '#r###r#', '#rr#rr#', '##...##'] }, crown: { art: ['#..#..#', '##.#.##', '#yy#yy#', '#yyyyy#'] },
  beanie: { art: ['...###...', '.##bbb##.', '#bbbbbbb#', '#########'] }, beret: { art: ['.....#...', '..#####..', '##rrrrr##', '#rrrrrr#.', '.######..'] }, sprout: { art: ['.##.##.', '#gg#gg#', '.##g##.', '...g...'] },
}
const NECK: Readonly<Record<KeeperEquipment['neck'], Wear | null>> = {
  bare_neck: null, scarf: { art: ['rrwrrwrrwrr', '.......rrw.', '.......rr..'] }, bow_tie: { art: ['##...##', '#b###b#', '##...##'] }, medal: { art: ['b...b', '.b.b.', '.###.', '#yyy#', '.###.'] }, pearl_collar: { art: ['w.......w', '.w.w.w.w.', '..w.w.w..'] },
}
const HAND: Readonly<Record<KeeperEquipment['hand'], Wear | null>> = {
  empty_hand: null, book: { art: ['######', '#gg#w#', '#gg#w#', '#gg#w#', '######'] }, mug: { art: ['####..', '#ww##.', '#ww#.#', '#ww##.', '####..'] }, quill: { art: ['....#', '...#w', '..#w#', '.#w#.', '.##..', '#....'] },
  lantern: { art: ['..#..', '.###.', '#ryr#', '#yry#', '.###.'] }, hourglass: { art: ['#####', '#yyy#', '.#y#.', '#.y.#', '#####'] },
}
const BACK: Readonly<Record<KeeperEquipment['back'], Wear | null>> = {
  bare_back: null, leaf_wings: { art: ['.###.', '#ggg#', '#gg#.', '.#g#.', '..#..'] }, moth_wings: { art: ['##...', '#n##.', '#nwn#', '.#nn#', '..##.'] }, satchel: { art: ['####.', '#nn##', '#nnn#', '#nnn#', '#####'] },
}
const DISH: Readonly<Record<KeeperEquipment['base'], Colour | null>> = { no_dish: null, dish_gilt: 'brass', dish_silver: 'silver', dish_oak: 'oak', dish_jade: 'jade', dish_porcelain: 'white' }

const EYES: Readonly<Record<Eyes, readonly [left: Art, right: Art]>> = {
  bean: [['##', '##', '##'], ['##', '##', '##']], dot: [['..', '##', '##'], ['..', '##', '##']], happy: [['.##.', '#..#'], ['.##.', '#..#']],
  sleepy: [['...', '###', '.##'], ['...', '###', '##.']], sparkle: [['###', '#w#', '###', 'w##'], ['###', '#w#', '###', 'w##']], wink: [['##', '##', '##'], ['..#', '##.', '..#']],
}
const SHUT: Art = ['...', '###']
const MOUTHS: Readonly<Record<Mouth, Art>> = { w: ['#.#.#', '.#.#.'], smile: ['#...#', '.###.'], o: ['.##.', '#rr#', '.##.'], flat: ['.....', '.###.'], fang: ['#####', '.w.w.'] }

export interface Pose {
  /** How much of its wax is left, 0 to 1. A long turn burns it down. */
  readonly wax: number
  readonly lit: boolean
  readonly tick: number
}

/** How high the candle stands without its flame. */
const bodyHeight = (candle: Candle | null, wax: number): number => Math.round((candle === null ? 16 : 14 + (candle.halfHeight - 0.33) / 0.13 * 4) * (0.58 + 0.42 * wax))
export const bodyWidth = (candle: Candle | null): number => candle === null ? 13 : 11 + 2 * Math.round((candle.halfWidth - 0.25) / 0.09 * 2)

/** Draws one candle around `x`, standing on the row above `foot`. Without a candle it is a plain one. */
export function drawCreature(pen: Pen, x: number, foot: number, candle: Candle | null, { wax, lit, tick }: Pose): void {
  const dish = candle?.wears == null ? null : DISH[candle.wears.base], base = dish === null ? foot : foot - 2
  const w = bodyWidth(candle), h = bodyHeight(candle, wax), left = x - (w - 1) / 2, top = base - h, fill: Colour = candle?.wax ?? 'butter'
  if (dish !== null) for (let i = -2; i < w + 2; i++) { pen(left + i, foot - 2, dish); pen(left + i, foot - 1, i < 0 || i >= w ? 'off' : 'ink') }
  if (candle?.style === 'gothic') for (let i = 1; i < 10; i++) for (const side of [-1, 1]) pen(x + side * i * 0.9 + side * 2, top - 13 + i * i * 0.13, 'ghost')
  const back = candle?.wears == null ? null : BACK[candle.wears.back]
  if (back !== null) { stamp(pen, back.art, left - 4, top + 4); if (candle?.wears?.back !== 'satchel') stamp(pen, back.art, left + w - 1, top + 4, 'ink', true) }

  const corner = (candle?.corner ?? 0.05) > 0.09 ? 2 : 1
  for (let j = 0; j < h; j++) for (let i = 0; i < w; i++) {
    const side = Math.min(i, w - 1 - i), over = j < corner ? corner - j : 0
    if (side < over) continue
    pen(left + i, top + j, j === 0 || side === over || j === h - 1 ? 'ink' : fill)
  }
  const face = top + Math.max(3, Math.min(6, Math.round(h * 0.34)))
  for (const drip of candle?.drips ?? []) {
    const at = Math.round(x + drip.x / Math.max(0.2, candle?.halfWidth ?? 0.3) * (w / 2 - 2)), long = Math.max(2, Math.min(h - 3, Math.round(drip.length * 24))), thick = drip.width > 0.045 ? 1 : 0
    for (let j = 1; j <= long; j++) { pen(at - 1, top + j, j === long ? fill : 'mid'); if (thick === 1) pen(at, top + j, 'white'); pen(at + 1, top + j, j === long ? fill : 'mid') }
    pen(at, top + long + 1, 'mid')
  }
  if (candle !== null) {
    const { art, x: hx, y: hy, both } = HORNS[candle.horns], tall = candle.hornLength > 1.08 && art.length > 3 ? [art[0] ?? '', ...art] : candle.hornLength < 0.9 && art.length > 3 ? art.slice(1) : art, up = hy - (tall.length - art.length)
    const span = Math.max(...art.map((row) => row.length))
    stamp(pen, tall, left + hx, top + up, candle.hornColour)
    if (both) stamp(pen, tall, left + w - hx - span, top + up, candle.hornColour, true)
  }
  if (lit) {
    const size = candle?.flameSize ?? 1, lean = Math.round((candle?.flameLean ?? 0) * 20), own: Colour = candle?.flame ?? 'ember', twin = candle?.twinFlame === true
    const poses = twin || size < 0.95 ? SMALL_FLAMES : FLAMES, art = poses[tick % poses.length] ?? []
    const flame = (at: number, shift: number) => { art.forEach((row, j) => { stamp(pen, [row], at + (j < art.length / 2 ? shift : 0), top - art.length + j - (size > 1.12 && !twin ? 1 : 0), own) }) }
    if (twin) { flame(x - 5, 0); flame(x + 1, 0) } else flame(x - (art === FLAMES[tick % 2] ? 3 : 2), lean)
  } else { pen(x, top - 2); pen(x + 1, top - 3, 'mid'); pen(x, top - 5, 'mid') }
  pen(x, top - 1)

  const worn = candle?.wears ?? null, inset = w >= 14 ? 3 : 2, blink = !lit || tick % 23 === 7, dark = fill === 'charcoal'
  const [l, r] = blink ? [SHUT, SHUT] : EYES[candle?.eyes ?? 'bean'], wide = (art: Art) => Math.max(...art.map((row) => row.length))
  const light = (art: Art): Art => dark ? art.map((row) => row.replaceAll('#', 'w').replaceAll('c', '#')) : art
  if (dark) for (let i = 1; i < w - 1; i++) if (i % 2 === 0) pen(left + i, top + 1, 'mid')
  if (worn?.face !== 'eye_patch') stamp(pen, light(l), left + inset, face)
  stamp(pen, light(r), left + w - inset - wide(r), face)
  const mouth = face + 5
  if (mouth < base - 1) stamp(pen, light(MOUTHS[candle?.mouth ?? 'flat']), Math.round(x - 2), mouth - 1)
  if (candle?.blush === true && mouth < base) for (const at of [left + 1, left + w - 3]) { pen(at, mouth - 1, 'blossom'); pen(at + 1, mouth - 1, 'blossom') }
  if (candle?.style === 'gore') { pen(left + w - 4, top + 1, 'blood'); pen(left + w - 4, top + 2, 'blood'); pen(left + w - 3, top + 1, 'blood'); pen(left + w - 4, top + 3, 'blood'); pen(left + 2, base - 2, 'blood') }
  if (worn === null) return
  wearFace(pen, worn.face, left, w, x, face, mouth)
  const head = HEAD[worn.head], neck = NECK[worn.neck], hand = HAND[worn.hand]
  if (head !== null) stamp(pen, head.art, worn.head === 'bow' ? left + w - 5 : Math.round(x - wide(head.art) / 2), top - head.art.length + (worn.head === 'sprout' ? 0 : 1))
  if (neck !== null) stamp(pen, neck.art, Math.round(x - (wide(neck.art) - 1) / 2), Math.min(base - neck.art.length, mouth + 2))
  if (hand !== null) stamp(pen, hand.art, left + w - 2, base - hand.art.length - 1)
}

function wearFace(pen: Pen, worn: KeeperEquipment['face'], left: number, w: number, x: number, face: number, mouth: number): void {
  const ring = (at: number) => { for (let i = 0; i < 5; i++) for (let j = 0; j < 5; j++) if ((i === 0 || i === 4) !== (j === 0 || j === 4)) pen(at + i, face - 1 + j) }
  switch (worn) {
    case 'bare_face': return
    case 'glasses': ring(left + 1); ring(left + w - 6); pen(x, face + 1); return
    case 'monocle': ring(left + w - 6); pen(left + w - 2, face + 4); pen(left + w - 2, face + 5); return
    case 'shades': for (let i = 0; i < w; i++) for (let j = 0; j < 3; j++) pen(left + i, face + j, j === 0 && (i === 2 || i === w - 5) ? 'white' : 'ink'); return
    case 'eye_patch': for (let i = 1; i < w; i++) pen(left + i, face - 1 + (i > w / 2 ? -1 : 0)); for (let i = 0; i < 5; i++) for (let j = 0; j < 4 - (i % 4 === 0 ? 1 : 0); j++) pen(left + 1 + i, face - 1 + j); return
    case 'plaster': for (let i = 0; i < 4; i++) { pen(left + w - 5 + i, mouth - (i >> 1), 'white'); pen(left + w - 5 + i, mouth + 1 - (i >> 1), 'peach') } return
    case 'freckles': for (const at of [left + 1, left + 3, left + w - 4, left + w - 2]) pen(at, mouth - 1, 'oak'); return
    case 'beard': for (let i = 2; i < w - 2; i++) for (let j = 0; j < 3 - Math.abs(i - (w - 1) / 2) / 3; j++) pen(left + i, mouth + 1 + j, 'oak'); return
  }
}

/** The same candle where there are too many for that: eight dots wide, with its wax, flame, horns and eyes. */
export function drawSmall(pen: Pen, x: number, foot: number, candle: Candle | null, { wax, lit, tick }: Pose): void {
  const h = Math.round(6 + 3 * wax), left = x - 4, top = foot - h, fill: Colour = candle?.wax ?? 'butter'
  for (let j = 0; j < h; j++) for (let i = 0; i < 8; i++) pen(left + i, top + j, i === 0 || i === 7 || j === 0 ? 'ink' : fill)
  const horns = candle?.horns ?? 'nub', high = horns === 'nub' ? 1 : 2, own: Colour = candle?.hornColour ?? 'soot'
  for (let j = 1; j <= high; j++) { pen(left + (horns === 'ram' ? -1 : 0), top - j + (horns === 'ram' ? 2 : 0), own); if (horns !== 'one') pen(left + (horns === 'ram' ? 8 : 7), top - j + (horns === 'ram' ? 2 : 0), own) }
  const shut = !lit || tick % 23 === 7, eyes = candle?.eyes ?? 'bean', ink: Colour = fill === 'charcoal' ? 'white' : 'ink'
  for (const at of [left + 2, left + 5]) { pen(at, top + 2, ink); if (!shut && eyes !== 'dot') pen(at, top + 3, ink); if (shut || eyes === 'sleepy' || (eyes === 'wink' && at === left + 5)) pen(at + (at === left + 2 ? -1 : 1), top + 2, ink) }
  pen(x, top + 5, ink); pen(x - 1, top + 5, ink)
  if (!lit) { pen(x, top - 1, 'mid'); return }
  const flame: Colour = candle?.flame ?? 'ember', up = tick % 2
  for (const [i, j, c] of [[0, 1, flame], [-1, 1, flame], [0, 2, flame], [-1, 2, flame], [up - 1, 3, flame], [up - 1, 4, 'ink']] as const) pen(x + i, top - j, c)
}
