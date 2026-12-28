import test from 'node:test'
import assert from 'node:assert/strict'
import * as alphaTab from '@coderline/alphatab'
import { encodeMidiFile, exportMidiSource, importMidiSource, midiSourcePattern, tempoBytes } from '../midi-source.mjs'
import { readScore } from '../score-reader.mjs'
import { scorePerformance, ticksPerQuarter } from '../score-performance.mjs'
import { auditionMidi } from '../studio-audition-midi.mjs'
import { outputPlan, readOutput } from '../studio-web/midi-output-plan.mjs'

const ch = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const meta = (tick, type, ...data) => ({ tick, kind: 'meta', type, data })
const port = (tick, number) => meta(tick, 0x21, number)
const tempo = (tick, bpm) => meta(tick, 0x51, ...tempoBytes(bpm))
const end = tick => meta(tick, 0x2f)
const midi = (...tracks) => encodeMidiFile({ division: 480, tracks })
const sequence = plan => plan.events.map(({ at, bytes }) => [at, ...bytes])

test('selects a repeated score visit without routing the silent staff kept by the GP editor', async () => {
  const score = readScore(String.raw`\tempo 120 \track "Lead" \instrument 25 \ro :4 0.1 r r r | \rc 2 0.2 r r r
    \track "Muted" \instrument 33 :4 0.4 r r r | 0.4 r r r`)
  const played = scorePerformance(alphaTab, score, { tracks: [0], preserveSilentTracks: true })
  assert.deepEqual(played.bars.map(bar => bar.index), [0, 1, 0, 1])
  const source = await readOutput(exportMidiSource(played.midi), {
    startTick: played.bars[2].tick, endTick: played.bars[3].tick + ticksPerQuarter,
  })
  assert.equal(source.routes.length, 1)
  const [route] = source.routes
  assert.equal(route.program, 25)
  const plan = outputPlan(source, new Map([[route.id, { channel: 6 }]]), 100)
  const notes = plan.events.filter(e => e.bytes[0] === 0x96 && e.bytes[2] > 0)
  assert.deepEqual(notes.map(note => [Math.round(note.at), note.bytes[1]]), [[0, 64], [2000, 59]])
  assert.equal(Math.round(plan.duration), 2500)
})

test('maps active ports separately on the original tempo map, preserving equal-time order and only channel messages', async () => {
  const bytes = await midi([
    tempo(0, 120), meta(0, 3, 70, 88), port(0, 7),
    ch(0, 0xb3, 0, 1), ch(0, 0xb3, 32, 2), ch(0, 0xc3, 24),
    ch(120, 0xb3, 7, 98), ch(120, 0xe3, 1, 64), ch(120, 0x93, 60, 80),
    { tick: 240, kind: 'sysex', status: 0xf0, data: [0x7e, 0x7f, 0xf7] },
    { tick: 240, kind: 'sysex', status: 0xf7, data: [0x93, 61, 88] },
    ch(240, 0xa3, 60, 11), ch(240, 0xd3, 32),
    tempo(480, 60), ch(480, 0x83, 60, 25), ch(480, 0xb3, 0, 8), ch(480, 0xc3, 42), ch(480, 0x93, 64, 91),
    ch(960, 0x93, 64, 0), end(1440),
  ], [
    port(0, 2), ch(0, 0xc3, 10), ch(120, 0x93, 60, 97), ch(480, 0x83, 60, 33), end(1440),
  ], [
    // Setup messages from a muted track must not change an external patch.
    port(0, 5), ch(0, 0xb3, 10, 64), ch(0, 0xc3, 30), end(1440),
  ])
  const original = bytes.slice()
  const source = await readOutput(bytes)
  assert.deepEqual(source.routes, [
    { id: '7:3', port: 7, channel: 3, msb: 1, lsb: 2, program: 24 },
    { id: '2:3', port: 2, channel: 3, program: 10 },
  ])
  const assigned = new Map([['7:3', { channel: 5 }], ['2:3', { channel: 12 }]])
  const before = structuredClone([source, assigned])
  const plan = outputPlan(source, assigned, 125)
  assert.deepEqual(plan.channels, [5, 12])
  assert.equal(source.duration, 2500)
  assert.equal(plan.duration, 2000)
  assert.deepEqual(sequence(plan), [
    [0, 0xb5, 0, 1], [0, 0xb5, 32, 2], [0, 0xc5, 24], [0, 0xcc, 10],
    [100, 0xb5, 7, 98], [100, 0xe5, 1, 64], [100, 0x95, 60, 80], [100, 0x9c, 60, 97],
    [200, 0xa5, 60, 11], [200, 0xd5, 32],
    [400, 0x85, 60, 25], [400, 0xb5, 0, 8], [400, 0xc5, 42], [400, 0x95, 64, 91], [400, 0x8c, 60, 33],
    [1200, 0x95, 64, 0],
  ])
  assert.deepEqual(bytes, original)
  assert.deepEqual([source, assigned], before)
  assigned.delete('7:3')
  assert.deepEqual(sequence(outputPlan(source, assigned, 200)), [
    [0, 0xcc, 10], [62.5, 0x9c, 60, 97], [250, 0x8c, 60, 33],
  ])
  assert.deepEqual(plan.channels, [5, 12])
  assigned.set('7:3', { channel: 12 })
  assert.throws(() => outputPlan(source, assigned, 100))
})

