/** The same point a keyboard selection reveals must open that same fact by hand. */
import { expect } from 'vitest'
import type { Thing } from '../look'
import type { FlowScene } from '../scene'
import { canvasGround, findRegion, type Layout, type View } from './canvas'

export function checkTargets(s: FlowScene, view: View, layout: Layout) {
  let top = 0
  const hand = canvasGround(layout, view, () => top)
  const all: Thing[] = [
    ...(s.asks ?? []).map(a => ({ kind: 'ask' as const, id: a.id })),
    ...(s.flows ?? []).map(f => ({ kind: 'flow' as const, id: f.id })),
    ...s.keepers.map(k => ({ kind: 'keeper' as const, id: k.name })),
  ]
  for (const thing of all) {
    const place = findRegion(layout, thing)
    if (!place) throw new Error(`missing ${thing.kind} ${thing.id}`)
    const { x, y, width, height } = place
    expect(x).toBeGreaterThanOrEqual(0)
    expect(y).toBeGreaterThanOrEqual(0)
    expect(width).toBeGreaterThanOrEqual(24)
    expect(height).toBeGreaterThanOrEqual(24)
    expect(x + width).toBeLessThanOrEqual(view.width + 0.01)
    expect(y + height).toBeLessThanOrEqual(layout.height + 0.01)
    top = Math.min(y, Math.max(0, layout.height - view.height))
    const cx = x + width / 2, cy = y - top + height / 2
    expect(hand.thingAt(cx, cy)).toEqual(thing)
    expect(hand.keeperAt(cx, cy)).toBe(thing.kind === 'keeper' ? thing.id : null)
    if (place.kind === 'flow') expect(hand.gripAt(cx, cy)).toEqual(place.flow.canChange ? thing : null)
  }
  for (const term of layout.terminals ?? []) {
    top = Math.min(term.y, layout.height - view.height)
    const x = term.x + term.width / 2, y = term.y - top + term.height / 2
    expect(hand.keeperAt(x, y)).toBeNull()
    expect(hand.gripAt(x, y)).toEqual(term.flow.canChange ? { kind: 'end', flow: term.flow.id, end: term.end } : null)
  }
}
