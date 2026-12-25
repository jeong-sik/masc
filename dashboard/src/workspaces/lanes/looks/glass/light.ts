/**
 * Draws the picture and shows it.
 *
 * The whole picture is painted only when something in it changed. Between two changes a frame shows the finished
 * picture, with the dust that hangs in the light and the candle in the hand over it.
 */

import { bakeryOn } from './bake'
import type { Etching } from './etch'
import { gpuOn, type Gpu, type Program, type Target } from '../kit/gpu'
import type { Sheet } from '../kit/sheets'
import { BEAM, BEAM_COURSE, BEAM_VERTICES, BLUR, DEVELOP, DOWN, DUST, DUST_COURSE, FLAMES, GLOW, NIGHT, PANE, PIECE, SHOW } from './light-shaders'
import { MARGIN } from './cartoon'
import { VELLUM, VELLUM_PAD } from './materials'
import { FULL, RECT, SPOTS } from './shader-parts'
import { waxShelf, type WaxShelf } from './wax-shelf'
import type { Rect } from './window'

/** Vec4s to a beam, a grain of dust, a flame or a glow. */
export const BEAM_PARTS = 4
export const DUST_PARTS = 5
export const SPOT_PARTS = 2

export interface Lit extends Rect { readonly lit: number }

export interface Picture {
  readonly window: Rect & { readonly shoulder: number }
  /** Parts of the window, from its upper left corner, each as bright as it stands now. */
  readonly glass: readonly (Lit & { readonly quarry: boolean })[]
  readonly wax: readonly (Lit & { readonly part: readonly [number, number, number, number] })[]
  readonly letters: readonly (Lit & { readonly seed: number })[]
  readonly beams: Float32Array
  readonly glows: Float32Array
  readonly flames: Float32Array
}

export interface Moment {
  /** Seconds. */
  readonly time: number
  /** From 0, the picture before, to 1, the picture now. */
  readonly mix: number
  readonly hand: { readonly x: number; readonly y: number; readonly glow: number }
}

export interface Light {
  /** Whether the browser has built the programs. Asked before that, it would hold the page until it has. */
  readonly ready: () => boolean
  readonly wax: WaxShelf
  readonly resize: (width: number, height: number, scale: number) => void
  /** Makes the glass of another window. It is seen from the next `hang` on. */
  readonly glaze: (colour: Sheet, lead: Sheet, cuts: Sheet) => void
  readonly etch: (words: readonly Etching[]) => void
  readonly hang: () => void
  readonly dust: (grains: Float32Array) => void
  /** Paints a new picture. What is on the screen now becomes the picture before. */
  readonly paint: (picture: Picture, shown: number) => void
  readonly show: (moment: Moment) => void
}

/** The programs of `gpu`, and whether all of them are built. */
function builderOn(gl: WebGL2RenderingContext): { readonly gpu: Gpu; readonly ready: () => boolean } {
  const gpu = gpuOn(gl), side = gl.getExtension('KHR_parallel_shader_compile')
  let building: Program[] = []
  return {
    gpu: { ...gpu, program: (vertex, fragment) => { const made = gpu.program(vertex, fragment); building.push(made); return made } },
    ready() {
      if (side !== null && !gl.isContextLost()) building = building.filter(({ it }) => gl.getProgramParameter(it, side.COMPLETION_STATUS_KHR) !== true)
      else building = []
      return building.length === 0
    },
  }
}

interface Pane { readonly glass: Target; readonly words: WebGLTexture }

