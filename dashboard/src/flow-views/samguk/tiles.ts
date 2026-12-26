/** Colour-indexed tiles, portraits and candles on an integer pixel grid. */
import { font, label, rect } from '../kit/canvas-words'
import type { Paint } from '../kit/canvas'
import { initialsOf } from '../kit/faces'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import { drawCreature, drawSmall } from '../kit/pixels/creature'
import type { Colour } from '../kit/pixels/dots'

export const ink = '#160e20', gold = '#ffce64', paper = '#ffe6bd', red = '#bc3735', shade = '#572032', blue = '#22274f'
export const regular = font('look-samguk-type, sans-serif', 700)
export const heavy = font('look-samguk-bold, sans-serif', 800)
const flags = ['#e6613c', '#7dbeff', '#ff96ae', '#69d5b8', '#c38cfc', '#ffc342', '#85e663', '#70ddd6']
export const banner = (tint: number) => flags[tint % flags.length] ?? gold
const dots: Record<Colour, string> = {
  off: ink, ghost: blue, mid: '#6a3941', ink, ivory: paper, peach: '#ffb788', mint: '#80e4bb',
  lavender: '#c59cfc', sky: '#8ed6fc', butter: '#ffeb82', rose: '#ff9ca8', charcoal: '#534657',
  ember: '#ff6026', azure: '#4488ee', jade: '#1cc576', violet: '#ac46cd', pink: '#fa3c68', gold,
  crimson: '#bf2428', soot: '#361a18', brass: '#de8940', bone: paper, blossom: '#e97495', white: '#fff1cc',
  blood: red, leaf: '#43a03a', blue: '#376595', silver: '#c5d6e2', oak: '#a55821',
}

export type Pen = CanvasRenderingContext2D
type AnyPen = Pen | OffscreenCanvasRenderingContext2D

export function fill(c: AnyPen, x: number, y: number, w: number, h: number, colour: string) {
  c.fillStyle = colour
  c.fillRect(Math.round(x), Math.round(y), Math.round(w), Math.round(h))
}

export function bevel(c: Pen, x: number, y: number, w: number, h: number, face: string, edge = gold) {
  fill(c, x, y, w, h, ink)
  fill(c, x + 1, y + 1, w - 2, h - 2, edge)
  fill(c, x + 3, y + 3, w - 4, h - 4, shade)
  fill(c, x + 3, y + 3, w - 6, h - 6, face)
}

export function soldier(p: Paint, name: string, x: number, y: number, lit: boolean, small = false, step = 2) {
  const draw = small ? drawSmall : drawCreature
  const tick = p.arriving.length === 0 ? 0 : Math.floor(p.progress * 6)
  draw((px, py, colour = 'ink') => fill(p.c, x + px * step, y + py * step, step, step, dots[colour]),
    0, 0, p.stage.candle(name), { wax: 0.6, lit, tick })
}

/** Ordered dithering and 4 bits per channel, without replacing the actual face. */
function relief(image: HTMLImageElement) {
  const size = 32
  const { canvas, context: c } = sheet(size, size)
  c.drawImage(image, 0, 0, size, size)
  const pixels = c.getImageData(0, 0, size, size)
  const order = [-8, 3, 7, -2]
  for (let i = 0; i < size * size; i++) {
    const bias = order[(i % 2) + Math.floor(i / size) % 2 * 2] ?? 0
    for (let k = 0; k < 3; k++) {
      const n = (pixels.data[i * 4 + k] ?? 0) + bias
      pixels.data[i * 4 + k] = Math.round(n / 17) * 17
    }
  }
  c.putImageData(pixels, 0, 0)
  return canvas
}

export function portraits() {
  const faces = new WeakMap<HTMLImageElement, OffscreenCanvas>()
  return (p: Paint, name: string, x: number, y: number, side: number) => {
    const { c } = p, image = p.stage.portrait(name)
    bevel(c, x - 3, y - 3, side + 6, side + 6, blue, '#ad6744')
    if (!image) {
      label(c, initialsOf(name), rect(x, y, side, side), heavy, 16, gold, 'center')
      return
    }
    let face = faces.get(image)
    if (!face) { face = relief(image); faces.set(image, face) }
    c.drawImage(face, Math.round(x), Math.round(y), side, side)
  }
}
export type Portraits = ReturnType<typeof portraits>

const lands = [
  ['#43672f', '#548241', '#8f9451'], ['#875135', '#9b5733', '#ba814b'],
  ['#34475e', '#486084', '#79819a'], ['#375c48', '#49785f', '#869650'],
  ['#5f4359', '#744770', '#945068'], ['#806230', '#a48137', '#b9994b'],
] as const

function terrain(tint: number) {
  const { canvas, context: c } = sheet(168, 93)
  const dice = randomOf('samguk-' + tint)
  const [ground, hill, high] = lands[tint] ?? lands[0]
  fill(c, 0, 0, 168, 93, ground)
  for (let i = 0; i < 1840; i++) {
    fill(c, dice() * 168, dice() * 93, 1 + dice() * 2, 1, i % 5 ? hill : high)
  }
  for (let i = 0; i < 17; i++) {
    const x = dice() * 168, y = dice() * 92, h = 6 + Math.floor(9 * dice())
    for (let j = 0; j < h; j++) {
      fill(c, x - j, y + j, j * 2 + 1, 1, '#4c3933')
      fill(c, x - j, y + j, j + 1, 1, j <= 2 ? paper : '#906858')
      if (j % 2) fill(c, x - j + 2, y + j, Math.max(1, j - 2), 1, j > 3 ? high : paper)
    }
  }
  for (let i = 0; i < 78; i++) {
    const x = dice() * 168, y = dice() * 93
    fill(c, x, y + 4, 2, 3, '#4a2b2b')
    fill(c, x - 2, y + 2, 5, 3, '#203a30')
    fill(c, x - 1, y, 3, 4, '#2d5031')
    fill(c, x - 1, y + 1, 1, 2, '#94b854')
  }
  return canvas
}

export function provinces() {
  const tiles = lands.map((_, i) => terrain(i))
  return (p: Paint, colour: number, x: number, y: number, width: number, height: number) => {
    const { c } = p, tile = tiles[colour % tiles.length] ?? tiles[0]
    if (!tile) return
    c.save()
    c.beginPath()
    c.rect(x, y, width, height)
    c.clip()
    const a = 2 * tile.width, b = 2 * tile.height
    for (let j = Math.floor(Math.max(p.top, y) / b) * b; j < Math.min(p.top + p.height, y + height); j += b) {
      for (let i = Math.floor(x / a) * a; i < x + width; i += a) c.drawImage(tile, i, j, a, b)
    }
    for (let i = 0; i < width; i += 2) {
      const at = y + 3 + Math.round(2 * Math.sin((x + i) / 13))
      fill(c, x + i, at - 4, 2, 11, '#302449')
      fill(c, x + i, at - 3, 2, 8, '#275287')
      fill(c, x + i, at - 2, 2, 2, '#729ac2')
    }
    fill(c, x, y, 4, height, '#254173')
    fill(c, x + 1, y, 1, height, '#72adb6')
    c.restore()
  }
}
