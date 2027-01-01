import { expect, it } from 'vitest'
import { buttonsDown, decodePadLayout } from './machine-gamepad'

const pad = ({ down = [], axes = [0, 0, 0, 0], mapping = 'standard' }: {
  down?: number[]; axes?: number[]; mapping?: GamepadMappingType
}) => ({ mapping, axes, buttons: Array.from({ length: 17 }, (_, index) => ({ pressed: down.includes(index) })) })

it('names the buttons that are down on every connected gamepad', () => {
  expect([...buttonsDown([null, pad({ down: [0, 12] }), pad({ down: [9] })])])
    .toEqual(['BTN_SOUTH', 'BTN_DPAD_UP', 'BTN_START'])
})

it('reads the left stick as directions once it leans far enough', () => {
  expect([...buttonsDown([pad({ axes: [-0.8, 0.7] })])]).toEqual(['BTN_DPAD_LEFT', 'BTN_DPAD_DOWN'])
  expect(buttonsDown([pad({ axes: [0.2, -0.3] })]).size).toBe(0)
})

it('does not guess the buttons of a gamepad the browser cannot map', () => {
  expect(buttonsDown([pad({ down: [0], axes: [1, 0], mapping: '' })]).size).toBe(0)
})

it('reads the layout of a program, and none from an answer that is not one', () => {
  const answer = (buttons: unknown) => ({ saves_name: 'samguk3', source: 'builtin', buttons })
  expect(decodePadLayout(answer([
    { button: 'BTN_SOUTH', keys: ['return'], label: '결정' }, { button: 'BTN_TL', keys: ['1', 'return'], label: '1' },
  ]))).toEqual({ BTN_SOUTH: { kind: 'hold', keys: ['return'] }, BTN_TL: { kind: 'type', keys: ['1', 'return'] } })
  for (const buttons of [undefined, [{ button: 'BTN_THUMB', keys: ['a'] }], [{ button: 'BTN_TL', keys: [] }], ['BTN_TL']]) {
    expect(decodePadLayout(answer(buttons))).toBeNull()
  }
})
