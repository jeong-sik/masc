/** The land under the roads. Each spot belongs to the castle nearest to it, and rivers run where two lands meet. What
 * nobody lives on carries the mountains, in ranges, and the woods. All of it is one drawing in dots of two pixels. */
import type { Paint } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { waveAt, type Garland } from '../kit/garland'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import type { Box } from '../look'
import { fill } from './tiles'

const DOT = 2
/** So many dots of the page are drawn at a time, and a spot of land is so many dots wide. */
const SLICE = 128, SPOT = 2
const LANDS = [
  ['#43672f', '#4c7638', '#5f8646'], ['#875135', '#91583a', '#a56a45'], ['#34475e', '#3d536d', '#526a86'],
  ['#375c48', '#406b52', '#547f5f'], ['#5f4359', '#6a4a65', '#80577a'], ['#806230', '#8f6e35', '#a68343'],
] as const
const GLINT = '#7fabcf'
type Sheet = OffscreenCanvasRenderingContext2D

interface Realm { readonly tint: number; readonly boxes: readonly Box[] }

/** What must stay open: all places of a flow and the line between them. */
export function realmsOf(provinces: readonly Garland[]): Realm[] {
  const realms = new Map<string, { tint: number; boxes: Box[] }>()
  for (const { route: { flow }, source, places, heart, wave, heading } of provinces) {
    const realm = realms.get(flow.id) ?? { tint: flow.tint, boxes: [] }
    realms.set(flow.id, realm)
    realm.boxes.push(source, ...places)
    const last = places.at(-1)
    if (last) for (let x = heart.x; (last.centre.x - x) * heading > 0; x += heading * 40) realm.boxes.push(rect(x - 20, waveAt(wave, x) - 10, 40, 20))
  }
  return [...realms.values()]
}

/** How far the nearest place of a realm is. Once it is farther than `most`, how much does not matter. */
function farFrom({ boxes }: Realm, x: number, y: number, most = Infinity) {
  let far = Infinity
  for (const box of boxes) {
    const dy = Math.max(box.y - y, y - box.y - box.height, 0)
    if (dy >= far || dy >= most) continue
    const dx = Math.max(box.x - x, x - box.x - box.width, 0)
    far = Math.min(far, Math.hypot(dx, dy))
  }
  return far
}

const BLOCK = 64
/** From a river on, so much of the land may still be asked for. */
const OPEN = 60
/** A spot is at most 46 from the middle of its block, and is moved by at most 29. Over that way one realm can come nearer
 * and another go farther, so whoever is behind the nearest by more than this has no say in the block. */
const BEHIND = 2 * (46 + 29) + OPEN

/** Whose land it is, how far its nearest place is, and how much nearer that is than any other's. */
export function landOf(realms: readonly Realm[]) {
  const blocks = new Map<string, readonly Realm[]>()
  const around = (px: number, py: number) => {
    const column = Math.floor(px / BLOCK), row = Math.floor(py / BLOCK), key = `${column}:${row}`
    let near = blocks.get(key)
    if (!near) {
      const far = realms.map(realm => farFrom(realm, (column + 0.5) * BLOCK, (row + 0.5) * BLOCK)), least = Math.min(...far)
      near = realms.filter((_, i) => (far[i] ?? Infinity) - least <= BEHIND)
      blocks.set(key, near)
    }
    return near
  }
  return (px: number, py: number) => {
    // The spot is moved a little, so that a border winds as a river does.
    const x = px + 15 * Math.sin(py / 37 + 1.4 * Math.sin(px / 83)) + 5 * Math.sin(py / 13)
    const y = py + 15 * Math.sin(px / 41 + 1.2 * Math.sin(py / 71)) + 5 * Math.sin(px / 15)
    let own: Realm | null = null, near = Infinity, next = Infinity
    for (const realm of around(px, py)) {
      const far = farFrom(realm, x, y, next)
      if (far < near) { next = near; near = far; own = realm } else if (far < next) next = far
    }
    return { own, near, river: next - near }
  }
}

function mountain(c: Sheet, x: number, y: number, h: number, high: string) {
  for (let j = 0; j < h; j++) {
    const top = y - h + j
    fill(c, x - j, top, 2 * j + 1, 1, '#4c3933')
    fill(c, x - j, top, j + 1, 1, j < h * 0.28 ? '#ffe6bd' : '#906858')
    if (j % 3 === 2 && j > h * 0.3) fill(c, x - Math.floor(j * 0.6), top, Math.max(1, Math.floor(j / 3)), 1, high)
  }
}

function tree(c: Sheet, x: number, y: number) {
  fill(c, x, y - 3, 2, 3, '#4a2b2b')
  fill(c, x - 2, y - 5, 5, 3, '#203a30')
  fill(c, x - 1, y - 7, 3, 4, '#2d5031')
  fill(c, x - 1, y - 6, 1, 2, '#94b854')
}

