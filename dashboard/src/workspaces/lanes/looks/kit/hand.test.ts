import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { desk, DRAFT, flow, inbox, line } from '../lane-desk.test-fixture'
import type { LookHand } from '../look'
import { handOn, type Grip, type HandOn } from './hand'

/** Flow `x` lies at 0 to 100, Keeper `a` at 200 to 300, `b` at 300 to 400. The end of the flow's line at `a` can be pulled at 200 to 210. */
const keeperAt = (x: number) => x >= 200 && x < 300 ? 'a' : x >= 300 && x < 400 ? 'b' : null
const gripAt = (x: number): Grip | null => x < 100 ? { kind: 'flow', id: 'x' } : x >= 200 && x < 210 ? { kind: 'end', flow: 'x', end: 'keeper:a' } : null

let layer: HTMLElement, on: HandOn, ends: AbortController
const hand = { point: vi.fn(), open: vi.fn(), connect: vi.fn(), move: vi.fn(), switchFlow: vi.fn(), refusal: vi.fn((_: unknown, name: string) => name === 'b' ? 'no' : null) } satisfies LookHand

beforeEach(() => {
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
  expect(hand.connect).not.toHaveBeenCalled()
})

it('a press on a switch turns it, and opens nothing', () => {
  send('pointerdown', 85)
  send('pointerup', 85, 0)
  expect(hand.switchFlow).toHaveBeenCalledExactlyOnceWith('x', false)
  expect(hand.open).not.toHaveBeenCalled()
})

it('does not switch another flow under the release or reverse a switch that changed meanwhile', () => {
  send('pointerdown', 85)
  send('pointerup', 115, 0)
  send('pointerdown', 85)
  on.ground({ keepers: [], thingAt: () => null, keeperAt: () => null, gripAt: () => null,
    switchAt: () => ({ id: 'x', on: true }) })
  send('pointerup', 85, 0)
  expect(hand.switchFlow).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('uses the actual release target instead of the last hover', () => {
  drag(50, 250)
  send('pointerup', 150, 0)
  drag(205, 350)
  send('pointerup', 150, 0)
  expect(hand.connect).not.toHaveBeenCalled()
  expect(hand.move).not.toHaveBeenCalled()
  drag(50, 350)
  send('pointerup', 250, 0)
  expect(hand.connect).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' }, 'a')
})

it('a hand that leaves the switch before it lets go turns nothing', () => {
  send('pointerdown', 85)
  send('pointermove', 60)
  send('pointerup', 60, 0)
  expect(hand.switchFlow).not.toHaveBeenCalled()
  expect(hand.open).not.toHaveBeenCalled()
})

it('a line pulled out of a flow leads to the Keeper it is let go over', () => {
  drag(50, 250)
  expect(on.state().pull).toMatchObject({ over: 'a', refusal: null })
  send('pointerup', 250, 0)
  expect(hand.connect).toHaveBeenCalledExactlyOnceWith({ kind: 'flow', id: 'x' }, 'a')
  expect(hand.open).not.toHaveBeenCalled()
})

it.each(['move', 'connect'])('reports a refused %s at the released Keeper without a save', kind => {
  const { moves, said, savePatch, leave } = desk([flow('x', [line('one', DRAFT, inbox('lee'))])])
  ends.abort()
  ends = new AbortController()
  const grip: Grip = kind === 'move' ? { kind: 'end', flow: 'x', end: 'keeper:lee' } : { kind: 'flow', id: 'x' }
  on = handOn(layer, { ...moves, point: hand.point, open: hand.open }, () => {}, ends.signal)
  on.ground({
    keepers: ['lee', 'kim'], gripAt: () => grip, thingAt: () => null,
    keeperAt: x => x < 200 ? null : x < 300 ? 'kim' : 'lee',
  })
  try {
    drag(50, 350)
    const reason = on.state().pull?.refusal
    expect(reason).toBeTruthy()
    send('pointermove', 250)
    expect(on.state().pull).toMatchObject({ over: 'kim', refusal: null })
    send('pointerup', 350, 0)
    expect(said()).toMatchObject({ at: { kind: 'keeper', id: 'lee' }, tone: 'refused', text: reason })
    expect(moves.question.peek()).toBeNull()
    expect(savePatch).not.toHaveBeenCalled()
  } finally { leave() }
})

it('the end of a line that is pulled out moves that end', () => {
  drag(205, 250)
  expect(hand.refusal).toHaveBeenCalledWith({ kind: 'end', flow: 'x', end: 'keeper:a' }, 'a')
  send('pointerup', 350, 0)
  expect(hand.move).toHaveBeenCalledExactlyOnceWith('x', 'keeper:a', 'b')
})

it('rechecks a revoked edit permission after the last preview', async () => {
  const cables = [line('one', DRAFT, inbox('lee'))]
  const { moves, savePatch, leave, write, reread, said } = desk([flow('x', cables)])
  ends.abort()
  ends = new AbortController()
  on = handOn(layer, { ...moves, point: hand.point, open: hand.open }, () => {}, ends.signal)
  on.ground({ keepers: ['kim'], gripAt: () => ({ kind: 'flow', id: 'x' }),
    keeperAt: x => x >= 200 ? 'kim' : null, thingAt: () => null })
  try {
    drag(50, 250)
    expect(on.state().pull).toMatchObject({ over: 'kim', refusal: null })
    write(flow('x', cables, { access: { owner: null, editable: false, deletable: false } }))
    await reread()
    send('pointerup', 250, 0)
    expect(said()).toMatchObject({ at: { kind: 'keeper', id: 'kim' }, tone: 'refused' })
    expect(savePatch).not.toHaveBeenCalled()
  } finally { leave() }
})

it('Escape lets go of the line', () => {
  drag(50, 250)
  layer.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
  expect(on.state().pull).toBeNull()
  send('pointerup', 250, 0)
  expect(hand.connect).not.toHaveBeenCalled()
})

it('a button let go outside the layer does not leave a press behind', () => {
  send('pointerdown', 50)
  send('pointermove', 90, 0)
  expect(on.state().pull).toBeNull()
  expect(hand.point).toHaveBeenLastCalledWith({ kind: 'flow', id: 'x' })
})
