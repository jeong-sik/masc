import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { exportWave } from '../audio.mjs'
import { importMidiSource, exportMidiSource, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { scoreMidi } from '../score-midi.mjs'

const drumChannel = 9
const route = ({ port, bytes }) => port * 16 + (bytes[0] & 15)

// The written file as a plain MIDI player hears it: each note's pitch, bent by
// the wheel of its channel, and the instrument its channel is set to.
function heard(text, options) {
  const performance = midiSourcePattern(importMidiSource(exportMidiSource(scoreMidi(text, options))))
  const channel = performance.events.filter(event => event.kind === 'channel')
  return performance.notes.map(({ id, track, pitch, port, channel: number, start, duration }) => {
    const own = port * 16 + number, attack = channel.findIndex(event => event.id === id)
    const last = (type, until) => channel.findLast((event, index) => route(event) === own && (event.bytes[0] & 0xf0) === type && until(event, index))
    const at = tick => {
      const wheel = last(0xe0, (event, index) => event.tick < tick || event.tick === tick && (tick > start || index < attack))
      return pitch + (wheel ? (wheel.bytes[1] + wheel.bytes[2] * 128 - 8192) / 512 : 0)
    }
    return { track, start, end: start + duration, pitch, at, port, drums: number === drumChannel,
      program: last(0xc0, (_, index) => index < attack)?.bytes[1] }
  })
}
const near = (actual, expected, message) => assert.ok(Math.abs(actual - expected) < 0.02, `${message}: ${actual}, not ${expected}`)

function wave(t, text, options) {
  const directory = mkdtempSync(join(tmpdir(), 'score-midi-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const path = join(directory, 'score.wav')
  exportWave(text, path, options)
  return readFileSync(path)
}

test('a note held beside one that moves keeps its own pitch', () => {
  const [low, high] = heard(':2 (3.6 5.1{sl}) (3.6 12.1)').toSorted((a, b) => a.pitch - b.pitch || a.start - b.start).filter(note => note.start === 0)
  near(low.at(1900), 43, 'the held low G')
  near(high.at(900), 69, 'the slide before it leaves')
  near(high.at(1920), 76, 'the slide where it arrives')
  const [whole, half] = heard(':1 (7.2{b (0 4)} 7.3{b (0 2)})').toSorted((a, b) => b.pitch - a.pitch)
  near(whole.at(whole.end), 68, 'a whole step up')
  near(half.at(half.end), 63, 'a half step up')
})

test('a legato slide stays where it arrives, and its target shakes or slides on', () => {
  const [vibrato] = heard(':2 5.3{sl} 7.3{v}')
  const shaken = Array.from({ length: 120 }, (_, index) => vibrato.at(1920 + index * 16))
  near((Math.max(...shaken) + Math.min(...shaken)) / 2, 62, 'the middle of the vibrato')
  assert.ok(Math.max(...shaken) > 62.1, 'the target shakes')
  near(heard(':4 5.3{sl} 7.3{sl} 9.3 r')[0].at(2400), 64, 'the end of two slides')
})

test('a whammy bar bends its own beat once', () => {
  near(heard(':1 7.3{tb predive (4 4)}')[0].at(0), 64, 'a bar raised a whole step before the beat')
  const [, next] = heard(':2 7.3{tb dive (0 -8)} 7.3{b (0 4)}')
  near(next.at(1920), 62, 'the note after a dive')
  near(next.at(next.end), 64, 'its bend')
})

test('every part plays its own instrument, however many there are', () => {
  const programs = [24, 25, 26, 27, 28, 29, 30, 31, 33, 34, 35]
  const parts = programs.map((program, index) =>
    `\\track "T${index}" \\instrument ${program} :4 3.3 r r ${index === 4 ? '7.3{b (0 4)}' : 'r'}`)
  const notes = heard([...parts, String.raw`\track "Drums" \instrument percussion :4 38 38 38 38`].join(' '))
  for (const note of notes) {
    assert.equal(note.program, programs[note.track] ?? 0, 'track ' + note.track)
    assert.equal(note.drums, note.track === programs.length, 'track ' + note.track)
  }
  // Fast vibrato takes a channel for each note that still rings, and fewer of
  // them before a second port.
  const solo = index => `\\track "S${index}" \\instrument ${24 + index} :16 ${Array(16).fill('5.1{v} 7.1{v}').join(' ')}`
  assert.deepEqual(new Set(heard([0, 1, 2, 3, 4].map(solo).join(' ')).map(note => note.port)), new Set([0]))
  const many = heard(Array.from({ length: 18 }, (_, index) => solo(index)).join(' '))
  assert.ok(new Set(many.map(note => note.port)).size > 1)
  for (const note of many) assert.equal(note.program, 24 + note.track)
})

test('a brush longer than its beat leaves no note sounding', () => {
  for (const note of heard(':32 (0.1 0.2 0.3 0.4 0.5 0.6){bd 480} r')) assert.ok(note.end > note.start)
})

test('some parts alone keep the timing, tempo and meter of the whole score', () => {
  for (const source of [
    String.raw`\tempo 80 \track "Long pickup" \ac :4 0.6 0.6 | :4 0.6 r r r | \track "Short pickup" :4 3.3 | :4 5.3 r r r`,
    String.raw`\tempo 80 \track "Grace" :8 3.3{gr} 3.3 4.3 5.3 | :4 0.6 r r r | \track "Plain" :4 3.3 r r r | :4 5.3 r r r`,
    String.raw`\tempo 80 \track "First" \ro :4 0.6 r r r | \tempo 120 \rc 2 0.6 r r r | \track "Second" :4 3.3 r r r | 5.3 r r r`,
  ]) {
    const full = scoreMidi(source), alone = scoreMidi(source, { tracks: [1] })
    const times = (midi, track) => midiSourcePattern(midi).notes.filter(note => note.track === track).map(note => [note.start, note.duration, note.pitch])
    const timing = midi => midiSourcePattern(midi).events.filter(event => event.kind === 'meta' && [0x51, 0x58, 0x2f].includes(event.type)).map(event => [event.tick, event.type, event.data])
    assert.deepEqual(times(alone, 1), times(full, 1))
    assert.deepEqual(times(alone, 0), [])
    assert.deepEqual(timing(alone), timing(full))
  }
  for (const tracks of [[], [-1], [2], [0.5]]) {
    assert.throws(() => scoreMidi(':4 0.6', { tracks }), /existing score track indices/)
  }
})

test('a tempo too slow for a MIDI file is refused, not written as another', () => {
  assert.throws(() => scoreMidi(String.raw`\tempo 2 :4 3.3`), /cannot hold a tempo of 2 BPM/)
  const [tempo] = midiSourcePattern(scoreMidi(String.raw`\tempo 3.6 :4 3.3`)).events.filter(event => event.type === 0x51)
  near(tempoEvent(tempo).value, 3.6, 'the slowest tempo')
})

test('the WAV plays a transposed staff at the pitch its MIDI has', t => {
  const staff = String.raw`\track "Flute" \instrument 73 \staff{score} \tuning piano `
  assert.deepEqual(wave(t, staff + String.raw`\transpose 12 :1 c4`), wave(t, staff + ':1 c5'))
})

test('one drum part alone sounds as it does by itself', t => {
  const parts = [String.raw`\track "Kick" \instrument percussion :4 36 36 36 36`, String.raw`\track "Snare" \instrument percussion :4 38 38 38 38`]
  const [kick, snare] = [0, 1].map(track => wave(t, parts.join(' | '), { tracks: [track] }))
  assert.deepEqual(kick, wave(t, parts[0]))
  assert.deepEqual(snare, wave(t, parts[1]))
  assert.notDeepEqual(kick, snare)
})
