/** What a candle wears, each thing in a few strokes. */

import type { Rgb } from '../kit/colour'
import type { Point } from './brush'
import type { Candle, Hand } from './candle'
import { CLEAR, inkOf } from './inks'

type Wears = NonNullable<Candle['wears']>
type Paint = (hand: Hand) => void
type Wardrobe = { readonly [Slot in keyof Wears]: Readonly<Record<Wears[Slot], Paint | null>> }

const RED = inkOf('#b3303c'), NAVY = inkOf('#27408f'), GOLD = inkOf('#cf9a22'), LEATHER = inkOf('#8f4a2a'), TEAL = inkOf('#3b8fa8'), PLUM = inkOf('#6a4c9a'), LEAF = inkOf('#5f9a34'), SILVER = inkOf('#a9b0ba'), OAK = inkOf('#9a6a3a'), JADE = inkOf('#3fa27a'), CHINA = inkOf('#5a86c8'), MOTH = inkOf('#b98a5a'), PASTER = inkOf('#d9a27a'), PINK = inkOf('#d04a80')

const round = (cx: number, cy: number, r: number, turns = 1.05, sy = 1): Point[] => Array.from({ length: 10 }, (_, i): Point => [cx + Math.cos(i / 9 * 6.28 * turns + 2) * r, cy + Math.sin(i / 9 * 6.28 * turns + 2) * r * sy, 0.8 + (i % 3) * 0.12])
const dish = (col: Rgb): Paint => ({ a, wash, line }) => {
  wash([[-a - 5, -0.6, 0.7], [0, -2, 1.1], [a + 5, -0.6, 0.7]], 2.6, col, 1.5)
  line([[-a - 6.5, 0.6, 0.7], [-a * 0.5, -3.6, 1.1], [a * 0.5, -3.6, 1], [a + 6.5, 0.6, 0.7]], { k: 0.95 })
}
const wings = (col: Rgb, spots: boolean): Paint => ({ a, h, wash, line, dot }) => {
  for (const s of [-1, 1]) {
    wash([[s * (a - 2), h * 0.45, 0.4], [s * (a + 6), h * 0.66, 1], [s * (a + 11), h * 0.8, 0.5]], 5.4, col, 1.2)
    wash([[s * (a - 2), h * 0.42, 0.4], [s * (a + 7), h * 0.32, 0.9]], 4, col, 1)
    line([[s * a, h * 0.5, 0.7], [s * (a + 7), h * 0.86, 1], [s * (a + 12.5), h * 0.74, 0.9], [s * (a + 8), h * 0.44, 0.8], [s * (a + 9), h * 0.24, 0.9], [s * a, h * 0.34, 0.6]], { k: 0.8 })
    if (spots) dot(s * (a + 7), h * 0.66, 1.7)
    else line([[s * a, h * 0.46, 0.8], [s * (a + 9), h * 0.74, 0.5]], { k: 0.6 })
  }
}

