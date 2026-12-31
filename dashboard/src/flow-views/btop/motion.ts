/** What moves: flames that breathe, embers over too much work, deliveries on their way, and the line in the hand. */

import type { Candle } from '../candle'
import type { Lighting } from '../kit/lighting'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import type { SceneKeeper } from '../scene'
import { cssOf, FLAMES, heat, shade } from './colours'
import { loadShare } from './gauges'
import type { Plan } from './plan'
import { alongAt, type Face, type Point, type Spill, type Thread } from './streams'

const SPRITE = 64
const EMBERS_MOST = 70
/** Light that drips from a broken line. */
const SPARKS = 16
/** Seconds a delivery is on its way, and how long the face it reached stays bright. */
const WAY = 1.5
const FLASH = 0.9
export const TRAVEL_LASTS = WAY + FLASH
/** While less motion is asked for, the moment that is shown. */
export const STILL_AT = 9.6

/** A delivery that left its flow at `at`, in seconds of the look's clock. */
export interface Travel { readonly thread: Thread; readonly at: number }

export interface MotionState {
  readonly time: number
  readonly plan: Plan
  /** Where light spills out of a torn line. */
  readonly spills: readonly Spill[]
  readonly keepers: ReadonlyMap<string, SceneKeeper>
  readonly shine: Lighting
  readonly travels: readonly Travel[]
  /** Lines without an end in the scene: in the hand, or not yet answered by the server. */
  readonly loose: readonly { readonly points: readonly Point[]; readonly tint: number; readonly firm: boolean }[]
  /** Nothing speaks of now while a half hour of the past is shown. */
  readonly past: boolean
}

export interface Motion {
  readonly canvas: HTMLCanvasElement
  readonly resize: (w: number, h: number) => void
  readonly draw: (state: MotionState) => void
}

/** Where the flame stands in the round portrait, as a share of it: over the top of the wax. */
const flameAt = (candle: Candle, face: Face) => ({ x: face.x + candle.flameLean * face.r * 0.4, y: face.y - face.r + 2 * face.r * (0.7 - 0.65 * candle.halfHeight - 0.093 * candle.flameSize) })

interface Ember { readonly dx: number; readonly drift: number; readonly rise: number; readonly speed: number; readonly start: number }

