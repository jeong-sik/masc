import { expect, it } from 'vitest'
import { keysTaken, TypedKeys } from './machine-keyboard'

const typed = (keys: readonly string[]) => {
  const keyboard = new TypedKeys()
  for (const key of keys) {
    keyboard.down('keyboard', key, key)
    keyboard.up()
  }
  return keyboard
}

it('sends the keys made since the last call together, in the order they were made', () => {
  const keyboard = typed(['1', '0', '0', 'return'])
  expect(keyboard.waiting()).toEqual(['1', '0', '0', 'return'])
  expect(keyboard.next()).toEqual({ kind: 'move', move: { keys: ['1', '0', '0', 'return'] } })
  expect(keyboard.idle).toBe(true)
  expect(keyboard.next()).toEqual({ kind: 'idle' })
})

it('goes on in another call after the most keys one call takes', () => {
  const keys = Array.from({ length: 70 }, (_, n) => String(n % 10))
  const keyboard = typed(keys)
  const sent: string[] = []
  for (let turn = keyboard.next(); turn.kind === 'move'; turn = keyboard.next()) {
    expect(turn.move.keys.length).toBeLessThanOrEqual(64)
    sent.push(...turn.move.keys)
  }
  expect(sent).toEqual(keys)
})

it('reads how many keys a call took, and does not guess when the answer does not say', () => {
  const keys = { keys: ['1', '0', 'return'] }
  expect(keysTaken(keys, { ok: true, data: { keys_pressed: 2 } })).toBe(2)
  expect(keysTaken(keys, { ok: true, data: { keys_pressed: 3 } })).toBe(3)
  for (const keys_pressed of [undefined, 0, 4, 1.5, '2']) {
    expect(keysTaken(keys, { ok: true, data: { keys_pressed } })).toBeNull()
  }
  expect(keysTaken({ keys: ['1'] }, { ok: true })).toBe(1)
  expect(keysTaken({ keys: ['up', 'space'], hold_frames: 5, frames: 15 }, { ok: true })).toBe(2)
})
