/** Turns drawn shapes into materials: glass with its lead, and drops of wax. */

import type { Gpu, Program, Target } from '../kit/gpu'
import type { Sheet } from '../kit/sheets'
import { GLASS, SOFTEN, WALL, WAX } from './materials'
import { FULL } from './shader-parts'

type Vec3 = readonly [number, number, number]

export interface Bakery {
  readonly wall: (width: number, height: number, scale: number) => Target
  readonly glass: (colour: Sheet, lead: Sheet, cuts: Sheet) => Target
  /** Bakes one piece of wax into a part of `into`, given in its pixels. */
  readonly wax: (colour: Sheet, shape: Sheet, into: Target, x: number, y: number) => void
}

/** Lead is drawn as it is, and once softened into a slope. */
const LEAD_SOFT: Vec3 = [0.15, 1.7, 1.7]
const WAX_SOFT: Vec3 = [1.5, 2.6, 6]

export function bakeryOn(gpu: Gpu): Bakery {
  const { gl } = gpu
  const stone = gpu.program(FULL, WALL), soften = gpu.program(FULL, SOFTEN), glass = gpu.program(FULL, GLASS), wax = gpu.program(FULL, WAX)
  const start = (program: Program) => { gl.disable(gl.BLEND); gl.useProgram(program.it) }

  const softened = ({ canvas, scale }: Sheet, sigma: Vec3): Target => {
    const { width, height } = canvas, picture = gpu.picture(canvas)
    const across = gpu.target(width, height, true), both = gpu.target(width, height, true)
    start(soften)
    gl.uniform3f(soften.at('uSigma'), sigma[0] * scale, sigma[1] * scale, sigma[2] * scale)
    gpu.into(across)
    gpu.bind(soften, 'uT', 0, picture)
    gl.uniform1i(soften.at('uFirst'), 1)
    gl.uniform2f(soften.at('uStep'), 1 / width, 0)
    gpu.quad()
    gpu.into(both)
    gpu.bind(soften, 'uT', 0, across.texture)
    gl.uniform1i(soften.at('uFirst'), 0)
    gl.uniform2f(soften.at('uStep'), 0, 1 / height)
    gpu.quad()
    gpu.drop(across)
    gl.deleteTexture(picture)
    return both
  }

  return {
    wall(width, height, scale) {
      const made = gpu.target(Math.round(width * scale), Math.round(height * scale), true)
      start(stone)
      gpu.into(made)
      gl.uniform2f(stone.at('uSize'), width, height)
      gpu.quad()
      return made
    },
    glass(colour, lead, cuts) {
      const { width, height } = colour.canvas
      const soft = softened(lead, LEAD_SOFT), a = gpu.picture(colour.canvas), c = gpu.picture(cuts.canvas)
      const made = gpu.target(width, height, true)
      start(glass)
      gpu.into(made)
      gpu.bind(glass, 'uA', 0, a)
      gpu.bind(glass, 'uB', 1, soft.texture)
      gpu.bind(glass, 'uC', 2, c)
      gl.uniform2f(glass.at('uSize'), width / colour.scale, height / colour.scale)
      gpu.quad()
      gl.deleteTexture(a)
      gl.deleteTexture(c)
      gpu.drop(soft)
      return made
    },
    wax(colour, shape, into, x, y) {
      const { width, height } = shape.canvas
      const soft = softened(shape, WAX_SOFT), a = gpu.picture(colour.canvas)
      start(wax)
      gpu.into(into, [x, y, width, height])
      gpu.bind(wax, 'uA', 0, a)
      gpu.bind(wax, 'uB', 1, soft.texture)
      gl.uniform2f(wax.at('uSize'), width / shape.scale, height / shape.scale)
      gl.uniform2f(wax.at('uOrigin'), x / shape.scale, y / shape.scale)
      gpu.quad()
      gl.deleteTexture(a)
      gpu.drop(soft)
    },
  }
}
