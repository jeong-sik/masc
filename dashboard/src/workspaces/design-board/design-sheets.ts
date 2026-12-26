/** Drafts of one design on the stage, in one frame at a time. */

import { useEffect, useState } from 'react'
import type { Board } from './design-board'
import { frameLike, framesOf, picturesIn, shotOf, type Frame, type Lot } from './design-frames'
import { usePinning, type Pinning } from './design-pinning'
import type { Sheet } from './design-stage'
import { useStand, type Stand } from './design-stand'

export interface Sheets {
  readonly sheets: readonly Sheet[]
  readonly frames: readonly Frame[]
  /** The name of the frame on display. */
  readonly frame: string
  setFrame(name: string): void
  /** The height of the longest page, in CSS pixels. */
  readonly tall: number
  readonly stand: Stand
  readonly pinning: Pinning
}

/** `chosen` is the turn of the draft that is in front when the screen opens. */
export function useSheets(
  board: Board, lot: Lot, chosen: number | null, named: (draft: number, index: number) => Pick<Sheet, 'name' | 'number'>,
): Sheets {
  const frames = framesOf(lot)
  const [picked, setFrame] = useState(() => frameLike(frames, window.innerWidth)?.name)
  const shown = frames.find(({ name }) => name === picked) ?? frameLike(frames, window.innerWidth)
  const frame = shown?.name ?? ''
  const sheets = lot.order.map((draft, index) => ({ draft, ...named(draft, index), shot: shotOf(lot, draft, frame) }))
  const shots = sheets.flatMap(({ shot }) => shot ?? [])

  const tall = Math.max(1, ...shots.map(shot => shot.height))
  const stand = useStand({ count: sheets.length, chosen, page: Math.max(1, ...shots.map(shot => shot.width)), tall })
  const pinning = usePinning(board, lot.design)

  // The pictures of the frame on display come first. The rest are there before anybody turns to them.
  const pictures = picturesIn(lot, [shown, ...frames.filter(one => one !== shown)])
  useEffect(() => board.shelf.want(pictures), [board.shelf, pictures.join()])
  return { sheets, frames, frame, setFrame, tall, stand, pinning }
}
