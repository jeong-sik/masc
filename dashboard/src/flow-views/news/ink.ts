/** Four overprinted separations. This filter only sees an already loaded
 * portrait, never a URL or the contents of a Keeper's message. */
import { spritesOf } from '../kit/candles/sprites'
import type { Paint } from '../kit/canvas'
import { disk, portrait } from '../kit/canvas-words'
import { sheet } from '../kit/sheets'
import type { LookStage } from '../look'

export const black = '#201624', red = '#b31e28', blue = '#1e45aa', paper = '#ffe4d5'
export const pigments = ['#dc2b19', '#214cc3', '#ed8f10', '#16825e', '#8c2288', '#008798', '#aa2034', '#644dba',
  '#c2530e', '#314597', '#955912', '#813847', '#dc457d', '#007083', '#684133', '#44543e']

export function raster(c: CanvasRenderingContext2D) {
  const { canvas, context } = sheet(5, 5)
  context.fillStyle = '#ffe6d69c'
  context.beginPath()
  context.arc(2.5, 2.5, 1, 0, 2 * Math.PI)
  context.fill()
  return c.createPattern(canvas, 'repeat')
}

function screen(image: HTMLImageElement) {
  const n = 160, sample = sheet(n, n)
  sample.context.drawImage(image, 0, 0, n, n)
  const pixels = sample.context.getImageData(0, 0, n, n).data
  const { context: c, canvas } = sheet(n, n, 2)
  c.fillStyle = paper
  c.fillRect(0, 0, n, n)
  c.globalCompositeOperation = 'multiply'
  const step = 4
  for (let j = 0; j < n; j += step) for (let i = 0; i < n; i += step) {
    const at = (j * n + i) * 4
    const r = 1 - (pixels[at] ?? 255) / 255
    const g = 1 - (pixels[at + 1] ?? 255) / 255
    const b = 1 - (pixels[at + 2] ?? 255) / 255
    const k = Math.min(r, g, b)
    const dot = (tone: number, colour: string, offset: number) => {
      if (tone <= 0) return
      c.beginPath()
      c.arc(i + 2 + offset, j + 2, Math.sqrt(tone) * step * 0.62, 0, Math.PI * 2)
      c.fillStyle = colour
      c.fill()
    }
    dot(b - k, '#ffbc11', -1)
    dot(g - k, '#ff2655', 1)
    dot(r - k, '#3e7bfc', 0.5)
    dot(k, black, 0)
  }
  return canvas
}

export function press(stage: LookStage) {
  const photos = new WeakMap<HTMLImageElement, OffscreenCanvas>()
  const sprites = spritesOf(stage.candle)
  let body: ReturnType<LookStage['candle']> = null
  return {
    photo(p: Paint, name: string, x: number, y: number, radius: number) {
      const image = stage.portrait(name)
      if (!image) { portrait(p, name, x, y, radius, black, paper); return }
      let printed = photos.get(image)
      if (!printed) {
        printed = screen(image)
        photos.set(image, printed)
      }
      p.c.save()
      disk(p.c, x, y, radius, black)
      p.c.clip()
      p.c.drawImage(printed, x - radius, y - radius, radius * 2, radius * 2)
      p.c.restore()
    },
    candle(p: Paint, name: string, x: number, y: number, h: number, dots: CanvasPattern | null) {
      const next = stage.candle(name)
      if (next === null) { portrait(p, name, x, y + h / 2, Math.min(44, h / 2), black, paper); return }
      if (next !== body) { sprites.forget(2); body = next }
      const unit = Math.min(115, h / (next.halfHeight * 2 + 0.62))
      const sprite = sprites.of(name, unit, 'awake'), fire = sprites.flameOf(name)
      const base = y + h - 3
      const { c } = p
      c.save()
      c.translate(x, base)
      const tip = -unit * next.halfHeight * 2
      const flame = (dx: number, s: number) => {
        c.save()
        c.translate(dx, tip)
        c.scale(unit * s, unit * s)
        c.beginPath()
        c.moveTo(fire.lean, -0.46)
        c.bezierCurveTo(0.03, -0.34, -0.3, -0.15, 0, 0)
        c.bezierCurveTo(0.23, -0.09, 0.04, -0.26, fire.lean, -0.46)
        c.fillStyle = fire.outer
        c.fill()
        if (dots) { c.fillStyle = dots; c.fill() }
        disk(c, 0, -0.1, 0.064, fire.heart)
        c.restore()
      }
      if (fire.twin) { flame(-unit * 0.08, fire.size * 0.82); flame(unit * 0.08, fire.size * 0.7) }
      else flame(0, fire.size)
      c.drawImage(sprite.canvas, -sprite.foot.x, -sprite.foot.y, sprite.width, sprite.height)
      if (dots) {
        c.fillStyle = dots
        const w = next.halfWidth * unit
        c.fillRect(-w, tip, 2 * w, -tip)
      }
      c.restore()
    },
  }
}

export type Press = ReturnType<typeof press>