test('fixes only the selected bank bytes or program, including zero, before the attack', async () => {
  const source = await readOutput(await midi([
    ch(0, 0xb0, 7, 100), ch(0, 0xb0, 0, 4), ch(0, 0xb0, 32, 5), ch(0, 0xc0, 24),
    ch(0, 0xe0, 45, 64), ch(0, 0x90, 70, 91),
    ch(240, 0xb0, 0, 6), ch(240, 0xb0, 32, 7), ch(240, 0xc0, 25),
    ch(480, 0x80, 70, 0), end(480),
  ]))
  const plan = settings => sequence(outputPlan(source, new Map([['0:0', { channel: 2, ...settings }]]), 100))
  assert.deepEqual(plan({ msb: 0, program: 127 }), [
    [0, 0xb2, 7, 100], [0, 0xb2, 0, 0], [0, 0xb2, 32, 5], [0, 0xc2, 127],
    [0, 0xe2, 45, 64], [0, 0x92, 70, 91], [250, 0xb2, 32, 7], [500, 0x82, 70, 0],
  ])
  assert.deepEqual(plan({ lsb: 0 }), [
    [0, 0xb2, 7, 100], [0, 0xb2, 0, 4], [0, 0xb2, 32, 0], [0, 0xc2, 24],
    [0, 0xe2, 45, 64], [0, 0x92, 70, 91], [250, 0xb2, 0, 6], [250, 0xc2, 25], [500, 0x82, 70, 0],
  ])
  const bare = await readOutput(await midi([ch(120, 0x9f, 40, 127), ch(480, 0x8f, 40, 12), end(480)]))
  assert.deepEqual(bare.routes, [{ id: '0:15', port: 0, channel: 15 }])
  const custom = new Map([['0:15', { channel: 0, program: 0, lsb: 0, msb: 127 }]])
  assert.deepEqual(sequence(outputPlan(bare, custom, 25)), [
    [500, 0xb0, 0, 127], [500, 0xb0, 32, 0], [500, 0xc0, 0], [500, 0x90, 40, 127], [2000, 0x80, 40, 12],
  ])
})

test('replays pedal-held releases on the synth while the internal audition keeps its extended notes and meter', async () => {
  const bytes = await midi([
    tempo(0, 120), meta(0, 0x58, 3, 2, 24, 8), port(0, 7), ch(0, 0xb3, 7, 90), ch(0, 0xc3, 30),
    ch(0, 0x93, 52, 100), ch(30, 0x83, 52, 0),
    ch(60, 0x93, 60, 87), ch(90, 0xb3, 64, 127), ch(120, 0x83, 60, 33),
    port(180, 2), ch(180, 0xc3, 11), ch(180, 0x93, 55, 96), ch(240, 0x83, 55, 0),
    port(240, 7), ch(240, 0x93, 62, 80),
    tempo(480, 60), meta(480, 0x58, 4, 2, 24, 8), ch(480, 0xb3, 64, 0), ch(480, 0xe3, 23, 64),
    ch(600, 0xc3, 31), ch(720, 0x93, 68, 93), ch(840, 0x83, 62, 24), ch(960, 0x83, 68, 0), end(960),
  ])
  const range = { startTick: 240, endTick: 720 }
  const source = await readOutput(bytes, range)
  assert.deepEqual(source.routes, [{ id: '7:3', port: 7, channel: 3, program: 30 }])
  const plan = outputPlan(source, new Map([['7:3', { channel: 1 }]]), 100)
  assert.equal(plan.duration, 750)
  assert.deepEqual(sequence(plan), [
    [0, 0xb1, 7, 90], [0, 0xc1, 30], [0, 0x91, 60, 87], [0, 0xb1, 64, 127], [0, 0x81, 60, 33],
    [0, 0x91, 62, 80], [250, 0xb1, 64, 0], [250, 0xe1, 23, 64], [500, 0xc1, 31], [750, 0x81, 62, 24],
  ])
  // The device will lift the pedal at this boundary. There is no new
  // attack or physical key release inside this shorter selection.
  const tail = await readOutput(bytes, { startTick: 150, endTick: 180 })
  assert.equal(tail.duration, 31.25)
  assert.deepEqual(sequence(outputPlan(tail, new Map([['7:3', { channel: 1 }]]), 100)), [
    [0, 0xb1, 7, 90], [0, 0xc1, 30], [0, 0x91, 60, 87], [0, 0xb1, 64, 127], [0, 0x81, 60, 33],
  ])
  const local = midiSourcePattern(importMidiSource(await auditionMidi(bytes, range)))
  assert.deepEqual(local.diagnostics, [])
  assert.deepEqual(local.notes.map(n => [n.port, n.pitch, n.start, n.duration]), [[7, 60, 0, 240], [7, 62, 0, 480]])
  assert.deepEqual(local.events.filter(e => e.kind === 'meta').map(e => [e.tick, e.type, ...e.data]), [
    [0, 0x51, ...tempoBytes(120)], [0, 0x58, 3, 2, 24, 8],
    [0, 0x21, 7], [0, 0x21, 2], [0, 0x21, 7],
    [240, 0x51, ...tempoBytes(60)], [240, 0x58, 4, 2, 24, 8], [480, 0x2f],
  ])
  assert.deepEqual(local.events.filter(e => e.kind === 'channel').map(e => [e.tick, e.port, ...e.bytes]), [
    [0, 7, 0xb3, 7, 90], [0, 7, 0xc3, 30], [0, 7, 0x93, 60, 87], [0, 2, 0xc3, 11],
    [0, 7, 0x93, 62, 80], [240, 7, 0x83, 60, 33], [240, 7, 0xe3, 23, 64],
    [360, 7, 0xc3, 31], [480, 7, 0x83, 62, 24],
  ])
})

