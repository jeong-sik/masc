/**
 * How the connector feed's list moves under its reader: it opens again where
 * they left it, goes up to the posts they ask for, and reads on before they
 * reach its end (RFC connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useEffect, useEffectEvent, useLayoutEffect, useRef, type RefObject } from 'react'
import { prefersReducedMotion } from '../../components/common/pan-zoom'
import { html } from '../../lib/html'
import type { Place } from './connector-feed-read'

/** What scrolls the list: the pane `MasterDetail` puts it in. */
const paneOf = (inside: HTMLElement | null) => inside?.closest<HTMLElement>('.md-master') ?? null

/** The first card on the screen and where it stands. `null` at the top of the list. */
function placeIn(pane: HTMLElement): Place | null {
  if (pane.scrollTop <= 0) return null
  const { top } = pane.getBoundingClientRect()
  for (const card of pane.querySelectorAll<HTMLElement>('[data-card]')) {
    const box = card.getBoundingClientRect()
    if (box.bottom > top) return { card: card.dataset.card ?? '', offset: box.top - top }
  }
  return null
}

function goTo(pane: HTMLElement, { card, offset }: Place) {
  const found = [...pane.querySelectorAll<HTMLElement>('[data-card]')].find(({ dataset }) => dataset.card === card)
  if (found) pane.scrollTop += found.getBoundingClientRect().top - pane.getBoundingClientRect().top - offset
}

/**
 * Opens the list at `place` and writes there where the reader leaves it. The
 * place is a card, not a height: the posts above it can be cut to size anew.
 * `null` for a list that is not the reader's own.
 */
export function useKeptPlace(inside: RefObject<HTMLElement | null>, place: { current: Place | null } | null) {
  useLayoutEffect(() => {
    const pane = paneOf(inside.current)
    if (!pane || !place) return undefined
    const left = place.current
    if (left) goTo(pane, left)
    // By the next frame the posts have measured themselves and folded the long ones.
    const frame = left && requestAnimationFrame(() => goTo(pane, left))
    return () => {
      if (frame !== null) cancelAnimationFrame(frame)
      place.current = placeIn(pane)
    }
  }, [place])
}

/** Takes the reader to the top once the list starts at another post than when they asked. */
export function useGoUp(inside: RefObject<HTMLElement | null>, top: string | null): () => void {
  const asked = useRef(false)
  useLayoutEffect(() => {
    if (!asked.current) return
    asked.current = false
    const pane = paneOf(inside.current)
    pane?.scrollTo?.({ top: 0, behavior: prefersReducedMotion() ? 'auto' : 'smooth' })
    // The button that asked has gone with what waited, and the focus with it.
    if (document.activeElement === document.body) pane?.focus({ preventScroll: true })
  }, [top])
  return () => { asked.current = true }
}

/** Says when the reader is within a screen and a half of the end it stands at. */
export function NearEnd({ onNear }: { readonly onNear: () => void }) {
  const reach = useRef<HTMLDivElement>(null)
  const near = useEffectEvent(onNear)
  useEffect(() => {
    if (!reach.current || typeof IntersectionObserver === 'undefined') return undefined
    const observer = new IntersectionObserver((entries) => {
      if (entries.some(entry => entry.isIntersecting)) near()
    })
    observer.observe(reach.current)
    return () => observer.disconnect()
  }, [])
  return html`<div ref=${reach} className="cf-near-end" aria-hidden="true" />`
}
