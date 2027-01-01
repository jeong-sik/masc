import { expect, it } from 'vitest'
import { pressResult, TypedKeys } from './machine-keyboard'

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

it('requires a positive acknowledgment and the delivered DOS count, even for one key', () => {
  const keys = { keys: ['1', '0', 'return'] }
  const dos = (keys_pressed: unknown) => ({ ok: true, data: { keys_pressed, unsaved: [] } })
  expect(pressResult(keys, dos(2))).toEqual({ taken: 2, saveIssue: null })
  expect(pressResult(keys, dos(3))).toEqual({ taken: 3, saveIssue: null })
  for (const keys_pressed of [undefined, 0, 4, 1.5, '2']) {
    expect(pressResult(keys, dos(keys_pressed))).toBeNull()
  }
  const single = { keys: ['1'] }
  const chord = { keys: ['up', 'space'], hold_frames: 5, frames: 15 }
  for (const ok of [undefined, 'true', false]) {
    const reply = { ...dos(1), ok }
    expect(pressResult(single, reply)).toBeNull()
    expect(pressResult(chord, reply)).toBeNull()
  }
  expect(pressResult(single, { ok: true })).toBeNull()
  expect(pressResult(single, dos(2))).toBeNull()
  expect(pressResult(single, dos(1))).toEqual({ taken: 1, saveIssue: null })
  expect(pressResult(chord, { ok: true })).toEqual({ taken: 2, saveIssue: null })
})

it('keeps a DOS press distinct from an incomplete or failed save', () => {
  const move = { keys: ['1', '2'] }
  const result = (extra: object) => pressResult(move, { ok: true, data: { keys_pressed: 1, ...extra } })
  expect(result({})).toEqual({ taken: 1, saveIssue: 'unconfirmed' })
  expect(result({ unsaved: [], autosave: {} })).toEqual({ taken: 1, saveIssue: 'unconfirmed' })
  expect(result({ unsaved: [], autosave: { saved: false } })).toEqual({ taken: 1, saveIssue: 'failed' })
  expect(result({ unsaved: ['ledger'], autosave: { saved: true } })).toEqual({ taken: 1, saveIssue: 'failed' })
  expect(result({ unsaved: [], autosave: { saved: true } })).toEqual({ taken: 1, saveIssue: null })
})