test('interpolates both selection edges inside a tempo segment and excludes finished or future keys', async () => {
  const bytes = await midi([
    tempo(0, 60), ch(0, 0x92, 48, 80), ch(120, 0x82, 48, 0), ch(120, 0x92, 54, 90),
    tempo(480, 120), ch(600, 0xd2, 17), ch(960, 0x82, 54, 7),
    ch(960, 0x92, 62, 95), ch(1080, 0x82, 62, 0), end(1440),
  ])
  const selection = await readOutput(bytes, { startTick: 540, endTick: 840 })
  assert.equal(selection.duration, 312.5)
  assert.deepEqual(sequence(outputPlan(selection, new Map([['0:2', { channel: 15 }]]), 100)), [
    [0, 0x9f, 54, 90], [62.5, 0xdf, 17], [312.5, 0x8f, 54, 7],
  ])
})

test('rejects invalid ranges, silent or incomplete takes and unsafe output plans', async () => {
  const bytes = await midi([ch(120, 0x90, 40, 99), ch(360, 0x80, 40, 0), end(480)])
  for (const [startTick, endTick] of [[-1, 100], [120, 120], [360, 120], [0, 480.5], [90.5, 240], [0, 481], [360, 480]])
    await assert.rejects(readOutput(bytes, { startTick, endTick }))
  for (const messages of [[ch(0, 0xc0, 21)], [ch(0, 0x90, 50, 88)], [ch(0, 0x80, 50, 0)]])
    await assert.rejects(readOutput(await midi([...messages, end(480)])))
  await assert.rejects(readOutput(new Uint8Array()))
  const valid = await readOutput(bytes)
  const send = new Map([['0:0', { channel: 9 }]])
  for (const speed of [0, 24, 100.5, 201, Infinity, NaN, '120']) assert.throws(() => outputPlan(valid, send, speed))
  for (const setup of [{}, { channel: -1 }, { channel: 16 }, { channel: 2.5 }, { channel: 1, program: 128 },
    { channel: 1, msb: null }, { channel: 1, lsb: -1 }])
    assert.throws(() => outputPlan(valid, new Map([['0:0', setup]]), 100))
  assert.throws(() => outputPlan(valid, new Map(), 100))
  assert.throws(() => outputPlan(valid, new Map([['0:1', { channel: 0 }]]), 100))
  const invalid = change => ({ ...valid, events: [{ ...valid.events[0], ...change }, ...valid.events.slice(1)] })
  for (const message of [[0xf0, 0x7e, 0xf7], [0xff], [0x91, 60, 90], [0x90, 60, 128], [0xc0, 0, 1], [0x90, , 80]])
    assert.throws(() => outputPlan(invalid({ bytes: message }), send, 100))
  for (const change of [{ id: 'missing' }, { at: -1 }, { at: Infinity }, { at: 420 }])
    assert.throws(() => outputPlan(invalid(change), send, 100))
})