export const WEAR: Wardrobe = {
  base: { no_dish: null, dish_gilt: dish(GOLD), dish_silver: dish(SILVER), dish_oak: dish(OAK), dish_jade: dish(JADE), dish_porcelain: dish(CHINA) },
  back: {
    bare_back: null, leaf_wings: wings(LEAF, false), moth_wings: wings(MOTH, true),
    satchel: ({ a, h, wash, line }) => { wash([[-a - 4.5, h * 0.34], [-a - 4.5, h * 0.12]], 4.6, LEATHER, 1.4, { head: 0.2, tail: 0.2 }); line([[-a - 9, h * 0.32, 0.8], [-a - 8.8, h * 0.08, 1], [-a - 0.4, h * 0.08, 0.9], [-a - 0.4, h * 0.34, 0.8], [-a - 9, h * 0.33, 0.8]], { k: 0.9 }); line([[-a - 4, h * 0.34, 0.8], [a * 0.4, h * 0.86, 1]], { k: 1.2 }) },
  },
  face: {
    bare_face: null,
    glasses: ({ eye, line }) => { for (const s of [-1, 1]) line(round(s * eye.x, eye.y, 4.3), { k: 1 }); line([[-eye.x + 4, eye.y + 0.6], [eye.x - 4, eye.y + 0.6]], { k: 0.8 }) },
    shades: ({ a, eye, line, dot }) => { for (const s of [-1, 1]) dot(s * eye.x, eye.y, 3.9, { sy: 0.9 }); line([[-a, eye.y + 1.2, 0.9], [a, eye.y + 1.2, 0.9]], { k: 1.1 }); dot(-eye.x - 1.2, eye.y + 1.2, 0.8, { col: CLEAR, dens: 5 }) },
    eye_patch: ({ a, eye, line, dot }) => { dot(eye.x, eye.y, 3.9, { sy: 1.05 }); line([[-a, eye.y + 6.4, 0.8], [eye.x, eye.y + 2.6, 1], [a, eye.y + 1.4, 0.8]], { k: 1.1 }) },
    plaster: ({ a, mouth, wash, line }) => { wash([[a * 0.36, mouth + 1], [a * 0.86, mouth + 5]], 2, PASTER, 1.5, { head: 0.6, tail: 0.6 }); line([[a * 0.5, mouth + 4.2, 0.7], [a * 0.74, mouth + 1.8, 0.7]], { k: 0.6 }) },
    freckles: ({ a, mouth, dot }) => { for (const s of [-1, 1]) for (const [x, y] of [[0.42, 3.4], [0.56, 2.2], [0.68, 3.8]] as const) dot(s * a * x, mouth + y, 0.55, { col: LEATHER, dens: 2.4 }) },
    beard: ({ mouth, line }) => { for (let i = -4; i <= 4; i++) line([[i * 1.5, mouth - 1.6 - Math.abs(i) * -0.35, 1.1], [i * 1.3, mouth - 8 + Math.abs(i) * 0.9, 0.5]], { k: 1.35, shape: 'tip', taper: 0.4 }) },
    monocle: ({ a, h, eye, line }) => { line(round(eye.x, eye.y, 4.5), { k: 1.2, col: GOLD, dens: 3 }); line([[eye.x + 3.4, eye.y - 3, 0.7], [a - 0.6, h * 0.32, 0.8], [a - 2, 5, 0.6]], { k: 0.7 }) },
  },
  neck: {
    bare_neck: null,
    scarf: ({ a, wash }) => { wash([[-a - 0.6, 10.4, 1], [0, 9.2, 1.05], [a + 0.8, 10.2, 1]], 2.2, RED, 1.7, { head: 0.3, tail: 0.3 }); wash([[-a + 3, 9, 1], [-a + 2, 2, 1.1]], 2, RED, 1.6) },
    bow_tie: ({ wash, dot }) => { for (const s of [-1, 1]) wash([[0, 5, 0.35], [s * 4, 5.6, 1], [s * 7.4, 5, 1.05]], 3.4, NAVY, 1.6); dot(0, 5, 1.5, { col: NAVY, dens: 2 }) },
    medal: ({ line, dot }) => { for (const s of [-1, 1]) line([[s * 6, 12.5, 0.8], [0, 6, 0.9]], { k: 1.4, col: RED, dens: 1.8 }); dot(0, 4, 3.8, { col: GOLD, dens: 1.5, rim: 0.5, wet: 0.8 }) },
    pearl_collar: ({ a, dot }) => { for (let i = 0; i <= 6; i++) { const f = i / 3 - 1; dot(f * a * 0.92, 8.6 + f * f * 2.6, 1.7, { col: CHINA, dens: 0.9, rim: 1.4, dry: [0.1, 0.5] }) } },
  },
  head: {
    bare_head: null,
    bow: ({ a, h, wash, dot }) => { for (const s of [-1, 1]) wash([[-a + 5, h + 1.6, 0.4], [-a + 5 + s * 4.6, h + 2.8, 1.1]], 2.6, PINK, 1.6); dot(-a + 5, h + 1.7, 1.3, { col: PINK, dens: 2.2 }) },
    crown: ({ h, wash, line }) => { wash([[-7, h + 2.2], [7, h + 2.2]], 2.4, GOLD, 1.7, { head: 0.2, tail: 0.2 }); line([[-7.4, h + 0.4, 0.9], [-8.4, h + 7.4, 0.8], [-4, h + 3.6, 0.8], [0, h + 8.6, 0.9], [4, h + 3.6, 0.8], [8.4, h + 7.4, 0.8], [7.4, h + 0.4, 0.9]], { k: 0.95 }) },
    beanie: ({ a, h, wash, line, dot }) => { wash([[-a * 0.66, h + 1.4, 0.8], [0, h + 4.6, 1.25], [a * 0.66, h + 1.4, 0.8]], 3.2, TEAL, 1.6); line([[-a * 0.8, h - 0.4, 1], [0, h + 0.6, 1.1], [a * 0.8, h - 0.4, 1]], { k: 1.5 }); dot(3.5, h + 8.6, 1.7, { col: TEAL, dens: 2 }) },
    beret: ({ a, h, wash, line }) => { wash([[-a * 0.9, h + 2, 0.7], [-1, h + 3.8, 1.2], [a * 0.6, h + 2, 0.8]], 2.9, PLUM, 1.7); line([[-a * 0.9, h + 0.2, 0.8], [0, h + 0.9, 1], [a * 0.6, h + 0.2, 0.8]], { k: 1.1 }); line([[-3, h + 6.4], [-3.8, h + 8.8]], { k: 1 }) },
    sprout: ({ h, wash, line }) => { line([[-4, h, 1], [-4.4, h + 6, 0.8]], { k: 1, col: LEAF, dens: 3 }); for (const s of [-1, 1]) wash([[-4.4, h + 5.6, 0.4], [-4.4 + s * 3.2, h + 8, 1.1], [-4.4 + s * 6, h + 8.4, 0.4]], 1.9, LEAF, 1.8) },
  },
  hand: {
    empty_hand: null,
    book: ({ a, h, wash, line }) => { wash([[a - 1, h * 0.36], [a + 9, h * 0.36]], 4.6, LEATHER, 1.6, { head: 0.2, tail: 0.2 }); line([[a - 1.4, h * 0.46, 0.9], [a - 1.2, h * 0.26, 0.8], [a + 9.4, h * 0.26, 1], [a + 9.2, h * 0.47, 0.9], [a - 1.4, h * 0.46, 0.8]], { k: 0.95 }); line([[a + 7, h * 0.45], [a + 7.2, h * 0.27]], { k: 0.7 }) },
    mug: ({ a, h, wash, line }) => { wash([[a + 4.6, h * 0.44], [a + 4.6, h * 0.22]], 3.6, TEAL, 1.5); line([[a + 1.2, h * 0.46, 0.9], [a + 1.4, h * 0.21, 0.8], [a + 7.6, h * 0.2, 1], [a + 8, h * 0.46, 0.9], [a + 1.2, h * 0.47, 0.8]], { k: 0.9 }); line([[a + 8, h * 0.42, 0.8], [a + 11.4, h * 0.36, 0.9], [a + 8, h * 0.27, 0.7]], { k: 0.8 }) },
    quill: ({ a, h, wash, line }) => { wash([[a + 3, h * 0.36, 0.5], [a + 6.6, h * 0.62, 1.1], [a + 10, h * 0.88, 0.3]], 2.6, PLUM, 1.2); line([[a + 1.4, h * 0.2, 0.7], [a + 5, h * 0.5, 1], [a + 10.6, h * 0.92, 0.6]], { k: 0.8 }) },
    lantern: ({ a, h, wash, line, dot }) => { wash([[a + 5.6, h * 0.42], [a + 5.6, h * 0.18]], 3.8, GOLD, 1.7); line(round(a + 5.6, h * 0.3, 5, 1.05, 1.2), { k: 0.95 }); line([[a, h * 0.52, 0.8], [a + 5.6, h * 0.56, 1], [a + 5.6, h * 0.44, 0.7]], { k: 0.8 }); dot(a + 5.6, h * 0.29, 1.4, { col: RED, dens: 2 }) },
    hourglass: ({ a, h, wash, line }) => { wash([[a + 5, h * 0.26], [a + 5, h * 0.14]], 2.6, GOLD, 1.8, { head: 0.2 }); line([[a + 1, h * 0.5, 1], [a + 9, h * 0.5, 1]], { k: 1.2 }); line([[a + 1, h * 0.12, 1], [a + 9, h * 0.12, 1]], { k: 1.2 }); for (const s of [-1, 1]) line([[a + 5 + s * 3.4, h * 0.49, 0.8], [a + 5 + s * 0.7, h * 0.31, 0.9], [a + 5 + s * 3.4, h * 0.13, 0.8]], { k: 0.8 }) },
  },
}

export function wear<Item extends string>(slot: Readonly<Record<Item, Paint | null>>, item: Item, hand: Hand): void {
  slot[item]?.(hand)
}
