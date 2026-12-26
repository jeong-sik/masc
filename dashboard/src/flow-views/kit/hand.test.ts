import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { LookHand } from '../look'
import { handOn, type Grip, type HandOn } from './hand'

/** Flow `x` lies at 0 to 100, Keeper `a` at 200 to 300, `b` at 300 to 400. The end of the flow's line at `a` can be pulled at 200 to 210. */
const keeperAt = (x: number) => x >= 200 && x < 300 ? 'a' : x >= 300 && x < 400 ? 'b' : null
const gripAt = (x: number): Grip | null => x < 100 ? { kind: 'flow', id: 'x' } : x >= 200 && x < 210 ? { kind: 'end', flow: 'x', end: 'keeper:a' } : null

let layer: HTMLElement, on: HandOn, ends: AbortController
const edits = { connect: vi.fn(), move: vi.fn(), switchFlow: vi.fn(), refusal: vi.fn((_: unknown, name: string) => name === 'b' ? 'no' : null) }
let writable: boolean
const hand = { point: vi.fn(), open: vi.fn(), get edits() { return writable ? edits : undefined } } satisfies LookHand

beforeEach(() => {
  writable = true
  layer = document.createElement('div')
  layer.setPointerCapture = () => {}
  layer.releasePointerCapture = () => {}
  layer.hasPointerCapture = () => false
  document.body.append(layer)
  ends = new AbortController()
  on = handOn(layer, hand, () => {}, ends.signal)
  on.ground({
    thingAt: (x) => { const name = keeperAt(x); return x < 100 ? { kind: 'flow', id: 'x' } : name === null ? null : { kind: 'keeper', id: name } },
    gripAt, keeperAt, keepers: ['a', 'b'],
    // A switch of flow `x` lies at 80 to 90, on top of what the flow can be pulled by.
    switchAt: (x) => x >= 80 && x < 90 ? { id: 'x', on: false } : x >= 110 && x < 120 ? { id: 'y', on: true } : null,
  })
})
afterEach(() => { ends.abort(); layer.remove(); vi.clearAllMocks() })

const send = (type: string, x: number, buttons = 1) => layer.dispatchEvent(new PointerEvent(type, { bubbles: true, pointerId: 1, button: 0, buttons, clientX: x, clientY: 5 }))
const drag = (from: number, to: number) => { send('pointerdown', from); send('pointermove', from + 10); send('pointermove', to) }

it('a press opens the thing, also when the hand trembles', () => {
  send('pointerdown', 50)
  send('pointermove', 52)
  send('pointerup', 52, 0)
  expect(hand.open).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' })
  expect(edits.connect).not.toHaveBeenCalled()
})

it('points at the item that scrolls under the pointer, until the pointer leaves', () => {
  send('pointermove', 50, 0)
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'flow', id: 'x' })
  expect(layer.classList.contains('holds')).toBe(true)
  const row = (id: string) => on.ground({
    keepers: [id], keeperAt: () => id, gripAt: () => null,
    thingAt: (x, y) => x === 50 && y === 5 ? { kind: 'keeper', id } : null,
  })
  row('b')
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'keeper', id: 'b' })
  expect(layer.classList.contains('holds')).toBe(false)
  send('pointerleave', 50, 0)
  row('a')
  expect(hand.point).toHaveBeenLastCalledWith(null)
  expect(hand.open).not.toHaveBeenCalled()
})

it('does not open a replacement under a press that began before scrolling', () => {
  send('pointermove', 250, 0)
  send('pointerdown', 250)
  on.ground({ keepers: ['b'], keeperAt: () => 'b', gripAt: () => null, thingAt: () => ({ kind: 'keeper', id: 'b' }) })
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'keeper', id: 'a' })
  send('pointerup', 250, 0)
  expect(hand.open).not.toHaveBeenCalled()
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'keeper', id: 'b' })
})

it('a press on a switch turns it, and opens nothing', () => {
  send('pointerdown', 85)
  send('pointerup', 85, 0)
  expect(edits.switchFlow).toHaveBeenCalledExactlyOnceWith('x', false)
  expect(hand.open).not.toHaveBeenCalled()
})

