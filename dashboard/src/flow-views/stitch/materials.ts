/** Plain silk with a hair of slub in it, and satin stitches. All texture coordinates are
 * CSS pixels. Only the source portrait is sampled when sewing a new hoop. */
import type { Paint } from '../kit/canvas'
import { disk, font, label, portrait, rect } from '../kit/canvas-words'
import type { Point } from '../kit/rail'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import type { Box } from '../look'

type Pen = CanvasRenderingContext2D
export const navy = '#21172a', ivory = '#fff2d1'
export const plain = font('look-stitch-print, sans-serif', 700)
export const felt = font('look-stitch-felt, look-stitch-print, sans-serif', 700)
export const cotton = ['#962e57', '#196973', '#173b73', '#643761', '#b84c31', '#166157', '#44538a', '#854347',
  '#20575d', '#435b3d', '#473644', '#2b655d', '#713250', '#963b34', '#5e4272', '#425280']
export const floss = ['#ff5679', '#85e6ec', '#b498fc', '#ffbd41', '#e49355', '#79cda6', '#b3c6ff', '#f97761',
  '#f0edac', '#f69953', '#ff8aca', '#a1d9e6', '#ffb8cd', '#ffd05d', '#c59af6', '#55d5d5']

/** Threads of raw silk are not all alike: a few are thicker for a while. */
function weave() {
  const { canvas, context: c } = sheet(180, 180, 2)
  const rand = randomOf('loom')
  for (let y = 0; y < 180; y++) for (const [x, w] of [[0, 90], [90, 90]] as const) {
    c.fillStyle = (y + x / 90) % 2 ? '#ffffff07' : '#0000000a'
    c.fillRect(x, y, w, 1)
  }
  for (let i = 0; i < 46; i++) {
    const long = 6 + rand() * 26, x = rand() * 180, y = Math.floor(rand() * 180)
    c.fillStyle = '#fff4e40e'
    c.fillRect(x, y, long, 1)
    c.fillRect(x - 180, y, long, 1)
  }
  return canvas
}

/** A topology of short, lit stitches along the luminance contours. The small
 * white stitches on the reverse follow the same contours as the full face. */
function embroider(image: HTMLImageElement, reverse: boolean) {
  const n = 100
  const source = sheet(n, n)
  source.context.drawImage(image, 0, 0, n, n)
  const pixels = source.context.getImageData(0, 0, n, n).data
  const { canvas, context: c } = sheet(n, n, 2)
  if (!reverse) c.drawImage(image, 0, 0, n, n)
  const at = (x: number, y: number) => (Math.min(n - 1, Math.max(0, y)) * n + Math.min(n - 1, Math.max(0, x))) * 4
  const light = (x: number, y: number) => {
    const i = at(x, y)
    return ((pixels[i] ?? 0) + (pixels[i + 1] ?? 0) * 2 + (pixels[i + 2] ?? 0)) / 4
  }
  c.lineCap = 'round'
  for (let y = 0; y < n; y += 2) for (let x = y % 4 ? 1 : 0; x < n; x += 2) {
    const i = at(x, y)
    const gx = light(x + 2, y) - light(x - 2, y), gy = light(x, y + 2) - light(x, y - 2)
    const angle = Math.atan2(gy, gx) + Math.PI / 2, dx = Math.cos(angle) * 1.9, dy = Math.sin(angle) * 1.9
    const line = (colour: string, width: number, offset: number) => {
      c.beginPath()
      c.moveTo(x - dx, y - dy + offset)
      c.lineTo(x + dx, y + dy + offset)
      c.lineWidth = width
      c.strokeStyle = colour
      c.stroke()
    }
    if (reverse) {
      c.globalAlpha = Math.min(1, Math.hypot(gx, gy) / 128)
      line(ivory, 1.35, 0)
    } else {
      line('rgba(23,10,11,.6)', 2.2, 0.8)
      line(`rgb(${pixels[i]} ${pixels[i + 1]} ${pixels[i + 2]})`, 1.95, 0)
      line('rgba(255,253,232,.45)', 0.41, -0.46)
    }
  }
  return canvas
}

