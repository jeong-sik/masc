/** Keeps the wax that was baked, so that a backlog that grows by one bakes one bar and not all of them. */

import type { Bakery } from './bake'
import type { Drop } from './etch'
import type { Gpu, Target } from '../kit/gpu'

export interface WaxPiece { readonly part: readonly [u: number, v: number, w: number, h: number]; readonly w: number; readonly h: number }

export interface WaxShelf {
  readonly texture: () => WebGLTexture
  /** The baked pieces of these keys, in their order. `make` draws the ones that are new. */
  readonly pieces: (wanted: readonly { readonly key: string; readonly make: () => Drop }[]) => readonly WaxPiece[]
}

const WIDTH = 1600
const FIRST_HEIGHT = 1024

export function waxShelf(gpu: Gpu, bakery: Bakery): WaxShelf {
  let target: Target = gpu.target(WIDTH, FIRST_HEIGHT, true)
  const baked = new Map<string, WaxPiece>()
  let x = 0, y = 0, low = 0
  const clear = (height: number) => {
    if (height !== target.h) { gpu.drop(target); target = gpu.target(WIDTH, height, true) }
    baked.clear()
    x = y = low = 0
  }
  const bake = (key: string, drop: Drop): boolean => {
    const { width, height } = drop.shape.canvas
    if (x + width > WIDTH) { x = 0; y = low }
    if (y + height > target.h) return false
    bakery.wax(drop.colour, drop.shape, target, x, y)
    baked.set(key, { part: [x / WIDTH, y / target.h, width / WIDTH, height / target.h], w: drop.w, h: drop.h })
    x += width
    low = Math.max(low, y + height)
    return true
  }
  return {
    texture: () => target.texture,
    pieces(wanted) {
      let round = 0
      while (!wanted.every(({ key, make }) => baked.has(key) || bake(key, make()))) clear(round++ === 0 ? target.h : target.h * 2)
      return wanted.flatMap(({ key }) => baked.get(key) ?? [])
    },
  }
}
