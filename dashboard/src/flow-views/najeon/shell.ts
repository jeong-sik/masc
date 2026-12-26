/** Mother-of-pearl tiles. Cut the radial layers once per hue, each shard
 * with its own polished ridge. The light over the cabinet moves separately. */
import { disk, font } from '../kit/canvas-words'

type Pen = CanvasRenderingContext2D
export const fine = font('look-najeon-text, serif', 680)
export const sign = font('look-najeon-text, serif', 900)
export const gilt = '#eac486'
export const ivory = '#fff0cc'
const colours = ['#98e4c4', '#f5a2be', '#ab8dea', '#aed9ff', '#efca84', '#83d9df']
const angles = [164, 338, 273, 208, 44, 186]
const TAU = Math.PI * 2
export const mother = (tint: number) => colours[tint % colours.length] ?? ivory

/** Shell changes colour across the ridge and along the direction of the cut. */
function shard(c: Pen, hue: number, angle: number, length: number, half: number, index: number) {
  const shift = Math.cos(angle - Math.PI * 0.25) * 41 + Math.sin(index * 2.4) * 35
  const gradient = c.createLinearGradient(-half, -0.35 * length, half, -length * 0.65)
  const shine = (d: number, l: number) => `hsl(${hue + shift + d} 64% ${l}%)`
  gradient.addColorStop(0, shine(36, 41))
  gradient.addColorStop(0.34, shine(-42, 71))
  gradient.addColorStop(0.56, shine(0, 88))
  gradient.addColorStop(0.64, shine(2, 64))
  gradient.addColorStop(1, shine(68, 43))
  c.beginPath()
  c.moveTo(0, 0)
  c.bezierCurveTo(-half * 1.1, -length * 0.28, -half * 1.4, -length * 0.72, 0, -length)
  c.bezierCurveTo(half * 1.6, -length * 0.77, half, -length * 0.25, 0, 0)
  c.fillStyle = gradient
  c.fill()
  c.lineWidth = 0.9
  c.strokeStyle = '#241d36'
  c.stroke()
  c.save()
  c.clip()
  for (let i = 0; i < 8; i++) {
    const t = (i + 0.5) / 8, y = -t * length
    c.beginPath()
    c.moveTo(-half, y)
    c.lineTo(half * 0.2, y + Math.sin(angle + i) * 2.5)
    c.lineTo(half * 1.2, y - half * 0.4)
    c.strokeStyle = i % 2 ? '#fff7eb90' : '#28062d88'
    c.lineWidth = 0.68
    c.stroke()
  }
  c.restore()
}

function flower(hue: number) {
  const canvas = document.createElement('canvas')
  const side = 300
  canvas.width = canvas.height = side
  const c = canvas.getContext('2d')
  if (!c) return canvas
  c.translate(side / 2, side / 2)
  for (let ring = 6; ring >= 1; ring--) {
    const n = 5 + ring * 2
    for (let j = 0; j < n; j++) {
      const a = TAU * j / n + ring * 0.65
      const root = (ring - 1) * 15, len = 37 + 5 * ring
      c.save()
      c.rotate(a)
      c.translate(0, -root)
      shard(c, hue + ring * 11, a, len, 8 + 2.4 * ring, j)
      c.restore()
    }
  }
  disk(c, 0, 0, 14, '#30152c')
  for (let i = 0; i < 10; i++) disk(c, Math.cos(i * TAU / 10) * 10, Math.sin(i * TAU / 10) * 10, 2.3, gilt)
  disk(c, 0, 0, 6, ivory)
  return canvas
}

export function blossoms() {
  const cut = new Map<number, HTMLCanvasElement>()
  return (c: Pen, x: number, y: number, r: number, tint: number, light: number) => {
    const hue = angles[tint % angles.length] ?? 164
    let image = cut.get(hue)
    if (!image) { image = flower(hue); cut.set(hue, image) }
    c.save()
    c.shadowColor = mother(tint) + '66'
    c.shadowBlur = Math.min(20, r / 4)
    c.drawImage(image, x - r, y - r, r * 2, r * 2)
    c.shadowBlur = 0
    const beam = c.createRadialGradient(x + light * r * 0.7, y - r * 0.3, 0, x, y, r * 0.94)
    beam.addColorStop(0, '#fff5d979')
    beam.addColorStop(0.57, '#ffcfb514')
    beam.addColorStop(1, '#10061212')
    disk(c, x, y, r * 0.94, beam)
    c.restore()
  }
}

export function pearl(c: Pen, x: number, y: number, r: number, tint: string) {
  const g = c.createRadialGradient(x - r * 0.3, y - r * 0.3, 0, x, y, r)
  g.addColorStop(0, '#ffffff')
  g.addColorStop(0.48, tint)
  g.addColorStop(1, '#653f54')
  disk(c, x, y, r, g)
}

export function leaf(c: Pen, x: number, y: number, angle: number, size: number, hue: string) {
  c.save()
  c.translate(x, y)
  c.rotate(angle)
  const g = c.createLinearGradient(0, 0, size, 0)
  g.addColorStop(0, '#765439')
  g.addColorStop(0.38, hue)
  g.addColorStop(0.68, '#fff5c4')
  g.addColorStop(1, hue)
  c.fillStyle = g
  c.beginPath()
  c.moveTo(0, 0)
  c.quadraticCurveTo(size * 0.5, -0.55 * size, size, 0)
  c.quadraticCurveTo(size * 0.5, 0.35 * size, 0, 0)
  c.fill()
  c.restore()
}