export function swatches() {
  const textile = weave()
  const coloured = new WeakMap<HTMLImageElement, OffscreenCanvas>()
  const white = new WeakMap<HTMLImageElement, OffscreenCanvas>()
  const patterns = new WeakMap<Pen, CanvasPattern>()
  return {
    /** One piece of cloth, with small stitches along its edge. Silk has a sheen that runs along it. The cotton under
     *  everything else has none. */
    piece(c: Pen, points: readonly Point[], dye: string, of: 'silk' | 'cotton') {
      const [first] = points
      if (!first) return
      const xs = points.map(p => p.x), ys = points.map(p => p.y)
      const x = Math.min(...xs), y = Math.min(...ys), width = Math.max(...xs) - x, height = Math.max(...ys) - y
      const edge = new Path2D()
      for (const [i, p] of points.entries()) { if (i) edge.lineTo(p.x, p.y); else edge.moveTo(p.x, p.y) }
      edge.closePath()
      c.save()
      c.fillStyle = dye
      c.fill(edge)
      let pattern = patterns.get(c)
      if (!pattern) {
        const made = c.createPattern(textile, 'repeat')
        if (made) { made.setTransform(new DOMMatrix().scale(0.5)); patterns.set(c, made); pattern = made }
      }
      if (pattern) { c.fillStyle = pattern; c.fill(edge) }
      if (of === 'silk') {
        const sheen = c.createLinearGradient(x, y, x + width, y + height)
        sheen.addColorStop(0, '#fff4e426')
        sheen.addColorStop(0.35, '#ffffff00')
        sheen.addColorStop(0.62, '#fff0dc1f')
        sheen.addColorStop(1, '#14041930')
        c.fillStyle = sheen
        c.fill(edge)
      }
      c.clip(edge)
      c.lineWidth = 2.4
      c.strokeStyle = '#0c060d8f'
      c.stroke(edge)
      c.lineWidth = 7
      c.setLineDash([1.4, 6])
      c.strokeStyle = of === 'silk' ? '#fff2d86b' : '#d9b98a24'
      c.stroke(edge)
      c.restore()
    },
    hoop(p: Paint, name: string, x: number, y: number, radius: number, open: boolean) {
      const { c } = p
      const edge = c.createLinearGradient(x - radius, y - radius, x + radius, y + radius)
      edge.addColorStop(0, '#ffdf8d')
      edge.addColorStop(0.24, '#985928')
      edge.addColorStop(0.38, ivory)
      edge.addColorStop(0.58, '#b77744')
      edge.addColorStop(1, '#562616')
      disk(c, x + 1, y + 2, radius + 1, '#170c2bb0')
      disk(c, x, y, radius, open ? edge : '#fff1d491')
      disk(c, x, y, radius - 2, open ? navy : '#29223d')
      const image = p.stage.portrait(name)
      const r = radius - 4
      if (!image) { portrait(p, name, x, y, r, navy, ivory); return }
      const cache = open ? coloured : white
      let cloth = cache.get(image)
      if (!cloth) { cloth = embroider(image, !open); cache.set(image, cloth) }
      c.save()
      disk(c, x, y, r, '#32213b')
      c.clip()
      c.drawImage(cloth, x - r, y - r, 2 * r, 2 * r)
      c.restore()
    },
  }
}

export type Cloth = ReturnType<typeof swatches>

export function button(c: Pen, x: number, y: number, r: number, dye: string) {
  disk(c, x + 0.8, y + 1.2, r, '#281412a8')
  disk(c, x, y, r, dye)
  c.lineWidth = 0.9
  c.strokeStyle = '#ffe4baab'
  c.stroke()
  disk(c, x, y, r * 0.72, '#00000026')
  for (let i = -1; i <= 1; i += 2) disk(c, x + i * r * 0.32, y, r * 0.17, '#28112b')
}

export function numberPatch(c: Pen, content: string, box: Box, colour: string) {
  const { x, y, width, height } = box
  const size = Math.min(height * 0.87, 74)
  label(c, content, rect(x + 2, y + 3, width, height), felt, size, '#290f20b0', 'center', 'figure')
  label(c, content, rect(x - 0.7, y - 1, width, height), felt, size, '#fff8e8', 'center', 'figure')
  label(c, content, box, felt, size, colour, 'center', 'figure')
}
