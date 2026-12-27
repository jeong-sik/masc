import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { handOn, type Grip } from '../../../flow-views/kit/hand'
import { desk, DRAFT, flow, inbox, line } from './lane-desk.test-fixture'

let layer: HTMLElement, ends: AbortController
beforeEach(() => {
  layer = document.createElement('div')
  layer.setPointerCapture = () => {}
  layer.releasePointerCapture = () => {}
  layer.hasPointerCapture = () => false
  document.body.append(layer)
  ends = new AbortController()
})
afterEach(() => { ends.abort(); layer.remove() })

const send = (type: string, x: number, buttons = 1) => layer.dispatchEvent(new PointerEvent(type, { bubbles: true, pointerId: 1, button: 0, buttons, clientX: x, clientY: 5 }))
const drag = (from: number, to: number) => { send('pointerdown', from); send('pointermove', from + 10); send('pointermove', to) }

it.each(['move', 'connect'])('reports a refused %s at the released Keeper without a save', kind => {
  const { moves, said, savePatch, leave } = desk([flow('x', [line('one', DRAFT, inbox('lee'))])])
  const grip: Grip = kind === 'move' ? { kind: 'end', flow: 'x', end: 'keeper:lee' } : { kind: 'flow', id: 'x' }
  const on = handOn(layer, { edits: moves, point: vi.fn(), open: vi.fn() }, () => {}, ends.signal)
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

it.each(['removed', 'revoked'])('does not write when the flow was %s after the last preview', async change => {
  const cables = [line('one', DRAFT, inbox('lee'))]
  const { moves, savePatch, leave, write, reread, said, stored } = desk([flow('x', cables)])
  const on = handOn(layer, { edits: moves, point: vi.fn(), open: vi.fn() }, () => {}, ends.signal)
  on.ground({ keepers: ['kim'], gripAt: () => ({ kind: 'flow', id: 'x' }),
    keeperAt: x => x >= 200 ? 'kim' : null, thingAt: () => null })
  try {
    drag(50, 250)
    expect(on.state().pull).toMatchObject({ over: 'kim', refusal: null })
    if (change === 'removed') stored.delete('x')
    else write(flow('x', cables, { access: { owner: null, editable: false, deletable: false } }))
    await reread()
    send('pointerup', 250, 0)
    expect(said()).toMatchObject({ at: { kind: 'keeper', id: 'kim' }, tone: 'refused' })
    expect(savePatch).not.toHaveBeenCalled()
  } finally { leave() }
})
