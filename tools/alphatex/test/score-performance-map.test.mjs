import assert from 'node:assert/strict'
import test from 'node:test'
import * as alphaTab from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { readScore } from '../score-reader.mjs'

function perform(written, settings) {
  const { midi, bars } = scorePerformance(alphaTab, written, settings)
  const { events, notes, diagnostics, ticks } = midiSourcePattern(importMidiSource(exportMidiSource(midi)))
  assert.deepEqual(diagnostics, [])
  const meters = events.filter(e => e.kind === 'meta' && e.type === 0x58)
    .map(e => [e.tick, e.data[0], 2 ** e.data[1]])
  const pedals = events.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 64)
    .map(e => ({ track: e.track, channel: e.bytes[0] & 15, tick: e.tick, value: e.bytes[2] }))
  return { bars, notes, ticks, meters, pedals }
}

const motion = list => list.map(e => [e.tick, e.value])
const types = alphaTab.model.SustainPedalMarkerType
function pedal(written, index, position, type, staff = 0) {
  const bar = written.score.tracks[0].staves[staff].bars[index]
  bar.sustainPedals.push({ bar, ratioPosition: position, pedalType: type })
}

test('a skipped first ending does not suppress the meter of the second ending', () => {
  const written = readScore(String.raw`\ro \ts 4 4 :1 0.1 | \ae 1 \rc 2 \ts 3 8 :8 0.1 r r | \ae 2 \ts 3 8 :8 0.1 r r`)
  const { bars, meters, ticks } = perform(written)
  assert.deepEqual(bars.map(b => b.index), [0, 1, 0, 2])
  assert.deepEqual(meters, [[0, 4, 4], [3840, 3, 8], [5280, 4, 4], [9120, 3, 8]])
  assert.equal(ticks, 10560)
})

test('a one-eighth pickup resets the next downbeat once even when its meter does not change', () => {
  const { meters } = perform(readScore(String.raw`\ac \ts 3 4 :8 0.1 | :4 0.1 r r | :4 0.1 r r`))
  assert.deepEqual(meters, [[0, 3, 4], [480, 3, 4]])
})

test('a repeated passage lifts a held pedal on exit and reapplies the destination state', () => {
  const written = readScore(String.raw`:1 0.1 | \ro :1 0.1 | \rc 2 :1 0.1 | :1 0.1`)
  pedal(written, 0, 0.5, types.Down)
  pedal(written, 1, 0.25, types.Up)
  pedal(written, 2, 0.75, types.Down)
  const { bars, pedals, ticks } = perform(written)
  assert.deepEqual(bars.map(b => b.index), [0, 1, 2, 1, 2, 3])
  assert.deepEqual(motion(pedals), [[1920, 127], [4800, 0], [10560, 127],
    [11520, 0], [11520, 127], [12480, 0], [18240, 127], [23040, 0]])
  assert.equal(pedals.at(-1).tick, ticks)
})

test('the second ending restores a release that was skipped instead of holding through to the end', () => {
  const written = readScore(String.raw`\ro :1 0.1 | \ae 1 \rc 2 :1 0.1 | \ae 2 :1 0.1`)
  pedal(written, 0, 0.25, types.Down)
  pedal(written, 1, 0.75, types.Up)
  assert.deepEqual(motion(perform(written).pedals), [[960, 127], [6720, 0], [8640, 127], [11520, 0]])
})

test('the pedal outlives key-up and keeps a later bend on its own channel', () => {
  const written = readScore(String.raw`\track "Bends" :4 3.3{b (0 4)} r r 5.3{b (0 2)} |
    \track "Dry" :1 0.1`)
  const dry = perform(written)
  const attacks = part => part.notes.filter(n => n.track === 0)
  assert.equal(new Set(attacks(dry).map(n => n.channel)).size, 1)
  pedal(written, 0, 0, types.Down)
  const wet = perform(written)
  const channels = new Set(attacks(wet).map(n => n.channel))
  assert.equal(channels.size, 2)
  for (const channel of channels)
    assert.deepEqual(motion(wet.pedals.filter(p => p.channel === channel)), [[0, 127], [3840, 0]])
  assert.ok(wet.pedals.every(event => event.track === 0))
  const span = ({ start, duration, pitch }) => [start, duration, pitch]
  assert.deepEqual(wet.notes.map(span), dry.notes.map(span))
  assert.deepEqual(perform(written, { tracks: [1] }).pedals, [])
})

test('both piano staves share a pedal and explicit releases win over carried holds', () => {
  const written = readScore(String.raw`\track "Keys" \staff{score} \tuning piano \instrument 0 :1 c4 | :1 c4 |
    \staff{score} \tuning piano :1 c3 | :1 c3`)
  for (const staff of [0, 1]) pedal(written, 0, 0, types.Down, staff)
  pedal(written, 1, 0, types.Hold)
  pedal(written, 1, 0, types.Up, 1)
  assert.deepEqual(motion(perform(written).pedals), [[0, 127], [3840, 0]])
  pedal(written, 1, 0, types.Down)
  assert.throws(() => perform(written), /페달/)
})
