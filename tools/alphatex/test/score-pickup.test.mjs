import assert from 'node:assert/strict'
import test from 'node:test'
import * as alphaTab from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { readScore } from '../score-reader.mjs'

function hear(written, mix = []) {
  const { bars, midi } = scorePerformance(alphaTab, written, { mix })
  const { notes, events, diagnostics } = midiSourcePattern(importMidiSource(exportMidiSource(midi)))
  assert.deepEqual(diagnostics, [])
  const channel = events.filter(e => e.kind === 'channel')
  const controls = id => channel.filter(e => (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === id)
    .map(e => [e.tick, e.bytes[2]])
  const programs = id => channel.filter(e => (e.bytes[0] & 0xf0) === 0xc0 && e.bytes[1] === id).map(e => e.tick)
  return { bars, notes, controls, programs, tempos: events.map(tempoEvent).filter(Boolean) }
}

// Three eighths in 2/4. The last eighth starts halfway through a full
// measure, but two thirds of the way through the actual pickup.
for (const linear of [false, true]) {
  test('a pickup aligns tempo, sound and pedal with the last eighth, with linear tempo ' + linear, () => {
    const written = readScore('\\ac \\ts 2 4 :8 0.1 r 0.1 | :2 0.1')
    const { Automation, SustainPedalMarkerType } = alphaTab.model
    const bar = written.score.tracks[0].staves[0].bars[0]
    const marks = bar.masterBar.tempoAutomations
    marks.splice(0, marks.length, Automation.buildTempoAutomation(linear, 0, 120, 2),
      Automation.buildTempoAutomation(false, 0.5, 80, 2))
    bar.voices[0].beats[0].automations.push(Automation.buildInstrumentAutomation(false, 0.5, 46))
    bar.sustainPedals.push({ bar, pedalType: SustainPedalMarkerType.Down, ratioPosition: 0.5 },
      { bar, pedalType: SustainPedalMarkerType.Up, ratioPosition: 1 })
    const point = { bar: 0, track: 0, linear: false }
    const output = hear(written, [{ ...point, kind: 'volume', position: 0.5, value: 31 },
      { ...point, kind: 'pan', position: 2 / 3, value: 23 }])
    assert.deepEqual(output.bars.map(b => b.tick), [0, 1440])
    assert.deepEqual(output.notes.map(note => note.start), [0, 960, 1440])
    assert.deepEqual(output.programs(46), [960])
    assert.deepEqual(output.controls(64), [[960, 127], [1440, 0]])
    assert.deepEqual(output.controls(7).at(-1), [720, 31])
    assert.deepEqual(output.controls(10).at(-1), [960, 23])
    assert.equal(output.tempos.at(-1).tick, 960)
    assert.equal(output.tempos.at(-1).value, 80)
    if (linear) assert.equal(output.tempos.find(p => p.tick === 480).value, 100)
    assert.equal(marks.at(-1).ratioPosition, 0.5)
  })
}

test('an instrument already attached to its own beat stays there in a pickup', () => {
  const written = readScore('\\ac \\ts 2 4 :8 0.1{spd} 0.1{instrument 46} 0.1{spu} | :2 0.1')
  const output = hear(written)
  assert.deepEqual(output.programs(46), [480])
  assert.deepEqual(output.controls(64), [[0, 127], [960, 0]])
})

const direction = alphaTab.model.Direction

test('da capo repeats the downbeat but not a pickup, including in MIDI events', () => {
  for (const pickup of [true, false]) {
    const written = readScore((pickup ? '\\ac ' : '') + '\\ts 2 4 :8 0.1 | :2 1.1 | :2 2.1')
    written.score.masterBars[2].addDirection(direction.JumpDaCapo)
    const { bars, notes } = hear(written)
    const order = pickup ? [0, 1, 2, 1, 2] : [0, 1, 2, 0, 1, 2]
    const times = pickup ? [0, 480, 2400, 4320, 6240] : [0, 1920, 3840, 5760, 7680, 9600]
    assert.deepEqual(bars.map(b => b.index), order)
    assert.deepEqual(notes.map(n => n.pitch), order.map(index => 64 + index))
    assert.deepEqual(bars.map(b => b.tick), times)
    assert.deepEqual(notes.map(n => n.start), times)
    assert.equal(bars.at(-1).end, times.at(-1) + 1920)
  }
})

for (const [name, jump, exit, target, expected] of [
  ['Fine', direction.JumpDaCapoAlFine, direction.TargetFine, null, [0, 1, 2, 1]],
  ['Coda', direction.JumpDaCapoAlCoda, direction.JumpDaCoda, direction.TargetCoda, [0, 1, 2, 1, 4]],
  ['Double Coda', direction.JumpDaCapoAlDoubleCoda, direction.JumpDaDoubleCoda, direction.TargetDoubleCoda, [0, 1, 2, 1, 4]],
]) {
  test('da capo al ' + name + ' honours the return and exit around a pickup', () => {
    const written = readScore('\\ac :4 0.1 | :1 1.1 | :1 2.1 | :1 3.1 | :1 4.1')
    const bars = written.score.masterBars
    bars[1].addDirection(exit)
    bars[2].addDirection(jump)
    if (target !== null) bars[4].addDirection(target)
    const output = hear(written)
    assert.deepEqual(output.bars.map(bar => bar.index), expected)
    assert.deepEqual(output.notes.map(note => note.pitch), expected.map(i => 64 + i))
  })
}

test('an explicitly targeted segno may still revisit a pickup', () => {
  const written = readScore('\\ac :4 0.1 | :1 1.1 | :1 2.1')
  written.score.masterBars[0].addDirection(direction.TargetSegno)
  written.score.masterBars[2].addDirection(direction.JumpDalSegno)
  const output = hear(written)
  assert.deepEqual(output.bars.map(bar => bar.index), [0, 1, 2, 0, 1, 2])
  assert.deepEqual(output.notes.map(note => note.pitch), [64, 65, 66, 64, 65, 66])
})

test('a lone pickup has no following measure to revisit on da capo', () => {
  const written = readScore('\\ac :4 0.1')
  written.score.masterBars[0].addDirection(direction.JumpDaCapo)
  const output = hear(written)
  assert.deepEqual(output.bars.map(bar => [bar.index, bar.tick, bar.end]), [[0, 0, 960]])
  assert.equal(output.notes.length, 1)
})
