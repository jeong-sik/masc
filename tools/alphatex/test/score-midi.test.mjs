import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { exportMidiWave, exportWave } from '../audio.mjs'
import { importMidiSource, exportMidiSource, midiSourceFromEvents, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { scoreMidi } from '../score-midi.mjs'

const drumChannel = 9
const route = ({ port, bytes }) => port * 16 + (bytes[0] & 15)

// The written file as a plain MIDI player hears it: each note's pitch, bent by
// the wheel of its channel over the range the channel is set to, and the
// channel's instrument.
function heard(text, options) {
  const performance = midiSourcePattern(importMidiSource(exportMidiSource(scoreMidi(text, options))))
  const channel = performance.events.filter(event => event.kind === 'channel')
  return performance.notes.map(({ id, track, pitch, port, channel: number, start, duration }) => {
    const own = port * 16 + number, attack = channel.findIndex(event => event.id === id)
    const last = (type, until) => channel.findLast((event, index) => route(event) === own && (event.bytes[0] & 0xf0) === type && until(event, index))
    const at = tick => {
      const wheel = last(0xe0, (event, index) => event.tick < tick || event.tick === tick && (tick > start || index < attack))
      const range = last(0xb0, (event, index) => index < attack && event.bytes[1] === 6).bytes[2]
      return pitch + (wheel ? (wheel.bytes[1] + wheel.bytes[2] * 128 - 8192) * range / 8192 : 0)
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
  if (typeof text === 'string') exportWave(text, path, options)
  else exportMidiWave(text, path, options)
  return readFileSync(path)
}
// Without the list of differences, which takes minutes for a whole file.
const sameWave = (a, b, message) => assert.ok(a.equals(b), message)

test('a note held beside one that moves keeps its own pitch', () => {
  const [low, high] = heard(':2 (3.6 5.1{sl}) (3.6 12.1)').toSorted((a, b) => a.pitch - b.pitch || a.start - b.start).filter(note => note.start === 0)
  near(low.at(1900), 43, 'the held low G')
  near(high.at(900), 69, 'the slide before it leaves')
  near(high.at(1920), 76, 'the slide where it arrives')
  const [whole, half] = heard(':1 (7.2{b (0 4)} 7.3{b (0 2)})').toSorted((a, b) => b.pitch - a.pitch)
  near(whole.at(whole.end), 68, 'a whole step up')
  near(half.at(half.end), 63, 'a half step up')
})

// The middle and the reach of a note's vibrato between two ticks.
function shaken(note, from, to) {
  const pitches = Array.from({ length: (to - from) / 16 }, (_, index) => note.at(from + index * 16))
  return [(Math.max(...pitches) + Math.min(...pitches)) / 2, Math.max(...pitches) - Math.min(...pitches)]
}

test('what a legato slide arrives at moves on by itself', () => {
  near(heard(':4 5.3{sl} 7.3{sl} 9.3 r')[0].at(2400), 64, 'the end of two slides')
  near(heard(':2 0.3{sl} 19.3')[0].at(3840), 74, 'a slide along the whole neck')
  near(heard(':2 5.3{sl} 7.3{b (0 4)}')[0].at(3840), 64, 'a bend')
  near(heard(':2 5.3{sl} 7.3{tb dive (0 -4)}')[0].at(3840), 60, 'a dive')
  near(heard(':4 5.3{sl} 7.3{b (0 4)} 7.3{t} r')[0].at(2400), 63.5, 'a bend that goes on over a tie')
  for (const target of ['7.3{v}', '7.3.2{v}']) {
    const [middle, reach] = shaken(heard(':2 5.3{sl} ' + target)[0], 1920, 3840)
    near(middle, 62, 'the middle of the vibrato of ' + target)
    assert.ok(reach > 0.2, target + ' shakes')
  }
  // alphaTab plays no slide from a note that has a bend or a whammy bar.
  near(heard(':2 5.3{b (0 2) sl} 9.3')[0].at(2400), 64, 'a slide from a bent note')
  const picked = heard(':2 5.3{sl} 7.3{tp 16}').filter(note => note.pitch === 62)
  assert.deepEqual(picked.map(note => note.at(note.end)), [62, 62, 62, 62], 'a target picked again')
})

test('a whammy bar bends its own beat once', () => {
  near(heard(':1 7.3{tb predive (4 4)}')[0].at(0), 64, 'a bar raised a whole step before the beat')
  const [held] = heard(':2 7.3{tb dive (0 -4)} 7.3{t}{tb custom (-4 0)}')
  near(held.at(1920), 60, 'a tied note where the bar holds it')
  near(held.at(3840), 62, 'the bar let go')
  const [dive, next] = heard(':2 7.3{tb dive (0 -8)} 7.3{b (0 4)}')
  near(next.at(1920), 62, 'the note after a dive')
  near(next.at(next.end), 64, 'its bend')
  near(dive.at(dive.end + 480), 58, 'the dive ringing on under the next note')
  // alphaTab leaves the bar out where the first note of the beat has an effect of its own.
  const picked = heard(':2 5.3{tb dive (0 -8) tp 16}')
  assert.equal(picked.length, 4)
  for (const [index, note] of picked.entries()) near(note.at(note.start), 60 - index, `pick ${index} of a dive`)
  const [bent, beside] = heard(':2 (7.4{b (0 4)} 5.3){tb custom (-4 0)}').toSorted((a, b) => a.pitch - b.pitch)
  near(bent.at(1), 55, 'a string bent under a lowered bar')
  near(bent.at(bent.end), 59, 'that string, bent, with the bar let go')
  near(beside.at(beside.end), 60, 'the string beside it')
})

test('two notes of one pitch end by themselves', () => {
  const { notes } = midiSourcePattern(scoreMidi(String.raw`\voice 5.2.1 \voice 0.1.4 r r r`))
  assert.deepEqual(notes.map(note => note.pitch), [64, 64])
  assert.notEqual(notes[0].channel, notes[1].channel)
})

test('a grace note before the first beat comes before it', () => {
  const [grace, first] = heard(':4 3.3{gr} 5.3')
  assert.ok(grace.start === 0 && first.start > 0, `${grace.start}, then ${first.start}`)
})

test('each part shakes by itself where two have beat vibrato at once', () => {
  const [lead, pad] = heard(String.raw`\track "Lead" 5.3.1 | :2 5.3 7.3.2{v} \track "Pad" 5.4.1 | 5.4{t}.1{v}`)
    .filter(note => note.pitch !== 60)
  assert.ok(shaken(lead, 5760, 7680)[1] > 0.2, 'the lead shakes')
  assert.equal(shaken(pad, 0, 3840)[1], 0, 'the pad is still until its vibrato')
  assert.ok(shaken(pad, 3840, 7680)[1] > 0.2, 'the pad shakes')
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
  // Drums play the standard kit until their score names another. Some players
  // leave the kit for a bank number on channel 10.
  const drums = String.raw`\instrument percussion :1 38 | 38{instrument 40} | 38{instrument 25}`
  assert.deepEqual(heard(drums).map(note => note.program), [0, 40, 25])
  assert.deepEqual(heard(String.raw`\instrument percussion :1 38{instrument 25} | 38`).map(note => note.program), [25, 25])
  assert.ok(midiSourcePattern(scoreMidi(drums)).events.every(({ bytes: [status, number] = [] }) =>
    status !== 0xb9 || number !== 0 && number !== 32))
  // Fast vibrato takes a channel for each note that still rings, and fewer of
  // them before a second port.
  const solo = index => `\\track "S${index}" \\instrument ${24 + index} :16 ${Array(16).fill('5.1{v} 7.1{v}').join(' ')}`
  assert.deepEqual(new Set(heard([0, 1, 2, 3, 4].map(solo).join(' ')).map(note => note.port)), new Set([0]))
  // Parts without notes take no channel from one that plays.
  const last = [...Array(20).fill(String.raw`\track "Rest" \instrument 80 r.1`), solo(20)].join(' ')
  assert.deepEqual(new Set(heard(last).map(note => [note.port, note.program].join())), new Set(['0,44']))
  assert.ok(midiSourcePattern(scoreMidi(last)).events.every(event => event.port === 0))
  const many = heard(Array.from({ length: 18 }, (_, index) => solo(index)).join(' '))
  assert.ok(new Set(many.map(note => note.port)).size > 1)
  for (const note of many) assert.equal(note.program, 24 + note.track)
})

test('a drum kit survives a matching program on another part', () => {
  const parts = Array.from({ length: 5 }, (_, index) =>
    String.raw`\track "T${index}" \instrument ${index === 4 ? 48 : 24} :4 3.3 r r r`)
  const drums = String.raw`\track "Drums" \instrument percussion :4 38{instrument 48} r r r`
  const notes = heard([...parts, drums].join(' '))
  assert.deepEqual(notes.filter(note => note.drums).map(note => note.program), [48])
})

test('two kits on channel ten retain independent programs even on a simultaneous hit', () => {
  const file = String.raw`\track "One" \instrument percussion :4 38{instrument 40} r r r
    \track "Two" \instrument percussion :4 38{instrument 48} r r r`
  const notes = heard(file)
  assert.deepEqual(notes.map(n => [n.track, n.port, n.drums, n.program]).sort((a, b) => a[0] - b[0]),
    [[0, 0, true, 40], [1, 1, true, 48]])
})

test('a brush longer than its beat leaves no note sounding', () => {
  const lengths = heard(':32 (0.1 0.2 0.3 0.4 0.5 0.6){bd 480} r').map(note => note.end - note.start)
  assert.ok(lengths.length === 6 && lengths.every(length => length >= 10), String(lengths))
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
  sameWave(wave(t, staff + String.raw`\transpose 12 :1 c4`), wave(t, staff + ':1 c5'), 'an octave up')
})

test('the WAV plays a part on the second MIDI port as it plays one on the first', t => {
  for (const [channel, key] of [[0, 60], [drumChannel, 38]]) {
    const on = port => wave(t, midiSourceFromEvents([{ tick: 0, kind: 'meta', type: 0x21, data: [port] },
      { tick: 0, kind: 'channel', bytes: [0x90 | channel, key, 100] }, { tick: 480, kind: 'channel', bytes: [0x80 | channel, key, 0] },
      { tick: 960, kind: 'meta', type: 0x2f, data: [] }], { ppq: 480 }))
    sameWave(on(1), on(0), `channel ${channel} of each port`)
  }
})

test('the WAV bends what its MIDI bends', t => {
  assert.ok(!wave(t, ':1 7.3{tb predive (4 4)}').equals(wave(t, ':1 7.3')))
})

test('one drum part alone sounds as it does by itself', t => {
  const parts = [String.raw`\track "Kick" \instrument percussion :4 36 36 36 36`, String.raw`\track "Snare" \instrument percussion :4 38 38 38 38`]
  const [kick, snare] = [0, 1].map(track => wave(t, parts.join(' | '), { tracks: [track] }))
  sameWave(kick, wave(t, parts[0]), 'the kick')
  sameWave(snare, wave(t, parts[1]), 'the snare')
  assert.ok(!kick.equals(snare))
})
