import { expect, it } from 'vitest'
import { controllerReleased, holdReleaseResult, pressResult, newKeyboard, TypedKeys } from './machine-keyboard'

const typed = (keys: readonly string[]) => {
  const keyboard = new TypedKeys()
  for (const key of keys) {
    keyboard.down('keyboard', key, key)
    keyboard.up()
  }
  return keyboard
}

it.each([['dos', { keys: ['0', 'return'] }], ['msx', { keys: ['0', 'return'], sequence: true }]] as const)(
  'presses keys in turn for a %s program', (machine, move) => {
    const keyboard = newKeyboard(machine)
    keyboard.inTurn(['0', 'return'], 0)
    expect(keyboard.next(0)).toMatchObject({ kind: 'move', move })
    expect(keyboard.idle).toBe(true)
  })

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

it('sends the keys typed for one program before those held for the next, and the other way round', () => {
  const keyboard = newKeyboard('dos')
  expect(keyboard.modifiers).toEqual([])
  keyboard.down('keyboard', 'Digit1', '1', 0)
  keyboard.follow(true, 10)
  expect(keyboard.modifiers.map(modifier => modifier.key)).toEqual(['shift', 'ctrl', 'alt'])
  keyboard.down('keyboard', 'ArrowRight', 'right', 20)
  expect(keyboard.waiting()).toEqual(['1', 'right'])
  expect(keyboard.next(100)).toEqual({ kind: 'move', move: { keys: ['1'] } })
  expect(keyboard.next(100)).toMatchObject({ kind: 'move', move: { keys: ['right'] } })

  // No key stays down for a program that waits for characters.
  keyboard.follow(false, 200)
  keyboard.down('keyboard', 'KeyY', 'y', 210)
  const last = keyboard.next(220)
  expect(last).toMatchObject({ kind: 'move', move: { keys: ['right'] } })
  if (last.kind !== 'move' || !('hold_frames' in last.move)) throw new Error('right was not held')
  expect(last.move.frames).toBeGreaterThan(last.move.hold_frames)
  expect(keyboard.next(220)).toEqual({ kind: 'move', move: { keys: ['y'] } })
  expect(keyboard.idle).toBe(true)
})

it('requires a positive acknowledgment and the delivered DOS count, even for one key', () => {
  const keys = { keys: ['1', '0', 'return'] }
  const dos = (keys_pressed: unknown) => ({ ok: true, data: { keys_pressed, unsaved: [] } })
  expect(pressResult('dos', keys, dos(2))).toEqual({ taken: 2, saveIssue: null })
  expect(pressResult('dos', keys, dos(3))).toEqual({ taken: 3, saveIssue: null })
  for (const keys_pressed of [undefined, 0, 4, 1.5, '2']) {
    expect(pressResult('dos', keys, dos(keys_pressed))).toBeNull()
  }
  const single = { keys: ['1'] }
  const chord = { keys: ['up', 'space'], hold_frames: 5, frames: 15 }
  for (const ok of [undefined, 'true', false]) {
    const reply = { ...dos(1), ok }
    expect(pressResult('dos', single, reply)).toBeNull()
    expect(pressResult('msx', chord, reply)).toBeNull()
  }
  expect(pressResult('dos', single, { ok: true })).toBeNull()
  expect(pressResult('dos', single, dos(2))).toBeNull()
  expect(pressResult('dos', single, dos(1))).toEqual({ taken: 1, saveIssue: null })
  expect(pressResult('dos', chord, { ok: true })).toBeNull()
  expect(pressResult('dos', chord, dos(1))).toBeNull()
  expect(pressResult('dos', chord, dos(2))).toEqual({ taken: 2, saveIssue: null })
  expect(pressResult('dos', chord, { ok: true, data: { keys_pressed: 2, unsaved: [], autosave: { saved: false } } }))
    .toEqual({ taken: 2, saveIssue: 'failed' })
  expect(pressResult('msx', chord, { ok: true })).toEqual({ taken: 2, saveIssue: null })
})

it('distinguishes a named press, a zero-step release and a separate controller handoff', () => {
  const move = { keys: ['right'], hold_frames: 5, frames: 5 }
  const held = { hold_id: 'now', keys_pressed: 1, unsaved: [] }
  const reply = (data: object) => ({ ok: true, data })
  expect(pressResult('dos', move, reply(held), 'now')).toEqual({ taken: 1, saveIssue: null })
  expect(pressResult('dos', move, reply(held), 'past')).toBeNull()
  expect(pressResult('dos', move, reply(held))).toBeNull()
  expect(holdReleaseResult('now', reply(held))).toBeNull()
  const released = { ...held, steps_run: 0, keys_pressed: 0 }
  const saved = { ...released, autosave: { saved: true } }
  expect(holdReleaseResult('now', reply(saved))).toEqual({ taken: 0, saveIssue: null })
  expect(holdReleaseResult('past', reply(saved))).toBeNull()
  expect(holdReleaseResult('now', reply({ ...saved, steps_run: 1 }))).toBeNull()
  expect(holdReleaseResult('now', reply(released))?.saveIssue).toBe('unconfirmed')
  expect(holdReleaseResult('now', reply({ ...saved, unsaved: ['first'] }))?.saveIssue).toBe('failed')
  expect(controllerReleased(reply({ ...saved, controller: null }))).toBe(false)
  expect(controllerReleased(reply({ controller: null }))).toBe(true)
})

it('keeps a DOS press distinct from an incomplete or failed save', () => {
  const move = { keys: ['1', '2'] }
  const result = (extra: object) => pressResult('dos', move, { ok: true, data: { keys_pressed: 1, ...extra } })
  expect(result({})).toEqual({ taken: 1, saveIssue: 'unconfirmed' })
  expect(result({ unsaved: [], autosave: {} })).toEqual({ taken: 1, saveIssue: 'unconfirmed' })
  expect(result({ unsaved: [], autosave: { saved: false } })).toEqual({ taken: 1, saveIssue: 'failed' })
  expect(result({ unsaved: ['ledger'], autosave: { saved: true } })).toEqual({ taken: 1, saveIssue: 'failed' })
  expect(result({ unsaved: [], autosave: { saved: true } })).toEqual({ taken: 1, saveIssue: null })
})