export function lightOn(gl: WebGL2RenderingContext): Light {
  const { gpu, ready } = builderOn(gl), bakery = bakeryOn(gpu), wax = waxShelf(gpu, bakery)
  const night = gpu.program(FULL, NIGHT), glow = gpu.program(SPOTS, GLOW), beam = gpu.program(BEAM_COURSE, BEAM), pane = gpu.program(RECT, PANE)
  const piece = gpu.program(RECT, PIECE), vellum = gpu.program(RECT, VELLUM), flame = gpu.program(SPOTS, FLAMES)
  const down = gpu.program(FULL, DOWN), blur = gpu.program(FULL, BLUR), develop = gpu.program(FULL, DEVELOP), show = gpu.program(FULL, SHOW), dust = gpu.program(DUST_COURSE, DUST)
  const beams = gpu.strip(BEAM_PARTS, true), glows = gpu.strip(SPOT_PARTS, true), flames = gpu.strip(SPOT_PARTS, true), grains = gpu.strip(DUST_PARTS, false)

  interface Room { readonly w: number; readonly h: number; readonly scale: number; readonly wall: Target; readonly bright: Target; readonly near: readonly [Target, Target]; readonly far: readonly [Target, Target]; readonly shown: readonly [Target, Target, Target] }
  let room: Room | null = null
  let hung: Pane | null = null, made: Pane | null = null
  let now = 0, before = 0, grainCount = 0
  let window: Picture['window'] = { x: 0, y: 0, w: 0, h: 0, shoulder: 0 }

  const pass = (program: Program, from: Target, to: Target, dx: number, dy: number) => {
    gpu.into(to)
    gl.useProgram(program.it)
    gpu.bind(program, 'uT', 0, from.texture)
    gl.uniform2f(program.at('uStep'), dx / from.w, dy / from.h)
    gpu.quad()
  }
  const spread = (from: Target, [a, b]: readonly [Target, Target], cut: number) => {
    gl.useProgram(down.it)
    gl.uniform1f(down.at('uCut'), cut)
    pass(down, from, a, 1, 1)
    pass(blur, a, b, 1, 0)
    pass(blur, b, a, 0, 1)
  }
  const mixed = (r: Room, mix: number, hand: Moment['hand']) => {
    gl.disable(gl.BLEND)
    gl.useProgram(show.it)
    gpu.bind(show, 'uBefore', 0, r.shown[before]?.texture ?? r.bright.texture)
    gpu.bind(show, 'uNow', 1, r.shown[now]?.texture ?? r.bright.texture)
    gpu.bind(show, 'uWall', 2, r.wall.texture)
    gl.uniform1f(show.at('uMix'), mix)
    gl.uniform2f(show.at('uPage'), r.w, r.h)
    gl.uniform4f(show.at('uHand'), hand.x, hand.y, 330, hand.glow)
    gl.uniform4f(show.at('uWindow'), window.x, window.y, window.w, window.h)
    gl.uniform1f(show.at('uShoulder'), window.shoulder)
    gpu.quad()
  }

  function lay(r: Room, picture: Picture) {
    const page = (program: Program) => { gl.useProgram(program.it); gl.uniform2f(program.at('uPage'), r.w, r.h) }
    const place = (program: Program, { x, y, w, h }: Rect) => { gl.uniform4f(program.at('uRect'), x, y, w, h) }
    const spots = (strip: typeof glows, data: Float32Array) => {
      strip.fill(data)
      gl.bindVertexArray(strip.array)
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, data.length / (SPOT_PARTS * 4))
    }
    gpu.into(r.bright)
    gl.disable(gl.BLEND)
    page(night)
    gpu.bind(night, 'uWall', 0, r.wall.texture)
    gpu.quad()

    gl.enable(gl.BLEND)
    gl.blendFunc(gl.ONE, gl.ONE)
    page(glow)
    gpu.bind(glow, 'uWall', 0, r.wall.texture)
    spots(glows, picture.glows)
    page(beam)
    gpu.bind(beam, 'uWall', 0, r.wall.texture)
    beams.fill(picture.beams)
    gl.bindVertexArray(beams.array)
    gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, BEAM_VERTICES, picture.beams.length / (BEAM_PARTS * 4))

    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
    if (hung !== null) {
      const { glass, words } = hung
      const w = glass.w / r.scale, h = glass.h / r.scale
      page(pane)
      gpu.bind(pane, 'uT', 0, glass.texture)
      gpu.bind(pane, 'uWords', 1, words)
      for (const part of picture.glass) {
        place(pane, { x: picture.window.x + part.x, y: picture.window.y + part.y, w: part.w, h: part.h })
        gl.uniform4f(pane.at('uPart'), (part.x + MARGIN) / w, (part.y + MARGIN) / h, part.w / w, part.h / h)
        gl.uniform1f(pane.at('uLit'), part.lit)
        gl.uniform1f(pane.at('uQuarry'), part.quarry ? 1 : 0)
        gpu.quad()
      }
    }
    page(vellum)
    for (const letter of picture.letters) {
      place(vellum, { x: letter.x - VELLUM_PAD, y: letter.y - VELLUM_PAD, w: letter.w + 2 * VELLUM_PAD, h: letter.h + 2 * VELLUM_PAD })
      gl.uniform1f(vellum.at('uSeed'), letter.seed)
      gl.uniform1f(vellum.at('uLit'), letter.lit)
      gpu.quad()
    }
    page(piece)
    gpu.bind(piece, 'uT', 0, wax.texture())
    for (const drop of picture.wax) {
      place(piece, drop)
      gl.uniform4f(piece.at('uPart'), ...drop.part)
      gl.uniform1f(piece.at('uLit'), drop.lit)
      gpu.quad()
    }
    page(flame)
    spots(flames, picture.flames)
    gl.disable(gl.BLEND)
  }

  return {
    ready,
    wax,
    resize(width, height, scale) {
      if (room !== null) for (const old of [room.wall, room.bright, ...room.near, ...room.far, ...room.shown]) gpu.drop(old)
      const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale))
      const part = (by: number) => gpu.target(Math.max(1, w >> by), Math.max(1, h >> by), true)
      room = {
        w: width, h: height, scale, wall: bakery.wall(width, height, Math.min(scale, 1.5)), bright: gpu.target(w, h, true),
        near: [part(2), part(2)], far: [part(4), part(4)], shown: [gpu.target(w, h, false), gpu.target(w, h, false), gpu.target(w, h, false)],
      }
      before = now
    },
    glaze(colour, lead, cuts) {
      const glass = bakery.glass(colour, lead, cuts), words = gl.createTexture()
      gl.bindTexture(gl.TEXTURE_2D, words)
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, glass.w, glass.h)
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
      made = { glass, words }
    },
    hang() {
      if (made === null) return
      if (hung !== null) { gpu.drop(hung.glass); gl.deleteTexture(hung.words) }
      hung = made
      made = null
    },
    etch(strips) {
      const into = made ?? hung
      if (into === null) return
      const { glass, words } = into
      gl.bindTexture(gl.TEXTURE_2D, words)
      for (const { canvas, scale, y } of strips) {
        const from = Math.round(y * scale), h = Math.min(canvas.height, glass.h - from), w = Math.min(canvas.width, glass.w)
        if (h > 0) gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, from, w, h, gl.RGBA, gl.UNSIGNED_BYTE, canvas)
      }
    },
    dust(data) {
      grainCount = data.length / (DUST_PARTS * 4)
      grains.fill(data)
    },
    paint(picture, shown) {
      if (room === null) return
      window = picture.window
      lay(room, picture)
      spread(room.bright, room.near, 0.55)
      spread(room.near[0], room.far, 0)
      const free = [0, 1, 2].find((i) => i !== now && i !== before) ?? 0
      if (shown < 1 && now !== before) {
        // The change before this one is still under way: what is seen now is where the next one starts.
        const seen = room.shown[free]
        if (seen !== undefined) { gpu.into(seen); mixed(room, shown, { x: 0, y: 0, glow: 0 }) }
        const old = before
        before = free
        now = old
      } else {
        before = now
        now = free
      }
      gpu.into(room.shown[now] ?? null)
      gl.useProgram(develop.it)
      gpu.bind(develop, 'uT', 0, room.bright.texture)
      gpu.bind(develop, 'uNear', 1, room.near[0].texture)
      gpu.bind(develop, 'uFar', 2, room.far[0].texture)
      gl.uniform2f(develop.at('uPage'), room.w, room.h)
      gpu.quad()
    },
    show({ time, mix, hand }) {
      if (room === null) return
      gpu.into(null)
      mixed(room, mix, hand)
      if (grainCount === 0) return
      gl.enable(gl.BLEND)
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_COLOR)
      gl.useProgram(dust.it)
      gl.uniform2f(dust.at('uPage'), room.w, room.h)
      gl.uniform1f(dust.at('uTime'), time)
      gl.uniform1f(dust.at('uMix'), mix)
      gl.uniform1f(dust.at('uDpr'), room.scale)
      gl.bindVertexArray(grains.array)
      gl.drawArrays(gl.POINTS, 0, grainCount)
    },
  }
}