export function motionOn(candleOf: (keeper: string) => Candle | null): Motion {
  const canvas = document.createElement('canvas'), o = canvas.getContext('2d')
  if (o === null) throw new Error('no 2d context')
  canvas.className = 'motion'
  let w = 1, h = 1, dirty = false
  const sprites = new Map<string, OffscreenCanvas>(), embers = new Map<string, readonly Ember[]>(), phases = new Map<string, number>()

  const sprite = (key: string, strong: string, middle: string, none: string): OffscreenCanvas => {
    const known = sprites.get(key)
    if (known !== undefined) return known
    const { canvas: made, context } = sheet(SPRITE, SPRITE), glow = context.createRadialGradient(SPRITE / 2, SPRITE / 2, 0, SPRITE / 2, SPRITE / 2, SPRITE / 2)
    glow.addColorStop(0, strong); glow.addColorStop(0.36, middle); glow.addColorStop(1, none)
    context.fillStyle = glow
    context.fillRect(0, 0, SPRITE, SPRITE)
    sprites.set(key, made)
    return made
  }
  const halo = (tint: number) => sprite(`t${tint}`, shade(tint, 0.9, 0.95), shade(tint, 0.66, 0.35), shade(tint, 0.6, 0))
  const torn = sprite('torn', 'rgba(255,120,80,0.8)', 'rgba(255,61,52,0.25)', 'rgba(255,61,52,0)')
  const spot = (image: OffscreenCanvas, x: number, y: number, r: number) => o.drawImage(image, x - r, y - r, r * 2, r * 2)
  const phaseOf = (keeper: string) => { let phase = phases.get(keeper); if (phase === undefined) phases.set(keeper, phase = randomOf(keeper)() * 20); return phase }
  const embersOf = (keeper: string) => {
    let list = embers.get(keeper)
    if (list === undefined) {
      const random = randomOf(`embers of ${keeper}`)
      list = Array.from({ length: EMBERS_MOST }, () => { const side = random() - 0.5; return { dx: side * 0.12, drift: side * 1.1, rise: 0.4 + 0.75 * random(), speed: 0.12 + 0.17 * random(), start: random() } })
      embers.set(keeper, list)
    }
    return list
  }

  function flame(keeper: string, face: Face, time: number, wide: number, strength: number): void {
    if (o === null) return
    const candle = candleOf(keeper)
    if (candle === null) return
    const at = flameAt(candle, face), t = time + phaseOf(keeper), flicker = 0.8 + 0.13 * Math.sin(t * 5.1) + 0.07 * Math.sin(t * 12.7 + 1)
    const [r, g, b] = FLAMES[candle.flame]
    o.globalAlpha = strength * flicker
    spot(sprite(candle.flame, cssOf([r, g, b], 0.6), cssOf([r, g, b], 0.17), cssOf([r, g, b], 0)), at.x, at.y, face.r * wide * candle.flameSize)
  }

  return {
    canvas,
    resize(width, height) { w = width; h = height; canvas.width = w; canvas.height = h; canvas.style.width = `${w}px`; canvas.style.height = `${h}px` },
    draw({ time, plan, spills, keepers, shine, travels, loose, past }) {
      if (dirty) o.clearRect(0, 0, w, h)
      dirty = true
      for (const { ask, folded, face, x, y } of plan.head.asks) if (shine.whole || shine.ask(ask)) flame(ask.keeper, { x: x + face / 2, y: y + face / 2, r: face / 2 }, time, folded ? 1.4 : 2.6, 1)
      if (!past) for (const seat of plan.seats) {
        const keeper = keepers.get(seat.keeper)
        if (keeper?.activity !== 'turning' || !shine.keeper(seat.keeper)) continue
        flame(seat.keeper, seat.face, time, 1.35, 1)
      }
      if (!past) for (const seat of plan.seats) {
        if (seat.kind !== 'big' && seat.kind !== 'panel') continue
        const candle = candleOf(seat.keeper), { face } = seat, from = candle === null ? { x: face.x, y: face.y - face.r * 0.4 } : flameAt(candle, face), backlog = keepers.get(seat.keeper)?.backlog ?? 0
        const colours = [heat(0.44), heat(0.68), heat(0.98)], dim = shine.keeper(seat.keeper) ? 1 : 0.06
        for (const ember of embersOf(seat.keeper).slice(0, Math.round(EMBERS_MOST * loadShare(backlog) ** 1.5))) {
          const u = (time * ember.speed + ember.start) % 1, x = from.x + face.r * (ember.dx + ember.drift * u ** 1.3) + Math.sin(u * 6 + ember.start * 40) * 5 * u, y = from.y - face.r * 0.12 - u ** 0.8 * face.r * ember.rise * 1.15
          o.fillStyle = colours[Math.min(2, Math.floor(u * 3.4))] ?? ''
          o.globalAlpha = Math.min(1, u * 6) * (1 - u) ** 0.7 * dim
          o.fillRect(x, y, 2, 2)
          o.globalAlpha *= 0.22
          o.fillRect(x - 1.5, y - 1.5, 5, 5)
        }
      }
      if (!past) for (const { flow, x, y } of spills) {
        const lit = shine.flow(flow) ? 1 : 0.1, random = randomOf(`spill of ${flow}`)
        for (let i = 0; i < SPARKS; i++) {
          const start = random(), side = random(), u = (time * (0.4 + 0.3 * random()) + start) % 1, px = x + 2 + side * 26 * u, py = y - 9 * side * u + 62 * u * u
          o.fillStyle = u < 0.2 ? '#ffe2ce' : u < 0.55 ? '#ff8a4c' : '#ff3d34'
          o.globalAlpha = lit * Math.min(1, u * 8) * (1 - u) ** 0.8
          o.fillRect(px, py, 2, 2)
          o.globalAlpha *= 0.25
          o.fillRect(px - 1.5, py - 1.5, 5, 5)
        }
        o.globalAlpha = lit
        spot(torn, x + 1, y, 15 + Math.sin(time * 7 + x))
      }
      o.globalCompositeOperation = 'lighter'
      for (const { thread, at } of travels) {
        const age = time - at
        if (age < 0 || age > TRAVEL_LASTS) continue
        const { face, tint } = thread
        if (age < WAY) {
          const u = age / WAY, along = thread.length * (u < 0.5 ? 2 * u * u : 1 - (2 - 2 * u) ** 2 / 2)
          for (let i = 11; i >= 0; i--) {
            const p = alongAt(thread.points, Math.max(0, along - i * 5))
            o.globalAlpha = (1 - i / 12) ** 1.6
            spot(halo(tint), p.x, p.y, i === 0 ? 13 : 6 - i * 0.3)
          }
        } else {
          const u = (age - WAY) / FLASH
          o.globalAlpha = (1 - u) ** 1.5
          spot(halo(tint), face.x, face.y, face.r * (1.2 + 0.9 * u))
          o.globalAlpha = 1 - u
          o.strokeStyle = shade(tint, 0.95)
          o.lineWidth = 2
          o.beginPath(); o.arc(face.x, face.y, face.r * (1 + 0.45 * u), 0, Math.PI * 2); o.stroke()
        }
      }
      for (const { points, tint, firm } of loose) {
        const head = points.at(-1)
        if (head === undefined) continue
        for (const [width, alpha, t] of [[12, 0.16, 0.6], [5, 0.4, 0.66], [2, 1, 0.92]] as const) {
          o.globalAlpha = alpha * (firm ? 1 : 0.8)
          o.strokeStyle = shade(tint, t)
          o.lineWidth = width
          o.lineCap = 'round'
          o.setLineDash(firm ? [] : [2, 9])
          o.beginPath()
          for (const [i, [x, y]] of points.entries()) if (i === 0) o.moveTo(x, y); else o.lineTo(x, y)
          o.stroke()
        }
        o.setLineDash([])
        o.globalAlpha = 1
        if (firm) spot(halo(tint), head[0], head[1], 20 + 2 * Math.sin(time * 9))
      }
      o.globalCompositeOperation = 'source-over'
      o.globalAlpha = 1
    },
  }
}
