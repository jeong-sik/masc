/**
 * Pan and zoom arithmetic shared by the canvases that move a picture under the pointer: the knowledge tab's
 * graph and the Pele diagram canvas.
 */

import { useEffect, useState } from 'react'

export function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v))
}

/** A wheel event's movement in pixels, whatever unit the browser reported it in. */
export function normalizeGraphWheelDelta(e: {
  readonly deltaX: number
  readonly deltaY: number
  readonly deltaMode: number
}): { readonly dx: number; readonly dy: number } {
  const scale = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 240 : 1
  return {
    dx: Number.isFinite(e.deltaX) ? e.deltaX * scale : 0,
    dy: Number.isFinite(e.deltaY) ? e.deltaY * scale : 0,
  }
}

/** The zoom and pan that scale by `factor` while the point under the pointer stays where it is. */
export function computeCursorCenteredTransform(params: {
  readonly curZoom: number
  readonly curPan: { readonly x: number; readonly y: number }
  readonly factor: number
  readonly anchorX: number
  readonly anchorY: number
  readonly minZoom: number
  readonly maxZoom: number
}): { readonly zoom: number; readonly pan: { readonly x: number; readonly y: number } } {
  const { curZoom, curPan, factor, anchorX, anchorY, minZoom, maxZoom } = params
  const safeZoom = Math.max(minZoom, curZoom)
  const nextZoom = clamp(Number((safeZoom * factor).toFixed(3)), minZoom, maxZoom)
  const ratio = nextZoom / safeZoom
  return {
    zoom: nextZoom,
    pan: {
      x: anchorX - (anchorX - curPan.x) * ratio,
      y: anchorY - (anchorY - curPan.y) * ratio,
    },
  }
}

export function prefersReducedMotion(): boolean {
  if (typeof document !== 'undefined' && document.documentElement.getAttribute('data-reduce-motion') === 'on') {
    return true
  }
  if (typeof window !== 'undefined' && typeof window.matchMedia === 'function') {
    return window.matchMedia('(prefers-reduced-motion: reduce)').matches
  }
  return false
}

/** A number that changes whenever the page's theme attributes change, for redrawing what holds theme colours. */
export function useThemeRevision(): number {
  const [rev, setRev] = useState(0)
  useEffect(() => {
    if (typeof MutationObserver === 'undefined' || typeof document === 'undefined') return
    const observer = new MutationObserver(() => setRev((v) => v + 1))
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-contrast', 'data-theme-preset', 'data-accent'],
    })
    return () => observer.disconnect()
  }, [])
  return rev
}
