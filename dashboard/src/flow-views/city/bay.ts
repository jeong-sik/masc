/** The water, and an island under each flow. The small houses and the trees of the town stand together on the islands.
 * The water between them stays open: it carries only the light that falls on it. Nothing here counts anything. */
import { disk, inView } from '../kit/canvas-words'
import type { Paint } from '../kit/canvas'
import { limbsOf, type Garland, type Hanging } from '../kit/garland'
import type { Point } from '../kit/rail'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import { building, fog, quad, tone } from './land'
import type { District } from './plan'

type Pen = CanvasRenderingContext2D
type House = (place: Hanging, heading: 1 | -1) => Point
const W = 640, H = 420

/** Short flat glints, thicker where the swell is. */
function swell() {
  const { canvas, context: c } = sheet(W, H), rnd = randomOf('city.water')
  for (let i = 0; i < 620; i++) {
    const x = rnd() * W, y = rnd() * H, crest = Math.sin(y * 4 * Math.PI / H + 1.3 * Math.sin(x * 2 * Math.PI / W))
    if (crest < rnd() * 1.4 - 0.7) continue
    c.fillStyle = `rgb(150 186 235 / ${0.05 + 0.08 * rnd()})`
    c.fillRect(x, y, 8 + rnd() * 26, 1)
  }
  return canvas
}

function shore(c: Pen, spots: readonly { readonly at: Point; readonly reach: number }[], ways: readonly (readonly Point[])[], colour: string, more: number, drop: number) {
  c.fillStyle = c.strokeStyle = colour
  c.lineCap = c.lineJoin = 'round'
  c.lineWidth = 26 + 2 * more
  for (const way of ways) {
    c.beginPath()
    for (const [i, { x, y }] of way.entries()) { if (i) c.lineTo(x, y + drop); else c.moveTo(x, y + drop) }
    c.stroke()
  }
  for (const { at: { x, y }, reach } of spots) {
    c.beginPath()
    c.ellipse(x, y - reach * 0.1 + drop, reach + more, reach * 0.46 + more, 0, 0, 2 * Math.PI)
    c.fill()
  }
}

function tree(c: Pen, x: number, y: number, dark: boolean) {
  c.beginPath()
  c.moveTo(x - 4.5, y)
  c.lineTo(x, y - 14)
  c.lineTo(x + 4.5, y)
  c.fillStyle = dark ? '#1c4a52' : '#2f6d6b'
  c.fill()
}

/** A few low houses and trees behind the one that somebody lives in. */
function quarter(c: Pen, { x, y }: Point, reach: number, name: string, hue: string) {
  const rnd = randomOf('city.' + name)
  for (const side of [-1, 1]) for (let i = 0; i < 3; i++) {
    const u = x + side * reach * (0.5 + 0.17 * i + 0.05 * rnd()), v = y - reach * (0.3 - 0.13 * i)
    if (rnd() < 0.42) { tree(c, u, v, true); tree(c, u + 6, v + 2, false) } else building(c, u, v, 6 + rnd() * 3, 9 + rnd() * 16 * (1 - i * 0.25), '#5d5478', rnd() < 0.5 ? hue : fog, true)
  }
}

/** Light lies on the water in broken lines, longer than it is wide. */
function reflection(c: Pen, { x, y }: Point, wide: number, long: number, hue: string, name: string) {
  const rnd = randomOf('light.' + name)
  for (let d = 0; d < long; d += 6) {
    const w = wide * (0.35 + 0.65 * rnd()) * (1 - 0.6 * d / long)
    c.globalAlpha = 0.34 * (1 - d / long)
    c.fillStyle = hue
    c.fillRect(x - w / 2 + 5 * (rnd() - 0.5), y + d, w, 1.8)
  }
}

function island(p: Paint, street: Garland, house: House) {
  const { c } = p, { route: { flow, number }, heart, places, heading, continued } = street
  const hue = flow.on ? tone(flow.tint) : '#8d8299'
  const own = continued ? 52 : number === 1 ? 118 : 84
  const spots = [{ at: heart, reach: own, name: flow.id }, ...places.map(place => ({ at: house(place, heading), reach: place.width > 150 ? 72 : 60, name: place.stop.receiver.end.key }))]
  const ways = limbsOf(street).flatMap(({ stem, branch, place }) => [stem, [...branch, house(place, heading)]])
  c.save()
  for (const { at, reach, name } of spots) reflection(c, { x: at.x, y: at.y + reach * 0.4 + 12 }, reach, 54, hue, name)
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.5
  shore(c, spots, ways, '#070b1c', 3, 10)
  shore(c, spots, ways, hue + '55', 3, 1)
  shore(c, spots, ways, '#1e2140', 1.5, 0)
  shore(c, spots, ways, '#272a4b', -4, -1)
  for (const { at, reach, name } of [...spots].sort((a, b) => a.at.y - b.at.y)) quarter(c, at, reach, name, hue)
  c.restore()
}

function boat(c: Pen, x: number, y: number) {
  for (let d = 4; d < 26; d += 6) { c.fillStyle = `rgb(255 219 152 / ${0.3 - d / 100})`; c.fillRect(x - 3 + d % 4, y + d, 9, 1.4) }
  quad(c, '#7d5c5f', x - 8, y, 17, -6, 6, 3)
  quad(c, '#d9b48e', x - 8, y - 2, 17, -6, 6, 3)
  c.fillStyle = '#ffe093'
  c.fillRect(x + 3, y - 13, 1.4, 9)
  disk(c, x + 3.7, y - 13, 2, '#fff1c4')
}

export function bay(house: House) {
  let water: CanvasPattern | null = null
  return (p: Paint, map: District) => {
    const { c, top, width, height } = p
    const deep = c.createLinearGradient(0, top, width * 0.3, top + height)
    deep.addColorStop(0, '#1a1738')
    deep.addColorStop(0.45, '#0f1b39')
    deep.addColorStop(1, '#101630')
    c.fillStyle = deep
    c.fillRect(0, top, width, height)
    water ??= c.createPattern(swell(), 'repeat')
    if (water) { c.fillStyle = water; c.fillRect(0, top, width, height) }
    // One boat to a square of the bay, where no island is.
    const cell = 420, near = map.regions
    for (let row = Math.floor(top / cell); row * cell < top + height; row++) for (let column = 0; column * cell < width; column++) {
      const rnd = randomOf(`boat.${column}.${row}`), x = (column + 0.1 + 0.8 * rnd()) * cell, y = (row + 0.1 + 0.8 * rnd()) * cell
      if (x < width - 30 && y > map.sign + 20 && near.every(r => x < r.x - 40 || x > r.x + r.width + 40 || y < r.y - 30 || y > r.y + r.height + 30)) boat(c, x, y)
    }
    for (const street of map.streets) if (inView(p, { ...street, y: street.y - 20, height: street.height + 80 })) island(p, street, house)
  }
}
