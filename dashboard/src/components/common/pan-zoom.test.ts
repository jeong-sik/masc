import { describe, expect, it } from 'vitest'
import { computeCursorCenteredTransform, normalizeGraphWheelDelta } from './pan-zoom'

describe('pan-zoom', () => {
  it('keeps the cursor world point pinned during continuous pinch-zoom and normalizes wheel delta modes', () => {
    expect(normalizeGraphWheelDelta({ deltaX: 3, deltaY: -2, deltaMode: 1 })).toEqual({ dx: 48, dy: -32 })
    expect(normalizeGraphWheelDelta({ deltaX: 1, deltaY: 0, deltaMode: 2 })).toEqual({ dx: 240, dy: 0 })
    expect(normalizeGraphWheelDelta({ deltaX: 12.5, deltaY: -4, deltaMode: 0 })).toEqual({ dx: 12.5, dy: -4 })

    const curPan = { x: 100, y: 50 }
    const curZoom = 1.0
    const anchorX = 320
    const anchorY = 180
    const worldBeforeX = (anchorX - curPan.x) / curZoom
    const worldBeforeY = (anchorY - curPan.y) / curZoom

    const next = computeCursorCenteredTransform({
      curZoom,
      curPan,
      factor: 1.25,
      anchorX,
      anchorY,
      minZoom: 0.45,
      maxZoom: 2.0,
    })
    expect(next.zoom).toBe(1.25)
    const worldAfterX = (anchorX - next.pan.x) / next.zoom
    const worldAfterY = (anchorY - next.pan.y) / next.zoom
    expect(worldAfterX).toBeCloseTo(worldBeforeX, 5)
    expect(worldAfterY).toBeCloseTo(worldBeforeY, 5)
  })
})
