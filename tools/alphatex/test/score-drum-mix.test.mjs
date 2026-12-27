import assert from 'node:assert/strict'
import test from 'node:test'
import { drumLanes } from '../score-drum-mix.mjs'

const strike = (key, on) => ({ key, on, off: on + 120, velocity: 110 })
const cc = (tick, number, value) => ({ tick, channel: 9, type: 0xb0, data: [number, value] })
const row = (key, options = {}) => ({ key, volume: 100, pan: 0, solo: false, mute: false, ...options })
const notes = [strike(36, 0), strike(38, 0), strike(42, 120), strike(36, 240)]
const volume = cc(0, 7, 95), pan = cc(0, 10, 64)
const controls = [volume, pan]
const keys = routes => routes.map(lane => lane.notes.map(note => note.key))

test('scales CC7 and offsets CC10 throughout the automation, preserving hits, program and expression', () => {
  const program = { tick: 0, channel: 9, type: 0xc0, data: [10] }
  const expression = cc(90, 11, 60)
  const input = [program, ...controls, expression, cc(120, 7, 120), cc(120, 10, 4), cc(240, 10, 100)]
  const before = structuredClone({ input, notes })
  const routes = drumLanes(notes, input, { mono: false, rows: [
    row(38, { volume: 127, pan: 46 }), row(36, { volume: 50, pan: -64 }),
  ] })
  assert.deepEqual(keys(routes), [[36, 36], [38], [42]])
  assert.deepEqual(routes[0].notes, [notes[0], notes[3]])
  assert.deepEqual(routes[0].controls, [program, cc(0, 7, 48), cc(0, 10, 0), expression,
    cc(120, 7, 60), cc(120, 10, 0), cc(240, 10, 36)])
  assert.deepEqual(routes[1].controls, [program, cc(0, 7, 121), cc(0, 10, 110), expression,
    cc(120, 7, 127), cc(120, 10, 50), cc(240, 10, 127)])
  assert.deepEqual(routes[2].controls, before.input)
  assert.deepEqual({ input, notes }, before)
})

test('allocates one port per distinct controller stream, even when clipping hides a later difference', () => {
  const opening = [cc(0, 7, 120), cc(0, 10, 120)]
  const rows = [row(36, { volume: 120, pan: 20 }), row(38, { volume: 127, pan: 40 }),
    row(42, { volume: 120, pan: 20 }), row(70, { volume: 1 })]
  const mix = { mono: false, rows }
  assert.deepEqual(keys(drumLanes(notes, opening, mix)), [[36, 38, 42, 36]])
  assert.deepEqual(keys(drumLanes(notes, [...opening, cc(96, 7, 80)], mix)), [[36, 42, 36], [38]])
  assert.deepEqual(keys(drumLanes(notes, [...opening, cc(96, 10, 50)], mix)), [[36, 42, 36], [38]])
  assert.deepEqual(drumLanes(notes, controls), [{ notes, controls }])
})

test('centers every pan in mono and restores independent stereo ports without changing the rows', () => {
  const input = [...controls, cc(120, 10, 30)]
  const rows = [row(36, { pan: -32 }), row(42, { pan: 32 })]
  const mono = drumLanes(notes, input, { mono: true, rows })
  assert.deepEqual(mono, [{ notes, controls: [volume, pan, cc(120, 10, 64)] }])
  const stereo = drumLanes(notes, input, { mono: false, rows })
  assert.deepEqual(stereo.map(lane => lane.controls[1].data[1]), [32, 64, 96])
})

test('overlapping hits of one key use separate ports even without a mix, reusing them on release', () => {
  const hits = [strike(36, 0), strike(38, 0), strike(36, 10), strike(36, 20),
    strike(38, 30), strike(36, 120), strike(36, 130)]
  for (const setting of [undefined, { mono: false, rows: [row(36, { pan: 24 }), row(38, { pan: 24 })] }]) {
    const routes = drumLanes(hits, controls, setting)
    assert.deepEqual(routes.map(route => route.notes.map(hit => hit.on)), [[0, 0, 120], [10, 30, 130], [20]])
    assert.deepEqual(keys(routes), [[36, 38, 36], [36, 38, 36], [36]])
    for (const lane of routes) assert.deepEqual(lane.controls, [volume, cc(0, 10, setting ? 88 : 64)])
  }
})

test('solo excludes unconfigured hits, mute overrides solo and silent tracks retain a single channel', () => {
  const solo = row(38, { solo: true })
  const muted = row(36, { mute: true, solo: true })
  assert.deepEqual(keys(drumLanes(notes, controls, { mono: false, rows: [muted, solo] })), [[38]])
  assert.deepEqual(drumLanes(notes, controls, { mono: false, rows: [muted] }), [{ notes: [], controls }])
  assert.deepEqual(drumLanes([], controls, { mono: false, rows: [solo] }), [{ notes: [], controls }])
  const both = drumLanes(notes, controls, { mono: false, rows: [solo, row(42, { solo: true })] })
  assert.deepEqual(keys(both), [[38, 42]])
})
