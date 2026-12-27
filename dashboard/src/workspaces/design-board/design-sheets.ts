/** Drafts of one design on the stage, in one frame at a time. */

import { useEffect, useState } from 'react'
import type { Board } from './design-board'
import { frameLike, framesOf, picturesIn, shotOf, type Frame, type Lot } from './design-frames'
import type { DraftPage } from './design-pictures'
import { usePinning, wordsOn, type Pinning } from './design-pinning'
import type { ReferenceImage } from './design-reference'
import type { DraftSheet, Sheet } from './design-stage'
import { useStand, type Stand } from './design-stand'
import { screenOf } from './design-still'

export interface Sheets {
  readonly sheets: readonly Sheet[]
  readonly frames: readonly Frame[]
  /** The name of the frame on display. */
  readonly frame: string
  setFrame(name: string): void
  /** The height of the tallest thing on the stage, in CSS pixels. */
  readonly tall: number
  readonly stand: Stand
  readonly pinning: Pinning
}

/** `chosen` is the turn of the draft that is in front when the screen opens. */
export function useSheets(
  board: Board, lot: Lot, chosen: number | null, named: (draft: number, index: number) => Pick<DraftSheet, 'name' | 'number'>,
  reference?: ReferenceImage, initialFrame?: string,
): Sheets {
  const frames = framesOf(lot)
  const [picked, setFrame] = useState(() => initialFrame ?? frameLike(frames, window.innerWidth)?.name)
  const shown = frames.find(({ name }) => name === picked) ?? frameLike(frames, window.innerWidth)
  const frame = shown?.name ?? ''
  const known = board.store.design(lot.design).value
  const drafts = known.kind === 'known' ? known.value.drafts : []
  const pinning = usePinning(board, lot, frame)
  const beforeOf = (draft: number): Sheet['before'] => {
    const from = drafts.find(({ n }) => n === draft)?.from
    const before = drafts.find(({ n }) => n === from)
    const shot = before?.shots.find(one => one.frame === frame)
    if (before === undefined || shot === undefined) return undefined
    // Nobody could act on a word that did not get there. The draft that it was left on says so.
    const words = wordsOn(pinning.words, before.n, frame).filter(({ way }) => way.kind === 'kept')
    return words.length > 0 ? { words, shot } : undefined
  }
  // A question shows the pictures that it was asked with. A draft that was drawn again since then has another page.
  const pageOf = (draft: number): DraftPage | undefined => {
    const now = drafts.find(({ n }) => n === draft)
    const shown = shotOf(lot, draft, frame)
    return now?.page !== undefined && now.shots.some(({ picture }) => picture === shown?.picture)
      ? { sha: now.page, design: lot.design, draft } : undefined
  }
  const sheets: Sheet[] = lot.order.map((draft, index) => ({
    draft, ...named(draft, index), shot: shotOf(lot, draft, frame), page: pageOf(draft), before: beforeOf(draft),
  }))
  if (reference) {
    // Device screenshots often use two or three pixels per CSS pixel. Fit to the draft width without cropping.
    const width = shown?.width ?? reference.width
    const shot = { file: reference.file, width, height: reference.height * width / reference.width }
    sheets.unshift({ draft: null, name: '참고 화면', number: '참고', shot, page: undefined, before: undefined })
  }
  const shots = sheets.flatMap(({ shot }) => shot ? [shot] : [])

  // One whose page is not there stays a picture while the others are tried out.
  const pictured = sheets.flatMap(({ page, shot }) => page === undefined && shot !== undefined ? [shot.height] : [])
  const trying = shown === undefined || sheets.every(({ page }) => page === undefined) ? undefined
    : { screen: screenOf({ frame, width: shown.width }), pictured: Math.max(0, ...pictured) }
  const front = chosen !== null && reference ? chosen + 1 : chosen
  const stand = useStand({
    count: sheets.length, chosen: front, page: Math.max(1, ...shots.map(shot => shot.width)),
    tall: Math.max(1, ...shots.map(shot => shot.height)), trying,
  })

  // The pictures of the frame on display come first, and then their pages, for whoever comes nearer. The rest are there
  // before anybody turns to them, and so is a draft before, when a word was left on it.
  const pages = lot.order.flatMap(draft => pageOf(draft) ?? [])
  const earlier = sheets.flatMap(({ before }) => before?.shot.picture ?? [])
  const files = [...picturesIn(lot, [shown]), ...pages, ...picturesIn(lot, frames.filter(one => one !== shown)), ...earlier]
  useEffect(() => board.shelf.want(files), [board.shelf, files.map(file => (typeof file === 'string' ? file : file.sha)).join()])
  return { sheets, frames, frame, setFrame, tall: stand.tall, stand, pinning }
}
