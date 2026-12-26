import { expect, it, vi } from 'vitest'
import { canvasGround, type Layout } from './canvas'
import { handOn } from './hand'
import { flow, keeper } from './scenes.test-fixture'

it('clips captured releases to the viewport before translating to scrolled content', () => {
  const layer = document.createElement('canvas')
  const end = new AbortController()
  layer.setPointerCapture = () => {}
  layer.hasPointerCapture = () => false
  layer.getBoundingClientRect = () => new DOMRect(40, 80, 300, 200)
  const connect = vi.fn()
  const hand = handOn(layer, {
    point() {}, open() {}, edits: { connect, refusal: () => null, move() {}, switchFlow() {} },
  }, () => {}, end.signal)
  const layout: Layout = {
    height: 600,
    regions: [
      { kind: 'flow', flow: flow('x', 0, []), x: 0, y: 200, width: 80, height: 200 },
      { kind: 'keeper', keeper: keeper('above'), x: 120, y: 160, width: 120, height: 60 },
      { kind: 'keeper', keeper: keeper('below'), x: 120, y: 380, width: 120, height: 60 },
    ],
  }
  hand.ground(canvasGround(layout, { width: 300, height: 200 }, () => 200))
  const send = (type: string, x: number, y: number) => layer.dispatchEvent(
    new PointerEvent(type, { pointerId: 1, clientX: x, clientY: y, button: 0, buttons: type === 'pointerup' ? 0 : 1 }),
  )
  const drag = (clientY: number) => {
    send('pointerdown', 60, 180)
    send('pointermove', 200, clientY)
    const target = hand.state().pull?.over
    send('pointerup', 200, clientY)
    return target
  }
  try {
    expect(drag(79)).toBeNull()
    expect(drag(280)).toBeNull()
    expect(connect).not.toHaveBeenCalled()
    expect(drag(80)).toBe('above')
    expect(drag(279)).toBe('below')
    expect(connect.mock.calls.map(([, name]) => name)).toEqual(['above', 'below'])
  } finally { end.abort() }
})
