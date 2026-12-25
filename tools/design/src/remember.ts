// What a drawing is remembered by, so that a later one can be told apart from
// it in words, and a place on it can be pointed at. Plain JSON.
import type { Placed } from './eyes/nodes.ts'
import { nameOf } from './frames.ts'
import type { Shown } from './studio.ts'
import type { Values } from './values.ts'

export interface Remembered { readonly frame: string; readonly width: number; readonly height: number; readonly nodes: readonly Placed[] }

export function remember({ seen: { frame, whole, nodes } }: Shown, _values: Values): Remembered {
  return { frame: nameOf(frame), width: whole.width, height: whole.height, nodes }
}
