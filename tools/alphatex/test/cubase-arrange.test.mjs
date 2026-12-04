import test from 'node:test'
import assert from 'node:assert/strict'
import { barGrid, clockText, eventSpan, layoutRows } from '../studio-web/cubase-arrange.mjs'

const tempo120 = { points: [{ tick: 0, seconds: 0, bpm: 120, ramp: false }], rehearsalBpm: 120 }
const clip = { name: 'Take', file: 'take.wav', folder: '/Audio/', secondsPerSample: 1 / 48000 }

test('counts bars and beats across time signature changes', () => {
  // 37 bars of 4/4, 40 bars of 5/4, then 4/4 again.
  const grid = barGrid([
    { tick: 0, numerator: 4, denominator: 4 },
    { tick: 71040, numerator: 5, denominator: 4 },
    { tick: 167040, numerator: 4, denominator: 4 },
  ])
  assert.equal(grid.counted, 'bars')
  assert.deepEqual(grid.position(0), { bar: 1, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(71040), { bar: 38, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(71040 + 600), { bar: 38, beat: 2, sixteenth: 2 })
  assert.deepEqual(grid.position(167040), { bar: 78, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(261120), { bar: 127, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.bars(71040 - 100, 71040 + 4800).map(b => [b.tick, b.bar]), [[69120, 37], [71040, 38], [73440, 39]])
  assert.equal(grid.barLengthAt(100000), 2400)
})

test('counts eighth-note bars by eighths', () => {
  const grid = barGrid([{ tick: 0, numerator: 4, denominator: 4 }, { tick: 1920, numerator: 7, denominator: 8 }])
  assert.deepEqual(grid.position(1920 + 3 * 240), { bar: 2, beat: 4, sixteenth: 1 })
  assert.deepEqual(grid.bars(1920, 1920 + 1680 + 1).map(b => [b.tick, b.bar]), [[1920, 2], [3600, 3]])
})

test('counts quarter notes when the signature track is unreadable', () => {
  const grid = barGrid(null)
  assert.equal(grid.counted, 'beats')
  assert.deepEqual(grid.position(960).bar, 3)
})

test('ends an audio event by its sample length under the tempo map', () => {
  // One second at 120 BPM is two quarters.
  const audio = { type: 'audio', start: 1920, length: 48000, offset: 0, clip }
  assert.deepEqual(eventSpan(audio, tempo120), { start: 1920, end: 2880 })
  assert.deepEqual(eventSpan(audio, null), { start: 1920, end: null })
  assert.deepEqual(eventSpan({ type: 'midi-part', name: 'Riff', start: 0, length: 960, offset: 0 }, null), { start: 0, end: 960 })
})

test('stacks rows and labels one of the events that share a position', () => {
  const marker = (id, start) => ({ type: 'marker', id, name: '', start, length: 0, offset: 0 })
  const { rows, height, last } = layoutRows([
    { name: 'Markers', kind: 'Marker', depth: 0, events: [marker(1, 0), marker(2, 0), marker(3, 3840)] },
    { name: 'Vocal', kind: 'Audio', depth: 0, events: [{ type: 'audio', start: 1920, length: 96000, offset: 0, clip }] },
  ], tempo120)
  assert.deepEqual(rows.map(r => [r.y, r.height]), [[0, 26], [26, 46]])
  assert.equal(height, 72)
  assert.equal(last, 1920 + 1920)
  assert.deepEqual(rows[0].events.map(e => e.next), [3840, 0, Infinity])
})

test('prints clock time to the millisecond', () => {
  assert.equal(clockText(0), '0:00.000')
  assert.equal(clockText(61.25), '1:01.250')
  assert.equal(clockText(370.90908), '6:10.909')
})
