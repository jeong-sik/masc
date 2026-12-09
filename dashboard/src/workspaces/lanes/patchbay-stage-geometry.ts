/**
 * Where the sockets and cards of the Lanes stages are on the screen, so that
 * the cables can be drawn between them.
 */

import { useLayoutEffect, useState } from 'react'
import { STAGE_WIRE_LANES, STAGE_WIRE_LANE_STEP_PX, type StagePoint } from './patchbay-stage-model'

export interface StageGeometry {
  readonly width: number
  readonly height: number
  readonly sockets: ReadonlyMap<string, StagePoint>
  readonly cards: ReadonlyMap<string, { readonly top: number; readonly bottom: number; readonly right: number }>
  readonly floorY: number
}

const NO_GEOMETRY: StageGeometry = { width: 0, height: 0, sockets: new Map(), cards: new Map(), floorY: 0 }

/** The free height between two cards of one stage; the stylesheet reads it
 *  as `--pb-stage-row-gap`. */
export const STAGE_ROW_GAP_PX = 14
/** How far below the lowest card the first returning wire runs. */
const STAGE_FLOOR_CLEARANCE_PX = 14
/** Room below the cards for the returning wires; the stylesheet reads it as
 *  `--pb-stage-floor`. */
export const STAGE_FLOOR_ROOM_PX = STAGE_FLOOR_CLEARANCE_PX + STAGE_WIRE_LANES * STAGE_WIRE_LANE_STEP_PX + 10

/** Where the sockets and cards are, measured against the scrolling content so
 *  that the wires stay on their sockets when the stages scroll. */
export function useStageGeometry(content: HTMLDivElement | null, signature: string): StageGeometry {
  const [geometry, setGeometry] = useState<StageGeometry>(NO_GEOMETRY)

  useLayoutEffect(() => {
    if (content === null) return undefined
    let frame: number | null = null
    const measure = () => {
      frame = null
      const origin = content.getBoundingClientRect()
      const sockets = new Map<string, StagePoint>()
      for (const el of content.querySelectorAll<HTMLElement>('[data-pb-stage-jack]')) {
        const jack = el.dataset.pbStageJack
        if (!jack) continue
        const r = el.getBoundingClientRect()
        if (r.width === 0 && r.height === 0) continue
        sockets.set(jack, { x: r.left - origin.left + r.width / 2, y: r.top - origin.top + r.height / 2 })
      }
      const cards = new Map<string, { top: number; bottom: number; right: number }>()
      let lowest = 0
      for (const el of content.querySelectorAll<HTMLElement>('[data-pb-stage-card]')) {
        const address = el.dataset.pbStageCard
        if (!address) continue
        const r = el.getBoundingClientRect()
        const bottom = r.bottom - origin.top
        cards.set(address, { top: r.top - origin.top, bottom, right: r.right - origin.left })
        lowest = Math.max(lowest, bottom)
      }
      setGeometry({
        width: Math.max(origin.width, content.scrollWidth),
        height: Math.max(origin.height, content.scrollHeight),
        sockets,
        cards,
        floorY: lowest + STAGE_FLOOR_CLEARANCE_PX,
      })
    }
    const schedule = () => {
      if (frame === null) frame = window.requestAnimationFrame(measure)
    }
    measure()
    window.addEventListener('resize', schedule)
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(schedule)
    observer?.observe(content)
    // A card that grows or shrinks moves the sockets below it, and the content
    // around it may keep its size: a shorter stage has room to spare.
    for (const card of content.querySelectorAll('[data-pb-stage-card]')) observer?.observe(card)
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame)
      observer?.disconnect()
      window.removeEventListener('resize', schedule)
    }
  }, [content, signature])

  return geometry
}