/** A colour as one word of image data. */
function word(colour: string) {
  const n = parseInt(colour.slice(1), 16)
  return (0xff000000 | (n & 0xff) << 16 | n & 0xff00 | n >> 16) >>> 0
}

const [water, deep, bank] = [word('#275287'), word('#1f4274'), word('#241c3c')]
const TILE = { width: 168, height: 93 }
/** Grass, sand or rock: short strokes of a second colour, and a few of a third. */
function strokes(tint: number) {
  const dice = randomOf('samguk-' + tint), [ground, hill, high] = (LANDS[tint] ?? LANDS[0]).map(word)
  const tile = new Uint32Array(TILE.width * TILE.height).fill(ground ?? 0)
  for (let i = 0; i < 900; i++) {
    const x = Math.floor(dice() * TILE.width), y = Math.floor(dice() * TILE.height), long = 2 + Math.floor(dice() * 4)
    for (let j = 0; j < long; j++) tile[y * TILE.width + (x + j) % TILE.width] = (i % 12 ? hill : high) ?? 0
  }
  return tile
}

function slice(realms: readonly Realm[], area: Box, number: number, lands: readonly Uint32Array[]) {
  const across = Math.ceil(area.width / DOT), { canvas, context: c } = sheet(across, SLICE), from = number * SLICE
  const land = landOf(realms), at = (x: number, y: number) => land(area.x + x * DOT, area.y + (from + y) * DOT)
  const image = c.createImageData(across, SLICE), dots = new Uint32Array(image.data.buffer)
  for (let y = 0; y < SLICE; y += SPOT) for (let x = 0; x < across; x += SPOT) {
    const { own, river } = at(x, y), tile = lands[(own?.tint ?? 0) % lands.length]
    const flat = river < 4 ? deep : river < 13 ? water : river < 18 ? bank : null
    for (let v = y; v < y + SPOT; v++) for (let u = x; u < Math.min(across, x + SPOT); u++) {
      // Lands go on over a slice's edge, and their strokes with them.
      dots[v * across + u] = flat ?? tile?.[(from + v) % TILE.height * TILE.width + u % TILE.width] ?? bank
    }
  }
  c.putImageData(image, 0, 0)
  // One thing to a square of the page, somewhere in it, from the back to the front.
  const [cellX, cellY] = [19, 13]
  for (let row = Math.floor(from / cellY) - 1; row * cellY < from + SLICE + 40; row++) for (let column = 0; column * cellX < across; column++) {
    const dice = randomOf(`${column}:${row}`), x = Math.floor((column + dice()) * cellX), y = Math.floor((row + dice()) * cellY) - from
    const { own, near, river } = at(x, y), high = (LANDS[(own?.tint ?? 0) % LANDS.length] ?? LANDS[0])[2]
    const px = x * DOT, py = (from + y) * DOT
    if (river < 13) { if (dice() < 0.4) fill(c, x, y, 3 + 3 * dice(), 1, GLINT); continue }
    const range = Math.sin(px / 97 + 2.1 * Math.sin(py / 143)) + Math.sin(py / 61 - px / 211)
    const h = 9 + Math.floor(9 * dice())
    if (range > -0.2 && near > 46 && river > OPEN && at(x, y - h).near > 34) mountain(c, x, y, h, high)
    else if (range < -0.1 && near > 14 && river > 30 && dice() < 0.8) {
      tree(c, x, y)
      if (dice() < 0.6) tree(c, x + 6, y + 2)
    }
  }
  return canvas
}

export function ground() {
  const lands = LANDS.map((_, i) => strokes(i))
  let drawn: readonly Garland[] | null = null, realms: readonly Realm[] = [], known = '', slices = new Map<number, OffscreenCanvas>()
  return (p: Paint, provinces: readonly Garland[], area: Box) => {
    const { c } = p
    if (provinces !== drawn) {
      drawn = provinces
      realms = realmsOf(provinces)
      // The land changes only when a castle moves. Turns and deliveries leave it as it is.
      const shape = JSON.stringify([area, realms])
      if (shape !== known) { known = shape; slices = new Map() }
    }
    const tall = SLICE * DOT, first = Math.max(0, Math.floor((p.top - area.y) / tall))
    const last = Math.min(Math.ceil(area.height / tall), Math.ceil((p.top + p.height - area.y) / tall)) - 1
    for (const number of slices.keys()) if (number < first - 1 || number > last + 1) slices.delete(number)
    c.save()
    c.beginPath()
    c.rect(area.x, area.y, area.width, area.height)
    c.clip()
    for (let number = first; number <= last; number++) {
      let image = slices.get(number)
      if (!image) { image = slice(realms, area, number, lands); slices.set(number, image) }
      c.drawImage(image, area.x, area.y + number * tall, image.width * DOT, tall)
    }
    c.restore()
  }
}
