/**
 * A shelf of the rack scrolls sideways when its cards are wider than the window. Nothing on screen said so:
 * the scrollbar is thin and the cut-off card looked like the end of the shelf. This cue sits at each end of a
 * shelf and, when cards are cut off on that side, says how many and scrolls toward them.
 *
 * The cue is a zero-width sticky flex item, so it takes no room and does not move the cards. It keeps its own
 * count in its own state, so a scroll event re-renders this component and not the whole rack.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'

export type ShelfEdge = 'start' | 'end'

interface HorizontalSpan {
  readonly left: number
  readonly right: number
}

/** Sub-pixel layout rounding leaves a card 1px past the edge; that is not cut off. */
const EDGE_TOLERANCE_PX = 2

/** One click moves the shelf by this share of its width, so the card that was cut off lands in view. */
const SCROLL_STEP_SHARE = 0.8

/** Cards that are not fully inside the shelf on one side. A card cut in half counts. */
export function countCardsPast(
  edge: ShelfEdge,
  shelf: HorizontalSpan,
  cards: readonly HorizontalSpan[],
): number {
  return cards.filter((card) =>
    edge === 'end'
      ? card.right > shelf.right + EDGE_TOLERANCE_PX
      : card.left < shelf.left - EDGE_TOLERANCE_PX,
  ).length
}

export function shelfCueLabel(edge: ShelfEdge, count: number): string {
  return edge === 'end' ? `→ ${count}개 더` : `← ${count}개 더`
}

export function ShelfMoreCue(props: { readonly edge: ShelfEdge }) {
  const { edge } = props
  const selfRef = useRef<HTMLDivElement | null>(null)
  const [count, setCount] = useState(0)

  useEffect(() => {
    const shelf = selfRef.current?.parentElement
    if (!shelf) return
    let frame: number | null = null
    const measure = () => {
      frame = null
      const cards = [...shelf.querySelectorAll<HTMLElement>('.pb-strip-card')].map((card) =>
        card.getBoundingClientRect(),
      )
      setCount(countCardsPast(edge, shelf.getBoundingClientRect(), cards))
    }
    const schedule = () => {
      if (frame === null) frame = window.requestAnimationFrame(measure)
    }
    measure()
    shelf.addEventListener('scroll', schedule, { passive: true })
    // Cards come and go, and a card changes width when its members wrap: watch the shelf's content too.
    const mutations = new MutationObserver(schedule)
    mutations.observe(shelf, { childList: true, subtree: true })
    const sizes = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(schedule)
    sizes?.observe(shelf)
    window.addEventListener('resize', schedule)
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame)
      shelf.removeEventListener('scroll', schedule)
      mutations.disconnect()
      sizes?.disconnect()
      window.removeEventListener('resize', schedule)
    }
  }, [edge])

  // The chassis treats a click that reaches it as a click on empty rack and drops the armed jack and the
  // selection. This button scrolls toward a jack the person may be about to patch to, so the click stops here.
  // Whether the scroll animates is the shelf's `scroll-behavior`, which reduced motion switches off.
  const scrollToward = useCallback(
    (event: ReactMouseEvent<HTMLButtonElement>) => {
      event.stopPropagation()
      const shelf = selfRef.current?.parentElement
      if (!shelf) return
      const direction = edge === 'end' ? 1 : -1
      shelf.scrollBy({ left: direction * shelf.clientWidth * SCROLL_STEP_SHARE })
    },
    [edge],
  )

  return html`
    <div className="pb-shelf-cue" data-edge=${edge} ref=${selfRef}>
      ${count > 0 && html`
        <button
          type="button"
          className="pb-shelf-more"
          data-testid=${`pb-shelf-more-${edge}`}
          aria-label=${edge === 'end' ? `오른쪽에 카드 ${count}개 더 있습니다` : `왼쪽에 카드 ${count}개 더 있습니다`}
          onClick=${scrollToward}
        >
          ${shelfCueLabel(edge, count)}
        </button>
      `}
    </div>
  `
}