it('does not switch another flow under the release or reverse a switch that changed meanwhile', () => {
  send('pointerdown', 85)
  send('pointerup', 115, 0)
  send('pointerdown', 85)
  on.ground({ keepers: [], thingAt: () => null, keeperAt: () => null, gripAt: () => null,
    switchAt: () => ({ id: 'x', on: true }) })
  send('pointerup', 85, 0)
  expect(edits.switchFlow).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('uses the actual release target instead of the last hover', () => {
  drag(50, 250)
  send('pointerup', 150, 0)
  drag(205, 350)
  send('pointerup', 150, 0)
  expect(edits.connect).not.toHaveBeenCalled()
  expect(edits.move).not.toHaveBeenCalled()
  drag(50, 350)
  send('pointerup', 250, 0)
  expect(edits.connect).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' }, 'a')
})

it('a hand that leaves the switch before it lets go turns nothing', () => {
  send('pointerdown', 85)
  send('pointermove', 60)
  send('pointerup', 60, 0)
  expect(edits.switchFlow).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('a line pulled out of a flow leads to the Keeper it is let go over', () => {
  drag(50, 250)
  expect(on.state().pull).toMatchObject({ over: 'a', refusal: null })
  send('pointerup', 250, 0)
  expect(edits.connect).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' }, 'a')
  expect(hand.open).not.toHaveBeenCalled()
})

it('the end of a line that is pulled out moves that end', () => {
  drag(205, 250)
  expect(edits.refusal).toHaveBeenCalledWith({ kind: 'end', flow: 'x', end: 'keeper:a' }, 'a')
  send('pointerup', 350, 0)
  expect(edits.move).toHaveBeenCalledExactlyOnceWith('x', 'keeper:a', 'b')
})

it('Escape lets go of the line', () => {
  drag(50, 250)
  layer.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
  expect(on.state().pull).toBeNull()
  send('pointerup', 250, 0)
  expect(edits.connect).not.toHaveBeenCalled()
})

it('a button let go outside the layer does not leave a press behind', () => {
  send('pointerdown', 50)
  send('pointermove', 90, 0)
  expect(on.state().pull).toBeNull()
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'flow', id: 'x' })
})

it('clears a press that leaves before a drag and does not open it on a later release', () => {
  send('pointerdown', 85)
  send('pointerleave', 450)
  send('pointerup', 85, 0)
  expect(edits.switchFlow).not.toHaveBeenCalled()
  send('pointerdown', 250)
  send('pointerup', 250, 0)
  expect(hand.open).toHaveBeenCalledExactlyOnceWith({ kind: 'keeper', id: 'a' })
})

it.each(['lostpointercapture', 'pointercancel'])('ends a captured drag on %s only for its own pointer', type => {
  drag(50, 250)
  layer.dispatchEvent(new PointerEvent(type, { pointerId: 2 }))
  expect(on.state().pull?.over).toBe('a')
  send(type, 250, 0)
  expect(on.state()).toMatchObject({ pull: null, at: null })
  expect(hand.point).toHaveBeenLastCalledWith(null)
  send('pointerup', 250, 0)
  expect(edits.connect).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('drops a pending edit when the host withdraws writing, even before the next draw', () => {
  drag(50, 250)
  writable = false
  send('pointerup', 250, 0)
  expect(edits.connect).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
  writable = true
  send('pointerdown', 85)
  writable = false
  send('pointerup', 85, 0)
  expect(edits.switchFlow).not.toHaveBeenCalled()
  writable = true
  send('pointerdown', 85)
  send('pointerup', 85, 0)
  expect(edits.switchFlow).toHaveBeenCalledExactlyOnceWith('x', false)
})

it('does not resume a revoked drag if the host offers writing again before release', () => {
  drag(205, 250)
  writable = false
  on.ground({ keepers: ['a'], thingAt: () => null, keeperAt: () => 'a', gripAt: () => null })
  expect(on.state().pull).toBeNull()
  writable = true
  send('pointerup', 250, 0)
  expect(edits.move).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('keeps a drag when a child hands its capture to the layer', () => {
  const child = layer.appendChild(document.createElement('span'))
  drag(50, 250)
  child.dispatchEvent(new PointerEvent('lostpointercapture', { pointerId: 1, bubbles: true }))
  send('pointerup', 250, 0)
  expect(edits.connect).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' }, 'a')
})

it('a viewer has no switches or grips even where an editable host would have placed them', () => {
  ends.abort()
  ends = new AbortController()
  const view = handOn(layer, { point: hand.point, open: hand.open }, () => {}, ends.signal)
  const button = vi.fn(() => ({ id: 'x', on: false }))
  const grip = vi.fn(gripAt)
  view.ground({
    thingAt: () => ({ kind: 'flow', id: 'x' }), gripAt: grip, keeperAt, keepers: ['a', 'b'], switchAt: button,
  })
  send('pointerdown', 85)
  send('pointerup', 85, 0)
  expect(hand.open).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' })
  drag(50, 250)
  expect(view.state().pull).toBeNull()
  expect(layer.classList.contains('holds')).toBe(false)
  expect(button).not.toHaveBeenCalled()
  expect(grip).not.toHaveBeenCalled()
})
