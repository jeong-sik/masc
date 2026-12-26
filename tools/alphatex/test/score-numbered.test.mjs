import assert from 'node:assert/strict'
import test from 'node:test'
import * as alphaTab from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourceFromEvents, midiSourcePattern } from '../midi-source.mjs'
import { readScore } from '../score-reader.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { numberedKeys } from '../studio-web/score-numbered.mjs'

const meta = (tick, type, ...data) => ({ tick, kind: 'meta', type, data })
const metaKey = event => event.kind === 'meta' && event.type === 0x59
const render = imported => scorePerformance(alphaTab, imported)
const events = source => midiSourcePattern(importMidiSource(exportMidiSource(source))).events

test('a repeated concert key returns on every pass without displacing other conductor events', () => {
  const source = readScore(String.raw`\tempo 80 \track "Lead" \ro :4 0.6 r r r | \tempo 120 \rc 2 0.6 r r r`)
  const conductor = midi => events(midi).filter(e => e.kind === 'meta' && !metaKey(e)).map(e => [e.tick, e.type, e.data])
  const before = conductor(render(source).midi)
  const [first, second] = source.score.tracks[0].staves[0].bars
  first.keySignature = -3
  second.keySignature = -1
  second.keySignatureType = 1
  const { midi, bars } = render(source)
  assert.deepEqual(bars.map(b => b.index), [0, 1, 0, 1])
  assert.deepEqual(events(midi).filter(metaKey).map(e => [e.tick, ...e.data]),
    bars.map(({ tick, index }) => index ? [tick, 255, 1] : [tick, 253, 0]))
  assert.deepEqual(conductor(midi), before)
  const keyAt = numberedKeys({ midi })
  assert.deepEqual(bars.map(b => keyAt(b.tick).tonic), ['Eb', 'D', 'Eb', 'D'])
})

test('written D on a B-flat instrument agrees with concert C, but conflicting staves do not set the conductor key', () => {
  const source = readScore(String.raw`\track "A" :1 0.1 | \track "B" :1 0.1`)
  const [a, b] = source.score.tracks.map(t => t.staves[0])
  a.displayTranspositionPitch = -2
  b.displayTranspositionPitch = 0
  a.bars[0].keySignature = 2
  b.bars[0].keySignature = 0
  const keys = () => events(render(source).midi).filter(metaKey).map(e => e.data)
  assert.deepEqual(keys(), [])
  a.bars[0].keySignature = 3
  b.bars[0].keySignature = 1
  assert.deepEqual(keys(), [[1, 0]])
  b.bars[0].keySignature = 2
  assert.deepEqual(keys(), [])
})

test('number entry follows section, MIDI signature and shifted conductor events, including upper and lower octaves', () => {
  const midi = midiSourceFromEvents([meta(0, 0x59, 253, 0), meta(960, 0x59, 0, 1), meta(1920, 0x2f)], { ppq: 480 })
  const changes = midiSourcePattern(midi).events.filter(metaKey)
  const keyAt = numberedKeys({ midi }, [{ startTick: 240, endTick: 480, tonic: 'G', scale: 'major' }])
  const eb = keyAt(0)
  assert.equal(eb.tonic, 'Eb')
  assert.equal(eb.describe(64).number, 1)
  assert.equal(eb.describe(64).diff, 1)
  assert.equal(eb.describe(51).shift, -1)
  assert.equal(eb.describe(75).shift, 1)
  assert.equal(keyAt(240).pitch(7, 67), 78)
  assert.equal(keyAt(480).tonic, 'Eb')
  assert.equal(keyAt(960).pitch(3, 69), 72)
  const clock = {
    tempos: [{ tick: 0, bpm: 120 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
    moves: [{ id: changes[1].id, tick: 1440 }],
  }
  const moved = numberedKeys({ midi, sheet: { endTick: 1920, clock } })
  assert.equal(moved(960).tonic, 'Eb')
  assert.equal(moved(1440).tonic, 'A')
})

test('a bad signature is distinct from the default or a deliberate section override', () => {
  const midi = midiSourceFromEvents([meta(480, 0x59, 8, 0), meta(1920, 0x2f)], { ppq: 480 })
  const keyAt = numberedKeys({ midi }, [{ startTick: 960, endTick: 1920, tonic: 'F', scale: 'major' }])
  assert.equal(keyAt(0).tonic, 'C')
  assert.equal(keyAt(480), null)
  assert.equal(keyAt(960).tonic, 'F')
})
